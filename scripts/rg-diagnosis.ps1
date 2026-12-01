# rg-diagnosis.ps1 - ca bệnh, công cụ tra cứu, vòng chẩn đoán có AI và theo dõi sau điều trị (plan-experience D3). Dot-source từ rg-common.ps1; chỉ định nghĩa hàm.
# Nguyên tắc: bộ dò (rg-symptoms.ps1) giữ sự thật; AI chỉ ĐỀ XUẤT giả thuyết + đơn. Mọi kết quả AI đi qua ConvertTo-RgSafeDiagnosis (5 bộ lọc);
# lỗi/timeout/vượt trần/không có provider => chẩn đoán mẫu tất định (New-RgTemplateDiagnosis). Không hàm nào ở đây xoá file hay kết thúc tiến trình.
# Không bao giờ gọi trong tick: chỉ job rg-diagnose.ps1 / rg-findings.ps1 (ghi ca, không gọi AI) gọi các hàm này.

$script:RgCaseStatuses = @('mới', 'đang theo dõi', 'đã kê đơn', 'khỏi', 'tái phát', 'người dùng bảo bình thường')
$script:RgCaseResolveRuns = 3          # số lượt dò liên tiếp không thấy => khỏi (3 x 15 phút)
$script:RgCaseKeepDays = 180
$script:RgDiagMetricRx = '^(ram|commit|cpu|orphans|proc_ram:[A-Za-z0-9._ -]{1,40}|disk_used:[A-Za-z])$'

function Get-RgDiagCfg {
    $d = [ordered]@{ maxCallsPerDay = 6; maxToolSteps = 6; maxBudgetUsd = 0.3; maxCostUsdPerDay = 2.0; timeoutSec = 120; cacheHours = 24; auto = $false }
    try { $c = (Get-RgConfig).diagnosis; if ($c) { foreach ($k in @($d.Keys)) { if ($c.PSObject.Properties[$k] -and $null -ne $c.$k) { $d[$k] = $c.$k } } } } catch { }
    return [pscustomobject]$d
}

# ---------- Mẫu chẩn đoán tất định (chạy được khi không có AI) ----------

function Get-RgDiagTemplate([string]$Detector) {
    $t = @{
        'ram-leak'          = @{ title = 'Một ứng dụng đang rò RAM'; cause = 'Ứng dụng giữ lại bộ nhớ và không trả lại (rò RAM)'; metric = 'proc_ram:{subject}'; expect = 'giảm'; hours = 24 }
        'ram-baseline-rise' = @{ title = 'Nền RAM của máy cao hơn trước'; cause = 'Có phần mềm hoặc mục tự khởi động mới giữ thêm RAM thường trực'; metric = 'ram'; expect = 'về nền'; hours = 72 }
        'wsl-holding'       = @{ title = 'WSL/Docker đang giữ RAM'; cause = 'Máy ảo WSL giữ bộ nhớ đã cấp dù không còn việc để làm'; metric = 'ram'; expect = 'giảm'; hours = 6 }
        'disk-filling'      = @{ title = 'Ổ đĩa đang đầy dần'; cause = 'Một nhóm tệp (build, cache) lớn lên đều mỗi ngày'; metric = 'disk_used:{drive}'; expect = 'giảm'; hours = 48 }
        'repeat-orphans'    = @{ title = 'Agent để sót tiến trình sau phiên'; cause = 'Phiên agent kết thúc mà tiến trình con vẫn chạy'; metric = 'orphans'; expect = 'giảm'; hours = 72 }
        'startup-junk'      = @{ title = 'Mục tự khởi động mới làm nền RAM tăng'; cause = 'Mục tự khởi động mới giữ RAM từ lúc bật máy'; metric = 'ram'; expect = 'giảm'; hours = 72 }
        'commit-pressure'   = @{ title = 'Bộ nhớ cam kết gần đầy'; cause = 'Tổng bộ nhớ các ứng dụng đã xin gần chạm trần tệp hoán đổi'; metric = 'commit'; expect = 'giảm'; hours = 24 }
        'build-heavier'     = @{ title = 'Build cần nhiều RAM hơn trước'; cause = 'Dự án hoặc công cụ build dùng thêm RAM so với các lần trước'; metric = 'ram'; expect = 'không tăng'; hours = 72 }
        'av-during-build'   = @{ title = 'Diệt virus hoặc lập chỉ mục quét lúc build'; cause = 'Phần mềm bảo mật hoặc lập chỉ mục quét thư mục dự án khi build'; metric = 'cpu'; expect = 'giảm'; hours = 72 }
        'uptime-growth'     = @{ title = 'Máy chạy lâu và phình dần'; cause = 'Bộ nhớ nền tăng dần kể từ lần khởi động cuối'; metric = 'ram'; expect = 'giảm'; hours = 24 }
        'idle-cpu'          = @{ title = 'CPU nền cao lúc máy rảnh'; cause = 'Có tiến trình chiếm CPU vào giờ máy thường rảnh'; metric = 'cpu'; expect = 'giảm'; hours = 24 }
        'ask'               = @{ title = 'Tình trạng máy hiện tại'; cause = 'Tổng hợp các điều bộ dò đang thấy'; metric = ''; expect = ''; hours = 0 }
        'io-errors'         = @{ title = 'Resource Guard không ghi được dữ liệu'; cause = 'Ổ đĩa đầy, bị khoá hoặc có vấn đề khi ghi'; metric = ''; expect = ''; hours = 0 }
    }
    if ($t.ContainsKey($Detector)) { return $t[$Detector] }
    return @{ title = 'Có điều đáng chú ý'; cause = 'Chưa rõ nguyên nhân'; metric = ''; expect = ''; hours = 0 }
}

function Get-RgFollowUpMetric($Finding) {
    $tp = Get-RgDiagTemplate ([string]$Finding.detector)
    $m = [string]$tp.metric
    if (-not $m) { return $null }
    $drive = 'C'; if ([string]$Finding.subject -match '^disk:([A-Za-z])$') { $drive = $Matches[1].ToUpperInvariant() }
    $m = $m.Replace('{subject}', [string]$Finding.subject).Replace('{drive}', $drive)
    if ($m -notmatch $script:RgDiagMetricRx) { return $null }
    return [pscustomobject][ordered]@{ metric = $m; expect = [string]$tp.expect; withinHours = [int]$tp.hours }
}

function New-RgTemplateDiagnosis($Finding, [string]$Reason = '') {
    $tp = Get-RgDiagTemplate ([string]$Finding.detector)
    $evIds = @($Finding.evidence | ForEach-Object { [string]$_.id })
    $lik = switch ([string]$Finding.confidence) { 'high' { 'high' } 'medium' { 'medium' } default { 'low' } }
    $adv = $null; if (@($Finding.advice).Count -gt 0) { $adv = [string]@($Finding.advice)[0] }
    return [pscustomobject][ordered]@{
        ts = (Get-RgStampLocal); source = 'template'; reason = $Reason; cacheKey = ''
        title = [string]$tp.title; summary = [string]$Finding.summary
        hypotheses = @([pscustomobject][ordered]@{ cause = [string]$tp.cause; likelihood = $lik; evidence = $evIds; against = @() })
        prescription = [pscustomobject][ordered]@{ actionId = $null; adviceId = $adv }
        followUp = (Get-RgFollowUpMetric $Finding)
        uncertainty = 'Đây là kết luận tự động từ số đo; chưa có AI xem xét thêm.'
        provider = ''; model = ''; steps = 0; filtered = [pscustomobject][ordered]@{ hypotheses = 0; numbers = 0; action = 0; advice = 0; sanitized = 0 }
    }
}

# ---------- D3.1 Hồ sơ ca bệnh ----------

function Get-RgCasesPath { return (Get-RgStatePath 'cases.json') }
function Read-RgCases {
    $p = Get-RgCasesPath
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    try { $j = ConvertFrom-Json (Read-RgFileShared $p); return @($j.cases | ForEach-Object { $_ }) } catch { return @() }
}
function Save-RgCases($Cases) {
    Write-RgFileAtomic (Get-RgCasesPath) (ConvertTo-Json -InputObject ([ordered]@{ v = 1; cases = @($Cases) }) -Depth 10 -Compress)
}
function New-RgCase($Finding, [string]$Now) {
    return [pscustomobject][ordered]@{
        v = 1; fingerprint = [string]$Finding.id; detector = [string]$Finding.detector; subject = [string]$Finding.subject
        status = 'mới'; severity = [string]$Finding.severity; peakSeverity = [string]$Finding.severity
        firstSeen = $Now; lastSeen = $Now; since = [string]$Finding.since; occurrences = 1; absentRuns = 0; resolvedAt = ''
        latest = $Finding; snapshots = @(); diagnoses = @((New-RgTemplateDiagnosis $Finding)); treatments = @()
    }
}

