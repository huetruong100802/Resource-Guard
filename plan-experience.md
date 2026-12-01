# Plan: Resource Guard thành "bác sĩ của máy dev": theo dõi dài hạn, bắt bệnh, kê đơn an toàn

> Lập 2026-12-01 trên `main` (HEAD `cd6a0b2`), viết để **bàn giao cho model/người khác**. File này là nguồn sự thật về tiến độ phần trải nghiệm + AI chẩn đoán.
> Kế hoạch cũ (đã xong, chỉ để tra cứu): `plan-product.md`, `plan-automation.md`, `plan-ux-impact.md`. Đánh giá gốc: `docs/BRIEF-danh-gia-ui-ai.md`. Mockup: `docs/mockup/tro-ly-v3.html` (bản nên theo), `tro-ly-v2.html` (bản cũ, chỉ tham khảo).

## 0. Đọc trước khi làm

1. Đọc mục 1 (người dùng muốn gì) và mục 11 (nhật ký). Ô `[x]` = đã xong và có test.
2. Quy ước và bất biến: `CLAUDE.md` là luật. Tóm tắt những điều dễ vi phạm khi làm plan này:
   - Chỉ Windows PowerShell 5.1, không Python, không thư viện ngoài cho UI. `*.ps1` UTF-8 BOM + CRLF, sửa bằng Edit; `plan-*.md` CRLF; `ui/*` LF.
   - **Watcher đơn luồng**: tick 15 giây không được nặng thêm. Mọi phân tích (gộp số liệu, dò triệu chứng, gọi AI) chạy ở job riêng qua `Start-RgJob`. Đo bằng `tests\Bench-Watcher.ps1 -Ticks 5` trước/sau.
   - **AI chỉ đề xuất.** Không tự xoá, không tự kết thúc tiến trình, không gỡ bảo vệ, không nới policy. Mọi hành động đi qua `Invoke-RgAction` (mức tự chủ theo nhóm; `process-end` tối đa L2 = luôn hỏi; L3 cần PIN). Đổi prompt thì đổi bộ lọc hậu xử lý và test cùng lúc.
   - Chỉ gửi metadata cho AI (không nội dung file; `$env:USERPROFILE` thay bằng `~`).
   - Test và kiểm tay UI luôn trong sandbox `AGENT_RESOURCE_HOME` riêng. Không dọn dữ liệu thật. Chỉ commit khi người dùng bảo.
