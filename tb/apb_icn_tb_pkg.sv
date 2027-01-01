// apb_icn_tb_pkg.sv  -  common types/helpers for the APB Interconnect 1-to-N TB
// Spec: APB-ICN-1N-RS-001 v0.2
package apb_icn_tb_pkg;
  timeunit 1ns; timeprecision 1ps;

  localparam int MAX_SLAVES = 32;
  typedef longint unsigned u64_t;
  typedef u64_t            map_t [MAX_SLAVES];

  // Slave-model control (packed => can be driven with NBA from the test)
  typedef struct packed {
    logic        hang;            // never assert PREADY in ACCESS
    logic        err_force;       // transfers whose SETUP is seen while 1 finish with PSLVERR=1
    logic        noise;           // random PRDATA/PSLVERR/PREADY when not completing
    logic        early_err;       // PSLVERR=1 outside the completion cycle (REQ-APB-007 stress)
    logic        wr_garbage;      // drive garbage on PRDATA during writes (REQ-RSP-005 stress)
    logic        use_force_wait;  // 1: wait states = force_wait
    logic [1:0]  idle_pready;     // PREADY when idle: 0 -> 0, 1 -> 1, 2 -> random
    logic [7:0]  err_pct;         // % of transfers answered with PSLVERR=1
    logic [15:0] force_wait;
    logic [15:0] wait_min;
    logic [15:0] wait_max;
  } slv_ctl_t;

  function automatic slv_ctl_t ctl_default();
    slv_ctl_t c;
    c = '0;
    c.wr_garbage = 1'b1;
    return c;
  endfunction

  // Reporting / coverage counters (shared by every module)
  int unsigned n_error = 0;
  int unsigned n_warn  = 0;
  int unsigned cov_cnt [string];
  localparam int unsigned MAX_PRINT = 100;

  function automatic void tb_error(input string req, input string msg);
    n_error++;
    if (n_error <= MAX_PRINT)
      $display("[%0t] ** ERROR ** [%s] %s", $time, req, msg);
    else if (n_error == MAX_PRINT + 1)
      $display("[%0t] ** further errors suppressed **", $time);
  endfunction

  // Warnings are used for "Should" requirements
  function automatic void tb_warn(input string req, input string msg);
    n_warn++;
    if (n_warn <= MAX_PRINT)
      $display("[%0t] ** WARN  ** [%s] %s", $time, req, msg);
  endfunction

  function automatic void tb_info(input string msg);
    $display("[%0t] INFO  %s", $time, msg);
  endfunction

  function automatic void cov_hit(input string name);
    if (!cov_cnt.exists(name)) cov_cnt[name] = 0;
    cov_cnt[name] = cov_cnt[name] + 1;
  endfunction

  function automatic bit cov_seen(input string name);
    return cov_cnt.exists(name);
  endfunction

  // Deterministic RNG (xorshift32) - same sequence on every simulator
  int unsigned rng_state = 32'h1234_5678;

  function automatic void rng_seed(input int unsigned s);
    rng_state = (s == 0) ? 32'hDEAD_BEEF : s;
  endfunction

  function automatic int unsigned rnd();
    rng_state = rng_state ^ (rng_state << 13);
    rng_state = rng_state ^ (rng_state >> 17);
    rng_state = rng_state ^ (rng_state << 5);
    return rng_state;
  endfunction

  function automatic bit rnd_bit();
    return ((rnd() & 32'h1) != 0);
  endfunction

  // Address map generator (config-sweep friendly)
  //   mode 0 : region i has size BYTES << (i%3); a hole is left after every
  //            even-index region; 2*BYTES gap below region 0 (+ MAP_START)
  //   mode 1 : example of spec section 5.4 (N=4, ADDR_WIDTH=32)
  function automatic map_t gen_size_map(input int n, input int data_width, input int mode);
    map_t m;
    u64_t bytes;
    bytes = u64_t'(data_width / 8);
    for (int i = 0; i < MAX_SLAVES; i++) m[i] = 64'd0;
    if (mode == 1) begin
      m[0] = 64'h1000; m[1] = 64'h1000; m[2] = 64'h0800; m[3] = 64'h1_0000;
    end else begin
      for (int i = 0; i < n; i++) m[i] = bytes << (i % 3);
    end
    return m;
  endfunction

  function automatic map_t gen_base_map(input int n, input int data_width,
                                        input u64_t start, input int mode);
    map_t m, s;
    u64_t bytes, cur;
    bytes = u64_t'(data_width / 8);
    s = gen_size_map(n, data_width, mode);
    for (int i = 0; i < MAX_SLAVES; i++) m[i] = 64'd0;
    if (mode == 1) begin
      m[0] = 64'h4000_0000; m[1] = 64'h4000_1000; m[2] = 64'h4000_2000; m[3] = 64'h4001_0000;
    end else begin
      cur = start + 2 * bytes;
      for (int i = 0; i < n; i++) begin
        cur  = (cur + s[i] - 64'd1) & ~(s[i] - 64'd1);   // align up to size
        m[i] = cur;
        cur  = cur + s[i];
        if ((i % 2) == 0) cur = cur + bytes;             // leave a hole
      end
    end
    return m;
  endfunction

  // Deterministic initial content of slave memories (slave idx, word index)
  function automatic logic [63:0] mem_init(input int idx, input u64_t word);
    logic [63:0] h;
    h = (word + 64'd1) * 64'h9E37_79B9_7F4A_7C15;
    h = h ^ (u64_t'(idx + 1) * 64'h0000_0100_0000_01B3);
    h = h ^ (h >> 29);
    return h;
  endfunction

endpackage