# Gộp kết quả một lượt dò (Get-RgFindings) vào hồ sơ. Một ca = một fingerprint (detector|subject): tái phát gộp vào ca cũ, không tạo ca mới.
# Vòng đời: mới -> đang theo dõi -> đã kê đơn -> khỏi (vắng 3 lượt liền) -> tái phát; "người dùng bảo bình thường" theo danh sách dismissed.
function Merge-RgCases($Existing, $Res, $Now) {
    $stamp = Get-RgStampLocal $Now
    $cases = @{}; foreach ($c in @($Existing)) { $cases[[string]$c.fingerprint] = $c }
    $active = @{}; foreach ($f in @($Res.findings)) { $active[[string]$f.id] = $f }
    $dism = @{}; foreach ($d in @($Res.dismissed)) { $dism[[string]$d] = $true }
    foreach ($id in @($active.Keys)) {
        $f = $active[$id]
        if (-not $cases.ContainsKey($id)) { $cases[$id] = New-RgCase $f $stamp; continue }
        $c = $cases[$id]
        $prevSev = [string]$c.severity
        $c.lastSeen = $stamp; $c.absentRuns = 0; $c.severity = [string]$f.severity; $c.latest = $f
        if ((Get-RgSeverityRank $f.severity) -gt (Get-RgSeverityRank ([string]$c.peakSeverity))) { $c.peakSeverity = [string]$f.severity }
        switch ([string]$c.status) {
            'khỏi' { $c.status = 'tái phát'; $c.occurrences = [int]$c.occurrences + 1; $c.resolvedAt = '' }
            'người dùng bảo bình thường' { $c.status = $(if (@($c.diagnoses).Count -gt 0) { 'đang theo dõi' } else { 'mới' }) }
            'mới' { if (@($c.diagnoses).Count -gt 0) { $c.status = 'đang theo dõi' } }
        }
        $last = @($c.snapshots | Select-Object -Last 1)[0]
        $age = 99999.0; if ($last) { try { $age = ($Now - [datetime][string]$last.ts).TotalHours } catch { } }
        if (-not $last -or [string]$last.severity -ne [string]$f.severity -or $age -ge 24) {
            $c.snapshots = @(@($c.snapshots) + [pscustomobject][ordered]@{ ts = $stamp; severity = [string]$f.severity; summary = [string]$f.summary } | Select-Object -Last 8)
        }
    }
    foreach ($id in @($cases.Keys)) {
        if ($active.ContainsKey($id)) { continue }
        $c = $cases[$id]
        if ($dism.ContainsKey($id)) { if ([string]$c.status -ne 'khỏi') { $c.status = 'người dùng bảo bình thường' }; continue }
        if (@('mới', 'đang theo dõi', 'đã kê đơn', 'tái phát') -contains [string]$c.status) {
            $c.absentRuns = [int]$c.absentRuns + 1
            if ([int]$c.absentRuns -ge $script:RgCaseResolveRuns) {
                $c.status = 'khỏi'; $c.resolvedAt = $stamp
                foreach ($t in @($c.treatments)) { if (-not [string]$t.outcome -and -not [string]$t.followUp.metric) { $t.outcome = 'khỏi' } }
            }
        }
    }
    $cut = $Now.AddDays(-$script:RgCaseKeepDays).ToString('yyyy-MM-dd')
    $out = @($cases.Values | Where-Object { -not ([string]$_.status -eq 'khỏi' -and [string]$_.resolvedAt -and ([string]$_.resolvedAt).Substring(0, 10) -lt $cut) } | Sort-Object { [string]$_.firstSeen } | Select-Object -Last 200)
    return $out
}

# Đọc-sửa-ghi hồ sơ dưới mutex (job dò, job chẩn đoán và API có thể chạm cùng lúc).
function Use-RgCasesLock([scriptblock]$LockedBody) {
    $mx = New-Object Threading.Mutex($false, 'Local\ResourceGuardCases'); $held = $false
    try {
        try { $held = $mx.WaitOne(8000) } catch [Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'Không khoá được hồ sơ ca bệnh (đang bận).' }
        return (& $LockedBody)
    } finally { if ($held) { try { $mx.ReleaseMutex() } catch { } }; $mx.Dispose() }
}
function Update-RgCases($Res, $Now = $null, [switch]$NoSave) {
    if ($null -eq $Now) { $Now = Get-Date }
    return (Use-RgCasesLock {
            $merged = @(Merge-RgCases @(Read-RgCases) $Res $Now)
            if (-not $NoSave) { Save-RgCases $merged }
            $merged
        })
}

# ---------- D3.2 Công cụ tra cứu (chỉ đọc, tất định, mỗi kết quả <= 4 KB) ----------

$script:RgDiagToolDocs = [ordered]@{
    series       = 'series(metric, from, to, step): metric = ram|cpu|commit|orphans|free:<ổ>|disk_used:<ổ>; from/to dạng yyyy-MM-dd hoặc yyyy-MM-dd HH; step = hour|day'
    proc_series  = 'proc_series(name, from, to, step): RAM (MB) và CPU tối đa của một tiến trình theo giờ/ngày'
    proc_new     = 'proc_new(since): tiến trình lần đầu xuất hiện từ ngày since (yyyy-MM-dd)'
    changes      = 'changes(from, to): cài/gỡ phần mềm, mục tự khởi động, khởi động máy, đổi policy'
    compare      = 'compare(metric, aFrom, aTo, bFrom, bTo): trung vị/p90/tối đa của metric ở hai khoảng'
    task_peaks   = 'task_peaks(project, task): đỉnh RAM mỗi lần build/test của dự án (cả hai đều có thể bỏ trống)'
    leases       = 'leases(from, to): các phiên agent đã chạy (tên dự án, loại việc, giờ bắt đầu/kết thúc)'
    case_history = 'case_history(fingerprint): chẩn đoán và đơn đã kê trước đây của ca này, kết quả ra sao'
}

function Select-RgEven($Arr, [int]$N) {
    $a = @($Arr); if ($a.Count -le $N -or $N -lt 2) { if ($N -lt 2 -and $a.Count -gt 1) { return @($a[0]) }; return $a }
    $o = @(); for ($i = 0; $i -lt $N; $i++) { $o += $a[[int][math]::Round($i * ($a.Count - 1) / ($N - 1))] }
    return $o
}
# Thu nhỏ kết quả công cụ tới <= $Max byte UTF-8: giảm đều các mảng points/items/samples/rows, đánh dấu truncated.
function Limit-RgToolResult($Obj, [int]$Max = 4096) {
    $enc = [Text.Encoding]::UTF8
    $json = ConvertTo-Json -InputObject $Obj -Depth 6 -Compress
    $guard = 0
    while ($enc.GetByteCount($json) -gt $Max -and $guard -lt 16) {
        $guard++; $shrunk = $false
        foreach ($k in @('points', 'items', 'samples', 'rows')) {
            if ($Obj.Contains($k) -and @($Obj[$k]).Count -gt 1) {
                if (-not $Obj.Contains('truncated')) { $Obj['truncated'] = $true; $Obj['totalRows'] = @($Obj[$k]).Count }
                $Obj[$k] = @(Select-RgEven $Obj[$k] ([math]::Max(1, [int][math]::Floor(@($Obj[$k]).Count * 0.6)))); $shrunk = $true
            }
        }
        if (-not $shrunk) { return [ordered]@{ error = 'Kết quả quá lớn, hãy thu hẹp khoảng thời gian.' } }
        $json = ConvertTo-Json -InputObject $Obj -Depth 6 -Compress
    }
    return $Obj
}

function ConvertTo-RgRangeKey([string]$S, [string]$Step, [bool]$IsEnd) {
    $s = ([string]$S).Trim()
    if ($s -notmatch '^(\d{4}-\d{2}-\d{2})(?:[ T](\d{2}))?') { return $null }
    $day = $Matches[1]; $hh = $Matches[2]
    try { [void][datetime]::ParseExact($day, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) } catch { return $null }
    if ($Step -eq 'day') { return $day }
    if (-not $hh) { $hh = $(if ($IsEnd) { '23' } else { '00' }) }
    return "$day $hh"
}

