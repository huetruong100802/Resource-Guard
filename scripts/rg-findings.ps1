# rg-findings.ps1 - một lượt dò triệu chứng (plan-experience D2), chạy ở process riêng mỗi ~15 phút. Ghi state\findings.json.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'rg-common.ps1')
. (Join-Path $PSScriptRoot 'rg-policy.ps1')
$jobFile = 'findings.progress.json'
$started = (Get-Date).ToUniversalTime().ToString('o')
function Set-Job([string]$Status, [string]$Msg = '') {
    Write-RgJobState $jobFile ([ordered]@{ pid = $PID; status = $Status; message = $Msg; startedUtc = $started; updatedUtc = (Get-Date).ToUniversalTime().ToString('o') })
}
try {
    $cur = Get-RgJobState $jobFile
    if ($cur -and $cur.status -eq 'running' -and [int]$cur.pid -ne $PID) { return }
    try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'Idle' } catch { }
    Set-Job 'running' 'đang dò triệu chứng'
    $res = Get-RgFindings
    Save-RgFindings $res
    try { [void](Update-RgCases $res); [void](Test-RgFollowUps); [void](Update-RgDigest) } catch { Write-RgLog 'cases-error' ([string]$_.Exception.Message) }   # hồ sơ ca bệnh + kiểm đơn đến hạn (D3); không gọi AI ở đây
    Write-RgLog 'findings-done' ([ordered]@{ count = @($res.findings).Count; dataDays = $res.dataDays; learning = $res.learning })
    Set-Job 'done' ("{0} điều đáng chú ý" -f @($res.findings).Count)
}
catch {
    Write-RgLog 'findings-error' ([string]$_)
    Set-Job 'error' ([string]$_.Exception.Message)
    exit 1
}
