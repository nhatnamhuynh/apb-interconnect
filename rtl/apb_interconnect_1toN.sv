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
  parameter bit          REG_SLICE         = 1'b0,
  parameter string RESET_STYLE = "ASYNC",
  parameter int unsigned APB_VERSION       = 4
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

// ELABORATION CHECK
generate
  if (RESET_STYLE != "ASYNC" && RESET_STYLE != "SYNC") begin
    $error("Invalid RESET_STYLE (%s): must be \"ASYNC\" or \"SYNC\"", RESET_STYLE);
  end


endgenerate

// WARM RESET
logic warm_rstn_reg;
logic warm_rstn_active;

assign warm_rstn_active = (~warm_rstn_i) || warm_rstn_reg;

generate
  if (RESET_STYLE == "ASYNC") begin: warm_rstn_async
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
  end else begin: warm_rstn_sync
    always_ff@(posedge PCLK) begin: warm_reset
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

// always_ff@(posedge PCLK or negedge PRESETn) begin : warm_reset
//     if (~PRESETn) begin
//         warm_rstn_reg <= 1'b0;
//     end else begin
//         if (S_PSEL && ~warm_rstn_i && ~S_PENABLE) begin
//             warm_rstn_reg <= 1'b1;
//         end else if (~S_PSEL || (S_PSEL && S_PREADY && S_PENABLE)) begin
//             warm_rstn_reg <= 1'b0;
//         end
//     end
// end 

// FSM
typedef enum logic [1:0]{
    ST_IDLE = 2'b00,
    ST_SETUP = 2'b01,
    ST_ACCESS = 2'b10,
    ST_RESP   = 2'b11
} apb_state_e;

apb_state_e                 slv_state;

logic [N_SLAVES-1:0]        hit_eff;
logic                       no_hit_eff;
logic [ADDR_WIDTH-1:0]      paddr_eff;
logic                       pwrite_eff;
logic [DATA_WIDTH-1:0]      pwdata_eff;
logic [DATA_WIDTH/8-1:0]    pstrb_eff;
logic [2:0]                 pprot_eff;

logic [N_SLAVES-1:0]        hit_q;
logic                       no_hit_q;
logic [ADDR_WIDTH-1:0]      paddr_q;
logic                       pwrite_q;
logic [DATA_WIDTH-1:0]      pwdata_q;
logic [DATA_WIDTH/8-1:0]    pstrb_q;
logic [2:0]                 pprot_q;

logic [DATA_WIDTH-1:0] slv_prdata;
logic                  slv_pready;
logic                  slv_pslverr;

logic [DATA_WIDTH-1:0] prdata_d,  prdata_q;
logic                  pslverr_d, pslverr_q;

generate 
    if (REG_SLICE == 0) begin
        always_comb begin
            if (S_PSEL && ~S_PENABLE) slv_state = ST_SETUP;
            else if (S_PSEL && S_PENABLE) slv_state = ST_ACCESS;
            else slv_state = ST_IDLE;
        end
    end
    
    else begin
        if (RESET_STYLE == "ASYNC") begin
            always_ff@(posedge PCLK or negedge PRESETn) begin
                if (~PRESETn) begin
                    slv_state <= ST_IDLE;
                end
            
                else case (slv_state)
                    ST_IDLE: begin
                        if (S_PSEL && ~S_PENABLE && ~warm_rstn_active) begin
                            slv_state <= ST_SETUP;  
                        end
                    end
                    
                    ST_SETUP: begin
                        if (warm_rstn_active) slv_state <= ST_RESP;
                        else slv_state <= ST_ACCESS;
                    end
                    
                    ST_ACCESS: begin
                        if (warm_rstn_active) slv_state <= ST_RESP;
                        else if ((slv_pready || no_hit_eff) || timeout_o) slv_state <= ST_RESP;
                    end
                    
                    ST_RESP: begin
                        slv_state <= ST_IDLE;
                    end
                    
                    default: slv_state <= ST_IDLE;
                endcase
            end
        end
        else begin
            always_ff@(posedge PCLK) begin
                if (~PRESETn) begin 
                    slv_state <= ST_IDLE;
                end
                
                else case (slv_state)
                    ST_IDLE: begin
                        if (S_PSEL && ~S_PENABLE && ~warm_rstn_active) begin
                            slv_state <= ST_SETUP;  
                        end
                    end
                    
                    ST_SETUP: begin
                        if (warm_rstn_active) slv_state <= ST_RESP;
                        else slv_state <= ST_ACCESS;
                    end
                    
                    ST_ACCESS: begin
                        if (warm_rstn_active) slv_state <= ST_RESP;
                        else if ((slv_pready || no_hit_eff) || timeout_o) slv_state <= ST_RESP;
                    end
                    
                    ST_RESP: begin
                        slv_state <= ST_IDLE;
                    end
                    
                    default: slv_state <= ST_IDLE;
                endcase
            end
        end
    end 