# Điểm số của một metric theo giờ hoặc ngày từ rollup trong $Ctx. Trả mảng { t; v; (max) }.
function Get-RgMetricPoints($Ctx, [string]$Metric, [string]$Step = 'hour') {
    $recs = @($(if ($Step -eq 'day') { $Ctx.days } else { $Ctx.hours }))
    $key = $(if ($Step -eq 'day') { 'day' } else { 'hour' })
    $pts = @()
    foreach ($r in $recs) {
        $t = [string]$r.$key; $v = $null; $mx = $null
        if ($Metric -eq 'ram') { if ($r.ram) { $v = [double]$r.ram.p50; $mx = [double]$r.ram.max } }
        elseif ($Metric -eq 'cpu') { if ($r.cpu) { $v = [double]$r.cpu.p50; $mx = [double]$r.cpu.max } }
        elseif ($Metric -eq 'commit') { if ($r.commit) { $v = [double]$r.commit.p50; $mx = $(if ($null -ne $r.commit.max) { [double]$r.commit.max } else { $null }) } }
        elseif ($Metric -eq 'orphans') { $v = [double]$r.orphN }
        elseif ($Metric -match '^free:([A-Za-z])$') { $dr = @($r.drives | Where-Object { [string]$_.drive -eq $Matches[1].ToUpperInvariant() })[0]; if ($dr) { $v = [double]$dr.freeLastGB; $mx = [double]$dr.freeMinGB } }
        elseif ($Metric -match '^disk_used:([A-Za-z])$') { $dr = @($r.drives | Where-Object { [string]$_.drive -eq $Matches[1].ToUpperInvariant() })[0]; if ($dr) { $v = [math]::Round([double]$dr.totalGB - [double]$dr.freeLastGB, 2) } }
        elseif ($Metric -match '^proc_ram:(.+)$') { $nm = $Matches[1]; $p = @($r.procs | Where-Object { [string]$_.name -ieq $nm })[0]; $v = $(if ($p) { [double]$p.ramP50 } else { 0.0 }); if ($p) { $mx = [double]$p.ramMax } }
        else { return @() }
        if ($null -ne $v) { $o = [ordered]@{ t = $t; v = [math]::Round($v, 2) }; if ($null -ne $mx) { $o.max = [math]::Round($mx, 2) }; $pts += [pscustomobject]$o }
    }
    return $pts
}
function Get-RgToolArg($A, [string]$Name) {
    if ($null -eq $A) { return '' }
    if ($A -is [System.Collections.IDictionary]) { if ($A.Contains($Name)) { return [string]$A[$Name] }; return '' }
    if ($A.PSObject.Properties[$Name]) { return [string]$A.$Name }
    return ''
}
function Get-RgStatBlock($Pts) {
    $v = @($Pts | ForEach-Object { [double]$_.v } | Sort-Object)
    if ($v.Count -eq 0) { return $null }
    return [ordered]@{ n = $v.Count; median = [math]::Round((Get-RgMedian $v), 2); p90 = [math]::Round((Get-RgPercentile $v 90), 2); max = [math]::Round($v[$v.Count - 1], 2) }
}

# Chạy một công cụ. Luôn trả { ok; tool; result | error }; không bao giờ ném lỗi (lỗi đưa lại cho AI để thử lại).
function Invoke-RgDiagTool($Ctx, [string]$Tool, $A, $Cases = $null) {
    $fail = { param($m) [pscustomobject]@{ ok = $false; tool = $Tool; error = $m } }
    try {
        switch ($Tool) {
            'series' {
                $m = Get-RgToolArg $A 'metric'; $step = Get-RgToolArg $A 'step'; if (-not $step) { $step = 'hour' }
                if ($step -notin 'hour', 'day') { return (& $fail 'step phải là hour hoặc day') }
                if ($m -notmatch '^(ram|cpu|commit|orphans|free:[A-Za-z]|disk_used:[A-Za-z])$') { return (& $fail 'metric không hợp lệ (ram|cpu|commit|orphans|free:<ổ>|disk_used:<ổ>)') }
                $f = ConvertTo-RgRangeKey (Get-RgToolArg $A 'from') $step $false; $t = ConvertTo-RgRangeKey (Get-RgToolArg $A 'to') $step $true
                if (-not $f -or -not $t) { return (& $fail 'from/to phải có dạng yyyy-MM-dd hoặc yyyy-MM-dd HH') }
                if ($step -eq 'hour' -and ([datetime]$t.Substring(0, 10) - [datetime]$f.Substring(0, 10)).TotalDays -gt 14) { return (& $fail 'Khoảng theo giờ tối đa 14 ngày; dùng step=day cho khoảng dài hơn') }
                $pts = @(Get-RgMetricPoints $Ctx $m $step | Where-Object { [string]::CompareOrdinal([string]$_.t, $f) -ge 0 -and [string]::CompareOrdinal([string]$_.t, $t) -le 0 })
                $unit = switch -Regex ($m) { '^(ram|free|disk_used)' { 'GB' } '^(cpu|commit)$' { '%' } default { '' } }
                $res = [ordered]@{ metric = $m; step = $step; unit = $unit; points = @($pts) }
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult $res) }
            }
            'proc_series' {
                $nm = Get-RgToolArg $A 'name'; $step = Get-RgToolArg $A 'step'; if (-not $step) { $step = 'hour' }
                if ($nm -notmatch '^[A-Za-z0-9._ -]{1,40}$') { return (& $fail 'name không hợp lệ') }
                if ($step -notin 'hour', 'day') { return (& $fail 'step phải là hour hoặc day') }
                $f = ConvertTo-RgRangeKey (Get-RgToolArg $A 'from') $step $false; $t = ConvertTo-RgRangeKey (Get-RgToolArg $A 'to') $step $true
                if (-not $f -or -not $t) { return (& $fail 'from/to phải có dạng yyyy-MM-dd hoặc yyyy-MM-dd HH') }
                if ($step -eq 'hour' -and ([datetime]$t.Substring(0, 10) - [datetime]$f.Substring(0, 10)).TotalDays -gt 14) { return (& $fail 'Khoảng theo giờ tối đa 14 ngày; dùng step=day') }
                $key = $(if ($step -eq 'day') { 'day' } else { 'hour' }); $pts = @()
                foreach ($r in @($(if ($step -eq 'day') { $Ctx.days } else { $Ctx.hours }))) {
                    $tk = [string]$r.$key; if ([string]::CompareOrdinal($tk, $f) -lt 0 -or [string]::CompareOrdinal($tk, $t) -gt 0) { continue }
                    $p = @($r.procs | Where-Object { [string]$_.name -ieq $nm })[0]
                    if ($p) { $pts += [pscustomobject][ordered]@{ t = $tk; ramMB = [double]$p.ramP50; ramMaxMB = [double]$p.ramMax; cpuMax = [double]$p.cpuMax } }
                }
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult ([ordered]@{ name = $nm; step = $step; points = @($pts) })) }
            }
            'proc_new' {
                $since = Get-RgToolArg $A 'since'
                if ($since -notmatch '^\d{4}-\d{2}-\d{2}') { return (& $fail 'since phải có dạng yyyy-MM-dd') }
                $since = $since.Substring(0, 10); $items = @()
                if ($Ctx.catalog -and $Ctx.catalog.procs) {
                    $items = @($Ctx.catalog.procs.PSObject.Properties | ForEach-Object { $_.Value } | Where-Object { $_.firstSeen -and ([string]$_.firstSeen).Substring(0, 10) -ge $since } | Sort-Object { [double]$_.maxRamMB } -Descending | Select-Object -First 15 | ForEach-Object { [pscustomobject][ordered]@{ name = [string]$_.name; workload = [string]$_.workload; firstSeen = [string]$_.firstSeen; days = [int]$_.days; maxRamMB = [double]$_.maxRamMB } })
                }
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult ([ordered]@{ since = $since; items = @($items) })) }
            }
            'changes' {
                $f = ConvertTo-RgRangeKey (Get-RgToolArg $A 'from') 'day' $false; $t = ConvertTo-RgRangeKey (Get-RgToolArg $A 'to') 'day' $true
                if (-not $f -or -not $t) { return (& $fail 'from/to phải có dạng yyyy-MM-dd') }
                $items = @($Ctx.changes | Where-Object { $d = ([string]$_.ts).Substring(0, 10); $d -ge $f -and $d -le $t } | Select-Object -First 40 | ForEach-Object { [pscustomobject][ordered]@{ ts = [string]$_.ts; kind = [string]$_.kind; name = [string]$_.name; from = [string]$_.from; to = [string]$_.to } })
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult ([ordered]@{ from = $f; to = $t; items = @($items) })) }
            }
            'compare' {
                $m = Get-RgToolArg $A 'metric'
                if ($m -notmatch '^(ram|cpu|commit|orphans|free:[A-Za-z]|disk_used:[A-Za-z]|proc_ram:[A-Za-z0-9._ -]{1,40})$') { return (& $fail 'metric không hợp lệ') }
                $af = ConvertTo-RgRangeKey (Get-RgToolArg $A 'aFrom') 'day' $false; $at = ConvertTo-RgRangeKey (Get-RgToolArg $A 'aTo') 'day' $true
                $bf = ConvertTo-RgRangeKey (Get-RgToolArg $A 'bFrom') 'day' $false; $bt = ConvertTo-RgRangeKey (Get-RgToolArg $A 'bTo') 'day' $true
                if (-not $af -or -not $at -or -not $bf -or -not $bt) { return (& $fail 'aFrom/aTo/bFrom/bTo phải có dạng yyyy-MM-dd') }
                $hp = @(Get-RgMetricPoints $Ctx $m 'hour'); $dp = @(Get-RgMetricPoints $Ctx $m 'day')
                $sel = { param($f, $t) $a = @($hp | Where-Object { ([string]$_.t).Substring(0, 10) -ge $f -and ([string]$_.t).Substring(0, 10) -le $t }); if ($a.Count -lt 3) { $a = @($dp | Where-Object { [string]$_.t -ge $f -and [string]$_.t -le $t }) }; $a }
                $A1 = Get-RgStatBlock (& $sel $af $at); $B1 = Get-RgStatBlock (& $sel $bf $bt)
                $res = [ordered]@{ metric = $m; a = $A1; b = $B1 }
                if ($A1 -and $B1) { $res.deltaMedian = [math]::Round($B1.median - $A1.median, 2) }
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult $res) }
            }
            'task_peaks' {
                $proj = (Get-RgToolArg $A 'project').ToLowerInvariant(); $task = (Get-RgToolArg $A 'task').ToLowerInvariant(); $items = @()
                if ($Ctx.taskPeaks -and $Ctx.taskPeaks.pairs) {
                    foreach ($pp in @($Ctx.taskPeaks.pairs.PSObject.Properties)) {
                        $v = $pp.Value
                        if ($proj -and ([string]$v.project).ToLowerInvariant() -ne $proj) { continue }
                        if ($task -and ([string]$v.task).ToLowerInvariant() -ne $task) { continue }
                        $s = @($v.samples | ForEach-Object { $_ }); if ($s.Count -eq 0) { continue }
                        $peaks = @($s | ForEach-Object { [double]$_.peakGB })
                        $items += [pscustomobject][ordered]@{ project = [string]$v.project; task = [string]$v.task; n = $s.Count; medianGB = [math]::Round((Get-RgMedian $peaks), 2); last3MedianGB = [math]::Round((Get-RgMedian @($peaks | Select-Object -Last 3)), 2); recent = @($s | Select-Object -Last 6 | ForEach-Object { [pscustomobject][ordered]@{ ts = [string]$_.ts; peakGB = [double]$_.peakGB } }) }
                    }
                }
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult ([ordered]@{ items = @($items | Select-Object -First 8) })) }
            }
            'leases' {
                $f = ConvertTo-RgRangeKey (Get-RgToolArg $A 'from') 'day' $false; $t = ConvertTo-RgRangeKey (Get-RgToolArg $A 'to') 'day' $true
                if (-not $f -or -not $t) { return (& $fail 'from/to phải có dạng yyyy-MM-dd') }
                $items = @(Read-RgJsonl (Get-RgStatePath 'task-spans.jsonl') | Where-Object { $d = ([string]$_.end).Substring(0, 10); $d -ge $f -and $d -le $t } | Select-Object -Last 40 | ForEach-Object { $root = Get-RgProjectRoot ([string]$_.cwd); [pscustomobject][ordered]@{ project = $(if ($root) { Split-Path $root -Leaf } else { '' }); task = [string]$_.task; start = [string]$_.start; end = [string]$_.end } })
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult ([ordered]@{ from = $f; to = $t; items = @($items) })) }
            }
            'case_history' {
                $fp = Get-RgToolArg $A 'fingerprint'
                $c = @(@($Cases) | Where-Object { [string]$_.fingerprint -eq $fp })[0]
                if (-not $c) { return [pscustomobject]@{ ok = $true; tool = $Tool; result = [ordered]@{ fingerprint = $fp; known = $false } } }
                return [pscustomobject]@{ ok = $true; tool = $Tool; result = (Limit-RgToolResult (Get-RgCaseHistoryView $c)) }
            }
            default { return (& $fail ("Không có công cụ '$Tool'. Công cụ có: " + (@($script:RgDiagToolDocs.Keys) -join ', '))) }
        }
    } catch { return (& $fail ('Lỗi khi chạy công cụ: ' + [string]$_.Exception.Message)) }
}

