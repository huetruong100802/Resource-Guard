# rg-symptoms.ps1 - nền "bình thường của máy này" và bộ dò triệu chứng tất định (plan-experience D2). Dot-source từ rg-common.ps1; chỉ định nghĩa hàm.
# Đầu vào là các kho dài hạn của rg-longterm.ps1 (rollup giờ/ngày, thay đổi hệ thống, danh bạ tiến trình, lịch sử đĩa, đỉnh RAM tác vụ), KHÔNG đọc metrics thô.
# Mỗi bộ dò trả finding { id; detector; subject; severity; confidence; since; evidence[]; summary; advice[]; dataSufficiency }.
# Evidence có id ổn định để AI (D3) và UI trích dẫn. Mọi câu số liệu ở "summary" sinh từ chính evidence, nên chạy được khi không có AI.
# Không bộ dò nào đề xuất xoá file hay kết thúc tiến trình: chỉ giải thích + lời khuyên có sẵn trong Get-RgAdviceCatalog.

$script:RgSeverities = @('info', 'watch', 'warn', 'alert')

# ---------- Thống kê ----------

function Get-RgMedian($Values) {
    $v = @($Values | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ } | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    if ($v.Count % 2 -eq 1) { return $v[[int](($v.Count - 1) / 2)] }
    return (($v[$v.Count / 2 - 1] + $v[$v.Count / 2]) / 2.0)
}
# Độ lệch tuyệt đối trung vị (MAD): bền với một lần đột biến.
function Get-RgMad($Values) {
    $m = Get-RgMedian $Values
    if ($null -eq $m) { return $null }
    return (Get-RgMedian @($Values | Where-Object { $null -ne $_ } | ForEach-Object { [math]::Abs([double]$_ - $m) }))
}
# Hồi quy tuyến tính y = a + b*x: { n; slope; intercept; r2 }.
function Get-RgLinearFit($Xs, $Ys) {
    $x = @($Xs | ForEach-Object { [double]$_ }); $y = @($Ys | ForEach-Object { [double]$_ }); $n = $x.Count
    if ($n -lt 2) { return [pscustomobject]@{ n = $n; slope = 0.0; intercept = 0.0; r2 = 0.0 } }
    $mx = ($x | Measure-Object -Average).Average; $my = ($y | Measure-Object -Average).Average
    $sxx = 0.0; $sxy = 0.0; $syy = 0.0
    for ($i = 0; $i -lt $n; $i++) { $dx = $x[$i] - $mx; $dy = $y[$i] - $my; $sxx += $dx * $dx; $sxy += $dx * $dy; $syy += $dy * $dy }
    if ($sxx -eq 0) { return [pscustomobject]@{ n = $n; slope = 0.0; intercept = $my; r2 = 0.0 } }
    $b = $sxy / $sxx
    $r2 = if ($syy -eq 0) { 0.0 } else { ($sxy * $sxy) / ($sxx * $syy) }
    return [pscustomobject]@{ n = $n; slope = $b; intercept = ($my - $b * $mx); r2 = $r2 }
}

function Format-RgVi($X, [int]$D = 1) {
    return ([math]::Round([double]$X, $D)).ToString(('0.' + ('0' * $D)).TrimEnd('.'), [Globalization.CultureInfo]::GetCultureInfo('vi-VN'))
}
function ConvertTo-RgHourDate([string]$Key) { return [datetime]::ParseExact($Key, 'yyyy-MM-dd HH', [Globalization.CultureInfo]::InvariantCulture) }
function ConvertTo-RgDayDate([string]$Key) { return [datetime]::ParseExact($Key, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) }

# ---------- Danh mục lời khuyên (cố định; AI chỉ được chọn id, không tự viết lệnh) ----------

function Get-RgAdviceCatalog {
    return [ordered]@{
        'restart-app'         = [pscustomobject]@{ id = 'restart-app'; title = 'Khởi động lại ứng dụng đó'; text = 'Đóng hẳn ứng dụng rồi mở lại: RAM của nó sẽ về mức ban đầu. Nếu tăng lại đều đặn thì nên cập nhật hoặc báo lỗi cho nhà phát hành.'; kind = 'user' }
        'review-startup'      = [pscustomobject]@{ id = 'review-startup'; title = 'Xem lại mục tự khởi động'; text = 'Mở Cài đặt Windows > Ứng dụng > Khởi động và tắt mục không cần. Resource Guard không tự tắt giúp bạn.'; kind = 'user' }
        'wsl-shutdown'        = [pscustomobject]@{ id = 'wsl-shutdown'; title = 'Tắt WSL khi không dùng'; text = 'Khi không cần WSL/Docker, chạy "wsl --shutdown" trong terminal để trả RAM cho Windows. Resource Guard không tự chạy lệnh này.'; kind = 'user' }
        'wslconfig-limit'     = [pscustomobject]@{ id = 'wslconfig-limit'; title = 'Giới hạn RAM của WSL'; text = 'Tạo/sửa tệp .wslconfig ở thư mục người dùng với mục [wsl2] memory=... để WSL không chiếm quá nhiều RAM, rồi chạy "wsl --shutdown".'; kind = 'user' }
        'clean-disk-culprit'  = [pscustomobject]@{ id = 'clean-disk-culprit'; title = 'Dọn đúng nhóm đang lớn dần'; text = 'Mở trang Ổ đĩa, quét lại và duyệt nhóm đang phình nhanh nhất. Mọi thứ dọn đều đi qua kế hoạch và có thể lấy lại.'; kind = 'page'; page = '#disk' }
        'av-exclusion'        = [pscustomobject]@{ id = 'av-exclusion'; title = 'Cân nhắc loại trừ thư mục dự án khỏi quét'; text = 'Nếu bạn tin tưởng thư mục dự án, có thể tự thêm nó vào danh sách loại trừ của phần mềm diệt virus/Windows Search để build nhanh hơn. Resource Guard không bao giờ tự đổi cấu hình bảo mật.'; kind = 'user' }
        'restart-machine'     = [pscustomobject]@{ id = 'restart-machine'; title = 'Khởi động lại máy khi tiện'; text = 'Máy đã chạy lâu và RAM nền tăng dần từ lần khởi động trước; khởi động lại khi tiện sẽ trả về mức ban đầu.'; kind = 'user' }
        'reduce-build-threads' = [pscustomobject]@{ id = 'reduce-build-threads'; title = 'Giảm số luồng build'; text = 'Build của dự án này đang cần nhiều RAM hơn trước. Giảm số luồng song song hoặc đóng bớt ứng dụng khi build.'; kind = 'user' }
        'check-idle-cpu'      = [pscustomobject]@{ id = 'check-idle-cpu'; title = 'Xem tiến trình chiếm CPU lúc rảnh'; text = 'Mở trang Bộ nhớ & tiến trình, xem tiến trình đứng đầu về CPU trong các giờ máy thường rảnh và quyết định giữ hay tắt.'; kind = 'user' }
        'pagefile-space'      = [pscustomobject]@{ id = 'pagefile-space'; title = 'Giải phóng chỗ cho tệp hoán đổi'; text = 'Bộ nhớ cam kết đang gần đầy và ổ hệ thống ít chỗ nên Windows không nới thêm được. Giải phóng chỗ ở ổ hệ thống hoặc đóng bớt ứng dụng.'; kind = 'user' }
        'orphan-hook'         = [pscustomobject]@{ id = 'orphan-hook'; title = 'Dọn tiến trình sót sau phiên agent'; text = 'Tiến trình do agent sinh ra đang bị bỏ sót lặp lại. Resource Guard sẽ nhắc dọn một cú bấm khi phiên kết thúc; bạn cũng có thể cấu hình hook SessionEnd.'; kind = 'action'; actionId = 'end-process' }
        'check-disk-health'   = [pscustomobject]@{ id = 'check-disk-health'; title = 'Kiểm tra ổ đĩa'; text = 'Resource Guard không ghi được dữ liệu nhiều lần. Kiểm tra ổ còn chỗ và còn khoẻ (chkdsk / công cụ của hãng ổ).'; kind = 'user' }
    }
}

