# rg-health.ps1 - hồ sơ dài hạn, bản tin tuần, ô hỏi và cài đặt trang "Sức khoẻ máy" (plan-experience D4). Dot-source từ rg-common.ps1; chỉ định nghĩa hàm.
# Mọi con số hiển thị lấy từ kho dài hạn (rollup, thay đổi hệ thống, journal); AI (nếu có) chỉ kể lại qua bộ lọc số liệu gốc của rg-diagnosis.ps1.

# ---------- Cài đặt của trang (state\health-settings.json) ----------
function Get-RgHealthSettings {
    $o = [ordered]@{ digestNotify = $true }
    $p = Get-RgStatePath 'health-settings.json'
    if (Test-Path -LiteralPath $p) { try { $j = ConvertFrom-Json (Read-RgFileShared $p); if ($null -ne $j.digestNotify) { $o.digestNotify = [bool]$j.digestNotify } } catch { } }
    return [pscustomobject]$o
}
function Set-RgHealthSettings([bool]$DigestNotify) {
    Write-RgFileAtomic (Get-RgStatePath 'health-settings.json') (ConvertTo-Json -InputObject ([ordered]@{ v = 1; digestNotify = $DigestNotify }) -Compress)
    return (Get-RgHealthSettings)
}

# ---------- D4.2 Hồ sơ dài hạn 30/90/180 ngày ----------

$script:RgMarkerLabels = @{
    'boot' = 'Khởi động máy'; 'software-installed' = 'Cài'; 'software-removed' = 'Gỡ'; 'software-updated' = 'Cập nhật'
    'startup-added' = 'Thêm mục tự khởi động'; 'startup-removed' = 'Bỏ mục tự khởi động'; 'policy-changed' = 'Đổi chính sách dọn dẹp'
}
function Get-RgMarkerType([string]$Kind) { if ($Kind -eq 'policy-changed') { return 'policy-change' }; return 'system' }

# Chuỗi ngày: nền RAM lúc rảnh (p10), RAM thường (p50), free từng ổ + mốc: thay đổi hệ thống, khởi động, dọn dẹp (cộng theo ngày từ journal).
function Get-RgLongProfile([int]$Days = 90, $Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $Days = @(30, 90, 180) | Where-Object { $_ -ge $Days } | Select-Object -First 1; if (-not $Days) { $Days = 180 }
    $cut = ([datetime]$Now).Date.AddDays(-$Days).ToString('yyyy-MM-dd')
    $dayRecs = @(Read-RgJsonl (Get-RgStatePath 'rollup-day.jsonl') | Where-Object { [string]$_.day -ge $cut } | Sort-Object { [string]$_.day })
    $ram = @($dayRecs | Where-Object { $_.ram } | ForEach-Object { [pscustomobject][ordered]@{ ts = ([string]$_.day + ' 12:00'); idle = [double]$_.ram.p10; typical = [double]$_.ram.p50; peak = [double]$_.ram.max } })
    $free = [ordered]@{}
    foreach ($r in $dayRecs) { foreach ($d in @($r.drives)) { $k = [string]$d.drive; if (-not $free.Contains($k)) { $free[$k] = @() }; $free[$k] += [pscustomobject][ordered]@{ ts = ([string]$r.day + ' 12:00'); v = [double]$d.freeLastGB } } }
    $mk = @()
    foreach ($c in @(Read-RgJsonl (Get-RgStatePath 'changes.jsonl') | Where-Object { ([string]$_.ts).Length -ge 10 -and ([string]$_.ts).Substring(0, 10) -ge $cut })) {
        $kind = [string]$c.kind; $base = $script:RgMarkerLabels[$kind]; if (-not $base) { continue }
        $label = $base; if ($c.name -and $kind -ne 'boot' -and $kind -ne 'policy-changed') { $label = "$base " + [string]$c.name; if ($kind -eq 'software-updated' -and $c.to) { $label += " ($($c.to))" } }
        $mk += [pscustomobject][ordered]@{ ts = ([string]$c.ts).Substring(0, [math]::Min(16, ([string]$c.ts).Length)); type = (Get-RgMarkerType $kind); kind = $kind; label = $label }
    }
    $boots = @($mk | Where-Object { $_.kind -eq 'boot' } | Select-Object -Last 12); $others = @($mk | Where-Object { $_.kind -ne 'boot' })
    # dọn dẹp: cộng dung lượng đã giải phóng theo ngày địa phương (khôi phục/kết thúc tiến trình không tính)
    $clean = @{}
    try {
        $all = @(Read-RgJournal); $intent = @{}
        foreach ($e in $all) { if ($e.phase -eq 'intent') { $intent[[string]$e.actionId] = $e } }
        foreach ($c in $all) {
            if ($c.phase -notin 'done', 'partial') { continue }
            $i = $intent[[string]$c.actionId]; if (-not $i -or [string]$i.action -in 'restore', 'kill') { continue }
            $t = $null; try { $t = [datetime]::Parse([string]$c.ts, [Globalization.CultureInfo]::InvariantCulture, 'RoundtripKind').ToLocalTime() } catch { continue }
            $dk = $t.ToString('yyyy-MM-dd'); if ($dk -lt $cut) { continue }
            if (-not $clean.ContainsKey($dk)) { $clean[$dk] = [ordered]@{ bytes = 0L; items = 0; at = $t.ToString('yyyy-MM-dd HH:mm') } }
            $clean[$dk].bytes += [long]$c.bytes; $clean[$dk].items++; $clean[$dk].at = $t.ToString('yyyy-MM-dd HH:mm')
        }
    } catch { }
    $cm = @($clean.Keys | Sort-Object | ForEach-Object { $e = $clean[$_]; [pscustomobject][ordered]@{ ts = $e.at; type = 'manual-cleanup'; kind = 'cleanup'; label = ("Dọn dẹp: {0} mục, {1}" -f $e.items, (Format-RgBytesVi $e.bytes)) } })
    $markers = @(@($others) + @($cm) + @($boots) | Sort-Object { [string]$_.ts })
    return [pscustomobject][ordered]@{ days = $Days; from = $cut; to = ([datetime]$Now).ToString('yyyy-MM-dd'); dataDays = $dayRecs.Count; ram = $ram; free = $free; markers = $markers }
}
function Format-RgBytesVi([long]$B) {
    if ($B -ge 1GB) { return ((Format-RgVi ($B / 1GB) 1) + ' GB') }
    if ($B -ge 1MB) { return ((Format-RgVi ($B / 1MB) 0) + ' MB') }
    return ((Format-RgVi ($B / 1KB) 0) + ' KB')
}

