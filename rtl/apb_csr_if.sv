// Module: apb_csr_if
// Description: CSR Interface & Timeout Pending/IRQ logic for APB Interconnect
module apb_csr_if #(
  parameter int unsigned N_SLAVES       = 4,
  parameter int unsigned TIMEOUT_WIDTH  = 16,
  parameter int unsigned TIMEOUT_CYCLES = 0,
  parameter bit          CSR_EN         = 1'b1,
  parameter string       RESET_STYLE    = "ASYNC"
) (
  input  logic                                   PCLK,
  input  logic                                   PRESETn,
  input  logic                                   warm_rstn_active_i,
  input  logic [1:0]                             slv_state_i,
  input  logic                                   slv_selected_i,
  input  logic [N_SLAVES-1:0]                    M_PSEL,
  input  logic                                   timeout_i,

  input  logic [N_SLAVES-1:0][TIMEOUT_WIDTH-1:0] csr_timeout_thr_i,
  input  logic [N_SLAVES-1:0]                    csr_eoi_i,

  output logic [TIMEOUT_WIDTH-1:0]               thr_o,
  output logic [N_SLAVES-1:0]                    csr_timeout_pending_o,
  output logic                                   irq_o
);

  localparam logic [1:0] ST_SETUP = 2'b01;

  logic [TIMEOUT_WIDTH-1:0] thr_masked;
  logic [TIMEOUT_WIDTH-1:0] selected_thr;
  logic [TIMEOUT_WIDTH-1:0] thr_q;
  logic [N_SLAVES-1:0]      timeout_hit;
  logic [N_SLAVES-1:0]      pending_q;
  logic [N_SLAVES-1:0]      pending_d;
  logic                     phase_setup;

  always_comb begin
    thr_masked = '0;
    for (int i = 0; i < N_SLAVES; i++) begin
      thr_masked |= ({TIMEOUT_WIDTH{M_PSEL[i]}} & csr_timeout_thr_i[i]);
    end

    if (CSR_EN) begin
      selected_thr = thr_masked;
    end else begin
      selected_thr = TIMEOUT_CYCLES[TIMEOUT_WIDTH-1:0];
    end
  end

  assign phase_setup = slv_selected_i & (slv_state_i == ST_SETUP);

  generate
    if (RESET_STYLE == "ASYNC") begin : gen_thr_async
      always_ff @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn)              thr_q <= '0;
        else if (warm_rstn_active_i) thr_q <= '0;
        else if (phase_setup)      thr_q <= selected_thr;
      end
    end else begin : gen_thr_sync
      always_ff @(posedge PCLK) begin
        if (!PRESETn)              thr_q <= '0;
        else if (warm_rstn_active_i) thr_q <= '0;
        else if (phase_setup)      thr_q <= selected_thr;
      end
    end
  endgenerate

  assign thr_o = thr_q;

  always_comb begin
    for (int i = 0; i < N_SLAVES; i++) begin
      timeout_hit[i] = timeout_i & M_PSEL[i];
      pending_d[i]   = timeout_hit[i] | (pending_q[i] & ~csr_eoi_i[i]);
    end
  end

  generate
    if (RESET_STYLE == "ASYNC") begin : gen_pending_async
      always_ff @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn) pending_q <= '0;
        else          pending_q <= pending_d;
      end
    end else begin : gen_pending_sync
      always_ff @(posedge PCLK) begin
        if (!PRESETn) pending_q <= '0;
        else          pending_q <= pending_d;
      end
    end
  endgenerate

  assign csr_timeout_pending_o = pending_q & {N_SLAVES{CSR_EN}};
  assign irq_o                 = |csr_timeout_pending_o;

endmodule : apb_csr_if
