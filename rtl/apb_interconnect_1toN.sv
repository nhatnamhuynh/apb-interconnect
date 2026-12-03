module apb_interconnect_1toN #(
  parameter int unsigned N_SLAVES    = 4,
  parameter int unsigned ADDR_WIDTH  = 32,
  parameter int unsigned DATA_WIDTH  = 32,
  parameter longint unsigned SLV_BASE_ADDR [N_SLAVES] = '{default: 0},
  parameter longint unsigned SLV_ADDR_SIZE [N_SLAVES] = '{default: 0},
  parameter bit          ERR_ON_UNMAPPED   = 1'b1,
  parameter bit          GATE_UNSELECTED   = 1'b0,
  parameter int unsigned TIMEOUT_CYCLES    = 0,
  parameter bit          CSR_EN            = 1'b1,
  parameter int unsigned TIMEOUT_WIDTH     = 16,
  parameter bit          REG_SLICE         = 1'b0
) (
  input  logic                                     PCLK,
  input  logic                                     PRESETn,
  input  logic                                     warm_rstn_i,

  // S port: nối tới APB master / bridge
  input  logic                                     S_PSEL,
  input  logic                                     S_PENABLE,
  input  logic                                     S_PWRITE,
  input  logic [ADDR_WIDTH-1:0]                    S_PADDR,
  input  logic [DATA_WIDTH-1:0]                    S_PWDATA,
  input  logic [DATA_WIDTH/8-1:0]                  S_PSTRB,     // APB4
  input  logic [2:0]                               S_PPROT,     // APB4
  output logic [DATA_WIDTH-1:0]                    S_PRDATA,
  output logic                                     S_PREADY,
  output logic                                     S_PSLVERR,

  // M ports: nối tới N APB slave
  output logic [N_SLAVES-1:0]                      M_PSEL,
  output logic [N_SLAVES-1:0]                      M_PENABLE,
  output logic [N_SLAVES-1:0]                      M_PWRITE,
  output logic [N_SLAVES-1:0][ADDR_WIDTH-1:0]      M_PADDR,
  output logic [N_SLAVES-1:0][DATA_WIDTH-1:0]      M_PWDATA,
  output logic [N_SLAVES-1:0][DATA_WIDTH/8-1:0]    M_PSTRB,     // APB4
  output logic [N_SLAVES-1:0][2:0]                 M_PPROT,     // APB4
  input  logic [N_SLAVES-1:0][DATA_WIDTH-1:0]      M_PRDATA,
  input  logic [N_SLAVES-1:0]                      M_PREADY,
  input  logic [N_SLAVES-1:0]                      M_PSLVERR,

  // Sideband
  output logic                                     decerr_o,
  output logic                                     timeout_o,

  // CSR interface (CSR_EN=1): nối tới APB CSR block
  input  logic [N_SLAVES-1:0][TIMEOUT_WIDTH-1:0]   csr_timeout_thr_i,
  input  logic [N_SLAVES-1:0]                      csr_eoi_i,
  output logic [N_SLAVES-1:0]                      csr_timeout_pending_o,

  // Interrupt
  output logic                                     irq_o
);

// Internal signals
logic [N_SLAVES-1:0]        hit;
logic                       no_hit;
logic [DATA_WIDTH-1:0]      D_PRDATA;
logic                       D_PREADY;
logic                       D_PSLVERR;
logic [TIMEOUT_WIDTH-1:0]   thr;
logic                       timeout;

// WARM RESET
logic warm_rstn_reg;
logic warm_rstn_active;

assign warm_rstn_active = (~warm_rstn_i) || warm_rstn_reg;

always_ff@(posedge PCLK or negedge PRESETn) begin : warm_reset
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

//  ADDRESS DECODER
localparam int unsigned OFFSET_BITS = $clog2(DATA_WIDTH/8);
logic [ADDR_WIDTH-1:0]  aligned_paddr;

