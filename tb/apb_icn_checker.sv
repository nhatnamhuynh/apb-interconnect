// apb_icn_checker.sv - passive, cycle-accurate reference model + scoreboard
//
// Samples every DUT port at posedge PCLK (pre-edge, combinational outputs are
// settled) and compares with a reference built ONLY from the spec.
// Must-requirements -> tb_error, Should-requirements -> tb_warn.
//
// Decisions taken from the spec owner (see README section 4):
//   Q1: timeout_o pulses in the timeout cycle = access cycle T+1, same cycle as
//       the forced S_PREADY (waveform 4.8.3). Pending must be visible from the
//       cycle AFTER the timeout cycle; in the timeout cycle itself it is not
//       checked (spec text vs waveform not settled for the pending flop).
//   Q4: GATE_UNSELECTED is not checked while the bus is idle.
//   Q6: threshold = value present during the SETUP phase of the transfer.
module apb_icn_checker
  import apb_icn_tb_pkg::*;
#(
  parameter int   N_SLAVES        = 4,
  parameter int   ADDR_WIDTH      = 32,
  parameter int   DATA_WIDTH      = 32,
  parameter map_t BASE_MAP        = '{default: 0},
  parameter map_t SIZE_MAP        = '{default: 0},
  parameter bit   ERR_ON_UNMAPPED = 1'b1,
  parameter bit   GATE_UNSELECTED = 1'b0,
  parameter int   TIMEOUT_CYCLES  = 0,
  parameter bit   CSR_EN          = 1'b1,
  parameter int   TIMEOUT_WIDTH   = 16,
  parameter bit   REG_SLICE       = 1'b0
) (
  input logic                                     PCLK,
  input logic                                     PRESETn,
  input logic                                     warm_rstn_i,
  // S port
  input logic                                     S_PSEL,
  input logic                                     S_PENABLE,
  input logic                                     S_PWRITE,
  input logic [ADDR_WIDTH-1:0]                    S_PADDR,
  input logic [DATA_WIDTH-1:0]                    S_PWDATA,
  input logic [DATA_WIDTH/8-1:0]                  S_PSTRB,
  input logic [2:0]                               S_PPROT,
  input logic [DATA_WIDTH-1:0]                    S_PRDATA,
  input logic                                     S_PREADY,
  input logic                                     S_PSLVERR,
  // M ports
  input logic [N_SLAVES-1:0]                      M_PSEL,
  input logic [N_SLAVES-1:0]                      M_PENABLE,
  input logic [N_SLAVES-1:0]                      M_PWRITE,
  input logic [N_SLAVES-1:0][ADDR_WIDTH-1:0]      M_PADDR,
  input logic [N_SLAVES-1:0][DATA_WIDTH-1:0]      M_PWDATA,
  input logic [N_SLAVES-1:0][DATA_WIDTH/8-1:0]    M_PSTRB,
  input logic [N_SLAVES-1:0][2:0]                 M_PPROT,
  input logic [N_SLAVES-1:0][DATA_WIDTH-1:0]      M_PRDATA,
  input logic [N_SLAVES-1:0]                      M_PREADY,
  input logic [N_SLAVES-1:0]                      M_PSLVERR,
  // sideband / CSR
  input logic                                     decerr_o,
  input logic                                     timeout_o,
  input logic [N_SLAVES-1:0][TIMEOUT_WIDTH-1:0]   csr_timeout_thr_i,
  input logic [N_SLAVES-1:0]                      csr_eoi_i,
  input logic [N_SLAVES-1:0]                      csr_timeout_pending_o,
  input logic                                     irq_o,
  // expected number of SETUP phases that must reach each endpoint
  output logic [N_SLAVES-1:0][31:0]               exp_setups_o
);
  timeunit 1ns; timeprecision 1ps;

  localparam int BYTES = DATA_WIDTH/8;
  localparam int LSB   = $clog2(BYTES);

  // reference decode
  function automatic int ref_sel(input logic [ADDR_WIDTH-1:0] a);
    u64_t av;
    av = u64_t'(a);
    ref_sel = -1;
    for (int i = 0; i < N_SLAVES; i++)
      if (av >= BASE_MAP[i] && av < (BASE_MAP[i] + SIZE_MAP[i])) ref_sel = i;
  endfunction

  u64_t min_base, max_end;
  initial begin
    min_base = BASE_MAP[0];
    max_end  = BASE_MAP[0] + SIZE_MAP[0];
    for (int i = 1; i < N_SLAVES; i++) begin
      if (BASE_MAP[i] < min_base) min_base = BASE_MAP[i];
      if ((BASE_MAP[i] + SIZE_MAP[i]) > max_end) max_end = BASE_MAP[i] + SIZE_MAP[i];
    end
    exp_setups_o = '0;
  end

  // state
  typedef enum logic [1:0] {
    REF_IDLE   = 2'b00,
    REF_SETUP  = 2'b01,
    REF_ACCESS = 2'b10,
    REF_RESP   = 2'b11
  } ref_state_e;

  bit                     started         = 1'b0;
  bit                     rst_seen        = 1'b0;
  bit                     poison          = 1'b0;   // SETUP fell inside warm reset
  bit                     ev_prev_pending = 1'b0;   // timeout event, timeout_o not seen yet
  bit                     prev_comp       = 1'b0;
  int                     prev_target     = -2;
  int unsigned            acc_cnt         = 0;      // ACCESS cycles already elapsed
  int unsigned            thr_eff_s       = 0;      // threshold sampled at SETUP
  logic [N_SLAVES-1:0]    ref_pend        = '0;
  logic [DATA_WIDTH-1:0]  exp_mem [u64_t];

  // REG_SLICE=1 reference pipeline state
  ref_state_e             ref_st          = REF_IDLE;
  int                     q_sel           = -1;
  bit                     q_mapped        = 1'b0;
  bit                     q_wr            = 1'b0;
  logic [ADDR_WIDTH-1:0]  q_addr          = '0;
  logic [DATA_WIDTH-1:0]  q_wdata         = '0;
  logic [BYTES-1:0]       q_strb          = '0;
  logic [2:0]             q_prot          = '0;
  logic [DATA_WIDTH-1:0]  q_rdata         = '0;
  bit                     q_slverr        = 1'b0;

  // main
  always @(posedge PCLK) begin : main
    bit  rst, warm, psel, pen, setup, acc, mapped, ev_now, comp, exp_dec;
    int  sel;
    logic [N_SLAVES-1:0]   exp_msel, exp_men, nxt;
    logic [DATA_WIDTH-1:0] cur_w, exp_w;
    u64_t key, word, av;
    int unsigned waits_now;

    rst    = (PRESETn    === 1'b0);
    warm   = (warm_rstn_i === 1'b0);
    psel   = (S_PSEL     === 1'b1);
    pen    = (S_PENABLE  === 1'b1);
    setup  = psel && !pen;
    acc    = psel && pen;
    sel    = ref_sel(S_PADDR);
    mapped = (sel >= 0);
    comp   = acc && (S_PREADY === 1'b1);
    ev_now = 1'b0;
    exp_msel = '0;
    av = u64_t'(S_PADDR);

    if (started && rst) begin
      // REQ-RST-002 (Should)
      if (M_PSEL !== '0)      tb_warn("REQ-RST-002", "M_PSEL != 0 while PRESETn=0");
      if (S_PREADY !== 1'b1)  tb_warn("REQ-RST-002", "S_PREADY != 1 while PRESETn=0");
      if (S_PSLVERR !== 1'b0) tb_warn("REQ-RST-002", "S_PSLVERR != 0 while PRESETn=0");
      if (rst_seen && CSR_EN && csr_timeout_pending_o !== '0)
        tb_error("REQ-CSR-009", "pending not cleared by PRESETn");
    end

    if (started && !rst) begin
      // REQ-RST-003 : no X on outputs
      if ($isunknown({S_PRDATA, S_PREADY, S_PSLVERR, M_PSEL, M_PENABLE,
                      decerr_o, timeout_o, csr_timeout_pending_o, irq_o}))
        tb_error(warm ? "REQ-WRM-004" : "REQ-RST-003", "X/Z on an interconnect output");

      // REQ-APB-008
      if ($countones(M_PSEL) > 1)
        tb_error("REQ-APB-008", $sformatf("M_PSEL not one-hot0: %b", M_PSEL));

      if (!REG_SLICE) begin
        // REG_SLICE == 0
        // routing: REQ-RTE-001/002, REQ-WRM-003/006
        if (!warm && !poison && psel && mapped) exp_msel[sel] = 1'b1;
        exp_men = pen ? exp_msel : '0;
        if (M_PSEL !== exp_msel)
          tb_error((warm || poison) ? "REQ-WRM-003/006" : "REQ-RTE-001",
                   $sformatf("M_PSEL=%b expected %b (S_PADDR=0x%0h S_PSEL=%b)", M_PSEL, exp_msel, S_PADDR, S_PSEL));
        if (M_PENABLE !== exp_men)
          tb_error((warm || poison) ? "REQ-WRM-003/006" : "REQ-RTE-002",
                   $sformatf("M_PENABLE=%b expected %b", M_PENABLE, exp_men));

        // response path
        if (!psel) begin
          // REQ-RSP-004 : idle bus
          if (S_PREADY  !== 1'b1) tb_error("REQ-RSP-004", "S_PREADY != 1 while S_PSEL=0");
          if (S_PSLVERR !== 1'b0) tb_error("REQ-RSP-004", "S_PSLVERR != 0 while S_PSEL=0");
          if (S_PRDATA  !== '0)   tb_error("REQ-RSP-004", "S_PRDATA != 0 while S_PSEL=0");

        end else if (warm || poison) begin
          // REQ-WRM-005 / 006 : terminate with error response in ACCESS
          if (acc) begin
            if (S_PREADY  !== 1'b1) tb_error("REQ-WRM-005/006", "S_PREADY != 1 in ACCESS of terminated transfer");
            if (S_PSLVERR !== 1'b1) tb_error("REQ-WRM-005/006", "S_PSLVERR != 1 in ACCESS of terminated transfer");
            if (S_PRDATA  !== '0)   tb_error("REQ-WRM-005/006", "S_PRDATA != 0 in terminated transfer");
          end else begin
            if (S_PSLVERR !== 1'b0) tb_error("REQ-APB-007", "S_PSLVERR=1 in SETUP phase (warm reset)");
          end

        end else if (!mapped) begin
          // REQ-ERR-001/002/004 : Default Slave
          if (S_PREADY !== 1'b1) tb_error("REQ-ERR-002", "unmapped: S_PREADY != 1 (zero wait)");
          if (S_PRDATA !== '0)   tb_error("REQ-ERR-002", "unmapped: S_PRDATA != 0");
          if (S_PSLVERR !== (acc ? ERR_ON_UNMAPPED : 1'b0))
            tb_error(ERR_ON_UNMAPPED ? "REQ-ERR-002" : "REQ-ERR-004",
                     $sformatf("unmapped: S_PSLVERR=%b expected %b", S_PSLVERR, acc ? ERR_ON_UNMAPPED : 1'b0));
          if (acc) begin
            cov_hit(S_PWRITE ? "unmapped_write" : "unmapped_read");
            if (av < min_base)      cov_hit("unmapped_below_first");
            else if (av >= max_end) cov_hit("unmapped_above_last");
            else                    cov_hit("unmapped_gap");
          end

        end else begin
          // mapped, normal operation
          if (acc && thr_eff_s != 0 && (acc_cnt + 1) >= (thr_eff_s + 1) && (M_PREADY[sel] === 1'b0))
            ev_now = 1'b1;                      // REQ-OPT-001 / REQ-CSR-005

          if (ev_now) begin
            if (S_PREADY  !== 1'b1) tb_error("REQ-OPT-001", $sformatf("timeout (T=%0d): S_PREADY != 1", thr_eff_s));
            if (S_PSLVERR !== 1'b1) tb_error("REQ-OPT-001", "timeout: S_PSLVERR != 1");
            if (S_PRDATA  !== '0)   tb_error("REQ-OPT-001", "timeout: S_PRDATA != 0");
            cov_hit("timeout_event");
          end else begin
            if (S_PREADY !== M_PREADY[sel])
              tb_error("REQ-RSP-001", $sformatf("S_PREADY=%b but M_PREADY[%0d]=%b", S_PREADY, sel, M_PREADY[sel]));
            if (comp) begin
              if (S_PSLVERR !== M_PSLVERR[sel])
                tb_error("REQ-ERR-006", $sformatf("S_PSLVERR=%b but M_PSLVERR[%0d]=%b", S_PSLVERR, sel, M_PSLVERR[sel]));
              if (!S_PWRITE) begin
                if (S_PRDATA !== M_PRDATA[sel])
                  tb_error("REQ-RSP-001", $sformatf("S_PRDATA=0x%0h but M_PRDATA[%0d]=0x%0h", S_PRDATA, sel, M_PRDATA[sel]));
              end else if (S_PRDATA !== '0) begin
                tb_warn("REQ-RSP-005", "S_PRDATA != 0 on a write transfer");
              end

              // data scoreboard (slave models behave as memories)
              word = av >> LSB;
              key  = (u64_t'(sel) << 58) | word;
              if (M_PSLVERR[sel] === 1'b0) begin
                if (S_PWRITE) begin
                  cur_w = exp_mem.exists(key) ? exp_mem[key] : DATA_WIDTH'(mem_init(sel, word));
                  for (int b = 0; b < BYTES; b++)
                    if (S_PSTRB[b]) cur_w[8*b +: 8] = S_PWDATA[8*b +: 8];
                  exp_mem[key] = cur_w;
                end else begin
                  exp_w = exp_mem.exists(key) ? exp_mem[key] : DATA_WIDTH'(mem_init(sel, word));
                  if (S_PRDATA !== exp_w)
                    tb_error("REQ-APB-002", $sformatf("read data slave%0d addr 0x%0h: got 0x%0h expected 0x%0h",
                                                      sel, S_PADDR, S_PRDATA, exp_w));
                end
              end else cov_hit("slverr_passthrough");

              // coverage
              waits_now = acc_cnt;
              cov_hit($sformatf("wait_%0d", (waits_now < 16) ? waits_now : 16));
              if (av == BASE_MAP[sel])                              cov_hit($sformatf("slave%0d_first_word", sel));
              if ((av >> LSB) == ((BASE_MAP[sel] + SIZE_MAP[sel] - BYTES) >> LSB))
                                                                    cov_hit($sformatf("slave%0d_last_word", sel));
            end else begin
              if (S_PSLVERR !== 1'b0)
                tb_error("REQ-APB-007", "S_PSLVERR=1 outside the completion cycle");
            end
          end
        end

        // request broadcast / gating
        if (!warm && !poison) begin
          if (!GATE_UNSELECTED) begin
            for (int i = 0; i < N_SLAVES; i++) begin
              if (M_PADDR[i] !== S_PADDR || M_PWRITE[i] !== S_PWRITE || M_PWDATA[i] !== S_PWDATA ||
                  M_PSTRB[i] !== S_PSTRB || M_PPROT[i]  !== S_PPROT)
                tb_error("REQ-RTE-003", $sformatf("request signals not broadcast to M port %0d", i));
            end
          end else if (psel) begin
            for (int i = 0; i < N_SLAVES; i++) begin
              if (exp_msel[i]) begin
                if (M_PADDR[i] !== S_PADDR || M_PWRITE[i] !== S_PWRITE || M_PWDATA[i] !== S_PWDATA ||
                    M_PSTRB[i] !== S_PSTRB || M_PPROT[i]  !== S_PPROT)
                  tb_error("REQ-RTE-005", $sformatf("selected slave %0d: request signals differ from S port", i));
              end else if ({M_PADDR[i], M_PWRITE[i], M_PWDATA[i], M_PSTRB[i], M_PPROT[i]} !== '0) begin
                tb_warn("REQ-RTE-004", $sformatf("GATE_UNSELECTED=1: unselected M port %0d not zero", i));
              end
            end
          end
        end

        // decerr_o
        exp_dec = acc && !mapped && !warm && !poison;
        if ((warm || poison) && decerr_o === 1'b1)
          tb_error("REQ-WRM-007", "decerr_o asserted for a transfer terminated by warm reset");
        else if (decerr_o !== exp_dec)
          tb_warn("REQ-ERR-005", $sformatf("decerr_o=%b expected %b", decerr_o, exp_dec));
        if (exp_dec) cov_hit("decerr_pulse");

        // timeout_o (Q1 decision: pulse in access cycle T+1)
        if (timeout_o === 1'b1) begin
          if (ev_now) cov_hit("timeout_o_in_cycle_T_plus_1");
          else tb_error("REQ-OPT-003", "spurious timeout_o (no timeout event, or pulse wider than 1 cycle)");
        end else if (ev_now) begin
          tb_error("REQ-OPT-003", "timeout_o pulse missing in the timeout cycle (access cycle T+1)");
        end

      end else begin
        // REG_SLICE == 1
        u64_t qav;
        qav = u64_t'(q_addr);

        // M_PSEL / M_PENABLE
        if (!warm && !poison && q_mapped && (ref_st == REF_SETUP || ref_st == REF_ACCESS))
          exp_msel[q_sel] = 1'b1;
        exp_men = (ref_st == REF_ACCESS) ? exp_msel : '0;

        if (M_PSEL !== exp_msel)
          tb_error((warm || poison) ? "REQ-WRM-003/006" : "REQ-RTE-001",
                   $sformatf("[REG_SLICE] M_PSEL=%b expected %b (ref_st=%0d q_addr=0x%0h)", M_PSEL, exp_msel, ref_st, q_addr));
        if (M_PENABLE !== exp_men)
          tb_error((warm || poison) ? "REQ-WRM-003/006" : "REQ-RTE-002",
                   $sformatf("[REG_SLICE] M_PENABLE=%b expected %b (ref_st=%0d)", M_PENABLE, exp_men, ref_st));

        // S-port response path
        case (ref_st)
          REF_IDLE: begin
            if (S_PREADY !== 1'b1)
              tb_error("REQ-RSP-004", "[REG_SLICE] S_PREADY != 1 in ST_IDLE");
            if (S_PRDATA !== '0)
              tb_error("REQ-RSP-004", "[REG_SLICE] S_PRDATA != 0 in ST_IDLE");
            if (!psel) begin
              if (S_PSLVERR !== 1'b0) tb_error("REQ-RSP-004", "[REG_SLICE] S_PSLVERR != 0 while S_PSEL=0");
            end else if (setup) begin
              if (S_PSLVERR !== 1'b0) tb_error("REQ-APB-007", "[REG_SLICE] S_PSLVERR=1 in SETUP phase");
            end else begin
              // S-port ACCESS while FSM stayed ST_IDLE => SETUP fell inside warm reset
              if (warm || poison) begin
                if (S_PSLVERR !== 1'b1) tb_error("REQ-WRM-005/006", "[REG_SLICE] S_PSLVERR != 1 in ACCESS after warm-reset SETUP");
              end else if (S_PSLVERR !== 1'b0) begin
                tb_error("REQ-APB-007", "[REG_SLICE] unexpected S_PSLVERR=1 in ST_IDLE");
              end
            end
          end

          REF_SETUP, REF_ACCESS: begin
            if (S_PREADY !== 1'b0)
              tb_error("REQ-RSP-001", $sformatf("[REG_SLICE] S_PREADY != 0 in state %0d", ref_st));
            if (S_PRDATA !== '0)
              tb_error("REQ-RSP-001", $sformatf("[REG_SLICE] S_PRDATA != 0 in state %0d", ref_st));
            if (S_PSLVERR !== 1'b0)
              tb_error("REQ-APB-007", $sformatf("[REG_SLICE] S_PSLVERR=1 outside completion cycle (state %0d)", ref_st));
          end

          REF_RESP: begin
            if (S_PREADY !== 1'b1)
              tb_error("REQ-RSP-001", "[REG_SLICE] S_PREADY != 1 in ST_RESP");
            if (S_PRDATA !== q_rdata)
              tb_error("REQ-RSP-001", $sformatf("[REG_SLICE] ST_RESP S_PRDATA=0x%0h expected 0x%0h", S_PRDATA, q_rdata));
            if (S_PSLVERR !== q_slverr)
              tb_error("REQ-ERR-006", $sformatf("[REG_SLICE] ST_RESP S_PSLVERR=%b expected %b", S_PSLVERR, q_slverr));
            cov_hit("reg_slice_resp_cycle");
          end
        endcase

        // Timeout & Slave completion in REF_ACCESS
        if (ref_st == REF_ACCESS && !warm && !poison) begin
          if (!q_mapped) begin
            cov_hit(q_wr ? "unmapped_write" : "unmapped_read");
            if (qav < min_base)      cov_hit("unmapped_below_first");
            else if (qav >= max_end) cov_hit("unmapped_above_last");
            else                     cov_hit("unmapped_gap");
          end else begin
            if (thr_eff_s != 0 && (acc_cnt + 1) >= (thr_eff_s + 1) && (M_PREADY[q_sel] === 1'b0))
              ev_now = 1'b1;

            if (ev_now) begin
              cov_hit("timeout_event");
            end else if (M_PREADY[q_sel] === 1'b1) begin
              // data scoreboard (commits at slave completion edge)
              word = qav >> LSB;
              key  = (u64_t'(q_sel) << 58) | word;
              if (M_PSLVERR[q_sel] === 1'b0) begin
                if (q_wr) begin
                  cur_w = exp_mem.exists(key) ? exp_mem[key] : DATA_WIDTH'(mem_init(q_sel, word));
                  for (int b = 0; b < BYTES; b++)
                    if (q_strb[b]) cur_w[8*b +: 8] = q_wdata[8*b +: 8];
                  exp_mem[key] = cur_w;
                end else begin
                  exp_w = exp_mem.exists(key) ? exp_mem[key] : DATA_WIDTH'(mem_init(q_sel, word));
                  if (M_PRDATA[q_sel] !== exp_w)
                    tb_error("REQ-APB-002", $sformatf("[REG_SLICE] read data slave%0d addr 0x%0h: got 0x%0h expected 0x%0h",
                                                      q_sel, q_addr, M_PRDATA[q_sel], exp_w));
                end
              end else cov_hit("slverr_passthrough");

              waits_now = acc_cnt;
              cov_hit($sformatf("wait_%0d", (waits_now < 16) ? waits_now : 16));
              if (qav == BASE_MAP[q_sel])                              cov_hit($sformatf("slave%0d_first_word", q_sel));
              if ((qav >> LSB) == ((BASE_MAP[q_sel] + SIZE_MAP[q_sel] - BYTES) >> LSB))
                                                                       cov_hit($sformatf("slave%0d_last_word", q_sel));
            end
          end
        end

        // request broadcast / gating (registered)
        if (!warm && !poison && (ref_st == REF_SETUP || ref_st == REF_ACCESS)) begin
          if (!GATE_UNSELECTED) begin
            for (int i = 0; i < N_SLAVES; i++) begin
              if (M_PADDR[i] !== q_addr || M_PWRITE[i] !== q_wr || M_PWDATA[i] !== q_wdata ||
                  M_PSTRB[i] !== q_strb || M_PPROT[i]  !== q_prot)
                tb_error("REQ-RTE-003", $sformatf("[REG_SLICE] registered request signals not broadcast to M port %0d", i));
            end
          end else begin
            for (int i = 0; i < N_SLAVES; i++) begin
              if (exp_msel[i]) begin
                if (M_PADDR[i] !== q_addr || M_PWRITE[i] !== q_wr || M_PWDATA[i] !== q_wdata ||
                    M_PSTRB[i] !== q_strb || M_PPROT[i]  !== q_prot)
                  tb_error("REQ-RTE-005", $sformatf("[REG_SLICE] selected slave %0d: request signals differ from latched S port", i));
              end else if ({M_PADDR[i], M_PWRITE[i], M_PWDATA[i], M_PSTRB[i], M_PPROT[i]} !== '0) begin
                tb_warn("REQ-RTE-004", $sformatf("[REG_SLICE] GATE_UNSELECTED=1: unselected M port %0d not zero", i));
              end
            end
          end
        end

        // decerr_o
        exp_dec = (ref_st == REF_ACCESS) && !q_mapped && !warm && !poison;
        if ((warm || poison) && decerr_o === 1'b1)
          tb_error("REQ-WRM-007", "[REG_SLICE] decerr_o asserted during warm reset");
        else if (decerr_o !== exp_dec)
          tb_warn("REQ-ERR-005", $sformatf("[REG_SLICE] decerr_o=%b expected %b", decerr_o, exp_dec));
        if (exp_dec) cov_hit("decerr_pulse");

        // timeout_o
        if (timeout_o === 1'b1) begin
          if (ev_now) cov_hit("timeout_o_in_cycle_T_plus_1");
          else tb_error("REQ-OPT-003", "[REG_SLICE] spurious timeout_o");
        end else if (ev_now) begin
          tb_error("REQ-OPT-003", "[REG_SLICE] timeout_o pulse missing in timeout cycle");
        end
      end

      // CSR interface
      if (!CSR_EN) begin
        if (csr_timeout_pending_o !== '0 || irq_o !== 1'b0)
          tb_error("REQ-CSR-003", "CSR_EN=0: pending/irq_o must be 0");
      end else if (rst_seen) begin
        int ev_sel;
        ev_sel = REG_SLICE ? q_sel : sel;
        for (int k = 0; k < N_SLAVES; k++) begin
          if (csr_timeout_pending_o[k] !== ref_pend[k]) begin
            // timeout cycle itself: pending visibility not specified unambiguously
            if (!(ev_now && ev_sel == k && !ref_pend[k] && csr_timeout_pending_o[k] === 1'b1))
              tb_error("REQ-CSR-008/009/011/012",
                       $sformatf("pending[%0d]=%b expected %b", k, csr_timeout_pending_o[k], ref_pend[k]));
            else cov_hit("pending_visible_in_timeout_cycle");
          end
        end
        if (irq_o !== (|csr_timeout_pending_o))
          tb_error("REQ-CSR-010", $sformatf("irq_o=%b but OR(pending)=%b", irq_o, |csr_timeout_pending_o));
        if ($countones(ref_pend) >= 2) cov_hit("multiple_pending");
        if (irq_o === 1'b1)            cov_hit("irq_high");
      end

      // coverage: warm reset / b2b / misc
      if (warm) begin
        if (!psel)           cov_hit("warm_phase_idle");
        else if (setup)      cov_hit("warm_phase_setup");
        else if (!REG_SLICE) begin
          if (acc_cnt == 0)  cov_hit("warm_phase_acc_nowait");
          else               cov_hit("warm_phase_acc_wait");
        end else begin
          if (ref_st == REF_SETUP)                  begin cov_hit("warm_phase_acc_nowait"); cov_hit("warm_in_st_setup"); end
          else if (ref_st == REF_ACCESS && acc_cnt == 0) begin cov_hit("warm_phase_acc_nowait"); cov_hit("warm_in_st_access"); end
          else if (ref_st == REF_ACCESS)            begin cov_hit("warm_phase_acc_wait");   cov_hit("warm_in_st_access"); end
          else if (ref_st == REF_RESP)              cov_hit("warm_in_st_resp");
        end
        if (psel) cov_hit((REG_SLICE && ref_st != REF_IDLE ? q_mapped : mapped) ? "warm_target_mapped" : "warm_target_unmapped");
      end
      if (poison && acc && !warm) cov_hit("warm_setup_released_before_acc");
      if (setup && prev_comp) begin
        if (!mapped)                    cov_hit("b2b_to_unmapped");
        else if (sel == prev_target)    cov_hit("b2b_same_slave");
        else                            cov_hit("b2b_diff_slave");
      end
      if (!REG_SLICE) begin
        if (acc && BYTES > 1 && ((S_PADDR & ADDR_WIDTH'(BYTES - 1)) != '0)) cov_hit("unaligned_access");
      end else begin
        if ((ref_st == REF_ACCESS) && BYTES > 1 && ((q_addr & ADDR_WIDTH'(BYTES - 1)) != '0)) cov_hit("unaligned_access");
      end
      if (CSR_EN && (csr_eoi_i & ref_pend) == '0 && csr_eoi_i !== '0) cov_hit("eoi_without_pending");
      if (CSR_EN && ev_now && csr_eoi_i[REG_SLICE ? q_sel : sel]) cov_hit("eoi_coincident_with_timeout_cycle");
    end

    // state update
    if (rst) begin
      ref_pend = '0; rst_seen = 1'b1; poison = 1'b0; acc_cnt = 0;
      ev_prev_pending = 1'b0; prev_comp = 1'b0;
      ref_st = REF_IDLE; q_sel = -1; q_mapped = 1'b0; q_wr = 1'b0;
      q_addr = '0; q_wdata = '0; q_strb = '0; q_prot = '0;
      q_rdata = '0; q_slverr = 1'b0;
    end else if (started) begin
      int ev_sel;
      ev_sel = REG_SLICE ? q_sel : sel;
      // pending reference (set wins over EOI, REQ-CSR-012; warm reset never touches it)
      if (CSR_EN) begin
        nxt = ref_pend & ~csr_eoi_i;
        if (ev_now) nxt[ev_sel] = 1'b1;
        ref_pend = nxt;
      end
      ev_prev_pending = ev_now && (timeout_o !== 1'b1);

      if (!REG_SLICE) begin
        // expected SETUP count per endpoint
        if (setup && mapped && !warm) exp_setups_o[sel] = exp_setups_o[sel] + 1;
        // threshold sampled at SETUP
        if (setup) thr_eff_s = CSR_EN ? ((sel >= 0) ? int'(csr_timeout_thr_i[sel]) : 0) : TIMEOUT_CYCLES;
        // poison: SETUP during warm reset => error response at its ACCESS phase (REQ-WRM-006)
        if (setup && warm)        poison = 1'b1;
        else if (poison && comp)  poison = 1'b0;
        else if (!psel)           poison = 1'b0;
        // ACCESS counter
        if (acc && !comp) acc_cnt = acc_cnt + 1; else acc_cnt = 0;
        prev_comp = comp;
        if (comp) prev_target = mapped ? sel : -1;
      end else begin
        // REG_SLICE == 1 state updates
        // expected SETUP count per endpoint (during M-port SETUP = REF_SETUP)
        if ((ref_st == REF_SETUP) && q_mapped && !warm && !poison)
          exp_setups_o[q_sel] = exp_setups_o[q_sel] + 1;
        // threshold sampled at M-port SETUP (REF_SETUP)
        if (warm || poison)
          thr_eff_s = 0;
        else if ((ref_st == REF_SETUP) && q_mapped)
          thr_eff_s = CSR_EN ? int'(csr_timeout_thr_i[q_sel]) : TIMEOUT_CYCLES;
        // poison: S-port SETUP during warm reset
        if (setup && warm)        poison = 1'b1;
        else if (poison && comp)  poison = 1'b0;
        else if (!psel)           poison = 1'b0;
        // FSM & pipeline register updates
        case (ref_st)
          REF_IDLE: begin
            acc_cnt = 0;
            if (setup && !warm && !poison) begin
              q_sel    = sel;
              q_mapped = mapped;
              q_wr     = S_PWRITE;
              q_addr   = S_PADDR;
              q_wdata  = S_PWDATA;
              q_strb   = S_PSTRB;
              q_prot   = S_PPROT;
              ref_st   = REF_SETUP;
            end
          end

          REF_SETUP: begin
            acc_cnt = 0;
            if (warm || poison) begin
              q_rdata  = '0;
              q_slverr = 1'b1;
              ref_st   = REF_RESP;
            end else begin
              ref_st   = REF_ACCESS;
            end
          end

          REF_ACCESS: begin
            if (warm || poison) begin
              q_rdata  = '0;
              q_slverr = 1'b1;
              acc_cnt  = 0;
              ref_st   = REF_RESP;
            end else if (ev_now) begin
              q_rdata  = '0;
              q_slverr = 1'b1;
              acc_cnt  = 0;
              ref_st   = REF_RESP;
            end else if (!q_mapped) begin
              q_rdata  = '0;
              q_slverr = ERR_ON_UNMAPPED;
              acc_cnt  = 0;
              ref_st   = REF_RESP;
            end else if (M_PREADY[q_sel] === 1'b1) begin
              q_rdata  = q_wr ? '0 : M_PRDATA[q_sel];
              q_slverr = (M_PSLVERR[q_sel] === 1'b1);
              acc_cnt  = 0;
              ref_st   = REF_RESP;
            end else begin
              acc_cnt  = acc_cnt + 1;
            end
          end

          REF_RESP: begin
            acc_cnt = 0;
            ref_st  = REF_IDLE;
          end
        endcase
        prev_comp = comp;
        if (comp) prev_target = (ref_st == REF_IDLE && !poison) ? (q_mapped ? q_sel : -1) : (mapped ? sel : -1);
      end
    end
    started = 1'b1;
  end

endmodule