# ---------- Dựng finding ----------

function New-RgFinding {
    param([string]$Detector, [string]$Subject, [string]$Severity, [double]$Confidence, [string]$Since, $Evidence, [string]$Summary, $Advice = @(), $Sufficiency = $null)
    $i = 0
    $ev = @($Evidence | ForEach-Object { $i++; $e = $_; $e | Add-Member -NotePropertyName id -NotePropertyValue ("{0}:{1}:e{2}" -f $Detector, $Subject, $i) -Force -PassThru })
    $conf = if ($Confidence -ge 0.8) { 'high' } elseif ($Confidence -ge 0.55) { 'medium' } else { 'low' }
    return [pscustomobject][ordered]@{
        id = "$Detector|$Subject"; detector = $Detector; subject = $Subject; severity = $Severity; confidence = $conf; confidenceScore = [math]::Round($Confidence, 2)
        since = $Since; evidence = $ev; summary = $Summary; advice = @($Advice); dataSufficiency = $Sufficiency
    }
}
function Get-RgSeverityRank([string]$S) { return [array]::IndexOf($script:RgSeverities, $S) }
function New-RgSeriesEv([string]$Label, [string]$Unit, $Points) { return [pscustomobject][ordered]@{ kind = 'series'; label = $Label; unit = $Unit; points = @($Points) } }
function New-RgStatEv([string]$Label, $Value, [string]$Unit) { return [pscustomobject][ordered]@{ kind = 'stat'; label = $Label; value = $Value; unit = $Unit } }
function New-RgEventEv([string]$Label, [string]$Ts, [string]$ChangeKind, [string]$Name) { return [pscustomobject][ordered]@{ kind = 'event'; label = $Label; ts = $Ts; change = $ChangeKind; name = $Name } }

# ---------- Ngữ cảnh dữ liệu ----------

# Đọc các kho dài hạn (chỉ phần gần đây) thành một ngữ cảnh thuần cho bộ dò. $Now để test tất định.
function Get-RgSymptomContext($Now = $null, [int]$HourDays = 35, [int]$DayDays = 120) {
    if ($null -eq $Now) { $Now = Get-Date }
    $hCut = ([datetime]$Now).AddDays(-$HourDays).ToString('yyyy-MM-dd HH'); $dCut = ([datetime]$Now).AddDays(-$DayDays).ToString('yyyy-MM-dd')
    $readTail = {
        param($name, $key, $cut, $rx)
        $p = Get-RgStatePath $name; $out = New-Object Collections.ArrayList
        if (Test-Path -LiteralPath $p) {
            foreach ($ln in ((Read-RgFileShared $p) -split '\r?\n')) {
                if ($ln -notmatch $rx) { continue }
                if ([string]::CompareOrdinal($Matches[1], $cut) -lt 0) { continue }
                try { [void]$out.Add((ConvertFrom-Json $ln.TrimStart([char]0xFEFF))) } catch { }
            }
        }
        return $out.ToArray()
    }
    $hours = @(& $readTail 'rollup-hour.jsonl' 'hour' $hCut '"hour":"(\d{4}-\d\d-\d\d \d\d)"' | Sort-Object { [string]$_.hour })
    $days = @(& $readTail 'rollup-day.jsonl' 'day' $dCut '"day":"(\d{4}-\d\d-\d\d)"' | Sort-Object { [string]$_.day })
    $changes = @(& $readTail 'changes.jsonl' 'ts' $dCut '"ts":"(\d{4}-\d\d-\d\d)' | Sort-Object { [string]$_.ts })
    $disk = @(& $readTail 'disk-history.jsonl' 'ts' $dCut '"ts":"(\d{4}-\d\d-\d\d)' | Sort-Object { [string]$_.ts })
    $io = $null; try { $io = Get-RgIoHealth } catch { }
    return [pscustomobject]@{ now = [datetime]$Now; hours = $hours; days = $days; changes = $changes; disk = $disk; catalog = (Read-RgProcCatalog); taskPeaks = (Read-RgTaskPeaks); io = $io }
}

# ---------- Nền "bình thường của máy này" (D2.2) ----------

