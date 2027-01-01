// tb_apb_interconnect_1toN.sv - self-checking testbench, APB-ICN-1N-RS-001 v0.2
//
// Run options (plusargs):  +TEST=<name|ALL>  +SEED=<n>  +NRAND=<n>
// Test names: DIRECTED UNMAPPED B2B WAITS PSLVERR STRB TIMEOUT WARM WARM_ORDER
//             PRESET RANDOM
// Elaboration parameters are swept by run_sim.sh (REQ-VER-010).
//
// Stimulus rule: everything the TB drives is driven with NBA right after a
// posedge; everything it samples is sampled right after a posedge (pre-edge).
module tb_apb_interconnect_1toN;
  timeunit 1ns; timeprecision 1ps;
  import apb_icn_tb_pkg::*;

  // parameters
  parameter int          N_SLAVES        = 4;
  parameter int          ADDR_WIDTH      = 32;
  parameter int          DATA_WIDTH      = 32;
  parameter int          MAP_MODE        = 0;          // 0 generated, 1 = spec 5.4 example
  parameter longint unsigned MAP_START   = 64'h0;
  parameter bit          ERR_ON_UNMAPPED = 1'b1;
  parameter bit          GATE_UNSELECTED = 1'b0;
  parameter int          TIMEOUT_CYCLES  = 0;          // used when CSR_EN=0
  parameter bit          CSR_EN          = 1'b1;
  parameter int          TIMEOUT_WIDTH   = 16;
  parameter bit          REG_SLICE       = 1'b0;
  parameter string       RESET_STYLE     = "ASYNC";
  parameter int          NRAND           = 4000;
  parameter int          SEED            = 1;

  localparam int   SLICE_LAT  = REG_SLICE ? 2 : 0;
  localparam int   BYTES      = DATA_WIDTH/8;
  localparam u64_t ADDR_MAX_C = (64'd1 << ADDR_WIDTH) - 64'd1;
  localparam map_t BASE_MAP   = gen_base_map(N_SLAVES, DATA_WIDTH, MAP_START, MAP_MODE);
  localparam map_t SIZE_MAP   = gen_size_map(N_SLAVES, DATA_WIDTH, MAP_MODE);

  // clock / reset
  logic PCLK = 1'b0;
  always #5 PCLK = ~PCLK;
  logic PRESETn    = 1'b0;
  logic warm_rstn_i = 1'b1;

  // S port
  wire                       S_PSEL, S_PENABLE, S_PWRITE;
  wire [ADDR_WIDTH-1:0]      S_PADDR;
  wire [DATA_WIDTH-1:0]      S_PWDATA;
  wire [BYTES-1:0]           S_PSTRB;
  wire [2:0]                 S_PPROT;
  wire [DATA_WIDTH-1:0]      S_PRDATA;
  wire                       S_PREADY, S_PSLVERR;

  // M ports
  wire [N_SLAVES-1:0]                     M_PSEL, M_PENABLE, M_PWRITE;
  wire [N_SLAVES-1:0][ADDR_WIDTH-1:0]     M_PADDR;
  wire [N_SLAVES-1:0][DATA_WIDTH-1:0]     M_PWDATA;
  wire [N_SLAVES-1:0][BYTES-1:0]          M_PSTRB;
  wire [N_SLAVES-1:0][2:0]                M_PPROT;
  wire [N_SLAVES-1:0][DATA_WIDTH-1:0]     M_PRDATA;
  wire [N_SLAVES-1:0]                     M_PREADY, M_PSLVERR;

  // sideband / CSR
  wire decerr_o, timeout_o, irq_o;
  wire [N_SLAVES-1:0] csr_pend;
  logic [N_SLAVES-1:0][TIMEOUT_WIDTH-1:0] csr_thr = '0;
  logic [N_SLAVES-1:0]                    csr_eoi = '0;

  // slave controls
  slv_ctl_t                 slv_ctl [N_SLAVES];
  logic [N_SLAVES-1:0]      slv_rstn  = '1;
  logic [N_SLAVES-1:0]      slv_xmode = '0;
  wire  [N_SLAVES-1:0][31:0] slv_setup_cnt, slv_comp_cnt, slv_abort_cnt;
  wire  [N_SLAVES-1:0][31:0] exp_setups;

  initial for (int i = 0; i < N_SLAVES; i++) slv_ctl[i] = ctl_default();

  // DUT
  apb_interconnect_1toN #(
    .N_SLAVES        (N_SLAVES),
    .ADDR_WIDTH      (ADDR_WIDTH),
    .DATA_WIDTH      (DATA_WIDTH),
    .SLV_BASE_ADDR   (BASE_MAP[0:N_SLAVES-1]),
    .SLV_ADDR_SIZE   (SIZE_MAP[0:N_SLAVES-1]),
    .ERR_ON_UNMAPPED (ERR_ON_UNMAPPED),
    .GATE_UNSELECTED (GATE_UNSELECTED),
    .TIMEOUT_CYCLES  (TIMEOUT_CYCLES),
    .CSR_EN          (CSR_EN),
    .TIMEOUT_WIDTH   (TIMEOUT_WIDTH),
    .REG_SLICE       (REG_SLICE),
    .RESET_STYLE     (RESET_STYLE)
  ) dut (
    .PCLK(PCLK), .PRESETn(PRESETn), .warm_rstn_i(warm_rstn_i),
    .S_PSEL(S_PSEL), .S_PENABLE(S_PENABLE), .S_PWRITE(S_PWRITE), .S_PADDR(S_PADDR),
    .S_PWDATA(S_PWDATA), .S_PSTRB(S_PSTRB), .S_PPROT(S_PPROT),
    .S_PRDATA(S_PRDATA), .S_PREADY(S_PREADY), .S_PSLVERR(S_PSLVERR),
    .M_PSEL(M_PSEL), .M_PENABLE(M_PENABLE), .M_PWRITE(M_PWRITE), .M_PADDR(M_PADDR),
    .M_PWDATA(M_PWDATA), .M_PSTRB(M_PSTRB), .M_PPROT(M_PPROT),
    .M_PRDATA(M_PRDATA), .M_PREADY(M_PREADY), .M_PSLVERR(M_PSLVERR),
    .decerr_o(decerr_o), .timeout_o(timeout_o),
    .csr_timeout_thr_i(csr_thr), .csr_eoi_i(csr_eoi),
    .csr_timeout_pending_o(csr_pend), .irq_o(irq_o)
  );

  // master BFM
  apb_master_model #(.ADDR_WIDTH(ADDR_WIDTH), .DATA_WIDTH(DATA_WIDTH)) u_mst (
    .PCLK(PCLK), .PSEL(S_PSEL), .PENABLE(S_PENABLE), .PWRITE(S_PWRITE), .PADDR(S_PADDR),
    .PWDATA(S_PWDATA), .PSTRB(S_PSTRB), .PPROT(S_PPROT),
    .PRDATA(S_PRDATA), .PREADY(S_PREADY), .PSLVERR(S_PSLVERR)
  );

  // slave BFMs
  for (genvar gi = 0; gi < N_SLAVES; gi++) begin : g_slv
    apb_slave_model #(.IDX(gi), .ADDR_WIDTH(ADDR_WIDTH), .DATA_WIDTH(DATA_WIDTH)) u_slv (
      .PCLK(PCLK), .rstn_i(slv_rstn[gi]), .xmode_i(slv_xmode[gi]), .ctl(slv_ctl[gi]),
      .PSEL(M_PSEL[gi]), .PENABLE(M_PENABLE[gi]), .PWRITE(M_PWRITE[gi]), .PADDR(M_PADDR[gi]),
      .PWDATA(M_PWDATA[gi]), .PSTRB(M_PSTRB[gi]), .PPROT(M_PPROT[gi]),
      .PRDATA(M_PRDATA[gi]), .PREADY(M_PREADY[gi]), .PSLVERR(M_PSLVERR[gi]),
      .setup_cnt_o(slv_setup_cnt[gi]), .complete_cnt_o(slv_comp_cnt[gi]), .abort_cnt_o(slv_abort_cnt[gi])
    );
  end

  // checker
  apb_icn_checker #(
    .N_SLAVES(N_SLAVES), .ADDR_WIDTH(ADDR_WIDTH), .DATA_WIDTH(DATA_WIDTH),
    .BASE_MAP(BASE_MAP), .SIZE_MAP(SIZE_MAP),
    .ERR_ON_UNMAPPED(ERR_ON_UNMAPPED), .GATE_UNSELECTED(GATE_UNSELECTED),
    .TIMEOUT_CYCLES(TIMEOUT_CYCLES), .CSR_EN(CSR_EN), .TIMEOUT_WIDTH(TIMEOUT_WIDTH),
    .REG_SLICE(REG_SLICE)
  ) u_chk (
    .PCLK(PCLK), .PRESETn(PRESETn), .warm_rstn_i(warm_rstn_i),
    .S_PSEL(S_PSEL), .S_PENABLE(S_PENABLE), .S_PWRITE(S_PWRITE), .S_PADDR(S_PADDR),
    .S_PWDATA(S_PWDATA), .S_PSTRB(S_PSTRB), .S_PPROT(S_PPROT),
    .S_PRDATA(S_PRDATA), .S_PREADY(S_PREADY), .S_PSLVERR(S_PSLVERR),
    .M_PSEL(M_PSEL), .M_PENABLE(M_PENABLE), .M_PWRITE(M_PWRITE), .M_PADDR(M_PADDR),
    .M_PWDATA(M_PWDATA), .M_PSTRB(M_PSTRB), .M_PPROT(M_PPROT),
    .M_PRDATA(M_PRDATA), .M_PREADY(M_PREADY), .M_PSLVERR(M_PSLVERR),
    .decerr_o(decerr_o), .timeout_o(timeout_o),
    .csr_timeout_thr_i(csr_thr), .csr_eoi_i(csr_eoi),
    .csr_timeout_pending_o(csr_pend), .irq_o(irq_o),
    .exp_setups_o(exp_setups)
  );

  // helpers
  string sel_test = "ALL";

  function automatic bit run(input string n);
    return (sel_test == "ALL") || (sel_test == n);
  endfunction

  function automatic logic [DATA_WIDTH-1:0] pat(input int a, input int b);
    return DATA_WIDTH'(mem_init(a + 1000, u64_t'(b)));
  endfunction

  function automatic bit is_mapped(input u64_t a);
    for (int i = 0; i < N_SLAVES; i++)
      if (a >= BASE_MAP[i] && a < (BASE_MAP[i] + SIZE_MAP[i])) return 1'b1;
    return 1'b0;
  endfunction

  // an aligned unmapped address (or ADDR_MAX_C if none found)
  function automatic u64_t unmapped_addr();
    u64_t c;
    c = 64'd0;
    if (!is_mapped(c)) return c;
    c = ADDR_MAX_C & ~u64_t'(BYTES - 1);
    if (!is_mapped(c)) return c;
    for (int i = 0; i < N_SLAVES; i++) begin
      c = BASE_MAP[i] + SIZE_MAP[i];
      if (c <= ADDR_MAX_C && !is_mapped(c)) return c;
    end
    return ADDR_MAX_C;
  endfunction

  task automatic idle(input int n);
    repeat (n) @(posedge PCLK);
  endtask

  task automatic chk_eq(input string req, input string what,
                        input logic [63:0] got, input logic [63:0] expd);
    if (got !== expd)
      tb_error(req, $sformatf("%s: got 0x%0h expected 0x%0h", what, got, expd));
  endtask

  task automatic do_xfer(input bit wr, input u64_t a,
                         input logic [DATA_WIDTH-1:0] d, input logic [BYTES-1:0] s,
                         output logic [DATA_WIDTH-1:0] r, output bit e, output int w);
    u_mst.xfer(wr, ADDR_WIDTH'(a), d, s, 3'(rnd()), r, e, w);
  endtask

  task automatic do_wr(input u64_t a, input logic [DATA_WIDTH-1:0] d,
                       input logic [BYTES-1:0] s, output bit e);
    logic [DATA_WIDTH-1:0] r; int w;
    do_xfer(1'b1, a, d, s, r, e, w);
  endtask

  task automatic do_rd(input u64_t a, output logic [DATA_WIDTH-1:0] r, output bit e);
    int w;
    do_xfer(1'b0, a, '0, '0, r, e, w);
  endtask

  // slave control helpers (NBA)
  task automatic ctl_all_reset();
    for (int i = 0; i < N_SLAVES; i++) slv_ctl[i] <= ctl_default();
  endtask

  task automatic ctl_wait(input int k, input int w);
    slv_ctl[k].use_force_wait <= 1'b1;
    slv_ctl[k].force_wait     <= 16'(w);
    slv_ctl[k].hang           <= 1'b0;
  endtask

  task automatic ctl_all_wait(input int w);
    for (int i = 0; i < N_SLAVES; i++) ctl_wait(i, w);
  endtask

  task automatic ctl_hang(input int k, input bit h);
    slv_ctl[k].hang <= h;
  endtask

  // CSR helpers: the 2 idle cycles are just for convenience in ordinary tests; the exact
  //     "threshold = value in SETUP phase" behaviour is tested in t_timeout (Q6 decision)
  task automatic set_thr(input int k, input int v);
    csr_thr[k] <= TIMEOUT_WIDTH'(v);
    idle(2);
  endtask

  task automatic set_thr_all(input int v);
    for (int k = 0; k < N_SLAVES; k++) csr_thr[k] <= TIMEOUT_WIDTH'(v);
    idle(2);
  endtask

  task automatic eoi_pulse(input logic [N_SLAVES-1:0] m);
    csr_eoi <= m;
    @(posedge PCLK);
    csr_eoi <= '0;
    @(posedge PCLK);
  endtask

  function automatic logic [N_SLAVES-1:0] onehot(input int k);
    logic [N_SLAVES-1:0] m;
    m = '0; m[k] = 1'b1;
    return m;
  endfunction

  // T_DIRECTED : REQ-VER-002 (+ REQ-DEC-001/004, REQ-RTE-001..005, REQ-APB-009)
  task automatic t_directed_rw();
    logic [DATA_WIDTH-1:0] d, r, model, nd;
    logic [BYTES-1:0]      s;
    bit e;
    u64_t a [3];
    tb_info("T_DIRECTED: first/middle/last word of every region, isolation, strobes, unaligned");
    ctl_all_reset(); idle(1);
    for (int pass = 0; pass < 2; pass++) begin
      for (int i = 0; i < N_SLAVES; i++) begin
        a[0] = BASE_MAP[i];
        a[1] = BASE_MAP[i] + SIZE_MAP[i] - BYTES;
        a[2] = BASE_MAP[i] + ((SIZE_MAP[i] / BYTES) / 2) * BYTES;
        for (int k = 0; k < 3; k++) begin
          if ((k == 1 && a[1] == a[0]) || (k == 2 && (a[2] == a[0] || a[2] == a[1]))) continue;
          d = pat(i, k);
          if (pass == 0) begin
            do_wr(a[k], d, '1, e);
            chk_eq("REQ-VER-002", $sformatf("write err slave%0d", i), e, 0);
          end
          do_rd(a[k], r, e);     // pass 1 re-reads everything: detects clobbered neighbours
          chk_eq("REQ-VER-002", $sformatf("read data slave%0d/%0d", i, k), r, d);
          chk_eq("REQ-VER-002", $sformatf("read err slave%0d/%0d", i, k), e, 0);
        end
      end
    end
    // unaligned access = word containing the address (REQ-APB-009)
    if (BYTES > 1) begin
      do_wr(BASE_MAP[0] + 1, pat(0, 77), '1, e);
      do_rd(BASE_MAP[0], r, e);                  chk_eq("REQ-APB-009", "unaligned write -> aligned read", r, pat(0, 77));
      do_rd(BASE_MAP[0] + BYTES - 1, r, e);      chk_eq("REQ-APB-009", "unaligned read", r, pat(0, 77));
    end
    // byte strobes (APB4 PSTRB pass-through)
    model = pat(0, 90);
    do_wr(BASE_MAP[0], model, '1, e);
    for (int b = 0; b < BYTES; b++) begin
      nd = pat(0, 100 + b); s = '0; s[b] = 1'b1;
      do_wr(BASE_MAP[0], nd, s, e);
      model[8*b +: 8] = nd[8*b +: 8];
      do_rd(BASE_MAP[0], r, e);
      chk_eq("REQ-APB-003", $sformatf("strobe lane %0d", b), r, model);
    end
    do_wr(BASE_MAP[0], ~model, '0, e);           // PSTRB=0 : nothing written
    do_rd(BASE_MAP[0], r, e);
    chk_eq("REQ-APB-003", "PSTRB=0 write must not change data", r, model);
  endtask

  // T_UNMAPPED : REQ-VER-004 (+ REQ-DEC-003/007, REQ-ERR-*)
  task automatic t_unmapped();
    u64_t c [$];
    logic [DATA_WIDTH-1:0] r;
    bit e, m;
    tb_info("T_UNMAPPED: below/gaps/above/boundaries +-1 byte of every region");
    ctl_all_reset(); idle(1);
    c.push_back(64'd0);
    c.push_back(ADDR_MAX_C);
    for (int i = 0; i < N_SLAVES; i++) begin
      if (BASE_MAP[i] > 0) c.push_back(BASE_MAP[i] - 1);
      c.push_back(BASE_MAP[i]);
      c.push_back(BASE_MAP[i] + SIZE_MAP[i] - 1);
      if ((BASE_MAP[i] + SIZE_MAP[i]) <= ADDR_MAX_C)           c.push_back(BASE_MAP[i] + SIZE_MAP[i]);
      if ((BASE_MAP[i] + SIZE_MAP[i] + BYTES) <= ADDR_MAX_C)   c.push_back(BASE_MAP[i] + SIZE_MAP[i] + BYTES);
    end
    foreach (c[j]) begin
      m = is_mapped(c[j]);
      do_rd(c[j], r, e);
      if (!m) begin
        chk_eq("REQ-ERR-002", $sformatf("unmapped read err @0x%0h", c[j]), e, ERR_ON_UNMAPPED);
        chk_eq("REQ-ERR-002", $sformatf("unmapped read data @0x%0h", c[j]), r, 0);
      end else chk_eq("REQ-ERR-006", $sformatf("mapped boundary read err @0x%0h", c[j]), e, 0);
      do_wr(c[j], pat(7, j), '1, e);
      if (!m) chk_eq("REQ-ERR-002", $sformatf("unmapped write err @0x%0h", c[j]), e, ERR_ON_UNMAPPED);
      else    chk_eq("REQ-ERR-006", $sformatf("mapped boundary write err @0x%0h", c[j]), e, 0);
    end
    // slaves untouched by unmapped writes: re-read first/last word of every slave
    // (the checker's memory scoreboard verifies the values)
    for (int i = 0; i < N_SLAVES; i++) begin
      do_rd(BASE_MAP[i], r, e);
      do_rd(BASE_MAP[i] + SIZE_MAP[i] - BYTES, r, e);
    end
  endtask

  // T_B2B : REQ-VER-005 (back-to-back, no idle cycles)
  task automatic t_b2b();
    logic [DATA_WIDTH-1:0] r;
    bit e; int i, j; u64_t a;
    tb_info("T_B2B: back-to-back, same slave / different slaves / mapped<->unmapped");
    ctl_all_reset(); idle(1);
    for (int k = 0; k < 8; k++) do_wr(BASE_MAP[0] + (u64_t'(k) * BYTES) % SIZE_MAP[0], pat(0, 200 + k), '1, e);
    for (int k = 0; k < 8; k++) do_rd(BASE_MAP[0] + (u64_t'(k) * BYTES) % SIZE_MAP[0], r, e);
    for (int k = 0; k < 300; k++) begin
      i = rnd() % N_SLAVES;
      a = BASE_MAP[i] + ((u64_t'(rnd()) % (SIZE_MAP[i] / BYTES)) * BYTES);
      if (rnd_bit()) do_wr(a, pat(i, k), '1, e); else do_rd(a, r, e);
      if ((k % 7) == 0) begin do_rd(unmapped_addr(), r, e); end
    end
    for (int k = 0; k < N_SLAVES; k++) begin       // strict round robin i -> i+1
      j = (k + 1) % N_SLAVES;
      do_wr(BASE_MAP[k], pat(k, 300), '1, e);
      do_rd(BASE_MAP[j], r, e);
    end
  endtask

  // T_WAITS : REQ-VER-006
  task automatic t_waits();
    logic [DATA_WIDTH-1:0] d, r; bit e; int w, wmax;
    tb_info("T_WAITS: 0..15 wait states, then long random waits");
    ctl_all_reset(); idle(1);
    if (CSR_EN) set_thr_all(0);
    wmax = (!CSR_EN && TIMEOUT_CYCLES > 0) ? ((TIMEOUT_CYCLES < 15) ? TIMEOUT_CYCLES : 15) : 15;
    for (int ws = 0; ws <= wmax; ws++) begin
      ctl_all_wait(ws); idle(1);
      for (int i = 0; i < N_SLAVES; i++) begin
        d = pat(i, 400 + ws);
        do_xfer(1'b1, BASE_MAP[i], d, '1, r, e, w);
        chk_eq("REQ-VER-006", "write waits", w, ws + SLICE_LAT);  chk_eq("REQ-VER-006", "write err", e, 0);
        do_xfer(1'b0, BASE_MAP[i], '0, '0, r, e, w);
        chk_eq("REQ-VER-006", "read waits", w, ws + SLICE_LAT);   chk_eq("REQ-VER-006", "read data", r, d);
      end
    end
    // random waits (timeouts, if armed, are handled by the checker model)
    for (int i = 0; i < N_SLAVES; i++) begin
      slv_ctl[i].use_force_wait <= 1'b0;
      slv_ctl[i].wait_min <= 16'd0;
      slv_ctl[i].wait_max <= 16'((CSR_EN || TIMEOUT_CYCLES == 0) ? 40 : TIMEOUT_CYCLES);
    end
    idle(1);
    for (int k = 0; k < 100; k++) begin
      int i2; i2 = rnd() % N_SLAVES;
      d = pat(i2, 500 + k);
      do_wr(BASE_MAP[i2], d, '1, e);
      do_rd(BASE_MAP[i2], r, e);
      chk_eq("REQ-VER-006", "random-wait read data", r, d);
    end
  endtask

  // T_PSLVERR : REQ-VER-007 (+ REQ-APB-007 stress with early PSLVERR)
  task automatic t_pslverr();
    logic [DATA_WIDTH-1:0] r, d; bit e;
    tb_info("T_PSLVERR: pass-through, PSLVERR only in completion cycle");
    ctl_all_reset(); idle(1);
    if (CSR_EN) set_thr_all(0);
    for (int i = 0; i < N_SLAVES; i++) begin
      slv_ctl[i].early_err <= 1'b1;
      slv_ctl[i].noise     <= 1'b1;
      ctl_wait(i, (!CSR_EN && TIMEOUT_CYCLES > 0 && TIMEOUT_CYCLES < 3) ? TIMEOUT_CYCLES : 3);
    end
    idle(1);
    for (int i = 0; i < N_SLAVES; i++) begin
      d = pat(i, 600);
      do_wr(BASE_MAP[i], d, '1, e);  chk_eq("REQ-ERR-006", "no error expected", e, 0);
      slv_ctl[i].err_force <= 1'b1; idle(1);
      do_wr(BASE_MAP[i], ~d, '1, e); chk_eq("REQ-ERR-006", "write PSLVERR pass-through", e, 1);
      do_rd(BASE_MAP[i], r, e);      chk_eq("REQ-ERR-006", "read PSLVERR pass-through", e, 1);
      slv_ctl[i].err_force <= 1'b0; idle(1);
      do_rd(BASE_MAP[i], r, e);      chk_eq("REQ-ERR-006", "errored write must not commit", r, d);
      chk_eq("REQ-ERR-006", "no error expected", e, 0);
    end
    // interconnect must not create errors for mapped addresses (REQ-ERR-006)
    ctl_all_reset(); idle(1);
    for (int k = 0; k < 50; k++) begin do_rd(BASE_MAP[k % N_SLAVES], r, e); chk_eq("REQ-ERR-006", "spurious error", e, 0); end
  endtask

  // T_STRB : APB4 PSTRB/PPROT pass-through with random values (REQ-VER-008)
  task automatic t_strb_prot();
    logic [DATA_WIDTH-1:0] r; bit e; int i;
    tb_info("T_STRB: random PSTRB/PPROT/PWDATA, checker compares every M port");
    ctl_all_reset(); idle(1);
    for (int k = 0; k < 400; k++) begin
      i = rnd() % N_SLAVES;
      do_wr(BASE_MAP[i] + ((u64_t'(rnd()) % (SIZE_MAP[i] / BYTES)) * BYTES),
            DATA_WIDTH'({rnd(), rnd()}), BYTES'(rnd()), e);
    end
  endtask

  // T_TIMEOUT : REQ-VER-016 / 018 (CSR_EN=1) or static TIMEOUT_CYCLES (CSR_EN=0)
  task automatic t_timeout();
    logic [DATA_WIDTH-1:0] d, r; bit e; int w, T, nk, k;
    u64_t a;
    ctl_all_reset(); idle(1);
    if (!CSR_EN) begin
      tb_info("T_TIMEOUT (CSR_EN=0): static threshold TIMEOUT_CYCLES");
      if (TIMEOUT_CYCLES > 0) begin
        T = TIMEOUT_CYCLES;
        for (int i = 0; i < N_SLAVES; i++) begin
          a = BASE_MAP[i]; d = pat(i, 700);
          ctl_wait(i, T);     idle(1);
          do_xfer(1'b1, a, d, '1, r, e, w);   chk_eq("REQ-CSR-005", "T waits ok", e, 0);  chk_eq("REQ-CSR-005", "waits", w, T + SLICE_LAT);
          do_xfer(1'b0, a, '0, '0, r, e, w);  chk_eq("REQ-CSR-005", "read data", r, d);
          ctl_wait(i, T + 1); idle(1);
          do_xfer(1'b1, a, ~d, '1, r, e, w);  chk_eq("REQ-OPT-001", "T+1 waits -> timeout err", e, 1); chk_eq("REQ-OPT-001", "waits", w, T + SLICE_LAT);
          do_xfer(1'b0, a, '0, '0, r, e, w);  chk_eq("REQ-OPT-001", "timeout rdata", r, 0);
          ctl_wait(i, 0); idle(1);
          do_rd(a, r, e);                     chk_eq("REQ-OPT-003", "write of timed-out transfer not committed", r, d);
        end
        idle(3);
        chk_eq("REQ-CSR-003", "pending must stay 0", csr_pend, 0);
        chk_eq("REQ-CSR-003", "irq must stay 0", irq_o, 0);
      end else tb_info("TIMEOUT_CYCLES=0 and CSR_EN=0: timeout disabled, nothing to test");
      return;
    end

    tb_info("T_TIMEOUT (CSR_EN=1): per-endpoint thresholds, pending, irq, EOI");
    T  = 3;
    nk = (N_SLAVES > 8) ? 8 : N_SLAVES;
    for (int kk = 0; kk <= nk; kk++) begin
      k = (kk == nk) ? (N_SLAVES - 1) : kk;
      a = BASE_MAP[k]; d = pat(k, 710 + kk);
      set_thr(k, T);
      // exactly T wait states -> normal completion
      ctl_wait(k, T); idle(1);
      do_xfer(1'b1, a, d, '1, r, e, w);   chk_eq("REQ-CSR-005", "T waits: err", e, 0);  chk_eq("REQ-CSR-005", "T waits: count", w, T + SLICE_LAT);
      do_xfer(1'b0, a, '0, '0, r, e, w);  chk_eq("REQ-CSR-005", "T waits: data", r, d);
      idle(2);
      chk_eq("REQ-CSR-009", "no pending without timeout", csr_pend[k], 0);
      // T+1 wait states -> timeout
      ctl_wait(k, T + 1); idle(1);
      do_xfer(1'b1, a, ~d, '1, r, e, w);  chk_eq("REQ-OPT-001", "write timeout err", e, 1); chk_eq("REQ-OPT-001", "waits", w, T + SLICE_LAT);
      do_xfer(1'b0, a, '0, '0, r, e, w);  chk_eq("REQ-OPT-001", "read timeout err", e, 1);  chk_eq("REQ-OPT-001", "read data=0", r, 0);
      idle(3);
      chk_eq("REQ-CSR-009", "pending set (sticky)", csr_pend[k], 1);
      chk_eq("REQ-CSR-010", "irq_o high", irq_o, 1);
      // interconnect recovers; the timed-out write was not committed
      ctl_wait(k, 0); idle(1);
      do_rd(a, r, e);                     chk_eq("REQ-OPT-003", "recovery + no commit", r, d);
      chk_eq("REQ-CSR-013", "transfer to pending endpoint works", e, 0);
      chk_eq("REQ-CSR-009", "pending still sticky", csr_pend[k], 1);
      // EOI of another endpoint must not clear it
      if (N_SLAVES > 1) begin
        eoi_pulse(onehot((k + 1) % N_SLAVES));
        chk_eq("REQ-CSR-011", "EOI only clears its own endpoint", csr_pend[k], 1);
      end
      eoi_pulse(onehot(k));
      chk_eq("REQ-CSR-011", "EOI clears pending", csr_pend[k], 0);
      chk_eq("REQ-CSR-010", "irq_o low after EOI", irq_o, 0);
      eoi_pulse(onehot(k));               // EOI without pending: no side effect
      chk_eq("REQ-CSR-011", "EOI w/o pending", csr_pend, 0);
      // T=0 disables the timeout
      set_thr(k, 0);
      ctl_wait(k, 60); idle(1);
      do_xfer(1'b1, a, d, '1, r, e, w);   chk_eq("REQ-CSR-005", "T=0: never times out", e, 0); chk_eq("REQ-CSR-005", "T=0: waits", w, 60 + SLICE_LAT);
      idle(2);
      chk_eq("REQ-CSR-005", "T=0: no pending", csr_pend, 0);
      ctl_wait(k, 0); idle(1);
    end

    if (N_SLAVES >= 2) begin
      tb_info("T_TIMEOUT: independent thresholds, multiple pending");
      set_thr(0, 2); set_thr(1, 5);
      ctl_wait(0, 3); ctl_wait(1, 3); idle(1);
      do_xfer(1'b1, BASE_MAP[0], pat(0, 1), '1, r, e, w);  chk_eq("REQ-CSR-004", "ep0 T=2, 3 waits -> timeout", e, 1);
      do_xfer(1'b1, BASE_MAP[1], pat(1, 1), '1, r, e, w);  chk_eq("REQ-CSR-004", "ep1 T=5, 3 waits -> ok", e, 0);
      ctl_wait(1, 6); idle(1);
      do_xfer(1'b1, BASE_MAP[1], pat(1, 2), '1, r, e, w);  chk_eq("REQ-CSR-004", "ep1 T=5, 6 waits -> timeout", e, 1);
      idle(3);
      chk_eq("REQ-CSR-010", "multiple pending", csr_pend[1:0], 2'b11);
      eoi_pulse(onehot(1));
      chk_eq("REQ-CSR-010", "irq still high (ep0 pending)", irq_o, 1);
      eoi_pulse(onehot(0));
      chk_eq("REQ-CSR-010", "irq low", irq_o, 0);
      ctl_wait(0, 0); ctl_wait(1, 0); set_thr(0, 0); set_thr(1, 0);
    end

    // Q6 decision: the threshold is the value present in the SETUP phase of the transfer
    // (S-port SETUP for REG_SLICE=0, M-port SETUP = 1 cycle later for REG_SLICE=1);
    // a change after that applies to the next transfer.
    tb_info("T_TIMEOUT: threshold taken exactly in the SETUP phase");
    set_thr(0, 0); ctl_wait(0, 5); idle(1);
    @(posedge PCLK);
    // (a) value becomes visible in the very SETUP cycle -> applies to this transfer
    if (!REG_SLICE) begin
      csr_thr[0] <= TIMEOUT_WIDTH'(2);
      do_xfer(1'b1, BASE_MAP[0], pat(0, 6), '1, r, e, w);
    end else begin
      fork
        do_xfer(1'b1, BASE_MAP[0], pat(0, 6), '1, r, e, w);
        begin @(posedge PCLK); csr_thr[0] <= TIMEOUT_WIDTH'(2); end  // visible in M-port SETUP (ST_SETUP)
      join
    end
    chk_eq("REQ-CSR-006", "threshold visible in SETUP applies (timeout)", e, 1);
    idle(3); eoi_pulse(onehot(0));
    set_thr(0, 0); idle(1);
    @(posedge PCLK);
    // (b) value becomes visible only in the first M-port ACCESS cycle -> must NOT apply
    fork
      do_xfer(1'b1, BASE_MAP[0], pat(0, 7), '1, r, e, w);
      begin repeat (REG_SLICE ? 2 : 1) @(posedge PCLK); csr_thr[0] <= TIMEOUT_WIDTH'(2); end
    join
    chk_eq("REQ-CSR-006", "threshold changed after SETUP does not apply (no timeout)", e, 0);
    set_thr(0, 0); ctl_wait(0, 3); idle(1);
    @(posedge PCLK);
    // (c) change during transfer A applies to the immediately following transfer B (back-to-back)
    fork
      do_xfer(1'b1, BASE_MAP[0], pat(0, 8), '1, r, e, w);
      begin repeat (REG_SLICE ? 3 : 2) @(posedge PCLK); csr_thr[0] <= TIMEOUT_WIDTH'(2); end
    join
    chk_eq("REQ-CSR-006", "transfer A keeps old threshold (0)", e, 0);
    do_xfer(1'b1, BASE_MAP[0], pat(0, 9), '1, r, e, w);
    chk_eq("REQ-CSR-006", "transfer B (b2b) uses the new threshold", e, 1);
    idle(3); eoi_pulse(onehot(0));
    set_thr(0, 0); ctl_wait(0, 0); idle(1);

    // threshold changed while a transfer is running only affects the NEXT transfer (REQ-CSR-006)
    tb_info("T_TIMEOUT: threshold change during a running transfer");
    set_thr(0, 3); ctl_hang(0, 1'b1); idle(1);
    @(posedge PCLK);
    fork
      do_xfer(1'b1, BASE_MAP[0], pat(0, 3), '1, r, e, w);
      begin repeat (3) @(posedge PCLK); csr_thr[0] <= '0; end   // disable mid-transfer: must NOT matter
    join
    chk_eq("REQ-CSR-006", "old threshold applies (timeout)", e, 1);
    idle(3); eoi_pulse(onehot(0));
    ctl_hang(0, 1'b0); set_thr(0, 0); ctl_wait(0, 6); idle(1);
    @(posedge PCLK);
    fork
      do_xfer(1'b1, BASE_MAP[0], pat(0, 4), '1, r, e, w);
      begin repeat (3) @(posedge PCLK); csr_thr[0] <= TIMEOUT_WIDTH'(2); end  // arm mid-transfer: must NOT matter
    join
    chk_eq("REQ-CSR-006", "old threshold (0) applies (no timeout)", e, 0);
    set_thr(0, 0); ctl_wait(0, 0); idle(1);

    // EOI in the very cycle of the timeout: event must not be lost (REQ-CSR-012)
    tb_info("T_TIMEOUT: EOI asserted in the timeout cycle");
    T = 3;
    set_thr(0, T); ctl_hang(0, 1'b1); idle(1);
    @(posedge PCLK);
    fork
      do_xfer(1'b1, BASE_MAP[0], pat(0, 5), '1, r, e, w);
      begin
        repeat (T + 1 + (REG_SLICE ? 1 : 0)) @(posedge PCLK);  // effective in M-port ACCESS cycle T+1 = timeout cycle
        csr_eoi <= onehot(0);
        @(posedge PCLK);
        csr_eoi <= '0;
      end
    join
    idle(3);
    chk_eq("REQ-CSR-012", "timeout coincident with EOI keeps pending=1", csr_pend[0], 1);
    eoi_pulse(onehot(0));
    chk_eq("REQ-CSR-011", "pending cleared", csr_pend[0], 0);
    ctl_hang(0, 1'b0); set_thr(0, 0); idle(1);
  endtask

  // T_WARM : REQ-VER-017 (phase x length x target x endpoint behaviour)
  typedef enum int {PH_IDLE = 0, PH_SETUP = 1, PH_ACC1 = 2, PH_ACCW = 3} phase_e;

  task automatic warm_case(input phase_e ph, input int len, input u64_t a, input bit wr,
                           input bit ep_x, input bit ep_hang);
    int off, exp_w, w;
    logic [DATA_WIDTH-1:0] d, r, old;
    bit e, mp;
    mp  = is_mapped(a);
    // Unmapped transfers always complete in 0 wait states (REQ-ERR-002), so PH_ACCW is unreachable.
    if (!mp && ph == PH_ACCW) return;
    off = 0;
    case (ph)
      PH_SETUP: off = 0;
      PH_ACC1 : off = 1;
      PH_ACCW : off = 3;
      default : off = 0;
    endcase
    // REG_SLICE=0: terminates combinational in ACCESS -> exp_w = (off==0) ? 0 : off-1
    // REG_SLICE=1: PH_SETUP stays ST_IDLE (exp_w=0); PH_ACC1/PH_ACCW register error into ST_RESP (+1 cycle -> exp_w=off)
    exp_w = (off == 0) ? 0 : (REG_SLICE ? off : (off - 1));
    old = pat(4, 1);
    ctl_all_reset(); idle(1);
    if (mp) begin do_wr(a, old, '1, e); end
    for (int i = 0; i < N_SLAVES; i++) begin
      if (ep_hang)        slv_ctl[i].hang <= 1'b1;
      else if (ph == PH_ACCW) begin slv_ctl[i].use_force_wait <= 1'b1; slv_ctl[i].force_wait <= 16'd8; end
    end
    @(posedge PCLK);
    if (ph == PH_IDLE) begin
      warm_rstn_i <= 1'b0; if (ep_x) slv_xmode <= '1;
      repeat (len) @(posedge PCLK);
      warm_rstn_i <= 1'b1; slv_xmode <= '0;
      idle(2);
    end else begin
      d = pat(3, len + off);
      fork
        do_xfer(wr, a, d, '1, r, e, w);
        begin
          repeat (off) @(posedge PCLK);
          warm_rstn_i <= 1'b0; if (ep_x) slv_xmode <= '1;
          repeat (len) @(posedge PCLK);
          warm_rstn_i <= 1'b1; slv_xmode <= '0;
        end
      join
      chk_eq("REQ-WRM-005", $sformatf("error response ph=%0d len=%0d wr=%0b", ph, len, wr), e, 1);
      if (!wr) chk_eq("REQ-WRM-005", "PRDATA=0 on terminated read", r, 0);
      chk_eq("REQ-WRM-005", $sformatf("completion cycle ph=%0d (waits)", ph), w, exp_w);
      idle(2);
    end
    // endpoint must not have been written / interconnect must work again (REQ-WRM-010)
    ctl_all_reset(); idle(1);
    if (mp && wr && ph != PH_IDLE) begin
      do_rd(a, r, e);
      chk_eq("REQ-WRM-003", "write terminated by warm reset must not reach the endpoint", r, old);
    end
    d = pat(5, len + off);
    do_wr(BASE_MAP[0], d, '1, e);  chk_eq("REQ-WRM-010", "write after warm reset", e, 0);
    do_rd(BASE_MAP[0], r, e);      chk_eq("REQ-WRM-010", "read after warm reset", r, d);
  endtask

  task automatic t_warm();
    u64_t tg [3];
    logic [DATA_WIDTH-1:0] r; bit e; int w;
    tb_info("T_WARM: warm_rstn_i at idle/SETUP/ACCESS/wait, 1 and 3 cycles, mapped/unmapped, X/hang endpoints");
    tg[0] = BASE_MAP[0];
    tg[1] = BASE_MAP[N_SLAVES-1];
    tg[2] = unmapped_addr();
    if (CSR_EN) set_thr_all(0);
    // make a pending bit first: warm reset must NOT clear it (REQ-WRM-008, REQ-VER-019)
    if (CSR_EN) begin
      set_thr(0, 2); ctl_wait(0, 5); idle(1);
      do_xfer(1'b1, BASE_MAP[0], pat(0, 9), '1, r, e, w);
      set_thr(0, 0); ctl_wait(0, 0); idle(3);
      chk_eq("REQ-CSR-009", "pending created", csr_pend[0], 1);
    end
    for (int p = 0; p < 4; p++)
      for (int l = 0; l < 2; l++)
        for (int t = 0; t < 3; t++)
          for (int wr = 0; wr < 2; wr++)
            for (int x = 0; x < 2; x++)
              for (int h = 0; h < 2; h++)
                warm_case(phase_e'(p), (l == 0) ? 1 : 3, tg[t], bit'(wr), bit'(x), bit'(h));
    if (CSR_EN) begin
      chk_eq("REQ-WRM-008", "pending survives warm reset", csr_pend[0], 1);
      chk_eq("REQ-WRM-008", "irq_o survives warm reset", irq_o, 1);
      // internal timeout counter cleared by warm reset (REQ-WRM-008)
      set_thr(0, 4); ctl_hang(0, 1'b1); idle(1);
      @(posedge PCLK);
      fork
        do_xfer(1'b1, BASE_MAP[0], pat(0, 11), '1, r, e, w);
        begin repeat (3) @(posedge PCLK); warm_rstn_i <= 1'b0; @(posedge PCLK); warm_rstn_i <= 1'b1; end
      join
      ctl_hang(0, 1'b0); ctl_wait(0, 4); idle(2);
      do_xfer(1'b1, BASE_MAP[0], pat(0, 12), '1, r, e, w);
      chk_eq("REQ-WRM-008", "counter restarted: T waits still ok after warm reset", e, 0);
      ctl_wait(0, 5); idle(2);
      do_xfer(1'b1, BASE_MAP[0], pat(0, 13), '1, r, e, w);
      chk_eq("REQ-WRM-008", "timeout exactly at T+1 after warm reset", e, 1);
      idle(3);
      eoi_pulse('1);
      chk_eq("REQ-CSR-011", "pending cleared by EOI", csr_pend, 0);
      set_thr(0, 0); ctl_wait(0, 0); idle(1);
    end
  endtask

  // T_WARM_ORDER : Core sequence (leaf first, then interconnect) and reverse
  task automatic t_warm_order();
    logic [DATA_WIDTH-1:0] d, r; bit e; int w;
    tb_info("T_WARM_ORDER: endpoint reset before / after / overlapping interconnect warm reset");
    ctl_all_reset(); if (CSR_EN) set_thr_all(0);
    for (int ord = 0; ord < 3; ord++) begin
      @(posedge PCLK);
      case (ord)
        0: begin   // leaf first, then interconnect with the master transferring
             slv_rstn <= '0; idle(3); slv_rstn <= '1; idle(2);
             fork
               do_xfer(1'b1, BASE_MAP[0], pat(0, 20), '1, r, e, w);
               begin warm_rstn_i <= 1'b0; repeat (2) @(posedge PCLK); warm_rstn_i <= 1'b1; end
             join
           end
        1: begin   // interconnect first; endpoints still in reset while master transfers
             fork
               do_xfer(1'b0, BASE_MAP[0], '0, '0, r, e, w);
               begin warm_rstn_i <= 1'b0; slv_rstn <= '0; repeat (3) @(posedge PCLK); warm_rstn_i <= 1'b1; end
             join
             idle(2); slv_rstn <= '1; idle(2);
           end
        default: begin   // overlap
             fork
               do_xfer(1'b1, BASE_MAP[N_SLAVES-1], pat(1, 21), '1, r, e, w);
               begin
                 warm_rstn_i <= 1'b0; @(posedge PCLK);
                 slv_rstn <= '0; repeat (2) @(posedge PCLK);
                 slv_rstn <= '1; repeat (2) @(posedge PCLK);
                 warm_rstn_i <= 1'b1;
               end
             join
             idle(2);
           end
      endcase
      chk_eq("REQ-WRM-005", "master not hung / error response", e, 1);
      d = pat(6, ord);
      do_wr(BASE_MAP[0], d, '1, e);  chk_eq("REQ-WRM-010", "write after sequence", e, 0);
      do_rd(BASE_MAP[0], r, e);      chk_eq("REQ-WRM-010", "read after sequence", r, d);
    end
  endtask

  // T_PRESET : PRESETn clears pending/irq; PRESETn has priority over warm reset
  task automatic t_preset();
    logic [DATA_WIDTH-1:0] r; bit e; int w;
    tb_info("T_PRESET: PRESETn (and PRESETn+warm) clears pending/irq");
    ctl_all_reset(); idle(1);
    if (!CSR_EN) begin
      PRESETn <= 1'b0; idle(3); PRESETn <= 1'b1; idle(3);
      return;
    end
    for (int v = 0; v < 2; v++) begin
      set_thr(0, 2); ctl_wait(0, 4); idle(1);
      do_xfer(1'b1, BASE_MAP[0], pat(0, 30), '1, r, e, w);
      set_thr(0, 0); ctl_wait(0, 0); idle(3);
      chk_eq("REQ-CSR-009", "pending set", csr_pend[0], 1);
      PRESETn <= 1'b0; if (v == 1) warm_rstn_i <= 1'b0;
      idle(3);
      PRESETn <= 1'b1; warm_rstn_i <= 1'b1; idle(3);
      chk_eq("REQ-CSR-009", "pending cleared by PRESETn", csr_pend, 0);
      chk_eq("REQ-WRM-012", "irq cleared by PRESETn", irq_o, 0);
    end
  endtask

  // T_RANDOM : REQ-VER-003 (random addr/data/dir/strb/prot/waits/errors/gaps,
  //            random thresholds, EOI, and random warm resets in flight)
  bit rand_warm_en = 1'b0;

  initial begin : rand_warm_thread
    forever begin
      @(posedge PCLK);
      if (rand_warm_en && (rnd() % 120) == 0) begin
        int len; bit x;
        len = 1 + int'(rnd() % 3);
        x   = rnd_bit();
        warm_rstn_i <= 1'b0; if (x) slv_xmode <= '1;
        repeat (len) @(posedge PCLK);
        warm_rstn_i <= 1'b1; slv_xmode <= '0;
      end
    end
  end

  function automatic u64_t pick_addr();
    u64_t a, base, size; int i, cls;
    cls  = rnd() % 100;
    i    = rnd() % N_SLAVES;
    base = BASE_MAP[i]; size = SIZE_MAP[i];
    if (cls < 50)       a = base + ((u64_t'(rnd()) % (size / BYTES)) * BYTES);
    else if (cls < 62)  a = rnd_bit() ? base : (base + size - BYTES);
    else if (cls < 77) begin
      case (rnd() % 4)
        0:       a = base - 1;
        1:       a = base + size;
        2:       a = base + size - 1;
        default: a = base;
      endcase
    end else if (cls < 95) a = {rnd(), rnd()} & ADDR_MAX_C;
    else                   a = unmapped_addr();
    if (BYTES > 1 && (rnd() % 10) == 0) a = a | u64_t'(rnd() % BYTES);
    return a & ADDR_MAX_C;
  endfunction

  task automatic randomize_slaves();
    int cap;
    cap = (CSR_EN || TIMEOUT_CYCLES == 0) ? 20 : (TIMEOUT_CYCLES + 2);
    for (int i = 0; i < N_SLAVES; i++) begin
      slv_ctl_t c; int m;
      c = ctl_default();
      c.noise       = 1'b1;
      c.early_err   = rnd_bit();
      c.idle_pready = 2'(rnd() % 3);
      m = rnd() % 5;
      case (m)
        0: ;
        1: begin c.wait_min = 16'd0; c.wait_max = 16'd3; end
        2: begin c.wait_min = 16'd0; c.wait_max = 16'd12; end
        3: begin c.use_force_wait = 1'b1; c.force_wait = 16'(rnd() % 6); end
        default: begin c.wait_min = 16'd0; c.wait_max = 16'(cap); end
      endcase
      if ((rnd() % 4) == 0) c.err_pct = 8'd15;
      slv_ctl[i] <= c;
    end
  endtask

  task automatic t_random(input int n);
    logic [DATA_WIDTH-1:0] r, d; bit e, wr; int w, g; u64_t a;
    tb_info($sformatf("T_RANDOM: %0d transfers (seed %0d)", n, SEED));
    rand_warm_en = 1'b1;
    for (int t = 0; t < n; t++) begin
      if ((t % 25) == 0) begin randomize_slaves(); end
      a  = pick_addr();
      wr = rnd_bit();
      d  = DATA_WIDTH'({rnd(), rnd()});
      do_xfer(wr, a, d, (rnd() % 4 == 0) ? '1 : BYTES'(rnd()), r, e, w);
      g = rnd() % 10;
      if (g == 4 || g == 5)  idle(1);
      else if (g == 6)       idle(2 + int'(rnd() % 4));
      else if (g >= 7) begin
        idle(6 + int'(rnd() % 15));
        if (CSR_EN && (rnd() % 3) == 0) begin
          if (rnd_bit()) csr_thr[rnd() % N_SLAVES] <= (rnd_bit()) ? '0 : TIMEOUT_WIDTH'(1 + rnd() % 8);
          else           csr_eoi <= rnd_bit() ? N_SLAVES'(rnd()) : onehot(int'(rnd() % N_SLAVES));
          @(posedge PCLK); csr_eoi <= '0; idle(3);
        end
      end
    end
    rand_warm_en = 1'b0;
    idle(10);
  endtask

  // T_REG_SLICE : dedicated REG_SLICE=1 scenarios (latency, B2B, warm per-state)
  task automatic t_reg_slice();
    logic [DATA_WIDTH-1:0] d, r, old;
    bit e; int w;
    u64_t a0, a1, au;
    tb_info("T_REG_SLICE: +2 cycle latency, zero-bubble B2B, warm reset in ST_SETUP/ST_ACCESS/ST_RESP");
    ctl_all_reset(); idle(1);
    if (CSR_EN) set_thr_all(0);
    a0 = BASE_MAP[0];
    a1 = BASE_MAP[N_SLAVES-1];
    au = unmapped_addr();

    // 1. Exact 0-wait slave latency = 2 S-port wait cycles (+2 reg slice cycles)
    d = pat(9, 1);
    do_xfer(1'b1, a0, d, '1, r, e, w);
    chk_eq("REG_SLICE", "0-wait write latency", w, 2);
    chk_eq("REG_SLICE", "0-wait write err", e, 0);
    do_xfer(1'b0, a0, '0, '0, r, e, w);
    chk_eq("REG_SLICE", "0-wait read latency", w, 2);
    chk_eq("REG_SLICE", "0-wait read data", r, d);
    chk_eq("REG_SLICE", "0-wait read err", e, 0);

    // 2. Unmapped transfer latency = 2 S-port wait cycles (ST_SETUP -> ST_ACCESS -> ST_RESP)
    do_xfer(1'b0, au, '0, '0, r, e, w);
    chk_eq("REG_SLICE", "unmapped read latency", w, 2);
    chk_eq("REG_SLICE", "unmapped read err", e, ERR_ON_UNMAPPED);
    chk_eq("REG_SLICE", "unmapped read data", r, 0);

    // 3. Zero-bubble back-to-back across ST_RESP -> ST_IDLE -> ST_SETUP (W->R, R->W, diff slaves, unmapped)
    do_wr(a0, pat(9, 10), '1, e);
    do_wr(a1, pat(9, 11), '1, e);
    do_rd(a0, r, e); chk_eq("REG_SLICE", "b2b read a0", r, pat(9, 10));
    do_rd(au, r, e); chk_eq("REG_SLICE", "b2b unmapped", e, ERR_ON_UNMAPPED);
    do_rd(a1, r, e); chk_eq("REG_SLICE", "b2b read a1", r, pat(9, 11));

    // 4. Warm reset during ST_RESP (cycle 3 of a 0-wait read): response already registered, must complete cleanly!
    old = pat(9, 20);
    do_wr(a0, old, '1, e);
    @(posedge PCLK);
    fork
      do_xfer(1'b0, a0, '0, '0, r, e, w);
      begin
        repeat (3) @(posedge PCLK);   // cycle 0: S-SETUP, 1: ST_SETUP, 2: ST_ACCESS (slave ready), 3: ST_RESP
        warm_rstn_i <= 1'b0;
        @(posedge PCLK);
        warm_rstn_i <= 1'b1;
      end
    join
    chk_eq("REG_SLICE", "warm in ST_RESP keeps registered rdata", r, old);
    chk_eq("REG_SLICE", "warm in ST_RESP keeps registered err=0", e, 0);
    chk_eq("REG_SLICE", "warm in ST_RESP waits", w, 2);
    idle(2);

    // 5. Warm reset during ST_ACCESS cycle 0 (cycle 2 of a 0-wait write): slave must abort, master gets error!
    @(posedge PCLK);
    fork
      do_xfer(1'b1, a0, ~old, '1, r, e, w);
      begin
        repeat (2) @(posedge PCLK);   // cycle 2 = ST_ACCESS cycle 0
        warm_rstn_i <= 1'b0;
        @(posedge PCLK);
        warm_rstn_i <= 1'b1;
      end
    join
    chk_eq("REG_SLICE", "warm in ST_ACCESS0 returns err=1", e, 1);
    chk_eq("REG_SLICE", "warm in ST_ACCESS0 waits", w, 2);
    idle(2);
    do_rd(a0, r, e);
    chk_eq("REG_SLICE", "warm in ST_ACCESS0 must not commit write", r, old);
  endtask

  // main
  int unsigned seed_v;
  string list_missing [$];

  task automatic end_of_test_checks();
    string req_cov [$];
    idle(30);
    for (int i = 0; i < N_SLAVES; i++)
      chk_eq("REQ-APB-002", $sformatf("SETUP phases seen by slave%0d vs expected", i), slv_setup_cnt[i], exp_setups[i]);
    req_cov = '{"wait_0", "unmapped_read", "unmapped_write", "b2b_same_slave", "b2b_diff_slave",
                "slverr_passthrough", "warm_phase_idle", "warm_phase_setup", "warm_phase_acc_nowait",
                "warm_phase_acc_wait", "warm_setup_released_before_acc", "unaligned_access", "decerr_pulse"};
    if (BYTES == 1) begin
      for (int i = 0; i < req_cov.size(); i++) if (req_cov[i] == "unaligned_access") req_cov.delete(i);
    end
    if (CSR_EN || TIMEOUT_CYCLES > 0) begin
      req_cov.push_back("timeout_event");
      if (CSR_EN) begin req_cov.push_back("multiple_pending"); req_cov.push_back("irq_high");
                        req_cov.push_back("eoi_without_pending"); end
    end
    if (sel_test == "ALL")
      foreach (req_cov[i]) if (!cov_seen(req_cov[i])) tb_warn("COVERAGE", {"not hit: ", req_cov[i]});
    $display("---------------- functional coverage counters ----------------");
    foreach (cov_cnt[k]) $display("  %-45s %0d", k, cov_cnt[k]);
    $display("--------------------------------------------------------------");
    $display("master transfers: %0d (error responses: %0d)", u_mst.n_xfers, u_mst.n_err_resp);
    $display("==== TB SUMMARY: errors=%0d warnings=%0d ====", n_error, n_warn);
    if (n_error == 0) $display("TB RESULT: PASS");
    else              $display("TB RESULT: FAIL");
  endtask

  initial begin : main
    int unsigned nr;
    if ((MAP_MODE == 1) && (N_SLAVES != 4 || ADDR_WIDTH != 32))
      $fatal(1, "MAP_MODE=1 (spec 5.4 example) needs N_SLAVES=4 and ADDR_WIDTH=32");
    for (int i = 0; i < N_SLAVES; i++) begin
      if ((BASE_MAP[i] + SIZE_MAP[i]) > (ADDR_MAX_C + 64'd1))
        $fatal(1, "generated address map does not fit ADDR_WIDTH (slave %0d); increase ADDR_WIDTH/lower N_SLAVES", i);
    end
    if (!$value$plusargs("TEST=%s", sel_test)) sel_test = "ALL";
    if (!$value$plusargs("SEED=%d", seed_v))  seed_v = SEED;
    if (!$value$plusargs("NRAND=%d", nr))     nr = NRAND;
    rng_seed(seed_v);

    // reset (master keeps PSEL=0, REQ assumption 11.1)
    repeat (4) @(posedge PCLK);
    PRESETn <= 1'b1;
    idle(4);

    if (run("DIRECTED"))   t_directed_rw();
    if (run("UNMAPPED"))   t_unmapped();
    if (run("B2B"))        t_b2b();
    if (run("WAITS"))      t_waits();
    if (run("PSLVERR"))    t_pslverr();
    if (run("STRB"))       t_strb_prot();
    if (run("TIMEOUT"))    t_timeout();
    if (run("WARM"))       t_warm();
    if (run("WARM_ORDER")) t_warm_order();
    if (run("PRESET"))     t_preset();
    if (REG_SLICE && run("REG_SLICE")) t_reg_slice();
    if (run("RANDOM"))     begin ctl_all_reset(); if (CSR_EN) set_thr_all(0); t_random(int'(nr)); end

    end_of_test_checks();
    $finish;
  end

  // global watchdog
  initial begin : watchdog
    #(64'd2_000_000_000);
    $fatal(1, "TB watchdog expired");
  end

endmodule
