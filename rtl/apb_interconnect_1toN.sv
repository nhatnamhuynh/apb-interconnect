// Module: apb_interconnect_1toN
// Description: Top-level 1-to-N APB Interconnect (hierarchical)
//   Submodules:
//     - u_warm_rst_ctrl : Warm reset latch & active flag
//     - u_addr_decoder  : Address Decoder
//     - u_req_fanout    : Request Fan-out & optional Register Slice FSM
//     - u_default_slave : Default Slave (unmapped address response)
//     - u_rsp_mux       : Response Multiplexer
//     - u_timeout_cnt   : Timeout Counter
//     - u_csr_if        : CSR Interface (threshold, pending, IRQ)
module apb_interconnect_1toN #(
  parameter int unsigned     N_SLAVES                  = 4,
  parameter int unsigned     ADDR_WIDTH                = 32,
  parameter int unsigned     DATA_WIDTH                = 32,
  parameter longint unsigned SLV_BASE_ADDR [N_SLAVES]  = '{
    64'h0000_0000,
    64'h0000_1000,
    64'h0000_2000,
    64'h0000_3000
  },
  parameter longint unsigned SLV_ADDR_SIZE [N_SLAVES]  = '{default: 64'h0000_1000},
  parameter bit              ERR_ON_UNMAPPED           = 1'b1,
  parameter bit              GATE_UNSELECTED           = 1'b0,
  parameter int unsigned     TIMEOUT_CYCLES            = 0,
  parameter bit              CSR_EN                    = 1'b1,
  parameter int unsigned     TIMEOUT_WIDTH             = 16,
  parameter bit              REG_SLICE                 = 1'b0,
  parameter string           RESET_STYLE               = "ASYNC",
  parameter int unsigned     APB_VERSION               = 4
) (
  input  logic                                   PCLK,
  input  logic                                   PRESETn,
  input  logic                                   warm_rstn_i,

  // S port: nối tới APB master / bridge
  input  logic                                   S_PSEL,
  input  logic                                   S_PENABLE,
  input  logic                                   S_PWRITE,
  input  logic [ADDR_WIDTH-1:0]                  S_PADDR,
  input  logic [DATA_WIDTH-1:0]                  S_PWDATA,
  input  logic [DATA_WIDTH/8-1:0]                S_PSTRB,     // APB4
  input  logic [2:0]                             S_PPROT,     // APB4
  output logic [DATA_WIDTH-1:0]                  S_PRDATA,
  output logic                                   S_PREADY,
  output logic                                   S_PSLVERR,

  // M ports: nối tới N APB slave
  output logic [N_SLAVES-1:0]                    M_PSEL,
  output logic [N_SLAVES-1:0]                    M_PENABLE,
  output logic [N_SLAVES-1:0]                    M_PWRITE,
  output logic [N_SLAVES-1:0][ADDR_WIDTH-1:0]    M_PADDR,
  output logic [N_SLAVES-1:0][DATA_WIDTH-1:0]    M_PWDATA,
  output logic [N_SLAVES-1:0][DATA_WIDTH/8-1:0]  M_PSTRB,     // APB4
  output logic [N_SLAVES-1:0][2:0]               M_PPROT,     // APB4
  input  logic [N_SLAVES-1:0][DATA_WIDTH-1:0]    M_PRDATA,
  input  logic [N_SLAVES-1:0]                    M_PREADY,
  input  logic [N_SLAVES-1:0]                    M_PSLVERR,

  // Sideband
  output logic                                   decerr_o,
  output logic                                   timeout_o,

  // CSR interface (CSR_EN=1): nối tới APB CSR block
  input  logic [N_SLAVES-1:0][TIMEOUT_WIDTH-1:0] csr_timeout_thr_i,
  input  logic [N_SLAVES-1:0]                    csr_eoi_i,
  output logic [N_SLAVES-1:0]                    csr_timeout_pending_o,

  // Interrupt
  output logic                                   irq_o
);

  // ELABORATION CHECK (REQ-CFG-001 / REQ-CFG-002)
  generate
    if (RESET_STYLE != "ASYNC" && RESET_STYLE != "SYNC") begin : chk_rst
      $error("REQ-CFG-002: Invalid RESET_STYLE (%s): must be \"ASYNC\" or \"SYNC\"", RESET_STYLE);
    end
    if (N_SLAVES < 1 || N_SLAVES > 32) begin : chk_nslv
      $error("REQ-CFG-002: N_SLAVES (%0d) must be in 1..32", N_SLAVES);
    end
    if (DATA_WIDTH != 8 && DATA_WIDTH != 16 && DATA_WIDTH != 32) begin : chk_dw
      $error("REQ-CFG-002: DATA_WIDTH (%0d) must be 8, 16, or 32", DATA_WIDTH);
    end
    if (ADDR_WIDTH < 2 || ADDR_WIDTH > 32) begin : chk_aw
      $error("REQ-CFG-002: ADDR_WIDTH (%0d) must be in 2..32", ADDR_WIDTH);
    end
    if (!CSR_EN && (TIMEOUT_CYCLES >= (1 << TIMEOUT_WIDTH))) begin : chk_to
      $error("REQ-CFG-002: TIMEOUT_CYCLES (%0d) overflows TIMEOUT_WIDTH (%0d)", TIMEOUT_CYCLES, TIMEOUT_WIDTH);
    end

    for (genvar i = 0; i < N_SLAVES; i++) begin : chk_slv_map
      if (SLV_ADDR_SIZE[i] < (DATA_WIDTH / 8)) begin : chk_sz_min
        $error("REQ-CFG-001/002: Slave %0d SLV_ADDR_SIZE (0x%0h) < DATA_WIDTH/8 (%0d)", i, SLV_ADDR_SIZE[i], DATA_WIDTH/8);
      end
      if ((SLV_ADDR_SIZE[i] & (SLV_ADDR_SIZE[i] - 64'd1)) != 64'd0) begin : chk_sz_pow2
        $error("REQ-CFG-001/002: Slave %0d SLV_ADDR_SIZE (0x%0h) is not a power of 2", i, SLV_ADDR_SIZE[i]);
      end
      if ((SLV_BASE_ADDR[i] & (SLV_ADDR_SIZE[i] - 64'd1)) != 64'd0) begin : chk_align
        $error("REQ-CFG-001/002: Slave %0d SLV_BASE_ADDR (0x%0h) is not aligned to SLV_ADDR_SIZE (0x%0h)", i, SLV_BASE_ADDR[i], SLV_ADDR_SIZE[i]);
      end
      if ((SLV_BASE_ADDR[i] + SLV_ADDR_SIZE[i]) > (64'd1 << ADDR_WIDTH)) begin : chk_oor
        $error("REQ-CFG-001/002: Slave %0d region [0x%0h..0x%0h) exceeds ADDR_WIDTH=%0d", i, SLV_BASE_ADDR[i], SLV_BASE_ADDR[i] + SLV_ADDR_SIZE[i], ADDR_WIDTH);
      end

      for (genvar j = i + 1; j < N_SLAVES; j++) begin : chk_overlap
        if ((SLV_BASE_ADDR[i] < (SLV_BASE_ADDR[j] + SLV_ADDR_SIZE[j])) &&
            (SLV_BASE_ADDR[j] < (SLV_BASE_ADDR[i] + SLV_ADDR_SIZE[i]))) begin : err_ovl
          $error("REQ-CFG-001/002: Slave %0d and Slave %0d address regions overlap", i, j);
        end
      end
    end
  endgenerate

  // Internal interconnect wires
  logic                     warm_rstn_active;
  logic [N_SLAVES-1:0]      hit;
  logic                     no_hit;
  logic [1:0]               slv_state;
  logic                     no_hit_eff;
  logic                     pwrite_eff;
  logic                     slv_pready;
  logic [DATA_WIDTH-1:0]    D_PRDATA;
  logic                     D_PREADY;
  logic                     D_PSLVERR;
  logic [TIMEOUT_WIDTH-1:0] thr;
  logic                     slv_selected;

  // 1. Warm Reset Controller
  (* KEEP_HIERARCHY = "YES" *)
  apb_warm_rst_ctrl #(
    .RESET_STYLE (RESET_STYLE)
  ) u_warm_rst_ctrl (
    .PCLK               (PCLK),
    .PRESETn            (PRESETn),
    .warm_rstn_i        (warm_rstn_i),
    .S_PSEL             (S_PSEL),
    .S_PENABLE          (S_PENABLE),
    .S_PREADY           (S_PREADY),
    .warm_rstn_active_o (warm_rstn_active)
  );

  // 2. Address Decoder
  (* KEEP_HIERARCHY = "YES" *)
  apb_addr_decoder #(
    .N_SLAVES      (N_SLAVES),
    .ADDR_WIDTH    (ADDR_WIDTH),
    .DATA_WIDTH    (DATA_WIDTH),
    .SLV_BASE_ADDR (SLV_BASE_ADDR),
    .SLV_ADDR_SIZE (SLV_ADDR_SIZE)
  ) u_addr_decoder (
    .S_PSEL   (S_PSEL),
    .S_PADDR  (S_PADDR),
    .hit_o    (hit),
    .no_hit_o (no_hit)
  );

  // 3. Request Fan-out (+ optional Register Slice FSM)
  (* KEEP_HIERARCHY = "YES" *)
  apb_req_fanout #(
    .N_SLAVES        (N_SLAVES),
    .ADDR_WIDTH      (ADDR_WIDTH),
    .DATA_WIDTH      (DATA_WIDTH),
    .GATE_UNSELECTED (GATE_UNSELECTED),
    .REG_SLICE       (REG_SLICE),
    .RESET_STYLE     (RESET_STYLE),
    .APB_VERSION     (APB_VERSION)
  ) u_req_fanout (
    .PCLK               (PCLK),
    .PRESETn            (PRESETn),
    .warm_rstn_active_i (warm_rstn_active),
    .S_PSEL             (S_PSEL),
    .S_PENABLE          (S_PENABLE),
    .S_PWRITE           (S_PWRITE),
    .S_PADDR            (S_PADDR),
    .S_PWDATA           (S_PWDATA),
    .S_PSTRB            (S_PSTRB),
    .S_PPROT            (S_PPROT),
    .hit_i              (hit),
    .no_hit_i           (no_hit),
    .slv_pready_i       (slv_pready),
    .timeout_i          (timeout_o),
    .slv_state_o        (slv_state),
    .no_hit_eff_o       (no_hit_eff),
    .pwrite_eff_o       (pwrite_eff),
    .M_PSEL             (M_PSEL),
    .M_PENABLE          (M_PENABLE),
    .M_PWRITE           (M_PWRITE),
    .M_PADDR            (M_PADDR),
    .M_PWDATA           (M_PWDATA),
    .M_PSTRB            (M_PSTRB),
    .M_PPROT            (M_PPROT)
  );

  // 4. Default Slave
  (* KEEP_HIERARCHY = "YES" *)
  apb_default_slave #(
    .DATA_WIDTH      (DATA_WIDTH),
    .ERR_ON_UNMAPPED (ERR_ON_UNMAPPED)
  ) u_default_slave (
    .slv_state_i        (slv_state),
    .no_hit_eff_i       (no_hit_eff),
    .warm_rstn_active_i (warm_rstn_active),
    .D_PRDATA           (D_PRDATA),
    .D_PREADY           (D_PREADY),
    .D_PSLVERR          (D_PSLVERR),
    .decerr_o           (decerr_o)
  );

  // 5. Mux Response
  (* KEEP_HIERARCHY = "YES" *)
  apb_rsp_mux #(
    .N_SLAVES    (N_SLAVES),
    .DATA_WIDTH  (DATA_WIDTH),
    .REG_SLICE   (REG_SLICE),
    .RESET_STYLE (RESET_STYLE)
  ) u_rsp_mux (
    .PCLK               (PCLK),
    .PRESETn            (PRESETn),
    .warm_rstn_active_i (warm_rstn_active),
    .timeout_i          (timeout_o),
    .slv_state_i        (slv_state),
    .S_PSEL             (S_PSEL),
    .S_PENABLE          (S_PENABLE),
    .S_PWRITE           (S_PWRITE),
    .no_hit_i           (no_hit),
    .no_hit_eff_i       (no_hit_eff),
    .pwrite_eff_i       (pwrite_eff),
    .M_PSEL             (M_PSEL),
    .M_PRDATA           (M_PRDATA),
    .M_PREADY           (M_PREADY),
    .M_PSLVERR          (M_PSLVERR),
    .D_PRDATA           (D_PRDATA),
    .D_PREADY           (D_PREADY),
    .D_PSLVERR          (D_PSLVERR),
    .S_PRDATA           (S_PRDATA),
    .S_PREADY           (S_PREADY),
    .S_PSLVERR          (S_PSLVERR),
    .slv_pready_o       (slv_pready)
  );

  // 6. Timeout Counter
  (* KEEP_HIERARCHY = "YES" *)
  apb_timeout_cnt #(
    .N_SLAVES      (N_SLAVES),
    .TIMEOUT_WIDTH (TIMEOUT_WIDTH),
    .RESET_STYLE   (RESET_STYLE)
  ) u_timeout_cnt (
    .PCLK               (PCLK),
    .PRESETn            (PRESETn),
    .warm_rstn_active_i (warm_rstn_active),
    .slv_state_i        (slv_state),
    .M_PSEL             (M_PSEL),
    .M_PREADY           (M_PREADY),
    .thr_i              (thr),
    .timeout_o          (timeout_o),
    .slv_selected_o     (slv_selected)
  );

  // 7. CSR Interface
  (* KEEP_HIERARCHY = "YES" *)
  apb_csr_if #(
    .N_SLAVES       (N_SLAVES),
    .TIMEOUT_WIDTH  (TIMEOUT_WIDTH),
    .TIMEOUT_CYCLES (TIMEOUT_CYCLES),
    .CSR_EN         (CSR_EN),
    .RESET_STYLE    (RESET_STYLE)
  ) u_csr_if (
    .PCLK                  (PCLK),
    .PRESETn               (PRESETn),
    .warm_rstn_active_i    (warm_rstn_active),
    .slv_state_i           (slv_state),
    .slv_selected_i        (slv_selected),
    .M_PSEL                (M_PSEL),
    .timeout_i             (timeout_o),
    .csr_timeout_thr_i     (csr_timeout_thr_i),
    .csr_eoi_i             (csr_eoi_i),
    .thr_o                 (thr),
    .csr_timeout_pending_o (csr_timeout_pending_o),
    .irq_o                 (irq_o)
  );

endmodule : apb_interconnect_1toN
