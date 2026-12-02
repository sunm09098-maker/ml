[CmdletBinding()]
param(
    [ValidateSet('Menu', 'Status', 'Logs', 'SessionStart', 'SessionStop')]
    [string]$Mode = 'Menu',
    [ValidateSet('Start', 'Stop', 'Isolate')]
    [string]$NodeAction
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Console]::OutputEncoding
$managementTunnel = 'WireGuardTunnel$mc-mgmt'
$gameTunnel = 'WireGuardTunnel$mc-game'
$configPath = Join-Path $PSScriptRoot 'config.local.json'
if (-not (Test-Path -LiteralPath $configPath)) { throw '请先按 README 从 config.example.json 创建 config.local.json。' }
$config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($config.sshUser -cnotmatch '^[a-z_][a-z0-9_-]*\z' -or $config.publicHost -notmatch '^[a-z0-9][a-z0-9.-]*\z' -or
    $config.instanceUuid -notmatch '^[0-9a-f]{32}\z' -or $config.instanceUuid -eq ('0' * 32) -or
    [int]$config.sshPort -lt 1 -or [int]$config.sshPort -gt 65535) { throw '请检查 config.local.json 中的 SSH 参数和实例编号。' }
$sshKey = [Environment]::ExpandEnvironmentVariables($config.sshIdentity)
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$gameAddress = "$($config.publicHost):25565"

function Test-Tunnel([string]$Name) {
    $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
    return ($null -ne $service -and $service.Status -eq 'Running')
}

function Test-LocalDaemon {
    if (-not (Test-Tunnel $managementTunnel)) { return $false }
    $address = [Net.IPAddress]::Parse('10.77.10.2')
    $connection = [Net.Sockets.TcpClient]::new([Net.Sockets.AddressFamily]::InterNetwork)
    try {
        $connection.Client.Bind([Net.IPEndPoint]::new($address, 0))
        $attempt = $connection.ConnectAsync('10.77.10.2', 24444)
        return ($attempt.Wait(500) -and $connection.Connected)
    } catch {
        return $false
    } finally {
        $connection.Dispose()
    }
}

function Invoke-NodeAction([string]$Action) {
    $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($currentUser)
    $helperPath = Join-Path $PSScriptRoot 'mc-tui-node.ps1'
    $startOptions = @{
        FilePath = $windowsPowerShell
        ArgumentList = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass',
            '-File', ('"' + $helperPath + '"'), '-Action', $Action)
        WindowStyle = 'Hidden'
        Wait = $true
        PassThru = $true
    }
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        $startOptions.Verb = 'RunAs'
    }
    $child = Start-Process @startOptions
    switch ($child.ExitCode) {
        0 { return }
        2 { throw '游戏还在运行，请先正常关服。' }
        default { throw '节点操作失败。请检查管理员权限和临时 Daemon 任务，再重试。' }
    }
}

function Clear-InterruptedSession {
    if (Test-LocalDaemon) { return }
    $stale = Get-LocalUser -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -match '^MCLinkTmp[0-9a-f]{10}$' -and $_.Description -ceq 'MCLink temporary game node account'
    }
    if (-not $stale) { return }
    Write-Host '  正在检查上次留下的临时账号。' -ForegroundColor Yellow
    try {
        Invoke-NodeAction 'Clean'
    } catch {
        Write-Host '  清理尚未完成。下次启动节点时会重试。' -ForegroundColor Yellow
    }
}

function Invoke-CloudCommand([string]$Command, [string]$InputText, [switch]$PublicAddress) {
    if (-not (Test-Path -LiteralPath $sshKey -PathType Leaf)) {
        throw '找不到配置的 SSH 私钥。'
    }
    $ssh = Join-Path $env:ProgramFiles 'Git\usr\bin\ssh.exe'
    if (-not (Test-Path -LiteralPath $ssh -PathType Leaf)) {
        $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    }
    $server = if ($PublicAddress) { $config.publicHost } else { "10.77.10.1" }
    $target = "$($config.sshUser)@$server"
    $options = @('-F', 'none', '-T', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes',
        '-o', 'StrictHostKeyChecking=yes', '-o', 'UserKnownHostsFile=./mc-tui-known-hosts',
        '-o', 'GlobalKnownHostsFile=none', '-o', 'HostKeyAlgorithms=ssh-ed25519', '-o', 'HostKeyAlias=10.77.10.1',
        '-o', 'UpdateHostKeys=no', '-o', 'ForwardAgent=no', '-o', 'ConnectTimeout=5',
        '-o', 'ServerAliveInterval=5', '-o', 'ServerAliveCountMax=2',
        '-p', [string]$config.sshPort, '-i', $sshKey, $target)
    Push-Location -LiteralPath $PSScriptRoot
    try {
        $reply = $InputText | & $ssh @options $Command
        $sshExit = $LASTEXITCODE
    } finally {
        Pop-Location
    }
    return @{Reply = $reply; ExitCode = $sshExit}
}

