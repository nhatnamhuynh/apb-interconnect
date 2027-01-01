// Testbench for apb_icn_csr
`timescale 1ns / 1ps

module tb_apb_icn_csr;

    // Parameters
    localparam int N_SLAVES  = 4;
    localparam     CLK_PERIOD = 10;  // 100 MHz

    // Signals
    logic        pclk;
    logic        presetn;
    logic        psel;
    logic        penable;
    logic        pwrite;
    logic [7:0]  paddr;
    logic [31:0] pwdata;
    logic [31:0] prdata;
    logic        pready;
    logic        pslverr;

    logic [15:0] timeout_thr [N_SLAVES];
    logic [N_SLAVES-1:0] timeout_pending_set;
    logic [N_SLAVES-1:0] eoi_pulse;

    // DUT
    apb_icn_csr #(
        .N_SLAVES(N_SLAVES)
    ) dut (
        .pclk               (pclk),
        .presetn             (presetn),
        .psel                (psel),
        .penable             (penable),
        .pwrite              (pwrite),
        .paddr               (paddr),
        .pwdata              (pwdata),
        .prdata              (prdata),
        .pready              (pready),
        .pslverr             (pslverr),
        .timeout_thr         (timeout_thr),
        .timeout_pending_set (timeout_pending_set),
        .eoi_pulse           (eoi_pulse)
    );

    // Clock Generation
    initial pclk = 0;
    always #(CLK_PERIOD/2) pclk = ~pclk;

    // APB Tasks
    task apb_write(input [7:0] addr, input [31:0] data);
        @(posedge pclk);
        psel   <= 1'b1;
        pwrite <= 1'b1;
        paddr  <= addr;
        pwdata <= data;
        penable <= 1'b0;
        @(posedge pclk);
        penable <= 1'b1;
        @(posedge pclk);
        psel    <= 1'b0;
        penable <= 1'b0;
        pwrite  <= 1'b0;
    endtask

    task apb_read(input [7:0] addr, output [31:0] data);
        @(posedge pclk);
        psel   <= 1'b1;
        pwrite <= 1'b0;
        paddr  <= addr;
        penable <= 1'b0;
        @(posedge pclk);
        penable <= 1'b1;
        @(posedge pclk);
        data    = prdata;
        psel    <= 1'b0;
        penable <= 1'b0;
    endtask

    // Test Sequence
    logic [31:0] rd_data;
    integer      pass_count = 0;
    integer      fail_count = 0;

    task check(input string msg, input [31:0] expected, input [31:0] actual);
        if (actual === expected) begin
            $display("[PASS] %s : expected=0x%08h, got=0x%08h", msg, expected, actual);
            pass_count++;
        end else begin
            $display("[FAIL] %s : expected=0x%08h, got=0x%08h", msg, expected, actual);
            fail_count++;
        end
    endtask

    initial begin
        // Init
        psel    = 0;
        penable = 0;
        pwrite  = 0;
        paddr   = 0;
        pwdata  = 0;
        timeout_pending_set = '0;

        // Reset
        presetn = 0;
        repeat(5) @(posedge pclk);
        presetn = 1;
        repeat(2) @(posedge pclk);

        $display("============================================");
        $display("  TEST: apb_icn_csr");
        $display("============================================");

        // Test 1: Write & Read TIMEOUT_THR[0..3]
        $display("\n--- Test 1: TIMEOUT_THR RW ---");
        apb_write(8'h00, 32'h0000_1234);  // THR[0] = 0x1234
        apb_write(8'h04, 32'h0000_5678);  // THR[1] = 0x5678
        apb_write(8'h08, 32'h0000_ABCD);  // THR[2] = 0xABCD
        apb_write(8'h0C, 32'h0000_00FF);  // THR[3] = 0x00FF

        apb_read(8'h00, rd_data);
        check("THR[0]", 32'h0000_1234, rd_data);

        apb_read(8'h04, rd_data);
        check("THR[1]", 32'h0000_5678, rd_data);

        apb_read(8'h08, rd_data);
        check("THR[2]", 32'h0000_ABCD, rd_data);

        apb_read(8'h0C, rd_data);
        check("THR[3]", 32'h0000_00FF, rd_data);

        // Check HW output
        check("timeout_thr[0] HW", 32'h1234, {16'b0, timeout_thr[0]});
        check("timeout_thr[3] HW", 32'h00FF, {16'b0, timeout_thr[3]});

        // Test 2: TIMEOUT_STATUS - HW sets pending
        $display("\n--- Test 2: TIMEOUT_STATUS (HW set) ---");
        @(posedge pclk);
        timeout_pending_set = 4'b1010;  // Set pending cho endpoint 1 & 3
        @(posedge pclk);
        timeout_pending_set = 4'b0000;

        apb_read(8'h10, rd_data);
        check("STATUS after set 1,3", 32'h0000_000A, rd_data);

        // Test 3: EOI - SW clears pending
        $display("\n--- Test 3: EOI (W1C) ---");
        apb_write(8'h14, 32'h0000_0002);  // Clear endpoint 1

        apb_read(8'h10, rd_data);
        check("STATUS after EOI[1]", 32'h0000_0008, rd_data);  // Chỉ còn endpoint 3

        apb_write(8'h14, 32'h0000_0008);  // Clear endpoint 3

        apb_read(8'h10, rd_data);
        check("STATUS after EOI[3]", 32'h0000_0000, rd_data);  // Hết pending

        // Test 4: EOI reads as 0
        $display("\n--- Test 4: EOI reads 0 ---");
        apb_read(8'h14, rd_data);
        check("EOI read", 32'h0000_0000, rd_data);

        // Test 5: PSLVERR on invalid address
        $display("\n--- Test 5: PSLVERR ---");
        apb_read(8'hFC, rd_data);
        if (pslverr) begin
            $display("[PASS] PSLVERR asserted on invalid address 0xFC");
            pass_count++;
        end else begin
            $display("[FAIL] PSLVERR not asserted on invalid address 0xFC");
            fail_count++;
        end

        // Summary
        $display("\n============================================");
        $display("  RESULTS: %0d PASSED, %0d FAILED", pass_count, fail_count);
        $display("============================================");

        repeat(5) @(posedge pclk);
        $finish;
    end

    // Timeout watchdog
    initial begin
        #100_000;
        $display("[TIMEOUT] Simulation exceeded max time");
        $finish;
    end

endmodule
