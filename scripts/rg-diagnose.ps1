# rg-diagnose.ps1 - một lượt chẩn đoán AI cho MỘT ca (plan-experience D3), chạy ở process riêng do người dùng bấm "Hỏi AI".
# Đọc ca cần chẩn đoán từ state\diagnose.request.json (do server ghi; không nhận tham số dòng lệnh để khỏi lệ thuộc quote).
# Kết quả vào state\cases.json; lỗi/vượt trần/không có provider => kết luận mẫu tất định kèm lý do (xem Invoke-RgDiagnosis).
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'rg-common.ps1')
. (Join-Path $PSScriptRoot 'rg-policy.ps1')
$jobFile = 'diagnose.progress.json'
$started = (Get-Date).ToUniversalTime().ToString('o')
function Set-Job([string]$Status, [string]$Msg = '', $Extra = $null) {
    $o = [ordered]@{ pid = $PID; status = $Status; message = $Msg; startedUtc = $started; updatedUtc = (Get-Date).ToUniversalTime().ToString('o') }
    if ($Extra) { foreach ($k in $Extra.Keys) { $o[$k] = $Extra[$k] } }
    Write-RgJobState $jobFile $o
}
try {
    $cur = Get-RgJobState $jobFile
    if ($cur -and $cur.status -eq 'running' -and [int]$cur.pid -ne $PID) { return }
    try { [Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch { }
    $req = $null
    try { $req = ConvertFrom-Json (Read-RgFileShared (Join-Path (Initialize-RgHome) 'state\diagnose.request.json')) } catch { }
    if ($req -and [string]$req.question) {   # ô hỏi (D4.3): cùng vòng chẩn đoán có công cụ, ca giả không lưu vào cases.json
        Set-Job 'running' 'đang trả lời câu hỏi'
        $a = Invoke-RgQuestion ([string]$req.question)
        Set-Job 'done' $(if ($a.source -eq 'ai') { 'AI đã trả lời' } else { [string]$a.reason }) ([ordered]@{ kind = 'question'; source = [string]$a.source })
        return
    }
    if ($req -and $req.digest) {   # AI kể lại bản tin tuần (qua bộ lọc số liệu gốc)
        Set-Job 'running' 'đang kể lại bản tin'
        $rt = Invoke-RgDigestRetell
        Set-Job $(if ($rt.ok) { 'done' } else { 'error' }) $(if ($rt.ok) { 'AI đã kể lại bản tin' } else { [string]$rt.reason }) ([ordered]@{ kind = 'digest' })
        return
    }
    if (-not $req -or -not [string]$req.id) { Set-Job 'error' 'Không có yêu cầu chẩn đoán.'; exit 1 }
    Set-Job 'running' 'đang chẩn đoán' ([ordered]@{ id = [string]$req.id })
    $d = Invoke-RgDiagnosis -Fingerprint ([string]$req.id) -Force:([bool]$req.force)
    if (-not $d) { Set-Job 'error' 'Không có ca này.' ([ordered]@{ id = [string]$req.id }); exit 1 }
    $msg = $(if ($d.source -eq 'ai') { 'AI đã chẩn đoán' } else { [string]$d.reason })
    Set-Job 'done' $msg ([ordered]@{ id = [string]$req.id; source = [string]$d.source; cached = [bool]$d.cached })
}
catch {
    Write-RgLog 'diagnose-error' ([string]$_)
    Set-Job 'error' ([string]$_.Exception.Message)
    exit 1
}
