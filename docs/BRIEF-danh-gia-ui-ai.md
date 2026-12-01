# Resource Guard — Bản tổng hợp để đánh giá UI/UX và tính năng AI

> Mục đích: đưa cho một agent bên ngoài (chưa từng thấy repo) đủ ngữ cảnh để **đánh giá UI/UX và các tính năng hiện có, đặc biệt phần ứng dụng AI**, rồi đề xuất giải pháp cụ thể.
> Trạng thái mã nguồn: nhánh `feature/automation-assistant`, phiên bản `0.9.0`, 796 test nghiệm thu xanh (2026-11-14). Tài liệu lập 2026-12-01.
> Ngôn ngữ sản phẩm: **tiếng Việt** (UI, log, prompt). Đề xuất của bạn có thể viết tiếng Việt hoặc Anh, nhưng chữ hiển thị trên UI phải là tiếng Việt.

---

## 0. Cách dùng tài liệu này (dành cho agent đánh giá)

1. Đọc mục 1–3 để hiểu sản phẩm, ràng buộc cứng và các nguyên tắc không được phá.
2. Đọc mục 4 (giao diện) và mục 5 (AI) — đây là phạm vi đánh giá chính.
3. Mục 6 là **các điểm yếu tác giả tự quan sát khi đọc code**. Chúng là giả thuyết, **chưa được kiểm chứng với người dùng thật** (repo không có nghiên cứu người dùng nào). Hãy xác nhận, bác bỏ hoặc bổ sung bằng suy luận của bạn.
4. Mục 7 là các câu hỏi cụ thể cần bạn trả lời. Mục 8 là định dạng trả lời mong muốn.
5. Phụ lục A–C chứa nguyên văn prompt, schema JSON và dạng payload gửi cho AI để bạn đánh giá chất lượng prompt/thiết kế.

Lưu ý: bạn **không có quyền chạy hay sửa code**; chỉ có tài liệu này (và ảnh chụp nếu người dùng đính kèm). Nếu cần thông tin chưa có ở đây, hãy ghi rõ là *thiếu dữ kiện gì* thay vì đoán.

---

## 1. Sản phẩm là gì

**Resource Guard** là công cụ **PowerShell + UI web thuần (vanilla JS)** theo dõi RAM/đĩa trên **máy dev Windows**, dọn dẹp có kiểm soát, và kết nối với các **coding agent** (Claude Code, Codex CLI, Gemini CLI, Cursor…) để không để agent làm cạn tài nguyên máy.

Người dùng mục tiêu: lập trình viên dùng nhiều coding agent, máy thường thiếu ổ đĩa (đặc biệt ổ C) và RAM (8–16 GB), có nhiều thư mục sinh lại được (`node_modules`, `bin/obj`, cache NuGet/npm, bộ cài trong Downloads).

Giá trị cốt lõi theo chủ sản phẩm: **người dùng phải *cảm nhận có một trợ lý AI quản lý tài nguyên máy mình*** — lập báo cáo file nên xoá/nén/chuyển sang tự động dọn; với tiến trình thì nói được cái nào là cái nào, nguồn gốc, đang phục vụ việc gì. Nhưng **AI chỉ là một mức của cơ chế, không phải điều kiện để app chạy** (phase 1 phải đáng tin khi không có AI).

### Bốn việc chính của app
1. **Theo dõi**: lấy mẫu RAM/commit/CPU/đĩa mỗi 15 giây, hiển thị realtime (SSE).
2. **Hiểu ổ đĩa**: quét phân bố dung lượng theo nhóm, treemap, "cái gì chiếm chỗ".
3. **Dọn dẹp có kiểm soát**: thủ công (chọn → xem trước ảnh hưởng → xác nhận → có thể khôi phục) và tự động theo chính sách (mặc định **tắt**).
4. **Trợ lý AI + kết nối agent**: đánh giá/gợi ý, báo cáo theo cụm tệp, giải thích tiến trình, lease/preflight cho agent.

### Môi trường chạy (ràng buộc cứng)
- Chỉ **Windows PowerShell 5.1** (`powershell.exe`); không dùng `pwsh`, không Python. Không có bước build, không bundler, **UI không thư viện ngoài**.
- Một **watcher đơn luồng** nền (mutex toàn máy) + `HttpListener` chỉ nghe localhost. Việc nặng (quét đĩa, dọn, gọi AI) chạy ở tiến trình ẩn riêng, ghi tiến độ vào file; UI poll/nhận SSE.
- Giao diện mở trong **cửa sổ ứng dụng** Edge/Chrome (`--app`), có sáng/tối, responsive (kiểm ở 1280/980/400 px), có aria và điều hướng bàn phím.
- Chi phí đo thực: một tick lấy mẫu ~130 ms (sau tối ưu), server ~140 MB RAM.

---

## 2. Kiến trúc tóm tắt

```
rg.ps1 start ──► rg-server.ps1 (watcher đơn luồng, mutex Local\ResourceGuardWatcher)
   vòng lặp: lấy mẫu 15s → ghi state\live.json → phát SSE;  HttpListener REST + SSE (localhost)
   ├─ Start-RgJob ──► tiến trình ẩn riêng, ghi state\<job>.progress.json
   │     rg-scan (quét đĩa/ứng viên) · rg-cleanup (dọn mục người dùng tick) · rg-auto (tự dọn)
   │     rg-agent (gọi AI đánh giá) · rg-assistant-act (nén/dọn một cụm)
   ├─ Invoke-RgAction (rg-autonomy.ps1) — cửa duy nhất cho tác nhân không phải người
   │     registry 5 action · mức tự chủ L0–L3 theo nhóm · journal ghi-trước · nhật ký
   ├─ Invoke-RgApply (rg-common.ps1) — ĐƯỜNG XOÁ DUY NHẤT (allowlist + revalidate + vùng bảo vệ)
   ├─ rg-mcp.ps1 (MCP stdio) + /api/connect/v1/* (HTTP) + rg-hook.ps1 (hook agent)
   └─ ui\*  vanilla JS + SVG: core.js, viz.js, boot.js, một p-*.js mỗi trang
```

