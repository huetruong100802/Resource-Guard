# rg-timeline.ps1 - dòng thời gian một tuần (#day), thẻ "Resource Guard đã làm gì cho bạn" (E5.1) (plan-experience E2.2, E5.1). Dot-source từ rg-common.ps1; chỉ định nghĩa hàm.
# Mỗi mục là một câu chuyện ngắn có "vì sao". Chỉ dựng từ dữ liệu đã có: nhật ký preflight (preflight-note), journal dọn dẹp/khôi phục, hồ sơ ca bệnh. Không AI, không đường dẫn.

$script:RgKindVi = @{ 'temp-entry' = 'file tạm'; 'dotnet-artifact' = 'bin/obj (.NET)'; 'cache-aged' = 'cache dev'; 'node_modules' = 'node_modules'; 'process' = 'tiến trình'; 'stale-repo' = 'repo cũ'; 'large-item' = 'mục lớn'; 'app' = 'ứng dụng' }
$script:RgStateVi = @{ Normal = 'ổn'; Caution = 'hơi chật'; Restricted = 'chật'; Critical = 'nguy cấp' }
$script:RgTaskVi = @{ build = 'build'; test = 'chạy test'; subagent = 'tạo subagent' }

# Đọc các sự kiện nhật ký (logs\rg-yyyyMMdd.jsonl) trong $Days ngày gần nhất; chỉ parse dòng có tên sự kiện cần. Trả [{ ts (giờ máy); event; data }] theo thời gian.
function Read-RgLogEvents([string[]]$Events, [int]$Days = 7, $Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $out = New-Object Collections.ArrayList
    for ($i = $Days; $i -ge 0; $i--) {
        $day = ([datetime]$Now).Date.AddDays(-$i).ToString('yyyyMMdd')
        $p = Join-Path (Initialize-RgHome) "logs\rg-$day.jsonl"
        if (-not (Test-Path -LiteralPath $p)) { continue }
        foreach ($ln in ((Read-RgFileShared $p) -split '\r?\n')) {
            $hit = $false; foreach ($e in $Events) { if ($ln.Contains('"event":"' + $e + '"')) { $hit = $true; break } }
            if (-not $hit) { continue }
            try { $j = ConvertFrom-Json $ln.TrimStart([char]0xFEFF) } catch { continue }
            $t = $null; try { $t = [datetime]::Parse([string]$j.ts, [Globalization.CultureInfo]::InvariantCulture, 'RoundtripKind').ToLocalTime() } catch { continue }
            [void]$out.Add([pscustomobject]@{ ts = $t.ToString('yyyy-MM-dd HH:mm:ss'); event = [string]$j.event; data = $j.data })
        }
    }
    return @($out.ToArray())
}

