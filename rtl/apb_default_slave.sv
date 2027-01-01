// Module: apb_default_slave
// Description: Default Slave for unmapped APB addresses
module apb_default_slave #(
  parameter int unsigned DATA_WIDTH      = 32,
  parameter bit          ERR_ON_UNMAPPED = 1'b1
) (
  input  logic [1:0]            slv_state_i,
  input  logic                  no_hit_eff_i,
  input  logic                  warm_rstn_active_i,
  output logic [DATA_WIDTH-1:0] D_PRDATA,
  output logic                  D_PREADY,
  output logic                  D_PSLVERR,
  output logic                  decerr_o
);

  localparam logic [1:0] ST_ACCESS = 2'b10;

  assign D_PRDATA  = '0;
  assign D_PREADY  = 1'b1;
  assign D_PSLVERR = ERR_ON_UNMAPPED & no_hit_eff_i & (slv_state_i == ST_ACCESS);
  assign decerr_o  = (slv_state_i == ST_ACCESS) & no_hit_eff_i & ~warm_rstn_active_i;

endmodule : apb_default_slave