# Theo giờ-trong-tuần (168 ô) và theo ngày: trung vị + MAD cho ram.p50, cpu.p50, commit.p50. Chưa đủ dữ liệu => learning = true và nói còn bao nhiêu ngày.
function New-RgBaseline($Ctx, [int]$MinDays = 7, [int]$MinCell = 3) {
    $hrs = @($Ctx.hours); $cells = @{}
    foreach ($h in $hrs) {
        $dt = ConvertTo-RgHourDate ([string]$h.hour); $how = ([int]$dt.DayOfWeek) * 24 + $dt.Hour
        foreach ($m in @(@('ram', $h.ram), @('cpu', $h.cpu), @('commit', $h.commit))) {
            if ($null -eq $m[1] -or $null -eq $m[1].p50) { continue }
            $k = "$($m[0])|$how"; if (-not $cells.ContainsKey($k)) { $cells[$k] = New-Object Collections.ArrayList }
            [void]$cells[$k].Add([double]$m[1].p50)
        }
    }
    $dayKeys = @($Ctx.days | ForEach-Object { [string]$_.day }) + @($hrs | ForEach-Object { ([string]$_.hour).Substring(0, 10) }) | Select-Object -Unique
    $have = @($dayKeys).Count
    return [pscustomobject]@{ days = $have; minDays = $MinDays; learning = ($have -lt $MinDays); remainingDays = [math]::Max(0, $MinDays - $have); minCell = $MinCell; cells = $cells }
}
# Trung vị + MAD của một ô; $null nếu ô chưa đủ mẫu.
function Get-RgBaselineCell($Baseline, [string]$Metric, [string]$HourKey) {
    $dt = ConvertTo-RgHourDate $HourKey; $how = ([int]$dt.DayOfWeek) * 24 + $dt.Hour
    $k = "$Metric|$how"
    if (-not $Baseline.cells.ContainsKey($k) -or $Baseline.cells[$k].Count -lt $Baseline.minCell) { return $null }
    $v = @($Baseline.cells[$k])
    return [pscustomobject]@{ median = (Get-RgMedian $v); mad = (Get-RgMad $v); n = $v.Count }
}

# ---------- Người dùng dạy máy: "bình thường với máy tôi" ----------

function Get-RgNormalPath { return (Get-RgStatePath 'symptom-normal.json') }
function Read-RgNormal {
    $p = Get-RgNormalPath; $o = @{}
    if (Test-Path -LiteralPath $p) { try { $j = ConvertFrom-Json (Read-RgFileShared $p); foreach ($x in @($j.items.PSObject.Properties)) { $o[[string]$x.Name] = $x.Value } } catch { } }
    return $o
}
# Ghi nhận đối tượng này là bình thường. Chỉ ảnh hưởng cảnh báo (findings), KHÔNG ảnh hưởng policy dọn dẹp.
function Set-RgNormal([string]$FindingId, [string]$Severity) {
    $o = Read-RgNormal
    $o[$FindingId] = [pscustomobject]@{ ts = (Get-RgStampLocal); severity = $Severity }
    $items = [ordered]@{}; foreach ($k in ($o.Keys | Sort-Object)) { $items[$k] = $o[$k] }
    Write-RgFileAtomic (Get-RgNormalPath) (ConvertTo-Json -InputObject ([ordered]@{ v = 1; items = $items }) -Depth 4 -Compress)
}
function Clear-RgNormal([string]$FindingId) {
    $o = Read-RgNormal; if (-not $o.ContainsKey($FindingId)) { return }
    $o.Remove($FindingId); $items = [ordered]@{}; foreach ($k in ($o.Keys | Sort-Object)) { $items[$k] = $o[$k] }
    Write-RgFileAtomic (Get-RgNormalPath) (ConvertTo-Json -InputObject ([ordered]@{ v = 1; items = $items }) -Depth 4 -Compress)
}

# ---------- Bộ dò 1: rò RAM của một tiến trình ----------

function Find-RgMemoryLeaks($Ctx) {
    $hrs = @($Ctx.hours | Select-Object -Last 12)
    if ($hrs.Count -lt 4) { return @() }
    $by = @{}
    foreach ($h in $hrs) { foreach ($p in @($h.procs)) { if ([string]$p.workload -like 'system|*') { continue }; $k = [string]$p.name; if (-not $by.ContainsKey($k)) { $by[$k] = New-Object Collections.ArrayList }; [void]$by[$k].Add([pscustomobject]@{ hour = [string]$h.hour; ram = [double]$p.ramP50; n = [int]$p.n }) } }
    $out = @()
    foreach ($k in $by.Keys) {
        $pts = @($by[$k]); if ($pts.Count -lt 4) { continue }
        # chỉ xét đoạn liên tục MỚI NHẤT (không có khoảng trống giờ) và không tụt: tụt mạnh = ứng dụng đã khởi động lại, bắt đầu đoạn mới
        $run = New-Object Collections.ArrayList; $prevT = $null; $prevR = $null
        foreach ($p in $pts) {
            $t = ConvertTo-RgHourDate $p.hour
            if ($null -ne $prevT -and (($t - $prevT).TotalHours -gt 1.5 -or $p.ram -lt $prevR * 0.85)) { $run.Clear() }
            [void]$run.Add($p); $prevT = $t; $prevR = $p.ram
        }
        if ($run.Count -lt 4) { continue }
        $xs = 0..($run.Count - 1); $ys = @($run | ForEach-Object { $_.ram })
        $fit = Get-RgLinearFit $xs $ys
        if ($fit.slope -le 50 -or $fit.r2 -lt 0.7) { continue }
        $first = $run[0]; $last = $run[$run.Count - 1]
        $sev = if ($fit.slope -ge 200) { 'warn' } else { 'watch' }
        $conf = [math]::Min(0.95, 0.4 + 0.4 * $fit.r2 + 0.03 * $run.Count)
        $ev = @((New-RgSeriesEv ("RAM của " + $k + " theo giờ") 'MB' @($run | ForEach-Object { [pscustomobject]@{ t = $_.hour; v = $_.ram } })),
            (New-RgStatEv 'Tốc độ tăng' ([math]::Round($fit.slope, 0)) 'MB/giờ'), (New-RgStatEv 'Độ khớp đường thẳng (R²)' ([math]::Round($fit.r2, 2)) ''))
        $sum = "$k đang tăng RAM đều khoảng $(Format-RgVi $fit.slope 0) MB mỗi giờ: từ $(Format-RgVi $first.ram 0) MB lên $(Format-RgVi $last.ram 0) MB trong $($run.Count) giờ gần nhất."
        $out += New-RgFinding 'ram-leak' $k.ToLowerInvariant() $sev $conf $first.hour $ev $sum @('restart-app') ([pscustomobject]@{ ok = $true; need = '4 giờ liên tục'; have = "$($run.Count) giờ" })
    }
    return $out
}