Dữ liệu chạy thật nằm ở `~\.agent-resource\` (`state\`, `logs\`) — thư mục này nằm trong vùng bảo vệ.

**Luồng dọn dẹp**: UI chỉ gửi **key 12 hex / pid / clusterId**, *không bao giờ gửi đường dẫn*. Server đọc lại dữ liệu quét → plan → approve → `Invoke-RgApply`. Dữ liệu quét cũ hơn 12 giờ bị từ chối. Mọi xoá/nén/kết thúc tiến trình ghi journal `intent` trước, `done|failed` sau.

---

## 3. Bất biến an toàn — KHÔNG được đề xuất nới lỏng

Mọi đề xuất của bạn phải nằm trong các ràng buộc này. Nếu một ý tưởng hay cần phá chúng, hãy nêu rõ nó phá điều nào và vì sao đáng để chủ sản phẩm cân nhắc, nhưng **mặc định coi là không được**.

1. Tự động dọn **mặc định tắt**.
2. **File cá nhân không bao giờ tự xoá** (tối đa là "duyệt rồi nén zip có xác minh, khôi phục được"). `Documents`, `Desktop` nằm trong vùng bảo vệ mặc định.
3. Mọi lần xoá đi qua một đường duy nhất (`Invoke-RgApply`). **Vùng bảo vệ luôn thắng** (so khớp tiền tố hai chiều), kể cả khi người dùng tick tay hay AI đề xuất.
4. **AI chỉ đề xuất, không thi hành.** Agent không phát shell tuỳ ý; chỉ chọn `id` trong registry 5 action (`clean-cache`, `archive-cluster`, `clean-cluster`, `end-process`, `lower-priority`) với tham số có schema. AI **chỉ được thêm bảo vệ có thời hạn 30 ngày**, không bao giờ gỡ bảo vệ hay nới policy, không tự cấp quyền tự động cho nhóm mới.
5. Kết quả AI luôn qua `Test-RgJsonShape` + bộ lọc an toàn: key/clusterId lạ bị loại, mục bảo vệ bị ép `keep`, `clean` với họ file cá nhân bị hạ thành `compress`, `clean` chỉ **chọn sẵn ô**, không bao giờ tự xoá.
6. **Riêng tư**: AI chỉ nhận **metadata** (tên nhóm, kích thước, tuổi, họ file, đuôi, % tải từ web). Không gửi nội dung file; đường dẫn user thay bằng `~`; payload cụm không có đường dẫn đầy đủ hay tên file. Hook agent không lưu prompt/transcript. Có nút xem trước đúng payload sẽ gửi. Khoá API chỉ lấy từ biến môi trường.
7. POST bắt buộc header `X-RG-Client: ui`, kiểm `Host`, server chỉ nghe localhost. **PIN** (PBKDF2) bắt buộc để bật mode `on`, nới policy khi đang `on`, hoặc nâng nhóm lên L3; đặt PIN **chỉ ở console**. Sai 5 lần khoá 5 phút.
8. **Dừng khẩn cấp** (`panic`) luôn dùng được, không cần PIN: tắt chính sách + huỷ job nền.
9. Kết thúc tiến trình chỉ với allowlist theo lớp (build, test, dev server, package manager, compiler, language server); hệ thống/bảo mật/dịch vụ/Docker/SQL/WSL/chính Resource Guard không bao giờ. Kiểm lại PID + thời điểm khởi động + tên ngay trước khi làm.

### Mức tự chủ theo nhóm (policy.autonomy.<nhóm>)
`L0` Tắt · `L1` Đề xuất · `L2` Chờ duyệt rồi làm · `L3` Tự động trong phạm vi được cấp. Mặc định L1 (nhóm có category cũ kế thừa category). Nâng L3 cần PIN. Tự hạ mức khi bị khôi phục nhiều; đề nghị nâng khi N lượt chạy thử không bị khôi phục. **Chưa nhóm nào được bật L3 trên máy thật** — cần chạy thử ≥ 1 tuần.

---

## 4. Giao diện hiện tại

Sidebar + **4 màn**. Hash cũ ánh xạ về hash mới (`#overview/#agent → #home`, `#clean/#policy → #disk`, `#cpu → #mem`).

| Màn (hash) | Nội dung chính |
|---|---|
| **Trang chủ** `#home` | Câu trạng thái; **mức sẵn sàng** build/test/agent; thanh **tác động từng ổ** (trước → sau); **kế hoạch đề xuất tất định** ("nên làm gì": nút *Xem* chỉ chuyển sang màn khác với mục chọn sẵn); **Báo cáo của trợ lý** (cụm tệp: Nén / Dọn / Giữ, nút *Xem máy này*, *Nhờ agent đánh giá*, *Để sau*); banner khi tự dọn xong mà vẫn vượt mốc; nút **Dừng khẩn cấp**; "Resource Guard đã làm gì" (dòng thời gian → biên lai); chỉ số chi tiết thu gọn |
| **Ổ đĩa** `#disk` | Dọn dẹp + chính sách hợp nhất: **một thanh dung lượng** 5 đoạn, **mốc tự dọn kéo ngay trên thanh**, dải trạng thái mỏng; donut + treemap (treemap là *phản chiếu* donut); danh sách "Việc có thể làm" (có cột *Hành động*: xoá vĩnh viễn / nén zip rồi xoá / kết thúc tiến trình / chỉ báo cáo…); nhóm "Cần bạn xem lại" (mở ngăn kéo hỏi AI); "Agent đang giữ"; "Bản đã nén" (khôi phục); hộp xác nhận có thanh trước → sau |
| **Tiến trình** `#mem` | RAM xếp chồng, CPU + điểm đánh dấu sự kiện, bảng tiến trình; **ngăn kéo** theo từng tiến trình: lịch sử, what-if, hạ ưu tiên (đảo ngược được), **Giải thích tiến trình** (tất định, có nguồn), kết thúc tiến trình có xác nhận trước → sau |
| **Cài đặt** `#settings` | Chu kỳ, ngưỡng, giao diện, chạy cùng Windows/lối tắt; thẻ **Mức tự chủ** theo nhóm; thẻ **Kết nối agent** (trạng thái từng agent + "Cách kết nối" kèm đoạn cấu hình để sao chép); thẻ **Trợ lý AI đánh giá** (chọn nhà cung cấp, nút Thử); thẻ **Giới thiệu** (phiên bản, thư mục dữ liệu, chi phí thực đo) |

Thư viện dùng chung: `core.js` (`RG.human` — nhãn tiếng Việt cho lý do/sự kiện, `RG.lineChart`, `RG.startJob`/`RG.watchJobs`), `viz.js` (`impactBar`, `treemap`, `stackArea`, `RG.drawer`, `RG.receipt`), `p-agent.js`, `p-connect.js`, `p-setup.js` (hộp lần đầu).

### Quyết định UI đã chốt của chủ sản phẩm (đi trước mọi thứ khác khi mâu thuẫn)
- UI phải **rõ ràng trước**; luồng thủ công phải chạy đầy đủ (xem ổ → hiểu cái gì chiếm chỗ → chọn nhóm → xem trước ảnh hưởng → dọn → khôi phục).
- Treemap chỉ là phản chiếu của donut; donut luôn hiện.
- **Một** thanh dung lượng, mốc tự dọn kéo ngay trên đó; khi nghỉ chỉ hiện nhãn ngắn, rê/kéo mới hiện chi tiết; mốc diễn đạt theo "đã dùng quá X GB".
- Trang Bộ nhớ không cần thanh riêng cho các mức trạng thái.
- Mốc tự dọn chỉ là **điều kiện kích hoạt**, không phải đích; luồng: phát hiện áp lực → tự dọn nhóm được phép → đo lại → đã phục hồi thì dừng, chưa thì **hỏi người dùng** mục cần duyệt. Nhóm cần duyệt (`node_modules`, `bin/obj`) **luôn xác nhận**.
- Nguyên tắc làm việc: đánh giá đàng hoàng rồi mới sửa; thêm/bỏ nút, màn, luồng phải đối chiếu mockup; kiểm bằng UI chạy thật, không chỉ test pass.

