# APB Interconnect 1-to-N



## 1. Tổng quan dự án (Overview)

Giới thiệu ngắn gọn mục đích của khối RTL tham số hóa `apb\_interconnect\_1toN` (kết nối 1 APB master tới N APB slave, hỗ trợ APB3 và tùy chọn APB4). Tóm tắt các tính năng chính đã hiện thực (Address Decoder, Request Fan-out, Default Slave, Response Mux, Timeout Watchdog, CSR interface, Warm Reset, `GATE\_UNSELECTED`, `REG\_SLICE`, `RESET\_STYLE`) và nêu ngắn gọn phạm vi không hỗ trợ (N-to-1, CDC, APB5, logic/thanh ghi của khối CSR block).



## 2. Cấu trúc thư mục (Repository Structure)

Liệt kê cây thư mục dự án (`rtl/`, `tb/`, `examples/`, `docs/`, `README.md`) kèm 1 dòng mô tả vai trò của từng thư mục/file chính.



## 3. Yêu cầu công cụ (Prerequisites)

- **Simulator đã kiểm chứng thực tế:** AMD/Xilinx Vivado Simulator (`xvlog`, `xelab`, `xsim`) **v2024.2** trên Windows (PowerShell).
- **Simulator khác:** có sẵn script `tb/run_sim.sh` (bash) cho QuestaSim, VCS, Xcelium và Verilator, nhưng **chưa chạy kiểm chứng thực tế** trên các công cụ này.
- **Lint / Synthesis:** chưa thực hiện trong phạm vi hiện tại.



## 4. Hướng dẫn chạy nhanh (Quick Start)

Chạy mô phỏng bằng Vivado Simulator trên Windows (từ thư mục gốc repository):

```powershell
# Chạy cấu hình mặc định (full test suite)
.\tb\run_vivado.ps1

# Chạy một nhóm test đơn lẻ:
# DIRECTED | UNMAPPED | B2B | WAITS | PSLVERR | STRB | TIMEOUT | WARM | WARM_ORDER | PRESET | REG_SLICE | RANDOM
.\tb\run_vivado.ps1 -Mode one -Test WARM

# Đổi seed và số transfer ngẫu nhiên
.\tb\run_vivado.ps1 -Mode one -Seed 42 -Nrand 1000

# Quét 12 cấu hình parameter
.\tb\run_vivado.ps1 -Mode sweep

# Chạy 10 negative elaboration tests (REQ-CFG-001/002)
.\tb\run_vivado.ps1 -Mode neg

# Xuất và mở waveform (.wdb) bằng Vivado GUI
.\tb\run_vivado.ps1 -Mode one -DebugWave
xsim sim_work\sim_one.wdb -gui
```

Script cho môi trường Linux (chưa kiểm chứng thực tế):

```bash
cd tb
./run_sim.sh questa one      # hỗ trợ: questa | vcs | xrun | verilator
./run_sim.sh questa sweep
./run_sim.sh questa neg
```

*(Chưa có lệnh kiểm tra Lint vì chưa tích hợp flow lint.)*


## 5. Tham số cấu hình \& Ví dụ tích hợp (Parameters \& Integration)

Tóm tắt các parameter quan trọng (`N\_SLAVES`, `ADDR\_WIDTH`, `DATA\_WIDTH`, `SLV\_BASE\_ADDR`, `SLV\_ADDR\_SIZE`, `ERR\_ON\_UNMAPPED`, `GATE\_UNSELECTED`, `CSR\_EN`, `TIMEOUT\_CYCLES`, `TIMEOUT\_WIDTH`, `RESET\_STYLE`, `REG\_SLICE`) kèm giá trị mặc định và ý nghĩa. Đính kèm 1 ví dụ ngắn cách instantiate module (hoặc trỏ sang thư mục `examples/`).



## 6. Kết quả kiểm thử \& Trạng thái chất lượng (Verification Status)

Kết quả mô phỏng thực tế trên **Vivado xsim 2024.2** với bộ RTL tách submodule mới nhất (`dev-reg-slice`, `SEED=1`, `NRAND=4000`):