# ---------- Bộ dò 2: nền RAM tăng (máy rảnh mà vẫn ăn nhiều hơn trước) ----------

function Find-RgRamBaselineRise($Ctx) {
    $d = @($Ctx.days | Where-Object { $_.ram })
    if ($d.Count -lt 10) { return @() }
    $v = @($d | ForEach-Object { [double]$_.ram.p10 }); $best = $null
    for ($k = 3; $k -le $d.Count - 3; $k++) {
        $left = @($v[0..($k - 1)]); $right = @($v[$k..($d.Count - 1)])
        $ml = Get-RgMedian $left; $mr = Get-RgMedian $right; $diff = $mr - $ml
        if ($diff -lt 1.0) { continue }
        if (@($right | Where-Object { $_ -lt $ml + 0.5 * $diff }).Count -gt 0) { continue }   # phải kéo dài: mọi ngày sau điểm gãy đều ở mức mới
        if (@($left | Where-Object { $_ -gt $ml + 0.5 * $diff }).Count -gt 0) { continue }
        if ($null -eq $best -or $diff -gt $best.diff) { $best = [pscustomobject]@{ k = $k; diff = $diff; ml = $ml; mr = $mr } }
    }
    if (-not $best) { return @() }
    $brk = [string]$d[$best.k].day; $bd = ConvertTo-RgDayDate $brk
    $near = @($Ctx.changes | Where-Object { @('software-installed', 'software-updated', 'startup-added') -contains [string]$_.kind -and [math]::Abs(((ConvertTo-RgDayDate ([string]$_.ts).Substring(0, 10)) - $bd).TotalDays) -le 3 })
    $newProcs = @(); if ($Ctx.catalog -and $Ctx.catalog.procs) { $newProcs = @($Ctx.catalog.procs.PSObject.Properties | ForEach-Object { $_.Value } | Where-Object { $_.firstSeen -and [math]::Abs(((ConvertTo-RgDayDate ([string]$_.firstSeen).Substring(0, 10)) - $bd).TotalDays) -le 3 -and [double]$_.maxRamMB -ge 150 }) }
    $ev = @((New-RgSeriesEv 'Nền RAM lúc rảnh theo ngày (p10)' 'GB' @($d | ForEach-Object { [pscustomobject]@{ t = $_.day; v = [double]$_.ram.p10 } })),
        (New-RgStatEv 'Nền trước điểm gãy' ([math]::Round($best.ml, 1)) 'GB'), (New-RgStatEv 'Nền sau điểm gãy' ([math]::Round($best.mr, 1)) 'GB'))
    foreach ($c in ($near | Select-Object -First 5)) { $ev += New-RgEventEv ("Thay đổi hệ thống: " + [string]$c.kind) ([string]$c.ts) ([string]$c.kind) ([string]$c.name) }
    foreach ($p in ($newProcs | Select-Object -First 3)) { $ev += New-RgEventEv 'Tiến trình lần đầu xuất hiện' ([string]$p.firstSeen) 'proc-first-seen' ([string]$p.name) }
    $sev = if ($best.diff -ge 2.0) { 'warn' } else { 'watch' }
    $sum = "Từ $brk nền RAM lúc máy rảnh tăng $(Format-RgVi $best.diff 1) GB (từ $(Format-RgVi $best.ml 1) lên $(Format-RgVi $best.mr 1) GB) và giữ nguyên mức mới."
    if ($near.Count -gt 0) { $sum += " Quanh ngày đó có $($near.Count) thay đổi hệ thống (phần mềm/mục tự khởi động mới)." }
    return @(New-RgFinding 'ram-baseline-rise' 'ram' $sev ([math]::Min(0.9, 0.5 + 0.1 * [math]::Min(4, $best.diff))) $brk $ev $sum @('review-startup') ([pscustomobject]@{ ok = $true; need = '10 ngày'; have = "$($d.Count) ngày" }))
}

# ---------- Bộ dò 3: WSL/Docker giữ RAM ----------

function Find-RgWslHolding($Ctx) {
    $hrs = @($Ctx.hours | Select-Object -Last 6); if ($hrs.Count -eq 0) { return @() }
    $run = New-Object Collections.ArrayList
    foreach ($h in $hrs) {
        $p = @($h.procs | Where-Object { [string]$_.name -match '^vmmem' } | Sort-Object ramP50 -Descending)[0]
        $ok = $p -and [double]$p.ramP50 -ge 1500 -and [double]$p.cpuMax -lt 5 -and [int]$h.heavyN -eq 0 -and [int]$p.seen -ge 0.8 * [int]$h.n
        if ($ok) { [void]$run.Add([pscustomobject]@{ hour = [string]$h.hour; ram = [double]$p.ramP50; cpu = [double]$p.cpuMax }) } else { $run.Clear() }
    }
    if ($run.Count -lt 1) { return @() }
    $mx = ($run | Measure-Object ram -Maximum).Maximum
    $sev = if ($mx -ge 4000) { 'warn' } else { 'watch' }
    $ev = @((New-RgSeriesEv 'RAM của vmmem theo giờ' 'MB' @($run | ForEach-Object { [pscustomobject]@{ t = $_.hour; v = $_.ram } })), (New-RgStatEv 'CPU cao nhất của vmmem' ([math]::Round((($run | Measure-Object cpu -Maximum).Maximum), 1)) '%'), (New-RgStatEv 'Số giờ liên tiếp giữ RAM mà không làm gì' $run.Count 'giờ'))
    $sum = "WSL/Docker đang giữ khoảng $(Format-RgVi ($mx / 1024.0) 1) GB RAM trong $($run.Count) giờ liền mà gần như không làm gì (CPU dưới 5%) và không có build nào đang chạy."
    return @(New-RgFinding 'wsl-holding' 'wsl' $sev 0.8 $run[0].hour $ev $sum @('wsl-shutdown', 'wslconfig-limit') ([pscustomobject]@{ ok = $true; need = '1 giờ'; have = "$($run.Count) giờ" }))
}

