// Module: apb_req_fanout
// Description: APB Request Fan-out with optional Register Slice FSM
module apb_req_fanout #(
  parameter int unsigned N_SLAVES        = 4,
  parameter int unsigned ADDR_WIDTH      = 32,
  parameter int unsigned DATA_WIDTH      = 32,
  parameter bit          GATE_UNSELECTED = 1'b0,
  parameter bit          REG_SLICE       = 1'b0,
  parameter string       RESET_STYLE     = "ASYNC",
  parameter int unsigned APB_VERSION     = 4
) (
  input  logic                                  PCLK,
  input  logic                                  PRESETn,
  input  logic                                  warm_rstn_active_i,

  // Master-side request
  input  logic                                  S_PSEL,
  input  logic                                  S_PENABLE,
  input  logic                                  S_PWRITE,
  input  logic [ADDR_WIDTH-1:0]                 S_PADDR,
  input  logic [DATA_WIDTH-1:0]                 S_PWDATA,
  input  logic [DATA_WIDTH/8-1:0]               S_PSTRB,
  input  logic [2:0]                            S_PPROT,

  // From Address Decoder / Mux / Counter
  input  logic [N_SLAVES-1:0]                   hit_i,
  input  logic                                  no_hit_i,
  input  logic                                  slv_pready_i,
  input  logic                                  timeout_i,

  // Internal state & effective request info
  output logic [1:0]                            slv_state_o,
  output logic                                  no_hit_eff_o,
  output logic                                  pwrite_eff_o,

  // Slave-side fan-out request
  output logic [N_SLAVES-1:0]                   M_PSEL,
  output logic [N_SLAVES-1:0]                   M_PENABLE,
  output logic [N_SLAVES-1:0]                   M_PWRITE,
  output logic [N_SLAVES-1:0][ADDR_WIDTH-1:0]   M_PADDR,
  output logic [N_SLAVES-1:0][DATA_WIDTH-1:0]   M_PWDATA,
  output logic [N_SLAVES-1:0][DATA_WIDTH/8-1:0] M_PSTRB,
  output logic [N_SLAVES-1:0][2:0]              M_PPROT
);

  typedef enum logic [1:0] {
    ST_IDLE   = 2'b00,
    ST_SETUP  = 2'b01,
    ST_ACCESS = 2'b10,
    ST_RESP   = 2'b11
  } apb_state_e;

  apb_state_e              slv_state;
  logic [N_SLAVES-1:0]     hit_eff;
  logic                    no_hit_eff;
  logic [ADDR_WIDTH-1:0]   paddr_eff;
  logic                    pwrite_eff;
  logic [DATA_WIDTH-1:0]   pwdata_eff;
  logic [DATA_WIDTH/8-1:0] pstrb_eff;
  logic [2:0]              pprot_eff;

  logic [N_SLAVES-1:0]     hit_q;
  logic                    no_hit_q;
  logic [ADDR_WIDTH-1:0]   paddr_q;
  logic                    pwrite_q;
  logic [DATA_WIDTH-1:0]   pwdata_q;
  logic [DATA_WIDTH/8-1:0] pstrb_q;
  logic [2:0]              pprot_q;

  // FSM
  generate
    if (REG_SLICE == 0) begin : gen_fsm_comb
      always_comb begin
        if (S_PSEL && ~S_PENABLE)      slv_state = ST_SETUP;
        else if (S_PSEL && S_PENABLE)  slv_state = ST_ACCESS;
        else                           slv_state = ST_IDLE;
      end
    end else begin : gen_fsm_reg
      if (RESET_STYLE == "ASYNC") begin : gen_fsm_async
        always_ff @(posedge PCLK or negedge PRESETn) begin
          if (~PRESETn) begin
            slv_state <= ST_IDLE;
          end else begin
            case (slv_state)
              ST_IDLE: begin
                if (S_PSEL && ~S_PENABLE && ~warm_rstn_active_i) begin
                  slv_state <= ST_SETUP;
                end
              end
              ST_SETUP: begin
                if (warm_rstn_active_i) slv_state <= ST_RESP;
                else                    slv_state <= ST_ACCESS;
              end
              ST_ACCESS: begin
                if (warm_rstn_active_i)                            slv_state <= ST_RESP;
                else if ((slv_pready_i || no_hit_eff) || timeout_i) slv_state <= ST_RESP;
              end
              ST_RESP: begin
                slv_state <= ST_IDLE;
              end
              default: slv_state <= ST_IDLE;
            endcase
          end
        end
      end else begin : gen_fsm_sync
        always_ff @(posedge PCLK) begin
          if (~PRESETn) begin
            slv_state <= ST_IDLE;
          end else begin
            case (slv_state)
              ST_IDLE: begin
                if (S_PSEL && ~S_PENABLE && ~warm_rstn_active_i) begin
                  slv_state <= ST_SETUP;
                end
              end
              ST_SETUP: begin
                if (warm_rstn_active_i) slv_state <= ST_RESP;
                else                    slv_state <= ST_ACCESS;
              end
              ST_ACCESS: begin
                if (warm_rstn_active_i)                            slv_state <= ST_RESP;
                else if ((slv_pready_i || no_hit_eff) || timeout_i) slv_state <= ST_RESP;
              end
              ST_RESP: begin
                slv_state <= ST_IDLE;
              end
              default: slv_state <= ST_IDLE;
            endcase
          end
        end
      end
    end
  endgenerate

  // Request latch (optional REG_SLICE)
  generate
    if (REG_SLICE == 0) begin : gen_req_comb
      always_comb begin
        hit_eff    = hit_i;
        no_hit_eff = no_hit_i;
        paddr_eff  = S_PADDR;
        pwrite_eff = S_PWRITE;
        pwdata_eff = S_PWDATA;
        pstrb_eff  = S_PSTRB;
        pprot_eff  = S_PPROT;
      end
    end else begin : gen_req_reg
      if (RESET_STYLE == "ASYNC") begin : gen_req_async
        always_ff @(posedge PCLK or negedge PRESETn) begin
          if (~PRESETn) begin
            hit_q    <= '0;
            no_hit_q <= '0;
            paddr_q  <= '0;
            pwrite_q <= '0;
            pwdata_q <= '0;
            pstrb_q  <= '0;
            pprot_q  <= '0;
          end else if (slv_state == ST_IDLE) begin
            if (S_PSEL && ~S_PENABLE && ~warm_rstn_active_i) begin
              hit_q    <= hit_i;
              no_hit_q <= no_hit_i;
              paddr_q  <= S_PADDR;
              pwrite_q <= S_PWRITE;
              pwdata_q <= S_PWDATA;
              pstrb_q  <= S_PSTRB;
              pprot_q  <= S_PPROT;
            end
          end
        end
      end else begin : gen_req_sync
        always_ff @(posedge PCLK) begin
          if (~PRESETn) begin
            hit_q    <= '0;
            no_hit_q <= '0;
            paddr_q  <= '0;
            pwrite_q <= '0;
            pwdata_q <= '0;
            pstrb_q  <= '0;
            pprot_q  <= '0;
          end else if (slv_state == ST_IDLE) begin
            if (S_PSEL && ~S_PENABLE && ~warm_rstn_active_i) begin
              hit_q    <= hit_i;
              no_hit_q <= no_hit_i;
              paddr_q  <= S_PADDR;
              pwrite_q <= S_PWRITE;
              pwdata_q <= S_PWDATA;
              pstrb_q  <= S_PSTRB;
              pprot_q  <= S_PPROT;
            end
          end
        end
      end

      always_comb begin
        hit_eff    = hit_q;
        no_hit_eff = no_hit_q;
        paddr_eff  = paddr_q;
        pwrite_eff = pwrite_q;
        pwdata_eff = pwdata_q;
        pstrb_eff  = pstrb_q;
        pprot_eff  = pprot_q;
      end
    end
  endgenerate

  // Fan-out to N slaves
  generate
    for (genvar i = 0; i < N_SLAVES; i = i + 1) begin : fanout
      always_comb begin
        M_PSEL[i]    = hit_eff[i] & ((slv_state == ST_SETUP) || (slv_state == ST_ACCESS)) & ~warm_rstn_active_i;
        M_PENABLE[i] = M_PSEL[i] & (slv_state == ST_ACCESS);
        M_PADDR[i]   = (GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : paddr_eff;
        M_PWRITE[i]  = (GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pwrite_eff;
        M_PWDATA[i]  = (GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pwdata_eff;
        M_PSTRB[i]   = (APB_VERSION == 3) ? '0 : ((GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pstrb_eff);
        M_PPROT[i]   = (APB_VERSION == 3) ? '0 : ((GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pprot_eff);
      end
    end
  endgenerate

  assign slv_state_o  = slv_state;
  assign no_hit_eff_o = no_hit_eff;
  assign pwrite_eff_o = pwrite_eff;

endmodule : apb_req_fanout