endgenerate

//  ADDRESS DECODER
localparam int unsigned OFFSET_BITS = $clog2(DATA_WIDTH / 8);
logic [ADDR_WIDTH-1:0] aligned_paddr;
assign aligned_paddr = (S_PADDR >> OFFSET_BITS) << OFFSET_BITS;

generate
    for (genvar i = 0; i < N_SLAVES; i = i + 1) begin : addr_comp
        always_comb begin
            if (S_PSEL && aligned_paddr >= SLV_BASE_ADDR[i] && aligned_paddr < SLV_BASE_ADDR[i] + SLV_ADDR_SIZE[i])begin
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
    if (REG_SLICE == 0) begin
        always_comb begin
            hit_eff = hit;
            no_hit_eff = no_hit;
            paddr_eff = S_PADDR;
            pwrite_eff = S_PWRITE;
            pwdata_eff = S_PWDATA;
            pstrb_eff = S_PSTRB;
            pprot_eff = S_PPROT;
        end
    end
    
    else begin
        if (RESET_STYLE == "ASYNC") begin
            always_ff@(posedge PCLK or negedge PRESETn) begin
                if (~PRESETn) begin
                    hit_q <= '0;   
                    no_hit_q <= '0;
                    paddr_q <= '0;
                    pwrite_q <= '0;
                    pwdata_q <= '0;
                    pstrb_q <= '0;
                    pprot_q <= '0;  
                end
            
                else if (slv_state == ST_IDLE) begin
                    if (S_PSEL && ~S_PENABLE && ~warm_rstn_active) begin
                        hit_q <= hit;   
                        no_hit_q <= no_hit;
                        paddr_q <= S_PADDR;
                        pwrite_q <= S_PWRITE;
                        pwdata_q <= S_PWDATA;
                        pstrb_q <= S_PSTRB;
                        pprot_q <= S_PPROT;     
                    end
                end
            end
        end
        else begin
            always_ff@(posedge PCLK) begin
                if (~PRESETn) begin
                    hit_q <= '0;   
                    no_hit_q <= '0;
                    paddr_q <= '0;
                    pwrite_q <= '0;
                    pwdata_q <= '0;
                    pstrb_q <= '0;
                    pprot_q <= '0;  
                end
                
                else if (slv_state == ST_IDLE) begin
                    if (S_PSEL && ~S_PENABLE && ~warm_rstn_active) begin
                        hit_q <= hit;   
                        no_hit_q <= no_hit;
                        paddr_q <= S_PADDR;
                        pwrite_q <= S_PWRITE;
                        pwdata_q <= S_PWDATA;
                        pstrb_q <= S_PSTRB;
                        pprot_q <= S_PPROT;     
                    end
                end
            end
        end
        
        always_comb begin
            hit_eff = hit_q;
            no_hit_eff = no_hit_q;
            paddr_eff = paddr_q;
            pwrite_eff = pwrite_q;
            pwdata_eff = pwdata_q;
            pstrb_eff = pstrb_q;
            pprot_eff = pprot_q;
        end
    end 
endgenerate