# ---------- Bộ dò 4: ổ đầy dần + thủ phạm ----------

function Find-RgDiskFilling($Ctx) {
    $d = @($Ctx.days | Select-Object -Last 14); if ($d.Count -lt 7) { return @() }
    $out = @(); $letters = @($d | ForEach-Object { $_.drives } | ForEach-Object { [string]$_.drive } | Select-Object -Unique)
    foreach ($L in $letters) {
        $pts = @($d | ForEach-Object { $dr = @($_.drives | Where-Object { [string]$_.drive -eq $L })[0]; if ($dr) { [pscustomobject]@{ day = [string]$_.day; free = [double]$dr.freeLastGB } } })
        if ($pts.Count -lt 7) { continue }
        $t0 = ConvertTo-RgDayDate $pts[0].day
        $fit = Get-RgLinearFit @($pts | ForEach-Object { ((ConvertTo-RgDayDate $_.day) - $t0).TotalDays }) @($pts | ForEach-Object { $_.free })
        $drop = $pts[0].free - $pts[$pts.Count - 1].free
        if ($fit.slope -ge -0.3 -or $fit.r2 -lt 0.6 -or $drop -lt 2.0) { continue }
        $last = $pts[$pts.Count - 1].free; $daysLeft = $last / (-$fit.slope)
        if ($daysLeft -gt 30) { continue }
        $sev = if ($daysLeft -le 7) { 'alert' } elseif ($daysLeft -le 14) { 'warn' } else { 'watch' }
        $ev = @((New-RgSeriesEv "Chỗ trống ổ $L theo ngày" 'GB' @($pts | ForEach-Object { [pscustomobject]@{ t = $_.day; v = $_.free } })), (New-RgStatEv 'Tốc độ giảm' ([math]::Round(-$fit.slope, 1)) 'GB/ngày'), (New-RgStatEv 'Còn đủ dùng khoảng' ([math]::Round($daysLeft, 0)) 'ngày'))
        # thủ phạm: nhóm tăng nhiều nhất giữa lượt quét đầu và cuối trong cửa sổ
        $culprit = ''
        $dh = @($Ctx.disk | Where-Object { [string]$_.kind -eq 'breakdown' -and [string]$_.drive -eq $L -and [string]$_.ts -ge ((ConvertTo-RgDayDate $pts[0].day).AddDays(-4).ToString('yyyy-MM-dd')) })
        if ($dh.Count -ge 2) {
            $a = $dh[0]; $b = $dh[$dh.Count - 1]; $grow = @()
            foreach ($c in @($b.byCat.PSObject.Properties)) { $was = 0L; if ($a.byCat.PSObject.Properties[$c.Name]) { $was = [long]$a.byCat.($c.Name) }; $g = [long]$c.Value - $was; if ($g -gt 0) { $grow += [pscustomobject]@{ cat = [string]$c.Name; bytes = $g } } }
            $top = @($grow | Sort-Object bytes -Descending | Select-Object -First 3)
            foreach ($t in $top) { $ev += New-RgStatEv ("Nhóm tăng: " + $t.cat) ([math]::Round($t.bytes / 1GB, 1)) 'GB' }
            if ($top.Count -gt 0) { $culprit = " Nhóm lớn lên nhiều nhất: $($top[0].cat) (+$(Format-RgVi ($top[0].bytes / 1GB) 1) GB)." }
        }
        $sum = "Ổ $L mất khoảng $(Format-RgVi (-$fit.slope) 1) GB mỗi ngày; còn $(Format-RgVi $last 1) GB, đủ dùng khoảng $(Format-RgVi $daysLeft 0) ngày nếu giữ tốc độ này.$culprit"
        $out += New-RgFinding 'disk-filling' ('disk:' + $L) $sev ([math]::Min(0.95, 0.4 + 0.5 * $fit.r2)) $pts[0].day $ev $sum @('clean-disk-culprit') ([pscustomobject]@{ ok = $true; need = '7 ngày'; have = "$($pts.Count) ngày" })
    }
    return $out
}

# ---------- Bộ dò 5: tiến trình mồ côi lặp lại ----------

function Find-RgRepeatOrphans($Ctx) {
    $d = @($Ctx.days | Select-Object -Last 7); if ($d.Count -lt 5) { return @() }
    $bad = @($d | Where-Object { [int]$_.orphN -gt 0 })
    if ($bad.Count -lt 3) { return @() }
    $ev = @((New-RgSeriesEv 'Số mẫu có tiến trình sót của agent, theo ngày' 'mẫu' @($d | ForEach-Object { [pscustomobject]@{ t = [string]$_.day; v = [int]$_.orphN } })), (New-RgStatEv 'Số ngày có tiến trình sót trong 7 ngày gần nhất' $bad.Count 'ngày'))
    $sev = if ($bad.Count -ge 5) { 'warn' } else { 'watch' }
    $sum = "Trong 7 ngày gần nhất có $($bad.Count) ngày agent để sót tiến trình sau khi phiên kết thúc."
    return @(New-RgFinding 'repeat-orphans' 'orphans' $sev 0.75 ([string]$bad[0].day) $ev $sum @('orphan-hook') ([pscustomobject]@{ ok = $true; need = '5 ngày'; have = "$($d.Count) ngày" }))
}

# ---------- Bộ dò 6: rác tự khởi động (mục mới + nền RAM tăng sau đó) ----------

