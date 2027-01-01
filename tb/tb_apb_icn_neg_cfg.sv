// tb_apb_icn_neg_cfg.sv - REQ-VER-011 : every violation of REQ-CFG-002 must be
// rejected at ELABORATION. Select ONE case with +define+NEG_<CASE>.
// run_sim.sh -> "neg" loops over all cases and expects elaboration to FAIL
// (NEG_NONE is the positive control and must elaborate).
// Each case violates exactly one rule.
module tb_apb_icn_neg_cfg;
  logic clk = 1'b0;

`ifdef NEG_NONE      // valid reference configuration
  localparam int N = 1, AW = 8, DW = 32;
  localparam longint unsigned BASE [N] = '{64'h10};
  localparam longint unsigned SIZE [N] = '{64'h10};
`elsif NEG_N33       // N_SLAVES out of 1..32
  localparam int N = 33, AW = 12, DW = 32;
  localparam longint unsigned BASE [N] = '{0,4,8,12,16,20,24,28,32,36,40,44,48,52,56,60,64,
                                           68,72,76,80,84,88,92,96,100,104,108,112,116,120,124,128};
  localparam longint unsigned SIZE [N] = '{default: 4};
`elsif NEG_DW64      // DATA_WIDTH not in {8,16,32}
  localparam int N = 1, AW = 8, DW = 64;
  localparam longint unsigned BASE [N] = '{64'h0};
  localparam longint unsigned SIZE [N] = '{64'h10};
`elsif NEG_AW1       // ADDR_WIDTH < 2
  localparam int N = 1, AW = 1, DW = 8;
  localparam longint unsigned BASE [N] = '{64'h0};
  localparam longint unsigned SIZE [N] = '{64'h1};
`elsif NEG_AW33      // ADDR_WIDTH > 32
  localparam int N = 1, AW = 33, DW = 32;
  localparam longint unsigned BASE [N] = '{64'h0};
  localparam longint unsigned SIZE [N] = '{64'h10};
`elsif NEG_SIZE_NP2  // size not a power of two
  localparam int N = 1, AW = 8, DW = 32;
  localparam longint unsigned BASE [N] = '{64'h0};
  localparam longint unsigned SIZE [N] = '{64'hC};
`elsif NEG_SIZE_SMALL // size < DATA_WIDTH/8
  localparam int N = 1, AW = 8, DW = 32;
  localparam longint unsigned BASE [N] = '{64'h0};
  localparam longint unsigned SIZE [N] = '{64'h2};
`elsif NEG_ALIGN     // base not aligned to size
  localparam int N = 1, AW = 8, DW = 32;
  localparam longint unsigned BASE [N] = '{64'h8};
  localparam longint unsigned SIZE [N] = '{64'h10};
`elsif NEG_OOR       // region beyond 2**ADDR_WIDTH
  localparam int N = 1, AW = 8, DW = 32;
  localparam longint unsigned BASE [N] = '{64'h0};
  localparam longint unsigned SIZE [N] = '{64'h200};
`elsif NEG_OVERLAP   // overlapping regions
  localparam int N = 2, AW = 8, DW = 32;
  localparam longint unsigned BASE [N] = '{64'h00, 64'h10};
  localparam longint unsigned SIZE [N] = '{64'h20, 64'h10};
`else
  $error("select a case with +define+NEG_<CASE>");
`endif

  logic [N-1:0] m_pready = '1, m_pslverr = '0;
  logic [N-1:0][DW-1:0] m_prdata = '0;

  apb_interconnect_1toN #(
    .N_SLAVES(N), .ADDR_WIDTH(AW), .DATA_WIDTH(DW),
    .SLV_BASE_ADDR(BASE), .SLV_ADDR_SIZE(SIZE)
  ) dut (
    .PCLK(clk), .PRESETn(1'b1), .warm_rstn_i(1'b1),
    .S_PSEL(1'b0), .S_PENABLE(1'b0), .S_PWRITE(1'b0), .S_PADDR('0), .S_PWDATA('0),
    .S_PSTRB('0), .S_PPROT('0),
    .M_PRDATA(m_prdata), .M_PREADY(m_pready), .M_PSLVERR(m_pslverr),
    .csr_timeout_thr_i('0), .csr_eoi_i('0)
  );
endmodule
