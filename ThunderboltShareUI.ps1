<#
  雷雳互传 —— 图形界面版
  ==================================================================
  设计原则：
    · 不常驻、不自启动：只有本窗口打开时才工作，关闭即全部撤销
    · 不申请任何电源请求（不调用 SetThreadExecutionState），不影响睡眠
    · 双方都打开本程序后才就绪，才出现共享盘符
    · 关闭窗口后：盘符消失、就绪标记删除
  ==================================================================
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ============ 本机配置（另一台电脑请只改这一段）============
$script:PeerIp         = '169.254.10.20'
$script:PeerName       = 'Host-B'
$script:PeerShares     = @('ThunderboltShareFile', 'TBShare')
$script:PeerUser       = 'tbshare'
$script:PeerPass       = 'PUT_YOUR_SHARE_PASSWORD'
$script:PreferredDrive = 'Z'
$script:LocalShareDir  = 'D:\apps\ThunderboltShare\ThunderboltShareFile'
$script:IntervalMs     = 2500
$script:HeartbeatSec   = 15
# ===========================================================

$script:MarkerName = '_ready_' + $env:COMPUTERNAME + '.txt'
$script:MarkerPath = Join-Path $script:LocalShareDir $script:MarkerName
$script:Mounted    = $null
$script:SessionOk  = $false
$script:LastState  = ''

# ---------------- 工具函数 ----------------
function Test-Tcp([string]$ip, [int]$port, [int]$timeoutMs = 600) {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $c.BeginConnect($ip, $port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($timeoutMs, $false)) { return $false }
        $c.EndConnect($iar)
        return $true
    } catch { return $false } finally { try { $c.Close() } catch { } }
}

function Get-FreeLetter {
    $used = @()
    foreach ($d in [System.IO.DriveInfo]::GetDrives()) { $used += $d.Name.Substring(0, 1).ToUpper() }
    foreach ($c in (@($script:PreferredDrive) + @('Y', 'X', 'W', 'V', 'U'))) {
        $u = $c.Substring(0, 1).ToUpper()
        if ($used -notcontains $u) { return $u }
    }
    return $null
}

function Remove-PeerMapping {
    # 稳健卸载：多级兜底，逐级校验，全部失败时保留状态以便下一轮重试
    $prefix = '\\' + $script:PeerIp + '\'
    $allOk = $true
    $maps = @(Get-SmbMapping -ErrorAction SilentlyContinue | Where-Object { $_.RemotePath -like ($prefix + '*') })
    foreach ($mp in $maps) {
        $letter = $mp.LocalPath
        Remove-SmbMapping -LocalPath $letter -Force -ErrorAction SilentlyContinue
        if (-not (Get-SmbMapping -LocalPath $letter -ErrorAction SilentlyContinue)) { continue }

        # 兜底一：net use 删除（对"断线的失效映射"更有效）
        & net use $letter /delete /y 2>$null | Out-Null
        if (-not (Get-SmbMapping -LocalPath $letter -ErrorAction SilentlyContinue)) { continue }

        # 兜底二：清除注册表持久项后再删一次
        $key = 'HKCU:\Network\' + $letter.TrimEnd(':')
        if (Test-Path $key) { Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue }
        & net use $letter /delete /y 2>$null | Out-Null
        if (-not (Get-SmbMapping -LocalPath $letter -ErrorAction SilentlyContinue)) { continue }

        $allOk = $false
    }
    if ($allOk) { $script:Mounted = $null }
    return $allOk
}