### Việc UI còn dang dở (đã biết)
- **U7**: nhóm "Tệp tạm & cache" kiểu PC Manager (mục không có tiến trình nào giữ thì vào nhóm dọn được) — chưa làm hoàn chỉnh.
- Ảnh `docs/img` là giao diện cũ, trên sandbox trống dữ liệu (ô "Việc có thể làm" và "Báo cáo của trợ lý" ở trạng thái trống). **Chưa có ảnh UI thật có dữ liệu** để đánh giá — người dùng có thể đính kèm ảnh chụp riêng.
- Chưa kiểm tay đủ: theme tối + 400 px cho Trang chủ, chỉ dùng bàn phím, ổ D, một lượt dọn thật trên fixture (PIN/admin/zip).
- Số "14 ngày qua chạm … lần" trong chi tiết mốc chưa nối dữ liệu.

---

## 5. Ứng dụng AI hiện tại (phạm vi đánh giá chính)

### 5.1 Bản đồ các điểm AI chạm vào người dùng

| # | Tính năng | Ở đâu trên UI | Đơn vị đánh giá | Có AI? |
|---|---|---|---|---|
| A | **Kế hoạch đề xuất** ("nên làm gì trước") | Trang chủ | ổ / bước dọn | **Không** (tất định, `New-RgAdvice`) |
| B | **Báo cáo của trợ lý — cụm tệp** | Trang chủ | **cụm** (gom theo thư mục cha × họ file × bậc tuổi) | Luật tất định *luôn có*; AI là tuỳ chọn (nút "Nhờ agent đánh giá") |
| C | **Hỏi trợ lý AI** (đánh giá tổng quát) | Ngăn kéo, mở từ nhóm "Cần bạn xem lại" ở Ổ đĩa | **từng ứng viên dọn** (≤ 50 + ≤ 20 mục "cần xem lại") + toàn máy | Có |
| D | **Bảo vệ do agent giữ** | Khối "Agent đang giữ" ở Ổ đĩa | đường dẫn | Có (verdict `keep`+`high` → bảo vệ 30 ngày) |
| E | **Gợi ý chính sách** | Trong ngăn kéo C, nút "Áp vào bản nháp" | nhóm category | Có |
| F | **Giải thích tiến trình** | Ngăn kéo ở màn Tiến trình | tiến trình | **Không** (tất định: vai trò, cây cha, service, đường cài, chữ ký, đang phục vụ job nào) |
| G | **Nhà cung cấp AI** | Cài đặt | — | claude / codex / gemini (CLI), ollama / API tương thích OpenAI (HTTP) |
| H | **Kết nối agent → app** | Cài đặt + MCP + HTTP + hook | phiên/lease | Không phải LLM: agent *gọi* Resource Guard |

### 5.2 Luồng B — Báo cáo của trợ lý (cụm)
1. **Kiểm kê** metadata (chỉ tên/kích thước/mtime/atime/đuôi/cờ `Zone.Identifier` = "tải từ web"; không đọc nội dung): các gốc `Downloads`, `Documents`, `Desktop` + "góc khuất" (`%LOCALAPPDATA%`, `%APPDATA%` — chỉ phần mở rộng DB/backup lớn ≥ 1 MB). Giới hạn 40 000 file / 90 giây / sâu 12.
2. **Gom cụm tất định**: khoá = (thư mục cha, họ file, bậc tuổi) → `clusterId` ổn định, nhãn dễ đọc ("hơn 20 file Excel trong Downloads"). Cụm dưới ngưỡng tối thiểu (mặc định 3 file, 50 MB) bị bỏ. Cụm nằm trong vùng bảo vệ bị loại.
3. **Verdict bằng luật** (chạy được khi không có AI, tối đa 3 giá trị `keep | compress | clean`):
   - cụm "góc khuất": luôn `keep` (chỉ báo cáo);
   - chưa đụng < 30 ngày: `keep`;
   - bộ cài đã tải ≥ 30 ngày: `clean`; file tạm ≥ 14 ngày: `clean`;
   - ảnh/video/âm thanh/file nén: `keep`;
   - còn lại ≥ 90 ngày: `compress` (nén zip có xác minh, khôi phục được); ngược lại `keep`.
4. **AI (tuỳ chọn)**: nhận ≤ 40 cụm lớn nhất chưa có verdict AI còn mới, trong ngân sách ~16 000 ký tự JSON; trả `verdicts[]`. Verdict AI được **nhớ 30 ngày** theo `verdictKey` (thư mục, họ, bậc dung lượng, ngày sửa mới nhất) — đổi nội dung thì tự hết hiệu lực. Mọi verdict qua `ConvertTo-RgSafeVerdicts`.
5. **Hành động trên cụm**: UI chỉ gửi `{clusterId, action: compress|clean|dismiss}`; server tự giải ra danh sách tệp; mỗi tệp đi qua plan → approve → apply. Có hộp xác nhận. "Để sau" ẩn cụm 30 ngày.
6. **Ước lượng giải phóng**: `clean` = toàn bộ dung lượng; `compress` = **cố định 50%** (đã biết là sai với `.xlsx/.docx/.zip/.jpg/.mp4` vốn đã nén — chưa quyết định sửa, xem 5.6).

### 5.3 Luồng C — Hỏi trợ lý AI (đánh giá tổng quát)
- Người dùng bấm "Hỏi trợ lý" → job nền `rg-agent.ps1` → gọi nhà cung cấp đang chọn → kết quả vào `state\agent-last.json` → UI hiện **Kết luận** (`severity`: Ổn / Cần theo dõi / Nên xử lý + `summary` 1–2 câu), **Phát hiện** (disk/ram/cpu/process/policy), **Đánh giá từng mục** (P1–P5, verdict Nên dọn / Nên giữ / Xem lại, độ tin cậy, lý do), **Gợi ý chính sách**.
- Verdict `clean` của AI **chỉ chọn sẵn ô** ở trang Ổ đĩa; không tự xoá. Verdict `keep`+`high` cho đường dẫn loại `delete` ghi thành bảo vệ 30 ngày (tối đa 200 mục), có nút "Bỏ giữ" từng mục.
- Payload (chỉ metadata, xem phụ lục C): máy (RAM/commit/CPU/ổ), top tiến trình, **phân bố đĩa theo nhóm** (top 8 mục mỗi nhóm kèm `idleDays`), ≤ 50 ứng viên dọn (kèm `toolRisk`, `toolReason`, `userProtected`, `agentKept`, `belowAgeFloor`), kế hoạch tất định máy đã lập, tóm tắt chính sách. ~12 KB.
- Đo thực: **~37 giây / lượt, ~US$0,006** (Claude Haiku `--effort high`), có nút xem trước đúng payload.