function Find-RgStartupJunk($Ctx) {
    $d = @($Ctx.days | Where-Object { $_.ram }); if ($d.Count -lt 7) { return @() }
    $since = $Ctx.now.AddDays(-21).ToString('yyyy-MM-dd'); $out = @()
    foreach ($c in @($Ctx.changes | Where-Object { [string]$_.kind -eq 'startup-added' -and ([string]$_.ts).Substring(0, 10) -ge $since })) {
        $day = ([string]$c.ts).Substring(0, 10)
        $before = @($d | Where-Object { [string]$_.day -lt $day } | Select-Object -Last 3 | ForEach-Object { [double]$_.ram.p10 })
        $after = @($d | Where-Object { [string]$_.day -gt $day } | Select-Object -First 3 | ForEach-Object { [double]$_.ram.p10 })
        if ($before.Count -lt 3 -or $after.Count -lt 3) { continue }
        $diff = (Get-RgMedian $after) - (Get-RgMedian $before)
        if ($diff -lt 0.3) { continue }
        $ev = @((New-RgSeriesEv 'Nền RAM lúc rảnh theo ngày (p10)' 'GB' @($d | Select-Object -Last 14 | ForEach-Object { [pscustomobject]@{ t = [string]$_.day; v = [double]$_.ram.p10 } })), (New-RgEventEv 'Mục tự khởi động mới' ([string]$c.ts) 'startup-added' ([string]$c.name)), (New-RgStatEv 'Nền RAM 3 ngày trước' ([math]::Round((Get-RgMedian $before), 2)) 'GB'), (New-RgStatEv 'Nền RAM 3 ngày sau' ([math]::Round((Get-RgMedian $after), 2)) 'GB'))
        $sum = "Mục tự khởi động '$($c.name)' xuất hiện ngày $day; sau đó nền RAM lúc rảnh cao hơn khoảng $(Format-RgVi $diff 1) GB."
        $out += New-RgFinding 'startup-junk' ([string]$c.name).ToLowerInvariant() 'watch' 0.6 $day $ev $sum @('review-startup') ([pscustomobject]@{ ok = $true; need = '3 ngày trước và sau'; have = 'đủ' })
    }
    return $out
}

# ---------- Bộ dò 7: áp lực commit ----------

function Find-RgCommitPressure($Ctx) {
    $hrs = @($Ctx.hours | Select-Object -Last 72); $days = @($Ctx.days | Select-Object -Last 7)
    $hot = @($hrs | Where-Object { $_.commit -and [double]$_.commit.max -gt 90 })
    $hotDays = @($days | Where-Object { $null -ne $_.commitMax -and [double]$_.commitMax -gt 90 })
    if ($hot.Count -lt 6 -and $hotDays.Count -lt 3) { return @() }
    $sysFree = $null; $lastDay = $days | Select-Object -Last 1
    if ($lastDay) { $sd = @($lastDay.drives | Sort-Object drive)[0]; if ($sd) { $sysFree = [double]$sd.freeLastGB } }
    $ev = @((New-RgSeriesEv 'Bộ nhớ cam kết cao nhất theo giờ (72 giờ gần nhất)' '%' @($hrs | Where-Object { $_.commit } | ForEach-Object { [pscustomobject]@{ t = [string]$_.hour; v = [double]$_.commit.max } })), (New-RgStatEv 'Số giờ vượt 90%' $hot.Count 'giờ'))
    if ($null -ne $sysFree) { $ev += New-RgStatEv 'Chỗ trống ổ hệ thống' ([math]::Round($sysFree, 1)) 'GB' }
    $advice = @('pagefile-space'); $sev = if ($hot.Count -ge 24 -or $hotDays.Count -ge 5) { 'warn' } else { 'watch' }
    $since = if ($hot.Count) { [string]$hot[0].hour } else { [string]$hotDays[0].day }
    $sum = "Bộ nhớ cam kết vượt 90% trong $($hot.Count) giờ của 72 giờ gần nhất ($($hotDays.Count) trong 7 ngày gần nhất có ngày vượt)."
    if ($null -ne $sysFree -and $sysFree -lt 15) { $sum += " Ổ hệ thống chỉ còn $(Format-RgVi $sysFree 1) GB nên Windows khó nới tệp hoán đổi." }
    return @(New-RgFinding 'commit-pressure' 'commit' $sev 0.75 $since $ev $sum $advice ([pscustomobject]@{ ok = $true; need = '3 ngày'; have = "$($hrs.Count) giờ" }))
}

# ---------- Bộ dò 8: build nặng dần ----------

function Find-RgBuildHeavier($Ctx) {
    if (-not $Ctx.taskPeaks -or -not $Ctx.taskPeaks.pairs) { return @() }
    $out = @()
    foreach ($pp in @($Ctx.taskPeaks.pairs.PSObject.Properties)) {
        $s = @($pp.Value.samples | ForEach-Object { $_ }); if ($s.Count -lt 6) { continue }
        $recent = @($s | Select-Object -Last 3 | ForEach-Object { [double]$_.peakGB }); $older = @($s | Select-Object -First ($s.Count - 3) | ForEach-Object { [double]$_.peakGB })
        $mr = Get-RgMedian $recent; $mo = Get-RgMedian $older
        if ($mo -le 0 -or $mr -lt $mo * 1.25 -or ($mr - $mo) -lt 0.5) { continue }
        $name = [string]$pp.Value.project; $task = [string]$pp.Value.task
        $ev = @((New-RgSeriesEv ("Đỉnh RAM mỗi lần $task của $name") 'GB' @($s | ForEach-Object { [pscustomobject]@{ t = [string]$_.ts; v = [double]$_.peakGB } })), (New-RgStatEv 'Trung vị các lần trước' ([math]::Round($mo, 1)) 'GB'), (New-RgStatEv 'Trung vị 3 lần gần nhất' ([math]::Round($mr, 1)) 'GB'))
        $sum = "$task của dự án $name đang cần nhiều RAM hơn trước: 3 lần gần nhất trung vị $(Format-RgVi $mr 1) GB so với $(Format-RgVi $mo 1) GB các lần trước (+$(Format-RgVi (($mr / $mo - 1) * 100) 0)%)."
        $out += New-RgFinding 'build-heavier' (($name + '|' + $task).ToLowerInvariant()) 'watch' 0.7 ([string]$s[$s.Count - 3].ts) $ev $sum @('reduce-build-threads') ([pscustomobject]@{ ok = $true; need = '6 lần chạy'; have = "$($s.Count) lần" })
    }
    return $out
}

