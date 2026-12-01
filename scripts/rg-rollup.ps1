# rg-rollup.ps1 - một lượt ghi chép dài hạn (plan-experience D1), chạy ở process riêng (server không bị chặn).
#   Gộp metrics thành rollup giờ/ngày, cập nhật danh bạ tiến trình, nhật ký thay đổi hệ thống, đỉnh RAM theo tác vụ, rồi dọn theo hạn giữ.
#   -Force : bỏ cổng "20 giờ" của quét thay đổi hệ thống.
[CmdletBinding()]
param([switch]$Force)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'rg-common.ps1')
. (Join-Path $PSScriptRoot 'rg-policy.ps1')   # Write-RgJobState / Get-RgJobState
$jobFile = 'rollup.progress.json'
$started = (Get-Date).ToUniversalTime().ToString('o')
function Set-Job([string]$Status, [string]$Msg = '') {
    Write-RgJobState $jobFile ([ordered]@{ pid = $PID; status = $Status; message = $Msg; startedUtc = $started; updatedUtc = (Get-Date).ToUniversalTime().ToString('o') })
}
try {
    $cur = Get-RgJobState $jobFile
    if ($cur -and $cur.status -eq 'running' -and [int]$cur.pid -ne $PID) { return }   # đã có lượt khác đang chạy
    try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'Idle' } catch { }
    Set-Job 'running' 'đang ghi chép dài hạn'
    $r = Invoke-RgLongtermRun -Force:$Force
    $msg = 'giờ +{0}, ngày +{1}' -f [int]$r.hours.added, [int]$r.days.added
    Write-RgLog 'rollup-done' ([ordered]@{ hours = [int]$r.hours.added; days = [int]$r.days.added; changes = [int]$r.changes.events; peaks = [int]$r.peaks.added })
    Set-Job 'done' $msg
}
catch {
    Write-RgLog 'rollup-error' ([string]$_)
    Set-Job 'error' ([string]$_.Exception.Message)
    exit 1
}
