# tests\Eval-Diagnosis.ps1 - chấm chất lượng chẩn đoán AI trên fixture bệnh GIẢ (plan-experience D3.7). KHÔNG chạy trong CI.
# Gọi provider AI thật (có thể tốn tiền, tối đa maxBudgetUsd mỗi ca) nhưng chỉ với dữ liệu giả sinh từ tests\fixtures\Diseases.ps1 trong thư mục tạm; không đụng dữ liệu thật.
# Cách chấm: ca được coi là ĐÚNG khi (1) bộ dò tạo đúng ca của bệnh cài sẵn, (2) giả thuyết đứng đầu dẫn ít nhất một evidence của đúng bệnh đó, và (3) tiêu đề + nguyên nhân giả thuyết đầu nêu đúng từ khoá đặc trưng của bệnh.
# Dùng:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Eval-Diagnosis.ps1 -ProviderId claude            # provider đã khai trong config (claude|codex|gemini|ollama|openai)
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Eval-Diagnosis.ps1 -Template                   # đối chứng: chẩn đoán mẫu tất định, không gọi AI (kỳ vọng 100%)
#   ... -Diseases ram-leak,wsl-holding   chạy một phần;   -OutFile kq.json   ghi kết quả từng ca
# Cuối log: "EVAL-RESULT correct=N total=M rate=R". Mục tiêu: >= 80% (plan 5.4/D3.7); ghi tỉ lệ vào plan-experience.md mục 11.
[CmdletBinding()]
param([string]$ProviderId = '', [string[]]$Diseases = @(), [switch]$Template, [string]$OutFile = '', [int]$Seed = 7)
$ErrorActionPreference = 'Stop'
try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = [Diagnostics.ProcessPriorityClass]::Normal } catch { }
$root = Split-Path $PSScriptRoot -Parent
$sandbox = Join-Path ([IO.Path]::GetTempPath()) ("rg-eval-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Force -Path (Join-Path $sandbox 'home'))
$env:AGENT_RESOURCE_HOME = Join-Path $sandbox 'home'
Copy-Item (Join-Path $root 'config.default.json') (Join-Path $env:AGENT_RESOURCE_HOME 'config.json')
. (Join-Path $root 'scripts\rg-common.ps1')
. (Join-Path $root 'scripts\rg-policy.ps1')
. (Join-Path $PSScriptRoot 'fixtures\Diseases.ps1')

# [id finding mong đợi, từ khoá đặc trưng của bệnh (regex, không phân biệt hoa thường)]
$expect = [ordered]@{
    'ram-leak'          = @('ram-leak|leaky', 'rò|leak|giữ lại|không trả|tăng đều|tăng dần')
    'ram-baseline-rise' = @('ram-baseline-rise|ram', 'nền|phần mềm|cài|khởi động|BigApp')
    'wsl-holding'       = @('wsl-holding|wsl', 'WSL|vmmem|Docker|máy ảo')
    'disk-filling'      = @('disk-filling|disk:C', 'đầy|node_modules|lớn dần|tăng|build|cache')
    'repeat-orphans'    = @('repeat-orphans|orphans', 'sót|mồ côi|orphan|tiến trình con|agent')
    'startup-junk'      = @('startup-junk|run:helperx', 'khởi động|startup|HelperX')
    'commit-pressure'   = @('commit-pressure|commit', 'commit|cam kết|hoán đổi|pagefile')
    'build-heavier'     = @('build-heavier|shop-admin|build', 'build|nhiều RAM hơn|nặng')
    'av-during-build'   = @('av-during-build|av-scan', 'virus|MsMpEng|Defender|lập chỉ mục|quét|index')
    'uptime-growth'     = @('uptime-growth|uptime', 'khởi động lại|chạy lâu|uptime|phình|tăng dần')
    'idle-cpu'          = @('idle-cpu|cpu', 'CPU|miner|rảnh|nền')
}
$Diseases = @($Diseases | ForEach-Object { ([string]$_) -split ',' } | Where-Object { $_ })   # -File truyền 'a,b' thành một chuỗi
$list = @(if ($Diseases.Count) { $Diseases } else { $expect.Keys })
$bad = @($list | Where-Object { -not $expect.Contains($_) })
if ($bad.Count) { Write-Host "Bệnh không có trong fixture: $($bad -join ', ')" -ForegroundColor Red; exit 1 }
$rows = @(); $correct = 0
try {
    if (-not $Template) {
        if ($ProviderId) { [void](Set-RgEvaluatorChoice $ProviderId) }
        $prov = Get-RgDiagnosisProvider
        if (-not $prov) { Write-Host 'Chưa có nhà cung cấp AI nào dùng được (hoặc -ProviderId chưa sẵn sàng). Dùng -Template để chạy đối chứng không AI.' -ForegroundColor Yellow; exit 2 }
        Write-Host ("Provider: {0} (model '{1}', cục bộ: {2})" -f $prov.id, $prov.model, $prov.local)
    }
    $now = [datetime]'2026-12-01 14:20:00'
    foreach ($dz in $list) {
        $exId = $expect[$dz][0]; $rx = $expect[$dz][1]
        [void](New-RgDiseaseFixture -Disease $dz -Now $now -Seed $Seed)
        foreach ($f0 in 'cases.json', 'diagnosis-usage.json') { Remove-Item -LiteralPath (Join-Path $env:AGENT_RESOURCE_HOME "state\$f0") -Force -ErrorAction SilentlyContinue }
        $res = Get-RgFindings -Now $now
        [void](Update-RgCases $res $now)
        $case = @(Read-RgCases | Where-Object { [string]$_.fingerprint -eq $exId })[0]
        $row = [ordered]@{ disease = $dz; detected = [bool]$case; source = ''; title = ''; topCause = ''; ok = $false; why = '' }
        if (-not $case) { $row.why = 'bộ dò không tạo ca' }
        else {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $d = $(if ($Template) { New-RgTemplateDiagnosis $case.latest } else { Invoke-RgDiagnosis -Fingerprint $exId -Force -Now $now })
            $row.source = [string]$d.source; $row.title = [string]$d.title; $row.ms = [int]$sw.ElapsedMilliseconds
            $top = @($d.hypotheses)[0]; $row.topCause = [string]$top.cause
            $det = ($exId -split '\|')[0]
            $evOk = @(@($top.evidence) | Where-Object { ([string]$_) -like "$det*" }).Count -gt 0
            $kwOk = (($row.title + ' ' + $row.topCause) -match "(?i)($rx)")
            $row.ok = [bool]($evOk -and $kwOk)
            if (-not $evOk) { $row.why = 'giả thuyết đầu không dẫn evidence của bệnh' } elseif (-not $kwOk) { $row.why = 'nguyên nhân không nêu từ khoá đặc trưng' }
            if (-not $Template -and $row.source -ne 'ai') { $row.why = 'AI không trả kết quả dùng được: ' + [string]$d.reason; $row.ok = $false }
        }
        if ($row.ok) { $correct++ }
        $rows += [pscustomobject]$row
        Write-Host ("  {0}  {1,-18} [{2}] {3}{4}" -f $(if ($row.ok) { 'ĐÚNG' } else { 'SAI ' }), $dz, $row.source, $row.topCause, $(if ($row.why) { "  <= $($row.why)" } else { '' }))
    }
}
finally {
    Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\AGENT_RESOURCE_HOME -ErrorAction SilentlyContinue
}
$rate = if ($rows.Count) { [math]::Round(100.0 * $correct / $rows.Count, 0) } else { 0 }
if ($OutFile) { [IO.File]::WriteAllText($OutFile, (ConvertTo-Json -InputObject ([ordered]@{ ts = (Get-Date).ToString('o'); template = [bool]$Template; provider = $ProviderId; correct = $correct; total = $rows.Count; rate = $rate; rows = $rows }) -Depth 5), (New-Object Text.UTF8Encoding($false))) }
Write-Host ("EVAL-RESULT correct={0} total={1} rate={2}" -f $correct, $rows.Count, $rate)
exit 0
