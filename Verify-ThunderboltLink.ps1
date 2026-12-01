# Verify-ThunderboltLink.ps1
# 雷雳链路与共享状态自检（只读，无需管理员权限）
# 用法: powershell -NoProfile -ExecutionPolicy Bypass -File "D:\apps\ThunderboltShare\Verify-ThunderboltLink.ps1"

$ErrorActionPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$PeerV4   = '169.254.10.20'
$PeerName = 'Host-B'
$SharePath = 'D:\apps\ThunderboltShare\ThunderboltShareFile'

Write-Host '=========== 1. 雷雳适配器 ==========='
$ad = Get-NetAdapter | Where-Object {
    $_.InterfaceDescription -like '*Thunderbolt*' -and $_.InterfaceDescription -like '*Networking*'
} | Select-Object -First 1
if (-not $ad) {
    Write-Host '失败：未找到 Thunderbolt Networking 适配器'
} else {
    $ad | Select-Object Name, InterfaceDescription, Status, LinkSpeed, MacAddress |
        Format-List | Out-String | Write-Host
    $Idx = $ad.ifIndex

    Write-Host '=========== 2. 地址 ==========='
    Get-NetIPAddress -InterfaceIndex $Idx -AddressFamily IPv4, IPv6 |
        Select-Object IPAddress, PrefixLength, AddressState |
        Format-Table -AutoSize | Out-String | Write-Host

    Write-Host '=========== 3. 邻居 ==========='
    Get-NetNeighbor -InterfaceIndex $Idx -AddressFamily IPv4 |
        Where-Object { $_.IPAddress -notlike '224.*' -and $_.IPAddress -ne '255.255.255.255' } |
        Select-Object IPAddress, LinkLayerAddress, State |
        Format-Table -AutoSize | Out-String | Write-Host
}

Write-Host '=========== 4. 连通性 ==========='
$r = Test-Connection -ComputerName $PeerV4 -Count 4 -ErrorAction SilentlyContinue
if ($r) {
    $avg = ($r | Measure-Object -Property ResponseTime -Average).Average
    Write-Host ('IPv4 ping : ' + $r.Count + '/4 通, 平均 ' + [math]::Round($avg, 2) + ' ms')
} else {
    Write-Host 'IPv4 ping : 不通'
}
foreach ($p in 445, 139) {
    Write-Host ('TCP ' + $PeerV4 + ':' + $p + ' -> ' + (Test-NetConnection -ComputerName $PeerV4 -Port $p -InformationLevel Quiet -WarningAction SilentlyContinue))
}

Write-Host '=========== 5. 名称解析 ==========='
$n = Resolve-DnsName -Name $PeerName -ErrorAction SilentlyContinue
if ($n) { $n | Select-Object Name, IPAddress | Format-Table -AutoSize | Out-String | Write-Host }
else { Write-Host ($PeerName + ' 未解析') }

Write-Host '=========== 6. 本机共享 ==========='
$s = Get-SmbShare -Name 'ThunderboltShareFile', 'TBShare' -ErrorAction SilentlyContinue
if ($s) {
    $s | Select-Object Name, Path | Format-Table -AutoSize | Out-String | Write-Host
    Get-SmbShareAccess -Name 'ThunderboltShareFile' -ErrorAction SilentlyContinue |
        Format-Table -AutoSize | Out-String | Write-Host
} else {
    Write-Host '共享未配置（请以管理员身份运行 Setup-ThunderboltShare.ps1）'
}
Write-Host ('共享目录: ' + $SharePath + '  存在=' + (Test-Path $SharePath))

Write-Host '=========== 7. 当前盘符映射 ==========='
$m = Get-SmbMapping
if ($m) { $m | Select-Object LocalPath, RemotePath, Status | Format-Table -AutoSize | Out-String | Write-Host }
else { Write-Host '无映射（未启动 ThunderboltShare.ps1，属正常状态）' }

Write-Host '=========== 8. 防火墙规则 ==========='
$f = Get-NetFirewallRule -DisplayName 'TB-Share-*' -ErrorAction SilentlyContinue
if ($f) { $f | Select-Object DisplayName, Enabled, Direction, Action | Format-Table -AutoSize | Out-String | Write-Host }
else { Write-Host '未找到 TB-Share-* 规则（或需管理员权限读取）' }