3. Lệnh:
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Check-Syntax.ps1
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Acceptance-Auto.ps1   # ~2 phút
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Acceptance.ps1 *> acceptance.log   # toàn bộ, CI chạy lệnh này
   ```
4. **Tình trạng test lúc bàn giao**: Acceptance-Auto trên máy người dùng = 202 pass / 9 fail. 9 test nhóm `[A1]` (apply, journal, effect) **hỏng y hệt trước khi có thay đổi của plan này** (đã đối chứng bằng `git stash`). Chưa rõ nguyên nhân; có thể do môi trường chạy (thư mục TEMP của phiên Claude Code). Việc H1 dưới đây là điều tra nó trước. Bộ Acceptance đầy đủ chưa chạy lại.

## 1. Người dùng muốn gì (ghi theo thứ tự thời gian, giữ nguyên ý)

1. Đánh giá một bản review bên ngoài về UI/AI (`docs/BRIEF-danh-gia-ui-ai.md`): đã đối chiếu với code.
2. "Chưa hình dung được, cho xem UI/UX dự kiến": đã làm mockup v2.
3. "Chưa ấn tượng; nếu là người dùng thông thường thì chưa thấy lý do để cài": đã làm lại thành mockup v3, kể theo giá trị (khám máy → kết quả theo dự án → một ngày được bảo vệ → vì sao).
4. Góp ý được dán vào (người dùng đồng ý):
   - Lời hứa phải trung thực, đo được: **"Giữ máy không cạn RAM khi AI agent chạy build"**, không hứa "máy không đơ".
   - Thẻ cầu nối agent cần tín hiệu dự phòng (máy 32 GB có thể chỉ dùng 50-60% RAM): dấu vết Claude Code/Cursor/WSL, node_modules lớn.
   - **Làm theo đợt, không code mọi thứ một lượt.** Đợt 1: màn khám máy lần đầu + gom theo tên dự án. Đợt 2: dòng thời gian + vòng phản hồi khôi phục.
5. Tầm nhìn "bác sĩ dự phòng" (dán vào): chuyển từ phản ứng sang dự đoán; cảm biến rẻ tại máy + AI chỉ thức dậy khi xu hướng xấu. Bốn kịch bản: RAM rò dần; preflight dự đoán theo lịch sử build từng dự án; ngày ổ đầy; mẫu lặp lại (tiến trình node mồ côi sau phiên Claude Code). Lưu chuỗi thời gian nhẹ ngay từ bây giờ.
6. "Improve toàn diện. Ứng dụng AI thông minh, sáng tạo, dynamic. UI/UX thân thiện, thu hút. Dễ dùng nhưng có chiều sâu rõ rệt. Chứng minh giá trị khác biệt với công cụ khác trên thị trường."
7. **(Quan trọng nhất)** "Không chỉ dự đoán mà còn **bắt bệnh** được dựa theo hoạt động của máy, **trong cả thời gian dài**; đó mới là ý nghĩa thực sự của guard. Vì vậy cách ứng dụng AI/LLM hay gì đó thông minh là **VÔ CÙNG QUAN TRỌNG**."

Hệ quả cho người làm tiếp: trọng tâm sản phẩm là **động cơ chẩn đoán dài hạn** (mục 5). Onboarding và gom theo dự án vẫn làm, vì đó là cửa vào; nhưng mọi quyết định thiết kế phải phục vụ việc máy được "khám" liên tục và AI suy luận có bằng chứng.

## 2. Tầm nhìn và lời hứa

Resource Guard là **bác sĩ gia đình của máy dev**: ghi chép sức khoẻ máy liên tục, biết thế nào là "bình thường với máy này", nhận ra triệu chứng sớm, chẩn đoán nguyên nhân bằng bằng chứng, kê đơn trong giới hạn an toàn, rồi theo dõi xem đơn có hiệu quả không.

Lời hứa hiện trên UI và README (chỉ hứa điều đo được):
> **Giữ máy không cạn RAM và không đầy ổ khi AI agent chạy build. Nhận ra máy bắt đầu "ốm" từ sớm và nói rõ vì sao. Nói bằng tên dự án của bạn; mọi thứ đã dọn đều lấy lại được.**

Không hứa: "máy không đơ", "tăng tốc x%", nhiệt độ, pin, hay bất cứ thứ gì app không đo.

## 3. Khác biệt so với thị trường

| Nhóm công cụ | Ví dụ | Làm tốt | Thiếu thứ Resource Guard sẽ có |
|---|---|---|---|
| Dọn rác chung | Storage Sense, Microsoft PC Manager, CCleaner, BleachBit | Xoá temp, thùng rác, cache | Không biết dự án/agent; không lịch sử; không lấy lại được |
| Xem dung lượng | WizTree, TreeSize, WinDirStat | Cây thư mục nhanh | Chỉ một ảnh chụp tức thời; không nói gì đang lớn dần và vì sao |
| Dọn artifact dev | npkill, kondo | Gom theo dự án | CLI, không RAM, không agent, không theo dõi |
| Tiến trình | Task Manager, Process Lasso, Resource Monitor | Xem/điều chỉnh tức thời | Không nhớ quá khứ; không biết tiến trình nào do agent nào sinh |
| Giám sát | Perfmon, Grafana + exporter | Đo đủ thứ | Người dùng tự đọc biểu đồ; không ai chẩn đoán hộ |

Năm điểm chỉ Resource Guard có (phải hiện rõ trên UI, README, màn khám máy):
1. **Bắt bệnh dài hạn có bằng chứng**: "Từ 18/11 nền RAM lúc rảnh tăng 1,6 GB, trùng ngày xuất hiện tiến trình X tự chạy cùng Windows" kèm biểu đồ.
2. **Biết agent**: preflight trước build nặng, biết tiến trình nào thuộc phiên agent nào, chỉ xử lý đúng tiến trình mồ côi của agent.
3. **Biết dự án**: mọi con số gắn với tên dự án và loại tác vụ.
4. **Có hồ sơ bệnh án**: nhớ bệnh nào đã gặp, đơn nào đã thử, có khỏi không, có tái phát không.
5. **An toàn và lấy lại được**: AI chỉ đề xuất, qua bộ lọc; mọi hành động có nhật ký và nút khôi phục.

## 4. Hiện trạng code (đã kiểm lúc lập plan)

| Đã có | Ở đâu | Ghi chú |
|---|---|---|
| Bản ghi số liệu mỗi 15 giây, giữ 14 ngày | `rg-watcher.ps1`: `KeepMetricsDays = 14` (dòng 17), `Invoke-RgWatchTick` ghi `state\metrics-yyyyMMdd.jsonl` | Mỗi bản ghi: `availRamGB, totalRamGB, commitPct, cpuPct, drives[], heavy, ledgerOrphans, top, cores, topCpu, procCount, uptimeSec, procTop` |
| `procTop`: top 12 nhóm theo RAM + top 8 theo CPU, gộp theo tên, có `workload` | `Get-RgProcTop` (`rg-watcher.ps1:218`) | Tiến trình nhỏ không nằm trong top thì không có dữ liệu |
| Lịch sử một nhóm tiến trình | `Get-RgProcHistory` (`rg-watcher.ps1:241`), `/api/process/history` | Không nội suy điểm thiếu |
| Dự báo ổ đầy | `Get-RgForecast` (`rg-insight.ps1:96`), Trang chủ hiện "có thể đầy trong …" | Hồi quy tuyến tính |
| Lời khuyên tất định | `Get-RgAdvice` (`rg-insight.ps1:310`), `/api/advice` | |
| Lease phiên agent, preflight, ledger tiến trình | `rg-common.ps1`: `New-RgLease` 885, `Invoke-RgPreflight` 1003, ledger 679+ | `estimateGB` của preflight **cố định** trong config (dòng 1040, 1310) |
| Tiến trình mồ côi của agent | `Get-RgLedgerOrphans`, `Get-RgOrphanCandidates` (`rg-common.ps1:562`) | |
| Gọi LLM nhiều nhà cung cấp + kiểm schema | `Invoke-RgLlmJson` (`rg-agents.ps1:269`), `Test-RgJsonShape` (219); claude/codex/gemini CLI, ollama/openai HTTP | Trả `costUsd, durationMs, local` |
| AI đánh giá cụm file + bộ lọc an toàn | `Invoke-RgClusterAgentEval` (`rg-agent.ps1`), `ConvertTo-RgSafeVerdicts` (`rg-assistant.ps1`) | Mẫu tốt để chép cho chẩn đoán |
| Hành động có mức tự chủ + nhật ký | `Invoke-RgAction` (`rg-autonomy.ps1`), `state\journal.jsonl`, `logs\rg-*.jsonl` (`Write-RgLog`) | |
| Thông báo Windows | `Send-RgToast` (`rg-watcher.ps1:74`), cooldown 10 phút | |

Còn thiếu cho "bắt bệnh dài hạn": số liệu gộp lưu lâu (> 14 ngày); danh bạ tiến trình (lần đầu/lần cuối thấy); nhật ký thay đổi hệ thống (cài/gỡ phần mềm, mục tự khởi động); lịch sử phân tích ổ đĩa theo thời gian; nền "bình thường" của máy; bộ dò triệu chứng; hồ sơ bệnh án; AI suy luận có công cụ tra cứu; UI cho tất cả những thứ đó.

## 5. Kiến trúc "bắt bệnh"

Năm tầng. Tầng 1-3 tất định, rẻ, test được. AI ở tầng 4. Tầng 5 khép vòng.

```
[1 Ghi chép] -> [2 Nền bình thường] -> [3 Triệu chứng] -> [4 Chẩn đoán (AI + công cụ)] -> [5 Kê đơn + theo dõi]
   tick 15s        job hằng giờ          job 15 phút          job khi có ca mới/xấu đi       Invoke-RgAction + kiểm lại
      ^                                                                                         |
      +------------------------ hồ sơ bệnh án (state\cases.json) <-----------------------------+