function Set-PublicRelay([ValidateSet('Start','Stop')][string]$Action) {
    if ($Action -eq 'Start') {
        $command = 'sudo -n systemctl start mc-link-public-game.socket && systemctl is-active --quiet mc-link-public-game.socket'
        $result = Invoke-CloudCommand $command
    } else {
        $command = 'sudo -n systemctl stop mc-link-public-game.socket mc-link-public-game.service && ! systemctl is-active --quiet mc-link-public-game.socket mc-link-public-game.service'
        $result = if (Test-Tunnel $managementTunnel) { Invoke-CloudCommand $command } else { @{ExitCode = 1} }
        if ($result.ExitCode -ne 0) { $result = Invoke-CloudCommand $command -PublicAddress }
    }
    if ($result.ExitCode -ne 0) { throw "上海游戏转发操作失败（$Action）。" }
}

function Invoke-GameAction([ValidateSet('status', 'start', 'stop', 'logs')][string]$Action) {
    if (-not (Test-Tunnel $managementTunnel)) { throw '管理隧道未开启。' }
    $response = Invoke-CloudCommand "sudo -n -u mcsm-web /opt/mc-link-panel/node/node /opt/mclinkpack/mc-tui-daemon.cjs $Action $($config.instanceUuid)"
    $reply = $response.Reply
    $sshExit = $response.ExitCode
    if (-not $reply) { throw "无法通过管理隧道访问上海服务器（SSH 退出码 $sshExit）。" }
    $result = ($reply -join '') | ConvertFrom-Json
    if (-not $result.ok) {
        $message = switch ($result.reason) {
            'daemon-unreachable' { '上海服务器无法连接本地 Daemon。' }
            'daemon-auth' { 'Daemon 认证失败，请检查 MCSManager 节点配置。' }
            'daemon-timeout' { 'Daemon 响应超时，请刷新后确认状态。' }
            'daemon-rejected' { 'Daemon 拒绝了此操作，请刷新后确认状态。' }
            'stop-timeout' { '关服还没完成。请继续等待并查看日志。' }
            'node-config' { '上海服务器找不到 Windows 节点配置。' }
            'instance-missing' { 'MCSManager 中找不到此游戏实例。' }
            default { 'MCSManager 操作失败。' }
        }
        throw $message
    }
    return $result
}

function Stop-Session {
    $accounts = Get-LocalUser -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -match '^MCLinkTmp[0-9a-f]{10}$' -and $_.Description -ceq 'MCLink temporary game node account'
    }
    if ($accounts -and -not (Test-LocalDaemon)) { Invoke-NodeAction 'Start' }
    if (Test-LocalDaemon) { [void](Invoke-GameAction 'stop') }
    try {
        Set-PublicRelay 'Stop'
    } finally {
        Invoke-NodeAction 'Stop'
    }
}

function Start-Session([switch]$LaunchGame) {
    if (-not ((Test-Tunnel $managementTunnel) -and (Test-Tunnel $gameTunnel) -and (Test-LocalDaemon))) {
        Invoke-NodeAction 'Start'
    }
    Set-PublicRelay 'Start'
    if ($LaunchGame) { return (Invoke-GameAction 'start') }
}

function Show-Status {
    $mgmt = Test-Tunnel $managementTunnel
    $game = Test-Tunnel $gameTunnel
    $daemon = $mgmt -and (Test-LocalDaemon)
    $mgmtText = if ($mgmt) { '开启' } else { '关闭' }
    $gameText = if ($game) { '开启' } else { '关闭' }
    $daemonText = if ($daemon) { '在线' } else { '不可达' }
    Write-Host "  管理隧道 $mgmtText   游戏隧道 $gameText   本地 Daemon $daemonText"

    $instanceText = '未获取（本地节点不可达）'
    if ($daemon) {
        try {
            $state = (Invoke-GameAction 'status').status
            $instanceText = switch ($state) {
                -1 { '忙碌' }
                0 { '已关服' }
                1 { '正在关服' }
                2 { '正在开服' }
                3 { '进程运行中' }
                default { "未知状态 $state" }
            }
        } catch {
            $instanceText = $_.Exception.Message
        }
    }
    Write-Host "  游戏实例 $instanceText"
    Write-Host "  朋友联机 $gameAddress   本机直连 10.77.20.2:25565"
}