generate
    for (genvar i = 0; i < N_SLAVES; i = i + 1) begin : fanout
        always_comb begin
            M_PSEL[i] = hit_eff[i] & ((slv_state == ST_SETUP) || (slv_state == ST_ACCESS)) & ~warm_rstn_active;
            M_PENABLE[i] = M_PSEL[i] & (slv_state == ST_ACCESS);
            M_PADDR[i]   = (GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : paddr_eff;
            M_PWRITE[i]  = (GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pwrite_eff;
            M_PWDATA[i]  = (GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pwdata_eff;
            M_PSTRB[i]   = (APB_VERSION == 3) ? '0 : ((GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pstrb_eff);
            M_PPROT[i]   = (APB_VERSION == 3) ? '0 : ((GATE_UNSELECTED && ~M_PSEL[i]) ? '0 : pprot_eff);
        end
    end
endgenerate

//  DEFAULT SLAVE
assign D_PRDATA = '0;
assign D_PREADY = 1'b1;
assign D_PSLVERR = ERR_ON_UNMAPPED & no_hit_eff & (slv_state == ST_ACCESS);
assign decerr_o = (slv_state == ST_ACCESS) & no_hit_eff & ~warm_rstn_active; 

//  MUX RESPONSE
generate
  if (!REG_SLICE) begin : gen_rsp_comb
    always_comb begin : data
      S_PRDATA = D_PRDATA & {DATA_WIDTH{no_hit}};
      for (int i = 0; i < N_SLAVES; i = i + 1) begin
        S_PRDATA |= M_PRDATA[i] & {DATA_WIDTH{M_PSEL[i]}};
      end
      if (warm_rstn_active || timeout_o || S_PWRITE) begin
        S_PRDATA = '0;
      end
    end

    always_comb begin : ready
      S_PREADY = D_PREADY & no_hit;
      for (int i = 0; i < N_SLAVES; i = i + 1) begin
        S_PREADY |= M_PREADY[i] & M_PSEL[i];
      end
      if (warm_rstn_active || timeout_o) begin
        S_PREADY = 1'b1;
      end
      S_PREADY |= ~S_PSEL;
    end

    always_comb begin : error
      S_PSLVERR = D_PSLVERR & no_hit;
      for (int i = 0; i < N_SLAVES; i = i + 1) begin
        S_PSLVERR |= M_PSLVERR[i] & M_PSEL[i];
      end
      if (warm_rstn_active || timeout_o) begin
        S_PSLVERR = 1'b1;
      end
      S_PSLVERR &= S_PSEL & S_PENABLE & S_PREADY;
    end

  end else begin : gen_rsp_reg
    always_comb begin : raw_mux_reg
      slv_prdata  = '0;
      slv_pready  = 1'b0;
      slv_pslverr = 1'b0;
      for (int i = 0; i < N_SLAVES; i = i + 1) begin
        slv_prdata  |= M_PRDATA[i] & {DATA_WIDTH{M_PSEL[i]}};
        slv_pready  |= M_PREADY[i] & M_PSEL[i];
        slv_pslverr |= M_PSLVERR[i] & M_PSEL[i];
      end
    end

    always_comb begin : rsp_next
      prdata_d  = '0;
      pslverr_d = 1'b0;

      if ((slv_state == ST_SETUP) && warm_rstn_active) begin
        prdata_d  = '0;
        pslverr_d = 1'b1;
      end else if (slv_state == ST_ACCESS) begin
        if (warm_rstn_active || timeout_o) begin
          prdata_d  = '0;
          pslverr_d = 1'b1;
        end else if (no_hit_eff) begin
          prdata_d  = D_PRDATA;
          pslverr_d = D_PSLVERR;
        end else if (slv_pready) begin
          prdata_d  = pwrite_eff ? '0 : slv_prdata;
          pslverr_d = slv_pslverr;
        end
      end
    end

    if (RESET_STYLE == "ASYNC") begin : gen_rsp_ff_async
      always_ff @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn) begin
          prdata_q  <= '0;
          pslverr_q <= 1'b0;
        end else begin
          prdata_q  <= prdata_d;
          pslverr_q <= pslverr_d;
        end
      end
    end else begin : gen_rsp_ff_sync
      always_ff @(posedge PCLK) begin
        if (!PRESETn) begin
          prdata_q  <= '0;
          pslverr_q <= 1'b0;
        end else begin
          prdata_q  <= prdata_d;
          pslverr_q <= pslverr_d;
        end
      end
    end

    assign S_PREADY = (slv_state == ST_IDLE) || (slv_state == ST_RESP);
    assign S_PRDATA  = (slv_state == ST_RESP) ? prdata_q  : '0;
    assign S_PSLVERR = (slv_state == ST_RESP) ? pslverr_q :
                       ((slv_state == ST_IDLE) && warm_rstn_active && S_PSEL && S_PENABLE);
  end
endgenerate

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
assign phase_access = slv_selected & (slv_state == ST_ACCESS);
assign slv_ready    = | (M_PREADY & M_PSEL);
assign wait_state   = phase_access & ~slv_ready;
assign thr_en       = thr != '0;
assign matched      = (wait_cnt >= thr);
assign timeout_o      = wait_state & matched & ~warm_rstn_active & thr_en;

assign clr_cnt = ~phase_access | slv_ready | timeout_o | warm_rstn_active | ~thr_en;

generate
  if (RESET_STYLE == "ASYNC") begin: gen_cnt_async
    always_ff @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn)      wait_cnt <= '0;
        else if (clr_cnt)  wait_cnt <= '0;
        else               wait_cnt <= wait_cnt + 1'b1;
      end
    end else if (RESET_STYLE == "SYNC") begin : gen_cnt_sync
      always_ff @(posedge PCLK) begin
        if (!PRESETn)      wait_cnt <= '0;
        else if (clr_cnt)  wait_cnt <= '0;
        else               wait_cnt <= wait_cnt + 1'b1;
      end
    end