```

### 5.1 Ghi chép dài hạn

Tick chỉ được *thêm* dữ liệu rẻ; mọi gộp/tính chạy trong job.

| Kho | Nội dung | Tần suất | Giữ |
|---|---|---|---|
| `metrics-*.jsonl` (đã có) | bản ghi 15 giây | tick | 14 ngày |
| `state\rollup-hour.jsonl` (mới) | mỗi giờ: min/p10/p50/p90/max của RAM dùng, commit, CPU, free từng ổ; mỗi nhóm tiến trình trong procTop: p50/max RAM, p50/max CPU, số mẫu có mặt | job hằng giờ, đọc metrics | 180 ngày |
| `state\rollup-day.jsonl` (mới) | như trên theo ngày + uptime, số lần khởi động lại, số phiên agent, số preflight warn/deny | job hằng ngày | 2 năm |
| `state\proc-catalog.json` (mới) | theo tên tiến trình (+ workload): firstSeen, lastSeen, số ngày có mặt, đỉnh RAM | job hằng giờ | luôn |
| `state\changes.jsonl` (mới) | thay đổi hệ thống: phần mềm cài/gỡ/đổi phiên bản (đọc khoá Uninstall HKLM/HKCU), mục tự khởi động (Run keys, thư mục Startup, Scheduled Task của user), lần khởi động máy, đổi config/policy Resource Guard | job hằng ngày + khi khởi động server | 2 năm |
| `state\disk-history.jsonl` (mới) | sau mỗi lượt quét: tổng theo loại (`cat`) và theo dự án | sau mỗi quét | 1 năm |
| `state\task-peaks.json` (mới) | đỉnh RAM theo (gốc dự án, task) khi lease/tác vụ kết thúc | khi lease đóng | 20 mẫu/cặp |

Yêu cầu: đo dung lượng thật của metrics/ngày trên máy người dùng trước, ghi vào nhật ký; tổng kho mới < 50 MB sau 1 năm. Mọi bản ghi có `v` (phiên bản schema). Đọc ghi qua `Read-RgFileShared`/`Write-RgFileAtomic`.

### 5.2 Nền "bình thường của máy này"

- Theo **giờ trong tuần** (168 ô) và theo **ngày**: trung vị + MAD (độ lệch tuyệt đối trung vị) cho từng chỉ số và từng nhóm tiến trình quan trọng. Robust, không bị một lần đột biến làm lệch.
- Chỉ dùng khi đủ dữ liệu (ví dụ ≥ 7 ngày, ≥ 3 mẫu mỗi ô); chưa đủ thì triệu chứng chỉ ở trạng thái "đang học máy của bạn" và UI nói rõ còn bao nhiêu ngày.
- Người dùng bấm "bình thường với máy tôi" trên một ca => nâng ngưỡng cho đúng đối tượng đó (người dùng dạy máy). Chỉ ảnh hưởng cảnh báo, **không** ảnh hưởng policy dọn.

### 5.3 Triệu chứng (bộ dò tất định)

Mỗi bộ dò trả `finding`: `{ id, detector, subject, severity, confidence, since, evidence: [{ id, kind: series|stat|event, ... }], dataSufficiency }`. Evidence có id để AI và UI trích dẫn.

| Bệnh | Tín hiệu (bắt đầu từ ngưỡng này, chỉnh bằng fixture) | Dữ liệu | Đơn được phép |
|---|---|---|---|
| **Rò RAM** của một tiến trình | độ dốc RAM > 50 MB/giờ trong ≥ 2 giờ, R² ≥ 0,7, không giảm; tụt về khi tiến trình khởi động lại | procTop, rollup-hour | giải thích; gợi ý khởi động lại app (người dùng tự làm); nếu là tiến trình build/test/dev trong ledger thì đề xuất kết thúc qua `Invoke-RgAction` (L2) |
| **Nền RAM tăng** (máy rảnh mà vẫn ăn nhiều hơn trước) | điểm gãy (change-point) của p10 RAM dùng theo ngày, chênh ≥ 1 GB, kéo dài ≥ 3 ngày | rollup-day, changes, proc-catalog | chỉ ra phần mềm/mục tự khởi động mới xuất hiện quanh ngày đó; người dùng tự gỡ/tắt |
| **Rác tự khởi động** | mục tự khởi động mới + RAM 10 phút đầu sau khởi động tăng | changes, metrics sau boot | giải thích + chỉ chỗ tắt (Settings > Apps > Startup) |
| **WSL/Docker giữ RAM** | `vmmem`/`vmmemWSL` RAM cao, CPU ≈ 0 ≥ 30 phút, không lease/heavy | procTop | gợi ý `wsl --shutdown` hoặc giới hạn `.wslconfig` (người dùng làm) |
| **Áp lực commit** | commitPct > 90% kéo dài hoặc lặp lại nhiều ngày; ổ hệ thống ít chỗ (pagefile không nới được) | metrics, rollup | giải thích; nếu do ổ đầy thì nối sang bệnh ổ đầy |
| **Ổ đầy dần** + thủ phạm | dự báo `daysToFull` (đã có) + so `disk-history` để biết loại/dự án nào lớn nhanh nhất | disk-history | đề xuất dọn đúng nhóm đó (plan → duyệt) |
| **Build nặng dần** | đỉnh RAM của (dự án, task) tăng ≥ 25% so với trung vị 30 ngày trước | task-peaks | báo cho người dùng + đưa vào lý do preflight |
| **Antivirus/Indexer quét lúc build** | `MsMpEng`/`SearchIndexer` CPU cao trùng ≥ 50% thời gian lease build, lặp ≥ 3 ngày | procTop + lease | giải thích + hướng dẫn người dùng tự thêm loại trừ cho thư mục dự án. **App không bao giờ tự đổi Defender.** |
| **Tiến trình mồ côi lặp lại** | cùng dự án để sót tiến trình sau phiên agent ≥ 3 lần/tuần | ledger orphans + lease | nhắc một cú bấm khi phiên kết thúc (L2); gợi ý cấu hình hook SessionEnd |
| **Lâu không khởi động lại + phình dần** | uptime > 7 ngày và nền RAM tăng đều từ lần boot | metrics uptimeSec | gợi ý khởi động lại khi tiện |
| **CPU nền cao lúc rảnh** | CPU p50 các giờ thường rảnh (theo nền) vượt nền + 3 MAD, ≥ 3 ngày | rollup-hour | chỉ ra tiến trình chiếm; người dùng quyết |
| **Lỗi ghi đĩa** | `Get-RgIoHealth` báo lỗi lặp lại | io health | báo ngay |

Chưa làm vì không đo được bằng dữ liệu hiện có: nhiệt độ, pin, ổ SSD sắp hỏng (SMART cần quyền cao). Ghi rõ trong README là không làm.

### 5.4 Chẩn đoán: AI suy luận có công cụ, có bằng chứng

Khi nào gọi: ca mới, ca xấu đi rõ, hoặc người dùng hỏi. Không bao giờ gọi trong tick. Có trần `diagnosis.maxCallsPerDay` (mặc định 6) và cache theo dấu vân tay ca (`detector + subject + bậc mức độ`).

**Gói ca bệnh** gửi cho AI: các finding liên quan (có evidence id), nền bình thường của đối tượng, thay đổi hệ thống ±3 ngày quanh lúc khởi phát, lịch sử ca này (đã chẩn đoán gì, đơn gì, kết quả), hồ sơ máy (RAM, ổ, số dự án, agent đang dùng), **danh sách đơn hợp lệ** (id + mô tả).

**Vòng suy luận có công cụ** (tối đa 6 lượt gọi công cụ, mỗi lượt là một `Invoke-RgLlmJson` với lịch sử hội thoại rút gọn; chạy được với cả provider CLI không có tool-calling native). Mỗi lượt AI trả `{ "step": "call", "tool": ..., "args": ... }` hoặc `{ "step": "final", ... }`. Công cụ chỉ đọc, tất định, trả JSON nhỏ (≤ 4 KB), và mỗi kết quả được gán evidence id mới:
- `series(metric, from, to, step)`: RAM dùng, commit, CPU, free của một ổ
- `proc_series(name, from, to, step)`
- `proc_new(since)`: tiến trình lần đầu thấy sau một ngày
- `changes(from, to)`: cài/gỡ, tự khởi động, khởi động máy, thao tác Resource Guard
- `compare(metric, periodA, periodB)`
- `task_peaks(project?, task?)`, `leases(from, to)`
- `case_history(fingerprint)`

**Kết quả chẩn đoán** (schema kiểm bằng `Test-RgJsonShape`):
```
{ title (≤ 80 ký tự), summary (≤ 300),
  hypotheses: [{ cause, likelihood: high|medium|low, evidence: [id], against: [id] }]  (1-3 giả thuyết, xếp theo khả năng),
  prescription: { actionId | null, adviceId | null, args },
  followUp: { metric, expect: "giảm"|"không tăng"|"về nền", withinHours },
  uncertainty: "điều gì còn chưa chắc và cần thêm dữ liệu gì" }