### 5.4 Nhà cung cấp & độ tin cậy đầu ra
- `provider = auto` lấy cái đầu tiên dùng được. Với CLI: prompt qua stdin, schema qua cờ (nếu CLI hỗ trợ) hoặc nhét vào prompt. Với HTTP: `ollama` (hoàn toàn cục bộ, `format`=schema), `openai` (`response_format: json_schema`; dùng được với OpenRouter, LM Studio, vLLM…).
- Mọi đầu ra: tách JSON đầu tiên → `Test-RgJsonShape` (kiểu, `required`, `enum`, `items`) → bộ lọc an toàn.
- **Thực trạng kiểm thử**: chỉ `claude` được thử với sản phẩm thật. `codex`, `gemini`, `ollama`, `openai` mới kiểm bằng CLI/máy chủ **giả** trong test. Cờ CLI bên thứ ba nằm trong config để người dùng chỉnh.

### 5.5 Chiều ngược lại: agent kết nối vào Resource Guard (H)
- **MCP stdio** (`rg-mcp.ps1`, JSON-RPC 2.0): Các công cụ **chỉ đọc/tư vấn/giữ chỗ** — `resource_status`, `preflight {task: build|test|subagent}` (allow/warn/deny + giữ chỗ RAM), `release`, `session {start|heartbeat|end}`, `cleanup_candidates` (chỉ đọc), `explain_process`. Không có công cụ xoá hay kết thúc tiến trình.
- **HTTP** `/api/connect/v1/{status,session,preflight,release}` cho script/CI.
- **Hook**: Claude Code (đã đo thật: `SessionStart`, `UserPromptSubmit`, `Stop`, `SessionEnd`; `PreToolUse/PostToolUse/SubagentStop` chưa kích hoạt thực tế). Gemini CLI, Cursor: theo tài liệu công khai, **chưa đo**. Codex: **chưa xác minh giao thức**.
- **Bọc lệnh** `rguard wrap -Agent aider -- <lệnh>` cho agent không có hook/MCP.
- Danh mục 11 agent khai báo trong config (Claude Code, Codex CLI, Gemini CLI, Cursor, Copilot CLI, VS Code/Cline/Roo, Windsurf, opencode, Goose, Aider, Ollama). `rguard connect <agent>` chỉ **in** đoạn cấu hình, không tự sửa file của agent.
- Chính sách preflight theo trạng thái máy (`Normal/Caution/Restricted/Critical`): ví dụ subagent: allow/warn/deny/deny. Không có phản hồi từ server: build/test chạy tiếp (cảnh báo), subagent chặn khi Nguy cấp, hoãn khi Hạn chế.

### 5.6 Quyết định/việc đang treo liên quan AI
- Ước lượng nén cố định 50% → báo "tiết kiệm ~39 MB" cho cụm `.xlsx` nhưng thực tế giải phóng ≈ 0. Đề xuất đang chờ duyệt: loại đuôi đã nén khỏi verdict `compress` (ảnh hưởng 4 khẳng định test).
- `Documents`/`Desktop` nằm trong `protected.segments` mặc định ⇒ cụm thực tế **chủ yếu chỉ ra từ `Downloads`** (và góc khuất ở `AppData`, chỉ báo cáo). Muốn trợ lý nhìn thư mục khác phải sửa danh sách bảo vệ.
- Giải thích tiến trình chưa qua AI (D4 để tất định). Hook chưa có cho Codex. Job Object / giới hạn RAM theo nhóm tiến trình: **ngoài phạm vi**.
- Chưa quyết: có cho nhóm "cần duyệt" tự dọn nếu bật riêng (đang nghiêng về luôn xác nhận); mức cao nhất cho file cá nhân (đề xuất đang áp dụng: "duyệt rồi nén").

---

## 6. Điểm yếu tác giả quan sát được (giả thuyết cần bạn kiểm chứng)

> Đây là kết quả đọc code, **không phải kết quả thử nghiệm với người dùng**. Mức độ nghiêm trọng là phán đoán của tác giả.

### 6.1 UI/UX và luồng AI
1. **AI rải ở nhiều nơi, không có một "điểm vào" thống nhất.** Cùng là "trợ lý AI" nhưng: Báo cáo cụm (Trang chủ, nút "Nhờ agent đánh giá"), Ngăn kéo "Hỏi trợ lý AI" (mở từ Ổ đĩa), Gợi ý chính sách (trong ngăn kéo), Cài đặt (chọn nhà cung cấp). Hai lượt đánh giá khác nhau (cụm vs ứng viên) dùng **hai prompt, hai schema, hai job, hai nơi lưu kết quả** (`verdicts.json` vs `agent-last.json`); người dùng không biết nên bấm nút nào, hay hai kết quả liên quan thế nào.
2. **Trải nghiệm "hỏi rồi chờ 10–40 giây" một lượt, không tương tác.** Không streaming, không tiến độ chi tiết (chỉ spinner + câu "đang chờ …"), không hỏi tiếp ("vì sao mục này nên giữ?", "nếu tôi giữ cái này thì còn bao nhiêu GB?"), không hội thoại. AI hiện như một báo cáo tĩnh, ít cảm giác "trợ lý".
3. **Người dùng phải chủ động bấm** để AI làm việc; AI không chủ động nhắc đúng lúc (ví dụ khi sắp đầy ổ, khi build vừa kết thúc, khi một cụm vừa đủ tuổi nén). Cảm giác "trợ lý quản lý máy mình" chủ yếu đến từ các thứ tất định.
4. **Không rõ ranh giới "luật" vs "AI" cho người dùng.** Chỉ có nhãn nhỏ `luật`/`agent` ở mỗi cụm. Người dùng không thấy AI *thêm giá trị gì* so với luật (verdict khác luật ở đâu, vì sao), nên khó biết có đáng bấm/trả phí không.
5. **Không có vòng phản hồi.** Bấm "Để sau" (ẩn 30 ngày), "Bỏ giữ", hoàn tác nén, hay bỏ tick một ô AI chọn sẵn — **không** được đưa ngược vào lần đánh giá sau (chỉ tỉ lệ khôi phục được dùng để tự hạ mức tự chủ). AI có thể lặp lại cùng gợi ý người dùng đã bác bỏ.
6. **Độ tin cậy chỉ có 3 mức (low/medium/high)** kèm một câu lý do ≤ 200 ký tự; không có bằng chứng có thể kiểm tra (vd. "12 file, mới nhất 214 ngày, 100% tải từ web"), không có "AI không thấy gì" (giới hạn nhận biết được nói rõ ở đâu).
7. **Số liệu nén sai** (50% cố định) làm hỏng niềm tin vào con số "giải phóng ~X GB", vốn là con số nổi bật nhất trên Trang chủ.
8. **Nhiều nội dung dày, thuật ngữ nội bộ**: "cụm", "verdict", "L0–L3", "lease", "preflight", "vùng bảo vệ", "agent giữ", "Chạy thử"… Người dùng mới có thể khó hiểu. Có hộp lần đầu và `RG.help` nhưng chưa có onboarding theo ngữ cảnh.
9. **Trang chủ nhiều khối** (trạng thái, sẵn sàng, tác động từng ổ, kế hoạch, báo cáo trợ lý, banner, đã làm gì, chỉ số) — chưa rõ thứ tự ưu tiên thị giác, đặc biệt khi *chưa có dữ liệu* (trạng thái rỗng) hoặc khi nhiều ổ.
10. **Cảnh báo/ứng dụng chủ yếu chỉ hiển thị trong trang**: chưa thấy kênh thông báo ngoài app (toast hệ thống/tray) cho các sự kiện quan trọng (đầy ổ, tự dọn xong vẫn thiếu, agent bị chặn bởi preflight).
11. **Phạm vi nhìn của trợ lý hẹp**: do `Documents`/`Desktop` được bảo vệ, báo cáo cụm thực tế gần như chỉ có `Downloads` ⇒ có thể "trống" với nhiều người dùng, tạo cảm giác tính năng chính không có gì để làm.