# ---------- D4.4 Bản tin tuần ----------

function Get-RgDigestPath { return (Get-RgStatePath 'digest.json') }
function Read-RgDigest { $p = Get-RgDigestPath; if (-not (Test-Path -LiteralPath $p)) { return $null }; try { return (ConvertFrom-Json (Read-RgFileShared $p)) } catch { return $null } }

# Dữ kiện tất định của 7 ngày gần nhất + 3-5 câu dựng từ chính dữ kiện. $Effect = Get-RgEffectMetrics 7 (truyền vào để test).
function New-RgWeeklyDigest($Ctx, $Cases, $Now = $null, $Effect = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $days = @($Ctx.days | Sort-Object { [string]$_.day }); $last7 = @($days | Select-Object -Last 7); $prev7 = @(); if ($days.Count -gt 7) { $prev7 = @($days[0..($days.Count - 8)] | Select-Object -Last 7) }
    $med = { param($set) $v = @($set | Where-Object { $_.ram } | ForEach-Object { [double]$_.ram.p10 }); if ($v.Count) { [math]::Round((Get-RgMedian $v), 2) } else { $null } }
    $ramNow = & $med $last7; $ramPrev = & $med $prev7
    $sysDrive = $null; if ($last7.Count) { $sysDrive = @($last7[-1].drives | Sort-Object drive)[0] }
    $freeNow = $null; $freeStart = $null; $dl = ''
    if ($sysDrive) {
        $dl = [string]$sysDrive.drive; $freeNow = [double]$sysDrive.freeLastGB
        $f0 = @($last7[0].drives | Where-Object { [string]$_.drive -eq $dl })[0]; if ($f0) { $freeStart = [double]$f0.freeLastGB }
    }
    $wkAgo = ([datetime]$Now).AddDays(-7).ToString('yyyy-MM-dd HH:mm:ss')
    $cs = @($Cases)
    $new = @($cs | Where-Object { [string]$_.firstSeen -ge $wkAgo }).Count
    $res = @($cs | Where-Object { [string]$_.status -eq 'khỏi' -and [string]$_.resolvedAt -ge $wkAgo }).Count
    $act = @($cs | Where-Object { @('khỏi', 'người dùng bảo bình thường') -cnotcontains [string]$_.status }).Count
    $sessions = 0; $pf = [ordered]@{ allow = 0; warn = 0; defer = 0; deny = 0 }
    foreach ($d in $last7) { $sessions += [int]$d.sessions; if ($d.preflight) { foreach ($k in @($pf.Keys)) { $pf[$k] = [int]$pf[$k] + [int]$d.preflight.$k } } }
    $freedGB = 0.0; if ($Effect) { $freedGB = [math]::Round([double]$Effect.freedBytes / 1GB, 2) }
    $lines = @()
    if ($null -ne $ramNow -and $null -ne $ramPrev) {
        $dRam = [math]::Round($ramNow - $ramPrev, 2)
        $dir = if ([math]::Abs($dRam) -lt 0.1) { 'gần như không đổi' } elseif ($dRam -gt 0) { "cao hơn $(Format-RgVi $dRam 1) GB" } else { "thấp hơn $(Format-RgVi ([math]::Abs($dRam)) 1) GB" }
        $lines += "Tuần này nền RAM lúc máy rảnh khoảng $(Format-RgVi $ramNow 1) GB, $dir so với tuần trước ($(Format-RgVi $ramPrev 1) GB)."
    } elseif ($null -ne $ramNow) { $lines += "Tuần này nền RAM lúc máy rảnh khoảng $(Format-RgVi $ramNow 1) GB (chưa đủ dữ liệu tuần trước để so sánh)." }
    if ($null -ne $freeNow) {
        $l = "Ổ $dl còn $(Format-RgVi $freeNow 1) GB"
        if ($null -ne $freeStart -and [math]::Abs($freeNow - $freeStart) -ge 0.1) { $dd = [math]::Round($freeNow - $freeStart, 1); $l += $(if ($dd -lt 0) { ", ít hơn $(Format-RgVi ([math]::Abs($dd)) 1) GB so với đầu tuần" } else { ", nhiều hơn $(Format-RgVi $dd 1) GB so với đầu tuần" }) }
        $lines += $l + '.'
    }
    $lines += "Ca bệnh: $new ca mới, $res ca đã khỏi, $act ca đang theo dõi."
    if ($sessions -gt 0) { $lines += "Resource Guard đã canh $sessions phiên agent: $($pf.allow) lần cho chạy, $($pf.warn) cảnh báo, $($pf.defer) chờ, $($pf.deny) từ chối." }
    if ($freedGB -gt 0) { $lines += "Đã lấy lại $(Format-RgVi $freedGB 1) GB nhờ dọn dẹp có kiểm soát." }
    $facts = [ordered]@{ ramIdleThisWeekGB = $ramNow; ramIdlePrevWeekGB = $ramPrev; drive = $dl; freeNowGB = $freeNow; freeWeekStartGB = $freeStart; casesNew = $new; casesResolved = $res; casesActive = $act; sessions = $sessions; preflight = [pscustomobject]$pf; freedGB = $freedGB }
    $headline = if ($act -eq 0) { 'Tuần qua máy khoẻ.' } else { "Tuần qua có $act ca đang theo dõi." }
    return [pscustomobject][ordered]@{ v = 1; ts = (Get-RgStampLocal $Now); weekEnding = ([datetime]$Now).ToString('yyyy-MM-dd'); dataDays = $days.Count; ready = ($days.Count -ge 7); headline = $headline; lines = $lines; facts = $facts; notifiedAt = ''; retold = $null }
}
# Làm mới bản tin nếu chưa có hoặc đã quá 7 ngày và đủ >= 7 ngày dữ liệu. Giữ lại notifiedAt/retold của bản tin còn hiệu lực.
function Update-RgDigest($Ctx = $null, $Now = $null, [switch]$Force) {
    if ($null -eq $Now) { $Now = Get-Date }
    $cur = Read-RgDigest
    if (-not $Force -and $cur -and $cur.ts) { try { if (($Now - [datetime][string]$cur.ts).TotalDays -lt 7) { return $cur } } catch { } }
    if (-not $Ctx) { $Ctx = Get-RgSymptomContext $Now }
    if (@($Ctx.days).Count -lt 7 -and -not $Force) { return $cur }
    $eff = $null; try { $eff = Get-RgEffectMetrics 7 } catch { }
    $d = New-RgWeeklyDigest $Ctx @(Read-RgCases) $Now $eff
    Write-RgFileAtomic (Get-RgDigestPath) (ConvertTo-Json -InputObject $d -Depth 6 -Compress)
    return $d
}
# Toast bản tin: tối đa 1 lần cho mỗi bản tin (mỗi tuần), tắt được trong cài đặt. Trả bản tin cần báo hoặc $null.
function Get-RgDigestToastDue($Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    if (-not (Get-RgHealthSettings).digestNotify) { return $null }
    $d = Read-RgDigest; if (-not $d -or -not $d.ready -or [string]$d.notifiedAt) { return $null }
    try { if (($Now - [datetime][string]$d.ts).TotalDays -ge 7) { return $null } } catch { return $null }
    return $d
}
function Set-RgDigestNotified($Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $d = Read-RgDigest; if (-not $d) { return }
    $d | Add-Member -NotePropertyName notifiedAt -NotePropertyValue (Get-RgStampLocal $Now) -Force
    Write-RgFileAtomic (Get-RgDigestPath) (ConvertTo-Json -InputObject $d -Depth 6 -Compress)
}