# ---------- Bộ dò 9: diệt virus / lập chỉ mục quét lúc build ----------

function Find-RgAvDuringBuild($Ctx) {
    $heavy = @($Ctx.hours | Where-Object { [int]$_.heavyN -gt 0 }); if ($heavy.Count -lt 6) { return @() }
    $scan = @($heavy | Where-Object { @($_.procs | Where-Object { [string]$_.name -match '^(msmpeng|searchindexer)$' -and [double]$_.cpuP50 -ge 10 }).Count -gt 0 })
    $scanDays = @($scan | ForEach-Object { ([string]$_.hour).Substring(0, 10) } | Select-Object -Unique)
    if ($scan.Count -lt 0.5 * $heavy.Count -or $scanDays.Count -lt 3) { return @() }
    $names = @($scan | ForEach-Object { $_.procs } | Where-Object { [string]$_.name -match '^(msmpeng|searchindexer)$' } | ForEach-Object { [string]$_.name } | Select-Object -Unique)
    $perDay = @($heavy | Group-Object { ([string]$_.hour).Substring(0, 10) } | Sort-Object Name | ForEach-Object { $g = $_.Group; [pscustomobject]@{ t = [string]$_.Name; v = @($g | Where-Object { $scan -contains $_ }).Count } })
    $ev = @((New-RgSeriesEv 'Số giờ build/test bị diệt virus/lập chỉ mục chiếm CPU, theo ngày' 'giờ' $perDay), (New-RgStatEv 'Giờ có build/test' $heavy.Count 'giờ'), (New-RgStatEv 'Trong đó giờ mà diệt virus/lập chỉ mục chiếm CPU cao' $scan.Count 'giờ'), (New-RgStatEv 'Số ngày lặp lại' $scanDays.Count 'ngày'))
    $sum = "Trong $($scan.Count)/$($heavy.Count) giờ có build/test, $($names -join ' và ') chiếm CPU cao (từ 10% trở lên) trên $($scanDays.Count) ngày khác nhau."
    return @(New-RgFinding 'av-during-build' 'av-scan' 'watch' 0.65 ([string]$scan[0].hour) $ev $sum @('av-exclusion') ([pscustomobject]@{ ok = $true; need = '6 giờ build, 3 ngày'; have = "$($heavy.Count) giờ, $($scanDays.Count) ngày" }))
}

# ---------- Bộ dò 10: lâu không khởi động lại + phình dần ----------

function Find-RgUptimeGrowth($Ctx) {
    $last = $Ctx.hours | Select-Object -Last 1; if (-not $last -or $null -eq $last.uptimeSec -or [double]$last.uptimeSec -lt 7 * 86400) { return @() }
    $bootDay = ConvertTo-RgHourDate ([string]$last.hour); $bootDay = $bootDay.AddSeconds(-[double]$last.uptimeSec).Date
    $d = @($Ctx.days | Where-Object { $_.ram -and (ConvertTo-RgDayDate ([string]$_.day)) -gt $bootDay }); if ($d.Count -lt 5) { return @() }
    $t0 = ConvertTo-RgDayDate ([string]$d[0].day)
    $fit = Get-RgLinearFit @($d | ForEach-Object { ((ConvertTo-RgDayDate ([string]$_.day)) - $t0).TotalDays }) @($d | ForEach-Object { [double]$_.ram.p10 })
    if ($fit.slope -lt 0.1 -or $fit.r2 -lt 0.6) { return @() }
    $up = [double]$last.uptimeSec / 86400.0
    $ev = @((New-RgSeriesEv 'Nền RAM lúc rảnh từ lần khởi động gần nhất' 'GB' @($d | ForEach-Object { [pscustomobject]@{ t = [string]$_.day; v = [double]$_.ram.p10 } })), (New-RgStatEv 'Máy đã chạy liên tục' ([math]::Round($up, 1)) 'ngày'), (New-RgStatEv 'Tốc độ tăng nền RAM' ([math]::Round($fit.slope, 2)) 'GB/ngày'))
    $sum = "Máy chạy liên tục $(Format-RgVi $up 0) ngày và nền RAM lúc rảnh tăng khoảng $(Format-RgVi $fit.slope 2) GB mỗi ngày kể từ lần khởi động gần nhất."
    return @(New-RgFinding 'uptime-growth' 'uptime' 'watch' ([math]::Min(0.85, 0.4 + 0.5 * $fit.r2)) ([string]$d[0].day) $ev $sum @('restart-machine') ([pscustomobject]@{ ok = $true; need = '5 ngày sau khởi động'; have = "$($d.Count) ngày" }))
}

# ---------- Bộ dò 11: CPU nền cao lúc rảnh (so với nền của chính máy này) ----------