```

**Bộ lọc hậu xử lý** (bắt buộc, có test cho từng dòng):
- Evidence id không tồn tại trong gói/kết quả công cụ => bỏ giả thuyết đó. Giả thuyết không còn evidence nào => bỏ.
- **Số liệu gốc**: mọi con số trong `title/summary/cause` phải khớp (sau chuẩn hoá đơn vị, sai số làm tròn) với số trong evidence; câu có số lạ => thay bằng câu mẫu của bộ dò.
- `actionId` phải thuộc danh sách đơn hợp lệ của ca và vẫn phải qua `Invoke-RgAction` (mức tự chủ, PIN, xác nhận). `adviceId` phải thuộc danh mục lời khuyên có sẵn (câu chữ mẫu trong code; AI không tự viết lệnh cho người dùng chạy).
- Loại ký tự điều khiển, thay `$env:USERPROFILE` bằng `~`, cắt độ dài.
- Lỗi/timeout/vượt trần => dùng chẩn đoán mẫu tất định của bộ dò. **Mọi tính năng chẩn đoán phải chạy được khi không có AI** (chỉ kém hay hơn).

Ghi `logs` mỗi lần chẩn đoán: provider, model, số lượt công cụ, thời gian, chi phí, số câu bị bộ lọc loại. Không ghi gói dữ liệu đầy đủ vào log.

Riêng tư (người dùng đã chốt, mục 10): tên tiến trình là metadata, gửi được. Tên dự án: mặc định thay bằng bí danh ("dự án A") khi gửi provider đám mây, giữ tên thật khi provider `local` (ollama); UI thay ngược lại khi hiển thị.

### 5.5 Hồ sơ bệnh án và theo dõi sau điều trị

`state\cases.json`: mỗi ca có `fingerprint, status (mới | đang theo dõi | đã kê đơn | khỏi | tái phát | người dùng bảo bình thường), firstSeen, lastSeen, occurrences, findings[], diagnoses[], treatments[{ when, actionId|adviceId, by: user|auto, outcome }]`.

- Sau khi kê đơn, job kiểm `followUp` bằng số liệu thật đúng hạn: khỏi => `khỏi`; không đổi => ghi "đơn không hiệu quả" để lần chẩn đoán sau AI thấy và đổi giả thuyết.
- Ca đã khỏi xuất hiện lại => `tái phát`, gộp vào ca cũ (không tạo ca mới), mức độ tăng.
- Đây là chỗ "học": kết quả điều trị của chính máy này quay lại gói ca bệnh. Không có huấn luyện mô hình.

### 5.6 Kê đơn

Ba loại, theo thứ tự ưu tiên:
1. **Giải thích + lời khuyên** (người dùng tự làm): đa số bệnh.
2. **Hành động một cú bấm** qua `Invoke-RgAction`: dọn nhóm đã có (plan → duyệt → apply), kết thúc tiến trình mồ côi của agent (L2), hạ ưu tiên tiến trình.
3. **Đưa vào preflight**: bệnh ảnh hưởng build (build nặng dần, WSL giữ RAM) trở thành lý do `warn`/`deny` có câu giải thích cho agent.

Không có loại thứ tư. Muốn thêm hành động mới phải thêm vào registry của `rg-autonomy.ps1` với trần mức tự chủ và test, không đi đường riêng.

## 6. Dự đoán (bổ trợ cho chẩn đoán)

- **Preflight dự đoán**: dùng `task-peaks` khi có ≥ 3 mẫu: ước tính = max(trung vị, 80% đỉnh); lý do ghi nguồn ("lần trước build shop-admin lên 4,5 GB, máy đang còn 3,8 GB"). Chưa đủ mẫu thì dùng `estimateGB` trong config như cũ. Gợi ý "giảm số luồng build" chỉ là câu trong lý do cho agent; app không sửa lệnh.
- **Ngày ổ đầy**: đã có; thêm thủ phạm từ `disk-history`.
- Tự dọn theo dự báo vẫn bị bất biến chặn: tự dọn mặc định tắt, chỉ chạy khi người dùng bật (L3 cần PIN).

## 7. UI/UX

Nguyên tắc:
- **Ba tầng chiều sâu** trên cùng một trang: (1) một câu trạng thái + một việc nên làm; (2) thẻ ca bệnh/câu chuyện theo dự án; (3) biểu đồ, bằng chứng, nhật ký thô. Người mới dừng ở tầng 1; người dùng sâu mở đến tầng 3 không phải đổi trang.
- Nói bằng tên dự án và tên ứng dụng; đường dẫn chỉ trong chi tiết.
- Mỗi nút nói đúng việc sẽ xảy ra; cùng một tên từ nút → thông báo → dòng thời gian.
- Dự đoán và chẩn đoán luôn ghi là ước tính, kèm cơ sở ("dựa trên 9 ngày dữ liệu") và độ chắc.
- Không tạo khẩn cấp giả. Máy khoẻ thì nói máy khoẻ.
- Kế thừa ngôn ngữ hình ảnh mockup v3 (font Bahnschrift/Segoe UI Variable, nền #eef1f4, mực #0f1b2a, nhấn #2b3a8f, khoẻ #12a38a, cảnh báo #c2410c, có chế độ tối).

Bề mặt mới:
- **Trang "Sức khoẻ máy"** (hash mới, ví dụ `#health`): đầu trang là một câu tổng kết ("Máy khoẻ. 1 ca đang theo dõi."). Dưới là thẻ ca bệnh: *Triệu chứng → Chẩn đoán (giả thuyết + độ chắc) → Bằng chứng (biểu đồ nhỏ với điểm khởi phát và các thay đổi hệ thống đánh dấu trên trục thời gian) → Đơn (nút) → Theo dõi (đã khỏi chưa)*. Có nút "bình thường với máy tôi" và "vì sao nghĩ vậy?".
- **Hồ sơ dài hạn**: biểu đồ 30/90/180 ngày nền RAM, free ổ, kèm mốc cài phần mềm, khởi động máy, dọn dẹp. Đây là thứ không công cụ nào khác có; dùng làm ảnh minh hoạ chính.
- **Ô hỏi** ("Vì sao máy chậm chiều nay?"): đi qua cùng vòng chẩn đoán có công cụ (5.4), trả lời kèm bằng chứng.
- **Bản tin tuần**: 3-5 câu, sinh từ dữ kiện tất định + AI kể lại, qua bộ lọc số liệu gốc; thông báo Windows tối đa một lần/tuần, tắt được.
- Trang chủ: thêm một dòng sức khoẻ (link sang `#health`) cạnh trạng thái RAM/ổ.
- Màn khám máy lần đầu (mockup v3 `#scan` → `#reveal`): cuối màn nói "Từ hôm nay tôi bắt đầu ghi chép máy của bạn; sau 7 ngày tôi biết thế nào là bình thường."

## 8. Các đợt (làm tuần tự, mỗi đợt xanh test + kiểm tay sandbox rồi mới sang đợt sau)

Thứ tự đã đổi so với đề xuất ban đầu: **D1 (ghi chép dài hạn) lên đầu**, vì chẩn đoán dài hạn cần dữ liệu tích luỹ; mỗi ngày chưa ghi là một ngày mất. D1 gần như không có UI nên không mâu thuẫn với "làm theo đợt".

