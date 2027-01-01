// Module: apb_warm_rst_ctrl
// Description: Warm reset latch & active flag for APB Interconnect 1-to-N
module apb_warm_rst_ctrl #(
  parameter string RESET_STYLE = "ASYNC"
) (
  input  logic PCLK,
  input  logic PRESETn,
  input  logic warm_rstn_i,
  input  logic S_PSEL,
  input  logic S_PENABLE,
  input  logic S_PREADY,
  output logic warm_rstn_active_o
);

  logic warm_rstn_reg;

  assign warm_rstn_active_o = (~warm_rstn_i) || warm_rstn_reg;

  generate
    if (RESET_STYLE == "ASYNC") begin : warm_rstn_async
      always_ff @(posedge PCLK or negedge PRESETn) begin : warm_reset
        if (~PRESETn) begin
          warm_rstn_reg <= 1'b0;
        end else begin
          if (S_PSEL && ~warm_rstn_i && ~S_PENABLE) begin
            warm_rstn_reg <= 1'b1;
          end else if (~S_PSEL || (S_PSEL && S_PREADY && S_PENABLE)) begin
            warm_rstn_reg <= 1'b0;
          end
        end
      end
    end else begin : warm_rstn_sync
      always_ff @(posedge PCLK) begin : warm_reset
        if (~PRESETn) begin
          warm_rstn_reg <= 1'b0;
        end else begin
          if (S_PSEL && ~warm_rstn_i && ~S_PENABLE) begin
            warm_rstn_reg <= 1'b1;
          end else if (~S_PSEL || (S_PSEL && S_PREADY && S_PENABLE)) begin
            warm_rstn_reg <= 1'b0;
          end
        end
      end
    end
  endgenerate

endmodule : apb_warm_rst_ctrl