function New-RgTlItem([string]$Ts, [string]$Kind, [string]$Tone, [string]$Text, [string]$Why, [string]$Page = '', [int]$N = 1) {
    return [pscustomobject][ordered]@{ ts = $Ts; kind = $Kind; tone = $Tone; text = $Text; why = $Why; page = $Page; n = $N }
}
function Get-RgLeafName([string]$Path) { if (-not $Path) { return '' }; return (Split-Path ($Path.TrimEnd('\')) -Leaf) }

# Dòng thời gian $Days ngày gần nhất (mới nhất trước). $Cases/$Journal/$Notes truyền vào để test.
function Get-RgDayTimeline([int]$Days = 7, $Now = $null, $Cases = $null, $Journal = $null, $Notes = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $Days = [math]::Max(1, [math]::Min(30, $Days))
    $cutLocal = ([datetime]$Now).AddDays(-$Days).ToString('yyyy-MM-dd HH:mm:ss')
    $items = New-Object Collections.ArrayList
    # 1. preflight bị cản/cảnh báo/hoãn: gom cùng việc + cùng quyết định + cùng dự án trong 20 phút thành một mục
    if ($null -eq $Notes) { $Notes = Read-RgLogEvents @('preflight-note') $Days $Now }
    $groups = @{}
    foreach ($n in @($Notes | Where-Object { [string]$_.ts -ge $cutLocal } | Sort-Object { [string]$_.ts })) {
        $d = $n.data; $key = "$($d.task)|$($d.decision)|$($d.project)"
        $g = $groups[$key]
        $tNow = [datetime][string]$n.ts
        if ($g -and ($tNow - $g.last).TotalMinutes -le 20) { $g.n++; $g.last = $tNow; continue }
        $g = [pscustomobject]@{ n = 1; first = [string]$n.ts; last = $tNow; d = $d }; $groups[$key] = $g
        [void]$items.Add($g)
    }
    $pfItems = @()
    foreach ($g in @($items)) {
        $d = $g.d; $task = [string]$script:RgTaskVi[[string]$d.task]; if (-not $task) { $task = [string]$d.task }
        $proj = if ($d.project) { ' ' + [string]$d.project } else { '' }
        $st = [string]$script:RgStateVi[[string]$d.state]; if (-not $st) { $st = [string]$d.state }
        $ram = if ($null -ne $d.availRamGB) { ", RAM còn $(Format-RgVi ([double]$d.availRamGB) 1) GB" } else { '' }
        $times = if ($g.n -gt 1) { " (×$($g.n))" } else { '' }
        $act = switch ([string]$d.decision) { 'deny' { 'Đã chặn lại.' } 'defer' { 'Đã bảo agent chờ.' } default { 'Đã nhắc agent cẩn thận.' } }
        $text = "Agent định $task$proj lúc máy đang $st$ram. $act$times"
        $why = [string]$d.why; if (-not $why) { $why = (@($d.reasons) | Select-Object -First 2) -join '; ' }
        $pfItems += New-RgTlItem $g.first 'preflight' $(if ([string]$d.decision -eq 'deny' -or [string]$d.decision -eq 'defer') { 'save' } else { 'info' }) $text $why '' $g.n
    }
    $items.Clear()
    foreach ($p in $pfItems) { [void]$items.Add($p) }
    # 2. journal: dọn dẹp (gom theo kế hoạch + người duyệt + ngày), khôi phục, kết thúc tiến trình
    if ($null -eq $Journal) { $Journal = @(Read-RgJournal) }
    $intent = @{}; foreach ($e in $Journal) { if ($e.phase -eq 'intent') { $intent[[string]$e.actionId] = $e } }
    $clean = @{}; $kills = @{}
    foreach ($c in $Journal) {
        if ($c.phase -notin 'done', 'partial') { continue }
        $i = $intent[[string]$c.actionId]; if (-not $i) { continue }
        $t = $null; try { $t = [datetime]::Parse([string]$c.ts, [Globalization.CultureInfo]::InvariantCulture, 'RoundtripKind').ToLocalTime() } catch { continue }
        $ts = $t.ToString('yyyy-MM-dd HH:mm:ss'); if ($ts -lt $cutLocal) { continue }
        $act = [string]$i.action
        if ($act -eq 'restore') {
            $nm = Get-RgLeafName ([string]$i.target)
            [void]$items.Add((New-RgTlItem $ts 'restore' 'save' "Bạn khôi phục $nm từ bản nén." 'Từ nay Resource Guard không đề xuất nén thư mục đó nữa (xem Cài đặt > Phản hồi khôi phục).' ''))
        } elseif ($act -eq 'kill') {
            $dk = $t.ToString('yyyy-MM-dd'); if (-not $kills.ContainsKey($dk)) { $kills[$dk] = [pscustomobject]@{ n = 0; ts = $ts } }; $kills[$dk].n++; $kills[$dk].ts = $ts
        } else {
            $who = if ($i.extra -and $i.extra.approvedBy) { if ([string]$i.extra.approvedBy -eq 'policy') { 'policy' } else { 'human' } } else { 'human' }
            $k = "$($t.ToString('yyyy-MM-dd'))|$($i.planId)|$who"
            if (-not $clean.ContainsKey($k)) { $clean[$k] = [pscustomobject]@{ n = 0; bytes = 0L; ts = $ts; who = $who; kinds = @{}; archive = 0 } }
            $g = $clean[$k]; $g.n++; $g.bytes += [long]$c.bytes; $g.ts = $ts; $g.kinds[[string]$i.kind] = 1 + [int]$g.kinds[[string]$i.kind]; if ($act -eq 'archive') { $g.archive++ }
        }
    }
    foreach ($g in $clean.Values) {
        $kinds = @($g.kinds.Keys | ForEach-Object { $x = [string]$script:RgKindVi[[string]$_]; if ($x) { $x } else { [string]$_ } } | Select-Object -First 3) -join ', '
        $verb = if ($g.archive -ge $g.n) { 'Nén' } else { 'Dọn' }
        $why = if ($g.who -eq 'policy') { 'Tự dọn theo chính sách bạn đã bật; mọi mục đi qua kiểm tra lại trước khi xoá và có biên lai.' } else { 'Bạn đã duyệt kế hoạch này; mỗi mục được kiểm lại trước khi xoá và có biên lai.' }
        [void]$items.Add((New-RgTlItem $g.ts 'cleanup' 'save' "$verb $($g.n) mục ($kinds). Lấy lại $(Format-RgBytesVi $g.bytes)." $why 'disk'))
    }
    foreach ($g in $kills.Values) { [void]$items.Add((New-RgTlItem $g.ts 'kill' 'save' "Kết thúc $($g.n) tiến trình agent bỏ lại." 'Chỉ tiến trình agent đã đăng ký và đã mất chủ; PID, giờ khởi động và tên được kiểm lại ngay trước khi kết thúc.' 'mem')) }
    # 3. ca bệnh: phát hiện, đã kê đơn, khỏi
    if ($null -eq $Cases) { $Cases = @(Read-RgCases) }
    foreach ($c in @($Cases)) {
        $f = $c.latest; if (-not $f) { continue }
        $dg = @($c.diagnoses | ForEach-Object { $_ })
        $title = if ($dg.Count) { [string]$dg[-1].title } else { [string]$f.summary }
        if ([string]$c.firstSeen -ge $cutLocal) {
            $suf = if ($f.dataSufficiency) { "Dựa trên $($f.dataSufficiency.have) ghi chép; " } else { '' }
            [void]$items.Add((New-RgTlItem ([string]$c.firstSeen) 'case' 'info' "Phát hiện: $title" ($suf + "độ chắc $([string]$f.confidence). Bấm để xem bằng chứng.") 'health'))
        }
        foreach ($tp in @($c.treatments | ForEach-Object { $_ })) {
            if ([string]$tp.when -ge $cutLocal) { [void]$items.Add((New-RgTlItem ([string]$tp.when) 'treat' 'info' "Bạn báo đã làm theo lời khuyên cho ca: $title" $(if ($tp.followUp -and $tp.followUp.dueLocal) { "Sẽ kiểm lại bằng số đo lúc $($tp.followUp.dueLocal)." } else { 'Đã ghi nhận.' }) 'health')) }
        }
        if ([string]$c.status -eq 'khỏi' -and [string]$c.resolvedAt -ge $cutLocal) { [void]$items.Add((New-RgTlItem ([string]$c.resolvedAt) 'case-done' 'save' "Đã khỏi: $title" 'Số đo đã trở về bình thường ở 3 lần dò liên tiếp.' 'health')) }
    }
    return @($items.ToArray() | Sort-Object { [string]$_.ts } -Descending | Select-Object -First 80)
}

# Một câu mở đầu + vài con số cho trang dòng thời gian. Chỉ nói điều đếm được.
function Get-RgDayHeadline($Items, $Cases = $null) {
    $waits = 0; foreach ($x in @($Items | Where-Object { $_.kind -eq 'preflight' -and $_.tone -eq 'save' })) { $waits += [int]$x.n }
    if ($null -eq $Cases) { $Cases = @(Read-RgCases) }
    $active = @($Cases | Where-Object { @('khỏi', 'người dùng bảo bình thường') -cnotcontains [string]$_.status }).Count
    if ($waits -eq 0 -and $active -eq 0) { return 'Máy ổn. Tuần này Resource Guard chưa phải cản agent lần nào.' }
    $p = @(); if ($waits -gt 0) { $p += "đã bảo agent chờ hoặc chặn $waits lần" }; if ($active -gt 0) { $p += "$active ca đang theo dõi" }
    return ('Tuần này ' + ($p -join ', ') + '.')
}

# ---------- E5.1 Thẻ "Resource Guard đã làm gì cho bạn": chỉ số đo được, kèm khoảng thời gian ----------
function Get-RgValueSummary([int]$Days = 30, $Now = $null, $Cases = $null, $Effect = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $cut = ([datetime]$Now).Date.AddDays(-$Days).ToString('yyyy-MM-dd')
    if ($null -eq $Effect) { $Effect = Get-RgEffectMetrics $Days }
    $pf = [ordered]@{ allow = 0; warn = 0; defer = 0; deny = 0 }; $sessions = 0
    foreach ($r in @(Read-RgJsonl (Get-RgStatePath 'rollup-day.jsonl') | Where-Object { [string]$_.day -ge $cut })) {
        $sessions += [int]$r.sessions
        if ($r.preflight) { foreach ($k in @($pf.Keys)) { $pf[$k] = [int]$pf[$k] + [int]$r.preflight.$k } }
    }
    try { $t = Get-RgDayLogCounts (([datetime]$Now).ToString('yyyy-MM-dd')); $sessions += [int]$t.sessions; foreach ($k in @($pf.Keys)) { $pf[$k] = [int]$pf[$k] + [int]$t.preflight.$k } } catch { }
    if ($null -eq $Cases) { $Cases = @(Read-RgCases) }
    $cutStamp = ([datetime]$Now).AddDays(-$Days).ToString('yyyy-MM-dd HH:mm:ss')
    $found = @($Cases | Where-Object { [string]$_.firstSeen -ge $cutStamp }).Count
    $resolved = @($Cases | Where-Object { [string]$_.status -eq 'khỏi' -and [string]$_.resolvedAt -ge $cutStamp }).Count
    $freedGB = [math]::Round([double]$Effect.freedBytes / 1GB, 2)
    $tiles = @()
    $tiles += [pscustomobject][ordered]@{ id = 'freed'; value = (Format-RgBytesVi ([long]$Effect.freedBytes)); label = 'lấy lại nhờ dọn có kiểm soát'; note = "$($Effect.items) mục, mỗi mục có biên lai"; has = ([long]$Effect.freedBytes -gt 0) }
    $tiles += [pscustomobject][ordered]@{ id = 'preflight'; value = [string]([int]$pf.defer + [int]$pf.deny); label = 'lần bảo agent chờ hoặc chặn'; note = "$($pf.allow) lần cho chạy, $($pf.warn) lần cảnh báo, $sessions phiên agent được canh"; has = (([int]$pf.defer + [int]$pf.deny + [int]$pf.warn + [int]$pf.allow) -gt 0) }
    $tiles += [pscustomobject][ordered]@{ id = 'cases'; value = [string]$found; label = 'ca bệnh đã phát hiện'; note = "$resolved ca đã khỏi"; has = ($found -gt 0) }
    $tiles += [pscustomobject][ordered]@{ id = 'orphans'; value = [string][int]$Effect.kills; label = 'tiến trình mồ côi đã xử lý'; note = 'chỉ tiến trình agent bỏ lại, đã kiểm lại trước khi kết thúc'; has = ([int]$Effect.kills -gt 0) }
    $rr = if ([int]$Effect.archives -gt 0) { (Format-RgVi (100.0 * [double]$Effect.restoreRate) 0) + '%' } else { '–' }
    $tiles += [pscustomobject][ordered]@{ id = 'restore'; value = $rr; label = 'tỉ lệ phải khôi phục sau khi nén'; note = $(if ([int]$Effect.archives -gt 0) { "$($Effect.restores) khôi phục trên $($Effect.archives) lần nén; càng thấp càng tốt" } else { 'chưa nén lần nào' }); has = ([int]$Effect.archives -gt 0) }
    return [pscustomobject][ordered]@{ days = $Days; since = $cut; tiles = $tiles; freedGB = $freedGB; sessions = $sessions; preflight = [pscustomobject]$pf; casesFound = $found; casesResolved = $resolved; restoreRate = [double]$Effect.restoreRate }
}