### H - Dọn trước khi bắt đầu
- [x] **H1** Điều tra 9 test `[A1]` hỏng trong `Acceptance-Auto.ps1` (mục 0.4). Ghi nguyên nhân vào mục 11. Nếu do môi trường thì ghi cách chạy đúng vào `CLAUDE.md` mục "Bẫy khi chạy test".
- [x] **H2** Chạy bộ Acceptance đầy đủ, ghi số pass/fail (798 pass / 0 fail sau H1; xem mục 11).

### E0 - Nợ nhỏ làm sai con số
- [x] **E0.1** Bộ lọc verdict: AI nói `clean`/`compress` cho cụm file nén/ảnh/video/âm thanh => `keep` (`$script:RgNoCompressFamilies`, `rg-assistant.ps1`). Có test.
- [x] **E0.2** Ước tính lợi ích nén theo đuôi file chính của cụm (`Get-RgCompressRatio`) thay cho 50% cố định. Có test.
- [x] **E0.3** Luật "nén bảng tính/tài liệu cũ": cụm có lợi ích nén ước tính < 10% (chủ yếu xlsx/docx/pptx) => `keep` (người dùng đã đồng ý 2026-12-01). Sửa `Get-RgRuleVerdict` + test `Acceptance-Auto.ps1` (test hiện tại dùng cụm xlsx và kỳ vọng `compress`: đổi fixture sang csv/xls hoặc đổi kỳ vọng).

### D1 - Ghi chép dài hạn (không AI, gần như không UI)
- [x] **D1.1** Đo kích thước metrics/ngày thật; ghi số vào mục 11.
- [x] **D1.2** Job `rg-rollup` (hằng giờ, qua `Start-RgJob` từ vòng chính của server khi đến giờ): `rollup-hour.jsonl`, `rollup-day.jsonl`, `proc-catalog.json`. Bù giờ còn thiếu khi máy tắt. Test với metrics giả.
- [x] **D1.3** `changes.jsonl`: snapshot hằng ngày khoá Uninstall + mục tự khởi động, ghi phần khác biệt; ghi lần khởi động máy (uptime giảm).
- [x] **D1.4** `disk-history.jsonl` sau mỗi lượt quét (hiện ghi theo loại sau quét ổ; theo dự án nối ở E1.1).
- [x] **D1.5** `task-peaks.json` khi lease đóng (đỉnh RAM cây tiến trình từ metrics trong khoảng lease).
- [x] **D1.6** Dọn theo hạn giữ; `Bench-Watcher` không chậm hơn > 10%.

### E1 - Khám máy lần đầu + gom theo dự án
- [x] **E1.1** Gắn `project { name, root }` cho ứng viên workspace (node_modules, bin/obj, dist, .angular): gốc = thư mục gần nhất có `.git`, `package.json`, `*.sln`, `*.csproj`. Trả trong `/api/candidates`; không đổi key/plan/apply.
- [x] **E1.2** `/api/projects`: tổng theo dự án (dọn được bao nhiêu, sửa lần cuối, có lease agent đang mở không).
- [x] **E1.3** Màn khám máy thay hộp thiết lập 3 bước (`ui/p-setup.js` `Z.firstRun`): tự quét, tiến độ bằng lời, kết quả theo dự án (mockup v3). Thiết lập khởi động/chế độ xuống cuối, bỏ qua được.
- [x] **E1.4** Thẻ cầu nối agent chỉ hiện khi có tín hiệu (RAM bị hạn chế khi quét; `~\.claude\projects`, `%APPDATA%\Cursor`, tiến trình agent, `vmmem`; node_modules/bin/obj lớn).
- [x] **E1.5** Trang Ổ đĩa: nhóm theo dự án mặc định, theo loại là lựa chọn.

### D2 - Nền bình thường + bộ dò triệu chứng
- [x] **D2.1** `tests\fixtures\Diseases.ps1`: sinh metrics/rollup/changes giả 30-60 ngày có cài sẵn từng bệnh (mục 5.3) và một máy khoẻ. Đây là nền để chỉnh ngưỡng và chống báo nhầm.
- [x] **D2.2** Nền theo giờ-trong-tuần và theo ngày (trung vị + MAD), trạng thái "đang học" khi thiếu dữ liệu.
- [x] **D2.3** Bộ dò cho 5 bệnh đầu: rò RAM, nền RAM tăng, WSL giữ RAM, ổ đầy dần + thủ phạm, tiến trình mồ côi lặp lại. Mỗi bộ dò: test bắt đúng bệnh cài sẵn **và** không báo trên máy khoẻ.
- [x] **D2.4** `state\findings.json` + `/api/health` mở rộng (hoặc `/api/diagnosis`) trả finding; job dò chạy mỗi 15 phút.
- [x] **D2.5** Các bộ dò còn lại của bảng 5.3.

### D3 - Chẩn đoán có AI + hồ sơ bệnh án
- [x] **D3.1** `state\cases.json`: gộp finding thành ca theo fingerprint, vòng đời trạng thái, tái phát.
- [x] **D3.2** Bộ công cụ tra cứu (5.4) dạng hàm PowerShell thuần, có test, mỗi hàm trả ≤ 4 KB.
- [x] **D3.3** Vòng suy luận có công cụ trên `Invoke-RgLlmJson`, trần lượt/ngày/chi phí, cache theo fingerprint. Provider giả (ghi sẵn câu trả lời) cho test tất định.
- [x] **D3.4** Bộ lọc hậu xử lý đủ 5 điều ở 5.4, mỗi điều một test (evidence bịa, số lạ, actionId ngoài danh sách, đường dẫn user, provider lỗi => mẫu tất định).
- [x] **D3.5** Theo dõi sau điều trị (`followUp`) và đưa kết quả vào gói ca lần sau.
- [x] **D3.6** Bí danh tên dự án khi gửi provider đám mây; tên thật chỉ với provider `local` (đã chốt, mục 10).
- [x] **D3.7** Script đánh giá ngoài CI (`tests\Eval-Diagnosis.ps1`): chạy fixture bệnh với provider thật, chấm giả thuyết đứng đầu có đúng bệnh cài sẵn không; ghi tỉ lệ đúng vào mục 11. Mục tiêu ≥ 80% trên fixture.

### D4 - UI sức khoẻ máy
- [x] **D4.1** Trang `#health` + thẻ ca bệnh (mục 7), biểu đồ bằng chứng có mốc thay đổi hệ thống (dùng `viz.js`).
- [x] **D4.2** Hồ sơ dài hạn 30/90/180 ngày.
- [x] **D4.3** Ô hỏi đi qua vòng chẩn đoán.
- [x] **D4.4** Bản tin tuần + thông báo (tối đa 1/tuần, tắt được).
- [x] **D4.5** Dòng sức khoẻ trên Trang chủ; câu "đang học máy của bạn, còn N ngày" khi thiếu dữ liệu.