function Remove-PeerSession {
    $prefix = '\\' + $script:PeerIp + '\'
    foreach ($mp in (Get-SmbMapping -ErrorAction SilentlyContinue)) {
        if ($mp.RemotePath -like ($prefix + '*')) { return }
    }
    & net use ($prefix.TrimEnd('\')) /delete /y 2>$null | Out-Null
    $script:SessionOk = $false
}

function Open-PeerSession {
    if ($script:SessionOk) { return $true }
    foreach ($sn in $script:PeerShares) {
        $unc = '\\' + $script:PeerIp + '\' + $sn
        & net use $unc $script:PeerPass /user:$script:PeerUser 2>$null | Out-Null
        if (Test-Path ($unc + '\')) { $script:SessionOk = $true; return $true }
    }
    return $false
}

function Mount-PeerDrive {
    if ($script:Mounted) { return $script:Mounted }

    # 复用已存在的对端映射，避免重复挂出第二个盘符
    $prefix = '\\' + $script:PeerIp + '\'
    $existing = Get-SmbMapping -ErrorAction SilentlyContinue |
        Where-Object { $_.RemotePath -like ($prefix + '*') -and $_.LocalPath } |
        Select-Object -First 1
    if ($existing) {
        $script:Mounted = [pscustomobject]@{ Letter = $existing.LocalPath.TrimEnd(':'); Unc = $existing.RemotePath }
        return $script:Mounted
    }

    $letter = Get-FreeLetter
    if (-not $letter) { return $null }
    foreach ($sn in $script:PeerShares) {
        $unc = '\\' + $script:PeerIp + '\' + $sn
        # 必须加 /persistent:no：否则 Windows 会写入 HKCU\Network 持久项，
        # 拔线或重启后盘符会被自动恢复，导致"断开仍有盘符"
        & net use ($letter + ':') $unc $script:PeerPass /user:$script:PeerUser /persistent:no 2>$null | Out-Null
        if (Test-Path ($letter + ':\')) {
            $script:Mounted = [pscustomobject]@{ Letter = $letter; Unc = $unc }
            return $script:Mounted
        }
    }
    return $null
}

function Get-PeerReadyFile {
    $limit = (Get-Date).AddSeconds(-$script:HeartbeatSec)
    foreach ($sn in $script:PeerShares) {
        $base = '\\' + $script:PeerIp + '\' + $sn
        $hit = Get-ChildItem -Path ($base + '\_ready_*.txt') -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -gt $limit } | Select-Object -First 1
        if ($hit) { return $hit.Name }
    }
    return $null
}

function Get-LocalSharePath {
    $s = Get-SmbShare -Name 'ThunderboltShareFile', 'TBShare' -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $script:LocalShareDir } | Select-Object -First 1
    if ($s) { return $s.Path }
    return $null
}

# ---------------- 界面 ----------------
$form = New-Object System.Windows.Forms.Form
$form.Text = '雷雳互传'
$form.Size = New-Object System.Drawing.Size(486, 340)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = '雷雳互传'
$lblTitle.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 15, [System.Drawing.FontStyle]::Bold)
$lblTitle.Location = New-Object System.Drawing.Point(22, 18)
$lblTitle.Size = New-Object System.Drawing.Size(200, 32)
$form.Controls.Add($lblTitle)

$lblInfo = New-Object System.Windows.Forms.Label
$lblInfo.Text = ('本机  ' + $env:COMPUTERNAME + '      对端  ' + $script:PeerName + '  (' + $script:PeerIp + ')')
$lblInfo.ForeColor = [System.Drawing.Color]::FromArgb(110, 110, 110)
$lblInfo.Location = New-Object System.Drawing.Point(24, 54)
$lblInfo.Size = New-Object System.Drawing.Size(440, 20)
$form.Controls.Add($lblInfo)

$sep = New-Object System.Windows.Forms.Label
$sep.BorderStyle = 'Fixed3D'
$sep.Location = New-Object System.Drawing.Point(24, 82)
$sep.Size = New-Object System.Drawing.Size(432, 2)
$form.Controls.Add($sep)

$lblState = New-Object System.Windows.Forms.Label
$lblState.Text = '正在检测...'
$lblState.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.FontStyle]::Bold)
$lblState.Location = New-Object System.Drawing.Point(24, 98)
$lblState.Size = New-Object System.Drawing.Size(432, 30)
$form.Controls.Add($lblState)

$lblDetail = New-Object System.Windows.Forms.Label
$lblDetail.Text = ''
$lblDetail.ForeColor = [System.Drawing.Color]::FromArgb(110, 110, 110)
$lblDetail.Location = New-Object System.Drawing.Point(24, 130)
$lblDetail.Size = New-Object System.Drawing.Size(432, 46)
$form.Controls.Add($lblDetail)

$lblFolder = New-Object System.Windows.Forms.Label
$lblFolder.Text = '共享文件夹：—'
$lblFolder.Location = New-Object System.Drawing.Point(24, 182)
$lblFolder.Size = New-Object System.Drawing.Size(432, 22)
$form.Controls.Add($lblFolder)

$btnOpen = New-Object System.Windows.Forms.Button
$btnOpen.Text = '打开共享文件夹'
$btnOpen.Location = New-Object System.Drawing.Point(24, 216)
$btnOpen.Size = New-Object System.Drawing.Size(160, 34)
$btnOpen.Enabled = $false
$form.Controls.Add($btnOpen)

$btnExit = New-Object System.Windows.Forms.Button
$btnExit.Text = '退出并断开'
$btnExit.Location = New-Object System.Drawing.Point(296, 216)
$btnExit.Size = New-Object System.Drawing.Size(160, 34)
$form.Controls.Add($btnExit)

$lblNote = New-Object System.Windows.Forms.Label
$lblNote.Text = '本程序不常驻、不自启动，关闭窗口即完全断开，不影响系统睡眠。'
$lblNote.ForeColor = [System.Drawing.Color]::FromArgb(140, 140, 140)
$lblNote.Location = New-Object System.Drawing.Point(24, 262)
$lblNote.Size = New-Object System.Drawing.Size(432, 20)
$form.Controls.Add($lblNote)