function Find-RgIdleCpu($Ctx, $Baseline = $null) {
    $cut = $Ctx.now.AddDays(-3).ToString('yyyy-MM-dd HH')
    $old = [pscustomobject]@{ hours = @($Ctx.hours | Where-Object { [string]$_.hour -lt $cut }); days = @($Ctx.days) }
    $b = New-RgBaseline $old
    if ($b.learning) { return @() }
    $excess = @()
    foreach ($h in @($Ctx.hours | Where-Object { [string]$_.hour -ge $cut })) {
        if (-not $h.cpu) { continue }
        $cell = Get-RgBaselineCell $b 'cpu' ([string]$h.hour)
        if (-not $cell -or $cell.median -ge 15) { continue }   # chỉ xét giờ máy thường rảnh
        $thr = $cell.median + [math]::Max(10.0, 3 * [double]$cell.mad)
        if ([double]$h.cpu.p50 -gt $thr) { $excess += [pscustomobject]@{ hour = [string]$h.hour; cpu = [double]$h.cpu.p50; base = $cell.median; procs = @($h.procs | Where-Object { [string]$_.workload -notlike 'system|*' } | Sort-Object cpuP50 -Descending | Select-Object -First 2) } }
    }
    $days = @($excess | ForEach-Object { $_.hour.Substring(0, 10) } | Select-Object -Unique)
    if ($days.Count -lt 3 -or $excess.Count -lt 6) { return @() }
    $names = @($excess | ForEach-Object { $_.procs } | ForEach-Object { [string]$_.name } | Group-Object | Sort-Object Count -Descending | Select-Object -First 2 | ForEach-Object { $_.Name })
    $ev = @((New-RgSeriesEv 'CPU các giờ máy thường rảnh nhưng đang bận' '%' @($excess | ForEach-Object { [pscustomobject]@{ t = $_.hour; v = $_.cpu } })), (New-RgStatEv 'CPU nền bình thường của các giờ đó' ([math]::Round((Get-RgMedian @($excess | ForEach-Object { $_.base })), 1)) '%'), (New-RgStatEv 'Số ngày lặp lại' $days.Count 'ngày'))
    $sum = "Trong $($excess.Count) giờ máy thường rảnh của $($days.Count) ngày gần nhất, CPU cao bất thường (trung vị $(Format-RgVi (Get-RgMedian @($excess | ForEach-Object { $_.cpu })) 0)% so với nền $(Format-RgVi (Get-RgMedian @($excess | ForEach-Object { $_.base })) 0)%)."
    if ($names.Count) { $sum += " Tiến trình đứng đầu: $($names -join ', ')." }
    return @(New-RgFinding 'idle-cpu' 'cpu' 'watch' 0.65 $excess[0].hour $ev $sum @('check-idle-cpu') ([pscustomobject]@{ ok = $true; need = '7 ngày nền'; have = "$($b.days) ngày" }))
}

# ---------- Bộ dò 12: lỗi ghi đĩa ----------

function Find-RgIoErrors($Ctx) {
    if (-not $Ctx.io -or [int]$Ctx.io.errors -lt 3) { return @() }
    $op = if ($Ctx.io.last) { [string]$Ctx.io.last.op } else { '' }
    $ev = @((New-RgStatEv 'Số lần Resource Guard không ghi được dữ liệu' ([int]$Ctx.io.errors) 'lần'), (New-RgStatEv 'Thao tác lỗi gần nhất' $op ''))
    return @(New-RgFinding 'io-errors' 'io' 'alert' 0.9 ([string](Get-RgStampLocal $Ctx.now)) $ev "Resource Guard đã không ghi được dữ liệu $([int]$Ctx.io.errors) lần (thao tác gần nhất: $op); ổ đĩa có thể đầy hoặc bị khoá." @('check-disk-health') ([pscustomobject]@{ ok = $true; need = '3 lỗi'; have = "$([int]$Ctx.io.errors) lỗi" }))
}

# ---------- Điều phối: chạy mọi bộ dò, lọc "bình thường với máy tôi", xếp hạng ----------

$script:RgDetectors = @('Find-RgMemoryLeaks', 'Find-RgRamBaselineRise', 'Find-RgWslHolding', 'Find-RgDiskFilling', 'Find-RgRepeatOrphans', 'Find-RgStartupJunk', 'Find-RgCommitPressure', 'Find-RgBuildHeavier', 'Find-RgAvDuringBuild', 'Find-RgUptimeGrowth', 'Find-RgIdleCpu', 'Find-RgIoErrors')

function Get-RgFindings($Ctx = $null, $Now = $null) {
    if (-not $Ctx) { $Ctx = Get-RgSymptomContext $Now }
    $baseline = New-RgBaseline $Ctx
    $all = @()
    foreach ($det in $script:RgDetectors) {
        try { $all += @(& $det $Ctx $baseline) } catch { Write-RgLog 'symptom-detector-error' ([ordered]@{ detector = $det; error = [string]$_.Exception.Message }) }
    }
    $normal = Read-RgNormal; $active = @(); $dismissed = @()
    foreach ($f in $all) {
        # người dùng bảo "bình thường": chỉ ẩn khi mức hiện tại chưa tệ hơn mức lúc bấm; tệ hơn thì hiện lại
        if ($normal.ContainsKey($f.id) -and (Get-RgSeverityRank $f.severity) -le (Get-RgSeverityRank ([string]$normal[$f.id].severity))) { $dismissed += $f.id } else { $active += $f }
    }
    $active = @($active | Sort-Object @{ Expression = { Get-RgSeverityRank $_.severity }; Descending = $true }, @{ Expression = { $_.confidenceScore }; Descending = $true })
    return [pscustomobject][ordered]@{ v = 1; ts = (Get-RgStampLocal $Ctx.now); dataDays = $baseline.days; learning = $baseline.learning; remainingDays = $baseline.remainingDays; findings = $active; dismissed = $dismissed }
}

# Một câu tổng kết cho đầu trang và Trang chủ. Nói máy khoẻ khi máy khoẻ; nói rõ khi đang học.
function Get-RgHealthLine($Res) {
    $n = @($Res.findings).Count
    if ($n -eq 0) {
        if ($Res.learning) { return "Chưa thấy gì bất thường. Đang học máy của bạn: còn $([int]$Res.remainingDays) ngày nữa tôi mới biết thế nào là bình thường." }
        return 'Máy khoẻ. Chưa có điều gì đáng chú ý.'
    }
    $worst = @($Res.findings | ForEach-Object { Get-RgSeverityRank $_.severity } | Measure-Object -Maximum).Maximum
    $w = switch ($worst) { 3 { 'cần xử lý sớm' } 2 { 'nên xem' } default { 'đang theo dõi' } }
    return "Có $n điều đáng chú ý ($w)."
}

function Get-RgFindingsPath { return (Get-RgStatePath 'findings.json') }
function Save-RgFindings($Res) { Write-RgFileAtomic (Get-RgFindingsPath) (ConvertTo-Json -InputObject $Res -Depth 8 -Compress) }
function Read-RgFindings {
    $p = Get-RgFindingsPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (ConvertFrom-Json (Read-RgFileShared $p)) } catch { return $null }
}
