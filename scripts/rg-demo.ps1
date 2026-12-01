# rg-demo.ps1 - chế độ demo (plan-experience E5.2): chạy Resource Guard trên DỮ LIỆU GIẢ trong một thư mục tạm riêng để thử và chụp ảnh mà không cần máy có bệnh thật.
#   rg demo [bệnh]           # nạp 45 ngày lịch sử giả có sẵn một "bệnh" (mặc định ram-baseline-rise), chạy server ngầm ở cổng riêng, in URL
#   rg demo stop             # dừng server demo và xoá thư mục demo
#   Bệnh: healthy | ram-leak | ram-baseline-rise | wsl-holding | disk-filling | repeat-orphans | startup-junk | commit-pressure | build-heavier | av-during-build | uptime-growth | idle-cpu
# Không đụng ~\.agent-resource: dữ liệu demo nằm ở %TEMP%\rg-demo-*, cấu hình trỏ thư mục dọn dẹp/kiểm kê vào các thư mục rỗng giả, tự dọn tắt.
# Lưu ý: lịch sử, ca bệnh, bản tin là GIẢ; số RAM/ổ hiện tại trên màn hình vẫn là của máy này (đo trực tiếp).
[CmdletBinding()]
param([string]$Disease = 'ram-baseline-rise', [int]$Port = 8800, [switch]$NoOpen, [switch]$Stop, [string]$DemoHome = '')
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$srv = Join-Path $PSScriptRoot 'rg-server.ps1'
$tmpRoot = [IO.Path]::GetTempPath().TrimEnd('\')
$pointer = if ($env:RG_DEMO_POINTER) { $env:RG_DEMO_POINTER } else { Join-Path $tmpRoot 'rg-demo-home.txt' }

function Test-DemoHome([string]$P) { return ($P -and (Split-Path $P -Leaf) -like 'rg-demo-*' -and (Split-Path $P -Parent).TrimEnd('\') -eq $tmpRoot) }   # chỉ xoá đúng thư mục demo do chính lệnh này tạo
function Stop-Demo {
    if (-not (Test-Path -LiteralPath $pointer)) { 'Không có demo nào đang chạy.'; return }
    $h = ([IO.File]::ReadAllText($pointer)).Trim()
    if (-not (Test-DemoHome $h)) { Remove-Item -LiteralPath $pointer -Force -ErrorAction SilentlyContinue; 'Con trỏ demo không hợp lệ; đã bỏ qua (không xoá gì).'; return }
    $env:AGENT_RESOURCE_HOME = Join-Path $h 'home'
    try { & $srv -Stop -Force | Out-Null } catch { }
    Start-Sleep -Milliseconds 800
    if (Test-Path -LiteralPath $h) { Remove-Item -LiteralPath $h -Recurse -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $pointer -Force -ErrorAction SilentlyContinue
    'Đã dừng demo và xoá thư mục demo.'
}
if ($Stop) { Stop-Demo; return }

$known = @('healthy', 'ram-leak', 'ram-baseline-rise', 'wsl-holding', 'disk-filling', 'repeat-orphans', 'startup-junk', 'commit-pressure', 'build-heavier', 'av-during-build', 'uptime-growth', 'idle-cpu')
if ($known -notcontains $Disease) { throw "Bệnh không hợp lệ: $Disease. Chọn một trong: $($known -join ', ')" }
if (Test-Path -LiteralPath $pointer) { Stop-Demo | Out-Null }   # mỗi lúc chỉ một demo

$h = if ($DemoHome) { $DemoHome } else { Join-Path $tmpRoot ('rg-demo-' + [guid]::NewGuid().ToString('N').Substring(0, 8)) }
if (-not (Test-DemoHome $h)) { throw 'DemoHome phải nằm trực tiếp trong thư mục tạm và tên bắt đầu bằng rg-demo-.' }
foreach ($d in 'home', 'fake\ws', 'fake\tmp', 'fake\cache', 'fake\dl', 'fake\apps', 'fake\docs') { [void](New-Item -ItemType Directory -Force -Path (Join-Path $h $d)) }
$env:AGENT_RESOURCE_HOME = Join-Path $h 'home'
. (Join-Path $PSScriptRoot 'rg-common.ps1')
. (Join-Path $PSScriptRoot 'rg-policy.ps1')
. (Join-Path $PSScriptRoot 'rg-demo-data.ps1')
$cfg = Get-Content (Join-Path $root 'config.default.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$cfg.scan.autoRefreshHours = 0
$cfg.cleanup.workspaceRoots = @((Join-Path $h 'fake\ws')); $cfg.cleanup | Add-Member -NotePropertyName autoRoots -NotePropertyValue $false -Force
$cfg.cleanup.tempRoot = Join-Path $h 'fake\tmp'
$cfg.cleanup.cacheDirs = [pscustomobject]@{ 'fake-cache' = (Join-Path $h 'fake\cache') }
$cfg.cleanup.vhdxGlobs = @()
$cfg.cleanup.staleRepo = [pscustomobject]@{ minInactiveDays = 90; minMB = 0 }
$cfg.cleanup.largeItem = [pscustomobject]@{ roots = @((Join-Path $h 'fake\dl')); minMB = 0; minInactiveDays = 60 }
$cfg.cleanup.apps = [pscustomobject]@{ roots = @((Join-Path $h 'fake\apps')); minMB = 0; minInactiveDays = 180; exclude = @('Windows*') }
$cfg | Add-Member -NotePropertyName inventory -NotePropertyValue ([pscustomobject]@{ roots = @((Join-Path $h 'fake\docs')); hiddenRoots = @() }) -Force
$cfg.agents.evaluator.provider = 'auto'
[IO.File]::WriteAllText((Join-Path $env:AGENT_RESOURCE_HOME 'config.json'), (ConvertTo-Json $cfg -Depth 8), (New-Object Text.UTF8Encoding($false)))
$now = Get-Date
[void](New-RgDiseaseFixture -Disease $Disease -Now $now)
$res = Get-RgFindings -Now $now; Save-RgFindings $res; [void](Update-RgCases $res $now); [void](Update-RgDigest $null $now -Force)
# Demo không cần hộp chào mừng lần đầu (người xem demo đã chủ động mở nó).
Write-RgFileAtomic (Join-Path $env:AGENT_RESOURCE_HOME 'state\setup.json') (ConvertTo-Json -InputObject ([ordered]@{ firstRunDone = $true; doneUtc = (Get-Date).ToUniversalTime().ToString('o') }) -Compress)
Write-RgFileAtomic (Join-Path $env:AGENT_RESOURCE_HOME 'state\demo.json') (ConvertTo-Json -InputObject ([ordered]@{ v = 1; disease = $Disease; createdUtc = (Get-Date).ToUniversalTime().ToString('o') }) -Compress)
[IO.File]::WriteAllText($pointer, $h, (New-Object Text.UTF8Encoding($false)))
& $srv -Port $Port -Detach -NoOpen:$NoOpen -NoToast
"Demo '$Disease' đang chạy trên dữ liệu giả. Dừng bằng: .\rg.ps1 demo stop"