endgenerate

//  CSR INTERFACE
logic [TIMEOUT_WIDTH-1:0]   thr_masked,
                            selected_thr;
logic [N_SLAVES-1:0]        timeout_hit,
                            pending_q, // sequential - output of d-ff
                            pending_d; // combinational - input of d-ff
logic                       phase_setup;
// logic slv_selected; // defined in COUNTER section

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

assign phase_setup = slv_selected & (slv_state == ST_SETUP);

generate
  if (RESET_STYLE == "ASYNC") begin: gen_thr_async
    always_ff @(posedge PCLK, negedge PRESETn) begin
      if (!PRESETn) thr <= '0;
      else if (warm_rstn_active) thr <= '0;
      else if (phase_setup) thr <= selected_thr;
    end
  end else if (RESET_STYLE == "SYNC") begin: gen_thr_sync
    always_ff @(posedge PCLK) begin
      if (!PRESETn) thr <= '0;
      else if (warm_rstn_active) thr <= '0;
      else if (phase_setup) thr <= selected_thr;
    end
  end
endgenerate

always_comb begin
  for (int i = 0; i < N_SLAVES; i++) begin
    timeout_hit[i] = timeout_o & M_PSEL[i];
    pending_d[i] = timeout_hit[i] | (pending_q[i] & ~csr_eoi_i[i]);
  end
end

generate 
  if (RESET_STYLE == "ASYNC") begin: gen_pending_async
    always_ff @(posedge PCLK, negedge PRESETn) begin
      if (!PRESETn) pending_q <= '0;
      else pending_q <= pending_d;
    end
  end else if (RESET_STYLE == "SYNC") begin: gen_pending_sync
    always_ff @(posedge PCLK) begin
      if (!PRESETn) pending_q <= '0;
      else pending_q <= pending_d;
    end
  end
endgenerate

assign csr_timeout_pending_o = pending_d & {N_SLAVES{CSR_EN}} & {N_SLAVES{PRESETn}};
assign irq_o = | (pending_q & {N_SLAVES{CSR_EN}});

endmodule : apb_interconnect_1toN