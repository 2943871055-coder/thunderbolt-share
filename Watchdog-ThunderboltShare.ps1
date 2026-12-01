# Watchdog-ThunderboltShare.ps1
# 看护进程：等待主程序退出后，删除就绪标记并移除对端盘符映射。
# 目的：即使主窗口被强制结束，也不会残留盘符。
# 采用阻塞等待（WaitForExit），不做轮询，不占用 CPU、不影响睡眠。

param(
    [Parameter(Mandatory = $true)][int]$ParentPid,
    [Parameter(Mandatory = $true)][string]$PeerIp,
    [string]$MarkerPath = ''
)

$ErrorActionPreference = 'SilentlyContinue'

# 1. 阻塞等待主进程退出（内核级等待，无轮询开销）
$p = Get-Process -Id $ParentPid -ErrorAction SilentlyContinue
if ($p) { $p.WaitForExit() }

Start-Sleep -Seconds 1

# 2. 删除就绪标记，避免对端误判本机仍在运行
if ($MarkerPath -and (Test-Path $MarkerPath)) {
    [System.IO.File]::Delete($MarkerPath)
}

# 3. 移除所有指向对端的盘符映射（多级兜底，与主程序一致）
$prefix = '\\' + $PeerIp + '\'
$maps = @(Get-SmbMapping -ErrorAction SilentlyContinue | Where-Object { $_.RemotePath -like ($prefix + '*') })
foreach ($mp in $maps) {
    $letter = $mp.LocalPath
    Remove-SmbMapping -LocalPath $letter -Force -ErrorAction SilentlyContinue
    if (-not (Get-SmbMapping -LocalPath $letter -ErrorAction SilentlyContinue)) { continue }

    & net use $letter /delete /y 2>$null | Out-Null
    if (-not (Get-SmbMapping -LocalPath $letter -ErrorAction SilentlyContinue)) { continue }

    $key = 'HKCU:\Network\' + $letter.TrimEnd(':')
    if (Test-Path $key) { Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue }
    & net use $letter /delete /y 2>$null | Out-Null
}