# Lịch sử một ca cho AI: các chẩn đoán trước (tiêu đề + giả thuyết đầu) và đơn đã kê kèm kết quả ("đơn không hiệu quả" để lần sau đổi giả thuyết).
function Get-RgCaseHistoryView($Case) {
    return [ordered]@{
        fingerprint = [string]$Case.fingerprint; known = $true; status = [string]$Case.status; occurrences = [int]$Case.occurrences; firstSeen = [string]$Case.firstSeen
        diagnoses = @(@($Case.diagnoses) | Select-Object -Last 3 | ForEach-Object { [ordered]@{ ts = [string]$_.ts; source = [string]$_.source; title = [string]$_.title; topCause = [string]@($_.hypotheses)[0].cause } })
        treatments = @(@($Case.treatments) | Select-Object -Last 5 | ForEach-Object { [ordered]@{ when = [string]$_.when; adviceId = [string]$_.adviceId; actionId = [string]$_.actionId; by = [string]$_.by; outcome = $(if ([string]$_.outcome) { [string]$_.outcome } else { 'chưa biết' }) } })
    }
}

# ---------- Lời khuyên hợp lệ / đơn hợp lệ của một ca ----------

function Get-RgCaseValidActions($Finding) {
    $cat = Get-RgAdviceCatalog; $out = @()
    foreach ($a in @($Finding.advice)) {
        $e = $cat[[string]$a]
        if ($e -and [string]$e.kind -eq 'action' -and $e.actionId) {
            $reg = $null; try { $reg = Get-Variable -Name RgActions -Scope Script -ValueOnly -ErrorAction Stop } catch { }
            if (-not $reg -or $reg.Contains([string]$e.actionId)) { $out += [string]$e.actionId }
        }
    }
    return @($out | Select-Object -Unique)
}

# ---------- D3.3 Gói ca bệnh ----------

function Get-RgFindingEvidenceIds($Finding) { return @($Finding.evidence | ForEach-Object { [string]$_.id }) }

function New-RgDiagBundle($Case, $Ctx, $Cases) {
    $f = $Case.latest
    $day = $(if ([string]$f.since.Length -ge 10) { ([string]$f.since).Substring(0, 10) } else { $Ctx.now.ToString('yyyy-MM-dd') })
    $d0 = $null; try { $d0 = [datetime]::ParseExact($day, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) } catch { $d0 = $Ctx.now.Date }
    $lo = $d0.AddDays(-3).ToString('yyyy-MM-dd'); $hi = $d0.AddDays(3).ToString('yyyy-MM-dd')
    $chg = @($Ctx.changes | Where-Object { $d = ([string]$_.ts).Substring(0, 10); $d -ge $lo -and $d -le $hi } | Select-Object -First 15 | ForEach-Object { [ordered]@{ ts = [string]$_.ts; kind = [string]$_.kind; name = [string]$_.name; to = [string]$_.to } })
    $dd = @($Ctx.days | Select-Object -Last 30)
    $med = { param($sel) $v = @($dd | ForEach-Object { & $sel $_ } | Where-Object { $null -ne $_ }); if ($v.Count) { [math]::Round((Get-RgMedian $v), 2) } else { $null } }
    $normal = [ordered]@{ days = $dd.Count; ramMedianGB = (& $med { param($r) if ($r.ram) { [double]$r.ram.p50 } }); ramIdleGB = (& $med { param($r) if ($r.ram) { [double]$r.ram.p10 } }); cpuMedianPct = (& $med { param($r) if ($r.cpu) { [double]$r.cpu.p50 } }); commitMedianPct = (& $med { param($r) if ($r.commit) { [double]$r.commit.p50 } }) }
    $lastH = $Ctx.hours | Select-Object -Last 1; $lastD = $Ctx.days | Select-Object -Last 1
    $profile = [ordered]@{ totalRamGB = $(if ($lastH) { [double]$lastH.totalRamGB } else { $null }); drives = @($(if ($lastD) { @($lastD.drives | ForEach-Object { [ordered]@{ drive = [string]$_.drive; totalGB = [double]$_.totalGB; freeGB = [double]$_.freeLastGB } }) })); dataDays = @($Ctx.days).Count }
    $cat = Get-RgAdviceCatalog
    $adv = @($cat.Values | ForEach-Object { [ordered]@{ id = [string]$_.id; title = [string]$_.title } })
    $hist = $null; if ($Case.PSObject.Properties['fingerprint']) { $hist = Get-RgCaseHistoryView $Case }
    return [ordered]@{
        case = [ordered]@{ fingerprint = [string]$Case.fingerprint; status = [string]$Case.status; occurrences = [int]$Case.occurrences; peakSeverity = [string]$Case.peakSeverity }
        finding = [ordered]@{ id = [string]$f.id; detector = [string]$f.detector; subject = [string]$f.subject; severity = [string]$f.severity; confidence = [string]$f.confidence; since = [string]$f.since; summary = [string]$f.summary; evidence = @($f.evidence) }
        normal = $normal; changesAroundOnset = $chg; machine = $profile; history = $hist
        validAdvice = $adv; validActions = @(Get-RgCaseValidActions $f)
        tools = @($script:RgDiagToolDocs.Values)
    }
}

