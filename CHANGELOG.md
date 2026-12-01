# Nhật ký thay đổi

Theo [Keep a Changelog](https://keepachangelog.com/vi/1.1.0/); số phiên bản theo [SemVer](https://semver.org/lang/vi/). Phiên bản hiện tại nằm trong file `VERSION`.

## [Chưa phát hành]

Resource Guard thành “bác sĩ của máy”: ghi chép dài hạn, bắt bệnh có bằng chứng, chẩn đoán AI có kiểm soát (plan-experience).

### Thêm
- **Ghi chép dài hạn**: rollup theo giờ/ngày, danh mục tiến trình, thay đổi hệ thống (cài/gỡ phần mềm, mục tự khởi động, khởi động máy), lịch sử ổ đĩa, đỉnh RAM theo (dự án, tác vụ); dọn theo hạn giữ.
- **12 bộ dò bệnh tất định** (rò RAM, nền RAM tăng, WSL giữ RAM, ổ đầy dần, tiến trình mồ côi lặp, rác tự khởi động, áp lực commit, build nặng dần, antivirus lúc build, uptime phình, CPU rảnh bất thường, lỗi ghi đĩa) chạy ở job nền 15 phút/lần.
- **Hồ sơ ca bệnh** (mới → đang theo dõi → đã kê đơn → khỏi / tái phát) và **chẩn đoán AI có công cụ chỉ-đọc**, chỉ khi người dùng bấm; qua bộ lọc bằng chứng/số liệu/danh sách đơn, hạn mức 6 lượt/ngày, tên dự án thay bí danh khi dùng dịch vụ đám mây.
- **Trang Sức khoẻ máy** (`#health`): thẻ ca bệnh, biểu đồ bằng chứng có mốc, ô hỏi tự do, hồ sơ 30/90/180 ngày, bản tin tuần (thông báo tối đa 1 lần/tuần, tắt được); dòng sức khoẻ ở Tổng quan.
- **Dòng thời gian** (`#day`) và thẻ “Resource Guard đã làm gì cho bạn” (chỉ số đo được).
- **Preflight dự đoán**: ước tính RAM build/test theo lịch sử đỉnh của chính dự án, lý do có nguồn.
- **Phản hồi khôi phục**: khôi phục một mục nén thì thôi đề xuất nén ở đó 90 ngày; tỉ lệ phải khôi phục hiện trong Cài đặt.
- **Chế độ demo**: `rg demo [bệnh]` chạy trên dữ liệu giả trong thư mục tạm (bỏ qua hộp chào mừng lần đầu); `rg demo stop`.
- README: demo GIF/WebM, ảnh chụp mới (Sức khoẻ máy, Dòng thời gian, giao diện tối), bảng so sánh và bảng bệnh.

### Sửa
- Bộ lọc verdict không để AI đề xuất nén/dọn ảnh, video, âm thanh, file nén; luật nén bỏ qua định dạng vốn đã nén (xlsx/docx/pptx).
- `Send-Json` dùng `-Depth 10` (mảng lồng sâu không còn bị biến thành chuỗi).
- Nhãn trục của biểu đồ ở trang Sức khoẻ máy dùng chữ nhỏ màu mờ (trước đó mặc định đen, gần như không đọc được ở giao diện tối).
- Mutex server theo thư mục dữ liệu khi đặt `AGENT_RESOURCE_HOME`: server sandbox/demo không đụng server thật.

## [0.9.0] - 2026-11-14

Bản đầu tiên đóng gói như một ứng dụng: có trình cài và trình gỡ, số phiên bản, kết nối được nhiều loại agent.

### Thêm
- **Cài đặt / gỡ**: `install.ps1` (cài vào `%LOCALAPPDATA%\Programs\ResourceGuard`, lối tắt Start Menu, đăng ký Settings → Apps, tuỳ chọn `-Autostart`, `-Desktop`, `-AddToPath`) và `uninstall.ps1` (giữ dữ liệu trừ khi `-PurgeData`). Không cần quyền admin.
- Giao diện mở trong **cửa sổ ứng dụng** riêng (Edge/Chrome `--app`), dự phòng trình duyệt mặc định (`ui.openAs`).
- Lệnh **`rguard`**, không trùng ripgrep; `rg path` cảnh báo khi máy có `rg.exe` của ripgrep. Lệnh mới: `version`, `connect`, `wrap`, `mcp`.
- **Kết nối agent**: danh mục agent khai trong config (Claude Code, Codex CLI, Gemini CLI, Cursor, GitHub Copilot CLI, VS Code, Windsurf, opencode, Goose, Aider, Ollama); MCP server qua stdio với 5 công cụ chỉ đọc/tư vấn; hook cho Gemini CLI và Cursor; kênh HTTP `/api/connect/v1/*` cho script và CI; bọc lệnh `rguard wrap`.
- **Trợ lý AI đánh giá** chọn được nhà cung cấp: Claude Code, Codex CLI, Gemini CLI, Ollama, API tương thích OpenAI. Kết quả của mọi nhà cung cấp đi qua cùng một bộ kiểm schema. Khoá API chỉ đọc từ biến môi trường.
- Cài đặt: thẻ **Kết nối agent** (trạng thái từng agent, hướng dẫn kèm nút Sao chép), **Trợ lý AI đánh giá** (chọn nhà cung cấp, Thử kết nối), **Giới thiệu** (phiên bản, nơi lưu dữ liệu, chi phí thực đo). Số phiên bản ở chân thanh bên.
- `tests/Acceptance-Agents.ps1`: danh mục, chuẩn hoá hook, MCP qua stdio thật, nhà cung cấp CLI/HTTP giả, kiểm khoá API không lọt vào log.

### Sửa
- Ghi file nguyên tử: `[IO.File]::Replace` luôn lỗi trên PowerShell 5.1 (`$null` thành `""`), mỗi lần ghi mất khoảng 650 ms và không còn nguyên tử.
- Hiệu năng: cache cấu hình, lượt lấy mẫu nhẹ hơn (bỏ truy vấn pagefile, ghi `status.html` thưa hơn), cache phản hồi cho các API nặng, phục vụ nhiều request mỗi vòng, `ETag` cho file tĩnh.
- Thanh “Chính sách đã đổi” hiện dù người dùng chưa sửa gì.
- Hai bước trùng tên (“Đóng Trình duyệt”) ở Tổng quan: thêm tên tiến trình.
- Chấm kết nối đỏ “đang kết nối…” khi số liệu đã hiện.
- Thẻ ở Cài đặt bị kéo cao theo thẻ bên cạnh; nhóm “nhóm nhỏ khác · 0 B” ở Ổ đĩa.
- Hook đọc stdin có BOM / đường dẫn có dấu.

### Đổi
- Giao diện không còn nhắc cứng “claude”: dùng tên nhà cung cấp đang chọn.
- Chỉ hỗ trợ Windows PowerShell 5.1 (không cần `pwsh`).