### 6.2 Thiết kế AI/prompt
1. AI **không thấy tên file** (kể cả mẫu) ở cụm, chỉ thấy họ file + đuôi + số lượng + tuổi + thư mục + % tải web. Đây là chủ ý riêng tư nhưng giới hạn khả năng phân biệt "bản scan hợp đồng" với "export tạm". Chưa có cơ chế để người dùng **chủ động cho phép** chia sẻ thêm tên file ở mức cụm (opt-in) kèm xem trước.
2. Payload ứng viên **có đường dẫn đã thay `~`** (khác với payload cụm không có đường dẫn) — hai chuẩn riêng tư khác nhau trong cùng một sản phẩm.
3. Prompt dài, nhiều quy tắc "CHỈ/KHÔNG", mỗi quy tắc có hậu xử lý tương ứng trong code; sửa prompt phải sửa lọc + test cùng lúc. Chưa có **bộ đánh giá chất lượng (eval set)** cho prompt: không đo được AI có *tốt hơn luật* hay không, có nhất quán giữa các lần/nhà cung cấp không.
4. Mặc định dùng model nhỏ (Haiku). Chưa có chiến lược **chọn model theo độ khó**, hoặc phân tầng (luật → AI nhỏ → AI lớn cho ca khó), hoặc kết hợp nhiều nhà cung cấp.
5. **Không có bộ nhớ dài hạn về người dùng/dự án** ngoài cache verdict 30 ngày: AI không biết "repo này đang làm", "thư mục này là dữ liệu thí nghiệm". Tín hiệu "dự án đang dùng" chỉ gián tiếp qua `idleDays`.
6. AI chưa dùng **dữ liệu tiến trình/lease/lịch sử build** mà app đã có (agent nào đang chạy, repo nào đang build, ledger) để suy luận "node_modules của repo này đang dùng".
7. **Giải thích tiến trình hoàn toàn tất định** (bảng luật regex trong config): đúng và rẻ, nhưng không thích ứng được với tiến trình lạ; AI chưa được dùng để diễn đạt/lập luận trên dữ liệu có cấu trúc đã có.
8. `policySuggestions` thường để trống theo prompt; **chưa có đề xuất "nâng nhóm lên mức tự động"** dựa trên số liệu chạy thử (phần này hiện do bộ đếm tất định ở thẻ Mức tự chủ làm, không qua AI — và AI bị cấm `promote-auto`).
9. Kết quả đánh giá tổng quát lưu **một bản duy nhất** (`agent-last.json`); không có lịch sử để so sánh lượt này với lượt trước ("tuần trước bạn có 12 GB gợi ý, đã làm 8 GB").

### 6.3 Kết nối agent
1. Chỉ Claude Code có số đo hook thật; Gemini/Cursor theo tài liệu; Codex chưa có ⇒ độ tin cậy của "kết nối agent" không đồng đều giữa các agent, nhưng UI hiển thị tương tự nhau.
2. `rguard connect` chỉ in cấu hình, người dùng tự dán ⇒ ma sát cao khi cài. (Quyết định cố ý vì an toàn: không tự sửa file cấu hình agent.)
3. MCP chỉ có công cụ (tools); chưa dùng **resources/prompts** của MCP, chưa có công cụ để agent *đề xuất* một dọn dẹp cho người dùng duyệt (ví dụ "tôi cần thêm 5 GB để build, hãy xem xét X").
4. Chưa có phản hồi hai chiều rõ ràng cho người dùng: khi preflight chặn/hoãn một agent, người dùng thấy gì và làm gì (cho phép tạm thời? hạ ưu tiên?).

### 6.4 Sản phẩm
- Chưa có số liệu sử dụng thật (telemetry cố ý không có), chưa có nghiên cứu người dùng, chưa có chuỗi onboarding đo được.
- Chỉ tiếng Việt; chưa có i18n.
- Chưa có kênh phát hành (cài đặt bằng `install.ps1` từ bản clone/gói git archive).

---

## 7. Câu hỏi cần bạn trả lời