# AI kể lại bản tin (người dùng bấm): chỉ nhận kết quả khi mọi con số có trong dữ kiện; lỗi/số lạ => giữ bản tất định.
$script:RgRetellSchema = '{"type":"object","additionalProperties":false,"properties":{"text":{"type":"string"}},"required":["text"]}'
function Invoke-RgDigestRetell([scriptblock]$Llm = $null, $Now = $null) {
    if ($null -eq $Now) { $Now = Get-Date }
    $d = Read-RgDigest; if (-not $d) { return [pscustomobject]@{ ok = $false; reason = 'Chưa có bản tin.' } }
    $cfg = Get-RgDiagCfg; $usage = Get-RgDiagUsage $Now
    if ([int]$usage.calls -ge [int]$cfg.maxCallsPerDay -or [double]$usage.costUsd -ge [double]$cfg.maxCostUsdPerDay) { return [pscustomobject]@{ ok = $false; reason = 'Đã hết hạn mức AI của hôm nay.' } }
    $pname = 'test'
    if (-not $Llm) {
        $prov = Get-RgDiagnosisProvider; if (-not $prov) { return [pscustomobject]@{ ok = $false; reason = 'Chưa có nhà cung cấp AI nào dùng được.' } }
        $pname = [string]$prov.id; $tmo = [int]$cfg.timeoutSec; $bud = [double]$cfg.maxBudgetUsd
        $Llm = { param($p, $s) Invoke-RgLlmJson -Prompt $p -Schema $s -Provider $prov -TimeoutSec $tmo -MaxBudgetUsd $bud -Effort 'low' }.GetNewClosure()
    }
    Add-RgDiagUsage $Now 1 0.0
    try {
        $prompt = "Bạn viết bản tin tuần ngắn (3-5 câu tiếng Việt, giọng bình tĩnh, không phóng đại) cho người dùng công cụ Resource Guard. CHỈ dùng các con số có trong DỮ KIỆN; KHÔNG thêm số mới, KHÔNG khuyên làm điều gì ngoài dữ kiện. Máy khoẻ thì nói máy khoẻ.`nDỮ KIỆN: " + (ConvertTo-Json -InputObject ([ordered]@{ headline = $d.headline; lines = $d.lines; facts = $d.facts }) -Depth 5 -Compress)
        $r = & $Llm $prompt $script:RgRetellSchema
        $data = $(if ($r -and $r.PSObject.Properties['data']) { $r.data } else { $r })
        if ($r -and $r.PSObject.Properties['provider'] -and [string]$r.provider) { $pname = [string]$r.provider }
        $cost = 0.0; if ($r -and $r.PSObject.Properties['costUsd'] -and $null -ne $r.costUsd) { try { $cost = [double]$r.costUsd } catch { } }
        $shape = Test-RgJsonShape $data (ConvertFrom-Json $script:RgRetellSchema); if ($shape) { throw "Câu trả lời sai dạng: $shape" }
        $txt = Clear-RgDiagText $data.text 600
        $allowed = Get-RgAllowedNumbers @($d.facts, $d.lines)
        $bad = @(Get-RgUngroundedNumbers $txt $allowed)
        Add-RgDiagUsage $Now 0 $cost
        if (-not $txt -or $bad.Count -gt 0) { return [pscustomobject]@{ ok = $false; reason = 'AI kể lại có con số không có trong dữ kiện nên bị loại; giữ bản tất định.' } }
        $d | Add-Member -NotePropertyName retold -NotePropertyValue ([pscustomobject][ordered]@{ ts = (Get-RgStampLocal $Now); text = $txt; provider = $pname }) -Force
        Write-RgFileAtomic (Get-RgDigestPath) (ConvertTo-Json -InputObject $d -Depth 6 -Compress)
        return [pscustomobject]@{ ok = $true; text = $txt }
    } catch { return [pscustomobject]@{ ok = $false; reason = 'AI không kể lại được: ' + [string]$_.Exception.Message } }
}

