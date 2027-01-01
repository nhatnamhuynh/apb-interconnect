// Module: apb_timeout_cnt
// Description: Timeout Counter for APB Interconnect 1-to-N
module apb_timeout_cnt #(
  parameter int unsigned N_SLAVES      = 4,
  parameter int unsigned TIMEOUT_WIDTH = 16,
  parameter string       RESET_STYLE   = "ASYNC"
) (
  input  logic                     PCLK,
  input  logic                     PRESETn,
  input  logic                     warm_rstn_active_i,
  input  logic [1:0]               slv_state_i,
  input  logic [N_SLAVES-1:0]      M_PSEL,
  input  logic [N_SLAVES-1:0]      M_PREADY,
  input  logic [TIMEOUT_WIDTH-1:0] thr_i,
  output logic                     timeout_o,
  output logic                     slv_selected_o
);

  localparam logic [1:0] ST_ACCESS = 2'b10;

  logic                     slv_selected;
  logic                     phase_access;
  logic                     slv_ready;
  logic                     wait_state;
  logic                     clr_cnt;
  logic                     thr_en;
  logic                     matched;
  logic [TIMEOUT_WIDTH-1:0] wait_cnt;

  assign slv_selected   = |M_PSEL;
  assign slv_selected_o = slv_selected;
  assign phase_access   = slv_selected & (slv_state_i == ST_ACCESS);
  assign slv_ready      = |(M_PREADY & M_PSEL);
  assign wait_state     = phase_access & ~slv_ready;
  assign thr_en         = (thr_i != '0);
  assign matched        = (wait_cnt >= thr_i);
  assign timeout_o      = wait_state & matched & ~warm_rstn_active_i & thr_en;

  assign clr_cnt        = ~phase_access | slv_ready | timeout_o | warm_rstn_active_i | ~thr_en;

  generate
    if (RESET_STYLE == "ASYNC") begin : gen_cnt_async
      always_ff @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn)     wait_cnt <= '0;
        else if (clr_cnt) wait_cnt <= '0;
        else              wait_cnt <= wait_cnt + 1'b1;
      end
    end else begin : gen_cnt_sync
      always_ff @(posedge PCLK) begin
        if (!PRESETn)     wait_cnt <= '0;
        else if (clr_cnt) wait_cnt <= '0;
        else              wait_cnt <= wait_cnt + 1'b1;
      end
    end
  endgenerate

endmodule : apb_timeout_cnt
