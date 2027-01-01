// Module: apb_rsp_mux
// Description: Response Multiplexer (combinational or registered slice)
module apb_rsp_mux #(
  parameter int unsigned N_SLAVES    = 4,
  parameter int unsigned DATA_WIDTH  = 32,
  parameter bit          REG_SLICE   = 1'b0,
  parameter string       RESET_STYLE = "ASYNC"
) (
  input  logic                                PCLK,
  input  logic                                PRESETn,
  input  logic                                warm_rstn_active_i,
  input  logic                                timeout_i,
  input  logic [1:0]                          slv_state_i,

  input  logic                                S_PSEL,
  input  logic                                S_PENABLE,
  input  logic                                S_PWRITE,
  input  logic                                no_hit_i,
  input  logic                                no_hit_eff_i,
  input  logic                                pwrite_eff_i,

  input  logic [N_SLAVES-1:0]                 M_PSEL,
  input  logic [N_SLAVES-1:0][DATA_WIDTH-1:0] M_PRDATA,
  input  logic [N_SLAVES-1:0]                 M_PREADY,
  input  logic [N_SLAVES-1:0]                 M_PSLVERR,

  input  logic [DATA_WIDTH-1:0]               D_PRDATA,
  input  logic                                D_PREADY,
  input  logic                                D_PSLVERR,

  output logic [DATA_WIDTH-1:0]               S_PRDATA,
  output logic                                S_PREADY,
  output logic                                S_PSLVERR,
  output logic                                slv_pready_o
);

  localparam logic [1:0] ST_IDLE   = 2'b00;
  localparam logic [1:0] ST_SETUP  = 2'b01;
  localparam logic [1:0] ST_ACCESS = 2'b10;
  localparam logic [1:0] ST_RESP   = 2'b11;

  generate
    if (!REG_SLICE) begin : gen_rsp_comb
      assign slv_pready_o = 1'b0;

      always_comb begin : data
        S_PRDATA = D_PRDATA & {DATA_WIDTH{no_hit_i}};
        for (int i = 0; i < N_SLAVES; i = i + 1) begin
          S_PRDATA |= M_PRDATA[i] & {DATA_WIDTH{M_PSEL[i]}};
        end
        if (warm_rstn_active_i || timeout_i || S_PWRITE) begin
          S_PRDATA = '0;
        end
      end

      always_comb begin : ready
        S_PREADY = D_PREADY & no_hit_i;
        for (int i = 0; i < N_SLAVES; i = i + 1) begin
          S_PREADY |= M_PREADY[i] & M_PSEL[i];
        end
        if (warm_rstn_active_i || timeout_i) begin
          S_PREADY = 1'b1;
        end
        S_PREADY |= ~S_PSEL;
      end

      always_comb begin : error
        S_PSLVERR = D_PSLVERR & no_hit_i;
        for (int i = 0; i < N_SLAVES; i = i + 1) begin
          S_PSLVERR |= M_PSLVERR[i] & M_PSEL[i];
        end
        if (warm_rstn_active_i || timeout_i) begin
          S_PSLVERR = 1'b1;
        end
        S_PSLVERR &= S_PSEL & S_PENABLE & S_PREADY;
      end

    end else begin : gen_rsp_reg
      logic [DATA_WIDTH-1:0] slv_prdata;
      logic                  slv_pready;
      logic                  slv_pslverr;
      logic [DATA_WIDTH-1:0] prdata_d,  prdata_q;
      logic                  pslverr_d, pslverr_q;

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

      assign slv_pready_o = slv_pready;

      always_comb begin : rsp_next
        prdata_d  = '0;
        pslverr_d = 1'b0;

        if ((slv_state_i == ST_SETUP) && warm_rstn_active_i) begin
          prdata_d  = '0;
          pslverr_d = 1'b1;
        end else if (slv_state_i == ST_ACCESS) begin
          if (warm_rstn_active_i || timeout_i) begin
            prdata_d  = '0;
            pslverr_d = 1'b1;
          end else if (no_hit_eff_i) begin
            prdata_d  = D_PRDATA;
            pslverr_d = D_PSLVERR;
          end else if (slv_pready) begin
            prdata_d  = pwrite_eff_i ? '0 : slv_prdata;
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

      assign S_PREADY  = (slv_state_i == ST_IDLE) || (slv_state_i == ST_RESP);
      assign S_PRDATA  = (slv_state_i == ST_RESP) ? prdata_q  : '0;
      assign S_PSLVERR = (slv_state_i == ST_RESP) ? pslverr_q :
                         ((slv_state_i == ST_IDLE) && warm_rstn_active_i && S_PSEL && S_PENABLE);
    end
  endgenerate

endmodule : apb_rsp_mux
