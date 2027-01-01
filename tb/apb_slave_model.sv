// apb_slave_model.sv - APB endpoint model (one per M port)
//   * sparse memory, PSTRB byte-lane writes, deterministic initial content
//   * wait states: fixed / random / hang (never ready)
//   * PSLVERR injection, "noisy" mode (random PRDATA/PSLVERR/PREADY while not
//     completing or not selected => interconnect must ignore it)
//   * xmode_i / rstn_i low => PRDATA/PREADY/PSLVERR driven X
//   * endpoint-side protocol checker (what the endpoint really *sees*):
//       - PENABLE only after a SETUP/wait cycle   (REQ-RTE-002, REQ-WRM-006)
//       - request signals stable SETUP -> completion (REQ-APB-003)
//   * counters: SETUP seen / completed / aborted (REQ-APB-002)
// Writes are committed only at a real completion without PSLVERR.
// Leaf reset (rstn_i) does NOT clear the memory (keeps the scoreboard simple).
module apb_slave_model
  import apb_icn_tb_pkg::*;
#(
  parameter int IDX        = 0,
  parameter int ADDR_WIDTH = 32,
  parameter int DATA_WIDTH = 32
) (
  input  logic                      PCLK,
  input  logic                      rstn_i,
  input  logic                      xmode_i,
  input  slv_ctl_t                  ctl,
  input  logic                      PSEL,
  input  logic                      PENABLE,
  input  logic                      PWRITE,
  input  logic [ADDR_WIDTH-1:0]     PADDR,
  input  logic [DATA_WIDTH-1:0]     PWDATA,
  input  logic [DATA_WIDTH/8-1:0]   PSTRB,
  input  logic [2:0]                PPROT,
  output logic [DATA_WIDTH-1:0]     PRDATA,
  output logic                      PREADY,
  output logic                      PSLVERR,
  output logic [31:0]               setup_cnt_o,
  output logic [31:0]               complete_cnt_o,
  output logic [31:0]               abort_cnt_o
);
  timeunit 1ns; timeprecision 1ps;

  localparam int BYTES = DATA_WIDTH/8;
  localparam int LSB   = $clog2(BYTES);

  logic [DATA_WIDTH-1:0] mem [u64_t];

  logic [DATA_WIDTH-1:0] prdata_q;
  logic                  pready_q, pslverr_q;

  wire drive_x = xmode_i || !rstn_i;
  assign PRDATA  = drive_x ? {DATA_WIDTH{1'bx}} : prdata_q;
  assign PREADY  = drive_x ? 1'bx               : pready_q;
  assign PSLVERR = drive_x ? 1'bx               : pslverr_q;

  // transfer state
  bit                      in_xfer;
  int                      wcnt, waited;
  bit                      cur_err;
  logic [DATA_WIDTH-1:0]   cur_rdata;
  bit                      l_wr;
  logic [ADDR_WIDTH-1:0]   l_addr;
  logic [DATA_WIDTH-1:0]   l_wdata;
  logic [BYTES-1:0]        l_strb;
  logic [2:0]              l_prot;
  bit                      prev_psel, prev_pen, prev_pready;

  initial begin
    setup_cnt_o = 0; complete_cnt_o = 0; abort_cnt_o = 0;
    pready_q = 1'b0; pslverr_q = 1'b0; prdata_q = '0;
    in_xfer = 0; prev_psel = 0; prev_pen = 0; prev_pready = 0;
  end

  function automatic logic [DATA_WIDTH-1:0] read_word(input u64_t w);
    if (mem.exists(w)) return mem[w];
    return DATA_WIDTH'(mem_init(IDX, w));
  endfunction

  function automatic logic [DATA_WIDTH-1:0] rnd_data();
    return DATA_WIDTH'({rnd(), rnd()});
  endfunction

  function automatic bit idle_pready_val();
    if (ctl.noise) return rnd_bit();
    case (ctl.idle_pready)
      2'd1:    return 1'b1;
      2'd2:    return rnd_bit();
      default: return 1'b0;
    endcase
  endfunction

  task automatic drv_idle();
    pready_q  <= idle_pready_val();
    pslverr_q <= ctl.noise ? rnd_bit() : 1'b0;
    if (ctl.noise) prdata_q <= rnd_data();
  endtask

  task automatic drv_wait();
    pready_q  <= 1'b0;
    pslverr_q <= ctl.early_err ? 1'b1 : (ctl.noise ? rnd_bit() : 1'b0);
    if (ctl.noise) prdata_q <= rnd_data();
  endtask

  task automatic drv_done();
    pready_q  <= 1'b1;
    pslverr_q <= cur_err;
    if (l_wr) prdata_q <= ctl.wr_garbage ? rnd_data() : '0;
    else      prdata_q <= cur_err ? rnd_data() : cur_rdata;
  endtask

  always @(posedge PCLK) begin : fsm
    bit c_psel, c_pen;
    logic [DATA_WIDTH-1:0] w;
    u64_t wl;

    c_psel = (PSEL    === 1'b1);
    c_pen  = (PENABLE === 1'b1);

    if (!rstn_i) begin
      in_xfer = 0; prev_psel = 0; prev_pen = 0; prev_pready = 0;
      pready_q <= 1'b0; pslverr_q <= 1'b0; prdata_q <= '0;
    end else begin
      // endpoint-side protocol checks
      if (c_pen && !c_psel)
        tb_error("REQ-RTE-002", $sformatf("slave%0d: PENABLE=1 while PSEL=0", IDX));
      else if (c_pen && !(prev_psel && (!prev_pen || !prev_pready)))
        tb_error("REQ-WRM-006", $sformatf("slave%0d: PENABLE=1 without preceding SETUP/wait cycle", IDX));

      if (c_psel && !c_pen) begin
        // SETUP
        if (in_xfer) abort_cnt_o = abort_cnt_o + 1;
        in_xfer = 1;
        setup_cnt_o = setup_cnt_o + 1;
        l_wr = PWRITE; l_addr = PADDR; l_wdata = PWDATA; l_strb = PSTRB; l_prot = PPROT;
        if (ctl.use_force_wait)           wcnt = int'(ctl.force_wait);
        else if (ctl.wait_max > ctl.wait_min)
          wcnt = int'(ctl.wait_min) + int'(rnd() % (int'(ctl.wait_max) - int'(ctl.wait_min) + 1));
        else                              wcnt = int'(ctl.wait_min);
        cur_err   = ctl.err_force || ((ctl.err_pct != 0) && ((rnd() % 100) < int'(ctl.err_pct)));
        cur_rdata = read_word(u64_t'(PADDR) >> LSB);
        waited = 0;
        if (!ctl.hang && wcnt == 0) drv_done(); else drv_wait();
      end else if (c_psel && c_pen) begin
        // ACCESS
        if (in_xfer) begin
          if (PWRITE !== l_wr || PADDR !== l_addr || PPROT !== l_prot || PSTRB !== l_strb ||
              (l_wr && PWDATA !== l_wdata))
            tb_error("REQ-APB-003", $sformatf("slave%0d: request signals changed between SETUP and completion", IDX));
          if (pready_q) begin
            // completion happens at this edge
            if (l_wr && !cur_err) begin
              wl = u64_t'(l_addr) >> LSB;
              w  = read_word(wl);
              for (int b = 0; b < BYTES; b++)
                if (l_strb[b]) w[8*b +: 8] = l_wdata[8*b +: 8];
              mem[wl] = w;
            end
            complete_cnt_o = complete_cnt_o + 1;
            in_xfer = 0;
            drv_idle();
          end else begin
            waited++;
            if (!ctl.hang && waited >= wcnt) drv_done(); else drv_wait();
          end
        end
      end else begin
        // idle / not selected
        if (in_xfer) begin abort_cnt_o = abort_cnt_o + 1; in_xfer = 0; end
        drv_idle();
      end
      prev_psel = c_psel; prev_pen = c_pen; prev_pready = pready_q;
    end
  end

endmodule