### Nhóm AI (ưu tiên cao nhất)
1. **Hợp nhất trải nghiệm AI**: nên thiết kế *một* "Trợ lý" (một điểm vào, một thuật ngữ, một nơi lưu kết quả, một loại thẻ đề xuất) thay cho cụm/ứng viên/chính sách tách rời? Đề xuất kiến trúc thông tin + wireframe dạng text cho Trang chủ và ngăn kéo.
2. **Từ báo cáo tĩnh sang "trợ lý" thật** mà vẫn tôn trọng bất biến mục 3: gợi ý các tương tác (hỏi tiếp, giải thích sâu, what-if "nếu dọn mục này thì…", xác nhận hàng loạt có kiểm soát), chủ động nhắc đúng thời điểm (trong app và ngoài app), và các trạng thái chờ tốt hơn (tiến độ theo bước, trả kết quả dần).
3. **Giá trị gia tăng của AI so với luật**: AI nên làm *gì* mà luật làm kém? Đề xuất 3–5 năng lực AI có giá trị rõ (ví dụ: phân loại cụm mơ hồ, diễn đạt lý do, phát hiện bất thường, gom cụm ngữ nghĩa từ metadata, gợi ý chính sách) và cách *chứng minh* giá trị đó cho người dùng (hiển thị "AI đổi verdict của luật ở đâu và vì sao").
4. **Vòng phản hồi và học** (học tách khỏi đổi chính sách): thiết kế cách dùng hành động của người dùng (Để sau, Bỏ giữ, hoàn tác nén, bỏ tick ô được chọn sẵn, nhấn "đúng/sai") làm tín hiệu cho lần đánh giá sau mà **không** cho AI tự cấp quyền. Dữ liệu nào lưu cục bộ, hết hạn thế nào?
5. **Riêng tư vs năng lực**: có nên có cấp chia sẻ do người dùng chọn (ví dụ: chỉ họ file → thêm tên mẫu đã ẩn bớt → thêm tên file) với xem trước và mặc định an toàn? Đánh giá rủi ro/lợi ích. Đồng thời đề xuất cách thống nhất chuẩn riêng tư giữa payload cụm và payload ứng viên.
6. **Chất lượng prompt**: đánh giá hai prompt ở phụ lục A. Chỗ nào mơ hồ, mâu thuẫn, dễ bị bịa, tốn token không cần thiết, hoặc khó đánh giá được? Đề xuất cách tách/sắp lại, few-shot, và **bộ eval** cụ thể (tiêu chí chấm, vài tình huống mẫu, ngưỡng "AI tốt hơn luật").
7. **Chiến lược mô hình/nhà cung cấp**: nên phân tầng (luật → model nhỏ → model lớn → ý kiến thứ hai)? Khi nào hợp lý dùng Ollama cục bộ làm mặc định riêng tư? Cách xử lý model nhỏ trả JSON kém? Cách kiểm thử ba nhà cung cấp chưa chạy thật.
8. **Dùng dữ liệu có sẵn của app cho AI** (tiến trình đang chạy, lease/ledger agent, lịch sử RAM/CPU theo tiến trình, nhật ký dọn/khôi phục, repo đang build) để đánh giá tốt hơn mà không phá riêng tư. Cái gì nên đưa vào payload, cái gì không?
9. **Giải thích tiến trình có AI**: có nên cho AI diễn giải lại dữ liệu có cấu trúc (giữ "công cụ giữ sự thật")? Nếu có, thiết kế guardrail để AI không bịa nguồn gốc.
10. **Tự chủ L0–L3**: đánh giá UI/luồng nâng–hạ mức hiện tại (số liệu chạy thử, đề nghị nâng, tự hạ, PIN). Có chỗ nào người dùng dễ hiểu nhầm/nâng quá tay? Cách trình bày "trợ lý đang tự làm gì trong phạm vi nào" để tạo niềm tin.
11. **Kết nối agent**: ưu tiên cải thiện nào mang lại giá trị lớn nhất (MCP resources/prompts, công cụ "đề xuất dọn để người dùng duyệt", cách trình bày khi preflight chặn agent, tự phát hiện agent đang chạy chưa kết nối rồi mời kết nối)?

### Nhóm UI/UX chung
12. Đánh giá **kiến trúc thông tin 4 màn** và Trang chủ (thứ tự, mật độ, trạng thái rỗng, nhiều ổ, lần đầu mở). Cái gì nên bỏ/gộp/đẩy xuống?
13. Đánh giá **ngôn ngữ giao diện**: thuật ngữ nào nên đổi; cách giải thích rủi ro/tác động *trước khi* bấm; hộp xác nhận.
14. **Thông báo ngoài trang** và nhắc việc: loại sự kiện nào đáng thông báo, tần suất, cách tránh phiền.
15. **Khả năng tiếp cận, bàn phím, theme tối, màn nhỏ**: rủi ro cần kiểm.
16. Đề xuất **cách đo** (không cần telemetry gửi đi): chỉ số cục bộ nào cho biết UI/AI có hiệu quả (tỉ lệ chấp nhận gợi ý, tỉ lệ hoàn tác, thời gian từ thấy → hành động, GB thật giải phóng so với ước lượng).

### Nhóm tính năng
17. Có tính năng nào **thiếu** cho đối tượng "dev dùng nhiều coding agent" mà tương thích bất biến an toàn? (ví dụ: ngân sách tài nguyên theo phiên agent, cảnh báo trước khi agent chạy build nặng, báo cáo cuối tuần, dọn theo dự án…)
18. Có tính năng nào đang **thừa/khó hiểu** nên rút gọn?
19. Lộ trình: xếp thứ tự đề xuất theo *giá trị người dùng / chi phí / rủi ro an toàn*, tách "làm ngay (≤ 1 tuần)", "tiếp theo", "để sau".

---

## 8. Định dạng trả lời mong muốn

1. **Tóm tắt điều hành** (≤ 10 dòng): 3–5 phát hiện lớn nhất và hướng đề xuất.
2. **Đánh giá theo từng mục ở mục 6**: *đồng ý / không đồng ý / thiếu dữ kiện*, kèm lập luận ngắn. Thêm các vấn đề tác giả chưa thấy.
3. **Đề xuất cụ thể**, mỗi đề xuất theo mẫu:
   - **Vấn đề / cơ hội** (một câu).
   - **Đề xuất** (hành vi người dùng thấy, wireframe text nếu là UI; schema/prompt nếu là AI).
   - **Chạm vào đâu** (màn hình, API, file nếu suy ra được từ tài liệu này).
   - **Tác động an toàn/riêng tư**: giữ đủ bất biến mục 3? Nếu chạm, nêu rõ.
   - **Công sức** (S/M/L) và **phụ thuộc**.
   - **Cách kiểm chứng** (bài kiểm thử, chỉ số cục bộ, hoặc kịch bản thử với người dùng).
4. **Lộ trình đề xuất** (làm ngay / tiếp theo / để sau).
5. **Rủi ro & điều không chắc**: nêu rõ phần nào bạn suy đoán.
6. Không đề xuất: thêm thư viện UI ngoài, bundler, `pwsh`, Python, telemetry gửi dữ liệu ra ngoài, hoặc để AI thi hành trực tiếp.

---

## Phụ lục A — Hai prompt đang dùng (nguyên văn)

