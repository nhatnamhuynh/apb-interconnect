// apb_master_model.sv - APB master BFM (drives the S port of the interconnect)
//
// Timing convention (whole TB): sample with @(posedge PCLK) (pre-edge values),
// drive with non-blocking assignments => race free.
// Every task returns right after the edge that ends the completion cycle.
// A second xfer() called in the same time step overrides the "return to idle"
// values => back-to-back transfers with NO idle cycle. Idle gaps are made by
// waiting @(posedge PCLK) between calls.
module apb_master_model
  import apb_icn_tb_pkg::*;
#(
  parameter int ADDR_WIDTH = 32,
  parameter int DATA_WIDTH = 32,
  parameter bit IDLE_NOISE = 1'b1,   // random request fields while PSEL=0
  parameter int HANG_LIMIT = 20000   // cycles before the TB declares a hang
) (
  input  logic                      PCLK,
  output logic                      PSEL,
  output logic                      PENABLE,
  output logic                      PWRITE,
  output logic [ADDR_WIDTH-1:0]     PADDR,
  output logic [DATA_WIDTH-1:0]     PWDATA,
  output logic [DATA_WIDTH/8-1:0]   PSTRB,
  output logic [2:0]                PPROT,
  input  logic [DATA_WIDTH-1:0]     PRDATA,
  input  logic                      PREADY,
  input  logic                      PSLVERR
);
  timeunit 1ns; timeprecision 1ps;

  int unsigned n_xfers    = 0;
  int unsigned n_err_resp = 0;

  initial begin
    PSEL = 1'b0; PENABLE = 1'b0; PWRITE = 1'b0;
    PADDR = '0; PWDATA = '0; PSTRB = '0; PPROT = '0;
  end

  // One APB transfer. waits = number of ACCESS cycles with PREADY!=1.
  task automatic xfer(
    input  bit                       wr,
    input  logic [ADDR_WIDTH-1:0]    addr,
    input  logic [DATA_WIDTH-1:0]    wdata,
    input  logic [DATA_WIDTH/8-1:0]  strb,
    input  logic [2:0]               prot,
    output logic [DATA_WIDTH-1:0]    rdata,
    output bit                       err,
    output int                       waits
  );
    int guard;
    guard = 0; waits = 0; rdata = '0; err = 1'b0;

    // SETUP phase
    PSEL    <= 1'b1;
    PENABLE <= 1'b0;
    PWRITE  <= wr;
    PADDR   <= addr;
    PWDATA  <= (wr || !IDLE_NOISE) ? wdata : DATA_WIDTH'({rnd(), rnd()});
    PSTRB   <= wr ? strb : '0;                 // APB4: PSTRB low for reads
    PPROT   <= prot;
    @(posedge PCLK);                           // end of SETUP cycle

    // ACCESS phase
    PENABLE <= 1'b1;
    forever begin
      @(posedge PCLK);                         // end of an ACCESS cycle
      if (PREADY === 1'b1) break;
      if ($isunknown(PREADY))
        tb_error("REQ-RST-003", "S_PREADY is X/Z during ACCESS phase");
      waits++;
      guard++;
      if (guard > HANG_LIMIT) begin
        tb_error("TB-HANG", $sformatf("transfer to 0x%0h hung (> %0d cycles)", addr, HANG_LIMIT));
        break;
      end
    end
    rdata = PRDATA;
    err   = (PSLVERR === 1'b1);
    n_xfers++;
    if (err) n_err_resp++;

    // back to idle 
    PSEL    <= 1'b0;
    PENABLE <= 1'b0;
    if (IDLE_NOISE) begin
      PWRITE <= rnd_bit();
      PADDR  <= ADDR_WIDTH'({rnd(), rnd()});
      PWDATA <= DATA_WIDTH'({rnd(), rnd()});
      PSTRB  <= (DATA_WIDTH/8)'(rnd());
      PPROT  <= 3'(rnd());
    end
  endtask

  task automatic write(
    input  logic [ADDR_WIDTH-1:0]    addr,
    input  logic [DATA_WIDTH-1:0]    data,
    input  logic [DATA_WIDTH/8-1:0]  strb,
    input  logic [2:0]               prot,
    output bit                       err
  );
    logic [DATA_WIDTH-1:0] r; int w;
    xfer(1'b1, addr, data, strb, prot, r, err, w);
  endtask

  task automatic read(
    input  logic [ADDR_WIDTH-1:0]    addr,
    input  logic [2:0]               prot,
    output logic [DATA_WIDTH-1:0]    rdata,
    output bit                       err
  );
    int w;
    xfer(1'b0, addr, '0, '0, prot, rdata, err, w);
  endtask

endmodule