### E2 - Preflight dự đoán + dòng thời gian
- [x] **E2.1** Preflight dùng `task-peaks` (mục 6), lý do có nguồn.
- [x] **E2.2** Dòng thời gian một ngày (mockup v3 `#day`) từ preflight/lease/dọn/khôi phục/ca bệnh; mỗi mục có "vì sao".
- [x] **E2.3** Vòng phản hồi khôi phục: khôi phục mục đã dọn => ghi nhận, giảm đề xuất loại đó cho dự án đó; tỉ lệ phải khôi phục hiện trong Cài đặt.

### E5 - Chứng minh giá trị
- [x] **E5.1** Thẻ "Resource Guard đã làm gì cho bạn" chỉ với số đo được: GB lấy lại, preflight cho chờ/từ chối, ca bệnh đã phát hiện/đã khỏi, tiến trình mồ côi đã xử lý, tỉ lệ phải khôi phục.
- [x] **E5.2** Chế độ demo: nạp fixture bệnh (D2.1) vào sandbox để thử và chụp ảnh không cần máy thật.
- [x] **E5.3** README: bảng so sánh mục 3, phần "Resource Guard bắt bệnh gì" (bảng 5.3), ảnh do người dùng tự chụp.

## 9. Thước đo thành công

| Thước đo | Mục tiêu |
|---|---|
| Bộ dò trên fixture bệnh | bắt đúng 100% bệnh cài sẵn; 0 báo nhầm trên fixture máy khoẻ |
| Chẩn đoán AI trên fixture (D3.7) | giả thuyết đứng đầu đúng ≥ 80%; 0 hành động ngoài danh sách lọt qua bộ lọc |
| Câu AI bị bộ lọc số liệu loại | ghi log; > 10% thì xem lại prompt |
| Từ lúc mở lần đầu đến khi thấy kết quả theo dự án | ≤ 2 phút trên máy ~20 dự án |
| Tỉ lệ mục đã dọn phải khôi phục | < 2% |
| Preflight dùng số đã học sau 1 tuần dùng agent | ≥ 70% lượt |
| Tick watcher | không chậm hơn > 10% so với trước D1 |
| Kho dữ liệu dài hạn | < 50 MB sau 1 năm |

## 10. Quyết định của người dùng (đã chốt 2026-12-01: đồng ý cả 4)

1. **E0.3**: đổi luật nén bảng tính/tài liệu cũ khi lợi ích < 10% thành `keep`? (đề xuất: có)
2. **Riêng tư**: tên dự án gửi provider đám mây dạng bí danh, tên thật chỉ với provider cục bộ? (đề xuất: có)
3. **Trần gọi AI chẩn đoán**: mặc định 6 lần/ngày, ưu tiên provider cục bộ nếu có? (đề xuất: có)
4. **Đọc khoá Uninstall/Startup** để làm nhật ký thay đổi hệ thống (chỉ đọc, chỉ tên + phiên bản + ngày): đồng ý? (cần cho bệnh "nền RAM tăng" và "rác tự khởi động")

## 11. Nhật ký bàn giao

- 2026-12-01 (Claude Opus 5.5): lập plan. Làm mockup `docs/mockup/tro-ly-v2.html`, `tro-ly-v3.html` (chưa commit, `docs/mockup/` là export-ignore). Xong E0.1 + E0.2: `rg-assistant.ps1` thêm `$script:RgNoCompressFamilies`, `Get-RgCompressRatio`, nhánh mới trong `ConvertTo-RgSafeVerdicts`, `gainBytes` theo đuôi file; `tests/Acceptance-Auto.ps1` +2 test (pass). Check-Syntax OK. Acceptance-Auto 202 pass / 9 fail (9 fail `[A1]` có sẵn từ trước, xem H1). Người dùng đồng ý cả 4 quyết định mục 10. Commit plan + `CLAUDE.md` trên nhánh `feature/diagnosis-plan`; phần code E0.1/E0.2 (`rg-assistant.ps1`, `Acceptance-Auto.ps1`), mockup và `docs/BRIEF-danh-gia-ui-ai.md` **chưa commit**. Việc tiếp theo: H1 → H2 → E0.3 → D1.

- 2026-12-01 (Claude Sonnet 5.5): **H1 xong.** Nguyên nhân 9 test `[A1]` hỏng: shell cha là pwsh 7 để lại `PSModulePath` trỏ vào module PS 7; `powershell.exe` 5.1 kế thừa và nạp nhầm `Microsoft.PowerShell.Security` => `Get-Acl` lỗi => `Test-RgOwnedByCurrentUser` nuốt lỗi, trả `$false` => mọi mục bị bỏ qua với lý do "owned by another account (needs elevation)". Đây là lỗi thật của sản phẩm (server khởi động từ pwsh 7 sẽ không dọn được gì), không riêng test; nó cũng làm `Acceptance-Auto` treo ở nhóm A2. Sửa: `rg-common.ps1` làm sạch `PSModulePath` khi nạp (bỏ thư mục module của PS 7) và đọc chủ sở hữu bằng .NET (`Get-RgOwnerSid`, không dùng `Get-Acl`). Kết quả: Acceptance-Auto 321/0, Acceptance đầy đủ 798/0 (**H2**).
- 2026-12-01: **E0.3 xong**: `Get-RgRuleVerdict` trả `keep` khi `Get-RgCompressRatio` < 0,10 (xlsx/docx/pptx...). Fixture test `Acceptance-Auto.ps1` đổi từ xlsx sang csv (họ `sheet`, nén được); thêm 1 test xlsx => keep.
- 2026-12-01: **D1 xong** (bộ test mới `tests/Acceptance-Long.ps1`, gọi từ `Acceptance.ps1`, 45 test). Module `scripts/rg-longterm.ps1` (nạp từ `rg-common.ps1`) + job `scripts/rg-rollup.ps1`. Server chỉ gọi `Start-RgJob 'rg-rollup.ps1'` mỗi giờ (lần đầu ~2 phút sau khi khởi động); `rg-watcher.ps1` không đổi và test khẳng định tick không gọi hàm rollup nào. Móc vào: `Remove-RgReservation` (ghi `task-spans.jsonl` kèm cwd của lease), `Save-RgPolicy` (sự kiện `policy-changed`), `rg-scan.ps1` breakdown (ghi `disk-history.jsonl`).
  - **D1.1 số đo thật**: một bản ghi metrics ~1,4 KB (đo trên `metrics-20261114.jsonl` của máy người dùng, 8,8 KB cho ~6 dòng) => tick 15 giây ~8 MB/ngày, 14 ngày raw ~110 MB (nằm ngoài ngân sách 50 MB của kho mới). Rollup giờ ~0,5 KB với 1 nhóm tiến trình, ước ~3 KB với đủ 20 nhóm => 180 ngày ~13 MB; rollup ngày ~3 KB x 730 ~2 MB. Tổng kho mới ước ~16 MB < 50 MB.
  - **Quyết định thiết kế D1**: khoá thời gian lưu theo giờ máy `yyyy-MM-dd HH:mm:ss` (cùng dạng metrics) để so chuỗi; `ram.p10` của rollup ngày = hạng 10% của các p10 theo giờ ("nền RAM lúc rảnh"), `ram.p50` = trung vị các p50 theo giờ. Quét thay đổi hệ thống: chạy tối đa mỗi 20 giờ, lần đầu chỉ lập mốc (không sự kiện giả), chỉ ghi tên + phiên bản + ngày cài, mục tự khởi động chỉ ghi tên (`run:`/`folder:`/`task:`), không dòng lệnh/đường dẫn. `task-peaks`: đỉnh tăng thêm = max(RAM dùng trong khoảng) - RAM dùng ở mẫu ngay trước khi bắt đầu (xấp xỉ); khoảng < 60 giây bị bỏ; tối đa 20 mẫu mỗi cặp (dự án|tác vụ).
  - **D1.6**: `Bench-Watcher -Ticks 5`: avg 2444 ms/tick (p95 11454 ms do tick đầu khởi động nguội), ~6,8% một lõi. Không có mã mới trong tick nên không có thay đổi để so; chưa đo bản trước D1 bằng `git stash`. Việc tiếp theo: **E1** (khám máy lần đầu + gom theo dự án), rồi D2 (fixture bệnh, nền bình thường, bộ dò).