### A.1 Đánh giá tổng quát (ứng viên + toàn máy) — `Get-RgAgentPrompt`
```text
Bạn là trợ lý đánh giá tài nguyên máy Windows cho công cụ Resource Guard. Công cụ đã đo toàn bộ sự thật; bạn chỉ ĐÁNH GIÁ và GỢI Ý, con người quyết định.

Quy tắc bắt buộc:
- Chỉ dùng dữ liệu JSON bên dưới. Không bịa số liệu, không suy đoán nội dung file (bạn chỉ thấy tên, kích thước, số ngày không dùng).
- "recommendations[].key" CHỈ được lấy từ "cleanupCandidates[].key". Mục có userProtected=true hoặc agentKept=true thì verdict phải là "keep".
- Verdict "keep" kèm confidence "high" sẽ được công cụ GHI NHẬN thành bảo vệ có thời hạn 30 ngày: mục đó bị ẩn khỏi danh sách dọn và không bao giờ tự dọn (chỉ áp cho đường dẫn, không áp cho tiến trình). Chỉ dùng "keep"+"high" khi có tín hiệu rõ là nên giữ: dự án đang làm (số ngày không dùng thấp, node_modules/bin/obj của repo gần đây), dữ liệu khó hoặc đắt để sinh lại, hoặc rủi ro mất dữ liệu cao. Chưa chắc thì dùng confidence "medium"/"low" hoặc verdict "review". Mục thật sự rác, sinh lại dễ thì "clean", đừng "keep" cho an toàn.
- Chỉ đề xuất verdict "clean" cho mục có action là delete hoặc kill. Mục action=report chỉ được "keep" hoặc "review".
- Số ngày không dùng chỉ là MỘT tín hiệu, không phải điều kiện quyết định. Mục có belowAgeFloor=true chưa đủ tuổi theo policy nhưng vẫn được đưa vào để bạn cân nhắc: có thể "clean" nếu loại mục sinh lại được dễ (build output, cache tải lại được), dung lượng đáng kể và disk đang thiếu; nên "keep"/"review" nếu có dấu hiệu đang dùng (tiến trình build/dev đang chạy, node_modules của dự án đang làm, rủi ro cao). Với mục belowAgeFloor, "reason" phải nêu lý do vì sao tuổi thấp vẫn xoá được (hoặc không). Người dùng luôn là người duyệt cuối cùng; mục này không bao giờ tự xoá.
- Ưu tiên (priority 1 = làm trước, 5 = sau cùng) theo dung lượng thu hồi, mức rủi ro và số ngày không dùng.
- "review.keys" là các mục máy KHÔNG tự quyết được (chưa đủ tuổi, cần quyền admin...). Hãy đánh giá các key này TRƯỚC, mỗi key một recommendation. "advice.steps" là thứ tự dọn tất định máy đã lập; đừng lặp lại nó, chỉ nhận xét khi bạn thấy bước nào nên đổi.
- "summary" phải trả lời thẳng "nên làm gì trước và vì sao" trong 1-2 câu ngắn, dựa trên số liệu (vd: ổ nào thiếu, bước nào đủ mục tiêu, mục nào cần giữ).
- "findings": các nhân tố chiếm ổ đĩa lớn/bất thường (disks[].categories, mỗi phần tử là một ổ; so sánh giữa các ổ khi có nhiều ổ), tiến trình ngốn CPU/RAM bất thường, dữ liệu quét đã cũ hoặc thiếu. Mỗi finding nêu rõ con số.
- "policySuggestions": mỗi phần tử là MỘT THAY ĐỔI so với policySummary.categories hiện tại cho kind (temp-entry, dotnet-artifact, cache-aged, node_modules, process); "setting" là chế độ MỚI (auto = tự dọn khi có áp lực, ask = chỉ hỏi tay, keep = không bao giờ đụng). Chỉ đưa khi setting KHÁC chế độ hiện tại và có lý do từ dữ liệu; thường để trống. "reason" giải thích vì sao đổi, không nhắc lại chế độ cũ.
- Viết tiếng Việt. Mỗi lý do là một câu ngắn nêu con số. Tối đa 8 findings và 15 recommendations.

DỮ LIỆU:
<payload JSON, xem phụ lục C>
```

### A.2 Đánh giá cụm tệp — `Invoke-RgClusterAgentEval`
```text
Bạn là trợ lý đánh giá file cá nhân cho công cụ Resource Guard trên Windows. Công cụ đã gom file thành CỤM và chỉ cho bạn metadata (họ file, đuôi, số tệp, MB, số ngày chưa đụng, thư mục chứa, % tải từ web). Bạn KHÔNG thấy tên hay nội dung file.
Quy tắc bắt buộc:
- Mỗi phần tử "verdicts" phải có clusterId lấy từ dữ liệu. Id lạ sẽ bị loại.
- verdict: "keep" (giữ), "compress" (nén zip có kiểm tra, khôi phục được), "clean" (xoá; CHỈ hợp lý cho bộ cài đã tải hoặc file tạm, tải/sinh lại được). Tài liệu, bảng tính, ảnh, video, mã nguồn, cơ sở dữ liệu: tối đa là "compress", công cụ sẽ tự hạ "clean" xuống "compress".
- "ruleVerdict" là gợi ý tất định của công cụ; chỉ khác nó khi có lý do từ số liệu. Nghi ngờ thì "keep" với confidence "low".
- Cụm chưa đụng dưới 30 ngày luôn "keep".
- reason: tiếng Việt, một câu ngắn nêu con số.
DỮ LIỆU:
<payload JSON cụm, xem phụ lục C>
```

Cách gọi: Claude Code `claude -p --model haiku --effort high` (cụm: `--effort medium`), schema qua `--json-schema`, prompt qua stdin; thời hạn 180 giây; ngân sách ≤ US$0,5 (cụm ≤ 0,3).

## Phụ lục B — JSON schema đầu ra

### B.1 Đánh giá tổng quát
```json
{
  "type": "object",
  "additionalProperties": false,
  "properties": {
    "summary": {
      "type": "string"
    },
    "severity": {
      "type": "string",
      "enum": [
        "ok",
        "watch",
        "act"
      ]
    },
    "findings": {
      "type": "array",
      "items": {
        "type": "object",
        "additionalProperties": false,
        "properties": {
          "area": {
            "type": "string",
            "enum": [
              "disk",
              "ram",
              "cpu",
              "process",
              "policy"
            ]
          },
          "title": {
            "type": "string"
          },
          "detail": {
            "type": "string"
          }
        },
        "required": [
          "area",
          "title",
          "detail"
        ]
      }
    },
    "recommendations": {
      "type": "array",
      "items": {
        "type": "object",
        "additionalProperties": false,
        "properties": {
          "key": {
            "type": "string"
          },
          "verdict": {
            "type": "string",
            "enum": [
              "clean",
              "keep",
              "review"
            ]
          },
          "priority": {
            "type": "integer"
          },
          "confidence": {
            "type": "string",
            "enum": [
              "low",
              "medium",
              "high"
            ]
          },
          "reason": {
            "type": "string"
          }
        },
        "required": [
          "key",
          "verdict",
          "priority",
          "confidence",
          "reason"
        ]
      }
    },
    "policySuggestions": {
      "type": "array",
      "items": {
        "type": "object",
        "additionalProperties": false,
        "properties": {
          "kind": {
            "type": "string"
          },
          "setting": {
            "type": "string",
            "enum": [
              "auto",
              "ask",
              "keep"
            ]
          },
          "reason": {
            "type": "string"
          }
        },
        "required": [
          "kind",
          "setting",
          "reason"
        ]
      }
    }
  },
  "required": [
    "summary",
    "severity",
    "findings",
    "recommendations",
    "policySuggestions"
  ]
}
```
Hậu xử lý: bỏ recommendation có key không thuộc ứng viên; `userProtected`/`agentKept` ép `keep`; `clean` trên mục `action=report` hạ thành `review`; `keep`+`high` trên đường dẫn `delete` → ghi bảo vệ 30 ngày; `priority` kẹp 1..5; `policySuggestions` trùng chế độ hiện tại bị lọc.