# ---------- D4.3 Ô hỏi ----------

function Get-RgAskPath { return (Get-RgStatePath 'ask-last.json') }
function Read-RgAsk { $p = Get-RgAskPath; if (-not (Test-Path -LiteralPath $p)) { return $null }; try { return (ConvertFrom-Json (Read-RgFileShared $p)) } catch { return $null } }

# Ca giả cho câu hỏi tự do: "phát hiện" gom evidence của mọi phát hiện đang có để AI dẫn được, và câu mẫu là bản tóm tắt các phát hiện (chạy được khi không có AI).
function New-RgQuestionCase([string]$Question, $Res) {
    $fs = @($Res.findings | ForEach-Object { $_ })
    $ev = @($fs | ForEach-Object { $_.evidence } | ForEach-Object { $_ })
    $adv = @($fs | ForEach-Object { $_.advice } | ForEach-Object { $_ } | Select-Object -Unique)
    $sum = if ($fs.Count) { (Get-RgHealthLine $Res) + ' ' + ((@($fs | Select-Object -First 3 | ForEach-Object { $_.summary })) -join ' ') } else { Get-RgHealthLine $Res }
    if ($sum.Length -gt 600) { $sum = $sum.Substring(0, 600) }
    $worst = 'info'; foreach ($f in $fs) { if ((Get-RgSeverityRank $f.severity) -gt (Get-RgSeverityRank $worst)) { $worst = [string]$f.severity } }
    $pf = [pscustomobject][ordered]@{ id = 'ask|hoi'; detector = 'ask'; subject = 'hoi'; severity = $worst; confidence = 'medium'; confidenceScore = 0.6; since = (Get-Date).ToString('yyyy-MM-dd'); evidence = $ev; summary = $sum; advice = $adv; dataSufficiency = $null }
    return [pscustomobject][ordered]@{ fingerprint = 'ask|hoi'; detector = 'ask'; subject = 'hoi'; status = 'mới'; severity = $worst; peakSeverity = $worst; occurrences = 1; latest = $pf; diagnoses = @(); treatments = @(); question = $Question }
}
function Invoke-RgQuestion([string]$Question, [scriptblock]$Llm = $null, $Ctx = $null, $Now = $null, [switch]$LocalProvider) {
    if ($null -eq $Now) { $Now = Get-Date }
    $q = Clear-RgDiagText $Question 300
    if ($q.Length -lt 3) { throw 'Câu hỏi quá ngắn.' }
    if (-not $Ctx) { $Ctx = Get-RgSymptomContext $Now }
    $res = Get-RgFindings $Ctx
    $case = New-RgQuestionCase $q $res
    $d = Invoke-RgDiagnosis -Fingerprint 'ask|hoi' -PseudoCase $case -Question $q -Llm $Llm -Ctx $Ctx -Now $Now -LocalProvider:$LocalProvider
    $rec = [pscustomobject][ordered]@{ v = 1; ts = (Get-RgStampLocal $Now); question = $q; source = [string]$d.source; reason = [string]$d.reason; answer = $d; healthLine = (Get-RgHealthLine $res) }
    Write-RgFileAtomic (Get-RgAskPath) (ConvertTo-Json -InputObject $rec -Depth 9 -Compress)
    return $rec
}