assign aligned_paddr = (OFFSET_BITS > 0)?{S_PADDR[ADDR_WIDTH-1:OFFSET_BITS], {OFFSET_BITS{1'b0}}}:S_PADDR;

generate
    for (genvar i = 0; i < N_SLAVES; i = i + 1) begin : addr_comp
        always_comb begin
            if (aligned_paddr >= SLV_BASE_ADDR[i] && aligned_paddr < SLV_BASE_ADDR[i] + SLV_ADDR_SIZE[i])begin
                hit[i] = 1'b1;
            end else begin
                hit[i] = 1'b0;
            end
        end
    end
endgenerate

assign no_hit = ~(|hit) & S_PSEL;

//  REQUEST FAN-OUT
generate
    for (genvar i = 0; i < N_SLAVES; i = i + 1) begin : fanout
        always_comb begin
            M_PSEL[i] = hit[i] & S_PSEL & warm_rstn_i;
            M_PENABLE[i] = M_PSEL[i] & S_PENABLE;
            M_PADDR[i] = (GATE_UNSELECTED && ~M_PSEL[i])?'0:S_PADDR;
            M_PWRITE[i] = (GATE_UNSELECTED && ~M_PSEL[i])?'0:S_PWRITE;
            M_PWDATA[i] = (GATE_UNSELECTED && ~M_PSEL[i])?'0:S_PWDATA;
            M_PSTRB[i] = (GATE_UNSELECTED && ~M_PSEL[i])?'0:S_PSTRB;
            M_PPROT[i] = (GATE_UNSELECTED && ~M_PSEL[i])?'0:S_PPROT;
        end
    end
endgenerate

//  DEFAULT SLAVE
assign D_PRDATA = '0;
assign D_PREADY = 1'b1;
assign D_PSLVERR = ERR_ON_UNMAPPED & no_hit & S_PSEL & S_PENABLE;

//  MUX RESPONSE
always_comb begin : data
    S_PRDATA = D_PRDATA & {DATA_WIDTH{no_hit}};
    for (int i = 0; i < N_SLAVES; i = i + 1) begin
        S_PRDATA |= M_PRDATA[i] & {DATA_WIDTH{M_PSEL[i]}};
    end
    if (warm_rstn_active || timeout) begin
        S_PRDATA = '0;
    end
    S_PRDATA &= {DATA_WIDTH{S_PSEL}};
end

always_comb begin : ready
    S_PREADY = D_PREADY & no_hit;
    for (int i = 0; i < N_SLAVES; i = i + 1) begin
        S_PREADY |= M_PREADY[i] & M_PSEL[i];
    end
    if (warm_rstn_active || timeout) begin
        S_PREADY = 1'b1;
    end
    S_PREADY |= ~S_PSEL;
end

always_comb begin : error
    S_PSLVERR = D_PSLVERR & no_hit;
    for (int i = 0; i < N_SLAVES; i = i + 1) begin
        S_PSLVERR |= M_PSLVERR[i] & M_PSEL[i];
    end
    if (warm_rstn_active || timeout) begin
        S_PSLVERR = 1'b1;
    end
    S_PSLVERR &= S_PSEL & S_PENABLE & S_PREADY;
end

//  COUNTER
logic                       slv_selected,
                            phase_access,
                            slv_ready,
                            wait_state,
                            clr_cnt,
                            thr_en,
                            matched;
logic [TIMEOUT_WIDTH-1:0]   wait_cnt = '0;

assign slv_selected = |M_PSEL;
assign phase_access = slv_selected & S_PENABLE;
assign slv_ready    = | (M_PREADY & M_PSEL);
assign wait_state   = phase_access & ~slv_ready;
assign thr_en       = thr != '0;
assign matched      = | (wait_cnt > thr);
assign timeout      = wait_state & matched & warm_rstn_i & thr_en;

assign clr_cnt = ~phase_access | slv_ready | timeout | ~warm_rstn_i | ~thr_en;

// generate
// endgenerate

always_ff @(posedge PCLK, negedge PRESETn) begin
  if (!PRESETn) wait_cnt <= '0; 
  else if (clr_cnt) wait_cnt <= '0;
  else wait_cnt <= wait_cnt + 1'b1;
end

//  CSR INTERFACE

//  SIDEBAND SIGNAL

endmodule : apb_interconnect_1toN