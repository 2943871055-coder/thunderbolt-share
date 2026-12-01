# ==================================================================
#  Setup-ThunderboltShare.ps1   （需以管理员身份运行）
#  作用：把本机共享目录迁移到 D:\apps\ThunderboltShare\ThunderboltShareFile
#        重建 SMB 共享（ThunderboltShareFile，并保留 TBShare 兼容别名）
#        重设 NTFS 权限、防火墙规则（仅对端地址放通）、专用账号
#  特性：幂等，可重复运行；日志 D:\apps\ThunderboltShare\setup-log.txt
# ==================================================================

$ErrorActionPreference = 'Continue'

$Base      = 'D:\apps\ThunderboltShare'
$SharePath = Join-Path $Base 'ThunderboltShareFile'
$ShareName = 'ThunderboltShareFile'
$AliasName = 'TBShare'
$Acct      = 'tbshare'
$AcctPw    = 'PUT_YOUR_SHARE_PASSWORD'
$OldPath   = 'D:\apps\ThunderboltShare'
$PeerV4    = '169.254.10.20'
$PeerV6    = 'fe80::5555:6666:7777:8888'

New-Item -ItemType Directory -Force -Path $Base | Out-Null
$Log = Join-Path $Base 'setup-log.txt'
Start-Transcript -Path $Log -Force | Out-Null

function Step([string]$m) { Write-Host ''; Write-Host ('=== ' + $m) }

