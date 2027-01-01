// Module:  apb_icn_csr
// Description: CSR block cho APB Interconnect (APB3 Slave Interface)
//
// Register Map (base_address = 0x4002_0000):
//   0x00..0x0C : TIMEOUT_THR[0..3]  - RW  - Timeout threshold (16-bit)
//   0x10       : TIMEOUT_STATUS      - RO  - Pending timeout từng endpoint
//   0x14       : EOI                 - W1C - Ghi 1 để xóa pending

module apb_icn_csr #(
    parameter int N_SLAVES = 4
) (
    // Clock & Reset
    input  logic        pclk,
    input  logic        presetn,

    // APB3 Slave Interface
    input  logic        psel,
    input  logic        penable,
    input  logic        pwrite,
    input  logic [7:0]  paddr,
    input  logic [31:0] pwdata,
    output logic [31:0] prdata,
    output logic        pready,
    output logic        pslverr,

    // Hardware Interface - Timeout Thresholds (CSR -> HW)
    output logic [15:0] timeout_thr [N_SLAVES],

    // Hardware Interface - Timeout Pending (HW -> CSR)
    //   HW pulse 1 cycle để set pending bit tương ứng
    input  logic [N_SLAVES-1:0] timeout_pending_set,

    // Hardware Interface - EOI Pulse (CSR -> HW)
    //   Pulse 1 cycle khi SW ghi 1 vào bit tương ứng
    output logic [N_SLAVES-1:0] eoi_pulse
);

    // Address Constants (byte offset, word-aligned)
    //   TIMEOUT_THR[i] : 0x00 + i*0x04,  i = 0..N_SLAVES-1
    //   TIMEOUT_STATUS : 0x10
    //   EOI            : 0x14
    localparam logic [7:0] ADDR_TIMEOUT_THR_BASE = 8'h00;
    localparam logic [7:0] ADDR_TIMEOUT_STATUS   = 8'h10;
    localparam logic [7:0] ADDR_EOI              = 8'h14;

    // Internal Signals
    logic        apb_write;    // APB write strobe (1 cycle)
    logic        apb_read;     // APB read strobe  (1 cycle)
    logic [5:0]  word_addr;    // paddr[7:2] - word index
    logic        addr_valid;

    // Register storage
    logic [15:0] reg_timeout_thr [N_SLAVES];   // RW
    logic [N_SLAVES-1:0] reg_timeout_status;   // RO (HW set, SW clear qua EOI)

    // APB Protocol - zero wait-state, luôn PREADY = 1
    assign pready = 1'b1;

    // APB access phase: PSEL & PENABLE
    assign apb_write = psel & penable &  pwrite;
    assign apb_read  = psel & penable & ~pwrite;
    assign word_addr = paddr[7:2];

    // Address Decode - kiểm tra địa chỉ hợp lệ
    always_comb begin
        addr_valid = 1'b0;
        // TIMEOUT_THR[0..N_SLAVES-1]: word_addr 0..N_SLAVES-1
        if (word_addr < N_SLAVES[5:0]) begin
            addr_valid = 1'b1;
        end
        // TIMEOUT_STATUS: offset 0x10 -> word_addr = 4
        else if (paddr == ADDR_TIMEOUT_STATUS) begin
            addr_valid = 1'b1;
        end
        // EOI: offset 0x14 -> word_addr = 5
        else if (paddr == ADDR_EOI) begin
            addr_valid = 1'b1;
        end
    end

    // PSLVERR: báo lỗi khi truy cập địa chỉ không hợp lệ
    assign pslverr = psel & penable & ~addr_valid;

    // TIMEOUT_THR[0..N_SLAVES-1] - RW, reset = 0
    //   SW đọc/ghi, HW đọc giá trị threshold
    generate
        for (genvar i = 0; i < N_SLAVES; i++) begin : gen_timeout_thr
            always_ff @(posedge pclk or negedge presetn) begin
                if (!presetn) begin
                    reg_timeout_thr[i] <= 16'h0000;
                end else if (apb_write && word_addr == i[5:0]) begin
                    reg_timeout_thr[i] <= pwdata[15:0];
                end
            end

            // Output to HW
            assign timeout_thr[i] = reg_timeout_thr[i];
        end
    endgenerate

    // TIMEOUT_STATUS - RO from SW, HW sets, EOI clears
    //   Mỗi bit tương ứng 1 endpoint:
    //     - HW set:  timeout_pending_set[i] pulse -> set bit
    //     - SW clear: ghi 1 vào EOI[i]       -> clear bit
    generate
        for (genvar i = 0; i < N_SLAVES; i++) begin : gen_timeout_status
            always_ff @(posedge pclk or negedge presetn) begin
                if (!presetn) begin
                    reg_timeout_status[i] <= 1'b0;
                end else begin
                    if (eoi_pulse[i]) begin
                        // EOI clear có ưu tiên cao hơn
                        reg_timeout_status[i] <= 1'b0;
                    end else if (timeout_pending_set[i]) begin
                        reg_timeout_status[i] <= 1'b1;
                    end
                end
            end
        end
    endgenerate

    // EOI - W1C (Write-1-to-Clear) / W1P (Pulse)
    //   SW ghi 1 vào bit i -> tạo pulse 1 cycle trên eoi_pulse[i]
    //   Đọc luôn trả về 0
    always_comb begin
        eoi_pulse = '0;
        if (apb_write && paddr == ADDR_EOI) begin
            eoi_pulse = pwdata[N_SLAVES-1:0];
        end
    end

    // Read Mux
    always_comb begin
        prdata = 32'h0000_0000;

        if (apb_read) begin
            if (word_addr < N_SLAVES[5:0]) begin
                // TIMEOUT_THR[word_addr]
                prdata = {16'b0, reg_timeout_thr[word_addr]};
            end else begin
                case (paddr)
                    ADDR_TIMEOUT_STATUS: begin
                        prdata = {{(32-N_SLAVES){1'b0}}, reg_timeout_status};
                    end
                    ADDR_EOI: begin
                        prdata = 32'h0000_0000;  // W1C/W1P - always reads 0
                    end
                    default: begin
                        prdata = 32'h0000_0000;
                    end
                endcase
            end
        end
    end

endmodule
