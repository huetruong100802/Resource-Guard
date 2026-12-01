# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Resource Guard là công cụ PowerShell (+ UI vanilla JS) theo dõi RAM/đĩa trên máy dev Windows, dọn dẹp có kiểm soát và kết nối với các coding agent. Tài liệu và comment trong repo viết bằng tiếng Việt; giữ nguyên ngôn ngữ đó khi sửa chữ trong UI, log, prompt và tài liệu.

## Môi trường

- Chỉ hỗ trợ **Windows PowerShell 5.1** (`powershell.exe`). Không cần và không đề nghị `pwsh`; đừng thêm lệnh `pwsh` vào tài liệu hay script. Không có Python trên máy.
- Không có bước build. Có Node chỉ để `node --check ui/*.js`; UI không có bundler hay thư viện ngoài.

## Lệnh thường dùng

```powershell
# Kiểm cú pháp mọi *.ps1 (Parser) và ui\*.js (node --check); không ghi file
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Check-Syntax.ps1

# Toàn bộ test nghiệm thu (CI chạy đúng lệnh này). Cuối log: "Kết quả: N pass, M fail"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Acceptance.ps1 *> acceptance.log

# Chạy riêng một bộ (Acceptance.ps1 gọi cả hai bộ này ở cuối)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Acceptance-Auto.ps1     # in AUTO-RESULT pass=N fail=M
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Acceptance-Agents.ps1

# Chạy ứng dụng từ thư mục clone (rg.cmd/rguard.cmd bọc rg.ps1)
.\rg.ps1 start | stop [-Force] | status | run | panic | version
```

- Không có cờ lọc từng test: Acceptance chạy tuần tự, mỗi `Assert` in `PASS`/`FAIL`. Muốn thử một đoạn thì dot-source script cần và gọi hàm trong sandbox, hoặc tạm đặt một khối `Assert` riêng.
- `tests\Bench-Watcher.ps1 -Ticks 5` chỉ đo overhead một lượt lấy mẫu, không làm hỏng build.
- CI (`.github/workflows/ci.yml`) chạy Check-Syntax rồi Acceptance trên `windows-latest`, in test hỏng thành annotation `::error`.

### Bẫy khi chạy test

- Server giữ mutex toàn máy `Local\ResourceGuardWatcher`. Nếu một server Resource Guard đang chạy (kể cả sandbox), nhóm `[api]` bị 403/stale: chạy `.\rg.ps1 stop` trước, và chỉ dừng đúng PID mình tạo, không kill theo tên.
- Test chạy trong sandbox `%TEMP%\rg-test-*` với `AGENT_RESOURCE_HOME` riêng. Khi kiểm tay UI cũng phải dùng `AGENT_RESOURCE_HOME` riêng và config trỏ tempRoot/workspace/cache giả; không bao giờ dọn dữ liệu thật của người dùng.
- Trong test đừng gán lại biến dùng chung `$cache`, `$ws`, `$tmp`, `$home_`. Tiến trình thử phải ở mức ưu tiên Normal (runner CI chạy dưới Normal).
- `Documents`/`Desktop` nằm trong `protected.segments` mặc định nên fixture phải dùng thư mục khác.
- POST API cần header `X-RG-Client: ui`; body policy là `{policy:{...}, pin}`. Đặt PIN bằng `Set-RgPin` (sau khi nạp `rg-common.ps1`) vì `setpin` cần console.
- Chụp UI: dùng Edge headless qua CDP (`--remote-debugging-port`); `--screenshot` chụp trước khi dữ liệu về và treo vì SSE.

## Quy ước file (dễ làm hỏng nếu bỏ qua)

- Mọi `*.ps1` là UTF-8 **BOM + CRLF** (`.gitattributes` ép CRLF cho `*.ps1`, `*.cmd`). Không dùng `sed -i` và không viết chữ Việt vào `.ps1` bằng bash heredoc. Sửa bằng công cụ Edit.
- `ui/*.js|css|html` là LF, không BOM. `README.md`, `docs/TECHNOTE.md`, `plan-*.md` là CRLF; Edit giữ nguyên CRLF.
- `.gitattributes` đánh dấu `tests/`, `.github/`, `plan-*.md`, `docs/mockup/` là `export-ignore`: không vào gói release (`git archive`). Số phiên bản ở file `VERSION`; ghi thay đổi vào `CHANGELOG.md`.
- `docs/img/*.png` là ảnh giao diện cũ; vài ảnh bị `.gitignore` vì lộ tên tài khoản Windows. Đừng tự tạo hay thay ảnh.

## Bẫy PowerShell 5.1

- `ConvertFrom-Json '[]'` trả `$null`; JSON mảng trả về một đối tượng: luôn `| ForEach-Object { $_ }` trước khi `@()` hay đếm.
- `[math]::Max(0, <long>)` chọn Int32: dùng `0L`. Tham số trùng tên biến script che biến ngoài. `Get-Content` cần `-Encoding UTF8`.
- `[IO.File]::Replace` luôn lỗi trên 5.1: ghi file atomic đi qua hàm trong `rg-common.ps1`.
- Shim npm (`claude.cmd`) không chạy thẳng với `UseShellExecute = false`: dùng `Resolve-RgCli`.
- Đọc file mà tiến trình khác có thể đang ghi thì dùng `Read-RgFileShared`.

