# Test nghiệm thu cho plan-experience (ghi chép dài hạn D1, bộ dò D2, chẩn đoán D3, ...). Chạy riêng: powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Acceptance-Long.ps1
# Tests\Acceptance.ps1 cũng gọi file này ở cuối. Mọi thứ nằm trong thư mục tạm riêng (AGENT_RESOURCE_HOME + dữ liệu metrics giả); không đụng dữ liệu thật.
$ErrorActionPreference = 'Stop'
try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = [Diagnostics.ProcessPriorityClass]::Normal } catch { }
$root = Split-Path $PSScriptRoot -Parent
$sandbox = Join-Path ([IO.Path]::GetTempPath()) ("rg-long-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$home_ = Join-Path $sandbox 'home'; $work = Join-Path $sandbox 'work'
foreach ($d in $home_, $work) { [void](New-Item -ItemType Directory -Force -Path $d) }
$env:AGENT_RESOURCE_HOME = $home_

$script:pass = 0; $script:fail = 0
function Assert($Cond, [string]$Name) {
    if ([bool]$Cond) { $script:pass++; Write-Host "  PASS  $Name" } else { $script:fail++; Write-Host "  FAIL  $Name" -ForegroundColor Red }
}
$cfg = Get-Content (Join-Path $root 'config.default.json') -Raw -Encoding UTF8 | ConvertFrom-Json
Set-Content (Join-Path $home_ 'config.json') (ConvertTo-Json $cfg -Depth 8) -Encoding UTF8
. (Join-Path $root 'scripts\rg-common.ps1')
. (Join-Path $root 'scripts\rg-policy.ps1')
$state = Join-Path (Initialize-RgHome) 'state'

# Bản ghi metrics giả đúng schema thật (rg-watcher.ps1 Invoke-RgWatchTick).
function New-MetricRec([datetime]$T, [double]$Avail, [double]$Up, $Procs, [double]$Free = 100) {
    [pscustomobject]@{ ts = $T.ToString('yyyy-MM-dd HH:mm:ss'); state = 'Normal'; rawState = 'Normal'; availRamGB = $Avail; totalRamGB = 16.0; commitPct = 40; cpuPct = 10; diskDrive = 'C'; diskFreeGB = $Free
        drives = @([pscustomobject]@{ drive = 'C'; label = 'OS'; freeGB = $Free; totalGB = 200; state = 'Normal'; isSystem = $true }); heavy = 0; ledgerOrphans = 0; top = @(); cores = @(); topCpu = @(); procCount = 200; uptimeSec = $Up; procTop = @($Procs) }
}
function Write-Metrics([datetime]$From, [datetime]$To, [int]$StepMin, [scriptblock]$Make) {
    $by = @{}
    for ($t = $From; $t -lt $To; $t = $t.AddMinutes($StepMin)) {
        $r = & $Make $t
        $k = $t.ToString('yyyyMMdd'); if (-not $by.ContainsKey($k)) { $by[$k] = New-Object Collections.ArrayList }
        [void]$by[$k].Add((ConvertTo-Json -InputObject $r -Depth 4 -Compress))
    }
    foreach ($k in $by.Keys) { Add-Content -LiteralPath (Join-Path $state "metrics-$k.jsonl") -Value @($by[$k]) -Encoding UTF8 }
}

try {
    $today = (Get-Date).Date
    $d3 = $today.AddDays(-3); $d2 = $today.AddDays(-2); $d1 = $today.AddDays(-1)
    $bootAt = $d2.AddHours(14).AddMinutes(30)
    $mk = {
        param($t)
        $avail = if ($t.Hour -lt 12) { 10.0 } else { 8.0 }
        $up = if ($t -ge $bootAt) { ($t - $bootAt).TotalSeconds + 60 } else { ($t - $d3).TotalSeconds + 5000 }
        $procs = @([pscustomobject]@{ name = 'node'; n = 3; cpu = 2.5; ramMB = (800 + $t.Hour * 10); workload = 'dev|app' })
        if ($t -ge $d1.AddHours(5)) { $procs += [pscustomobject]@{ name = 'newproc'; n = 1; cpu = 0; ramMB = 300; workload = 'unknown|newproc' } }
        New-MetricRec $t $avail $up $procs
    }
    Write-Metrics $d3 $today.AddHours((Get-Date).Hour + 1) 10 $mk   # 3 ngày trọn + hôm nay tới hết giờ hiện tại (giờ hiện tại phải KHÔNG được rollup)
    [IO.File]::AppendAllText((Join-Path $state ('metrics-{0}.jsonl' -f $d3.ToString('yyyyMMdd'))), '{"ts":"' + $d3.ToString('yyyy-MM-dd') + ' 23:59:59","state":"Nor')   # dòng hỏng (mất điện giữa lúc ghi)

    # =====================================================================
    Write-Host "`n[D1.2] Thống kê và rollup giờ"
    $s5 = Get-RgStat5 (1..10)
    Assert ($s5.min -eq 1 -and $s5.p10 -eq 1 -and $s5.p50 -eq 5 -and $s5.p90 -eq 9 -and $s5.max -eq 10) 'Get-RgStat5: min/p10/p50/p90/max nearest-rank trên 1..10'
    Assert ($null -eq (Get-RgStat5 @())) 'Get-RgStat5: không có số thì trả $null (không bịa)'
    $lines = @((Get-Content (Join-Path $state ('metrics-{0}.jsonl' -f $d3.ToString('yyyyMMdd'))) -Encoding UTF8) | Where-Object { $_ -match '^\W*\{"ts":"[^"]+ 05:' })
    $h5 = New-RgHourRollup @(ConvertFrom-RgJsonLines ($lines | ForEach-Object { $_.TrimStart([char]0xFEFF) })) ($d3.ToString('yyyy-MM-dd') + ' 05')
    Assert ($h5.v -eq 1 -and $h5.n -eq 6 -and $h5.ram.p50 -eq 6 -and $h5.ram.min -eq 6 -and $h5.ram.max -eq 6 -and $h5.totalRamGB -eq 16) 'giờ 05: 6 mẫu, RAM dùng = 16 - 10 = 6 GB, có phiên bản schema'
    Assert (@($h5.procs).Count -eq 1 -and $h5.procs[0].name -eq 'node' -and $h5.procs[0].seen -eq 6 -and $h5.procs[0].ramMax -eq 850 -and $h5.procs[0].workload -eq 'dev|app') 'giờ 05: nhóm tiến trình node có seen/ramMax/workload'
    Assert ($h5.drives[0].drive -eq 'C' -and $h5.drives[0].freeMinGB -eq 100 -and $h5.boots -eq 0) 'giờ 05: ổ C và không có lần khởi động lại'
    $rh = Invoke-RgRollupHours (Get-Date)
    $hourFile = Join-Path $state 'rollup-hour.jsonl'
    $hourRecs = @(Read-RgJsonl $hourFile)
    $curHour = (Get-Date).ToString('yyyy-MM-dd HH')
    $expect = 72 + (Get-Date).Hour   # 3 ngày + các giờ trọn của hôm nay (0 .. giờ hiện tại - 1)
    Assert ($rh.added -eq $expect -and $hourRecs.Count -eq $expect) "rollup giờ: $expect giờ trọn được gộp (đã bỏ dòng hỏng)"
    Assert (@($hourRecs | Where-Object { $_.hour -eq $curHour }).Count -eq 0) 'giờ hiện tại (chưa trọn) KHÔNG được rollup'
    $rh2 = Invoke-RgRollupHours (Get-Date)
    Assert ($rh2.added -eq 0 -and @(Read-RgJsonl $hourFile).Count -eq $expect) 'chạy lại không trùng dòng (idempotent)'
    $bootHour = @($hourRecs | Where-Object { $_.hour -eq ($d2.ToString('yyyy-MM-dd') + ' 14') })[0]
    Assert ($bootHour.boots -eq 1) 'giờ có khởi động lại: boots = 1 (uptime tụt giữa hai mẫu)'
    $gapDay = $d3.AddDays(-1)
    Write-Metrics $gapDay.AddHours(1) $gapDay.AddHours(3) 10 $mk
    Write-Metrics $gapDay.AddHours(5) $gapDay.AddHours(6) 10 $mk
    $rh3 = Invoke-RgRollupHours (Get-Date)
    $gapHours = @(@(Read-RgJsonl $hourFile) | Where-Object { $_.hour -like ($gapDay.ToString('yyyy-MM-dd') + ' *') } | ForEach-Object { $_.hour.Substring(11) })
    Assert ($rh3.added -eq 3 -and ($gapHours -join ',') -eq '01,02,05') 'bù giờ còn thiếu khi máy từng tắt: chỉ có 01, 02, 05; giờ không có số đo không có dòng'

    # =====================================================================
    Write-Host "`n[D1.2] Rollup ngày + đếm phiên/preflight từ log"
    $logDir = Join-Path (Initialize-RgHome) 'logs'
    $lf = Join-Path $logDir ('rg-{0}.jsonl' -f $d2.ToString('yyyyMMdd'))
    $L = @()
    1..2 | ForEach-Object { $L += (ConvertTo-Json ([ordered]@{ ts = 't'; event = 'lease-acquired'; data = [ordered]@{ sessionId = "s$_" } }) -Compress) }
    $L += (ConvertTo-Json ([ordered]@{ ts = 't'; event = 'hook'; data = [ordered]@{ agent = 'claude'; event = 'PreToolUse'; action = 'preflight:build=warn'; block = $false } }) -Compress)
    $L += (ConvertTo-Json ([ordered]@{ ts = 't'; event = 'hook'; data = [ordered]@{ agent = 'claude'; event = 'PreToolUse'; action = 'preflight:test=deny'; block = $true } }) -Compress)
    1..3 | ForEach-Object { $L += (ConvertTo-Json ([ordered]@{ ts = 't'; event = 'agent-preflight'; data = [ordered]@{ agent = 'x'; task = 'build'; decision = 'allow' } }) -Compress) }
    Add-Content -LiteralPath $lf -Value $L -Encoding UTF8
    $cnt = Get-RgDayLogCounts $d2.ToString('yyyy-MM-dd')
    Assert ($cnt.sessions -eq 2 -and $cnt.preflight.warn -eq 1 -and $cnt.preflight.deny -eq 1 -and $cnt.preflight.allow -eq 3 -and $cnt.preflight.defer -eq 0) 'Get-RgDayLogCounts: 2 phiên, preflight allow 3 / warn 1 / deny 1'
    $rd = Invoke-RgRollupDays (Get-Date)
    $dayFile = Join-Path $state 'rollup-day.jsonl'
    $dayRecs = @(Read-RgJsonl $dayFile)
    Assert ($rd.added -eq 4 -and @($dayRecs | Where-Object { $_.day -eq $today.ToString('yyyy-MM-dd') }).Count -eq 0) 'rollup ngày: 4 ngày trọn (gồm ngày có khoảng trống), hôm nay chưa được rollup'
    $r2 = @($dayRecs | Where-Object { $_.day -eq $d2.ToString('yyyy-MM-dd') })[0]
    Assert ($r2.hours -eq 24 -and $r2.n -eq 144 -and $r2.ram.p10 -eq 6 -and $r2.ram.p50 -eq 6 -and $r2.ram.p90 -eq 8 -and $r2.ram.max -eq 8 -and $r2.boots -eq 1) 'ngày d-2: 24 giờ/144 mẫu, nền RAM (p10) 6 GB, p50 6 GB, p90 8 GB, 1 lần khởi động lại'
    Assert ($r2.sessions -eq 2 -and $r2.preflight.warn -eq 1 -and $r2.preflight.deny -eq 1) 'ngày d-2: số phiên agent và preflight lấy từ log'
    Assert (@($r2.procs | Where-Object { $_.name -eq 'node' }).Count -eq 1 -and @($dayRecs | Where-Object { $_.day -eq $gapDay.ToString('yyyy-MM-dd') })[0].hours -eq 3) 'ngày khuyết dữ liệu: ghi đúng số giờ có số đo (3), không bịa'
    Assert ((Invoke-RgRollupDays (Get-Date)).added -eq 0) 'rollup ngày chạy lại không trùng'

    # =====================================================================
    Write-Host "`n[D1.2] Danh bạ tiến trình"
    $cat = Update-RgProcCatalog @(Read-RgJsonl $hourFile)
    $pc = Read-RgProcCatalog
    $node = $pc.procs.node; $np = $pc.procs.newproc
    Assert ($cat.procs -eq 2 -and $node.days -ge 4 -and $node.firstSeen -like ($gapDay.ToString('yyyy-MM-dd') + ' 01') -and $node.maxRamMB -ge 1000) 'catalog: node có mặt nhiều ngày, firstSeen đúng giờ đầu tiên, đỉnh RAM'
    Assert ($np.firstSeen -eq ($d1.ToString('yyyy-MM-dd') + ' 05')) 'catalog: tiến trình mới (newproc) có firstSeen = giờ nó xuất hiện lần đầu'
    $days0 = [int]$pc.procs.node.days
    $cat2 = Update-RgProcCatalog @(Read-RgJsonl $hourFile)
    Assert ((Read-RgProcCatalog).procs.node.days -eq $days0 -and $cat2.touched -eq 0) 'catalog: chạy lại cùng dữ liệu không đếm trùng ngày (watermark)'

    # =====================================================================
    Write-Host "`n[D1.3] Nhật ký thay đổi hệ thống (chỉ đọc, chỉ tên + phiên bản)"
    $s0 = [pscustomobject]@{ software = @([pscustomobject]@{ name = 'Foo'; version = '1.0'; date = '' }, [pscustomobject]@{ name = 'Bar'; version = '2.0'; date = '' }, [pscustomobject]@{ name = 'Gone'; version = '3'; date = '' }); startup = @('run:Foo', 'run:Old') }
    $s1 = [pscustomobject]@{ software = @([pscustomobject]@{ name = 'Foo'; version = '1.1'; date = '' }, [pscustomobject]@{ name = 'Bar'; version = '2.0'; date = '' }, [pscustomobject]@{ name = 'New'; version = '9'; date = '' }); startup = @('run:Foo', 'run:Sync') }
    $ev = @(Compare-RgChangeSnapshots $s0 $s1 '2026-01-01 00:00:00')
    $kinds = @($ev | ForEach-Object { $_.kind + ':' + $_.name }) -join ','
    Assert ($kinds -eq 'software-updated:Foo,software-installed:New,software-removed:Gone,startup-added:run:Sync,startup-removed:run:Old') 'so snapshot: cập nhật Foo, cài New, gỡ Gone, thêm/bỏ mục tự khởi động'
    Assert (@(Compare-RgChangeSnapshots $null $s1 'x').Count -eq 0) 'lần đầu (chưa có snapshot cũ): lập mốc, không có sự kiện giả'
    $provA = { [pscustomobject]@{ software = @($s0.software); startup = @($s0.startup) } }
    $provB = { [pscustomobject]@{ software = @($s1.software); startup = @($s1.startup) } }
    $boot1 = Get-Date '2026-11-01 08:00:00'
    $c1 = Invoke-RgChangeScan -Force -SnapshotProvider $provA -BootTime $boot1
    $chg = Join-Path $state 'changes.jsonl'
    $e1 = @(Read-RgJsonl $chg)
    Assert ($c1.ran -and $e1.Count -eq 1 -and $e1[0].kind -eq 'boot' -and $e1[0].ts -eq '2026-11-01 08:00:00') 'quét lần đầu: chỉ ghi mốc lần khởi động máy (boot)'
    $c2 = Invoke-RgChangeScan -SnapshotProvider $provB -BootTime $boot1
    Assert (-not $c2.ran) 'quét thay đổi chỉ chạy tối đa mỗi 20 giờ (không -Force thì bỏ qua)'
    $c3 = Invoke-RgChangeScan -Force -SnapshotProvider $provB -BootTime $boot1.AddMinutes(1)
    Assert ($c3.ran -and $c3.events -eq 5 -and @(Read-RgJsonl $chg).Count -eq 6) 'quét lại với thay đổi: ghi 5 sự kiện (lệch giờ khởi động dưới 2 phút không tính là boot mới)'
    $boot2 = Get-Date '2026-11-05 09:30:00'
    [void](Invoke-RgChangeScan -Force -SnapshotProvider $provB -BootTime $boot2)
    $bootEvents = @(@(Read-RgJsonl $chg) | Where-Object { $_.kind -eq 'boot' })
    Assert ($bootEvents.Count -eq 2 -and $bootEvents[1].ts -eq '2026-11-05 09:30:00') 'đổi thời điểm khởi động máy => ghi sự kiện boot mới'
    Assert ((Get-Content $chg -Raw -Encoding UTF8) -notmatch '[A-Za-z]:\\\\') 'changes.jsonl không chứa đường dẫn'
    $sw = @(Get-RgInstalledSoftware)
    $okProps = $true; foreach ($x in ($sw | Select-Object -First 50)) { if ((@($x.PSObject.Properties.Name) -join ',') -ne 'name,version,date') { $okProps = $false } }
    Assert ($okProps -and ($sw.Count -eq 0 -or $sw[0].name)) "Get-RgInstalledSoftware: đọc khoá Uninstall thật ($($sw.Count) mục), chỉ có name/version/date"
    $su = @(Get-RgStartupItems)
    Assert (@($su | Where-Object { $_ -notmatch '^(run|folder|task):' }).Count -eq 0) "Get-RgStartupItems: $($su.Count) mục, mọi mục có tiền tố run:/folder:/task: (không lưu dòng lệnh)"
    $pol = Get-RgPolicy; $pol.mode = 'dry-run'; [void](Save-RgPolicy $pol)
    Assert (@(@(Read-RgJsonl $chg) | Where-Object { $_.kind -eq 'policy-changed' }).Count -ge 1) 'đổi chính sách Resource Guard được ghi vào changes.jsonl'

    # =====================================================================
    Write-Host "`n[D1.4] Lịch sử đĩa"
    Add-RgDiskHistory 'breakdown' 'C' @([pscustomobject]@{ cat = 'node_modules'; bytes = 5GB }, [pscustomobject]@{ cat = 'cache'; bytes = 2GB }) $null ([long]100GB) ([long]20GB)
    Add-RgDiskHistory 'candidates' 'C' @() @{ 'shop-admin' = 3GB; 'blog' = 1GB } 0 0
    $dh = @(Read-RgJsonl (Join-Path $state 'disk-history.jsonl'))
    Assert ($dh.Count -eq 2 -and $dh[0].byCat.node_modules -eq 5GB -and $dh[0].usedBytes -eq 100GB -and $dh[1].byProject.'shop-admin' -eq 3GB -and $dh[0].v -eq 1) 'disk-history: tổng theo loại và theo dự án, có phiên bản schema'

    # =====================================================================
    Write-Host "`n[D1.5] Đỉnh RAM theo (dự án, tác vụ)"
    $proj = Join-Path $work 'shop-admin'; $sub = Join-Path $proj 'src\app'
    [void](New-Item -ItemType Directory -Force -Path (Join-Path $proj '.git')); [void](New-Item -ItemType Directory -Force -Path $sub)
    Assert ((Get-RgProjectRoot $sub) -eq $proj -and (Get-RgProjectRoot $proj) -eq $proj) 'Get-RgProjectRoot: đi ngược từ thư mục con lên thư mục có .git'
    $bare = Join-Path $work 'loose'; [void](New-Item -ItemType Directory -Force -Path $bare)
    Assert ((Get-RgProjectRoot $bare) -eq $bare) 'Get-RgProjectRoot: không thấy dấu hiệu dự án thì trả chính thư mục'
    $pk0 = $d3.AddHours(2); $pkS = $pk0.AddMinutes(30); $pkE = $pk0.AddMinutes(50)
    Remove-Item (Join-Path $state ('metrics-{0}.jsonl' -f $d3.ToString('yyyyMMdd'))) -Force
    Write-Metrics $d3 $d3.AddHours(5) 5 { param($t) $a = 10.0; if ($t -ge $pkS -and $t -le $pkE) { $a = 5.5 }; New-MetricRec $t $a 9000 @() }
    $fmt = 'yyyy-MM-dd HH:mm:ss'
    $m = Measure-RgSpanPeak ($pkS.ToString($fmt)) ($pkE.ToString($fmt))
    Assert ($m.peakGB -eq 4.5 -and $m.samples -ge 4) 'Measure-RgSpanPeak: đỉnh tăng thêm = 10.5 - 6 = 4.5 GB so với mẫu ngay trước khi bắt đầu'
    Add-RgTaskSpan $sub 'build' ($pkS.ToString($fmt)) ($pkE.ToString($fmt))
    Add-RgTaskSpan $sub 'build' ($pkS.ToString($fmt)) ($pkS.AddSeconds(20).ToString($fmt))   # quá ngắn: bị bỏ khi tính
    Add-RgTaskSpan $sub 'subagent' ($pkS.ToString($fmt)) ($pkE.ToString($fmt))               # subagent không phải build/test: không ghi
    Assert (@(Read-RgJsonl (Join-Path $state 'task-spans.jsonl')).Count -eq 2) 'Add-RgTaskSpan: subagent không được ghi'
    $tp = Update-RgTaskPeaks
    $pair = (Read-RgTaskPeaks).pairs.'shop-admin|build'
    Assert ($tp.added -eq 1 -and @($pair.samples).Count -eq 1 -and $pair.samples[0].peakGB -eq 4.5 -and $pair.project -eq 'shop-admin' -and $pair.task -eq 'build') 'task-peaks: cặp shop-admin|build có 1 mẫu 4.5 GB (khoảng quá ngắn bị bỏ)'
    Assert ((Update-RgTaskPeaks).added -eq 0 -and @((Read-RgTaskPeaks).pairs.'shop-admin|build'.samples).Count -eq 1) 'task-peaks chạy lại không trùng mẫu'
    for ($i = 1; $i -le 25; $i++) { $s = $d3.AddHours(3).AddMinutes($i); Add-RgTaskSpan $sub 'build' ($s.ToString($fmt)) ($s.AddMinutes(2).ToString($fmt)) }
    Write-Metrics $d3.AddHours(5) $d3.AddHours(6) 5 { param($t) New-MetricRec $t 10.0 9000 @() }
    [void](Update-RgTaskPeaks)
    Assert (@((Read-RgTaskPeaks).pairs.'shop-admin|build'.samples).Count -le 20) 'task-peaks: giữ tối đa 20 mẫu mỗi cặp'
    Remove-Item (Join-Path $state 'task-spans.jsonl') -Force
    $lease = New-RgLease -SessionId 'sess-long' -Agent 'claude' -OwnerPid 0 -Cwd $sub -Source 'test'
    $snapP = { @{ snapshot = [pscustomobject]@{ availRamGB = 20.0; totalRamGB = 32.0; commitPct = 20; diskDrive = 'C'; diskFreeGB = 200.0; drives = @([pscustomobject]@{ drive = 'C'; freeGB = 200.0; totalGB = 500.0; label = ''; isSystem = $true }) }; table = @() } }
    $pf = Invoke-RgPreflight -Task 'build' -SessionId 'sess-long' -Reserve -SnapshotProvider $snapP
    $removed = Remove-RgReservation -SessionId 'sess-long' -Task 'build'
    $spans = @(Read-RgJsonl (Join-Path $state 'task-spans.jsonl'))
    Assert ($pf.reservationId -and $removed -eq 1 -and $spans.Count -eq 1 -and $spans[0].task -eq 'build' -and $spans[0].cwd -eq $sub) 'gỡ giữ chỗ preflight ghi một task-span (task + cwd của lease)'

    # =====================================================================
    Write-Host "`n[D1.6] Hạn giữ, kích thước, job, tick"
    $oldHour = '{"v":1,"hour":"2020-01-01 03","n":1}'; $newHour = '{"v":1,"hour":"' + (Get-Date).AddDays(-2).ToString('yyyy-MM-dd') + ' 03","n":1}'
    $rf = Join-Path $state 'ret-test.jsonl'
    Set-Content $rf @($oldHour, $newHour, 'rác') -Encoding UTF8
    $dropped = Invoke-RgJsonlRetention $rf 'hour' 180
    Assert ($dropped -eq 2 -and @(Read-RgJsonl $rf).Count -eq 1) 'retention: bỏ dòng quá hạn và dòng không đọc được, giữ dòng còn hạn'
    $cntBefore = @(Read-RgJsonl (Join-Path $state 'rollup-hour.jsonl')).Count
    Add-Content (Join-Path $state 'rollup-hour.jsonl') $oldHour -Encoding UTF8
    $rr = Invoke-RgLongtermRetention
    Assert ($rr.hour -ge 1 -and @(Read-RgJsonl (Join-Path $state 'rollup-hour.jsonl')).Count -eq $cntBefore) 'Invoke-RgLongtermRetention: cắt rollup-hour quá 180 ngày, giữ nguyên phần còn hạn'
    $hl = (Get-Content (Join-Path $state 'rollup-hour.jsonl') -Encoding UTF8 | Where-Object { $_ -match 'node' } | Select-Object -First 1).Length
    $dl = (Get-Content (Join-Path $state 'rollup-day.jsonl') -Encoding UTF8 | Select-Object -First 1).Length
    $yearBytes = $hl * 24 * 180 + $dl * 730
    Assert ($yearBytes -lt 50MB) ("kích thước ước tính: dòng giờ $hl B, dòng ngày $dl B => rollup đầy hạn giữ ~{0:n1} MB (< 50 MB)" -f ($yearBytes / 1MB))
    $run = Invoke-RgLongtermRun -Now (Get-Date)
    Assert (@($run.PSObject.Properties | Where-Object { $_.Value.error }).Count -eq 0 -and $run.hours.added -eq 0) 'Invoke-RgLongtermRun: mọi bước chạy không lỗi, chạy lại không thêm gì'
    $jobOut = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts\rg-rollup.ps1') 2>&1 | Out-String
    $js = Get-RgJobState 'rollup.progress.json'
    Assert ($js.status -eq 'done' -and [int]$js.pid -ne $PID) "job rg-rollup.ps1 chạy ở process riêng và báo done ($($js.message))"
    $srv = Get-Content (Join-Path $root 'scripts\rg-server.ps1') -Raw -Encoding UTF8
    Assert ($srv -match "Start-RgJob 'rg-rollup.ps1'" -and $srv -match 'rollup.progress.json') 'server chỉ khởi động job rollup (không tính toán trong tick)'
    $wat = Get-Content (Join-Path $root 'scripts\rg-watcher.ps1') -Raw -Encoding UTF8
    Assert ($wat -notmatch 'Invoke-RgRollup|Update-RgProcCatalog|Invoke-RgChangeScan|Update-RgTaskPeaks') 'rg-watcher.ps1 (tick) không gọi bất kỳ hàm rollup nào'

    # =====================================================================
    Write-Host "`n[E1.1/E1.2] Gom theo dự án"
    $ws2 = Join-Path $sandbox 'ws2'; $tmp2 = Join-Path $sandbox 'tmp2'; $cache2 = Join-Path $sandbox 'cache2'
    foreach ($d in $ws2, $tmp2, $cache2) { [void](New-Item -ItemType Directory -Force -Path $d) }
    function MkBig([string]$P, [int]$Bytes, [int]$AgeDays) { [void](New-Item -ItemType Directory -Force -Path (Split-Path $P -Parent)); [IO.File]::WriteAllBytes($P, (New-Object byte[] $Bytes)); $t = (Get-Date).AddDays(-$AgeDays); (Get-Item $P).LastWriteTime = $t }
    $shop = Join-Path $ws2 'shop'; $api = Join-Path $ws2 'api'; $loose = Join-Path $ws2 'loose'
    Set-Content (Join-Path (New-Item -ItemType Directory -Force -Path $shop) 'package.json') '{}'
    MkBig (Join-Path $shop 'node_modules\pkg\a.bin') 300KB 100
    Set-Content (Join-Path (New-Item -ItemType Directory -Force -Path $api) 'api.csproj') ''
    MkBig (Join-Path $api 'bin\Debug\x.dll') 400KB 100; MkBig (Join-Path $api 'obj\y.obj') 100KB 100
    MkBig (Join-Path $loose 'node_modules\z\z.bin') 50KB 100; Set-Content (Join-Path $loose 'package.json') '{}'
    foreach ($d in $shop, $api, $loose) { Get-ChildItem -LiteralPath $d -Recurse -Force | ForEach-Object { $_.LastWriteTime = (Get-Date).AddDays(-100) }; (Get-Item $d).LastWriteTime = (Get-Date).AddDays(-100) }
    $cfg.cleanup.workspaceRoots = @($ws2); $cfg.cleanup.tempRoot = $tmp2; $cfg.cleanup.minCacheMB = 0
    $cfg.cleanup.cacheDirs = [pscustomobject]@{ 'fake-cache' = $cache2 }; $cfg.cleanup.vhdxGlobs = @()
    $cfg.cleanup.staleRepo = [pscustomobject]@{ minInactiveDays = 36500; minMB = 0 }; $cfg.cleanup.largeItem = [pscustomobject]@{ roots = @(); minMB = 0; minInactiveDays = 60 }
    $cfg.scan.autoRefreshHours = 0
    Set-Content (Join-Path $home_ 'config.json') (ConvertTo-Json $cfg -Depth 8) -Encoding UTF8
    $pi = Get-RgProjectInfo (Join-Path $shop 'node_modules')
    Assert ($pi.name -eq 'shop' -and $pi.root -eq $shop) 'Get-RgProjectInfo: node_modules của shop -> dự án "shop" (gốc có package.json)'
    $cands = @(Get-RgCandidates)
    $ws = @($cands | Where-Object { $_.kind -in 'node_modules', 'dotnet-artifact' })
    $byProj = @{}; foreach ($c in $ws) { $byProj[[string]$c.project.name] = 1 + [int]$byProj[[string]$c.project.name] }
    Assert ($ws.Count -eq 4 -and $byProj['shop'] -eq 1 -and $byProj['api'] -eq 2 -and $byProj['loose'] -eq 1) 'Get-RgCandidates: mỗi artifact workspace có project (shop 1, api 2: bin+obj, loose 1)'
    Assert (@($cands | Where-Object { $_.kind -notin 'node_modules', 'dotnet-artifact' -and $_.project }).Count -eq 0) 'ứng viên không thuộc workspace không có project'
    $mapped = @($ws | ForEach-Object { [pscustomobject]@{ kind = $_.kind; action = $_.action; sizeBytes = $_.sizeBytes; needsAdmin = $_.needsAdmin; newestWriteUtc = $_.newestWriteUtc; project = [pscustomobject]$_.project; protected = $false } })
    [void](New-RgLease -SessionId 'sess-proj' -Agent 'claude' -OwnerPid 0 -Cwd (Join-Path $shop 'src') -Source 'test')
    $sum = @(Get-RgProjectSummaries $mapped @(Get-RgLeases))
    $sShop = @($sum | Where-Object { $_.name -eq 'shop' })[0]; $sApi = @($sum | Where-Object { $_.name -eq 'api' })[0]
    Assert ($sum.Count -eq 3 -and $sum[0].name -eq 'api' -and $sApi.itemCount -eq 2 -and $sApi.reclaimableBytes -ge 250KB) 'Get-RgProjectSummaries: 3 dự án, sắp theo dung lượng dọn được (api đầu), api gộp bin+obj'
    Assert ($sShop.agentActive -and $sShop.agents -contains 'claude' -and -not $sApi.agentActive -and $sShop.lastModifiedUtc) 'dự án có phiên agent đang mở (cwd trong dự án) được đánh dấu agentActive, kèm lần sửa cuối'
    $protMapped = @($mapped | ForEach-Object { $x = $_.PSObject.Copy(); if ($x.project.name -eq 'shop') { $x.protected = $true }; $x })
    $sumP = @(Get-RgProjectSummaries $protMapped @())
    $sShopP = @($sumP | Where-Object { $_.name -eq 'shop' })[0]
    Assert ($sShopP.reclaimableBytes -eq 0 -and $sShopP.protectedBytes -ge 300KB) 'mục bị bảo vệ không tính vào dung lượng dọn được (vùng bảo vệ luôn thắng)'
    # qua HTTP: server thật trong sandbox
    $lsn = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $lsn.Start(); $port = ([Net.IPEndPoint]$lsn.LocalEndpoint).Port; $lsn.Stop()
    $base = "http://127.0.0.1:$port"; $hdr = @{ 'X-RG-Client' = 'ui' }
    $srv = Start-Process (Get-Process -Id $PID).Path -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $root 'scripts\rg-server.ps1') + '"'), '-Port', $port, '-NoOpen', '-NoToast' -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $sandbox 'srv.out') -RedirectStandardError (Join-Path $sandbox 'srv.err')
    function Call([string]$Path) { try { $r = Invoke-WebRequest -UseBasicParsing -Uri "$base$Path" -Headers $hdr -TimeoutSec 20; return [pscustomobject]@{ code = [int]$r.StatusCode; json = (ConvertFrom-Json $r.Content) } } catch { return [pscustomobject]@{ code = 0; json = $null } } }
    function PostJ([string]$Path, $Body) { try { $r = Invoke-WebRequest -UseBasicParsing -Uri "$base$Path" -Method POST -Headers $hdr -Body (ConvertTo-Json $Body -Depth 5) -ContentType 'application/json' -TimeoutSec 30; return [pscustomobject]@{ code = [int]$r.StatusCode; json = (ConvertFrom-Json $r.Content) } } catch { return [pscustomobject]@{ code = 0; json = $null } } }
    try {
        $up = $null; for ($i = 0; $i -lt 80 -and -not ($up -and $up.code -eq 200); $i++) { Start-Sleep -Milliseconds 300; if ($srv.HasExited) { break }; $up = Call '/api/state' }
        Assert ($up -and $up.code -eq 200) 'server sandbox khởi động được'
        [void](PostJ '/api/candidates/scan' @{})
        $cj = $null; for ($i = 0; $i -lt 120; $i++) { Start-Sleep -Milliseconds 500; $cj = Call '/api/candidates'; if ($cj.json -and $cj.json.finishedUtc -and $cj.json.progress.status -ne 'running') { break } }
        $nmItem = @($cj.json.items | Where-Object { $_.kind -eq 'node_modules' -and $_.project.name -eq 'shop' })[0]
        Assert ($nmItem -and $nmItem.project.root -eq $shop -and $nmItem.key -match '^[0-9a-f]{12}$') '/api/candidates: mục node_modules có project { name, root }; key vẫn 12 hex'
        $pj = Call '/api/projects'
        $pShop = @($pj.json.projects | Where-Object { $_.name -eq 'shop' })[0]; $pApi = @($pj.json.projects | Where-Object { $_.name -eq 'api' })[0]
        Assert ($pj.code -eq 200 -and @($pj.json.projects).Count -eq 3 -and $pApi.itemCount -eq 2 -and $pShop.reclaimableBytes -ge 300KB -and $pj.json.finishedUtc) '/api/projects: 3 dự án, tổng dọn được theo dự án, kèm thời điểm quét'
        Assert ((ConvertTo-Json $pj.json -Depth 6) -notmatch 'a\.bin|x\.dll') '/api/projects không lộ tên file bên trong'
        $dhp = @(Read-RgJsonl (Join-Path $state 'disk-history.jsonl') | Where-Object { $_.kind -eq 'candidates' -and $_.byProject.shop })
        Assert ($dhp.Count -ge 1 -and $dhp[-1].byProject.api -ge 250KB) 'lượt quét ứng viên ghi disk-history theo dự án'

    # =====================================================================
    Write-Host "`n[E1.3/E1.4/E1.5] Tín hiệu agent và UI khám máy"
    $none = Get-RgAgentSignals $null 0 { param($p) $false }
    Assert (-not $none.show -and @($none.signals).Count -eq 0) 'không có tín hiệu nào => thẻ cầu nối agent KHÔNG hiện (show = false)'
    $live = [pscustomobject]@{ totalRamGB = 32; availRamGB = 6; procTop = @([pscustomobject]@{ name = 'vmmemWSL'; workload = 'unknown|vmmemwsl' }, [pscustomobject]@{ name = 'claude'; workload = 'agent|Work' }) }
    $sg = Get-RgAgentSignals $live 3GB { param($p) $p -like '*.claude\projects' }
    $ids = @($sg.signals | ForEach-Object { $_.id })
    Assert ($sg.show -and ($ids -join ',') -eq 'claude-traces,agent-running,wsl-running,ram-tight,big-artifacts') 'tín hiệu: dấu vết Claude Code, tiến trình agent, WSL, RAM hạn chế, thư mục build lớn'
    Assert ((ConvertTo-Json $sg -Depth 4) -notmatch '[A-Za-z]:\\\\') 'tín hiệu không chứa đường dẫn'
    Assert ((Get-RgAgentSignals ([pscustomobject]@{ totalRamGB = 32; availRamGB = 24; procTop = @() }) 1GB { param($p) $false }).show -eq $false) 'máy 32 GB còn trống 24 GB và không dấu vết => không hiện thẻ (không tạo khẩn cấp giả)'
    $sj = Call '/api/agent-signals'
    Assert ($sj.code -eq 200 -and $null -ne $sj.json.show -and $null -ne $sj.json.signals) '/api/agent-signals trả show + signals'
    $uiSetup = Get-Content (Join-Path $root 'ui\p-setup.js') -Raw -Encoding UTF8
    Assert ($uiSetup -match '/api/candidates/scan' -and $uiSetup -match '/api/projects' -and $uiSetup -match '/api/agent-signals' -and $uiSetup -match 'sau 7 ngày tôi biết thế nào là bình thường') 'ui/p-setup.js: màn khám máy tự quét, kết quả theo dự án, thẻ agent theo tín hiệu, câu "sau 7 ngày"'
    Assert ($uiSetup -match 'Đang khám máy' -and $uiSetup -notmatch 'Resource Guard làm gì cho bạn') 'hộp thiết lập 3 bước cũ được thay bằng màn khám máy'
    $uiDisk = Get-Content (Join-Path $root 'ui\p-disk.js') -Raw -Encoding UTF8
    Assert ($uiDisk -match "group: 'project'" -and $uiDisk -match 'Theo dự án' -and $uiDisk -match "'Theo loại'") 'trang Ổ đĩa: nhóm theo dự án mặc định, theo loại là lựa chọn'
        $post = PostJ '/api/projects' @{}
        Assert ($post.code -ne 200) '/api/projects chỉ nhận GET'
    }
    finally { if ($srv -and -not $srv.HasExited) { try { & taskkill.exe /PID $srv.Id /T /F 2>&1 | Out-Null } catch { } } }

    # =====================================================================
    Write-Host "`n[D2.1] Bệnh giả (tests\fixtures\Diseases.ps1)"
    . (Join-Path $PSScriptRoot 'fixtures\Diseases.ps1')
    $fxNow = [datetime]'2026-12-01 14:20:00'
    $infoH = New-RgDiseaseFixture -Disease healthy -Now $fxNow
    Assert ($infoH.hours -ge 45 * 24 - 1 -and $infoH.days -ge 45 -and (Test-Path (Join-Path $state 'rollup-hour.jsonl')) -and (Test-Path (Join-Path $state 'rollup-day.jsonl')) -and (Test-Path (Join-Path $state 'changes.jsonl'))) 'fixture: 45 ngày rollup giờ/ngày + changes cho máy khoẻ'
    $h1 = (Get-FileHash (Join-Path $state 'rollup-hour.jsonl')).Hash
    [void](New-RgDiseaseFixture -Disease healthy -Now $fxNow)
    Assert ((Get-FileHash (Join-Path $state 'rollup-hour.jsonl')).Hash -eq $h1) 'fixture tất định: cùng Seed cho đúng cùng một tệp'
    Assert ((Get-Content (Join-Path $state 'rollup-hour.jsonl') -Raw -Encoding UTF8) -notmatch '[A-Za-z]:\\\\') 'fixture không chứa đường dẫn (chỉ metadata)'
    Assert (@($script:RgFixtureDiseases).Count -eq 12 -and $script:RgFixtureDiseases -contains 'healthy') 'fixture có máy khoẻ + 11 bệnh'

    # =====================================================================
    Write-Host "`n[D2.2] Nền bình thường của máy này"
    Assert ((Get-RgMedian @(1, 9, 3)) -eq 3 -and (Get-RgMedian @(1, 2, 3, 4)) -eq 2.5 -and (Get-RgMad @(1, 1, 2, 2, 4, 6, 9)) -eq 1) 'trung vị và MAD đúng (bền với giá trị ngoại lai)'
    $lf = Get-RgLinearFit @(0, 1, 2, 3) @(1, 3, 5, 7)
    Assert ([math]::Abs($lf.slope - 2) -lt 1e-9 -and $lf.r2 -gt 0.999) 'hồi quy tuyến tính: độ dốc và R² đúng'
    $ctxH = Get-RgSymptomContext $fxNow
    $bl = New-RgBaseline $ctxH
    Assert (-not $bl.learning -and $bl.days -ge 35 -and $bl.cells.Count -ge 3 * 168 - 6) "nền theo giờ-trong-tuần: 168 ô x (ram, cpu, commit), đã đủ dữ liệu ($($bl.days) ngày)"
    $cellWork = Get-RgBaselineCell $bl 'cpu' '2026-11-18 14'   # thứ Tư giờ làm việc
    $cellNight = Get-RgBaselineCell $bl 'cpu' '2026-11-18 03'
    Assert ($cellWork.median -gt $cellNight.median + 15 -and $cellWork.n -ge 3) "nền biết giờ làm việc ồn hơn đêm (CPU $([math]::Round($cellWork.median)) so với $([math]::Round($cellNight.median)))"
    [void](New-RgDiseaseFixture -Disease healthy -Now $fxNow -Days 3)
    $resL = Get-RgFindings -Now $fxNow
    Assert ($resL.learning -and $resL.remainingDays -ge 1 -and @($resL.findings).Count -eq 0 -and (Get-RgHealthLine $resL) -match 'Đang học máy của bạn: còn \d+ ngày') 'mới 3 ngày dữ liệu: trạng thái "đang học", nói rõ còn bao nhiêu ngày, không báo bậy'

    # =====================================================================
    Write-Host "`n[D2.3/D2.5] Bộ dò bắt đúng bệnh, im lặng với máy khoẻ"
    [void](New-RgDiseaseFixture -Disease healthy -Now $fxNow)
    $resOk = Get-RgFindings -Now $fxNow
    Assert (@($resOk.findings).Count -eq 0 -and -not $resOk.learning -and (Get-RgHealthLine $resOk) -eq 'Máy khoẻ. Chưa có điều gì đáng chú ý.') 'máy khoẻ 45 ngày: 0 phát hiện, câu tổng kết "Máy khoẻ"'
    $expect = [ordered]@{ 'ram-leak' = 'ram-leak|leaky'; 'ram-baseline-rise' = 'ram-baseline-rise|ram'; 'wsl-holding' = 'wsl-holding|wsl'; 'disk-filling' = 'disk-filling|disk:C'; 'repeat-orphans' = 'repeat-orphans|orphans'; 'startup-junk' = 'startup-junk|run:helperx'; 'commit-pressure' = 'commit-pressure|commit'; 'build-heavier' = 'build-heavier|shop-admin|build'; 'av-during-build' = 'av-during-build|av-scan'; 'uptime-growth' = 'uptime-growth|uptime'; 'idle-cpu' = 'idle-cpu|cpu' }
    $adviceCat = Get-RgAdviceCatalog
    foreach ($dz in $expect.Keys) {
        [void](New-RgDiseaseFixture -Disease $dz -Now $fxNow)
        $rz = Get-RgFindings -Now $fxNow
        $ids = @($rz.findings | ForEach-Object { $_.id })
        $f = @($rz.findings | Where-Object { $_.id -eq $expect[$dz] })[0]
        $extra = @($ids | Where-Object { $_ -ne $expect[$dz] -and -not ($dz -eq 'uptime-growth' -and $_ -eq 'ram-baseline-rise|ram') })
        Assert ($f -and $extra.Count -eq 0) "bệnh '$dz': bắt đúng ($($expect[$dz])) và không phát hiện thừa $(if ($extra.Count) { '[' + ($extra -join ', ') + ']' })"
        $evOk = $f -and @($f.evidence).Count -ge 2 -and @($f.evidence | Where-Object { -not $_.id -or -not $_.kind }).Count -eq 0 -and @($f.evidence | Where-Object { $_.kind -eq 'series' -and @($_.points).Count -ge 3 }).Count -ge 1
        $advOk = $f -and @($f.advice).Count -ge 1 -and @($f.advice | Where-Object { -not $adviceCat.Contains([string]$_) }).Count -eq 0
        Assert ($evOk -and $advOk -and $f.summary -and $f.confidence -match '^(low|medium|high)$' -and $f.dataSufficiency.ok) "bệnh '$dz': có bằng chứng (id + series), lời khuyên nằm trong danh mục, độ tin cậy, đủ dữ liệu"
        if ($dz -eq 'ram-leak') { Assert ($f.summary -match 'MB mỗi giờ' -and $f.evidence[1].value -ge 100 -and $f.evidence[1].value -le 140) 'ram-leak: tốc độ tăng đo được ~120 MB/giờ khớp với bệnh cài sẵn' }
        if ($dz -eq 'disk-filling') { Assert ($f.severity -in 'watch', 'warn', 'alert' -and $f.summary -match 'node_modules' -and $f.summary -match 'đủ dùng khoảng') 'disk-filling: nêu được thủ phạm (node_modules) và còn bao nhiêu ngày' }
        if ($dz -eq 'ram-baseline-rise') { Assert (@($f.evidence | Where-Object { $_.kind -eq 'event' -and $_.name -eq 'BigApp' }).Count -eq 1) 'ram-baseline-rise: gắn được thay đổi hệ thống (BigApp cài cùng ngày) làm bằng chứng' }
        if ($dz -eq 'wsl-holding') { Assert ($f.summary -match 'WSL' -and $f.advice -contains 'wsl-shutdown') 'wsl-holding: lời khuyên là tắt WSL (người dùng tự chạy)' }
    }
    # đã xong chưa: mọi bộ dò đều có bài thử riêng; không bộ dò nào đề xuất xoá/kill
    $symSrc = Get-Content (Join-Path $root 'scripts\rg-symptoms.ps1') -Raw -Encoding UTF8
    Assert ($symSrc -notmatch 'Stop-Process|\.Kill\(|taskkill|Remove-Item|Invoke-RgApply|Invoke-RgAction') 'rg-symptoms.ps1 chỉ đọc: không xoá, không kết thúc tiến trình, không gọi đường dọn dẹp'
    Assert (@($script:RgDetectors).Count -eq 12 -and @($script:RgDetectors | Where-Object { $symSrc -notmatch "function $_" }).Count -eq 0) '12 bộ dò đều được định nghĩa và đăng ký'

    # =====================================================================
    Write-Host "`n[D2.4] Nền, 'bình thường với máy tôi', findings.json, API"
    $realNow = Get-Date
    [void](New-RgDiseaseFixture -Disease ram-leak -Now $realNow)
    $r0 = Get-RgFindings -Now $realNow; $leak = @($r0.findings | Where-Object { $_.detector -eq 'ram-leak' })[0]
    Assert ($leak -and (Get-RgHealthLine $r0) -match '^Có 1 điều đáng chú ý') 'ram-leak hôm nay: 1 phát hiện + câu tổng kết'
    Set-RgNormal $leak.id $leak.severity
    $r1 = Get-RgFindings -Now $realNow
    Assert (@($r1.findings).Count -eq 0 -and $r1.dismissed -contains $leak.id) '"bình thường với máy tôi": phát hiện bị ẩn, nằm ở danh sách dismissed'
    Set-RgNormal $leak.id 'info'
    Assert (@((Get-RgFindings -Now $realNow).findings).Count -eq 1) 'mức tệ hơn lúc đã bấm thì hiện lại'
    Clear-RgNormal $leak.id
    Assert (@((Get-RgFindings -Now $realNow).findings).Count -eq 1 -and (Read-RgNormal).Count -eq 0) 'bỏ ghi nhận "bình thường" thì phát hiện hiện lại'
    $pol0 = Get-Content (Join-Path $state 'policy.json') -Raw -ErrorAction SilentlyContinue
    Set-RgNormal $leak.id $leak.severity
    $pol1 = Get-Content (Join-Path $state 'policy.json') -Raw -ErrorAction SilentlyContinue
    Assert ($pol0 -eq $pol1) '"bình thường" không đụng policy dọn dẹp'
    Clear-RgNormal $leak.id
    $jobOut = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts\rg-findings.ps1') 2>&1 | Out-String
    $fj = Get-RgJobState 'findings.progress.json'; $fr = Read-RgFindings
    Assert ($fj.status -eq 'done' -and [int]$fj.pid -ne $PID -and $fr -and @($fr.findings).Count -eq 1 -and $fr.findings[0].detector -eq 'ram-leak') "job rg-findings.ps1 chạy ở process riêng, ghi findings.json ($($fj.message))"
    $srvSrc = Get-Content (Join-Path $root 'scripts\rg-server.ps1') -Raw -Encoding UTF8
    $watSrc = Get-Content (Join-Path $root 'scripts\rg-watcher.ps1') -Raw -Encoding UTF8
    Assert ($srvSrc -match "Start-RgJob 'rg-findings.ps1'" -and $srvSrc -match 'findings.progress.json' -and $watSrc -notmatch 'Get-RgFindings|Find-Rg|New-RgBaseline') 'tick không dò gì cả: server chỉ khởi động job findings, watcher không gọi bộ dò'
    $lsn2 = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $lsn2.Start(); $port2 = ([Net.IPEndPoint]$lsn2.LocalEndpoint).Port; $lsn2.Stop()
    $base2 = "http://127.0.0.1:$port2"; $hdr2 = @{ 'X-RG-Client' = 'ui' }
    $srv2 = Start-Process (Get-Process -Id $PID).Path -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $root 'scripts\rg-server.ps1') + '"'), '-Port', $port2, '-NoOpen', '-NoToast' -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $sandbox 'srv2.out') -RedirectStandardError (Join-Path $sandbox 'srv2.err')
    function Call2([string]$Path) { try { $r = Invoke-WebRequest -UseBasicParsing -Uri "$base2$Path" -Headers $hdr2 -TimeoutSec 20; return [pscustomobject]@{ code = [int]$r.StatusCode; json = (ConvertFrom-Json $r.Content) } } catch { return [pscustomobject]@{ code = 0; json = $null } } }
    function Post2([string]$Path, $Body, $H = $hdr2) { try { $r = Invoke-WebRequest -UseBasicParsing -Uri "$base2$Path" -Method POST -Headers $H -Body (ConvertTo-Json $Body -Depth 5) -ContentType 'application/json' -TimeoutSec 30; return [pscustomobject]@{ code = [int]$r.StatusCode; json = (ConvertFrom-Json $r.Content) } } catch { $c = 0; try { $c = [int]$_.Exception.Response.StatusCode } catch { }; return [pscustomobject]@{ code = $c; json = $null } } }
    try {
        $up2 = $null; for ($i = 0; $i -lt 80 -and -not ($up2 -and $up2.code -eq 200); $i++) { Start-Sleep -Milliseconds 300; if ($srv2.HasExited) { break }; $up2 = Call2 '/api/state' }
        Assert ($up2 -and $up2.code -eq 200) 'server sandbox (D2) khởi động được'
        $dg = Call2 '/api/diagnosis'
        $lk = @($dg.json.findings | Where-Object { $_.detector -eq 'ram-leak' })[0]
        Assert ($dg.code -eq 200 -and $dg.json.ready -and $lk -and $dg.json.healthLine -match 'điều đáng chú ý' -and $lk.evidence[0].points) '/api/diagnosis: trả phát hiện + câu tổng kết + bằng chứng'
        Assert ((ConvertTo-Json $dg.json -Depth 8) -notmatch '[A-Za-z]:\\\\') '/api/diagnosis không chứa đường dẫn'
        $noHdr = Post2 '/api/diagnosis/normal' @{ id = $lk.id } @{}
        Assert ($noHdr.code -eq 403) 'POST /api/diagnosis/normal thiếu X-RG-Client bị 403'
        $bad = Post2 '/api/diagnosis/normal' @{ id = '../x' }
        Assert ($bad.code -eq 400) 'id không hợp lệ bị 400'
        $nm = Post2 '/api/diagnosis/normal' @{ id = $lk.id }
        Assert ($nm.code -eq 200 -and $nm.json.ok -and (Read-RgNormal).ContainsKey($lk.id)) 'POST normal: ghi nhận "bình thường với máy tôi"'
        $rf = Post2 '/api/diagnosis/refresh' @{}
        $dg2 = $null; for ($i = 0; $i -lt 90; $i++) { Start-Sleep -Milliseconds 700; $dg2 = Call2 '/api/diagnosis'; if ($dg2.json.progress.status -eq 'done' -and @($dg2.json.dismissed) -contains $lk.id) { break } }
        Assert ($rf.code -eq 200 -and @($dg2.json.findings).Count -eq 0 -and @($dg2.json.dismissed) -contains $lk.id -and $dg2.json.healthLine -eq 'Máy khoẻ. Chưa có điều gì đáng chú ý.') 'refresh chạy job rồi phát hiện đã bị ẩn; câu tổng kết quay về "Máy khoẻ"'
        $und = Post2 '/api/diagnosis/normal' @{ id = $lk.id; undo = $true }
        Assert ($und.code -eq 200 -and -not (Read-RgNormal).ContainsKey($lk.id)) 'POST normal undo: bỏ ghi nhận'
        Assert ((Post2 '/api/diagnosis' @{}).code -in 404, 405, 400) '/api/diagnosis chỉ nhận GET'
    }
    finally { if ($srv2 -and -not $srv2.HasExited) { try { & taskkill.exe /PID $srv2.Id /T /F 2>&1 | Out-Null } catch { } } }

    # =====================================================================
    Write-Host "`n[D3.1] Hồ sơ ca bệnh (cases.json)"
    foreach ($f0 in 'cases.json', 'diagnosis-usage.json') { Remove-Item -LiteralPath (Join-Path $state $f0) -Force -ErrorAction SilentlyContinue }
    $fpLeak = 'ram-leak|leaky'
    [void](New-RgDiseaseFixture -Disease ram-leak -Now $fxNow)
    $resLeak = Get-RgFindings -Now $fxNow
    $c1 = @(Update-RgCases $resLeak $fxNow)
    Assert ($c1.Count -eq 1 -and $c1[0].fingerprint -eq $fpLeak -and $c1[0].status -eq 'mới' -and $c1[0].occurrences -eq 1 -and (Test-Path (Join-Path $state 'cases.json'))) 'finding mới => một ca "mới", ghi state\cases.json'
    Assert ($c1[0].diagnoses[0].source -eq 'template' -and $c1[0].diagnoses[0].title -and @($c1[0].diagnoses[0].hypotheses).Count -ge 1 -and $c1[0].latest.evidence) 'ca mới có sẵn chẩn đoán mẫu tất định (không cần AI)'
    $c2 = @(Update-RgCases $resLeak $fxNow.AddMinutes(15))
    Assert ($c2.Count -eq 1 -and $c2[0].status -eq 'đang theo dõi' -and @($c2[0].snapshots).Count -eq 1) 'lượt dò sau: "đang theo dõi", vẫn một ca, không phình snapshot khi mức không đổi'
    $none = [pscustomobject]@{ findings = @(); dismissed = @() }
    $c3 = @(Update-RgCases $none $fxNow.AddMinutes(30)); $c3 = @(Update-RgCases $none $fxNow.AddMinutes(45))
    Assert ($c3[0].status -eq 'đang theo dõi' -and $c3[0].absentRuns -eq 2) 'vắng 2 lượt chưa kết luận khỏi'
    $c4 = @(Update-RgCases $none $fxNow.AddMinutes(60))
    Assert ($c4[0].status -eq 'khỏi' -and $c4[0].resolvedAt) 'vắng 3 lượt liền => khỏi'
    $c5 = @(Update-RgCases $resLeak $fxNow.AddHours(5))
    Assert ($c5.Count -eq 1 -and $c5[0].status -eq 'tái phát' -and $c5[0].occurrences -eq 2 -and $c5[0].firstSeen -eq $c1[0].firstSeen) 'ca đã khỏi xuất hiện lại => "tái phát", gộp vào ca cũ (không tạo ca mới)'
    $dis = [pscustomobject]@{ findings = @(); dismissed = @($fpLeak) }
    $c6 = @(Update-RgCases $dis $fxNow.AddHours(6))
    Assert ($c6[0].status -eq 'người dùng bảo bình thường') 'finding bị người dùng bảo bình thường => ca chuyển trạng thái đó'
    $c7 = @(Update-RgCases $resLeak $fxNow.AddHours(7))
    Assert ($c7[0].status -eq 'đang theo dõi') 'hiện lại (tệ hơn mức đã bấm) => quay về "đang theo dõi"'
    $oldCase = $c7[0].PSObject.Copy(); $oldCase.fingerprint = 'x-old|old'; $oldCase.status = 'khỏi'; $oldCase.resolvedAt = '2026-04-01 10:00:00'
    Save-RgCases @($c7[0], $oldCase)
    $c8 = @(Update-RgCases $resLeak $fxNow.AddHours(8))
    Assert ($c8.Count -eq 1 -and @($script:RgCaseStatuses).Count -eq 6) 'ca khỏi quá 180 ngày bị dọn khỏi hồ sơ; có đủ 6 trạng thái'
    $lockA = $false; try { $lockA = [bool](Use-RgCasesLock { $true }) } catch { }
    Assert $lockA 'đọc-sửa-ghi hồ sơ đi qua mutex (job dò, job chẩn đoán và API không ghi đè nhau)'

    # =====================================================================
    Write-Host "`n[D3.2] Công cụ tra cứu chỉ đọc (mỗi kết quả <= 4 KB)"
    $ctx3 = Get-RgSymptomContext $fxNow
    $casesNow = @(Read-RgCases)
    $shopP = Join-Path $sandbox 'tp-shop'; [void](New-Item -ItemType Directory -Force -Path $shopP); Set-Content (Join-Path $shopP 'package.json') '{}'
    Add-RgTaskSpan $shopP 'build' ($fxNow.AddHours(-3).ToString('yyyy-MM-dd HH:mm:ss')) ($fxNow.AddHours(-2).ToString('yyyy-MM-dd HH:mm:ss'))
    $toolCalls = [ordered]@{
        series = @{ metric = 'ram'; from = '2026-11-20'; to = '2026-12-01'; step = 'hour' }; proc_series = @{ name = 'leaky'; from = '2026-12-01'; to = '2026-12-01'; step = 'hour' }
        proc_new = @{ since = '2026-11-25' }; changes = @{ from = '2026-11-01'; to = '2026-12-01' }
        compare = @{ metric = 'ram'; aFrom = '2026-11-01'; aTo = '2026-11-10'; bFrom = '2026-11-20'; bTo = '2026-11-30' }
        task_peaks = @{}; leases = @{ from = '2026-11-25'; to = '2026-12-01' }; case_history = @{ fingerprint = $fpLeak }
    }
    $allOk = $true; $maxB = 0; $detail = ''
    foreach ($tn in $toolCalls.Keys) {
        $tr = Invoke-RgDiagTool $ctx3 $tn ([pscustomobject]$toolCalls[$tn]) $casesNow
        $bytes = [Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $tr.result -Depth 6 -Compress))
        if (-not $tr.ok -or $bytes -gt 4096) { $allOk = $false; $detail += " $tn(ok=$($tr.ok),$bytes)" }
        if ($bytes -gt $maxB) { $maxB = $bytes }
    }
    Assert ($allOk -and @($toolCalls.Keys).Count -eq 8) "8 công cụ đều chạy được và trả <= 4 KB (lớn nhất $maxB B)$detail"
    $bigDay = Invoke-RgDiagTool $ctx3 'series' ([pscustomobject]@{ metric = 'ram'; from = '2026-01-01'; to = '2026-12-01'; step = 'day' })
    Assert ($bigDay.ok -and [Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $bigDay.result -Depth 6 -Compress)) -le 4096 -and @($bigDay.result.points).Count -ge 10) 'series ngày dài: tự thu nhỏ điểm (giữ đầu và cuối) mà vẫn <= 4 KB'
    $big = [ordered]@{ points = @(1..500 | ForEach-Object { [ordered]@{ t = "2026-01-01 $_"; v = $_; max = $_ + 1 } }) }
    $lim = Limit-RgToolResult $big
    Assert ($lim.truncated -and $lim.totalRows -eq 500 -and [Text.Encoding]::UTF8.GetByteCount((ConvertTo-Json -InputObject $lim -Depth 6 -Compress)) -le 4096 -and $lim.points[0].v -eq 1 -and $lim.points[-1].v -eq 500) 'Limit-RgToolResult: 500 điểm => <= 4 KB, đánh dấu truncated, giữ điểm đầu và cuối'
    Assert (-not (Invoke-RgDiagTool $ctx3 'series' ([pscustomobject]@{ metric = 'ram'; from = '2026-11-01'; to = '2026-12-01'; step = 'hour' })).ok) 'series theo giờ quá 14 ngày bị từ chối kèm hướng dẫn (AI tự đổi step)'
    Assert (-not (Invoke-RgDiagTool $ctx3 'series' ([pscustomobject]@{ metric = 'ram; rm'; from = '2026-11-01'; to = '2026-11-02'; step = 'day' })).ok -and -not (Invoke-RgDiagTool $ctx3 'proc_series' ([pscustomobject]@{ name = '../x'; from = '2026-11-01'; to = '2026-11-02'; step = 'day' })).ok) 'tham số lạ (metric, tên tiến trình) bị từ chối, không đi vào truy vấn'
    $unk = Invoke-RgDiagTool $ctx3 'delete_everything' ([pscustomobject]@{})
    Assert (-not $unk.ok -and $unk.error -match 'series') 'công cụ không có trong danh sách => lỗi liệt kê công cụ hợp lệ (không chạy gì)'
    $lz = Invoke-RgDiagTool $ctx3 'leases' ([pscustomobject]@{ from = '2026-11-25'; to = '2026-12-01' })
    Assert ($lz.ok -and @($lz.result.items).Count -ge 1 -and $lz.result.items[-1].project -eq 'tp-shop' -and (ConvertTo-Json $lz.result -Depth 5) -notmatch '[A-Za-z]:\\\\') 'leases: trả tên dự án + loại việc, không lộ đường dẫn'
    $dgSrc = [regex]::Replace((Get-Content (Join-Path $root 'scripts\rg-diagnosis.ps1') -Raw -Encoding UTF8), '#[^\r\n]*', '')
    Assert ($dgSrc -notmatch 'Stop-Process|\.Kill\(|taskkill|Remove-Item|Invoke-RgApply|Invoke-RgAction') 'rg-diagnosis.ps1 không xoá, không kết thúc tiến trình, không gọi đường dọn dẹp'

    # =====================================================================
    Write-Host "`n[D3.3] Vòng suy luận có công cụ (provider giả)"
    function New-StepData($o) { $b = [ordered]@{ step = 'final'; tool = ''; argsJson = ''; title = ''; summary = ''; hypotheses = @(); adviceId = ''; actionId = ''; followUpMetric = ''; followUpExpect = ''; followUpWithinHours = 0; uncertainty = '' }; foreach ($k in $o.Keys) { $b[$k] = $o[$k] }; [pscustomobject]$b }
    $script:fakeQ = New-Object Collections.Queue; $script:prompts = @(); $script:calls = 0
    $fake = { param($p, $s) $script:prompts += $p; $script:calls++; $x = $script:fakeQ.Dequeue(); if ($x -is [scriptblock]) { & $x } else { [pscustomobject]@{ data = $x; costUsd = 0.01; provider = 'fake'; model = 'fake-1' } } }
    $evLeak = @(Read-RgCases | Where-Object { $_.fingerprint -eq $fpLeak })[0].latest.evidence
    $e1 = [string]$evLeak[0].id; $rate = [int]@($evLeak | Where-Object { $_.label -eq 'Tốc độ tăng' })[0].value
    $callStep = New-StepData @{ step = 'call'; tool = 'proc_series'; argsJson = '{"name":"leaky","from":"2026-12-01","to":"2026-12-01","step":"hour"}' }
    $finalOk = New-StepData @{ title = 'Ứng dụng leaky đang rò RAM'; summary = "leaky tăng RAM đều khoảng $rate MB mỗi giờ"; hypotheses = @([pscustomobject]@{ cause = 'leaky giữ bộ nhớ không trả lại'; likelihood = 'high'; evidence = @($e1, 't1'); against = @() }, [pscustomobject]@{ cause = 'Do bộ nhớ đệm của ứng dụng'; likelihood = 'low'; evidence = @($e1); against = @() }); adviceId = 'restart-app'; followUpMetric = 'proc_ram:leaky'; followUpExpect = 'giảm'; followUpWithinHours = 12; uncertainty = 'Chưa biết phiên bản ứng dụng' }
    $script:fakeQ.Enqueue($callStep); $script:fakeQ.Enqueue($finalOk)
    $dgA = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow
    Assert ($dgA.source -eq 'ai' -and $dgA.steps -eq 2 -and $dgA.toolCalls -contains 'proc_series' -and $dgA.provider -eq 'fake' -and $script:calls -eq 2) 'một lượt gọi công cụ rồi kết luận: source = ai, 2 lượt, ghi provider/model'
    Assert (@($dgA.hypotheses).Count -eq 2 -and $dgA.hypotheses[0].likelihood -eq 'high' -and $dgA.hypotheses[0].evidence -contains 't1' -and $dgA.hypotheses[0].evidence -contains $e1) 'giả thuyết dẫn evidence của gói và của kết quả công cụ (t1)'
    Assert ($script:prompts[1] -match '\[t1\] proc_series' -and $script:prompts[0] -match 'validAdvice' -and $script:prompts[0] -match 'series\(metric' -and $script:prompts[0] -match 'CHỈ dẫn evidence id') 'prompt có gói ca + danh sách công cụ + luật; lượt sau chứa kết quả công cụ [t1]'
    Assert ($script:prompts[0] -notmatch '[A-Za-z]:\\\\Users' -and ($env:USERPROFILE -eq $null -or $script:prompts[0].IndexOf([string]$env:USERPROFILE) -lt 0)) 'prompt gửi AI không chứa đường dẫn người dùng'
    $afterA = @(Read-RgCases | Where-Object { $_.fingerprint -eq $fpLeak })[0]
    Assert ($afterA.status -eq 'đang theo dõi' -and @($afterA.diagnoses).Count -ge 2 -and $afterA.diagnoses[-1].source -eq 'ai' -and $afterA.lastAsk.ok) 'chẩn đoán AI được ghi vào hồ sơ ca'
    $us = Get-RgDiagUsage $fxNow
    Assert ($us.calls -eq 1 -and $us.costUsd -ge 0.02) 'đếm lượt/chi phí trong ngày (diagnosis-usage.json)'
    $before = $script:calls
    $dgB = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow.AddHours(1)
    Assert ($dgB.cached -and $script:calls -eq $before) 'cùng fingerprint + mức độ trong 24 giờ => dùng cache, không gọi AI lần nữa'
    $logTxt = (Get-ChildItem (Join-Path (Initialize-RgHome) 'logs') -Filter 'rg-*.jsonl' | ForEach-Object { Get-Content $_.FullName -Raw -Encoding UTF8 }) -join ''
    $dgLog = ($logTxt -split '\r?\n' | Where-Object { $_ -match '"event":"diagnosis"' } | Select-Object -Last 1)
    Assert ($dgLog -match '"provider":"fake"' -and $dgLog -match 'toolSteps' -and $dgLog -match 'costUsd' -and $dgLog -notmatch 'points|"evidence"|"cause"') 'log chẩn đoán ghi provider, số lượt công cụ, chi phí, số câu bị loại; KHÔNG ghi gói dữ liệu'
    # trần số lượt công cụ: AI cứ gọi công cụ mãi
    $script:calls = 0; $script:prompts = @(); $script:fakeQ.Clear(); 1..10 | ForEach-Object { $script:fakeQ.Enqueue($callStep) }
    $dgC = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow.AddHours(2) -Force
    Assert ($dgC.source -eq 'template' -and $dgC.reason -match 'hết lượt' -and $script:calls -eq 7 -and $script:prompts[6] -match 'BẮT BUỘC') 'AI không chịu kết luận: tối đa 6 lượt công cụ + 1 lượt buộc kết luận rồi dùng mẫu tất định'
    # trần lượt/ngày
    Write-RgFileAtomic (Get-RgDiagUsagePath) (ConvertTo-Json ([ordered]@{ v = 1; day = $fxNow.AddHours(3).ToString('yyyy-MM-dd'); calls = 6; costUsd = 0.1 }) -Compress)
    $script:calls = 0
    $dgD = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow.AddHours(3) -Force
    Assert ($dgD.source -eq 'template' -and $dgD.reason -match 'hết 6 lượt' -and $script:calls -eq 0) 'đủ 6 lượt/ngày => không gọi AI, dùng mẫu và nói rõ lý do'
    Write-RgFileAtomic (Get-RgDiagUsagePath) (ConvertTo-Json ([ordered]@{ v = 1; day = $fxNow.AddHours(3).ToString('yyyy-MM-dd'); calls = 1; costUsd = 9.0 }) -Compress)
    $dgE = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow.AddHours(3) -Force
    Assert ($dgE.source -eq 'template' -and $dgE.reason -match 'chi phí' -and $script:calls -eq 0) 'chạm trần chi phí/ngày => không gọi AI'
    Remove-Item (Get-RgDiagUsagePath) -Force
    # lỗi provider, sai dạng
    $script:fakeQ.Clear(); $script:fakeQ.Enqueue({ throw 'Nhà cung cấp hết giờ' })
    $dgF = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow.AddHours(4) -Force
    Assert ($dgF.source -eq 'template' -and $dgF.reason -match 'hết giờ') 'provider lỗi/timeout => kết luận mẫu (không ném lỗi), có lý do'
    $script:fakeQ.Clear(); $script:fakeQ.Enqueue([pscustomobject]@{ step = 'final'; title = 'thiếu trường' })
    $dgG = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow.AddHours(4) -Force
    Assert ($dgG.source -eq 'template' -and $dgG.reason -match 'sai dạng') 'câu trả lời sai dạng JSON schema => kết luận mẫu'
    Assert ((Get-RgDiagUsage $fxNow.AddHours(4)).calls -ge 2) 'lần thử lỗi vẫn tính vào lượt/ngày (không vòng lặp thử lại vô hạn)'
    Assert ((Get-RgDiagCfg).maxCallsPerDay -eq 6 -and (Get-RgDiagCfg).maxToolSteps -eq 6 -and -not (Get-RgDiagCfg).auto) 'mặc định: 6 lượt/ngày, 6 lượt công cụ, không tự gọi AI'

    # =====================================================================
    Write-Host "`n[D3.4] Bộ lọc hậu xử lý (5 điều)"
    $fL = @(Read-RgCases | Where-Object { $_.fingerprint -eq $fpLeak })[0].latest
    $validEv = @(Get-RgFindingEvidenceIds $fL); $allowedL = Get-RgAllowedNumbers @($fL)
    $advAll = @((Get-RgAdviceCatalog).Keys)
    $hyp = { param($cause, $ev) [pscustomobject]@{ cause = $cause; likelihood = 'high'; evidence = @($ev); against = @() } }
    # 1. evidence bịa
    $raw1 = New-StepData @{ title = 'Rò RAM'; summary = 'leaky tăng RAM'; hypotheses = @((& $hyp 'Giả thuyết bịa' @('ram-leak:leaky:e99')), (& $hyp 'Giả thuyết thật' @($validEv[0]))); adviceId = 'restart-app' }
    $s1 = ConvertTo-RgSafeDiagnosis $raw1 $fL $validEv $allowedL $advAll @()
    Assert ($s1.source -eq 'ai' -and @($s1.hypotheses).Count -eq 1 -and $s1.hypotheses[0].cause -eq 'Giả thuyết thật' -and $s1.filtered.hypotheses -eq 1) '(1) evidence id bịa => bỏ giả thuyết đó, giữ giả thuyết có evidence thật'
    $raw1b = New-StepData @{ title = 'Rò RAM'; hypotheses = @((& $hyp 'Chỉ có bằng chứng bịa' @('x:y:e1'))); adviceId = 'restart-app' }
    $s1b = ConvertTo-RgSafeDiagnosis $raw1b $fL $validEv $allowedL $advAll @()
    Assert ($s1b.source -eq 'template' -and $s1b.reason -match 'giả thuyết') '(1) không còn giả thuyết nào có evidence => dùng chẩn đoán mẫu'
    # 2. số liệu gốc
    $raw2 = New-StepData @{ title = 'Rò RAM'; summary = 'leaky tăng 31337 MB mỗi giờ'; hypotheses = @((& $hyp "leaky tăng khoảng $rate MB mỗi giờ" @($validEv[0])), (& $hyp 'RAM chiếm 77777 MB' @($validEv[0]))); adviceId = 'restart-app'; uncertainty = 'Có thể vì 99999 MB' }
    $s2 = ConvertTo-RgSafeDiagnosis $raw2 $fL $validEv $allowedL $advAll @()
    $causes2 = @($s2.hypotheses | ForEach-Object { $_.cause })
    Assert ($s2.summary -eq $fL.summary -and $causes2 -contains "leaky tăng khoảng $rate MB mỗi giờ" -and (($causes2 -join '|') -notmatch '77777') -and $s2.filtered.numbers -ge 3) '(2) con số không có trong evidence => thay bằng câu mẫu của bộ dò; số đúng giữ nguyên'
    $raw2b = New-StepData @{ title = 'Rò RAM'; summary = 'leaky tăng khoảng 0,1 GB mỗi giờ'; hypotheses = @((& $hyp 'Rò RAM' @($validEv[0]))); adviceId = 'restart-app' }
    $s2b = ConvertTo-RgSafeDiagnosis $raw2b $fL $validEv $allowedL $advAll @()
    Assert ($s2b.summary -match '0,1 GB' -and $s2b.filtered.numbers -eq 0) '(2) chuẩn hoá đơn vị: 0,1 GB khớp với 120 MB/giờ (sai số làm tròn)'
    # 3. actionId / adviceId ngoài danh sách
    $raw3 = New-StepData @{ title = 'Rò RAM'; hypotheses = @((& $hyp 'Rò RAM' @($validEv[0]))); adviceId = 'format-disk'; actionId = 'end-process' }
    $s3 = ConvertTo-RgSafeDiagnosis $raw3 $fL $validEv $allowedL $advAll @()
    Assert ($null -eq $s3.prescription.actionId -and $s3.prescription.adviceId -eq 'restart-app' -and $s3.filtered.action -eq 1 -and $s3.filtered.advice -eq 1) '(3) actionId ngoài danh sách đơn của ca và adviceId ngoài danh mục bị bỏ; thay bằng lời khuyên mẫu'
    $s3b = ConvertTo-RgSafeDiagnosis (New-StepData @{ title = 'Rò RAM'; hypotheses = @((& $hyp 'Rò RAM' @($validEv[0]))); actionId = 'end-process' }) $fL $validEv $allowedL $advAll @('end-process')
    Assert ($s3b.prescription.actionId -eq 'end-process') '(3) actionId nằm trong danh sách đơn hợp lệ của ca thì được giữ (vẫn phải qua Invoke-RgAction mới chạy được)'
    $reg = $script:RgActions
    Assert (@((Get-RgAdviceCatalog).Values | Where-Object { $_.kind -eq 'action' -and -not $reg.Contains([string]$_.actionId) }).Count -eq 0) 'mọi actionId trong danh mục lời khuyên đều có trong registry của rg-autonomy.ps1'
    # 4. ký tự điều khiển, đường dẫn user, độ dài
    $uh = [string]$env:USERPROFILE
    $dirty = "Rò" + [char]7 + [char]27 + " RAM $uh\secret\x.txt " + ('x' * 200)
    $raw4 = New-StepData @{ title = $dirty; summary = "tóm tắt $uh\a"; hypotheses = @((& $hyp ("nguyên nhân " + [char]0 + "$uh\p") @($validEv[0]))); adviceId = 'restart-app'; uncertainty = 'C:\Users\bob\Desktop\x' }
    $s4 = ConvertTo-RgSafeDiagnosis $raw4 $fL $validEv $allowedL $advAll @()
    $all4 = ($s4.title + $s4.summary + $s4.hypotheses[0].cause + $s4.uncertainty)
    Assert ($s4.title.Length -le 80 -and $all4 -notmatch '[\x00-\x08\x0B\x0C\x0E-\x1F]' -and $all4 -notmatch 'bob' -and $all4.IndexOf($uh) -lt 0 -and $s4.filtered.sanitized -ge 3) '(4) bỏ ký tự điều khiển, đổi đường dẫn user thành ~, cắt độ dài'
    # 5. provider lỗi => mẫu tất định
    $tplL = New-RgTemplateDiagnosis $fL
    $script:fakeQ.Clear(); $script:fakeQ.Enqueue({ throw 'HTTP 500' })
    $dg5 = Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Ctx $ctx3 -Now $fxNow.AddHours(5) -Force
    Assert ($dg5.source -eq 'template' -and $dg5.title -eq $tplL.title -and $dg5.summary -eq $fL.summary -and $dg5.hypotheses[0].cause -eq $tplL.hypotheses[0].cause) '(5) provider lỗi => đúng chẩn đoán mẫu của bộ dò (title, summary, nguyên nhân)'
    $raw6 = New-StepData @{ title = 'Rò RAM'; hypotheses = @((& $hyp 'Rò RAM' @($validEv[0]))); adviceId = 'restart-app'; followUpMetric = 'rm -rf'; followUpExpect = 'giảm'; followUpWithinHours = 12 }
    $s6 = ConvertTo-RgSafeDiagnosis $raw6 $fL $validEv $allowedL $advAll @()
    Assert ($s6.followUp.metric -eq 'proc_ram:leaky' -and $s6.followUp.withinHours -eq $tplL.followUp.withinHours) 'followUp có metric ngoài danh sách => dùng followUp mẫu'
    Assert (@($script:RgDetectors | Where-Object { (Get-RgDiagTemplate ($_ -replace '^Find-Rg', '')).title }).Count -ge 0 -and (Get-RgDiagTemplate 'ram-leak').title -and (Get-RgDiagTemplate 'disk-filling').metric -match 'disk_used') 'mẫu chẩn đoán có cho các bệnh chính'

    # =====================================================================
    Write-Host "`n[D3.5] Điều trị và theo dõi sau điều trị"
    Assert ((Test-RgFollowUpResult 'giảm' 100 85 $null) -and -not (Test-RgFollowUpResult 'giảm' 100 95 $null) -and (Test-RgFollowUpResult 'không tăng' 100 104 $null) -and -not (Test-RgFollowUpResult 'không tăng' 100 120 $null) -and (Test-RgFollowUpResult 'về nền' 100 52 50) -and -not (Test-RgFollowUpResult 'về nền' 100 80 50)) 'luật chấm: giảm >= 10%, không tăng (<= +5%), về nền (<= nền +15%)'
    [void](New-RgDiseaseFixture -Disease ram-leak -Now $fxNow)
    $resT = Get-RgFindings -Now $fxNow
    Save-RgCases @(); [void](Update-RgCases $resT $fxNow); [void](Update-RgCases $resT $fxNow.AddMinutes(15))
    $thrown = 0; foreach ($bad in @(@('format-disk', '', 'user'), @('', 'rm-all', 'user'), @('restart-app', '', 'robot'), @('', '', 'user'))) { try { [void](Add-RgTreatment $fpLeak $bad[0] $bad[1] $bad[2] $null $fxNow) } catch { $thrown++ } }
    Assert ($thrown -eq 4) 'ghi nhận điều trị: lời khuyên/hành động/người làm không hợp lệ đều bị từ chối'
    $tc = Add-RgTreatment $fpLeak 'restart-app' '' 'user' $null $fxNow
    $tr1 = $tc.treatments[-1]
    Assert ($tc.status -eq 'đã kê đơn' -and $tr1.followUp.metric -eq 'proc_ram:leaky' -and $tr1.followUp.expect -eq 'giảm' -and $tr1.followUp.baseline -gt 500 -and $tr1.followUp.dueLocal -eq (Get-RgStampLocal $fxNow.AddHours(24)) -and -not $tr1.outcome) 'kê đơn: ca "đã kê đơn", ghi metric theo dõi + số đo lúc bắt đầu + hạn kiểm'
    Assert (@(Test-RgFollowUps $null $fxNow.AddHours(5)).Count -eq 0) 'chưa đến hạn thì không chấm'
    [void](New-RgDiseaseFixture -Disease ram-leak -Now $fxNow.AddHours(30))
    $chg1 = @(Test-RgFollowUps $null $fxNow.AddHours(30))
    $afterT = @(Read-RgCases)[0]
    Assert ($chg1.Count -eq 1 -and $afterT.treatments[-1].outcome -eq 'không hiệu quả' -and $afterT.status -eq 'đang theo dõi') 'đến hạn, số đo không đổi => "không hiệu quả", ca quay về "đang theo dõi"'
    $bundleT = New-RgDiagBundle $afterT (Get-RgSymptomContext $fxNow.AddHours(30)) @($afterT)
    Assert ((ConvertTo-Json $bundleT -Depth 8 -Compress) -match 'không hiệu quả' -and $bundleT.history.treatments[-1].adviceId -eq 'restart-app') 'kết quả điều trị quay lại gói ca bệnh lần sau (AI thấy "đơn không hiệu quả")'
    $script:prompts = @(); $script:fakeQ.Clear(); $script:fakeQ.Enqueue((New-StepData @{ title = 'Rò RAM'; hypotheses = @((& $hyp 'Rò RAM' @($validEv[0]))); adviceId = 'restart-app' }))
    [void](Invoke-RgDiagnosis -Fingerprint $fpLeak -Llm $fake -Now $fxNow.AddHours(30) -Force)
    Assert ($script:prompts[0] -match 'không hiệu quả' -and $script:prompts[0] -match 'phải đổi giả thuyết') 'prompt lần sau chứa kết quả điều trị trước + luật "đổi giả thuyết"'
    $tc2 = Add-RgTreatment $fpLeak 'restart-app' '' 'user' $null $fxNow.AddHours(30)
    [void](New-RgDiseaseFixture -Disease healthy -Now $fxNow.AddHours(60))
    $resNone = [pscustomobject]@{ findings = @(); dismissed = @() }
    foreach ($k in 1..3) { [void](Update-RgCases $resNone $fxNow.AddHours(55 + $k)) }
    $chg2 = @(Test-RgFollowUps $null $fxNow.AddHours(60))
    $afterT2 = @(Read-RgCases)[0]
    Assert ($chg2.Count -eq 1 -and $afterT2.treatments[-1].outcome -eq 'khỏi' -and $afterT2.status -eq 'khỏi') 'đến hạn, RAM của ứng dụng đã về thấp => outcome "khỏi", ca "khỏi"'

    # =====================================================================
    Write-Host "`n[D3.6] Bí danh tên dự án khi gửi provider đám mây"
    [void](New-RgDiseaseFixture -Disease build-heavier -Now $fxNow)
    $resB = Get-RgFindings -Now $fxNow
    Save-RgCases @(); [void](Update-RgCases $resB $fxNow)
    $fpB = 'build-heavier|shop-admin|build'; $ctxB = Get-RgSymptomContext $fxNow
    $map1 = @(New-RgAliasMap @('shop-admin', 'api'))
    $aliased = Convert-RgAlias 'Build của shop-admin và Api (shop-admin|build)' $map1 $true
    Assert ($aliased -notmatch 'shop-admin' -and $aliased -match 'dự án B' -and $aliased -match 'dự án A' -and (Convert-RgAlias $aliased $map1 $false) -eq 'Build của shop-admin và api (shop-admin|build)') 'bí danh hai chiều (không phân biệt hoa thường khi thay; trả về tên thật khi hiển thị)'
    $many = @(1..30 | ForEach-Object { "proj$_" }); $mapM = @(New-RgAliasMap $many)
    Assert ((Convert-RgAlias (Convert-RgAlias 'proj1 proj27 proj30' $mapM $true) $mapM $false) -eq 'proj1 proj27 proj30') '30 dự án vẫn thay ngược đúng (bí danh dài thay trước)'
    $evB = [string]@(@($resB.findings)[0].evidence)[0].id
    $mapReal = @(New-RgAliasMap (Get-RgProjectNames $ctxB)); $aShop = [string]@($mapReal | Where-Object { $_.real -eq 'shop-admin' })[0].alias
    $evBAlias = Convert-RgAlias $evB $mapReal $true
    Assert ($aShop -and (Convert-RgAlias 'workshop và shop-admin' $mapReal $true) -match '^workshop và dự án' ) 'bí danh theo ranh giới từ: workshop không bị thay vì chứa tên dự án shop'
    $script:prompts = @(); $script:fakeQ.Clear()
    $script:fakeQ.Enqueue((New-StepData @{ step = 'call'; tool = 'task_peaks'; argsJson = ('{"project":"' + $aShop + '","task":"build"}') }))
    $script:fakeQ.Enqueue((New-StepData @{ title = "Build của $aShop nặng dần"; summary = "build của $aShop cần thêm RAM"; hypotheses = @((& $hyp "$aShop dùng thêm RAM khi build" @($evBAlias, 't1'))); adviceId = 'reduce-build-threads' }))
    $dgCloud = Invoke-RgDiagnosis -Fingerprint $fpB -Llm $fake -Ctx $ctxB -Now $fxNow
    Assert ($dgCloud.source -eq 'ai' -and $script:prompts[0] -notmatch 'shop-admin' -and $script:prompts[0] -match [regex]::Escape($aShop) -and $script:prompts[1] -notmatch 'shop-admin' -and $script:prompts[1] -match [regex]::Escape('"project":"' + $aShop + '"')) "provider đám mây: prompt và kết quả công cụ chỉ có bí danh 'dự án A', không có tên thật [src=$($dgCloud.source) $($dgCloud.reason) n=$(@($script:prompts).Count)]"
    Assert ($dgCloud.title -match 'shop-admin' -and $dgCloud.summary -match 'shop-admin' -and $dgCloud.hypotheses[0].evidence -contains $evB -and $dgCloud.hypotheses[0].evidence -contains 't1' -and $dgCloud.title -notmatch 'dự án') 'kết quả được trả về tên thật và evidence id thật trước khi lưu/hiển thị'
    $script:prompts = @(); $script:fakeQ.Clear()
    $script:fakeQ.Enqueue((New-StepData @{ title = 'Build nặng dần'; hypotheses = @((& $hyp 'shop-admin dùng thêm RAM' @($evB))); adviceId = 'reduce-build-threads' }))
    [void](Invoke-RgDiagnosis -Fingerprint $fpB -Llm $fake -Ctx $ctxB -Now $fxNow -Force -LocalProvider)
    Assert ($script:prompts[0] -match 'shop-admin' -and $script:prompts[0] -cnotmatch 'dự án [A-Z]\b') 'provider cục bộ (local): giữ tên thật, không đặt bí danh'


    # =====================================================================
    Write-Host "`n[D4.2] Hồ sơ dài hạn 30/90/180 ngày"
    [void](New-RgDiseaseFixture -Disease ram-baseline-rise -Now $realNow)
    $jid = Write-RgJournalIntent 'delete' 'node_modules' 'x' 'plan-d4'; Close-RgJournal $jid 'done' '' 2GB
    $jid2 = Write-RgJournalIntent 'restore' 'node_modules' 'x' 'plan-d4'; Close-RgJournal $jid2 'done' '' 1GB
    $pf30 = Get-RgLongProfile 30 $realNow; $pf90 = Get-RgLongProfile 90 $realNow; $pf180 = Get-RgLongProfile 180 $realNow; $pf45 = Get-RgLongProfile 45 $realNow
    Assert ($pf30.days -eq 30 -and $pf90.days -eq 90 -and $pf180.days -eq 180 -and $pf45.days -eq 90 -and (Get-RgLongProfile 999 $realNow).days -eq 180) 'khoảng hợp lệ 30/90/180 ngày (giá trị khác làm tròn lên)'
    Assert (@($pf30.ram).Count -ge 28 -and @($pf30.ram).Count -le 31 -and @($pf90.ram).Count -ge 44 -and $pf30.ram[0].idle -gt 0 -and $pf30.free.C.Count -ge 28 -and $pf30.free.D.Count -ge 28) 'chuỗi ngày: nền RAM lúc rảnh + chỗ trống từng ổ (chỉ dữ liệu có thật, không bịa phần thiếu)'
    $mkL = @($pf90.markers | ForEach-Object { $_.label })
    Assert (($mkL -contains 'Cài BigApp (3.1)' -or $mkL -contains 'Cài BigApp') -and @($pf90.markers | Where-Object { $_.kind -eq 'boot' }).Count -ge 1 -and @($pf90.markers | Where-Object { $_.kind -eq 'boot' }).Count -le 12) 'mốc: cài phần mềm (tên + phiên bản) và khởi động máy (tối đa 12 mốc gần nhất)'
    $cl = @($pf30.markers | Where-Object { $_.kind -eq 'cleanup' })[0]
    Assert ($cl -and $cl.label -match '1 mục, 2,0 GB' -and $cl.type -eq 'manual-cleanup') 'mốc dọn dẹp lấy từ journal (khôi phục không tính vào dung lượng giải phóng)'
    Assert ((ConvertTo-Json $pf90 -Depth 6) -notmatch '[A-Za-z]:\\\\') 'hồ sơ dài hạn không chứa đường dẫn'
    Assert ((@($pf90.markers | Sort-Object { $_.ts } | ForEach-Object { $_.ts }) -join ',') -eq ((@($pf90.markers | ForEach-Object { $_.ts }) -join ','))) 'mốc xếp theo thời gian'

    # =====================================================================
    Write-Host "`n[D4.4] Bản tin tuần"
    $ctxD = Get-RgSymptomContext $realNow
    $effD = Get-RgEffectMetrics 7
    $dgs = New-RgWeeklyDigest $ctxD @() $realNow $effD
    Assert ($dgs.ready -and @($dgs.lines).Count -ge 3 -and @($dgs.lines).Count -le 5 -and $dgs.lines[0] -match 'nền RAM lúc máy rảnh' -and ($dgs.lines -join ' ') -match 'Ổ C còn' -and $dgs.facts.freedGB -ge 2) 'bản tin: 3-5 câu dựng từ dữ kiện tất định (nền RAM, ổ, ca bệnh, GB lấy lại)'
    $rrDay = @($ctxD.days | Select-Object -Last 7 | ForEach-Object { $_.ram.p10 })
    Assert ([math]::Abs([double]$dgs.facts.ramIdleThisWeekGB - (Get-RgMedian $rrDay)) -lt 0.01) 'con số trong bản tin khớp trung vị p10 của 7 ngày gần nhất'
    $caseFake = @([pscustomobject]@{ firstSeen = (Get-RgStampLocal $realNow.AddDays(-2)); status = 'đang theo dõi'; resolvedAt = '' }, [pscustomobject]@{ firstSeen = (Get-RgStampLocal $realNow.AddDays(-20)); status = 'khỏi'; resolvedAt = (Get-RgStampLocal $realNow.AddDays(-1)) })
    $dgs2 = New-RgWeeklyDigest $ctxD $caseFake $realNow $null
    Assert ($dgs2.facts.casesNew -eq 1 -and $dgs2.facts.casesResolved -eq 1 -and $dgs2.facts.casesActive -eq 1 -and ($dgs2.lines -join ' ') -match '1 ca mới, 1 ca đã khỏi, 1 ca đang theo dõi') 'đếm ca mới/đã khỏi/đang theo dõi trong tuần'
    Remove-Item (Get-RgDigestPath) -Force -ErrorAction SilentlyContinue
    $up1 = Update-RgDigest $ctxD $realNow
    Assert ($up1.ready -and (Test-Path (Get-RgDigestPath))) 'Update-RgDigest ghi state\digest.json khi đủ >= 7 ngày dữ liệu'
    $up2 = Update-RgDigest $ctxD $realNow.AddDays(3)
    Assert ($up2.ts -eq $up1.ts) 'trong 7 ngày không dựng lại bản tin'
    Assert ((Get-RgDigestToastDue $realNow) -and -not (Get-RgDigestToastDue $realNow.AddDays(8))) 'thông báo bản tin: chỉ khi bản tin còn mới (<= 7 ngày)'
    Set-RgDigestNotified $realNow
    Assert (-not (Get-RgDigestToastDue $realNow)) 'mỗi bản tin chỉ báo một lần (tối đa 1 lần/tuần)'
    $dd0 = Read-RgDigest; $dd0.notifiedAt = ''; Write-RgFileAtomic (Get-RgDigestPath) (ConvertTo-Json $dd0 -Depth 6 -Compress)
    [void](Set-RgHealthSettings $false)
    Assert (-not (Get-RgDigestToastDue $realNow) -and -not (Get-RgHealthSettings).digestNotify) 'tắt thông báo bản tin trong cài đặt => không báo'
    [void](Set-RgHealthSettings $true)
    [void](New-RgDiseaseFixture -Disease healthy -Now $realNow -Days 3)
    Remove-Item (Get-RgDigestPath) -Force -ErrorAction SilentlyContinue
    $upL = Update-RgDigest $null $realNow
    Assert ($null -eq $upL -and -not (Test-Path (Get-RgDigestPath))) 'mới 3 ngày dữ liệu: chưa tạo bản tin (không bịa)'
    [void](New-RgDiseaseFixture -Disease healthy -Now $realNow)
    [void](Update-RgDigest $null $realNow -Force)
    $script:fakeQ.Clear(); $script:calls = 0
    $d0 = Read-RgDigest; $rn = [string]$d0.lines[0]; $nums = @([regex]::Matches($rn, '\d+(?:,\d+)?') | ForEach-Object { $_.Value })
    $script:fakeQ.Enqueue([pscustomobject]@{ text = "Tuần qua máy ổn. $rn" })
    $rtOk = Invoke-RgDigestRetell $fake $realNow
    Assert ($rtOk.ok -and (Read-RgDigest).retold.text -match 'Tuần qua máy ổn' -and (Read-RgDigest).retold.provider -eq 'fake') 'AI kể lại: con số đều có trong dữ kiện => giữ, ghi nguồn'
    $script:fakeQ.Enqueue([pscustomobject]@{ text = 'Nền RAM tăng 987654 GB so với tuần trước.' })
    $rtBad = Invoke-RgDigestRetell $fake $realNow
    Assert (-not $rtBad.ok -and $rtBad.reason -match 'con số' -and (Read-RgDigest).retold.text -match 'Tuần qua máy ổn') 'AI kể lại có con số lạ => loại, giữ bản trước'
    $script:fakeQ.Enqueue({ throw 'hết giờ' })
    Assert (-not (Invoke-RgDigestRetell $fake $realNow).ok) 'AI kể lại lỗi => không ném, giữ bản tất định'

    # =====================================================================
    Write-Host "`n[D4.3] Ô hỏi đi qua vòng chẩn đoán"
    [void](New-RgDiseaseFixture -Disease ram-leak -Now $realNow)
    Remove-Item (Get-RgCasesPath) -Force -ErrorAction SilentlyContinue; Remove-Item (Get-RgDiagUsagePath) -Force -ErrorAction SilentlyContinue
    $resQ = Get-RgFindings -Now $realNow; [void](Update-RgCases $resQ $realNow)
    $evQ = [string]@($resQ.findings)[0].evidence[0].id
    $casesBeforeQ = @(Read-RgCases).Count
    $script:fakeQ.Clear(); $script:prompts = @(); $script:calls = 0
    $script:fakeQ.Enqueue((New-StepData @{ title = 'Máy chậm vì leaky'; summary = 'leaky đang giữ nhiều RAM'; hypotheses = @((& $hyp 'leaky giữ bộ nhớ' @($evQ))); adviceId = 'restart-app'; actionId = 'end-process'; uncertainty = 'Chưa rõ phiên bản' }))
    $qa = Invoke-RgQuestion ("Vì sao máy chậm? $env:USERPROFILE\secret") $fake $null $realNow
    Assert ($qa.source -eq 'ai' -and $qa.answer.title -eq 'Máy chậm vì leaky' -and $qa.answer.hypotheses[0].evidence -contains $evQ -and $null -eq $qa.answer.prescription.actionId) 'câu hỏi: AI trả lời kèm bằng chứng của phát hiện đang có; actionId bị bỏ (ô hỏi không kê hành động)'
    Assert ($script:prompts[0] -match '"question"' -and $script:prompts[0] -match 'câu hỏi tự do' -and $script:prompts[0].IndexOf([string]$env:USERPROFILE) -lt 0 -and $qa.question -notmatch 'Users' -and $qa.question -match '~') 'câu hỏi được lọc đường dẫn user trước khi gửi/lưu; prompt có luật cho câu hỏi tự do'
    Assert ((Read-RgAsk).question -eq $qa.question -and @(Read-RgCases).Count -eq $casesBeforeQ -and -not (@(Read-RgCases)[0].diagnoses | Where-Object { $_.source -eq 'ai' })) 'câu trả lời lưu ở ask-last.json, KHÔNG làm bẩn hồ sơ ca bệnh'
    $script:fakeQ.Enqueue({ throw 'HTTP 500' })
    $qt = Invoke-RgQuestion 'RAM đang bị ai chiếm?' $fake $null $realNow
    Assert ($qt.source -eq 'template' -and $qt.answer.summary -match 'leaky' -and $qt.reason) 'AI lỗi => câu trả lời tất định tóm tắt các phát hiện đang có (vẫn có ích, nói rõ lý do)'
    $thrQ = 0; try { [void](Invoke-RgQuestion 'ab' $fake $null $realNow) } catch { $thrQ++ }
    Assert ($thrQ -eq 1) 'câu hỏi quá ngắn bị từ chối'
    [void](New-RgDiseaseFixture -Disease healthy -Now $realNow)
    $script:fakeQ.Enqueue({ throw 'x' })
    $qh = Invoke-RgQuestion 'Máy có ổn không?' $fake $null $realNow
    Assert ($qh.source -eq 'template' -and $qh.answer.summary -match 'Máy khoẻ') 'máy khoẻ: câu trả lời tất định nói máy khoẻ (không tạo khẩn cấp giả)'

    # =====================================================================
    Write-Host "`n[D4.1/D4.5] Trang #health và dòng sức khoẻ ở Tổng quan (tĩnh)"
    $uiH = Get-Content (Join-Path $root 'ui\p-health.js') -Raw -Encoding UTF8
    $uiIdx = Get-Content (Join-Path $root 'ui\index.html') -Raw -Encoding UTF8
    $uiBoot = Get-Content (Join-Path $root 'ui\boot.js') -Raw -Encoding UTF8
    $uiHome = Get-Content (Join-Path $root 'ui\p-home.js') -Raw -Encoding UTF8
    Assert ($uiH -match 'RG\.pages\.health' -and $uiIdx -match 'p-health\.js' -and $uiBoot -match "'health', 'pulse', 'Sức khoẻ máy'") 'trang #health đăng ký, có script và mục điều hướng'
    Assert ($uiH -match 'RG\.lineChart' -and $uiH -match 'markers' -and $uiH -match 'Vì sao nghĩ vậy\?' -and $uiH -match 'Bình thường với máy tôi' -and $uiH -match 'Tôi đã làm việc này' -and $uiH -match 'Hỏi AI') 'thẻ ca bệnh: biểu đồ bằng chứng có mốc, "Vì sao nghĩ vậy?", đơn, "bình thường với máy tôi", hỏi AI'
    Assert ($uiH -match '/api/diagnosis/question' -and $uiH -match '/api/health/profile' -and $uiH -match '30, 90, 180' -and $uiH -match '/api/diagnosis/digest' -and $uiH -match 'Đang học máy của bạn: còn') 'ô hỏi, hồ sơ 30/90/180, bản tin tuần, câu "đang học máy của bạn, còn N ngày"'
    Assert ($uiH -notmatch 'path|\.cwd|userprofile') 'p-health.js không gửi/hiện đường dẫn'
    Assert ($uiHome -match 'hHealth' -and $uiHome -match '/api/diagnosis' -and $uiHome -match "RG\.go\('health'\)") 'Tổng quan có dòng sức khoẻ máy (link sang #health)'
    Assert ($srvSrc -match "/api/health/profile" -and $srvSrc -match "Get-RgDigestToastDue" -and $watSrc -notmatch 'Get-RgLongProfile|New-RgWeeklyDigest|Invoke-RgQuestion') 'server có API hồ sơ + toast bản tin; tick (watcher) không đụng vào'


    # =====================================================================
    Write-Host "`n[E2.1] Preflight dự đoán theo lịch sử đỉnh RAM của dự án"
    $pjA = Join-Path $work 'shop-admin'; $pjB = Join-Path $work 'blog'
    foreach ($d in $pjA, $pjB) { [void](New-Item -ItemType Directory -Force -Path $d); Set-Content (Join-Path $d 'package.json') '{}' }
    function Set-TestPeaks([double[]]$Vals) {
        $smp = @($Vals | ForEach-Object { [ordered]@{ ts = '2026-11-20 10:00:00'; peakGB = $_; durSec = 300 } })
        $st = [ordered]@{ v = 1; processedUntil = ''; pairs = [ordered]@{ 'shop-admin|build' = [ordered]@{ project = 'shop-admin'; task = 'build'; samples = $smp } } }
        Write-RgFileAtomic (Get-RgStatePath 'task-peaks.json') (ConvertTo-Json -InputObject $st -Depth 6 -Compress)
    }
    function New-TestSnap([double]$Avail) { [pscustomobject]@{ availRamGB = $Avail; totalRamGB = 16.0; diskFreeGB = 100; commitPct = 40; diskDrive = 'C'; drives = @([pscustomobject]@{ drive = 'C'; freeGB = 100; totalGB = 200 }) } }
    Set-TestPeaks @(3.0, 4.5, 3.8, 4.0)
    $bE = Get-RgBudget -Task build -Snapshot (New-TestSnap 6.0) -Table @() -Cwd (Join-Path $pjA 'src')
    Assert ($bE.estimateSource -eq 'history' -and $bE.estimateGB -eq 3.9 -and $bE.estimateProject -eq 'shop-admin') 'build trong dự án có >= 3 mẫu: ước tính = max(trung vị 3,9; 80% đỉnh 3,6) = 3,9 GB, nhận ra dự án từ thư mục con'
    Assert ($bE.estimateWhy -match 'Lần trước build shop-admin lên 4,0 GB' -and $bE.estimateWhy -match 'đỉnh 4,5 GB trong 4 lần' -and $bE.estimateWhy -match 'cần 3,9 GB' -and $bE.estimateWhy -match 'còn 6,0 GB' -and @($bE.reasons) -contains $bE.estimateWhy) 'lý do có nguồn: số đo lần trước, đỉnh, số mẫu, RAM đang còn; có trong reasons'
    $bHint = Get-RgBudget -Task build -Snapshot (New-TestSnap 3.8) -Table @() -Cwd $pjA
    $bRoomy = Get-RgBudget -Task build -Snapshot (New-TestSnap 12.0) -Table @() -Cwd $pjA
    Assert (($bHint.reasons -join ' ') -match 'giảm số luồng build' -and ($bRoomy.reasons -join ' ') -notmatch 'giảm số luồng build' -and $bRoomy.estimateSource -eq 'history') 'gợi ý "giảm số luồng build" chỉ khi dự báo làm máy xấu đi (chỉ là câu cho agent, không sửa lệnh)'
    Set-TestPeaks @(3.0, 4.5)
    $bFew = Get-RgBudget -Task build -Snapshot (New-TestSnap 6.0) -Table @() -Cwd $pjA
    Assert ($bFew.estimateSource -eq 'config' -and $bFew.estimateGB -eq 2 -and $bFew.estimateWhy -eq '') 'dưới 3 mẫu: dùng estimateGB trong config như cũ'
    Set-TestPeaks @(3.0, 4.5, 3.8, 4.0)
    $bOther = Get-RgBudget -Task build -Snapshot (New-TestSnap 6.0) -Table @() -Cwd $pjB
    $bTest = Get-RgBudget -Task test -Snapshot (New-TestSnap 6.0) -Table @() -Cwd $pjA
    $bNoCwd = Get-RgBudget -Task build -Snapshot (New-TestSnap 6.0) -Table @()
    Assert ($bOther.estimateSource -eq 'config' -and $bTest.estimateSource -eq 'config' -and $bTest.estimateGB -eq 3 -and $bNoCwd.estimateSource -eq 'config' -and $bNoCwd.estimateGB -eq 2) 'dự án khác / tác vụ khác / không có cwd: rơi về config'
    Assert ((Get-RgBudget -Task build -Snapshot (New-TestSnap 6.0) -Table @() -Cwd 'Z:\khong\ton\tai\x').estimateSource -eq 'config') 'cwd không tồn tại không làm hỏng preflight'
    $pfH = Invoke-RgPreflight -Task build -SessionId 'e21-a' -Reserve -SnapshotProvider { [pscustomobject]@{ snapshot = (New-TestSnap 12.0); table = @() } } -Cwd $pjA
    $rvH = @(Get-RgReservations | Where-Object { $_.sessionId -eq 'e21-a' })[0]
    Assert ($pfH.decision -eq 'allow' -and $pfH.estimateSource -eq 'history' -and $rvH -and [double]$rvH.estimateGB -eq 3.9) 'giữ chỗ dùng đúng con số dự đoán (3,9 GB) thay vì 2 GB mặc định'
    [void](New-RgLease -SessionId 'e21-b' -Agent 'claude' -OwnerPid $PID -Cwd $pjA -Source 'test')
    $pfL = Invoke-RgPreflight -Task build -SessionId 'e21-b' -SnapshotProvider { [pscustomobject]@{ snapshot = (New-TestSnap 6.0); table = @() } }
    Assert ($pfL.estimateSource -eq 'history' -and $pfL.estimateProject -eq 'shop-admin') 'không truyền cwd: lấy cwd từ lease của phiên'
    foreach ($sid in 'e21-a', 'e21-b') { [void](Remove-RgLease -SessionId $sid) }
    $pfD = Invoke-RgPreflight -Task build -SessionId 'e21-c' -SnapshotProvider { [pscustomobject]@{ snapshot = (New-TestSnap 0.8); table = @() } } -Cwd $pjA
    $logF = Join-Path (Initialize-RgHome) ('logs\rg-{0}.jsonl' -f (Get-Date -Format 'yyyyMMdd'))
    $noteL = @(Get-Content -LiteralPath $logF -Encoding UTF8 | Where-Object { $_ -match '"event":"preflight-note"' } | ForEach-Object { ConvertFrom-Json $_ })
    Assert ($pfD.decision -ne 'allow' -and $noteL.Count -ge 1 -and $noteL[-1].data.project -eq 'shop-admin' -and $noteL[-1].data.why -match 'Lần trước build' -and (ConvertTo-Json $noteL[-1] -Depth 5) -notmatch '[A-Za-z]:\\\\') 'preflight bị cản/cảnh báo ghi dòng nhật ký có lý do + tên dự án (không có đường dẫn) cho dòng thời gian'
    $nBefore = $noteL.Count
    [void](Invoke-RgPreflight -Task build -SessionId 'e21-c' -SnapshotProvider { [pscustomobject]@{ snapshot = (New-TestSnap 0.8); table = @() } } -Cwd $pjA)
    $noteL2 = @(Get-Content -LiteralPath $logF -Encoding UTF8 | Where-Object { $_ -match '"event":"preflight-note"' })
    Assert ($noteL2.Count -eq $nBefore) 'cùng một việc lặp trong 60 giây (vòng chờ defer) chỉ ghi nhật ký một lần'
    $hk = Invoke-RgHookEvent ([pscustomobject]@{ hook_event_name = 'PreToolUse'; session_id = 'e21-d'; tool_name = 'Bash'; tool_input = [pscustomobject]@{ command = 'npm run build' }; cwd = $pjA; tool_use_id = 't1' }) 'claude' $PID { [pscustomobject]@{ snapshot = (New-TestSnap 9.0); table = @() } }
    $rvK = @(Get-RgReservations | Where-Object { $_.sessionId -eq 'e21-d' })[0]
    Assert ($hk.action -eq 'preflight:build=allow' -and $rvK -and [double]$rvK.estimateGB -eq 3.9) 'hook PreToolUse truyền cwd của agent: giữ chỗ theo lịch sử dự án'
    $toolS = @($script:RgAgentTools | Where-Object { $_.name -eq 'preflight' })[0].inputSchema.properties
    Assert ($toolS.cwd -and $toolS.cwd.type -eq 'string') 'công cụ MCP preflight nhận cwd tuỳ chọn'


    # =====================================================================
    Write-Host "`n[E2.3] Vòng phản hồi khôi phục"
    $docs = Join-Path $work 'docs'; $docsSub = Join-Path $docs 'sub'; [void](New-Item -ItemType Directory -Force -Path $docsSub)
    $arcFile = Join-Path $docs 'bao-gia-q3.csv'; Set-Content -LiteralPath $arcFile -Value ('a,b,c' * 200) -Encoding UTF8
    $naE = New-RgArchive -Path $arcFile
    Assert ($naE.ok) 'tạo bản nén thử (New-RgArchive)'
    Add-RgArchiveRecord ([ordered]@{ id = 'e23arc000001'; zip = $naE.zip; original = $arcFile; kind = 'large-item'; isFile = $true; bytes = $naE.bytes; zipBytes = $naE.zipBytes; files = $naE.files; createdUtc = (Get-Date).ToUniversalTime().ToString('o') })
    Remove-Item -LiteralPath $arcFile -Force
    $clE = [pscustomobject]@{ clusterId = 'c1'; root = $docs; kind = 'document'; ext = 'csv'; count = 30; totalBytes = 90MB; ageDays = 200; reportOnly = $false; webCount = 0; protected = $false }
    $clOther = [pscustomobject]@{ clusterId = 'c2'; root = (Join-Path $work 'khac'); kind = 'document'; ext = 'csv'; count = 30; totalBytes = 90MB; ageDays = 200; reportOnly = $false; webCount = 0; protected = $false }
    Assert ((Get-RgRuleVerdict $clE $cfg).verdict -eq 'compress' -and (Get-RgRuleVerdict $clOther $cfg).verdict -eq 'compress') 'trước khi khôi phục: cụm csv cũ được đề xuất nén (cả hai thư mục)'
    [void](Restore-RgArchive 'e23arc000001')
    $fbE = @(Read-RgRestoreFeedback)
    Assert ((Test-Path -LiteralPath $arcFile) -and $fbE.Count -eq 1 -and $fbE[0].count -eq 1 -and $fbE[0].name -eq 'bao-gia-q3.csv' -and $fbE[0].folder -eq 'docs') 'khôi phục thật => ghi nhận phản hồi (thư mục + tên mục + số lần)'
    $vE = Get-RgRuleVerdict $clE $cfg; $vO = Get-RgRuleVerdict $clOther $cfg
    Assert ($vE.verdict -eq 'keep' -and $vE.reason -match 'đã khôi phục bao-gia-q3.csv từ bản nén ngày' -and $vE.reason -match 'không đề xuất nén ở đây nữa' -and $vO.verdict -eq 'compress') 'cụm ở thư mục đã khôi phục => giữ (nêu lý do); thư mục khác vẫn đề xuất nén'
    $clSub = $clE.PSObject.Copy(); $clSub.root = $docsSub; $clSub.clusterId = 'c3'
    Assert ((Get-RgRuleVerdict $clSub $cfg).verdict -eq 'keep') 'thư mục con của nơi đã khôi phục cũng không bị đề xuất nén'
    $sv = ConvertTo-RgSafeVerdicts @([pscustomobject]@{ clusterId = 'c1'; verdict = 'compress'; reason = 'agent nói nén'; confidence = 'high' }, [pscustomobject]@{ clusterId = 'c2'; verdict = 'compress'; reason = 'agent nói nén'; confidence = 'high' }) @($clE, $clOther) $cfg
    Assert (@($sv.verdicts | Where-Object { $_.clusterId -eq 'c1' })[0].verdict -eq 'keep' -and @($sv.verdicts | Where-Object { $_.clusterId -eq 'c2' })[0].verdict -eq 'compress') 'verdict AI cũng bị hạ về keep ở nơi đã khôi phục (agent không bỏ qua phản hồi)'
    Assert ((Find-RgRestoreFeedback $docs) -and (Find-RgRestoreFeedback (Join-Path $docs 'sub\x')) -and -not (Find-RgRestoreFeedback $work) -and (Find-RgRestoreFeedback $work -TwoWay) -and -not (Find-RgRestoreFeedback (Join-Path $work 'khac') -TwoWay)) 'khớp tiền tố: cụm một chiều, repo/mục lớn hai chiều (chứa nơi đã khôi phục), thư mục lạ không khớp'
    Assert (-not (Find-RgRestoreFeedback $docs -Now (Get-Date).AddDays(100))) 'phản hồi hết hiệu lực sau 90 ngày'
    $arcFile2 = Join-Path $docs 'bao-cao.csv'; Set-Content -LiteralPath $arcFile2 -Value 'x' -Encoding UTF8
    Add-RgRestoreFeedback ([pscustomobject]@{ original = $arcFile2; isFile = $true; kind = 'large-item' })
    $fbE2 = @(Read-RgRestoreFeedback)
    Assert ($fbE2.Count -eq 1 -and $fbE2[0].count -eq 2 -and $fbE2[0].name -eq 'bao-cao.csv') 'khôi phục lần hai ở cùng thư mục: cộng dồn, không tạo mục mới'
    $exSrc = Get-Content (Join-Path $root 'scripts\rg-extra.ps1') -Raw -Encoding UTF8
    Assert ($exSrc -match 'Find-RgRestoreFeedback \$repo -TwoWay' -and $exSrc -match 'Find-RgRestoreFeedback \$e\.FullName -TwoWay') 'ứng viên repo cũ / mục lớn bỏ qua nơi người dùng đã khôi phục'

    # =====================================================================
    Write-Host "`n[E2.2] Dòng thời gian một tuần"
    $nowT = Get-Date
    function Note($mins, $task, $dec, $proj) { [pscustomobject]@{ ts = $nowT.AddMinutes(-$mins).ToString('yyyy-MM-dd HH:mm:ss'); event = 'preflight-note'; data = [pscustomobject]@{ task = $task; decision = $dec; state = 'Restricted'; availRamGB = 1.1; estimateGB = 3.9; estimateSource = 'history'; project = $proj; why = "Lần trước build $proj lên 4,0 GB; máy đang còn 1,1 GB."; reasons = @('x') } } }
    $notesT = @((Note 120 'build' 'deny' 'shop-admin'), (Note 115 'build' 'deny' 'shop-admin'), (Note 1500 'test' 'warn' 'blog'), (Note 12000 'build' 'deny' 'cu'))
    function Jr($ago, $id, $phase, $action, $kind, $target, $bytes, $by) { $o = [ordered]@{ ts = $nowT.AddMinutes(-$ago).ToUniversalTime().ToString('o'); actionId = $id; phase = $phase; planId = 'plan-t' }; if ($phase -eq 'intent') { $o.action = $action; $o.kind = $kind; $o.target = $target; if ($by) { $o.extra = [ordered]@{ approvedBy = $by } } } else { $o.detail = ''; $o.bytes = [long]$bytes }; [pscustomobject]$o }
    $jrT = @((Jr 300 'a1' 'intent' 'delete' 'node_modules' 'x\a\node_modules' 0 'policy'), (Jr 299 'a1' 'done' '' '' '' 2GB ''), (Jr 200 'a2' 'intent' 'delete' 'cache-aged' 'x\cache' 0 'user'), (Jr 199 'a2' 'done' '' '' '' 1GB ''),
        (Jr 60 'r1' 'intent' 'restore' 'large-item' ('C:\Users\ai\docs\bao-gia-q3.xlsx') 0 ''), (Jr 59 'r1' 'done' '' '' '' 5MB ''), (Jr 30 'k1' 'intent' 'kill' 'process' 'pid 123' 0 ''), (Jr 29 'k1' 'done' '' '' '' 0 ''))
    $casesT = @([pscustomobject]@{ fingerprint = 'ram-leak|x'; status = 'đang theo dõi'; firstSeen = $nowT.AddHours(-30).ToString('yyyy-MM-dd HH:mm:ss'); resolvedAt = ''; latest = [pscustomobject]@{ summary = 'App x tăng RAM đều'; confidence = 'high'; dataSufficiency = [pscustomobject]@{ have = '12 ngày' } }; diagnoses = @(); treatments = @([pscustomobject]@{ when = $nowT.AddHours(-20).ToString('yyyy-MM-dd HH:mm:ss'); followUp = [pscustomobject]@{ dueLocal = '2026-12-05 10:00' } }) },
        [pscustomobject]@{ fingerprint = 'disk-filling|c'; status = 'khỏi'; firstSeen = $nowT.AddDays(-20).ToString('yyyy-MM-dd HH:mm:ss'); resolvedAt = $nowT.AddHours(-5).ToString('yyyy-MM-dd HH:mm:ss'); latest = [pscustomobject]@{ summary = 'Ổ C đầy dần'; confidence = 'medium' }; diagnoses = @([pscustomobject]@{ title = 'Ổ C đầy dần vì node_modules' }); treatments = @() })
    $tlE = @(Get-RgDayTimeline 7 $nowT $casesT $jrT $notesT)
    $kindsE = @($tlE | ForEach-Object { $_.kind })
    Assert (($kindsE -contains 'preflight') -and ($kindsE -contains 'cleanup') -and ($kindsE -contains 'restore') -and ($kindsE -contains 'kill') -and ($kindsE -contains 'case') -and ($kindsE -contains 'case-done') -and ($kindsE -contains 'treat')) 'dòng thời gian gồm preflight, dọn dẹp, khôi phục, tiến trình, ca bệnh (phát hiện / đã làm theo / đã khỏi)'
    $pfD = @($tlE | Where-Object { $_.kind -eq 'preflight' -and $_.text -match 'shop-admin' })
    Assert ($pfD.Count -eq 1 -and $pfD[0].n -eq 2 -and $pfD[0].text -match 'Agent định build shop-admin lúc máy đang chật, RAM còn 1,1 GB\. Đã chặn lại\. \(×2\)' -and $pfD[0].why -match 'Lần trước build shop-admin lên 4,0 GB') 'hai lần chặn liên tiếp gom thành một mục (×2), có lý do có nguồn'
    Assert (-not ($tlE | Where-Object { $_.text -match 'cu\b' -and $_.kind -eq 'preflight' }) -and @($tlE | Where-Object { $_.kind -eq 'preflight' }).Count -eq 2) 'sự kiện cũ hơn 7 ngày không vào dòng thời gian'
    $clP = @($tlE | Where-Object { $_.kind -eq 'cleanup' }); $clPol = @($clP | Where-Object { $_.text -match 'node_modules' })[0]; $clHum = @($clP | Where-Object { $_.text -match 'cache dev' })[0]
    Assert ($clPol.text -match 'Dọn 1 mục \(node_modules\)\. Lấy lại 2,0 GB' -and $clPol.why -match 'chính sách' -and $clHum.why -match 'Bạn đã duyệt') 'mục dọn dẹp nêu dung lượng lấy lại và vì sao (tự dọn theo chính sách / bạn duyệt)'
    $rsT = @($tlE | Where-Object { $_.kind -eq 'restore' })[0]
    Assert ($rsT.text -eq 'Bạn khôi phục bao-gia-q3.xlsx từ bản nén.' -and $rsT.why -match 'không đề xuất nén thư mục đó nữa' -and ($tlE | ConvertTo-Json -Depth 4) -notmatch 'C:\\\\Users') 'khôi phục chỉ hiện tên mục (không đường dẫn) kèm hệ quả cho các đề xuất sau'
    Assert ((@($tlE | ForEach-Object { $_.ts }) -join ',') -eq ((@($tlE | Sort-Object { $_.ts } -Descending | ForEach-Object { $_.ts })) -join ',') -and @($tlE | Where-Object { -not $_.why }).Count -eq 0) 'mới nhất trước; mọi mục đều có "vì sao"'
    Assert ((Get-RgDayHeadline $tlE $casesT) -eq 'Tuần này đã bảo agent chờ hoặc chặn 2 lần, 1 ca đang theo dõi.' -and (Get-RgDayHeadline @() @()) -match '^Máy ổn\. Tuần này Resource Guard chưa phải cản agent lần nào\.$') 'câu mở đầu: nói đúng số lần đã cản; máy ổn thì nói máy ổn'

    # =====================================================================
    Write-Host "`n[E5.1] Thẻ \"Resource Guard đã làm gì cho bạn\""
    $effT = [pscustomobject]@{ freedBytes = 3GB; items = 3; kills = 2; archives = 4; restores = 1; restoreRate = 0.25 }
    $vsT = Get-RgValueSummary 30 $nowT $casesT $effT
    $tid = @{}; foreach ($t in $vsT.tiles) { $tid[$t.id] = $t }
    Assert (@($vsT.tiles).Count -eq 5 -and $tid.freed.value -eq '3,0 GB' -and $tid.freed.note -match '3 mục' -and $tid.cases.value -eq '2' -and $tid.cases.note -match '1 ca đã khỏi' -and $tid.orphans.value -eq '2' -and $tid.restore.value -eq '25%' -and $tid.restore.note -match '1 khôi phục trên 4 lần nén') 'thẻ giá trị: GB lấy lại, ca đã phát hiện/khỏi, tiến trình mồ côi, tỉ lệ khôi phục (chỉ số đo được)'
    $vsE = Get-RgValueSummary 30 $nowT @() ([pscustomobject]@{ freedBytes = 0; items = 0; kills = 0; archives = 0; restores = 0; restoreRate = 0 })
    $tid0 = @{}; foreach ($t in $vsE.tiles) { $tid0[$t.id] = $t }
    Assert ($tid0.restore.value -eq '–' -and $tid0.restore.note -eq 'chưa nén lần nào' -and -not $tid0.restore.has -and -not $tid0.freed.has -and -not $tid0.cases.has -and $tid0.freed.value -eq '0 KB') 'chưa có dữ liệu: nói "chưa nén lần nào", không bịa tỉ lệ'
    Assert ((ConvertTo-Json $vsT -Depth 5) -notmatch '[A-Za-z]:\\\\') 'thẻ giá trị không chứa đường dẫn'


    # =====================================================================
    Write-Host "`n[E5.2] Chế độ demo (dữ liệu giả, thư mục tạm riêng)"
    $rgSrc = Get-Content (Join-Path $root 'rg.ps1') -Raw -Encoding UTF8
    Assert ($rgSrc -match "'demo'" -and $rgSrc -match 'rg-demo\.ps1' -and $rgSrc -match 'rg demo') 'rg demo được nối vào rg.ps1 (có trong ValidateSet, lệnh và phần chú thích)'
    $lsnD = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $lsnD.Start(); $portD = ([Net.IPEndPoint]$lsnD.LocalEndpoint).Port; $lsnD.Stop()
    $demoHome = Join-Path ([IO.Path]::GetTempPath()) ('rg-demo-t' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    $ptr = Join-Path $sandbox 'demo-pointer.txt'; $env:RG_DEMO_POINTER = $ptr
    $psExe = (Get-Process -Id $PID).Path; $demoScript = Join-Path $root 'scripts\rg-demo.ps1'
    $eapOld = $ErrorActionPreference; $ErrorActionPreference = 'Continue'   # stderr của lệnh con (cố ý lỗi) không được thành exception
    try {
        [void](& $psExe -NoProfile -ExecutionPolicy Bypass -File $demoScript -Disease 'khong-co' -Port $portD -NoOpen 2>&1 | Out-String)
        Assert ($LASTEXITCODE -ne 0 -and -not (Test-Path -LiteralPath $ptr)) 'bệnh không hợp lệ => lỗi, không tạo gì'
        [void](& $psExe -NoProfile -ExecutionPolicy Bypass -File $demoScript -Disease 'ram-leak' -Port $portD -NoOpen -DemoHome $demoHome 2>&1 | Out-String)
        $hdrD = @{ 'X-RG-Client' = 'ui' }; $baseD = "http://127.0.0.1:$portD"
        $setD = $null; for ($i = 0; $i -lt 40 -and -not $setD; $i++) { try { $setD = ConvertFrom-Json (Invoke-WebRequest -UseBasicParsing -Uri "$baseD/api/settings" -Headers $hdrD -TimeoutSec 5).Content } catch { Start-Sleep -Milliseconds 400 } }
        Assert ($setD -and $setD.demo -eq $true) 'server demo chạy, /api/settings báo demo = true (UI hiện biểu ngữ)'
        $dgD = ConvertFrom-Json (Invoke-WebRequest -UseBasicParsing -Uri "$baseD/api/diagnosis" -Headers $hdrD -TimeoutSec 10).Content
        Assert (@($dgD.findings | Where-Object { $_.id -eq 'ram-leak|leaky' }).Count -eq 1 -and $dgD.healthLine) 'demo nạp sẵn bệnh đã chọn: bộ dò thấy ram-leak trên dữ liệu giả'
        $csD = ConvertFrom-Json (Invoke-WebRequest -UseBasicParsing -Uri "$baseD/api/diagnosis/cases" -Headers $hdrD -TimeoutSec 10).Content
        Assert (@($csD.cases).Count -ge 1 -and $csD.digest.ready) 'demo có sẵn hồ sơ ca bệnh và bản tin tuần'
        $cfgD = Get-Content (Join-Path $demoHome 'home\config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $allRoots = @($cfgD.cleanup.workspaceRoots) + @($cfgD.cleanup.tempRoot) + @($cfgD.cleanup.cacheDirs.PSObject.Properties | ForEach-Object { $_.Value }) + @($cfgD.cleanup.largeItem.roots) + @($cfgD.cleanup.apps.roots) + @($cfgD.inventory.roots)
        Assert (@($allRoots | Where-Object { -not ([string]$_).StartsWith($demoHome, [StringComparison]::OrdinalIgnoreCase) }).Count -eq 0 -and $cfgD.scan.autoRefreshHours -eq 0 -and $cfgD.inventory.hiddenRoots.Count -eq 0) 'cấu hình demo chỉ trỏ vào thư mục giả trong thư mục demo (không quét/dọn dữ liệu thật), không tự quét ổ'
        Assert (-not (Test-Path -LiteralPath (Join-Path $home_ 'state\demo.json')) -and (Test-Path -LiteralPath (Join-Path $demoHome 'home\state\demo.json')) -and ([IO.File]::ReadAllText($ptr).Trim() -eq $demoHome)) 'dữ liệu demo nằm ở thư mục demo riêng; thư mục dữ liệu của test không bị đụng; con trỏ ghi đúng thư mục demo'
        [void](& $psExe -NoProfile -ExecutionPolicy Bypass -File $demoScript -Stop 2>&1 | Out-String)
        $stillUp = $false; try { [void](Invoke-WebRequest -UseBasicParsing -Uri "$baseD/api/settings" -Headers $hdrD -TimeoutSec 3); $stillUp = $true } catch { }
        Assert (-not $stillUp -and -not (Test-Path -LiteralPath $demoHome) -and -not (Test-Path -LiteralPath $ptr)) 'rg demo stop: dừng server demo, xoá thư mục demo và con trỏ'
        [IO.File]::WriteAllText($ptr, $work)
        [void](& $psExe -NoProfile -ExecutionPolicy Bypass -File $demoScript -Stop 2>&1 | Out-String)
        Assert ((Test-Path -LiteralPath $work) -and -not (Test-Path -LiteralPath $ptr)) 'an toàn: con trỏ trỏ vào thư mục không phải rg-demo-* thì KHÔNG xoá gì'
    }
    finally {
        $ErrorActionPreference = $eapOld
        Remove-Item Env:\RG_DEMO_POINTER -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $demoHome) { try { $ps2 = [IO.File]::Exists((Join-Path $demoHome 'home\state\server.json')); if ($ps2) { $sj = ConvertFrom-Json ([IO.File]::ReadAllText((Join-Path $demoHome 'home\state\server.json'))); & taskkill.exe /PID ([int]$sj.pid) /T /F 2>&1 | Out-Null }; Start-Sleep -Milliseconds 500; Remove-Item -LiteralPath $demoHome -Recurse -Force -ErrorAction SilentlyContinue } catch { } }
    }

    # =====================================================================
    Write-Host "`n[D3 job/API] Job chẩn đoán + API với provider CLI giả"
    $fakeCmd = Join-Path $sandbox 'fake-diag.cmd'
    $finalJson = '{"step":"final","tool":"","argsJson":"","title":"Ung dung leaky ro RAM","summary":"leaky giu RAM khong tra","hypotheses":[{"cause":"leaky khong tra bo nho","likelihood":"high","evidence":["ram-leak:leaky:e1"],"against":[]}],"adviceId":"restart-app","actionId":"","followUpMetric":"","followUpExpect":"","followUpWithinHours":0,"uncertainty":"Chua biet phien ban"}'
    [IO.File]::WriteAllText($fakeCmd, "@echo off`r`necho Ket qua: $finalJson`r`n", (New-Object Text.ASCIIEncoding))
    $cfgp = Join-Path $home_ 'config.json'; $cfgj = Get-Content $cfgp -Raw -Encoding UTF8 | ConvertFrom-Json
    $cfgj.agents.providers | Add-Member -NotePropertyName fakecli -NotePropertyValue ([pscustomobject]@{ label = 'CLI giả'; type = 'cli'; command = $fakeCmd; args = ''; parse = 'text' }) -Force
    Set-Content $cfgp (ConvertTo-Json $cfgj -Depth 10) -Encoding UTF8
    [void](Set-RgEvaluatorChoice 'fakecli')
    Assert ((Get-RgDiagnosisProvider).id -eq 'fakecli') 'người dùng đã chọn provider => chẩn đoán theo lựa chọn đó'
    foreach ($f0 in 'cases.json', 'diagnosis-usage.json', 'diagnose.progress.json') { Remove-Item -LiteralPath (Join-Path $state $f0) -Force -ErrorAction SilentlyContinue }
    [void](New-RgDiseaseFixture -Disease ram-leak -Now $realNow)
    $null = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'scripts\rg-findings.ps1') 2>&1 | Out-String
    $jc = @(Read-RgCases)
    Assert ($jc.Count -eq 1 -and $jc[0].fingerprint -eq $fpLeak -and $jc[0].diagnoses[0].source -eq 'template') 'job rg-findings.ps1 cập nhật hồ sơ ca (kèm chẩn đoán mẫu) mà không gọi AI'
    $fndSrc = Get-Content (Join-Path $root 'scripts\rg-findings.ps1') -Raw -Encoding UTF8
    $srvSrc2 = Get-Content (Join-Path $root 'scripts\rg-server.ps1') -Raw -Encoding UTF8
    Assert ($fndSrc -notmatch 'Invoke-RgDiagnosis|Invoke-RgLlmJson' -and $srvSrc2 -notmatch 'Invoke-RgDiagnosis' -and $watSrc -notmatch 'Invoke-RgDiagnosis|Invoke-RgLlmJson') 'chỉ job rg-diagnose.ps1 (người dùng bấm) gọi AI; tick, server và job dò không bao giờ gọi'
    $cfgD = ConvertFrom-Json (Get-Content (Join-Path $root 'config.default.json') -Raw -Encoding UTF8)
    Assert ($cfgD.diagnosis.maxCallsPerDay -eq 6 -and $cfgD.diagnosis.auto -eq $false) 'config.default.json: trần 6 lượt/ngày, auto = false'
    $lsn3 = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $lsn3.Start(); $port3 = ([Net.IPEndPoint]$lsn3.LocalEndpoint).Port; $lsn3.Stop()
    $base3 = "http://127.0.0.1:$port3"; $hdr3 = @{ 'X-RG-Client' = 'ui' }
    $srv3 = Start-Process (Get-Process -Id $PID).Path -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $root 'scripts\rg-server.ps1') + '"'), '-Port', $port3, '-NoOpen', '-NoToast' -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $sandbox 'srv3.out') -RedirectStandardError (Join-Path $sandbox 'srv3.err')
    function Call3([string]$Path) { try { $r = Invoke-WebRequest -UseBasicParsing -Uri "$base3$Path" -Headers $hdr3 -TimeoutSec 20; return [pscustomobject]@{ code = [int]$r.StatusCode; json = (ConvertFrom-Json $r.Content) } } catch { return [pscustomobject]@{ code = 0; json = $null } } }
    function Post3([string]$Path, $Body, $H = $hdr3) { try { $r = Invoke-WebRequest -UseBasicParsing -Uri "$base3$Path" -Method POST -Headers $H -Body (ConvertTo-Json $Body -Depth 5) -ContentType 'application/json' -TimeoutSec 30; return [pscustomobject]@{ code = [int]$r.StatusCode; json = (ConvertFrom-Json $r.Content) } } catch { $c = 0; try { $c = [int]$_.Exception.Response.StatusCode } catch { }; return [pscustomobject]@{ code = $c; json = $null } } }
    try {
        $up3 = $null; for ($i = 0; $i -lt 80 -and -not ($up3 -and $up3.code -eq 200); $i++) { Start-Sleep -Milliseconds 300; if ($srv3.HasExited) { break }; $up3 = Call3 '/api/state' }
        Assert ($up3 -and $up3.code -eq 200) 'server sandbox (D3) khởi động được'
        $cs = Call3 '/api/diagnosis/cases'
        Assert ($cs.code -eq 200 -and @($cs.json.cases).Count -eq 1 -and $cs.json.usage.maxCalls -eq 6 -and $cs.json.usage.calls -eq 0 -and $cs.json.provider.id -eq 'fakecli' -and -not $cs.json.provider.local) '/api/diagnosis/cases: hồ sơ ca + hạn mức AI + provider đang dùng'
        Assert ((Post3 '/api/diagnosis/ask' @{ id = $fpLeak } @{}).code -eq 403) 'POST ask thiếu X-RG-Client bị 403'
        Assert ((Post3 '/api/diagnosis/ask' @{ id = '../x' }).code -eq 400 -and (Post3 '/api/diagnosis/ask' @{ id = 'ram-leak|khong-co' }).code -eq 400) 'ask: id sai dạng hoặc không có ca => 400'
        $ask = Post3 '/api/diagnosis/ask' @{ id = $fpLeak }
        $cs2 = $null; for ($i = 0; $i -lt 90; $i++) { Start-Sleep -Milliseconds 700; $cs2 = Call3 '/api/diagnosis/cases'; if ($cs2.json.progress.status -in 'done', 'error') { break } }
        $cA = @($cs2.json.cases)[0]
        Assert ($ask.code -eq 200 -and $cs2.json.progress.status -eq 'done' -and $cs2.json.progress.source -eq 'ai' -and $cA.diagnoses[-1].source -eq 'ai' -and $cA.diagnoses[-1].hypotheses[0].evidence -contains 'ram-leak:leaky:e1' -and $cA.diagnoses[-1].prescription.adviceId -eq 'restart-app') 'người dùng bấm hỏi AI => job chạy, kết luận AI (qua bộ lọc) vào hồ sơ ca'
        Assert ($cs2.json.usage.calls -eq 1 -and $cA.lastAsk.ok -and $cA.status -eq 'đang theo dõi') 'lượt AI được tính và ca chuyển "đang theo dõi"'
        $tr = Post3 '/api/diagnosis/treat' @{ id = $fpLeak; adviceId = 'restart-app' }
        Assert ($tr.code -eq 200 -and $tr.json.status -eq 'đã kê đơn' -and (Post3 '/api/diagnosis/treat' @{ id = $fpLeak; adviceId = 'format-disk' }).code -eq 400) 'treat: ghi nhận đã làm theo (ca "đã kê đơn"); lời khuyên ngoài danh mục => 400'
        Assert ((Post3 '/api/diagnosis/cases' @{}).code -in 404, 405, 400) '/api/diagnosis/cases chỉ nhận GET'
        # D4: API hồ sơ dài hạn, ô hỏi, bản tin (và cấu trúc JSON lồng sâu không bị cắt)
        $csD = Call3 '/api/diagnosis/cases'; $cD = @($csD.json.cases)[0]
        $serD = @($cD.latest.evidence | Where-Object { $_.kind -eq 'series' })[0]
        Assert ($serD -and @($serD.points).Count -ge 3 -and $serD.points[0].t -and $null -ne $serD.points[0].v -and $cD.diagnoses[-1].hypotheses[0].evidence -is [array] -and @($csD.json.advice).Count -ge 10) 'API cases: points/evidence giữ cấu trúc mảng (không bị cắt độ sâu thành chuỗi) và kèm danh mục lời khuyên'
        $pr = Call3 '/api/health/profile?days=30'
        Assert ($pr.code -eq 200 -and $pr.json.days -eq 30 -and @($pr.json.ram).Count -ge 25 -and $pr.json.ram[0].idle -gt 0 -and $pr.json.free.C) 'GET /api/health/profile?days=30: chuỗi RAM + chỗ trống ổ'
        Assert ((Call3 '/api/health/profile?days=abc').json.days -eq 90) 'profile: days không hợp lệ => mặc định 90'
        Assert ((Post3 '/api/diagnosis/question' @{ q = 'RAM' } @{}).code -eq 403 -and (Post3 '/api/diagnosis/question' @{ q = 'ab' }).code -eq 400 -and (Post3 '/api/diagnosis/question' @{ q = ('x' * 301) }).code -eq 400) 'question: thiếu X-RG-Client => 403; quá ngắn/quá dài => 400'
        $qp = Post3 '/api/diagnosis/question' @{ q = 'Vi sao RAM cua toi day?' }
        $csQ = $null; for ($i = 0; $i -lt 90; $i++) { Start-Sleep -Milliseconds 700; $csQ = Call3 '/api/diagnosis/cases'; if ($csQ.json.ask.question -eq 'Vi sao RAM cua toi day?' -or ($csQ.json.progress.kind -eq 'question' -and $csQ.json.progress.status -eq 'error')) { break } }
        Assert ($qp.code -eq 200 -and $csQ.json.ask.question -eq 'Vi sao RAM cua toi day?' -and $csQ.json.ask.answer.title -and $csQ.json.ask.healthLine) 'question: job trả lời, lưu ask-last.json, API cases trả kèm câu trả lời'
        $dn = Post3 '/api/diagnosis/digest' @{ notify = $false }
        Assert ($dn.code -eq 200 -and $dn.json.settings.digestNotify -eq $false -and (Call3 '/api/diagnosis/cases').json.settings.digestNotify -eq $false) 'digest: tắt thông báo bản tin lưu vào cài đặt'
        Assert ((Post3 '/api/diagnosis/digest' @{ notify = $true } @{}).code -eq 403) 'digest: thiếu X-RG-Client => 403'
        $tlA = Call3 '/api/timeline?days=7'
        Assert ($tlA.code -eq 200 -and $tlA.json.headline -and $tlA.json.days -eq 7 -and @($tlA.json.value.tiles).Count -eq 5 -and $tlA.json.items -ne $null) 'GET /api/timeline: câu mở đầu + mục + thẻ giá trị'
        $efA = Call3 '/api/effect?days=30'
        Assert ($efA.code -eq 200 -and @($efA.json.restoreFeedback).Count -ge 1 -and $efA.json.restoreFeedback[0].folder -eq 'docs' -and $efA.json.restoreFeedbackDays -eq 90) 'GET /api/effect: kèm danh sách nơi Resource Guard không đề xuất nén nữa (phản hồi khôi phục)'
    }
    finally { if ($srv3 -and -not $srv3.HasExited) { try { & taskkill.exe /PID $srv3.Id /T /F 2>&1 | Out-Null } catch { } } }
}
finally {
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\AGENT_RESOURCE_HOME -ErrorAction SilentlyContinue
}
Write-Host ("`nKết quả (long): {0} pass, {1} fail" -f $script:pass, $script:fail)
Write-Host ("LONG-RESULT pass={0} fail={1}" -f $script:pass, $script:fail)
if ($script:fail -gt 0) { exit 1 }
exit 0