# ---------- D3.6 Bí danh tên dự án khi gửi provider đám mây ----------

function Get-RgProjectNames($Ctx) {
    $n = New-Object Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)
    try { if ($Ctx.taskPeaks -and $Ctx.taskPeaks.pairs) { foreach ($pp in @($Ctx.taskPeaks.pairs.PSObject.Properties)) { if ($pp.Value.project) { [void]$n.Add([string]$pp.Value.project) } } } } catch { }
    try { $t = Read-RgFileShared (Get-RgStatePath 'scan-candidates.json'); if ($t) { foreach ($i in @((ConvertFrom-Json $t).items)) { if ($i.project -and $i.project.name) { [void]$n.Add([string]$i.project.name) } } } } catch { }
    return @($n | Where-Object { $_ -and $_.Length -ge 2 } | Sort-Object)
}
function New-RgAliasMap($Names) {
    $letters = [char[]](65..90); $i = 0; $out = @()
    foreach ($nm in @($Names | Sort-Object)) { $a = 'dự án ' + $(if ($i -lt 26) { [string]$letters[$i] } else { [string]$letters[[int][math]::Floor($i / 26) - 1] + [string]$letters[$i % 26] }); $out += [pscustomobject]@{ real = [string]$nm; alias = $a }; $i++ }
    return @($out)
}
function Convert-RgAlias([string]$S, $Map, [bool]$Forward) {
    if (-not $S -or @($Map).Count -eq 0) { return $S }
    $pairs = @($Map | ForEach-Object { if ($Forward) { [pscustomobject]@{ from = $_.real; to = $_.alias } } else { [pscustomobject]@{ from = $_.alias; to = $_.real } } } | Sort-Object { $_.from.Length } -Descending)
    foreach ($p in $pairs) { $to = [string]$p.to; $S = [regex]::Replace($S, '(?<![\p{L}\p{N}_])' + [regex]::Escape([string]$p.from) + '(?![\p{L}\p{N}_])', { param($m) $to }.GetNewClosure(), 'IgnoreCase') }   # ranh giới từ: 'shop' không bị thay bên trong 'workshop'
    return $S
}

# ---------- Bộ lọc hậu xử lý (D3.4) ----------

function Clear-RgDiagText($S, [int]$Max) {
    $t = [string]$S
    $t = [regex]::Replace($t, '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '')
    $u = [string]$env:USERPROFILE; if ($u) { $t = $t.Replace($u, '~') }
    $t = [regex]::Replace($t, '[A-Za-z]:\\Users\\[^\\\s"''<>|]+', '~')
    $t = $t.Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max).TrimEnd() }
    return $t
}
function Get-RgTextNumbers([string]$T) {
    if (-not $T) { return @() }
    $t2 = [regex]::Replace($T, '\d{4}-\d{2}-\d{2}([ T]\d{2}(:\d{2}){0,2})?', ' ')
    $t2 = [regex]::Replace($t2, '\b\d{1,2}:\d{2}\b', ' ')
    $out = @()
    foreach ($m in [regex]::Matches($t2, '\d+(?:[.,]\d+)*')) {
        $s = $m.Value
        if ($s -match '^\d{1,3}(\.\d{3})+$') { $s = $s.Replace('.', '') } else { $s = $s.Replace(',', '.') }
        $v = 0.0
        if ([double]::TryParse($s, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$v)) { $out += $v }
    }
    return $out
}
# Tập số "có thật": mọi số trong các đối tượng (evidence, kết quả công cụ) kèm số trích từ chuỗi; mở rộng theo đổi đơn vị (GB<->MB, %, giờ<->ngày, phút).
function Get-RgAllowedNumbers($Objects) {
    $set = @{}
    $add = {
        param($x)   # đổi đơn vị có giới hạn: GB<->MB, ngày<->giờ, phân số<->%. Không mở rộng bừa kẻo số bịa trùng ngẫu nhiên với một số đã mở rộng
        $vals = @($x)
        $ax = [math]::Abs($x)
        if ($ax -ge 0.01 -and $ax -le 2048) { $vals += ($x * 1024) }
        if ($ax -ge 64) { $vals += ($x / 1024) }
        if ($ax -le 31) { $vals += ($x * 24) }
        if ($ax -ge 24 -and $ax -le 744) { $vals += ($x / 24) }
        if ($ax -le 1) { $vals += ($x * 100) }
        if ($ax -ge 1 -and $ax -le 100) { $vals += ($x / 100) }
        foreach ($m in $vals) { $set[[string][math]::Round([double]$m, 3)] = [double]$m }
    }
    $walk = $null
    $walk = {
        param($o, $depth)
        if ($null -eq $o -or $depth -gt 8) { return }
        if ($o -is [string]) { foreach ($x in @(Get-RgTextNumbers $o)) { & $add $x }; return }
        if ($o -is [int] -or $o -is [long] -or $o -is [double] -or $o -is [decimal] -or $o -is [single]) { & $add ([double]$o); return }
        if ($o -is [bool]) { return }
        if ($o -is [System.Collections.IDictionary]) { foreach ($k in @($o.Keys)) { & $walk $o[$k] ($depth + 1) }; return }
        if ($o -is [System.Collections.IEnumerable]) { foreach ($i in $o) { & $walk $i ($depth + 1) }; return }
        foreach ($p in @($o.PSObject.Properties)) { & $walk $p.Value ($depth + 1) }
    }
    foreach ($o in @($Objects)) { & $walk $o 0 }
    return @($set.Values)
}
function Test-RgNumberGrounded([double]$N, $Allowed) {
    if ($N -eq [math]::Floor($N) -and $N -le 2) { return $true }   # "1 giờ", "2 lần": đếm thông thường, không phải số liệu
    foreach ($x in @($Allowed)) { if ([math]::Abs($N - [double]$x) -le [math]::Max(0.051, 0.06 * [math]::Abs([double]$x))) { return $true } }
    return $false
}
function Get-RgUngroundedNumbers([string]$Text, $Allowed) {
    return @(@(Get-RgTextNumbers $Text) | Where-Object { -not (Test-RgNumberGrounded $_ $Allowed) })
}

