# rg-demo-data.ps1 - sinh dữ liệu dài hạn GIẢ (rollup giờ/ngày, thay đổi hệ thống, lịch sử đĩa, đỉnh RAM tác vụ) có cài sẵn từng "bệnh" và một máy khoẻ.
# Dùng cho: chế độ demo (scripts\rg-demo.ps1, E5.2) và bộ test (tests\fixtures\Diseases.ps1 chỉ dot-source file này: Acceptance-Long.ps1, Eval-Diagnosis.ps1).
# Dot-source SAU rg-common.ps1. Ghi vào AGENT_RESOURCE_HOME hiện tại: luôn đặt biến này về thư mục tạm trước khi gọi.
#   New-RgDiseaseFixture -Disease healthy|ram-leak|ram-baseline-rise|wsl-holding|disk-filling|repeat-orphans|startup-junk|commit-pressure|build-heavier|av-during-build|uptime-growth|idle-cpu -Now <datetime> [-Days 45] [-Seed 7]
$script:RgFixtureDiseases = @('healthy', 'ram-leak', 'ram-baseline-rise', 'wsl-holding', 'disk-filling', 'repeat-orphans', 'startup-junk', 'commit-pressure', 'build-heavier', 'av-during-build', 'uptime-growth', 'idle-cpu')

function New-RgFixtureHour([datetime]$T, [double]$Used, $Procs, [double]$FreeC, [double]$FreeD, [double]$CommitP50 = 55, [double]$CommitMax = 58, [double]$CpuP50 = 10, [int]$HeavyN = 0, [int]$OrphN = 0, [double]$Uptime = 100000, [int]$Boots = 0) {
    $s5 = { param($m, $lo, $hi) [pscustomobject][ordered]@{ min = [math]::Round($m - $lo * 2, 2); p10 = [math]::Round($m - $lo, 2); p50 = [math]::Round($m, 2); p90 = [math]::Round($m + $hi, 2); max = [math]::Round($m + $hi * 2, 2) } }
    return [pscustomobject][ordered]@{
        v = 1; hour = $T.ToString('yyyy-MM-dd HH'); n = 240; totalRamGB = 16.0
        ram = (& $s5 $Used 0.3 0.4)
        commit = [pscustomobject][ordered]@{ min = $CommitP50 - 4; p10 = $CommitP50 - 2; p50 = $CommitP50; p90 = $CommitMax - 1; max = $CommitMax }
        cpu = [pscustomobject][ordered]@{ min = [math]::Max(0, $CpuP50 - 4); p10 = [math]::Max(0, $CpuP50 - 2); p50 = $CpuP50; p90 = $CpuP50 + 6; max = $CpuP50 + 12 }
        drives = @([pscustomobject][ordered]@{ drive = 'C'; totalGB = 200.0; freeMinGB = [math]::Round($FreeC - 0.1, 2); freeLastGB = [math]::Round($FreeC, 2) }, [pscustomobject][ordered]@{ drive = 'D'; totalGB = 300.0; freeMinGB = [math]::Round($FreeD - 0.1, 2); freeLastGB = [math]::Round($FreeD, 2) })
        procs = @($Procs); boots = $Boots; heavyN = $HeavyN; orphN = $OrphN; states = [pscustomobject][ordered]@{ Normal = 240; Caution = 0; Restricted = 0; Critical = 0 }; uptimeSec = $Uptime
    }
}