## Kiến trúc

Một watcher đơn luồng (`scripts/rg-server.ps1`, chạy nền, mutex toàn máy) lấy mẫu mỗi 15 giây → ghi `state\live.json` → phát SSE cho UI; HttpListener chỉ nghe localhost. Dữ liệu chạy thật nằm ở `~\.agent-resource\` (`state\`, `logs\`), thư mục này nằm trong vùng bảo vệ. Việc nặng (quét đĩa, dọn, tự dọn, gọi AI, nén cụm) chạy ở **tiến trình ẩn riêng** qua `Start-RgJob`, ghi tiến độ vào `state\<job>.progress.json`; job `running` mà PID đã chết được báo `error`.

Đọc nhiều file mới thấy được các luồng sau:

- **Dọn dẹp**: UI chỉ gửi *key 12 hex / pid / clusterId*, không bao giờ gửi đường dẫn. Server đọc lại `scan-candidates.json` và đi qua plan → approve → `Invoke-RgApply` (`rg-common.ps1`, allowlist + revalidate). Đây là **đường xoá duy nhất**. Vùng bảo vệ luôn thắng (so khớp tiền tố hai chiều); dữ liệu quét cũ hơn 12 giờ bị từ chối.
- **Tự động hoá** (`rg-autonomy.ps1`): mọi hành động đi qua `Invoke-RgAction` (registry, mức tự chủ L0–L3 theo nhóm, journal, nhật ký). Nâng L3 hoặc nới chính sách khi mode `on` cần PIN (PBKDF2, chỉ đặt ở console). `rguard panic` tắt chính sách và huỷ job, không cần PIN.
- **Tiến trình** (`rg-proc.ps1`): file này không được chứa `Stop-Process`/`.Kill(`/`taskkill`. Mọi lần kết thúc tiến trình đi qua `Stop-RgProcessVerified` (kiểm lại PID + thời điểm khởi động + tên) và điều kiện ở `Get-RgProcEndVerdict`; chỉ kill nhóm `build`/`test`/`dev` có trong ledger.
- **Trợ lý AI** (`rg-agent.ps1`, `rg-agents.ps1`, `rg-assistant.ps1`): chỉ gửi *metadata* (không nội dung file, đường dẫn user thay bằng `~`). `Invoke-RgLlmJson` gọi nhà cung cấp đã chọn (claude/codex/gemini qua CLI, ollama/openai qua HTTP; khoá API chỉ lấy từ biến môi trường). Kết quả luôn qua `Test-RgJsonShape` và bộ lọc an toàn: key lạ bị loại, mục bảo vệ bị ép `keep`, `clean` chỉ chọn sẵn ô, không bao giờ tự xoá. Agent chỉ *đề xuất*; công cụ giữ sự thật.
- **Kết nối agent**: `Invoke-RgAgentTool` dùng chung cho MCP stdio (`rg-mcp.ps1`) và HTTP `/api/connect/v1/*`; hook của Claude Code/Gemini/Cursor vào `rg-hook.ps1` (luôn thoát 0 khi lỗi nội bộ). Danh mục agent khai ở `config.default.json` (`agents.catalog`).
- **UI** (`ui/`): `core.js` (`RG.human`, biểu đồ), `viz.js`, một file `p-*.js` mỗi trang (hash `#home #disk #mem #settings`, hash cũ ánh xạ trong `boot.js` `LEGACY`). Job mới phải đi qua `RG.startJob` để `RG.watchJobs` không đọc nhầm bản ghi lượt trước.

Bất biến an toàn không được nới: tự dọn mặc định tắt; file cá nhân không bao giờ tự xoá; agent không bao giờ gỡ bảo vệ hay nới policy (chỉ được *thêm* bảo vệ có thời hạn 30 ngày); POST bắt buộc `X-RG-Client: ui` và kiểm `Host`.

## Khi sửa prompt gửi cho AI

Prompt nằm trong `Get-RgAgentPrompt` và `Invoke-RgClusterAgentEval` (`scripts/rg-agent.ps1`), schema ngay bên trên chúng. Các câu “CHỈ”/“KHÔNG”/“phải là keep” có hậu xử lý tương ứng trong code; nếu đổi prompt thì đổi cả bộ lọc và test (`Acceptance*.ps1`) cùng lúc. Lệnh `claude` chạy với cwd `state\agent-cwd` ngoài repo nên file này không bị nạp vào các lượt đánh giá.

## Tài liệu và nguồn sự thật

- `docs/TECHNOTE.md`: kiến trúc, API, chính sách, bẫy. `README.md`: người dùng cuối. `docs/ui-yeu-cau-va-quyet-dinh.md`: quyết định UI và số đo hook thật.
- `plan-experience.md`: kế hoạch **đang làm** (chẩn đoán dài hạn có AI, onboarding theo dự án, preflight dự đoán) kèm mong muốn của người dùng và quyết định đang chờ; đọc file này trước tiên.
- `plan-ux-impact.md`, `plan-automation.md`, `plan-product.md`: kế hoạch đã xong, có checkbox và nhật ký bàn giao; tra cứu khi đụng hạng mục cũ.