$pr = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host '错误：必须以管理员身份运行本脚本。'
    Stop-Transcript | Out-Null
    exit 1
}
Write-Host ('Elevated: True   Host: ' + $env:COMPUTERNAME + '   Time: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))

# ---------- 1. 目录 ----------
Step '1. 创建目录'
foreach ($d in $Base, $SharePath, (Join-Path $SharePath 'ToHost-B'), (Join-Path $SharePath 'FromHost-B')) {
    New-Item -ItemType Directory -Force -Path $d | Out-Null
    Write-Host ('  ' + $d)
}

# ---------- 1.5 锁定雷雳 IPv4 ----------
Step '1.5 锁定雷雳 IPv4（防止重启后地址漂移）'
$tbAd = Get-NetAdapter | Where-Object {
    $_.InterfaceDescription -like '*Thunderbolt*' -and $_.InterfaceDescription -like '*Networking*'
} | Select-Object -First 1
if ($tbAd) {
    $tbIdx = $tbAd.ifIndex
    $curIp = Get-NetIPAddress -InterfaceIndex $tbIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($curIp -and $curIp.PrefixOrigin -eq 'Manual') {
        Write-Host ('  已是静态地址: ' + $curIp.IPAddress + '/' + $curIp.PrefixLength)
    } elseif ($curIp) {
        $keep = $curIp.IPAddress
        Get-NetIPAddress -InterfaceIndex $tbIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
        Set-NetIPInterface -InterfaceIndex $tbIdx -AddressFamily IPv4 -Dhcp Disabled -ErrorAction SilentlyContinue
        New-NetIPAddress -InterfaceIndex $tbIdx -IPAddress $keep -PrefixLength 16 -ErrorAction SilentlyContinue | Out-Null
        $newIp = Get-NetIPAddress -InterfaceIndex $tbIdx -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($newIp) {
            Write-Host ('  已锁定: ' + $newIp.IPAddress + '/' + $newIp.PrefixLength + '  来源=' + $newIp.PrefixOrigin)
        } else {
            Write-Host '  锁定失败，已回退为自动地址'
            Set-NetIPInterface -InterfaceIndex $tbIdx -AddressFamily IPv4 -Dhcp Enabled -ErrorAction SilentlyContinue
        }
    } else {
        Write-Host '  适配器当前无 IPv4，跳过'
    }
} else {
    Write-Host '  未找到雷雳适配器，跳过'
}

# ---------- 2. 迁移旧共享目录内容（复制，不删除旧目录） ----------
Step '2. 迁移旧目录内容'
if (Test-Path $OldPath) {
    $items = Get-ChildItem -Path $OldPath -Force -ErrorAction SilentlyContinue
    if ($items) {
        foreach ($i in $items) {
            Copy-Item -Path $i.FullName -Destination $SharePath -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host ('  copied: ' + $i.Name)
        }
    } else {
        Write-Host '  旧目录为空，无需迁移'
    }
    Write-Host ('  旧目录 ' + $OldPath + ' 已保留，可手动删除')
} else {
    Write-Host '  无旧目录'
}

# ---------- 3. NTFS 权限 ----------
Step '3. NTFS 权限（tbshare: 修改）'
try {
    $acl  = Get-Acl $SharePath
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $Acct, 'Modify', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
    $acl.AddAccessRule($rule)
    Set-Acl -Path $SharePath -AclObject $acl
    Write-Host '  OK'
} catch {
    Write-Host ('  警告: ' + $_.Exception.Message)
}

# ---------- 4. 账号 ----------
Step '4. 专用账号'
$exists = $false
try { $exists = [bool](Get-LocalUser -Name $Acct -ErrorAction Stop) } catch { $exists = $false }
$sec = ConvertTo-SecureString $AcctPw -AsPlainText -Force
if (-not $exists) {
    New-LocalUser -Name $Acct -Password $sec -FullName 'Thunderbolt Share' `
        -Description 'Thunderbolt P2P file share account' -PasswordNeverExpires -ErrorAction SilentlyContinue | Out-Null
    Write-Host '  已创建'
} else {
    Set-LocalUser -Name $Acct -Password $sec -PasswordNeverExpires $true -ErrorAction SilentlyContinue
    Write-Host '  已存在，口令已重置'
}

# ---------- 5. SMB 共享 ----------
Step '5. SMB 共享'
foreach ($name in @($ShareName, $AliasName)) {
    if (Get-SmbShare -Name $name -ErrorAction SilentlyContinue) {
        Remove-SmbShare -Name $name -Force -ErrorAction SilentlyContinue
        Write-Host ('  移除旧共享 ' + $name)
    }
    New-SmbShare -Name $name -Path $SharePath -FullAccess $Acct `
        -Description 'Thunderbolt P2P share' -ErrorAction SilentlyContinue | Out-Null
    Write-Host ('  建立共享 ' + $name + '  ->  ' + $SharePath)
}
Get-SmbShare -Name $ShareName, $AliasName -ErrorAction SilentlyContinue |
    Select-Object Name, Path | Format-Table -AutoSize | Out-String | Write-Host

# ---------- 6. 防火墙（仅对端地址） ----------
Step '6. 防火墙规则（仅对端地址放通）'
$remote = @($PeerV4, $PeerV6)
foreach ($r in @(
    @{ N = 'TB-Share-SMB-In';     P = '445'; T = 'TCP' },
    @{ N = 'TB-Share-NetBIOS-In'; P = '139'; T = 'TCP' })) {
    Remove-NetFirewallRule -DisplayName $r.N -ErrorAction SilentlyContinue
    New-NetFirewallRule -DisplayName $r.N -Direction Inbound -Action Allow -Protocol $r.T `
        -LocalPort $r.P -RemoteAddress $remote -Profile Any -Enabled True -ErrorAction SilentlyContinue | Out-Null
    Write-Host ('  ' + $r.N + '  ' + $r.T + '/' + $r.P)
}
Remove-NetFirewallRule -DisplayName 'TB-Share-ICMPv4-In' -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName 'TB-Share-ICMPv4-In' -Direction Inbound -Action Allow -Protocol ICMPv4 `
    -IcmpType 8 -RemoteAddress $PeerV4 -Profile Any -Enabled True -ErrorAction SilentlyContinue | Out-Null
Write-Host '  TB-Share-ICMPv4-In  ICMPv4 echo'

$fps = 'FPS-SMB-In-TCP', 'FPS-NB_Session-In-TCP', 'FPS-ICMP4-ERQ-In', `
       'FPS-LLMNR-In-UDP', 'FPS-NB_Name-In-UDP', 'FPS-NB_Datagram-In-UDP'
Enable-NetFirewallRule -Name $fps -ErrorAction SilentlyContinue
Set-NetFirewallRule   -Name $fps -Profile Private -ErrorAction SilentlyContinue
Write-Host '  内置文件和打印机共享规则组：已启用（Private 配置文件）'

# ---------- 7. 验证 ----------
Step '7. 验证'
Write-Host ('共享存在      : ' + [bool](Get-SmbShare -Name $ShareName -ErrorAction SilentlyContinue))
Write-Host ('目录存在      : ' + (Test-Path $SharePath))
Write-Host ('对端 445 可达 : ' + (Test-NetConnection -ComputerName $PeerV4 -Port 445 -InformationLevel Quiet -WarningAction SilentlyContinue))
Write-Host ('对端 22  可达 : ' + (Test-NetConnection -ComputerName $PeerV4 -Port 22 -InformationLevel Quiet -WarningAction SilentlyContinue))

$fin = Join-Path $Base 'DONE.txt'
($(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  OK  share=\\' + $env:COMPUTERNAME + '\' + $ShareName +
 '  path=' + $SharePath + '  user=' + $Acct) | Out-File -FilePath $fin -Encoding utf8
Write-Host ('已写入 ' + $fin)

Stop-Transcript | Out-Null
