# APB Interconnect 1-to-N



## 1. Tổng quan dự án (Overview)

Giới thiệu ngắn gọn mục đích của khối RTL tham số hóa `apb\_interconnect\_1toN` (kết nối 1 APB master tới N APB slave, hỗ trợ APB3 và tùy chọn APB4). Tóm tắt các tính năng chính đã hiện thực (Address Decoder, Request Fan-out, Default Slave, Response Mux, Timeout Watchdog, CSR interface, Warm Reset, `GATE\_UNSELECTED`, `REG\_SLICE`, `RESET\_STYLE`) và nêu ngắn gọn phạm vi không hỗ trợ (N-to-1, CDC, APB5, logic/thanh ghi của khối CSR block).



## 2. Cấu trúc thư mục (Repository Structure)

Liệt kê cây thư mục dự án (`rtl/`, `tb/`, `examples/`, `docs/`, `README.md`) kèm 1 dòng mô tả vai trò của từng thư mục/file chính.



## 3. Yêu cầu công cụ (Prerequisites)

Ghi rõ tên và phiên bản các công cụ cần có để chạy dự án: Simulator (Verilator / QuestaSim / ModelSim / Icarus Verilog), công cụ Lint (nếu có), và công cụ Synthesis (nếu có).



## 4. Hướng dẫn chạy nhanh (Quick Start)

Cung cấp các lệnh copy-paste chạy được ngay để: biên dịch và chạy toàn bộ test, chạy từng nhóm testcase riêng, kiểm tra Lint, và mở xem waveform.


## 5. Tham số cấu hình \& Ví dụ tích hợp (Parameters \& Integration)

Tóm tắt các parameter quan trọng (`N\_SLAVES`, `ADDR\_WIDTH`, `DATA\_WIDTH`, `SLV\_BASE\_ADDR`, `SLV\_ADDR\_SIZE`, `ERR\_ON\_UNMAPPED`, `GATE\_UNSELECTED`, `CSR\_EN`, `TIMEOUT\_CYCLES`, `TIMEOUT\_WIDTH`, `RESET\_STYLE`, `REG\_SLICE`) kèm giá trị mặc định và ý nghĩa. Đính kèm 1 ví dụ ngắn cách instantiate module (hoặc trỏ sang thư mục `examples/`).



## 6. Kết quả kiểm thử \& Trạng thái chất lượng (Verification Status)

Tóm tắt kết quả chạy các nhóm testcase (`REQ-VER-001` đến `REQ-VER-020`), tình trạng Lint-clean, và kết quả synthesis/timing (nếu có).



## 7. Giả định \& Giới hạn (Assumptions \& Limitations)

Liệt kê các ràng buộc quan trọng khi tích hợp vào SoC: mọi tín hiệu đồng bộ với `PCLK` (không có CDC bên trong), master giữ `S\_PSEL = 0` khi `PRESETn = 0`, address map cố định lúc elaboration, `warm\_rstn\_i` đồng bộ với `PCLK`, interconnect không phát reset ra endpoint, và giới hạn `N\_SLAVES` tối đa 32.



## 8. Tài liệu tham khảo \& Thành viên (Documentation \& Authors)

Đường dẫn tới các tài liệu chi tiết trong thư mục `docs/` (Spec `APB-ICN-1N-RS-001`, User Guide, Integration Guide, báo cáo Synthesis/Timing) và danh sách 3 thành viên kèm phân công công việc.