- 2026-12-01: **E1 xong** (Acceptance-Long 65 test). Backend: `Get-RgProjectInfo`/`Get-RgProjectSummaries`/`Get-RgAgentSignals` (trong `rg-longterm.ps1`); `Get-RgCandidates` gắn `project { name, root }` cho artifact workspace; `rg-scan.ps1` candidates giữ trường này và ghi `disk-history` theo dự án; route mới `GET /api/projects`, `GET /api/agent-signals`; `/api/candidates` trả thêm `project`. Key/plan/apply không đổi. UI: `ui/p-setup.js` `Z.firstRun` thành màn khám máy 3 bước (tự quét + tiến độ bằng lời -> kết quả theo dự án + thẻ agent chỉ khi có tín hiệu + câu "sau 7 ngày" -> khởi động/chế độ, bỏ qua được); `ui/p-disk.js` nhóm theo dự án mặc định, công tắc "Theo dự án / Theo loại"; CSS `.kh-*` trong `app.css`.
  - Kiểm tay trong sandbox bằng Edge headless/CDP (server riêng, 3 dự án giả, `AGENT_RESOURCE_HOME` riêng; đã dừng đúng PID và xoá thư mục tạm): màn khám máy hiện "Có thể lấy lại 90 MB, ở 3 dự án" cùng thẻ agent (tín hiệu thật của máy này); trang Ổ đĩa nhóm shop-admin / billing-api / blog kèm mức rủi ro. Ảnh chụp để ở scratchpad, **không** đưa vào `docs/img`.
  - **Phát hiện khi làm E1**: `Find-RgWorkspaceArtifacts` chỉ nhận dự án có `package.json`/`*.csproj` (không nhận `*.sln` đơn lẻ hay thư mục trơ), nên "dự án" của E1 chỉ gồm các loại đó. Công cụ `file().text()` trong REPL bỏ BOM khi đọc: khi ghi lại `.ps1` phải thêm BOM + CRLF (đã có hàm bọc trong phiên làm việc).
