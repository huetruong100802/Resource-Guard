# rg-longterm.ps1 - ghi chép dài hạn cho "bác sĩ của máy" (plan-experience D1). Dot-source từ rg-common.ps1; chỉ định nghĩa hàm.
# Nguyên tắc: tick 15 giây KHÔNG làm thêm gì ở đây. Mọi gộp/tính chạy ở job riêng (rg-rollup.ps1), đọc state\metrics-*.jsonl rồi ghi các kho nhỏ:
#   rollup-hour.jsonl (180 ngày) | rollup-day.jsonl (2 năm) | proc-catalog.json | changes.jsonl (2 năm) | disk-history.jsonl (1 năm)
#   task-spans.jsonl (nhật ký thô, 60 ngày) | task-peaks.json (20 mẫu mỗi cặp dự án+tác vụ)
# Mọi bản ghi có "v" (phiên bản schema). Thời gian lưu theo giờ máy, dạng 'yyyy-MM-dd HH:mm:ss' (cùng dạng với metrics) để so sánh chuỗi được.
# Chỉ lưu metadata: tên tiến trình, tên + phiên bản phần mềm, tên mục tự khởi động; KHÔNG lưu đường dẫn, dòng lệnh hay nội dung file.

$script:RgLtVersion = 1
$script:RgLtKeepHourDays = 180
$script:RgLtKeepDayDays = 730
$script:RgLtKeepChangeDays = 730
$script:RgLtKeepDiskDays = 365
$script:RgLtKeepSpanDays = 60
$script:RgLtProcsPerHour = 20
$script:RgLtPeakSamples = 20