function New-RgDiseaseFixture {
    param([Parameter(Mandatory)][string]$Disease, [Parameter(Mandatory)][datetime]$Now, [int]$Days = 45, [int]$Seed = 7)
    if ($script:RgFixtureDiseases -notcontains $Disease) { throw "Bệnh giả không có: $Disease" }
    $rnd = New-Object Random($Seed)
    $N = { param($amp) ($rnd.NextDouble() * 2 - 1) * $amp }
    $curHour = $Now.Date.AddHours($Now.Hour)                 # giờ hiện tại (chưa trọn)
    $start = $Now.Date.AddDays(-$Days)
    $bootEvery = if ($Disease -eq 'uptime-growth') { 10 } else { 3 }
    $bootPoints = @(); for ($k = 1; $k -le 20; $k++) { $bootPoints += $curHour.AddDays(-$bootEvery * $k + $(if ($bootEvery -eq 3) { 0 } else { 0 })) }
    if ($bootEvery -eq 3) { $bootPoints = @(); for ($k = 0; $k -le 20; $k++) { $bootPoints += $curHour.AddDays(-2 - 3 * $k) } }
    $hours = New-Object Collections.ArrayList
    $shiftDay = $null; $shift = 0.0
    if ($Disease -eq 'ram-baseline-rise') { $shiftDay = $curHour.Date.AddDays(-12); $shift = 1.8 }
    if ($Disease -eq 'startup-junk') { $shiftDay = $curHour.Date.AddDays(-10); $shift = 0.6 }
    for ($t = $start; $t -lt $curHour; $t = $t.AddHours(1)) {
        $wk = $t.DayOfWeek -notin 'Saturday', 'Sunday'; $work = $wk -and $t.Hour -ge 9 -and $t.Hour -le 18; $night = $t.Hour -le 6
        $used = if ($night) { 6.0 } elseif ($work) { 9.0 } else { 7.5 }
        $used += (& $N 0.15)
        if ($shiftDay -and $t -ge $shiftDay) { $used += $shift }
        $cpu = if ($night) { 4.0 + (& $N 1) } elseif ($work) { 35.0 + (& $N 5) } else { 12.0 + (& $N 3) }
        $procs = @([pscustomobject][ordered]@{ name = 'node'; workload = 'dev|app'; n = 3; seen = 240; ramP50 = [math]::Round(900 + (& $N 40), 0); ramMax = 1000; cpuP50 = 3.0; cpuMax = 9.0 },
            [pscustomobject][ordered]@{ name = 'msedge'; workload = 'browser|msedge'; n = 11; seen = 240; ramP50 = [math]::Round(1200 + (& $N 80), 0); ramMax = 1400; cpuP50 = 2.0; cpuMax = 8.0 },
            [pscustomobject][ordered]@{ name = 'svchost'; workload = 'system|svchost'; n = 94; seen = 240; ramP50 = 1500; ramMax = 1600; cpuP50 = 1.0; cpuMax = 4.0 })
        $freeC = 100.0 + (& $N 0.3); $freeD = 214.0 + (& $N 0.2)
        $cm50 = 55.0 + (& $N 3); $cmax = $cm50 + 4
        $heavy = 0; $orph = 0; $up = 0.0; $boots = 0
        $lastBoot = ($bootPoints | Where-Object { $_ -le $t } | Sort-Object -Descending | Select-Object -First 1)
        if ($lastBoot) { $up = ($t - $lastBoot).TotalSeconds + 1800 } else { $up = 86400.0 * 2 + 1800 }
        if ($bootPoints -contains $t) { $boots = 1; $up = 1800 }
        $hoursAgo = ($curHour - $t).TotalHours; $daysAgo = ($curHour.Date - $t.Date).TotalDays
        switch ($Disease) {
            'ram-leak' { if ($hoursAgo -le 8) { $procs += [pscustomobject][ordered]@{ name = 'leaky'; workload = 'app|leaky'; n = 1; seen = 240; ramP50 = [math]::Round(500 + 120 * (8 - $hoursAgo) + (& $N 15), 0); ramMax = 1500; cpuP50 = 0.5; cpuMax = 3.0 } } }
            'wsl-holding' { if ($hoursAgo -le 4) { $procs += [pscustomobject][ordered]@{ name = 'vmmemWSL'; workload = 'unknown|vmmemwsl'; n = 1; seen = 240; ramP50 = 5200; ramMax = 5300; cpuP50 = 0.3; cpuMax = 1.0 }; $used += 5.2 } }
            'disk-filling' { if ($daysAgo -le 14) { $freeC = 100.0 - 3.0 * (14 - $daysAgo) + (& $N 0.3) } }
            'repeat-orphans' { if ($daysAgo -le 6 -and @(0, 2, 3, 5) -contains [int]$daysAgo -and $t.Hour -eq 15) { $orph = 4 } }
            'commit-pressure' { if ($hoursAgo -le 40 -and $t.Hour -ge 8 -and $t.Hour -le 17) { $cm50 = 82.0; $cmax = 94.0 + (& $N 1) } }
            'av-during-build' { if ($daysAgo -le 10 -and $wk -and $t.Hour -ge 10 -and $t.Hour -le 12) { $heavy = 6; $procs += [pscustomobject][ordered]@{ name = 'msmpeng'; workload = 'security|msmpeng'; n = 1; seen = 240; ramP50 = 250; ramMax = 300; cpuP50 = 25.0; cpuMax = 60.0 } } }
            'uptime-growth' { $dsb = ($t - $bootPoints[0]).TotalDays; if ($dsb -gt 0) { $used += 0.2 * [math]::Floor($dsb) } }
            'idle-cpu' { if ($daysAgo -le 2 -and $night) { $cpu = 45.0 + (& $N 3); $procs += [pscustomobject][ordered]@{ name = 'miner'; workload = 'unknown|miner'; n = 1; seen = 240; ramP50 = 400; ramMax = 450; cpuP50 = 40.0; cpuMax = 80.0 } } }
        }
        [void]$hours.Add((New-RgFixtureHour $t $used $procs $freeC $freeD $cm50 $cmax $cpu $heavy $orph $up $boots))
    }
    $state = Join-Path (Initialize-RgHome) 'state'
    foreach ($f in 'rollup-hour.jsonl', 'rollup-day.jsonl', 'changes.jsonl', 'disk-history.jsonl', 'task-peaks.json', 'proc-catalog.json', 'symptom-normal.json', 'findings.json') { Remove-Item -LiteralPath (Join-Path $state $f) -Force -ErrorAction SilentlyContinue }
    $hp = Join-Path $state 'rollup-hour.jsonl'
    [IO.File]::WriteAllText($hp, ((@($hours | ForEach-Object { ConvertTo-Json -InputObject $_ -Depth 8 -Compress }) -join [Environment]::NewLine) + [Environment]::NewLine), (New-Object Text.UTF8Encoding($false)))
    $byDay = $hours | Group-Object { $_.hour.Substring(0, 10) } | Sort-Object Name
    $dp = Join-Path $state 'rollup-day.jsonl'; $dl = New-Object Collections.ArrayList
    foreach ($g in $byDay) { [void]$dl.Add((ConvertTo-Json -InputObject (New-RgDayRollup @($g.Group) $g.Name ([pscustomobject]@{ sessions = 0; preflight = [pscustomobject]@{ allow = 0; warn = 0; defer = 0; deny = 0 } })) -Depth 8 -Compress)) }
    [IO.File]::WriteAllText($dp, (($dl -join [Environment]::NewLine) + [Environment]::NewLine), (New-Object Text.UTF8Encoding($false)))
    [void](Update-RgProcCatalog @($hours))
    $chg = New-Object Collections.ArrayList
    $ev = { param($ts, $kind, $name, $from, $to) [void]$chg.Add([pscustomobject][ordered]@{ v = 1; ts = $ts; kind = $kind; name = $name; from = $from; to = $to }) }
    foreach ($b in ($bootPoints | Where-Object { $_ -ge $start } | Sort-Object)) { & $ev $b.ToString('yyyy-MM-dd HH:mm:ss') 'boot' '' '' '' }
    if ($Disease -eq 'ram-baseline-rise') { & $ev ($shiftDay.AddHours(9).ToString('yyyy-MM-dd HH:mm:ss')) 'software-installed' 'BigApp' '' '3.1' }
    if ($Disease -eq 'startup-junk') { & $ev ($shiftDay.AddHours(9).ToString('yyyy-MM-dd HH:mm:ss')) 'startup-added' 'run:HelperX' '' '' }
    [IO.File]::WriteAllText((Join-Path $state 'changes.jsonl'), ((@($chg | Sort-Object ts | ForEach-Object { ConvertTo-Json -InputObject $_ -Compress }) -join [Environment]::NewLine) + [Environment]::NewLine), (New-Object Text.UTF8Encoding($false)))
    if ($Disease -eq 'disk-filling') {
        $a = $curHour.Date.AddDays(-14); $b = $curHour.Date.AddDays(-1)
        $rec = { param($d, $nm, $cache) ConvertTo-Json -InputObject ([ordered]@{ v = 1; ts = $d.AddHours(12).ToString('yyyy-MM-dd HH:mm:ss'); kind = 'breakdown'; drive = 'C'; usedBytes = 100GB; freeBytes = 50GB; byCat = [ordered]@{ node_modules = [long]$nm; cache = [long]$cache; system = 40GB } }) -Compress }
        Set-Content -LiteralPath (Join-Path $state 'disk-history.jsonl') -Value @((& $rec $a 10GB 2GB), (& $rec $b 40GB 6GB)) -Encoding UTF8
    }
    if ($Disease -eq 'build-heavier') {
        $s = @(); for ($i = 0; $i -lt 11; $i++) { $s += [ordered]@{ ts = $curHour.AddDays(-20 + $i * 2).ToString('yyyy-MM-dd HH:mm:ss'); peakGB = $(if ($i -ge 8) { 4.5 } else { [math]::Round(3.0 + (& $N 0.1), 2) }); durSec = 120 } }
        $store = [ordered]@{ v = 1; processedUntil = $curHour.ToString('yyyy-MM-dd HH:mm:ss'); pairs = [ordered]@{ 'shop-admin|build' = [ordered]@{ project = 'shop-admin'; task = 'build'; samples = $s } } }
        Set-Content -LiteralPath (Join-Path $state 'task-peaks.json') -Value (ConvertTo-Json -InputObject $store -Depth 6 -Compress) -Encoding UTF8
    }
    return [pscustomobject]@{ disease = $Disease; hours = $hours.Count; days = @($byDay).Count; now = $Now }
}