- 2026-12-01: **D2 xong** (Acceptance-Long 119 test). `scripts/rg-symptoms.ps1` (dot-source từ `rg-common.ps1`): thống kê (trung vị, MAD, hồi quy), nền theo 168 ô giờ-trong-tuần + theo ngày (`New-RgBaseline`, trạng thái "đang học" kèm số ngày còn thiếu), 12 bộ dò tất định (rò RAM, nền RAM tăng, WSL giữ RAM, ổ đầy dần + thủ phạm, tiến trình mồ côi lặp, rác tự khởi động, áp lực commit, build nặng dần, diệt virus lúc build, uptime phình, CPU rảnh bất thường, lỗi ghi đĩa). Mỗi finding có evidence id ổn định (series/stat/event), lời khuyên chỉ chọn từ `Get-RgAdviceCatalog`, câu `summary` sinh từ chính evidence nên chạy được khi không có AI. "Bình thường với máy tôi" (`Set-RgNormal`) chỉ ẩn cảnh báo, hiện lại nếu mức tệ hơn, không đụng policy. Job `scripts/rg-findings.ps1` (Idle, 15 phút/lần, server chỉ khởi động) ghi `state\findings.json`; API `GET /api/diagnosis`, `POST /api/diagnosis/refresh`, `POST /api/diagnosis/normal` (cần `X-RG-Client`). Fixture `tests\fixtures\Diseases.ps1` (12 kịch bản, tất định theo Seed). Kết quả: mỗi bệnh giả bị bắt đúng và không phát hiện thừa; máy khoẻ 45 ngày cho 0 phát hiện; 3 ngày dữ liệu cho "đang học". Ngoại lệ có chủ ý: kịch bản uptime-growth cũng kích hoạt ram-baseline-rise (răng cưa theo lần khởi động trông như nền tăng).
- 2026-12-01: **D3 xong** (Acceptance-Long 215 test sau D4). `scripts/rg-diagnosis.ps1` + job `scripts/rg-diagnose.ps1` (chỉ chạy khi người dùng bấm "Hỏi AI"; tick, server và job dò không bao giờ gọi AI). Vòng chẩn đoán `Invoke-RgDiagnosis`: gói ca bệnh + 8 công cụ chỉ-đọc (mỗi kết quả ≤ 4 KB), tối đa 6 lượt công cụ rồi 1 lượt buộc kết luận; schema phẳng; cache 24 giờ theo `fingerprint|mức`; hạn mức 6 lượt/ngày + trần chi phí; ưu tiên provider người dùng chọn, rồi cục bộ, rồi cái sẵn sàng đầu tiên; provider đám mây chỉ thấy bí danh "dự án A" (đảo ngược trước khi lưu). Bộ lọc `ConvertTo-RgSafeDiagnosis`: evidence id bịa, con số không có trong dữ kiện (`Get-RgAllowedNumbers`, dung sai max(0,051; 6%)), id ngoài danh sách, ký tự điều khiển/đường dẫn user, mọi lỗi => rơi về mẫu tất định. Vòng đời ca (`cases.json`): mới → đang theo dõi → đã kê đơn → khỏi (vắng 3 lần dò) → tái phát, và "người dùng bảo bình thường". Theo dõi sau điều trị bằng số đo (`ram|commit|cpu|orphans|proc_ram:<tên>|disk_used:<ổ>`; giảm / không tăng / về nền); điều trị "không hiệu quả" làm prompt lần sau buộc đổi giả thuyết. API: `GET /api/diagnosis/cases`, `POST /api/diagnosis/ask`, `POST /api/diagnosis/treat`. **D3.7 (đánh giá provider thật)**: `tests\Eval-Diagnosis.ps1 -ProviderId claude` (model haiku) trên fixture tổng hợp: **11/11 = 100%** giả thuyết đứng đầu đúng bệnh cài sẵn (mục tiêu ≥ 80%); chạy với `-Template` (không AI) cũng đúng. Bộ lọc không để lọt hành động ngoài danh sách (có test). ollama/codex/gemini/openai chưa sẵn sàng trên máy này nên chưa đo.
- 2026-12-01: **D4 xong** (Acceptance-Long có thêm D4.1–D4.5 + API). Backend `scripts/rg-health.ps1` (dot-source sau `rg-diagnosis.ps1`): `Get-RgLongProfile` (30/90/180 ngày: nền RAM p10/p50/max theo ngày, chỗ trống từng ổ, mốc cài/gỡ/cập nhật phần mềm, mục tự khởi động, khởi động máy (≤ 12 mốc), đổi chính sách, và dọn dẹp cộng theo ngày từ journal, khôi phục không tính), `New-RgWeeklyDigest`/`Update-RgDigest` (3–5 câu dựng từ dữ kiện tất định; chỉ tạo khi có ≥ 7 ngày dữ liệu và bản cũ > 7 ngày; ghi `state\digest.json`; job findings cập nhật), toast tuần tối đa 1 lần (`Get-RgDigestToastDue`/`Set-RgDigestNotified`, tắt được qua `state\health-settings.json`, gửi từ khối 15 phút của server, tick không đụng), `Invoke-RgDigestRetell` (AI kể lại, chỉ giữ nếu mọi con số có trong dữ kiện), `Invoke-RgQuestion` (ô hỏi: ca giả `ask|hoi` gom evidence của mọi phát hiện đang có, đi qua đúng vòng `Invoke-RgDiagnosis` qua tham số `-PseudoCase/-Question`, không lưu vào `cases.json`, không cache, không kê hành động; câu hỏi qua `Clear-RgDiagText` ≤ 300 ký tự; trả lời lưu `state\ask-last.json`; AI lỗi/không có AI => bản tóm tắt tất định). API mới: `GET /api/health/profile?days=`, `POST /api/diagnosis/question`, `POST /api/diagnosis/digest` (`notify` / `retell`); `GET /api/diagnosis/cases` kèm `ask`, `digest`, `settings`, `advice`. UI: `ui/p-health.js` (#health: câu tổng kết + "Dò lại"; thẻ ca bệnh triệu chứng → giả thuyết kèm độ chắc → "Vì sao nghĩ vậy?" (biểu đồ bằng chứng có mốc bắt đầu và mốc thay đổi hệ thống) → đơn → theo dõi; "Tôi đã làm việc này", "Hỏi AI" (hiện lượt còn lại, cục bộ/đám mây), "Bình thường với máy tôi"; ca đã khỏi gập lại; ô hỏi; hồ sơ dài hạn; bản tin tuần + công tắc thông báo), mục điều hướng "Sức khoẻ máy", dòng sức khoẻ ở Tổng quan (`#hHealth`, link sang #health; "đang học máy của bạn, còn N ngày" khi thiếu dữ liệu). Kiểm tay trong sandbox bằng Edge CDP (fixture ram-baseline-rise): không lỗi JS, biểu đồ có mốc, bấm "Tôi đã làm việc này" => ca "đã kê đơn" + hẹn kiểm lại. **Bẫy phát hiện khi kiểm tay**: `Send-Json` của server dùng `ConvertTo-Json -Depth 6` làm `points`/`evidence` của ca bệnh (lồng > 6 tầng) biến thành chuỗi "@{t=...}" mà test cũ không bắt được; đã nâng lên Depth 10 và thêm test kiểm cấu trúc mảng qua API. Khi kill server sandbox từ Git Bash, `taskkill /PID` bị MSYS đổi đường dẫn: gọi qua một file `.ps1` hoặc dùng `//PID`.
- 2026-12-01: **E2 + E5 xong** (Acceptance-Long: 269 pass, 0 fail; chạy đủ `tests\Acceptance.ps1`: 1068 pass, 0 fail; một test cũ ở Acceptance-Auto phải xoá `restore-feedback.json` trước bước D5 vì test khôi phục file ở Downloads giả khiến cụm đó đúng thiết kế thôi bị đề xuất nén). **E2.1** preflight ước tính theo `task-peaks` của chính dự án (`Get-RgTaskEstimate` trong `rg-longterm.ps1`: `max(trung vị, 0,8 × đỉnh)` khi ≥ 3 mẫu, dưới đó dùng mặc định); `Get-RgBudget -Cwd` trả `estimateSource/estimateWhy/estimateProject` và lý do có nguồn ("build của shop-admin thường cần ~X GB, đo từ N lần gần nhất"); `Invoke-RgPreflight` giữ chỗ đúng số ước tính; hook PreToolUse và MCP `preflight` (tham số `cwd` tuỳ chọn) truyền cwd. Mọi quyết định không phải allow ghi sự kiện `preflight-note` (chống trùng 60 giây). **E2.2** `rg-timeline.ps1` (`Get-RgDayTimeline`: preflight, lease, dọn, khôi phục, ca bệnh, "tôi đã làm việc này"; mỗi mục có "Vì sao?" và nút "Xem") + `GET /api/timeline?days=` + trang `#day` (7/14/30 ngày). **E2.3** `restore-feedback.json`: `Restore-RgArchive` ghi nhận; thư mục đã khôi phục thôi bị đề xuất nén 90 ngày (cụm khớp một chiều, repo/mục lớn khớp tiền tố hai chiều); luật trả `keep` kèm lý do, agent đề xuất `compress` bị hạ xuống `keep`; `/api/effect` trả `restoreFeedback`; Cài đặt có thẻ "Phản hồi khôi phục" (tỉ lệ phải khôi phục + danh sách thư mục bị loại). **E5.1** `Get-RgValueSummary`: 5 ô chỉ gồm số đo được (GB lấy lại, lần bảo agent chờ/chặn, ca bệnh phát hiện/đã khỏi, tiến trình mồ côi đã xử lý, tỉ lệ phải khôi phục; chưa có dữ liệu thì ghi "chưa nén lần nào" thay vì bịa). **E5.2** `rg demo [bệnh]` (`scripts/rg-demo.ps1`, dữ liệu giả ở `scripts/rg-demo-data.ps1` vì `tests/` không vào gói release; `tests/fixtures/Diseases.ps1` chỉ còn dot-source file này): thư mục `%TEMP%\rg-demo-*`, config trỏ vào thư mục giả, tắt tự quét, `state\demo.json` => `/api/settings.demo` => biểu ngữ "Chế độ demo" trên UI; `rg demo stop` chỉ xoá thư mục `rg-demo-*` nằm trực tiếp dưới TEMP (con trỏ sai thì không xoá gì). Để demo chạy cạnh server thật, tên mutex của server nay có hậu tố băm thư mục dữ liệu khi đặt `AGENT_RESOURCE_HOME` (server thật giữ tên cũ). **E5.3** README: bảng so sánh thị trường, bảng "Resource Guard bắt bệnh gì", hai tab mới, lệnh `rg demo`, giới hạn của chẩn đoán; không tạo `docs/img` (người dùng tự chụp). Kiểm tay (Edge CDP, demo `build-heavier`): `#day`, `#health`, Cài đặt hiện đúng, không lỗi JS. **Bẫy**: dấu nháy cong trong chuỗi `.ps1` (`“$title”`) làm `New-RgTlItem` hỏng tham số (đã ghi vào CLAUDE.md); test chạy lệnh con cố ý lỗi phải hạ `$ErrorActionPreference` về `Continue` vì stderr thành exception; `/api/effect` lần đầu chậm vài giây nên thẻ ở Cài đặt hiện "Đang đọc…" lúc đầu.
