// Module: apb_addr_decoder
// Description: Address Decoder for APB Interconnect 1-to-N
module apb_addr_decoder #(
  parameter int unsigned     N_SLAVES                  = 4,
  parameter int unsigned     ADDR_WIDTH                = 32,
  parameter int unsigned     DATA_WIDTH                = 32,
  parameter longint unsigned SLV_BASE_ADDR [N_SLAVES]  = '{default: 0},
  parameter longint unsigned SLV_ADDR_SIZE [N_SLAVES]  = '{default: 0}
) (
  input  logic                  S_PSEL,
  input  logic [ADDR_WIDTH-1:0] S_PADDR,
  output logic [N_SLAVES-1:0]   hit_o,
  output logic                  no_hit_o
);

  localparam int unsigned OFFSET_BITS = $clog2(DATA_WIDTH / 8);

  logic [ADDR_WIDTH-1:0] aligned_paddr;
  assign aligned_paddr = (S_PADDR >> OFFSET_BITS) << OFFSET_BITS;

  generate
    for (genvar i = 0; i < N_SLAVES; i = i + 1) begin : addr_comp
      always_comb begin
        if (S_PSEL && (aligned_paddr >= SLV_BASE_ADDR[i]) &&
            (aligned_paddr < (SLV_BASE_ADDR[i] + SLV_ADDR_SIZE[i]))) begin
          hit_o[i] = 1'b1;
        end else begin
          hit_o[i] = 1'b0;
        end
      end
    end
  endgenerate

  assign no_hit_o = ~(|hit_o) & S_PSEL;

endmodule : apb_addr_decoder