### B.2 Đánh giá cụm
```json
{
  "type": "object",
  "additionalProperties": false,
  "properties": {
    "verdicts": {
      "type": "array",
      "items": {
        "type": "object",
        "additionalProperties": false,
        "properties": {
          "clusterId": {
            "type": "string"
          },
          "verdict": {
            "type": "string",
            "enum": [
              "keep",
              "compress",
              "clean"
            ]
          },
          "confidence": {
            "type": "string",
            "enum": [
              "low",
              "medium",
              "high"
            ]
          },
          "reason": {
            "type": "string"
          }
        },
        "required": [
          "clusterId",
          "verdict",
          "confidence",
          "reason"
        ]
      }
    }
  },
  "required": [
    "verdicts"
  ]
}
```
Hậu xử lý (`ConvertTo-RgSafeVerdicts`): clusterId lạ bị loại; cụm `reportOnly`/`protected` ép `keep` + lý do theo luật; `clean` trên họ file cá nhân → `compress`; `compress` khi cụm mới dưới 30 ngày → `keep`; `promote-auto` bị bỏ; lý do cắt 200 ký tự, thay đường dẫn user bằng `~`.

## Phụ lục C — Dạng payload gửi cho AI (cấu trúc, không phải dữ liệu thật)

### C.1 Payload tổng quát (~12 KB)
```jsonc
{
  "generatedUtc": "...",
  "thresholds": { "ramAvailGB": {...}, "diskFreeGB": {...} },
  "machine": { "state": "Caution", "ramTotalGB": 8, "ramAvailGB": 2.9, "commitPct": 78, "cpuPct": 31,
               "diskDrive": "C", "diskFreeGB": 9.4, "drives": [{ "drive": "C", "totalGB": 237, "freeGB": 9.4, "state": "Caution", "isSystem": true }],
               "uptimeHours": 52.3, "reasons": ["..."] },
  "processes": { "count": 263, "topCpu": [{ "name": "node", "cpuPct": 12, "ramMB": 480 }], "topRam": [{ "name": "msedge", "ramMB": 900 }] },
  "disks": [{ "drive": "C", "totalGB": 237, "freeGB": 9.4, "unscannedGB": 40, "scannedAgeHours": 3.2,
              "categories": [{ "category": "node_modules", "gb": 12.4, "files": 220000,
                               "top": [{ "item": "~\\Workspace\\app\\node_modules", "gb": 1.8, "idleDays": 95 }] }] }],
  "cleanupCandidates": [{ "key": "a1b2c3d4e5f6", "kind": "delete|process|report", "action": "delete|kill|report",
                          "target": "~\\Workspace\\x\\bin", "sizeMB": 420, "idleDays": 40, "belowAgeFloor": false,
                          "toolRisk": "low", "toolReason": "...", "userProtected": false, "agentKept": false }],
  "advice": { "steps": [{ "id": "...", "kind": "...", "bytes": 0, "riskLevel": "low" }] },
  "review": { "keys": ["..."] },
  "policySummary": { "mode": "off", "categories": { "temp-entry": "auto", "node_modules": "ask" }, "protectedPathCount": 3, "protectedProcessNames": ["..."] },
  "notes": []
}
```

### C.2 Payload cụm (≤ 40 cụm, ≤ ~16 000 ký tự; **không có đường dẫn, không có tên file**)
```jsonc
{ "generatedUtc": "...", "omitted": 3,
  "clusters": [{ "clusterId": "…", "family": "sheet|doc|slide|image|video|audio|archive|installer|temp|code|database|backup|other",
                 "ext": "xlsx", "files": 24, "sizeMB": 38.2, "idleDays": 214,
                 "folder": "Tải xuống", "downloadedFromWebPct": 100, "ruleVerdict": "compress" }] }
```

## Phụ lục D — Cấu hình mặc định liên quan (rút gọn)

- Kiểm kê: `minClusterFiles 3`, `minClusterMB 50`, `keepRecentDays 30`, `compressAfterDays 90`, `installerCleanAfterDays 30`, `tempCleanAfterDays 14`, `hiddenExt [db, sqlite, sqlite3, bak, mdf, ldf]`, `hiddenMinMB 1`.
- Ứng viên dọn: `large-item` từ `Downloads`/`Videos` ≥ 500 MB (mục chưa đủ tuổi từ 100 MB), `node_modules` ≥ 30 ngày, `dotnet-artifact` ≥ 14 ngày, cache dev (NuGet, npm, pnpm, yarn, pip, Cursor) ≥ 100 MB và không hoạt động ≥ 14 ngày, thư mục repo cũ ≥ 90 ngày/≥ 50 MB, ứng dụng ≥ 300 MB không dùng ≥ 180 ngày (chỉ báo cáo), VHDX (chỉ báo cáo).
- Bảo vệ mặc định (đoạn thư mục): `.git .claude .codex .gemini .cursor .copilot .codeium .ollama .ssh .aws .azure Documents Desktop .agent-resource`.
- Ngưỡng RAM trống (GB): `normalAbove 5`, `cautionFrom 3`, `restrictedFrom 2`. Ngưỡng ổ trống (GB): `normalAbove 20`, `cautionFrom 10`.
- Giữ lại: `plans` 60 ngày, log 30 ngày, journal ≤ 4 MB. Lease phiên agent 180 phút, giữ chỗ preflight 10 phút.
- Tự chủ: đề nghị nâng khi ≥ 5 lượt chạy thử trong ≥ 7 ngày không bị khôi phục; tự hạ khi tỉ lệ khôi phục ≥ 25% (≥ 4 bản nén) hoặc ≥ 3 lỗi.

## Phụ lục E — Các quyết định còn mở của chủ sản phẩm (để bạn biết chỗ nào còn tự do)

- Ước lượng nén và verdict `compress` cho đuôi đã nén.
- Cách giao tiếp "đã dọn nhưng vẫn vượt mốc": banner trong app hay thông báo hệ thống.
- Có cho nhóm "cần duyệt" tự dọn nếu bật riêng không (đang nghiêng: không).
- Bao giờ bật L3 cho nhóm đầu tiên ("cache dev đủ tuổi") sau thời gian chạy thử.
- Chính sách preflight khi không có phản hồi server (đã chọn tạm: build/test chạy tiếp).
- Ngoài phạm vi đã chốt: Job Object/giới hạn RAM theo nhóm tiến trình; quét tăng dần bằng USN journal (đã spike: không đáng ở ổ hệ thống vì journal chỉ giữ vài giờ).