# ---------------- 状态刷新 ----------------
function Set-State([string]$text, [string]$detail, [System.Drawing.Color]$color) {
    $lblState.Text = $text
    $lblState.ForeColor = $color
    $lblDetail.Text = $detail
}

function Update-State {
    try {
        $shareOk = [bool](Get-LocalSharePath)
        if (-not $shareOk) {
            Set-State '配置未完成' '共享尚未指向 D:\apps\ThunderboltShare\ThunderboltShareFile，请先以管理员身份运行 Setup-Share.cmd。' ([System.Drawing.Color]::FromArgb(180, 95, 20))
            $btnOpen.Enabled = $false
            return
        }

        # 心跳：每轮刷新标记内容与时间戳。
        # 对端只认"最近 15 秒内被刷新过"的标记，因此本程序异常退出后
        # 标记会自动失效，不会让对端误判本机仍在运行。
        ('ready ' + $env:COMPUTERNAME + ' ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) |
            Out-File -FilePath $script:MarkerPath -Encoding utf8 -ErrorAction SilentlyContinue

        if (-not (Test-Tcp $script:PeerIp 445)) {
            $ok = Remove-PeerMapping
            $script:SessionOk = $false
            if (-not $ok) {
                Set-State '未连接，但盘符未能移除' '盘符正被占用（可能资源管理器窗口打开着该盘）。请关闭该窗口，程序会自动重试；也可双击 Stop-ThunderboltShare.cmd。' ([System.Drawing.Color]::FromArgb(180, 60, 60))
                $lblFolder.Text = '共享文件夹：盘符残留，正在重试移除'
                $btnOpen.Enabled = $false
                return
            }
            Set-State '未连接' '未检测到雷雳对端。请确认雷雳线已插好，且另一台电脑已开机。' ([System.Drawing.Color]::FromArgb(120, 120, 120))
            $lblFolder.Text = '共享文件夹：—'
            $btnOpen.Enabled = $false
            return
        }

        Open-PeerSession | Out-Null
        $peerReady = Get-PeerReadyFile

        if (-not $peerReady) {
            Remove-PeerMapping
            Set-State '等待另一台电脑' '雷雳链路已通。请在另一台电脑上打开同一个程序，双方都打开后才会就绪。' ([System.Drawing.Color]::FromArgb(190, 120, 20))
            $lblFolder.Text = '共享文件夹：—（等待双方就绪）'
            $btnOpen.Enabled = $false
            return
        }

        $m = Mount-PeerDrive
        if ($m) {
            Set-State '已就绪，可以传文件了' ('双方均已打开。本机共享目录可直接写入；' + $m.Letter + ': 是对端共享目录，同样可写入。') ([System.Drawing.Color]::FromArgb(20, 130, 90))
            $lblFolder.Text = ('共享文件夹：' + $m.Letter + ':  →  ' + $m.Unc + '    本机：' + $script:LocalShareDir)
            $btnOpen.Enabled = $true
        } else {
            Set-State '就绪但挂载失败' '对端已就绪，但盘符挂载失败。请检查账号口令或共享名。' ([System.Drawing.Color]::FromArgb(180, 60, 60))
            $btnOpen.Enabled = $false
        }
    } catch {
        Set-State '状态异常' $_.Exception.Message ([System.Drawing.Color]::FromArgb(180, 60, 60))
    }
}

# ---------------- 事件 ----------------
$btnOpen.Add_Click({
    if ($script:Mounted) { Start-Process explorer.exe -ArgumentList ($script:Mounted.Letter + ':\') }
    else { Start-Process explorer.exe -ArgumentList $script:LocalShareDir }
})

$btnExit.Add_Click({ $form.Close() })

$form.Add_FormClosing({
    try { Remove-PeerMapping } catch { }
    try { & net use ('\\' + $script:PeerIp + '\' + $script:PeerShares[0]) /delete /y 2>$null | Out-Null } catch { }
    try {
        if (Test-Path $script:MarkerPath) { [System.IO.File]::Delete($script:MarkerPath) }
    } catch { }
})

# ---------------- 启动看护（阻塞等待，不轮询） ----------------
$wd = Join-Path $PSScriptRoot 'Watchdog-ThunderboltShare.ps1'
if (Test-Path $wd) {
    Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $wd + '"'),
        '-ParentPid', $PID, '-PeerIp', $script:PeerIp, '-MarkerPath', ('"' + $script:MarkerPath + '"')
    ) | Out-Null
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $script:IntervalMs
$timer.Add_Tick({ Update-State })
$form.Add_Shown({ $timer.Start(); Update-State })
$form.Add_FormClosed({ $timer.Stop() })

[void]$form.ShowDialog()