| Hạng mục | Trạng thái | Ghi chú thực tế |
|---|---|---|
| `REQ-VER-002` (`T_DIRECTED`) | PASS | Đọc/ghi word đầu/giữa/cuối từng region, isolation, unaligned |
| `REQ-VER-003` (`T_RANDOM`) | PASS | 4000 random transfer/cấu hình (addr/data/dir/strb/prot/wait/error/warm reset) |
| `REQ-VER-004` (`T_UNMAPPED`) | PASS | Dưới/giữa/trên region, biên ±1 byte, `PRDATA=0`, `decerr_o`, không kích M port |
| `REQ-VER-005` (`T_B2B`) | PASS | Back-to-back cùng slave, khác slave, mapped ↔ unmapped |
| `REQ-VER-006` (`T_WAITS`) | PASS | 0–15 wait states và chuỗi wait dài ngẫu nhiên |
| `REQ-VER-007` (`T_PSLVERR`) | PASS | Pass-through, `ERR_ON_UNMAPPED=0/1`, `S_PSLVERR=0` ngoài completion cycle |
| `REQ-VER-008` (`T_STRB`) | PASS (APB4) | Đã test `PSTRB`/`PPROT` pass-through; **chưa test nhánh `APB_VERSION=3`** |
| `REQ-VER-010` (Config sweep) | PASS (12/12) | 12/12 cấu hình PASS (`N_SLAVES` 1/2/4/16/32, `ADDR_WIDTH` 12/16/32, `DATA_WIDTH` 8/16/32, `ERR_ON_UNMAPPED` 0/1, `GATE_UNSELECTED` 0/1, `CSR_EN` 0/1, `TIMEOUT_CYCLES` 0/5, `REG_SLICE` 0/1). 11/12 cấu hình 0 error / 0 warning; `cfg_4` (`N_SLAVES=1`) có 1 coverage warning `[COVERAGE] not hit: multiple_pending` (do chỉ có 1 slave) |
| `REQ-VER-011` (Negative elab) | PASS (10/10) | `NEG_NONE` elaborate thành công; 9/9 case vi phạm `REQ-CFG-002` bị reject tại elaboration |
| `REQ-VER-013` (Optional features) | PASS | Timeout, `GATE_UNSELECTED=1`, `REG_SLICE=1` (`T_REG_SLICE` PASS qua toàn bộ cấu hình `REG_SLICE=1` trong sweep) |
| `REQ-VER-016` / `018` (`T_TIMEOUT`) | PASS | Threshold riêng từng endpoint, `T` vs `T+1`, `T=0`, đổi threshold, `CSR_EN=0`, pending/EOI/`irq_o`, EOI trùng chu kỳ timeout |
| `REQ-VER-017` (`T_WARM`, `T_WARM_ORDER`, `T_PRESET`) | PASS | Warm reset tại idle/SETUP/ACCESS/wait (1 & 3 chu kỳ), SETUP nhả trước ACCESS, endpoint X/hang, thứ tự reset Core, `PRESETn` ưu tiên |
| Unit test `apb_icn_csr` | PASS (11/11) | `tb/tb_apb_icn_csr.sv` PASS 11/11 (0 failed): `TIMEOUT_THR` RW, `TIMEOUT_STATUS` HW set, `EOI` W1C/read=0, `PSLVERR` địa chỉ không hợp lệ |
| `REQ-VER-015` / `019` (Formal) | Chưa làm | Chưa có formal verification |
| `REQ-VER-020` (End-to-end với CSR block thật) | Chưa làm | TB chính lái CSR interface trực tiếp, chưa nối end-to-end với `rtl/apb_icn_csr.sv` |
| Lint / Synthesis & Timing | Chưa chạy | Chưa có báo cáo lint và synthesis/timing |



## 7. Giả định \& Giới hạn (Assumptions \& Limitations)

**Giả định tích hợp:**
- Một clock domain duy nhất (`PCLK`); không có CDC bên trong.
- Master tuân thủ APB (giữ ổn định tín hiệu request trong suốt transfer) và giữ `S_PSEL = 0` khi `PRESETn = 0`.
- `warm_rstn_i` đồng bộ với `PCLK` (rộng ≥ 1 chu kỳ); interconnect không phát reset ra endpoint hay CSR block.
- Address map cố định tại elaboration (`SLV_ADDR_SIZE` là lũy thừa của 2 và ≥ `DATA_WIDTH/8`; `SLV_BASE_ADDR` align theo size; không chồng lấn; nằm trong `2**ADDR_WIDTH`).

**Giới hạn hiện tại:**
- `N_SLAVES` trong 1–32, `ADDR_WIDTH` trong 2–32, `DATA_WIDTH` thuộc `{8, 16, 32}`; không hỗ trợ region có kích thước không phải lũy thừa của 2 (`REQ-DEC-008`).
- Khi `REG_SLICE = 1`, mỗi transfer tăng cố định **+2 chu kỳ latency** so với `REG_SLICE = 0`.
- Khi `GATE_UNSELECTED = 1`, testbench chỉ kiểm tra gating trong lúc có transfer (không kiểm tra pha idle).
- Warm reset giữ nguyên `csr_timeout_pending_o` và `irq_o` (chỉ xóa bởi EOI hoặc `PRESETn`) và terminate transfer với `S_PSLVERR = 1`.
- Nếu chạy bằng Verilator (2-state), các kiểm tra truyền lan `X` (`REQ-WRM-004`, `REQ-RST-003`) không có ý nghĩa.
- Chưa có formal verification, báo cáo lint, báo cáo synthesis/timing và test tích hợp end-to-end với `apb_icn_csr`.



## 8. Tài liệu tham khảo \& Thành viên (Documentation \& Authors)

Đường dẫn tới các tài liệu chi tiết trong thư mục `docs/` (Spec `APB-ICN-1N-RS-001`, User Guide, Integration Guide, báo cáo Synthesis/Timing) và danh sách 3 thành viên kèm phân công công việc.