# Lọc kết quả cuối của AI thành chẩn đoán an toàn. Năm điều (mỗi điều có test): evidence bịa, số lạ, actionId/adviceId ngoài danh sách, ký tự điều khiển/đường dẫn user, và (ở nơi gọi) lỗi => mẫu tất định.
function ConvertTo-RgSafeDiagnosis($Raw, $Finding, $ValidEvIds, $Allowed, $ValidAdvice, $ValidActions) {
    $tpl = New-RgTemplateDiagnosis $Finding
    $cnt = [ordered]@{ hypotheses = 0; numbers = 0; action = 0; advice = 0; sanitized = 0 }
    $clean = { param($s, $max) $in = [string]$s; $u = [string]$env:USERPROFILE; if ($in -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]' -or $in -match '[A-Za-z]:\\Users\\' -or ($u -and $in.Contains($u))) { $cnt.sanitized++ }; Clear-RgDiagText $in $max }
    $guardText = { param($s, $alt) if (@(Get-RgUngroundedNumbers $s $Allowed).Count -gt 0) { $cnt.numbers++; $alt } else { $s } }
    $hyps = @()
    foreach ($h in @($Raw.hypotheses | Select-Object -First 3)) {
        $ev = @(@($h.evidence) | ForEach-Object { [string]$_ } | Where-Object { $ValidEvIds -contains $_ } | Select-Object -Unique)
        $ag = @(@($h.against) | ForEach-Object { [string]$_ } | Where-Object { $ValidEvIds -contains $_ } | Select-Object -Unique)
        if ($ev.Count -eq 0) { $cnt.hypotheses++; continue }
        $cause = & $clean $h.cause 200
        if (-not $cause) { $cnt.hypotheses++; continue }
        $cause = & $guardText $cause ([string]$tpl.hypotheses[0].cause)
        $lik = [string]$h.likelihood; if (@('high', 'medium', 'low') -cnotcontains $lik) { $lik = 'low' }
        $hyps += [pscustomobject][ordered]@{ cause = $cause; likelihood = $lik; evidence = $ev; against = $ag }
    }
    if ($hyps.Count -eq 0) { $r = $tpl; $r.reason = 'AI không đưa ra giả thuyết nào có bằng chứng hợp lệ'; $r.filtered = [pscustomobject]$cnt; return $r }
    $order = @{ high = 0; medium = 1; low = 2 }
    $hyps = @($hyps | Sort-Object { $order[[string]$_.likelihood] })
    $title = & $clean $Raw.title 80; if (-not $title) { $title = [string]$tpl.title } else { $title = & $guardText $title ([string]$tpl.title) }
    $summary = & $clean $Raw.summary 300; if (-not $summary) { $summary = [string]$tpl.summary } else { $summary = & $guardText $summary ([string]$Finding.summary) }
    $unc = & $clean $Raw.uncertainty 300; if ($unc) { $unc = & $guardText $unc ([string]$tpl.uncertainty) } else { $unc = [string]$tpl.uncertainty }
    $adv = [string]$Raw.adviceId; $act = [string]$Raw.actionId
    if ($adv -and @($ValidAdvice) -notcontains $adv) { $cnt.advice++; $adv = '' }
    if ($act -and @($ValidActions) -notcontains $act) { $cnt.action++; $act = '' }
    if (-not $adv -and -not $act) { $adv = [string]$tpl.prescription.adviceId }
    $fu = $tpl.followUp
    $fm = [string]$Raw.followUpMetric; $fe = [string]$Raw.followUpExpect; $fh = 0; try { $fh = [int]$Raw.followUpWithinHours } catch { }
    if ($fm -match $script:RgDiagMetricRx -and @('giảm', 'không tăng', 'về nền') -ccontains $fe -and $fh -ge 1 -and $fh -le 168) { $fu = [pscustomobject][ordered]@{ metric = $fm; expect = $fe; withinHours = $fh } }
    return [pscustomobject][ordered]@{
        ts = (Get-RgStampLocal); source = 'ai'; reason = ''; cacheKey = ''
        title = $title; summary = $summary; hypotheses = $hyps
        prescription = [pscustomobject][ordered]@{ actionId = $(if ($act) { $act } else { $null }); adviceId = $(if ($adv) { $adv } else { $null }) }
        followUp = $fu; uncertainty = $unc; provider = ''; model = ''; steps = 0; filtered = [pscustomobject]$cnt
    }
}

# ---------- Vòng suy luận có công cụ (D3.3) ----------

$script:RgDiagStepSchema = '{"type":"object","additionalProperties":false,"properties":{"step":{"type":"string","enum":["call","final"]},"tool":{"type":"string"},"argsJson":{"type":"string"},"title":{"type":"string"},"summary":{"type":"string"},"hypotheses":{"type":"array","items":{"type":"object","additionalProperties":false,"properties":{"cause":{"type":"string"},"likelihood":{"type":"string","enum":["high","medium","low"]},"evidence":{"type":"array","items":{"type":"string"}},"against":{"type":"array","items":{"type":"string"}}},"required":["cause","likelihood","evidence","against"]}},"adviceId":{"type":"string"},"actionId":{"type":"string"},"followUpMetric":{"type":"string"},"followUpExpect":{"type":"string","enum":["giảm","không tăng","về nền",""]},"followUpWithinHours":{"type":"integer"},"uncertainty":{"type":"string"}},"required":["step","tool","argsJson","title","summary","hypotheses","adviceId","actionId","followUpMetric","followUpExpect","followUpWithinHours","uncertainty"]}'

function Get-RgDiagUsagePath { return (Get-RgStatePath 'diagnosis-usage.json') }
function Get-RgDiagUsage($Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $day = ([datetime]$Now).ToString('yyyy-MM-dd'); $u = [pscustomobject]@{ day = $day; calls = 0; costUsd = 0.0 }
    $p = Get-RgDiagUsagePath
    if (Test-Path -LiteralPath $p) { try { $j = ConvertFrom-Json (Read-RgFileShared $p); if ([string]$j.day -eq $day) { $u = [pscustomobject]@{ day = $day; calls = [int]$j.calls; costUsd = [double]$j.costUsd } } } catch { } }
    return $u
}
function Add-RgDiagUsage($Now, [int]$Calls, [double]$Cost) {
    $u = Get-RgDiagUsage $Now
    Write-RgFileAtomic (Get-RgDiagUsagePath) (ConvertTo-Json -InputObject ([ordered]@{ v = 1; day = $u.day; calls = ([int]$u.calls + $Calls); costUsd = [math]::Round(([double]$u.costUsd + $Cost), 4) }) -Compress)
}

# Provider cho chẩn đoán: người dùng đã chọn tay thì theo lựa chọn đó; không thì ưu tiên provider cục bộ (dữ liệu không rời máy) rồi mới tới provider đầu tiên sẵn sàng.
function Get-RgDiagnosisProvider {
    $choice = Read-RgEvaluatorChoice
    if ([string]$choice.provider) { return (Get-RgEvaluator) }
    foreach ($p in @(Get-RgProviders)) { if ($p.local -and (Test-RgProviderReady $p).ok) { return $p } }
    return (Get-RgEvaluator)
}

function Get-RgDiagInstruction([bool]$IsQuestion = $false) {
    $extra = @(); if ($IsQuestion) { $extra = @('- Đây là câu hỏi tự do của người dùng (trường "question" trong gói): summary là câu trả lời ngắn gọn dựa trên bằng chứng; nếu số liệu chưa đủ để trả lời thì nói rõ trong uncertainty và vẫn dẫn các bằng chứng liên quan. Không trả lời điều ngoài phạm vi sức khoẻ của máy.') }
    return (@(
        'Bạn là bác sĩ chẩn đoán máy cho công cụ Resource Guard trên Windows. Bạn chỉ thấy số đo (metadata) do công cụ ghi lại, không thấy tên hay nội dung file.',
        'Mỗi lượt trả về MỘT đối tượng JSON theo schema: step="call" (điền tool và argsJson là chuỗi JSON của tham số) để tra thêm số liệu, hoặc step="final" để kết luận. Khi step="call" các trường kết luận để rỗng; khi step="final" tool và argsJson để rỗng.',
        'Quy tắc bắt buộc (bộ lọc của công cụ sẽ loại phần vi phạm):',
        '- CHỈ dẫn evidence id có trong "finding.evidence" hoặc trong kết quả công cụ ([t1], [t2]...). Giả thuyết không có evidence hợp lệ sẽ bị bỏ.',
        '- CHỈ dùng con số xuất hiện trong bằng chứng. Câu có con số lạ sẽ bị thay bằng câu mẫu của bộ dò.',
        '- KHÔNG tự viết lệnh cho người dùng. adviceId phải lấy từ "validAdvice"; actionId (nếu có) chỉ lấy từ "validActions", không có thì để rỗng.',
        '- Nếu "history" cho thấy một đơn trước đó không hiệu quả, phải đổi giả thuyết thay vì lặp lại.',
        '- Đưa 1 đến 3 giả thuyết, xếp theo khả năng; nêu rõ điều còn chưa chắc và cần thêm dữ liệu gì.',
        '- followUp: followUpMetric chỉ là ram, commit, cpu, orphans, proc_ram:<tên> hoặc disk_used:<ổ>; followUpExpect là "giảm", "không tăng" hoặc "về nền".',
        '- Viết tiếng Việt, ngắn gọn, title tối đa 80 ký tự, summary tối đa 300 ký tự.'
    ) + $extra) -join "`n"
}

# Chẩn đoán một ca. Không bao giờ ném lỗi: mọi sự cố (không có provider, vượt trần, timeout, sai dạng, bộ lọc loại hết) => chẩn đoán mẫu tất định kèm lý do.
#   -Llm: scriptblock { param($prompt, $schema) } trả { data; costUsd; provider; model } (hoặc chính data) - dùng cho test (provider giả).
#   -LocalProvider: provider giả được coi là cục bộ (không đặt bí danh tên dự án).
function Invoke-RgDiagnosis {
    param([Parameter(Mandatory)][string]$Fingerprint, [scriptblock]$Llm = $null, $Ctx = $null, [switch]$Force, $Now = $null, [switch]$LocalProvider, $PseudoCase = $null, [string]$Question = '')
    if ($null -eq $Now) { $Now = Get-Date }
    $cfg = Get-RgDiagCfg
    if ($PseudoCase) { $cases = @($PseudoCase); $case = $PseudoCase }   # câu hỏi tự do (rg-health.ps1): không phải ca thật, không lưu vào cases.json, không cache
    else { $cases = @(Read-RgCases); $case = @($cases | Where-Object { [string]$_.fingerprint -eq $Fingerprint })[0] }
    if (-not $case -or -not $case.latest) { return $null }
    $f = $case.latest
    $fallback = { param($why) $d = New-RgTemplateDiagnosis $f $why; Write-RgLog 'diagnosis-fallback' ([ordered]@{ fingerprint = $Fingerprint; reason = $why }); if (-not $PseudoCase) { Set-RgCaseAsk $Fingerprint $Now $false $why }; $d }
    $cacheKey = "$Fingerprint|$($f.severity)"
    if (-not $Force -and -not $PseudoCase) {
        $hit = @(@($case.diagnoses) | Where-Object { [string]$_.source -eq 'ai' -and [string]$_.cacheKey -eq $cacheKey } | Select-Object -Last 1)[0]
        if ($hit) { try { if (($Now - [datetime][string]$hit.ts).TotalHours -lt [double]$cfg.cacheHours) { $c2 = $hit.PSObject.Copy(); $c2 | Add-Member -NotePropertyName cached -NotePropertyValue $true -Force; return $c2 } } catch { } }
    }
    $usage = Get-RgDiagUsage $Now
    if ([int]$usage.calls -ge [int]$cfg.maxCallsPerDay) { return (& $fallback "Đã dùng hết $([int]$cfg.maxCallsPerDay) lượt chẩn đoán AI hôm nay; sẽ hỏi lại vào ngày mai (kết luận mẫu bên dưới vẫn đúng với số đo).") }
    if ([double]$usage.costUsd -ge [double]$cfg.maxCostUsdPerDay) { return (& $fallback 'Đã chạm trần chi phí chẩn đoán AI của hôm nay.') }
    $provInfo = [ordered]@{ id = 'test'; model = ''; local = [bool]$LocalProvider }
    if (-not $Llm) {
        $prov = Get-RgDiagnosisProvider
        if (-not $prov) { return (& $fallback 'Chưa có nhà cung cấp AI nào dùng được; dùng kết luận mẫu từ số đo.') }
        $provInfo = [ordered]@{ id = [string]$prov.id; model = [string]$prov.model; local = [bool]$prov.local }
        $tmo = [int]$cfg.timeoutSec; $bud = [double]$cfg.maxBudgetUsd
        $Llm = { param($p, $s) Invoke-RgLlmJson -Prompt $p -Schema $s -Provider $prov -TimeoutSec $tmo -MaxBudgetUsd $bud -Effort 'medium' }.GetNewClosure()
    }
    Add-RgDiagUsage $Now 1 0.0
    $sw = [Diagnostics.Stopwatch]::StartNew(); $cost = 0.0; $steps = 0
    try {
        if (-not $Ctx) { $Ctx = Get-RgSymptomContext $Now }
        $bundle = New-RgDiagBundle $case $Ctx $cases
        if ($Question) { $bundle['question'] = $Question }
        if ($PseudoCase) { $bundle['validActions'] = @() }
        $alias = @(); if (-not $provInfo.local) { $alias = @(New-RgAliasMap (Get-RgProjectNames $Ctx)) }
        $bundleJson = Convert-RgAlias (ConvertTo-Json -InputObject $bundle -Depth 8 -Compress) $alias $true
        $evReal = @(Get-RgFindingEvidenceIds $f); $evMap = @{}; foreach ($e in $evReal) { $evMap[(Convert-RgAlias $e $alias $true)] = $e }
        $toolLog = New-Object Collections.ArrayList; $toolEv = @{}; $allowedObjs = New-Object Collections.ArrayList
        [void]$allowedObjs.Add($f); [void]$allowedObjs.Add($bundle.normal); [void]$allowedObjs.Add($bundle.changesAroundOnset); [void]$allowedObjs.Add($bundle.machine)
        $maxSteps = [int]$cfg.maxToolSteps; $final = $null
        for ($i = 0; $i -le $maxSteps; $i++) {
            $must = ($i -ge $maxSteps) -or ($cost -ge [double]$cfg.maxBudgetUsd)
            $hist = if ($toolLog.Count) { "`nKẾT QUẢ CÔNG CỤ ĐÃ GỌI:`n" + ($toolLog -join "`n") } else { '' }
            $prompt = (Get-RgDiagInstruction ([bool]$Question)) + "`n`nDANH SÁCH CÔNG CỤ: " + ((@($script:RgDiagToolDocs.Values) -join ' | ')) + "`n`nGÓI CA BỆNH:`n" + $bundleJson + $hist + $(if ($must) { "`n`nBẮT BUỘC: lượt này phải trả step=final." } else { "`n`nLượt $($i + 1)/$($maxSteps + 1): gọi thêm công cụ nếu cần, hoặc kết luận." })
            $r = & $Llm $prompt $script:RgDiagStepSchema
            $data = $(if ($r -and $r.PSObject.Properties['data']) { $r.data } else { $r })
            if ($r -and $r.PSObject.Properties['costUsd'] -and $null -ne $r.costUsd) { try { $cost += [double]$r.costUsd } catch { } }
            if ($r -and $r.PSObject.Properties['provider'] -and $r.provider) { $provInfo.id = [string]$r.provider }
            if ($r -and $r.PSObject.Properties['model'] -and $r.model) { $provInfo.model = [string]$r.model }
            $shape = Test-RgJsonShape $data (ConvertFrom-Json $script:RgDiagStepSchema)
            if ($shape) { throw "Câu trả lời sai dạng: $shape" }
            $steps++
            if ([string]$data.step -eq 'final') { $final = $data; break }
            if ($must) { throw 'AI vẫn gọi công cụ khi đã hết lượt.' }
            $tool = [string]$data.tool; $targs = $null
            try { $targs = ConvertFrom-Json (Convert-RgAlias ([string]$data.argsJson) $alias $false) } catch { $targs = $null }
            $tr = Invoke-RgDiagTool $Ctx $tool $targs $cases
            $tid = 't' + ($toolLog.Count + 1); $toolEv[$tid] = $tid
            $body = $(if ($tr.ok) { ConvertTo-Json -InputObject $tr.result -Depth 6 -Compress } else { '{"error":' + (ConvertTo-Json ([string]$tr.error)) + '}' })
            if ($tr.ok) { [void]$allowedObjs.Add($tr.result) }
            [void]$toolLog.Add("[$tid] $tool " + (Convert-RgAlias ([string]$data.argsJson) $alias $true) + ' => ' + (Convert-RgAlias $body $alias $true))
        }
        if (-not $final) { throw 'AI không kết luận.' }
        $validEv = @($evMap.Keys) + @($toolEv.Keys)
        $validActs = $(if ($PseudoCase) { @() } else { @(Get-RgCaseValidActions $f) })
        $allowed = Get-RgAllowedNumbers @($allowedObjs | ForEach-Object { if ($alias.Count) { ConvertFrom-Json (Convert-RgAlias (ConvertTo-Json -InputObject $_ -Depth 8 -Compress) $alias $true) } else { $_ } })
        $cat = Get-RgAdviceCatalog
        $safe = ConvertTo-RgSafeDiagnosis $final $f $validEv $allowed @($cat.Keys) $validActs
        if ($safe.source -ne 'ai') { Add-RgDiagUsage $Now 0 $cost; return (& $fallback ([string]$safe.reason)) }
        # trả tên dự án thật và id evidence thật trước khi lưu/hiển thị
        if ($alias.Count) {
            foreach ($k in 'title', 'summary', 'uncertainty') { $safe.$k = Convert-RgAlias ([string]$safe.$k) $alias $false }
            foreach ($h in @($safe.hypotheses)) { $h.cause = Convert-RgAlias ([string]$h.cause) $alias $false }
        }
        foreach ($h in @($safe.hypotheses)) {
            $h.evidence = @(@($h.evidence) | ForEach-Object { if ($evMap.ContainsKey([string]$_)) { $evMap[[string]$_] } else { [string]$_ } })
            $h.against = @(@($h.against) | ForEach-Object { if ($evMap.ContainsKey([string]$_)) { $evMap[[string]$_] } else { [string]$_ } })
        }
        $safe.cacheKey = $cacheKey; $safe.provider = [string]$provInfo.id; $safe.model = [string]$provInfo.model; $safe.steps = $steps
        $safe | Add-Member -NotePropertyName toolCalls -NotePropertyValue @($toolLog | ForEach-Object { ([string]$_ -split ' ', 3)[1] }) -Force
        Add-RgDiagUsage $Now 0 $cost
        Write-RgLog 'diagnosis' ([ordered]@{ fingerprint = $Fingerprint; provider = $provInfo.id; model = $provInfo.model; local = $provInfo.local; toolSteps = [math]::Max(0, $steps - 1); ms = [int]$sw.ElapsedMilliseconds; costUsd = [math]::Round($cost, 4); filtered = $safe.filtered })
        if (-not $PseudoCase) { Add-RgCaseDiagnosis $Fingerprint $safe $Now }
        return $safe
    }
    catch {
        Add-RgDiagUsage $Now 0 $cost
        return (& $fallback ('Chẩn đoán AI không hoàn tất: ' + [string]$_.Exception.Message))
    }
}

function Set-RgCaseAsk([string]$Fingerprint, $Now, [bool]$Ok, [string]$Reason) {
    try {
        Use-RgCasesLock {
            $all = @(Read-RgCases); $c = @($all | Where-Object { [string]$_.fingerprint -eq $Fingerprint })[0]
            if ($c) { $c | Add-Member -NotePropertyName lastAsk -NotePropertyValue ([pscustomobject][ordered]@{ ts = (Get-RgStampLocal $Now); ok = $Ok; reason = $Reason }) -Force; Save-RgCases $all }
        } | Out-Null
    } catch { }
}
function Add-RgCaseDiagnosis([string]$Fingerprint, $Diag, $Now) {
    Use-RgCasesLock {
        $all = @(Read-RgCases); $c = @($all | Where-Object { [string]$_.fingerprint -eq $Fingerprint })[0]
        if ($c) {
            $c.diagnoses = @(@($c.diagnoses) + $Diag | Select-Object -Last 5)
            if ([string]$c.status -eq 'mới') { $c.status = 'đang theo dõi' }
            $c | Add-Member -NotePropertyName lastAsk -NotePropertyValue ([pscustomobject][ordered]@{ ts = (Get-RgStampLocal $Now); ok = $true; reason = '' }) -Force
            Save-RgCases $all
        }
    } | Out-Null
}

# ---------- D3.5 Điều trị và theo dõi sau điều trị ----------

# Giá trị hiện tại của metric theo dõi: trung bình 3 giờ gần nhất (orphans: tổng 24 giờ; disk_used: giờ gần nhất).
function Get-RgFollowUpValue($Ctx, [string]$Metric) {
    $pts = @(Get-RgMetricPoints $Ctx $Metric 'hour'); if ($pts.Count -eq 0) { return $null }
    if ($Metric -eq 'orphans') { return [math]::Round((@($pts | Select-Object -Last 24 | ForEach-Object { [double]$_.v }) | Measure-Object -Sum).Sum, 2) }
    if ($Metric -like 'disk_used:*') { return [double]$pts[$pts.Count - 1].v }
    return [math]::Round((@($pts | Select-Object -Last 3 | ForEach-Object { [double]$_.v }) | Measure-Object -Average).Average, 2)
}
# "Về nền": trung vị nửa đầu của chuỗi theo giờ (orphans: 0).
function Get-RgFollowUpTarget($Ctx, [string]$Metric) {
    if ($Metric -eq 'orphans') { return 0.0 }
    $pts = @(Get-RgMetricPoints $Ctx $Metric 'hour'); if ($pts.Count -lt 6) { return $null }
    return [math]::Round((Get-RgMedian @($pts | Select-Object -First ([int][math]::Floor($pts.Count / 2)) | ForEach-Object { [double]$_.v })), 2)
}
function Test-RgFollowUpResult([string]$Expect, [double]$Baseline, [double]$Current, $Target) {
    switch ($Expect) {
        'giảm' { if ($Baseline -le 0) { return ($Current -le 0) }; return ($Current -le $Baseline * 0.9) }
        'không tăng' { return ($Current -le $Baseline * 1.05 + 0.01) }
        'về nền' { if ($null -eq $Target) { return ($Current -le $Baseline * 0.9) }; return ($Current -le [double]$Target * 1.15 + 0.01) }
    }
    return $false
}

# Ghi nhận người dùng đã làm theo một lời khuyên/hành động. Chỉ GHI NHẬN (không thực thi gì): hành động thật vẫn đi qua Invoke-RgAction.
function Add-RgTreatment([string]$Fingerprint, [string]$AdviceId, [string]$ActionId, [string]$By = 'user', $Ctx = $null, $Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    if ($By -notin 'user', 'auto') { throw 'by phải là user hoặc auto.' }
    $cat = Get-RgAdviceCatalog
    if ($AdviceId -and -not $cat.Contains($AdviceId)) { throw "Lời khuyên '$AdviceId' không có trong danh mục." }
    if (-not $AdviceId -and -not $ActionId) { throw 'Thiếu adviceId hoặc actionId.' }
    if ($ActionId) { $reg = $null; try { $reg = Get-Variable -Name RgActions -Scope Script -ValueOnly -ErrorAction Stop } catch { }; if ($reg -and -not $reg.Contains($ActionId)) { throw "Hành động '$ActionId' không có trong registry." } }
    if (-not $Ctx) { $Ctx = Get-RgSymptomContext $Now }
    return (Use-RgCasesLock {
            $all = @(Read-RgCases); $c = @($all | Where-Object { [string]$_.fingerprint -eq $Fingerprint })[0]
            if (-not $c) { throw 'Không có ca này.' }
            $ld = @($c.diagnoses | Select-Object -Last 1)[0]
            $fu = $(if ($ld -and $ld.followUp) { $ld.followUp } else { Get-RgFollowUpMetric $c.latest })
            $spec = [pscustomobject][ordered]@{ metric = ''; expect = ''; withinHours = 0; baseline = $null; target = $null; dueLocal = '' }
            if ($fu -and [string]$fu.metric -match $script:RgDiagMetricRx) {
                $spec.metric = [string]$fu.metric; $spec.expect = [string]$fu.expect; $spec.withinHours = [int]$fu.withinHours
                $spec.baseline = Get-RgFollowUpValue $Ctx $spec.metric; $spec.target = Get-RgFollowUpTarget $Ctx $spec.metric
                $spec.dueLocal = (Get-RgStampLocal ($Now.AddHours([double]$spec.withinHours)))
            }
            $c.treatments = @(@($c.treatments) + [pscustomobject][ordered]@{ when = (Get-RgStampLocal $Now); adviceId = $AdviceId; actionId = $ActionId; by = $By; outcome = ''; followUp = $spec } | Select-Object -Last 10)
            if (@('mới', 'đang theo dõi', 'tái phát') -contains [string]$c.status) { $c.status = 'đã kê đơn' }
            Save-RgCases $all
            $c
        })
}

# Kiểm các đơn đã đến hạn bằng số liệu thật. Khỏi => outcome 'khỏi' (và ca 'khỏi' nếu bộ dò đã hết thấy); không đổi => 'không hiệu quả' (đưa vào gói ca lần sau).
function Test-RgFollowUps($Ctx = $null, $Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $stamp = Get-RgStampLocal $Now
    $pending = @(Read-RgCases | Where-Object { @($_.treatments | Where-Object { -not [string]$_.outcome -and [string]$_.followUp.metric -and [string]$_.followUp.dueLocal -and [string]$_.followUp.dueLocal -le $stamp }).Count -gt 0 })
    if ($pending.Count -eq 0) { return @() }
    if (-not $Ctx) { $Ctx = Get-RgSymptomContext $Now }
    $changed = @(Use-RgCasesLock {
        $chg = @(); $all = @(Read-RgCases)
        foreach ($c in $all) {
            foreach ($t in @($c.treatments)) {
                if ([string]$t.outcome -or -not [string]$t.followUp.metric -or [string]$t.followUp.dueLocal -gt $stamp) { continue }
                $cur = Get-RgFollowUpValue $Ctx ([string]$t.followUp.metric)
                if ($null -eq $cur -or $null -eq $t.followUp.baseline) { continue }
                $ok = Test-RgFollowUpResult ([string]$t.followUp.expect) ([double]$t.followUp.baseline) ([double]$cur) $t.followUp.target
                $t.outcome = $(if ($ok) { 'khỏi' } else { 'không hiệu quả' })
                $t.followUp | Add-Member -NotePropertyName measured -NotePropertyValue $cur -Force
                $t.followUp | Add-Member -NotePropertyName checkedAt -NotePropertyValue $stamp -Force
                if ($ok -and [int]$c.absentRuns -gt 0) { $c.status = 'khỏi'; $c.resolvedAt = $stamp }
                elseif (-not $ok -and [string]$c.status -eq 'đã kê đơn') { $c.status = 'đang theo dõi' }
                $chg += [pscustomobject]@{ fingerprint = [string]$c.fingerprint; outcome = [string]$t.outcome }
            }
        }
        if ($chg.Count) { Save-RgCases $all }
        $chg
    })
    return $changed
}