function Show-GameLogs {
    $lines = (Invoke-GameAction 'logs').lines
    Write-Host ''
    Write-Host '  最近 30 行游戏日志' -ForegroundColor Cyan
    if ($lines) {
        $lines | ForEach-Object { Write-Host $_ }
    } else {
        Write-Host '  暂无日志。'
    }
}

if ($NodeAction) {
    try { Invoke-NodeAction $NodeAction } catch { Write-Error $_; exit 1 }
    exit 0
}
if ($Mode -eq 'Status') { Show-Status; return }
if ($Mode -eq 'Logs') { Show-GameLogs; return }
if ($Mode -eq 'SessionStart') { Start-Session -LaunchGame; return }
if ($Mode -eq 'SessionStop') { Stop-Session; return }

$identity = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $menuArgs = @('-NoLogo','-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $PSCommandPath + '"'))
    Start-Process $windowsPowerShell -ArgumentList $menuArgs -Verb RunAs -WindowStyle Normal
    return
}

Clear-InterruptedSession
$sessionOpen = $false

while ($true) {
    if (-not [Console]::IsOutputRedirected) { Clear-Host }
    Write-Host ''
    Write-Host '  Minecraft 管理面板' -ForegroundColor Cyan
    Write-Host '  ----------------------------------------' -ForegroundColor DarkCyan
    Show-Status
    Write-Host ''
    Write-Host '  [1] 开服（自动启动本地节点）    [2] 关服并自动恢复'
    Write-Host '  [3] 仅启动本地节点             [4] 关闭本地节点'
    Write-Host '  [5] 查看游戏日志               [6] 紧急断开隧道'
    Write-Host '  [R] 刷新状态                   [0] 结束本次会话并退出'
    Write-Host ''

    $choice = Read-Host '  请输入选项'
    if ($null -eq $choice) { return }
    if ($choice -in @('r', '')) { continue }
    try {
        switch ($choice) {
            '0' {
                if ($sessionOpen -or (Test-LocalDaemon)) { Stop-Session }
                return
            }
            '1' {
                $sessionOpen = $true
                if ((Start-Session -LaunchGame).result -eq 'already-active') {
                    Write-Host '  实例已在运行或正在切换状态。'
                } else {
                    Write-Host '  已发送开服指令。选择 5 查看日志，看到 Done 后即可尝试加入。' -ForegroundColor Green
                }
            }
            '2' {
                Write-Host '  正在请求正常关服，请等待存档完成。'
                Stop-Session
                $sessionOpen = $false
                Write-Host '  游戏已保存并关闭，转发、防火墙、隧道和临时账号已恢复。' -ForegroundColor Green
            }
            '3' {
                $sessionOpen = $true
                Start-Session
                Write-Host '  本地节点已启动。' -ForegroundColor Green
            }
            '4' {
                if ((Test-Tunnel $managementTunnel) -and (Test-LocalDaemon)) {
                    if ((Invoke-GameAction 'status').status -ne 0) {
                        throw '请先选择 2 正常关服，等保存完成后再关闭节点。'
                    }
                }
                Stop-Session
                $sessionOpen = $false
                Write-Host '  本地节点已关闭，临时账号已清理。' -ForegroundColor Green
            }
            '5' { Show-GameLogs }
            '6' {
                Write-Host '  此操作立即断开管理和游戏隧道。游戏进程保持运行，玩家会掉线。' -ForegroundColor Yellow
                if ((Read-Host '  输入 ISOLATE 确认') -ceq 'ISOLATE') {
                    $sessionOpen = $true
                    Invoke-NodeAction 'Isolate'
                    Set-PublicRelay 'Stop'
                    Write-Host '  两条隧道已断开。可用选项 3 恢复。' -ForegroundColor Green
                }
            }
            default { Write-Host '  无效选项。' -ForegroundColor Yellow }
        }
    } catch {
        Write-Host ('  ' + $_.Exception.Message) -ForegroundColor Red
    }
    [void](Read-Host '  按回车返回')
}