function Read-RgJsonl([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $out = New-Object Collections.ArrayList
    foreach ($ln in ((Read-RgFileShared $Path) -split '\r?\n')) {
        $t = $ln.Trim().TrimStart([char]0xFEFF)
        if (-not $t) { continue }
        try { [void]$out.Add((ConvertFrom-Json $t)) } catch { }   # dòng dang dở (mất điện giữa lúc ghi) bị bỏ qua
    }
    return $out.ToArray()
}

# Thêm một bản ghi vào cuối file .jsonl. Lỗi ghi được đếm (Get-RgIoHealth) rồi ném lại: người gọi phải biết kho không được cập nhật.
function Add-RgJsonl([string]$Path, $Obj) {
    try { Add-Content -LiteralPath $Path -Value (ConvertTo-Json -InputObject $Obj -Depth 8 -Compress) -Encoding UTF8 -ErrorAction Stop }
    catch { Register-RgIoError 'longterm' $Path $_.Exception.Message; throw }
}

# Hạng phần trăm kiểu nearest-rank trên mảng đã sắp xếp tăng dần.
function Get-RgPercentile($Sorted, [double]$P) {
    $a = @($Sorted)
    if ($a.Count -eq 0) { return $null }
    $i = [int][math]::Ceiling($P / 100.0 * $a.Count) - 1
    if ($i -lt 0) { $i = 0 }
    if ($i -ge $a.Count) { $i = $a.Count - 1 }
    return $a[$i]
}

# { min; p10; p50; p90; max } của một dãy số (bỏ giá trị null); $null nếu không có số nào.
function Get-RgStat5($Values, [int]$Digits = 2) {
    $v = @($Values | Where-Object { $null -ne $_ -and "$_" -ne '' } | ForEach-Object { [double]$_ } | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    $r = { param($x) [math]::Round([double]$x, $Digits) }
    return [pscustomobject][ordered]@{ min = (& $r $v[0]); p10 = (& $r (Get-RgPercentile $v 10)); p50 = (& $r (Get-RgPercentile $v 50)); p90 = (& $r (Get-RgPercentile $v 90)); max = (& $r $v[$v.Count - 1]) }
}

# ---------- Rollup giờ ----------

# Gộp các bản ghi metrics của MỘT giờ ($Hour = 'yyyy-MM-dd HH') thành một dòng rollup. Thuần: không đụng đĩa.
function New-RgHourRollup($Records, [string]$Hour) {
    $recs = @($Records)
    $used = @(); $commit = @(); $cpu = @(); $boots = 0; $heavyN = 0; $orphN = 0
    $states = [ordered]@{ Normal = 0; Caution = 0; Restricted = 0; Critical = 0 }
    $drives = @{}; $procs = @{}; $prevUp = $null; $total = $null; $lastUp = $null
    foreach ($r in $recs) {
        if ($null -ne $r.totalRamGB -and $null -ne $r.availRamGB) { $used += ([double]$r.totalRamGB - [double]$r.availRamGB); $total = [double]$r.totalRamGB }
        if ($null -ne $r.commitPct) { $commit += [double]$r.commitPct }
        if ($null -ne $r.cpuPct) { $cpu += [double]$r.cpuPct }
        if ([int]$r.heavy -gt 0) { $heavyN++ }
        if ([int]$r.ledgerOrphans -gt 0) { $orphN++ }
        $st = [string]$r.state; if ($states.Contains($st)) { $states[$st] = [int]$states[$st] + 1 }
        if ($null -ne $r.uptimeSec) {
            $u = [double]$r.uptimeSec
            if ($null -ne $prevUp -and $u + 60 -lt $prevUp) { $boots++ }   # uptime tụt: máy đã khởi động lại giữa hai mẫu
            $prevUp = $u; $lastUp = $u
        }
        foreach ($d in @($r.drives)) {
            if (-not $d) { continue }
            $k = [string]$d.drive
            if (-not $drives.ContainsKey($k)) { $drives[$k] = [ordered]@{ drive = $k; totalGB = [double]$d.totalGB; free = @() } }
            $drives[$k].free += [double]$d.freeGB; $drives[$k].totalGB = [double]$d.totalGB
        }
        foreach ($p in @($r.procTop)) {
            if (-not $p) { continue }
            $k = [string]$p.name
            if (-not $procs.ContainsKey($k)) { $procs[$k] = [ordered]@{ name = $k; workload = ''; n = 0; seen = 0; ram = @(); cpu = @() } }
            $e = $procs[$k]; $e.seen++; $e.ram += [double]$p.ramMB; $e.cpu += [double]$p.cpu
            if ([int]$p.n -gt $e.n) { $e.n = [int]$p.n }
            if ($p.workload) { $e.workload = [string]$p.workload }
        }
    }
    $dr = @($drives.Keys | Sort-Object | ForEach-Object { $e = $drives[$_]; [pscustomobject][ordered]@{ drive = $e.drive; totalGB = [math]::Round($e.totalGB, 1); freeMinGB = [math]::Round(($e.free | Measure-Object -Minimum).Minimum, 2); freeLastGB = [math]::Round($e.free[$e.free.Count - 1], 2) } })
    $pr = @($procs.Values | ForEach-Object {
            $ram = @($_.ram | Sort-Object); $cp = @($_.cpu | Sort-Object)
            [pscustomobject][ordered]@{ name = $_.name; workload = $_.workload; n = $_.n; seen = $_.seen; ramP50 = [math]::Round((Get-RgPercentile $ram 50), 0); ramMax = [math]::Round($ram[$ram.Count - 1], 0); cpuP50 = [math]::Round((Get-RgPercentile $cp 50), 1); cpuMax = [math]::Round($cp[$cp.Count - 1], 1) }
        } | Sort-Object ramMax -Descending | Select-Object -First $script:RgLtProcsPerHour)
    return [pscustomobject][ordered]@{
        v = $script:RgLtVersion; hour = $Hour; n = $recs.Count; totalRamGB = $total
        ram = (Get-RgStat5 $used); commit = (Get-RgStat5 $commit 1); cpu = (Get-RgStat5 $cpu 1)
        drives = $dr; procs = $pr; boots = $boots; heavyN = $heavyN; orphN = $orphN; states = [pscustomobject]$states; uptimeSec = $lastUp
    }
}

# Đọc một file metrics-*.jsonl, gom dòng thô theo giờ KHÔNG cần parse JSON (khoá giờ lấy từ tiền tố {"ts":"yyyy-MM-dd HH). Trả hashtable giờ -> mảng dòng.
function Read-RgMetricLinesByHour([string]$Path) {
    $by = @{}
    foreach ($ln in ((Read-RgFileShared $Path) -split '\r?\n')) {
        $t = $ln.TrimStart([char]0xFEFF)
        if ($t -notmatch '^\{"ts":"(\d{4}-\d\d-\d\d \d\d)') { continue }
        $h = $Matches[1]
        if (-not $by.ContainsKey($h)) { $by[$h] = New-Object Collections.ArrayList }
        [void]$by[$h].Add($t)
    }
    return $by
}

function ConvertFrom-RgJsonLines($Lines) {
    $out = New-Object Collections.ArrayList
    foreach ($l in @($Lines)) { try { [void]$out.Add((ConvertFrom-Json $l)) } catch { } }
    return $out.ToArray()
}

# Rollup mọi giờ đã trọn (< giờ hiện tại) còn thiếu, từ metrics còn trên đĩa. Chạy lại bao nhiêu lần cũng không trùng; máy tắt lúc nào thì giờ đó không có dòng (không bịa).
# Trả { added; hours }.
function Invoke-RgRollupHours($Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $dir = Join-Path (Initialize-RgHome) 'state'
    $outPath = Get-RgStatePath 'rollup-hour.jsonl'
    $have = @{}
    if (Test-Path -LiteralPath $outPath) {
        foreach ($ln in ((Read-RgFileShared $outPath) -split '\r?\n')) { if ($ln -match '"hour":"(\d{4}-\d\d-\d\d \d\d)"') { $have[$Matches[1]] = $true } }
    }
    $cur = ([datetime]$Now).ToString('yyyy-MM-dd HH')
    $added = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter 'metrics-*.jsonl' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $by = Read-RgMetricLinesByHour $f.FullName
        foreach ($h in @($by.Keys | Sort-Object)) {
            if ($have.ContainsKey($h) -or [string]::CompareOrdinal($h, $cur) -ge 0) { continue }
            $roll = New-RgHourRollup @(ConvertFrom-RgJsonLines $by[$h]) $h
            Add-RgJsonl $outPath $roll
            $have[$h] = $true; $added += $h
        }
    }
    return [pscustomobject]@{ added = $added.Count; hours = $added }
}

# ---------- Rollup ngày ----------

# Gộp các rollup giờ của một ngày. $Extra = { sessions; preflight = { allow; warn; defer; deny } }. Thuần.
#   ram.p10 = "nền RAM lúc rảnh" của ngày: hạng 10% của các p10 theo giờ. ram.p50 = trung vị các p50 theo giờ.
function New-RgDayRollup($HourRecs, [string]$Day, $Extra = $null) {
    $hrs = @($HourRecs)
    $pick = { param($sel) @($hrs | ForEach-Object { & $sel $_ }) }
    $sortN = { param($a) @($a | Where-Object { $null -ne $_ } | ForEach-Object { [double]$_ } | Sort-Object) }
    $ramMin = @(& $sortN (& $pick { param($h) $h.ram.min })); $ramP10 = @(& $sortN (& $pick { param($h) $h.ram.p10 })); $ramP50 = @(& $sortN (& $pick { param($h) $h.ram.p50 }))
    $ramP90 = @(& $sortN (& $pick { param($h) $h.ram.p90 })); $ramMax = @(& $sortN (& $pick { param($h) $h.ram.max }))
    $ramBlock = $null
    if ($ramP50.Count -gt 0) {
        $ramBlock = [pscustomobject][ordered]@{ min = [math]::Round($ramMin[0], 2); p10 = [math]::Round((Get-RgPercentile $ramP10 10), 2); p50 = [math]::Round((Get-RgPercentile $ramP50 50), 2); p90 = [math]::Round((Get-RgPercentile $ramP90 90), 2); max = [math]::Round($ramMax[$ramMax.Count - 1], 2) }
    }
    $stat2 = { param($a, $d) $s = @(& $sortN $a); if ($s.Count -eq 0) { $null } else { [pscustomobject][ordered]@{ p50 = [math]::Round((Get-RgPercentile $s 50), $d); max = [math]::Round($s[$s.Count - 1], $d) } } }
    $drives = @{}
    foreach ($h in $hrs) { foreach ($d in @($h.drives)) { $k = [string]$d.drive; if (-not $drives.ContainsKey($k)) { $drives[$k] = [ordered]@{ drive = $k; totalGB = [double]$d.totalGB; mins = @(); last = 0.0 } }; $drives[$k].mins += [double]$d.freeMinGB; $drives[$k].last = [double]$d.freeLastGB; $drives[$k].totalGB = [double]$d.totalGB } }
    $dr = @($drives.Keys | Sort-Object | ForEach-Object { $e = $drives[$_]; [pscustomobject][ordered]@{ drive = $e.drive; totalGB = $e.totalGB; freeMinGB = [math]::Round(($e.mins | Measure-Object -Minimum).Minimum, 2); freeLastGB = [math]::Round($e.last, 2) } })
    $procs = @{}
    foreach ($h in $hrs) { foreach ($p in @($h.procs)) { $k = [string]$p.name; if (-not $procs.ContainsKey($k)) { $procs[$k] = [ordered]@{ name = $k; workload = ''; hours = 0; ram = @(); cpuMax = 0.0; ramMax = 0.0 } }; $e = $procs[$k]; $e.hours++; $e.ram += [double]$p.ramP50; if ([double]$p.ramMax -gt $e.ramMax) { $e.ramMax = [double]$p.ramMax }; if ([double]$p.cpuMax -gt $e.cpuMax) { $e.cpuMax = [double]$p.cpuMax }; if ($p.workload) { $e.workload = [string]$p.workload } } }
    $pr = @($procs.Values | ForEach-Object { $r = @($_.ram | Sort-Object); [pscustomobject][ordered]@{ name = $_.name; workload = $_.workload; hours = $_.hours; ramP50 = [math]::Round((Get-RgPercentile $r 50), 0); ramMax = $_.ramMax; cpuMax = $_.cpuMax } } | Sort-Object ramMax -Descending | Select-Object -First $script:RgLtProcsPerHour)
    $sum = { param($sel) $t = 0; foreach ($h in $hrs) { $t += [int](& $sel $h) }; $t }
    $sessions = 0; $pf = [pscustomobject][ordered]@{ allow = 0; warn = 0; defer = 0; deny = 0 }
    if ($Extra) { $sessions = [int]$Extra.sessions; if ($Extra.preflight) { $pf = $Extra.preflight } }
    $ups = @(& $sortN (& $pick { param($h) $h.uptimeSec })); $upMax = $null; if ($ups.Count -gt 0) { $upMax = $ups[$ups.Count - 1] }
    $cmax = @(& $sortN (& $pick { param($h) $h.commit.max })); $commitMax = $null; if ($cmax.Count -gt 0) { $commitMax = $cmax[$cmax.Count - 1] }
    return [pscustomobject][ordered]@{
        v = $script:RgLtVersion; day = $Day; hours = $hrs.Count; n = (& $sum { param($h) $h.n })
        totalRamGB = $(if ($hrs.Count) { $hrs[$hrs.Count - 1].totalRamGB } else { $null })
        ram = $ramBlock; commit = (& $stat2 (& $pick { param($h) $h.commit.p50 }) 1); commitMax = $commitMax
        cpu = (& $stat2 (& $pick { param($h) $h.cpu.p50 }) 1); drives = $dr; procs = $pr
        boots = (& $sum { param($h) $h.boots }); heavyN = (& $sum { param($h) $h.heavyN }); orphN = (& $sum { param($h) $h.orphN }); uptimeSecMax = $upMax
        sessions = $sessions; preflight = $pf
    }
}

# Đếm số phiên agent và kết quả preflight của một ngày từ logs\rg-yyyyMMdd.jsonl (chỉ parse dòng liên quan).
function Get-RgDayLogCounts([string]$Day) {
    $sessions = 0; $pf = [ordered]@{ allow = 0; warn = 0; defer = 0; deny = 0 }
    $p = Join-Path (Initialize-RgHome) ('logs\rg-{0}.jsonl' -f $Day.Replace('-', ''))
    if (Test-Path -LiteralPath $p) {
        foreach ($ln in ((Read-RgFileShared $p) -split '\r?\n')) {
            if ($ln -notmatch '"event":"(lease-acquired|hook|agent-preflight)"') { continue }
            $ev = $Matches[1]
            try { $j = ConvertFrom-Json $ln.TrimStart([char]0xFEFF) } catch { continue }
            if ($ev -eq 'lease-acquired') { $sessions++; continue }
            $dec = ''
            if ($ev -eq 'agent-preflight') { $dec = [string]$j.data.decision }
            elseif ([string]$j.data.action -match '^preflight:[a-z]+=([a-z]+)$') { $dec = $Matches[1] }
            if ($pf.Contains($dec)) { $pf[$dec] = [int]$pf[$dec] + 1 }
        }
    }
    return [pscustomobject]@{ sessions = $sessions; preflight = [pscustomobject]$pf }
}

# Rollup mọi ngày đã trọn (< hôm nay) còn thiếu từ rollup-hour.jsonl. Trả { added; days }.
function Invoke-RgRollupDays($Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $hourPath = Get-RgStatePath 'rollup-hour.jsonl'; $dayPath = Get-RgStatePath 'rollup-day.jsonl'
    if (-not (Test-Path -LiteralPath $hourPath)) { return [pscustomobject]@{ added = 0; days = @() } }
    $have = @{}
    if (Test-Path -LiteralPath $dayPath) { foreach ($ln in ((Read-RgFileShared $dayPath) -split '\r?\n')) { if ($ln -match '"day":"(\d{4}-\d\d-\d\d)"') { $have[$Matches[1]] = $true } } }
    $today = ([datetime]$Now).ToString('yyyy-MM-dd')
    $byDay = @{}
    foreach ($ln in ((Read-RgFileShared $hourPath) -split '\r?\n')) {
        if ($ln -notmatch '"hour":"(\d{4}-\d\d-\d\d) \d\d"') { continue }
        $d = $Matches[1]
        if ($have.ContainsKey($d) -or [string]::CompareOrdinal($d, $today) -ge 0) { continue }
        if (-not $byDay.ContainsKey($d)) { $byDay[$d] = New-Object Collections.ArrayList }
        [void]$byDay[$d].Add($ln.TrimStart([char]0xFEFF))
    }
    $added = @()
    foreach ($d in @($byDay.Keys | Sort-Object)) {
        $hrs = @(ConvertFrom-RgJsonLines $byDay[$d] | Sort-Object { [string]$_.hour })
        Add-RgJsonl $dayPath (New-RgDayRollup $hrs $d (Get-RgDayLogCounts $d))
        $added += $d
    }
    return [pscustomobject]@{ added = $added.Count; days = $added }
}

# ---------- Danh bạ tiến trình ----------

# Theo tên tiến trình: lần đầu/cuối thấy, số ngày có mặt, đỉnh RAM. Chỉ xử lý rollup giờ MỚI hơn watermark nên chạy lại không đếm trùng.
function Update-RgProcCatalog($HourRecs) {
    $path = Get-RgStatePath 'proc-catalog.json'
    $cat = @{}; $mark = ''
    if (Test-Path -LiteralPath $path) {
        try {
            $j = ConvertFrom-Json (Read-RgFileShared $path); $mark = [string]$j.watermark
            foreach ($pp in @($j.procs.PSObject.Properties)) { $v = $pp.Value; $cat[[string]$pp.Name] = [ordered]@{ name = [string]$v.name; workload = [string]$v.workload; firstSeen = [string]$v.firstSeen; lastSeen = [string]$v.lastSeen; days = [int]$v.days; lastDay = [string]$v.lastDay; maxRamMB = [double]$v.maxRamMB } }
        } catch { Write-RgLog 'proc-catalog-error' @{ error = [string]$_.Exception.Message } }
    }
    $touched = 0
    foreach ($h in @($HourRecs | Sort-Object { [string]$_.hour })) {
        $hour = [string]$h.hour
        if ([string]::CompareOrdinal($hour, $mark) -le 0) { continue }
        $day = $hour.Substring(0, 10)
        foreach ($p in @($h.procs)) {
            $k = ([string]$p.name).ToLowerInvariant()
            if (-not $cat.ContainsKey($k)) { $cat[$k] = [ordered]@{ name = [string]$p.name; workload = ''; firstSeen = $hour; lastSeen = $hour; days = 0; lastDay = ''; maxRamMB = 0.0 } }
            $e = $cat[$k]; $e.lastSeen = $hour
            if ($e.lastDay -ne $day) { $e.days++; $e.lastDay = $day }
            if ([double]$p.ramMax -gt $e.maxRamMB) { $e.maxRamMB = [double]$p.ramMax }
            if ($p.workload) { $e.workload = [string]$p.workload }
            $touched++
        }
        $mark = $hour
    }
    $procs = [ordered]@{}; foreach ($k in ($cat.Keys | Sort-Object)) { $procs[$k] = $cat[$k] }
    Write-RgFileAtomic $path (ConvertTo-Json -InputObject ([ordered]@{ v = $script:RgLtVersion; watermark = $mark; procs = $procs }) -Depth 5 -Compress)
    return [pscustomobject]@{ procs = $cat.Count; touched = $touched; watermark = $mark }
}

function Read-RgProcCatalog {
    $path = Get-RgStatePath 'proc-catalog.json'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try { return (ConvertFrom-Json (Read-RgFileShared $path)) } catch { return $null }
}

# ---------- Nhật ký thay đổi hệ thống (D1.3) ----------

function Get-RgStampLocal($Dt = $null) { if ($null -eq $Dt) { $Dt = Get-Date }; return ([datetime]$Dt).ToString('yyyy-MM-dd HH:mm:ss') }

# Phần mềm đã cài: CHỈ tên + phiên bản + ngày cài, đọc khoá Uninstall bằng .NET (HKLM, HKLM\WOW6432Node, HKCU). Bỏ thành phần hệ thống và bản vá.
function Get-RgInstalledSoftware {
    $paths = @(
        @{ hive = 'LocalMachine'; path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' },
        @{ hive = 'LocalMachine'; path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' },
        @{ hive = 'CurrentUser'; path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall' })
    $out = @{}
    foreach ($k in $paths) {
        $base = $null; $sub = $null
        try {
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$k.hive, [Microsoft.Win32.RegistryView]::Default)
            $sub = $base.OpenSubKey($k.path)
            if (-not $sub) { continue }
            foreach ($n in $sub.GetSubKeyNames()) {
                $e = $null
                try {
                    $e = $sub.OpenSubKey($n)
                    if (-not $e) { continue }
                    $name = [string]$e.GetValue('DisplayName', '')
                    if (-not $name -or [int]$e.GetValue('SystemComponent', 0) -eq 1 -or [string]$e.GetValue('ParentKeyName', '')) { continue }
                    if ($name -match '^(Update for|Security Update|Hotfix)') { continue }
                    if (-not $out.ContainsKey($name)) { $out[$name] = [pscustomobject][ordered]@{ name = $name; version = [string]$e.GetValue('DisplayVersion', ''); date = [string]$e.GetValue('InstallDate', '') } }
                } catch { } finally { if ($e) { $e.Dispose() } }
            }
        } catch { } finally { if ($sub) { $sub.Dispose() }; if ($base) { $base.Dispose() } }
    }
    return @($out.Values | Sort-Object name)
}

# Mục tự khởi động: CHỈ tên ("run:<tên>", "folder:<tên file>", "task:<đường dẫn tác vụ>"), không lưu dòng lệnh/đường dẫn file.
function Get-RgStartupItems {
    $items = New-Object Collections.ArrayList
    $runKeys = @(
        @{ hive = 'LocalMachine'; path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Run' },
        @{ hive = 'LocalMachine'; path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' },
        @{ hive = 'CurrentUser'; path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Run' })
    foreach ($k in $runKeys) {
        $base = $null; $sub = $null
        try {
            $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$k.hive, [Microsoft.Win32.RegistryView]::Default)
            $sub = $base.OpenSubKey($k.path)
            if ($sub) { foreach ($n in $sub.GetValueNames()) { if ($n) { [void]$items.Add("run:$n") } } }
        } catch { } finally { if ($sub) { $sub.Dispose() }; if ($base) { $base.Dispose() } }
    }
    foreach ($sf in @('Startup', 'CommonStartup')) {
        try {
            $d = [Environment]::GetFolderPath($sf)
            if ($d -and (Test-Path -LiteralPath $d)) { foreach ($f in @(Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue)) { if ($f.Name -ne 'desktop.ini') { [void]$items.Add("folder:$($f.Name)") } } }
        } catch { }
    }
    try {
        foreach ($t in @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and [string]$_.State -ne 'Disabled' })) {
            $kinds = @($t.Triggers | ForEach-Object { [string]$_.CimClass.CimClassName })
            if ($kinds -contains 'MSFT_TaskLogonTrigger' -or $kinds -contains 'MSFT_TaskBootTrigger') { [void]$items.Add('task:' + $t.TaskPath + $t.TaskName) }
        }
    } catch { }
    return @($items.ToArray() | Sort-Object -Unique)
}

function Get-RgChangeSnapshot($SnapshotProvider = $null) {
    if ($SnapshotProvider) { $s = & $SnapshotProvider; return [pscustomobject]@{ v = $script:RgLtVersion; ts = (Get-RgStampLocal); software = @($s.software); startup = @($s.startup) } }
    return [pscustomobject]@{ v = $script:RgLtVersion; ts = (Get-RgStampLocal); software = @(Get-RgInstalledSoftware); startup = @(Get-RgStartupItems) }
}

# So hai snapshot, trả danh sách sự kiện { ts; kind; name; from; to }. Thuần. $Old = $null (lần đầu) => không có sự kiện, chỉ lập mốc.
function Compare-RgChangeSnapshots($Old, $New, [string]$Ts) {
    $ev = New-Object Collections.ArrayList
    if ($null -eq $Old) { return @() }
    $mk = { param($kind, $name, $from, $to) [pscustomobject][ordered]@{ v = $script:RgLtVersion; ts = $Ts; kind = $kind; name = $name; from = $from; to = $to } }
    $o = @{}; foreach ($s in @($Old.software)) { $o[[string]$s.name] = [string]$s.version }
    $n = @{}; foreach ($s in @($New.software)) { $n[[string]$s.name] = [string]$s.version }
    foreach ($k in ($n.Keys | Sort-Object)) {
        if (-not $o.ContainsKey($k)) { [void]$ev.Add((& $mk 'software-installed' $k '' $n[$k])) }
        elseif ($o[$k] -ne $n[$k]) { [void]$ev.Add((& $mk 'software-updated' $k $o[$k] $n[$k])) }
    }
    foreach ($k in ($o.Keys | Sort-Object)) { if (-not $n.ContainsKey($k)) { [void]$ev.Add((& $mk 'software-removed' $k $o[$k] '')) } }
    $os = @{}; foreach ($s in @($Old.startup)) { $os[[string]$s] = $true }
    $ns = @{}; foreach ($s in @($New.startup)) { $ns[[string]$s] = $true }
    foreach ($k in ($ns.Keys | Sort-Object)) { if (-not $os.ContainsKey($k)) { [void]$ev.Add((& $mk 'startup-added' $k '' '')) } }
    foreach ($k in ($os.Keys | Sort-Object)) { if (-not $ns.ContainsKey($k)) { [void]$ev.Add((& $mk 'startup-removed' $k '' '')) } }
    return $ev.ToArray()
}

# Một sự kiện đơn lẻ (vd. Resource Guard đổi chính sách). Không bao giờ làm hỏng hành động đang chạy.
function Add-RgChange([string]$Kind, [string]$Name, [string]$From = '', [string]$To = '') {
    try { Add-RgJsonl (Get-RgStatePath 'changes.jsonl') ([pscustomobject][ordered]@{ v = $script:RgLtVersion; ts = (Get-RgStampLocal); kind = $Kind; name = $Name; from = $From; to = $To }) } catch { }
}

function Get-RgBootTime { try { return [datetime](Get-CimInstance Win32_OperatingSystem).LastBootUpTime } catch { return $null } }

# Quét thay đổi hằng ngày (job). -Force bỏ qua cổng 20 giờ. Trả { ran; events }.
function Invoke-RgChangeScan([switch]$Force, $Now = $null, $SnapshotProvider = $null, $BootTime = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $statePath = Get-RgStatePath 'changes-state.json'
    $snapPath = Get-RgStatePath 'changes-snapshot.json'
    $st = $null
    if (Test-Path -LiteralPath $statePath) { try { $st = ConvertFrom-Json (Read-RgFileShared $statePath) } catch { } }
    if (-not $Force -and $st -and $st.lastScan) {
        $last = [datetime]::MinValue
        if ([datetime]::TryParseExact([string]$st.lastScan, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$last) -and (([datetime]$Now) - $last).TotalHours -lt 20) { return [pscustomobject]@{ ran = $false; events = 0 } }
    }
    $ts = Get-RgStampLocal $Now
    $old = $null
    if (Test-Path -LiteralPath $snapPath) { try { $old = ConvertFrom-Json (Read-RgFileShared $snapPath) } catch { } }
    $new = Get-RgChangeSnapshot $SnapshotProvider
    $new.ts = $ts
    $events = @(Compare-RgChangeSnapshots $old $new $ts)
    if ($null -eq $BootTime) { $BootTime = Get-RgBootTime }
    $bootStr = if ($BootTime) { Get-RgStampLocal $BootTime } else { '' }
    if ($bootStr) {
        $prev = if ($st) { [string]$st.bootTime } else { '' }
        $differs = $true
        if ($prev) { $pb = [datetime]::MinValue; if ([datetime]::TryParseExact($prev, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$pb)) { $differs = [math]::Abs((([datetime]$BootTime) - $pb).TotalSeconds) -gt 120 } }
        if ($differs) { $events += [pscustomobject][ordered]@{ v = $script:RgLtVersion; ts = $bootStr; kind = 'boot'; name = ''; from = ''; to = '' } }
    }
    foreach ($e in $events) { Add-RgJsonl (Get-RgStatePath 'changes.jsonl') $e }
    Write-RgFileAtomic $snapPath (ConvertTo-Json -InputObject $new -Depth 5 -Compress)
    Write-RgFileAtomic $statePath (ConvertTo-Json -InputObject ([ordered]@{ v = $script:RgLtVersion; lastScan = $ts; bootTime = $bootStr }) -Compress)
    return [pscustomobject]@{ ran = $true; events = $events.Count }
}

# ---------- Lịch sử đĩa (D1.4) ----------

# Sau mỗi lượt quét: tổng theo loại (cat) và, khi có, theo dự án. Chỉ tên loại/dự án + số byte; không đường dẫn.
function Add-RgDiskHistory([string]$Kind, [string]$Drive, $ByCat, $ByProject = $null, [long]$UsedBytes = 0, [long]$FreeBytes = 0) {
    try {
        $cat = [ordered]@{}; foreach ($c in @($ByCat)) { if ($c -and $c.cat) { $cat[[string]$c.cat] = [long]$c.bytes } }
        $rec = [ordered]@{ v = $script:RgLtVersion; ts = (Get-RgStampLocal); kind = $Kind; drive = $Drive; usedBytes = $UsedBytes; freeBytes = $FreeBytes; byCat = $cat }
        if ($ByProject) { $pj = [ordered]@{}; foreach ($k in $ByProject.Keys) { $pj[[string]$k] = [long]$ByProject[$k] }; $rec.byProject = $pj }
        Add-RgJsonl (Get-RgStatePath 'disk-history.jsonl') $rec
    } catch { Write-RgLog 'disk-history-error' @{ error = [string]$_.Exception.Message } }
}

# ---------- Đỉnh RAM theo (dự án, tác vụ) (D1.5) ----------

# Gốc dự án: thư mục gần nhất (đi ngược lên, tối đa 8 cấp) có .git, package.json, *.sln hoặc *.csproj. Không có thì trả chính thư mục đó.
function Get-RgProjectRoot([string]$Path) {
    if (-not $Path) { return '' }
    $cur = $Path.TrimEnd('\')
    $isFile = $false; try { $isFile = Test-Path -LiteralPath $cur -PathType Leaf } catch { }
    if ($isFile) { $cur = Split-Path $cur -Parent }
    $start = $cur
    for ($i = 0; $i -lt 8 -and $cur; $i++) {
        try {
            if ((Test-Path -LiteralPath (Join-Path $cur '.git')) -or (Test-Path -LiteralPath (Join-Path $cur 'package.json')) -or @(Get-ChildItem -LiteralPath $cur -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.sln', '.csproj' }).Count -gt 0) { return $cur }
        } catch { }
        $parent = Split-Path $cur -Parent
        if (-not $parent -or $parent -eq $cur) { break }
        $cur = $parent
    }
    return $start
}

# Ghi một "khoảng" tác vụ build/test đã kết thúc (gọi khi gỡ giữ chỗ preflight). Không bao giờ ném lỗi.
function Add-RgTaskSpan([string]$Cwd, [string]$Task, [string]$StartLocal, [string]$EndLocal) {
    try {
        if (-not $Task -or $Task -eq 'subagent' -or -not $StartLocal -or -not $EndLocal) { return }
        Add-RgJsonl (Get-RgStatePath 'task-spans.jsonl') ([pscustomobject][ordered]@{ v = $script:RgLtVersion; ts = $EndLocal; start = $StartLocal; end = $EndLocal; task = $Task; cwd = $Cwd })
    } catch { }
}

# Từ metrics trong [start, end]: đỉnh RAM tăng thêm = max(đã dùng trong khoảng) - đã dùng ở mẫu ngay trước khi bắt đầu (hoặc mẫu đầu). Xấp xỉ, vì còn tiến trình khác.
function Measure-RgSpanPeak([string]$StartLocal, [string]$EndLocal) {
    $dir = Join-Path (Initialize-RgHome) 'state'
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $d0 = [datetime]::ParseExact($StartLocal.Substring(0, 10), 'yyyy-MM-dd', $inv)
    $d1 = [datetime]::ParseExact($EndLocal.Substring(0, 10), 'yyyy-MM-dd', $inv)
    $before = $null; $peak = $null; $n = 0; $firstIn = $null
    for ($d = $d0; $d -le $d1; $d = $d.AddDays(1)) {
        $f = Join-Path $dir ('metrics-{0}.jsonl' -f $d.ToString('yyyyMMdd'))
        if (-not (Test-Path -LiteralPath $f)) { continue }
        foreach ($raw in ((Read-RgFileShared $f) -split '\r?\n')) {
            $ln = $raw.TrimStart([char]0xFEFF)
            if ($ln -notmatch '^\{"ts":"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)"') { continue }
            $t = $Matches[1]
            if ([string]::CompareOrdinal($t, $EndLocal) -gt 0) { break }
            if ($ln -notmatch '"availRamGB":([0-9.]+),"totalRamGB":([0-9.]+)') { continue }
            $used = [double]::Parse($Matches[2], $inv) - [double]::Parse($Matches[1], $inv)
            if ([string]::CompareOrdinal($t, $StartLocal) -lt 0) { $before = $used; continue }
            $n++; if ($null -eq $firstIn) { $firstIn = $used }
            if ($null -eq $peak -or $used -gt $peak) { $peak = $used }
        }
    }
    if ($n -eq 0) { return $null }
    $base = if ($null -ne $before) { $before } else { $firstIn }
    return [pscustomobject]@{ peakGB = [math]::Round([math]::Max(0.0, $peak - $base), 2); samples = $n }
}

# Xử lý các khoảng mới trong task-spans.jsonl thành task-peaks.json (tối đa 20 mẫu mỗi cặp). Khoảng ngắn hơn 1 phút hoặc không có số đo bị bỏ.
function Update-RgTaskPeaks {
    $spanPath = Get-RgStatePath 'task-spans.jsonl'; $peakPath = Get-RgStatePath 'task-peaks.json'
    $store = [ordered]@{ v = $script:RgLtVersion; processedUntil = ''; pairs = [ordered]@{} }
    if (Test-Path -LiteralPath $peakPath) {
        try {
            $j = ConvertFrom-Json (Read-RgFileShared $peakPath); $store.processedUntil = [string]$j.processedUntil
            foreach ($pp in @($j.pairs.PSObject.Properties)) { $store.pairs[[string]$pp.Name] = [ordered]@{ project = [string]$pp.Value.project; task = [string]$pp.Value.task; samples = @($pp.Value.samples | ForEach-Object { $_ }) } }
        } catch { Write-RgLog 'task-peaks-error' @{ error = [string]$_.Exception.Message } }
    }
    $added = 0; $mark = $store.processedUntil
    foreach ($s in @(Read-RgJsonl $spanPath | Sort-Object { [string]$_.end })) {
        $end = [string]$s.end
        if ([string]::CompareOrdinal($end, $store.processedUntil) -le 0) { continue }
        if ([string]::CompareOrdinal($end, $mark) -gt 0) { $mark = $end }
        try { if (([datetime]$end - [datetime]$s.start).TotalSeconds -lt 60) { continue } } catch { continue }
        $m = Measure-RgSpanPeak ([string]$s.start) $end
        if (-not $m) { continue }
        $root = Get-RgProjectRoot ([string]$s.cwd)
        $name = if ($root) { Split-Path $root -Leaf } else { '' }
        $key = ($name + '|' + [string]$s.task).ToLowerInvariant()
        if (-not $store.pairs.Contains($key)) { $store.pairs[$key] = [ordered]@{ project = $name; task = [string]$s.task; samples = @() } }
        $e = $store.pairs[$key]
        $e.samples = @(@($e.samples) + [pscustomobject][ordered]@{ ts = $end; peakGB = $m.peakGB; durSec = [int](([datetime]$end - [datetime]$s.start).TotalSeconds) } | Select-Object -Last $script:RgLtPeakSamples)
        $added++
    }
    $store.processedUntil = $mark
    Write-RgFileAtomic $peakPath (ConvertTo-Json -InputObject $store -Depth 6 -Compress)
    return [pscustomobject]@{ added = $added; pairs = $store.pairs.Count }
}

function Read-RgTaskPeaks {
    $p = Get-RgStatePath 'task-peaks.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (ConvertFrom-Json (Read-RgFileShared $p)) } catch { return $null }
}

# Ước tính RAM một tác vụ build/test (E2.1). Có >= 3 mẫu đỉnh RAM của CHÍNH dự án này (task-peaks.json) thì dùng max(trung vị, 80% đỉnh cao nhất);
# chưa đủ mẫu / không rõ dự án / tác vụ khác thì dùng estimateGB trong config như cũ. 'why' là câu có nguồn để agent và người dùng đọc.
# Không bao giờ ném lỗi: lỗi nào cũng rơi về config.
function Get-RgTaskEstimate([string]$Task, [string]$Cwd, $Cfg, $AvailGB = $null) {
    $est = 0.0; if ($Cfg.estimateGB.PSObject.Properties[$Task]) { $est = [double]$Cfg.estimateGB.$Task }
    $r = [ordered]@{ estimateGB = $est; source = 'config'; samples = 0; project = ''; lastPeakGB = $null; maxPeakGB = $null; why = '' }
    if (-not $Cwd -or @('build', 'test') -notcontains $Task) { return [pscustomobject]$r }
    try {
        $root = Get-RgProjectRoot $Cwd; if (-not $root) { return [pscustomobject]$r }
        $name = Split-Path $root -Leaf; if (-not $name) { return [pscustomobject]$r }
        $store = Read-RgTaskPeaks; if (-not $store -or -not $store.pairs) { return [pscustomobject]$r }
        $pp = $store.pairs.PSObject.Properties[($name + '|' + $Task).ToLowerInvariant()]; if (-not $pp) { return [pscustomobject]$r }
        $v = @($pp.Value.samples | ForEach-Object { $_ } | ForEach-Object { [double]$_.peakGB })
        if ($v.Count -lt 3) { return [pscustomobject]$r }
        $med = Get-RgMedian $v; $max = [double]($v | Measure-Object -Maximum).Maximum
        $e = [math]::Round([math]::Max($med, 0.8 * $max), 1)
        if ($e -le 0) { return [pscustomobject]$r }
        $last = [double]$v[-1]
        $verb = if ($Task -eq 'test') { 'chạy test' } else { 'build' }
        $why = "Lần trước $verb $name lên $(Format-RgVi $last 1) GB (đỉnh $(Format-RgVi $max 1) GB trong $($v.Count) lần gần nhất), ước tính cần $(Format-RgVi $e 1) GB"
        if ($null -ne $AvailGB) { $why += "; máy đang còn $(Format-RgVi ([double]$AvailGB) 1) GB" }
        $r.estimateGB = $e; $r.source = 'history'; $r.samples = $v.Count; $r.project = $name; $r.lastPeakGB = [math]::Round($last, 2); $r.maxPeakGB = [math]::Round($max, 2); $r.why = $why + '.'
    } catch { }
    return [pscustomobject]$r
}

# ---------- Dọn theo hạn giữ (D1.6) ----------

# Cắt dòng cũ hơn $Days ngày của một file .jsonl theo khoá thời gian ($KeyName: "hour" | "day" | "ts"; so 10 ký tự đầu yyyy-MM-dd). Trả số dòng đã bỏ.
function Invoke-RgJsonlRetention([string]$Path, [string]$KeyName, [int]$Days, $Now = $null) {
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    if ($null -eq $Now) { $Now = Get-Date }
    $cut = ([datetime]$Now).AddDays(-$Days).ToString('yyyy-MM-dd')
    $lines = @((Read-RgFileShared $Path) -split '\r?\n' | Where-Object { $_.Trim() })
    $rx = '"' + $KeyName + '":"(\d{4}-\d\d-\d\d)'
    $keep = @($lines | Where-Object { $_ -match $rx -and [string]::CompareOrdinal($Matches[1], $cut) -ge 0 })
    $dropped = $lines.Count - $keep.Count
    if ($dropped -gt 0) { Write-RgFileAtomic $Path (($keep -join [Environment]::NewLine) + [Environment]::NewLine) }
    return $dropped
}

function Invoke-RgLongtermRetention($Now = $null) {
    $r = [ordered]@{}
    $r.hour = Invoke-RgJsonlRetention (Get-RgStatePath 'rollup-hour.jsonl') 'hour' $script:RgLtKeepHourDays $Now
    $r.day = Invoke-RgJsonlRetention (Get-RgStatePath 'rollup-day.jsonl') 'day' $script:RgLtKeepDayDays $Now
    $r.changes = Invoke-RgJsonlRetention (Get-RgStatePath 'changes.jsonl') 'ts' $script:RgLtKeepChangeDays $Now
    $r.disk = Invoke-RgJsonlRetention (Get-RgStatePath 'disk-history.jsonl') 'ts' $script:RgLtKeepDiskDays $Now
    $r.spans = Invoke-RgJsonlRetention (Get-RgStatePath 'task-spans.jsonl') 'ts' $script:RgLtKeepSpanDays $Now
    return [pscustomobject]$r
}

# Các rollup giờ gần nhất (mới nhất cuối), đọc từ đuôi file để khỏi parse cả kho.
function Read-RgRecentHourRollups([int]$Max = 400) {
    $p = Get-RgStatePath 'rollup-hour.jsonl'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $lines = @((Read-RgFileShared $p) -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -Last $Max)
    return @(ConvertFrom-RgJsonLines ($lines | ForEach-Object { $_.TrimStart([char]0xFEFF) }))
}

# Một lượt đầy đủ (job rg-rollup.ps1 gọi). Mỗi bước độc lập: một bước lỗi không chặn các bước sau.
function Invoke-RgLongtermRun($Now = $null, [switch]$Force) {
    if ($null -eq $Now) { $Now = Get-Date }
    $res = [ordered]@{}
    $steps = [ordered]@{
        hours = { Invoke-RgRollupHours $Now }
        days = { Invoke-RgRollupDays $Now }
        catalog = { Update-RgProcCatalog @(Read-RgRecentHourRollups 400) }
        changes = { Invoke-RgChangeScan -Force:$Force -Now $Now }
        peaks = { Update-RgTaskPeaks }
        retention = { Invoke-RgLongtermRetention $Now }
    }
    foreach ($k in @($steps.Keys)) {
        try { $res[$k] = & $steps[$k] } catch { $res[$k] = [pscustomobject]@{ error = [string]$_.Exception.Message }; Write-RgLog 'longterm-step-error' @{ step = $k; error = [string]$_.Exception.Message } }
    }
    return [pscustomobject]$res
}

# ---------- Dự án (E1) ----------

# Dự án của một thư mục artifact (node_modules, bin/obj, dist...): gốc dự án quanh thư mục cha. { name; root } hoặc $null.
function Get-RgProjectInfo([string]$Path) {
    if (-not $Path) { return $null }
    $parent = Split-Path $Path -Parent
    if (-not $parent) { return $null }
    $root = Get-RgProjectRoot $parent
    if (-not $root) { return $null }
    $name = Split-Path $root -Leaf
    if (-not $name) { $name = $root }
    return [ordered]@{ name = $name; root = $root }
}

# Tổng theo dự án từ danh sách ứng viên ĐÃ ĐƯỢC ÁNH XẠ (mỗi mục có kind, sizeBytes, action, protected, needsAdmin, project, newestWriteUtc).
# reclaimableBytes chỉ tính mục xoá được và không bị bảo vệ. $Leases: kết quả Get-RgLeases (phiên agent đang mở có cwd nằm trong dự án).
function Get-RgProjectSummaries($Items, $Leases = @()) {
    $by = @{}
    foreach ($it in @($Items)) {
        if (-not $it.project -or -not $it.project.root) { continue }
        $root = [string]$it.project.root; $k = $root.ToLowerInvariant()
        if (-not $by.ContainsKey($k)) { $by[$k] = [ordered]@{ name = [string]$it.project.name; root = $root; reclaimableBytes = 0L; protectedBytes = 0L; itemCount = 0; kinds = @{}; newestWriteUtc = '' } }
        $e = $by[$k]; $e.itemCount++
        $sz = [long]$it.sizeBytes
        if ([bool]$it.protected) { $e.protectedBytes += $sz }
        elseif ([string]$it.action -eq 'delete' -and -not [bool]$it.needsAdmin) { $e.reclaimableBytes += $sz }
        $kind = [string]$it.kind; if (-not $e.kinds.ContainsKey($kind)) { $e.kinds[$kind] = 0L }; $e.kinds[$kind] += $sz
        if ([string]$it.newestWriteUtc -gt $e.newestWriteUtc) { $e.newestWriteUtc = [string]$it.newestWriteUtc }
    }
    $out = @()
    foreach ($e in $by.Values) {
        $last = $null
        try { $last = (Get-Item -LiteralPath $e.root -Force -ErrorAction Stop).LastWriteTimeUtc.ToString('o') } catch { }
        $pre = $e.root.TrimEnd('\') + '\'
        $active = @($Leases | Where-Object { $_.cwd -and (([string]$_.cwd).TrimEnd('\') + '\').StartsWith($pre, [StringComparison]::OrdinalIgnoreCase) })
        $kinds = @($e.kinds.Keys | Sort-Object { $e.kinds[$_] } -Descending | ForEach-Object { [ordered]@{ kind = $_; bytes = [long]$e.kinds[$_] } })
        $out += [pscustomobject][ordered]@{ name = $e.name; root = $e.root; reclaimableBytes = [long]$e.reclaimableBytes; protectedBytes = [long]$e.protectedBytes; itemCount = $e.itemCount
            kinds = $kinds; lastModifiedUtc = $last; agentActive = ($active.Count -gt 0); agents = @($active | ForEach-Object { [string]$_.agent } | Select-Object -Unique) }
    }
    return @($out | Sort-Object reclaimableBytes -Descending)
}

# ---------- Tín hiệu "máy này chạy AI agent" (E1.4) ----------

# Thẻ cầu nối agent chỉ hiện khi có ít nhất một tín hiệu. $Live = nội dung state\live.json (procTop, availRamGB, totalRamGB); $ArtifactBytes = tổng node_modules/bin/obj tìm thấy.
# $Exists = scriptblock { param($path) } để test; mặc định Test-Path. Chỉ trả id + câu chữ chung, KHÔNG có đường dẫn.
function Get-RgAgentSignals($Live = $null, [long]$ArtifactBytes = 0, $Exists = $null) {
    if (-not $Exists) { $Exists = { param($p) Test-Path -LiteralPath $p } }
    $sig = New-Object Collections.ArrayList
    $add = { param($id, $text) [void]$sig.Add([pscustomobject][ordered]@{ id = $id; text = $text }) }
    $up = [string]$env:USERPROFILE; $ad = [string]$env:APPDATA
    if ($up -and (& $Exists (Join-Path $up '.claude\projects'))) { & $add 'claude-traces' 'Có dấu vết Claude Code đã chạy trên máy này.' }
    if ($ad -and (& $Exists (Join-Path $ad 'Cursor'))) { & $add 'cursor-traces' 'Có dấu vết Cursor trên máy này.' }
    if ($up -and (& $Exists (Join-Path $up '.codex'))) { & $add 'codex-traces' 'Có dấu vết Codex CLI trên máy này.' }
    if ($up -and (& $Exists (Join-Path $up '.gemini'))) { & $add 'gemini-traces' 'Có dấu vết Gemini CLI trên máy này.' }
    $pt = @(); if ($Live -and $Live.procTop) { $pt = @($Live.procTop) }
    if (@($pt | Where-Object { [string]$_.workload -like 'agent|*' }).Count -gt 0) { & $add 'agent-running' 'Đang có tiến trình của một AI agent chạy.' }
    if (@($pt | Where-Object { [string]$_.name -match '^vmmem' }).Count -gt 0) { & $add 'wsl-running' 'WSL/Docker đang chạy và giữ RAM.' }
    if ($Live -and [double]$Live.totalRamGB -gt 0 -and [double]$Live.availRamGB -lt 0.3 * [double]$Live.totalRamGB) { & $add 'ram-tight' 'RAM đang bị hạn chế (còn dưới 30%).' }
    if ($ArtifactBytes -ge 2GB) { & $add 'big-artifacts' ('Các thư mục build (node_modules, bin, obj) đang chiếm {0:n1} GB.' -f ($ArtifactBytes / 1GB)) }
    return [pscustomobject][ordered]@{ show = ($sig.Count -gt 0); signals = $sig.ToArray() }
}
