[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Install','AllowBatch','Start','Stop','Isolate','Clean','RetireLegacy','RestoreFirewall')]
    [string]$Action
)

$ErrorActionPreference = 'Stop'
$root = 'C:\ProgramData\MCLink'
$daemon = Join-Path $root 'Daemon\mcsmanager\daemon'
$legacyTask = 'MCLink-Daemon'
$legacyUser = 'MCLinkRunner'
$sessionTask = 'MCLink-Session-Daemon'
$groupName = 'MCLinkSessions'
$groupDescription = 'MCLink temporary game node file permissions'
$accountDescription = 'MCLink temporary game node account'
$management = 'WireGuardTunnel$mc-mgmt'
$game = 'WireGuardTunnel$mc-game'
$profileRecords = Join-Path $root 'Backups\SessionProfiles'
$aclPaths = @($root, "$root\Daemon", "$daemon\data", "$daemon\logs", "$daemon\tmp", "$root\Instances")
$firewallRuleNames = @(
    'MCLink-Game-Block-OtherTCP', 'MCLink-Game-Block-UDP', 'MCLink-Game-Block-ICMP',
    'MCLink-Game-Allow-Minecraft', 'MCLink-Management-Allow-Daemon',
    'MCLink-Management-Block-Daemon-Others', 'MCLink-Management-Allow-ICMP',
    'MCLink-Game-Allow-ICMP', 'MCLink-Java-Block-OtherLocal', 'MCLink-Java-Block-OtherRemote',
    'MCLink-PublicRelay-Allow-Minecraft'
)
$admin = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $admin.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Administrator approval is required.' }

function Find-Task([string]$Name) {
    Get-ScheduledTask -TaskPath '\' -TaskName $Name -ErrorAction SilentlyContinue
}

function Set-SessionFirewall([bool]$Online) {
    $rules = @(Get-NetFirewallRule -Name $firewallRuleNames -PolicyStore PersistentStore)
    if ($rules.Count -ne $firewallRuleNames.Count) { throw 'Install the complete MCLink firewall rules first.' }
    if (-not (Test-Path -LiteralPath "$root\java-tcp-rule-before.json")) {
        if (-not (Test-Path -LiteralPath "$root\firewall-fresh-install.marker" -PathType Leaf)) {
            throw 'Missing firewall baseline. Inspect the installation before changing the rules.'
        }
        if ($Online) { $rules | Enable-NetFirewallRule } else { $rules | Disable-NetFirewallRule }
        return
    }
    $original = Get-Content -LiteralPath "$root\java-tcp-rule-before.json" -Raw | ConvertFrom-Json
    $java = Get-NetFirewallRule -Name $original.Name -PolicyStore PersistentStore
    $ports = $java | Get-NetFirewallPortFilter
    $program = ($java | Get-NetFirewallApplicationFilter).Program
    if ($java.Action.ToString() -ne 'Block' -or $java.Profile.ToString() -ne $original.Profile -or
        $program -ne $original.Program -or $ports.Protocol -ne 'TCP' -or $original.LocalPort -ne 'Any' -or
        ($ports.LocalPort -join ',') -notin @('Any','1-25564,25566-65535')) {
        throw 'The original Java firewall rule has changed. No firewall rule was overwritten.'
    }

    if ($Online) {
        try {
            $rules | Enable-NetFirewallRule
            $ports | Set-NetFirewallPortFilter -LocalPort '1-25564','25566-65535'
        } catch {
            $ports | Set-NetFirewallPortFilter -LocalPort $original.LocalPort
            $rules | Disable-NetFirewallRule
            throw
        }
    } else {
        $ports | Set-NetFirewallPortFilter -LocalPort $original.LocalPort
        $rules | Disable-NetFirewallRule
    }
}

function Test-Daemon {
    $listeners = Get-NetTCPConnection -State Listen | Where-Object {
        $_.LocalAddress -eq '10.77.10.2' -and $_.LocalPort -eq 24444
    }
    return [bool]$listeners
}

function Test-Game {
    $process = Get-CimInstance Win32_Process -Filter "Name='java.exe' OR Name='javaw.exe'" |
        Where-Object { $_.CommandLine -match '(?i)fabric-server-launch\.jar' }
    $listener = Get-NetTCPConnection -State Listen | Where-Object {
        $_.LocalAddress -eq '10.77.20.2' -and $_.LocalPort -eq 25565
    }
    return [bool]($process -or $listener)
}

function Find-SessionUsers {
    Get-LocalUser | Where-Object {
        $_.Name -match '^MCLinkTmp[0-9a-f]{10}$' -and $_.Description -ceq $accountDescription
    }
}

function Get-SessionGroup {
    $group = Get-LocalGroup -Name $groupName
    if ($group.Description -cne $groupDescription) { throw 'Unexpected session group.' }
    return $group
}

function Set-BatchLogonRight([Security.Principal.SecurityIdentifier]$Sid, [bool]$Allow) {
    if (-not ('MCLinkAccountRights' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class MCLinkAccountRights {
    [StructLayout(LayoutKind.Sequential)]
    public struct Attributes {
        public uint Length;
        public IntPtr Root, Name;
        public uint Flags;
        public IntPtr Descriptor, QualityOfService;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct Right {
        public ushort Length, MaximumLength;
        public IntPtr Buffer;
    }

    [DllImport("advapi32.dll")]
    private static extern uint LsaOpenPolicy(IntPtr system, ref Attributes attributes, uint access, out IntPtr policy);
    [DllImport("advapi32.dll")]
    private static extern uint LsaAddAccountRights(IntPtr policy, byte[] sid, ref Right right, uint count);
    [DllImport("advapi32.dll")]
    private static extern uint LsaRemoveAccountRights(IntPtr policy, byte[] sid, [MarshalAs(UnmanagedType.U1)] bool all, ref Right right, uint count);
    [DllImport("advapi32.dll")]
    private static extern uint LsaNtStatusToWinError(uint status);
    [DllImport("advapi32.dll")]
    private static extern uint LsaClose(IntPtr policy);

    public static void SetBatchLogon(byte[] sid, bool allow) {
        const string name = "SeBatchLogonRight";
        const uint lookupNames = 0x800, createAccount = 0x10;
        Attributes attributes = new Attributes { Length = (uint)Marshal.SizeOf(typeof(Attributes)) };
        IntPtr policy;
        uint status = LsaOpenPolicy(IntPtr.Zero, ref attributes, lookupNames | (allow ? createAccount : 0), out policy);
        if (status != 0) throw new Win32Exception((int)LsaNtStatusToWinError(status));
        Right right = new Right {
            Length = (ushort)(name.Length * 2),
            MaximumLength = (ushort)((name.Length + 1) * 2),
            Buffer = Marshal.StringToHGlobalUni(name)
        };
        try {
            status = allow ? LsaAddAccountRights(policy, sid, ref right, 1)
                : LsaRemoveAccountRights(policy, sid, false, ref right, 1);
            if (status != 0 && (allow || status != 0xc0000034))
                throw new Win32Exception((int)LsaNtStatusToWinError(status));
        } finally {
            Marshal.FreeHGlobal(right.Buffer);
            LsaClose(policy);
        }
    }
}
'@
    }
    $bytes = New-Object byte[] $Sid.BinaryLength
    $Sid.GetBinaryForm($bytes, 0)
    [MCLinkAccountRights]::SetBatchLogon($bytes, $Allow)
}

function Assert-TaskOwner($Task) {
    $userId = $Task.Principal.UserId
    $users = @(Find-SessionUsers | Where-Object {
        $userId -in @($_.Name, "$env:COMPUTERNAME\$($_.Name)", $_.SID.Value)
    })
    if ($users.Count -ne 1) { throw 'Unexpected session task owner.' }
}

function Remove-SessionProfile([string]$Sid, [string]$UserName) {
    $profile = Get-CimInstance Win32_UserProfile -Filter "SID='$Sid'"
    if (-not $profile) { return $true }
    $rawRoot = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList').ProfilesDirectory
    $profiles = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($rawRoot)).TrimEnd('\')
    $path = [IO.Path]::GetFullPath($profile.LocalPath)
    if ($profile.Special -or [IO.Path]::GetDirectoryName($path) -ne $profiles -or
        [IO.Path]::GetFileName($path) -notmatch ('^' + [regex]::Escape($UserName) + '([.][a-zA-Z0-9_-]+)*$')) {
        throw 'Unexpected temporary profile path.'
    }
    if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'The temporary profile directory is a reparse point.'
    }
    if ($profile.Loaded) { return $false }
    Remove-CimInstance -InputObject $profile
    return $true
}

function Clear-UnusedProfiles {
    if (-not (Test-Path -LiteralPath $profileRecords)) { return }
    foreach ($record in Get-ChildItem -LiteralPath $profileRecords -File -Filter '*.txt') {
        if ($record.BaseName -notmatch '^S-1-5-21-\d+-\d+-\d+-\d+$') { continue }
        $sid = [Security.Principal.SecurityIdentifier]::new($record.BaseName)
        if (Get-LocalUser -SID $sid -ErrorAction SilentlyContinue) { continue }
        $name = (Get-Content -LiteralPath $record.FullName -Raw).Trim()
        if ($name -notmatch '^MCLinkTmp[0-9a-f]{10}$') { continue }
        try {
            if (Remove-SessionProfile $sid.Value $name) { Remove-Item -LiteralPath $record.FullName }
        } catch {
            Write-Warning 'A temporary profile could not be cleaned. It will be retried.'
        }
    }
}

function Clear-Session {
    $task = Find-Task $sessionTask
    if ($task) {
        Assert-TaskOwner $task
        if ($task.State -in @('Running','Queued')) { throw 'The temporary Daemon is still active.' }
        Unregister-ScheduledTask -TaskPath '\' -TaskName $sessionTask -Confirm:$false
    }
    foreach ($user in @(Find-SessionUsers)) {
        $owner = "$env:COMPUTERNAME\$($user.Name)"
        if (Get-Process -IncludeUserName | Where-Object {$_.UserName -eq $owner}) {
            throw 'A process still runs as the temporary account. Retry cleanup.'
        }
        [void](New-Item -ItemType Directory -Path $profileRecords -Force)
        $record = Join-Path $profileRecords ($user.SID.Value + '.txt')
        Set-Content -LiteralPath $record -Value $user.Name -Encoding ASCII
        Remove-LocalUser -SID $user.SID
    }
    Clear-UnusedProfiles
}

function Start-Tunnels {
    foreach ($name in @($management, $game)) {
        Start-Service -Name $name
        (Get-Service -Name $name).WaitForStatus('Running', [TimeSpan]::FromSeconds(10))
    }
}

function Wait-ForDaemon {
    $deadline = (Get-Date).AddSeconds(22)
    do {
        if (Test-Daemon) { return }
        Start-Sleep -Milliseconds 400
    } while ((Get-Date) -lt $deadline)
    $info = Get-ScheduledTaskInfo -TaskName $sessionTask -TaskPath '\' -ErrorAction SilentlyContinue
    throw "The temporary Daemon did not start. Task result: $($info.LastTaskResult)."
}

function Stop-Daemon {
    $task = Find-Task $sessionTask
    if (-not $task) { return }
    Assert-TaskOwner $task
    if ($task.State -in @('Running','Queued')) {
        Stop-ScheduledTask -TaskName $sessionTask -TaskPath '\'
        $deadline = (Get-Date).AddSeconds(10)
        while ((Find-Task $sessionTask).State -in @('Running','Queued')) {
            if ((Get-Date) -ge $deadline) { throw 'The temporary Daemon did not stop.' }
            Start-Sleep -Milliseconds 250
        }
    }
}

function Start-Node {
    $group = Get-SessionGroup
    if ((Find-Task $legacyTask).State -in @('Running','Queued')) { throw 'Stop the previous Daemon before starting a temporary node.' }
    $task = Find-Task $sessionTask
    if ($task) {
        Assert-TaskOwner $task
        if ($task.State -in @('Running','Queued')) {
            Set-SessionFirewall $true
            Start-Tunnels
            Wait-ForDaemon
            return
        }
    }
    if ((Test-Game) -or (Test-Daemon)) { throw 'An existing Minecraft or Daemon process is still active.' }
    Clear-Session
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $password = 'aZ5!' + [Convert]::ToBase64String($bytes)
    [Array]::Clear($bytes, 0, $bytes.Length)
    $securePassword = ConvertTo-SecureString $password -AsPlainText -Force
    $name = 'MCLinkTmp' + [guid]::NewGuid().ToString('N').Substring(0, 10)
    $initialServices = @(Get-Service -Name $management, $game | Where-Object Status -ne Running | Select-Object -ExpandProperty Name)
    try {
        Set-SessionFirewall $true
        Start-Tunnels
        $user = New-LocalUser -Name $name -Password $securePassword -Description $accountDescription -UserMayNotChangePassword
        Add-LocalGroupMember -SID $group.SID -Member $user
        $users = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-545')
        if (-not (Get-LocalGroupMember -SID $users | Where-Object {$_.SID -eq $user.SID})) {
            Add-LocalGroupMember -SID $users -Member $user
        }
        $launch = @{
            Execute = 'C:\Program Files\nodejs\node.exe'
            Argument = '--enable-source-maps --max-old-space-size=1024 app.js'
            WorkingDirectory = $daemon
        }
        $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
        $registration = @{
            TaskPath = '\'
            TaskName = $sessionTask
            Action = New-ScheduledTaskAction @launch
            Settings = $settings
            User = "$env:COMPUTERNAME\$name"
            Password = $password
            RunLevel = 'Limited'
            Description = 'Temporary low-privilege Minecraft Daemon'
        }
        Register-ScheduledTask @registration | Out-Null
        Start-ScheduledTask -TaskName $sessionTask -TaskPath '\'
        Wait-ForDaemon
    } catch {
        $failure = $_
        if (-not (Test-Game)) {
            try { Stop-Daemon; Clear-Session } catch { Write-Warning 'Retry temporary account cleanup.' }
            if ($initialServices) { Stop-Service -Name $initialServices }
            Set-SessionFirewall $false
        }
        throw $failure
    } finally {
        $password = $null
        $securePassword.Dispose()
        if ($registration) { $registration.Clear() }
    }
}

function Stop-Node {
    if (Test-Game) { return $false }
    $wasOnline = (Get-Service -Name $management).Status -eq 'Running'
    Stop-Service -Name $management
    try {
        if (Test-Game) {
            if ($wasOnline) { Start-Service -Name $management }
            return $false
        }
        Stop-Daemon
        Clear-Session
        Stop-Service -Name $game
        Set-SessionFirewall $false
    } catch {
        if ($wasOnline) { Start-Service -Name $management }
        throw
    }
    return $true
}

function Install-SessionGroup {
    if ((Find-Task $legacyTask).State -in @('Running','Queued') -or (Test-Game) -or (Test-Daemon)) {
        throw 'Stop Minecraft and the existing node before migration.'
    }
    if (Get-LocalGroup -Name $groupName -ErrorAction SilentlyContinue) { throw 'The session group already exists.' }
    $old = Get-LocalUser -Name $legacyUser
    $acls = @{}
    $grants = @{}
    foreach ($path in $aclPaths) {
        $item = Get-Item -LiteralPath $path
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected ACL target: $path" }
        $acl = Get-Acl -LiteralPath $path
        $acls[$path] = $acl.GetSecurityDescriptorSddlForm([Security.AccessControl.AccessControlSections]::Access)
        $grants[$path] = @($acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier]) |
            Where-Object {$_.IdentityReference -eq $old.SID})
    }
    foreach ($path in @($root, "$root\Daemon", "$daemon\data", "$root\Instances")) {
        if (-not $grants[$path]) { throw "Missing previous file permission at $path" }
    }
    $backup = Join-Path "$root\Backups" ('session-migration-' + [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ'))
    New-Item -ItemType Directory -Path $backup | Out-Null
    $acls | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $backup 'acl-before.json') -Encoding UTF8
    Export-ScheduledTask -TaskName $legacyTask -TaskPath '\' | Set-Content -LiteralPath (Join-Path $backup 'legacy-task.xml') -Encoding Unicode
    $group = New-LocalGroup -Name $groupName -Description $groupDescription
    try {
        foreach ($path in $aclPaths) {
            if (-not $grants[$path]) { continue }
            $acl = Get-Acl -LiteralPath $path
            foreach ($rule in $grants[$path]) {
                $groupRule = [Security.AccessControl.FileSystemAccessRule]::new($group.SID, $rule.FileSystemRights,
                    $rule.InheritanceFlags, $rule.PropagationFlags, $rule.AccessControlType)
                $acl.AddAccessRule($groupRule)
            }
            Set-Acl -LiteralPath $path -AclObject $acl
        }
        Set-BatchLogonRight $group.SID $true
    } catch {
        foreach ($path in $aclPaths) {
            $acl = Get-Acl -LiteralPath $path
            $acl.SetSecurityDescriptorSddlForm($acls[$path], [Security.AccessControl.AccessControlSections]::Access)
            Set-Acl -LiteralPath $path -AclObject $acl
        }
        try { Set-BatchLogonRight $group.SID $false } catch { Write-Warning 'Could not remove the session group logon right.' }
        Remove-LocalGroup -SID $group.SID
        throw
    }
    Write-Output "Session group prepared. Backup: $backup"
}

function Retire-Legacy {
    [void](Get-SessionGroup)
    $task = Find-Task $legacyTask
    if ((Test-Game) -or (Test-Daemon) -or $task.State -in @('Running','Queued') -or (Find-Task $sessionTask) -or (Find-SessionUsers)) {
        throw 'Stop Minecraft and clean the session accounts before removing the previous account.'
    }
    $old = Get-LocalUser -Name $legacyUser
    if ($task -and $task.Principal.UserId -notin @($old.Name, "$env:COMPUTERNAME\$($old.Name)", $old.SID.Value)) {
        throw 'Unexpected previous task owner.'
    }
    if ($task) { Unregister-ScheduledTask -TaskPath '\' -TaskName $legacyTask -Confirm:$false }
    foreach ($path in $aclPaths) {
        $acl = Get-Acl -LiteralPath $path
        $acl.PurgeAccessRules($old.SID)
        Set-Acl -LiteralPath $path -AclObject $acl
    }
    Set-BatchLogonRight $old.SID $false
    Remove-LocalUser -SID $old.SID
    Write-Output 'The previous account and task were removed.'
}

$mutex = [Threading.Mutex]::new($false, 'Global\MCLink-Session-Lifecycle')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw 'Another MCLink node operation is running.' }
    switch ($Action) {
        'Install' { Install-SessionGroup }
        'AllowBatch' { Set-BatchLogonRight (Get-SessionGroup).SID $true }
        'Start' { Start-Node }
        'Stop' { if (-not (Stop-Node)) { exit 2 } }
        'Isolate' { Stop-Service -Name $game, $management; Set-SessionFirewall $false }
        'RestoreFirewall' {
            if ((Test-Game) -or (Test-Daemon) -or ((Get-Service -Name $game, $management).Status -contains 'Running')) {
                throw 'Stop the node before restoring the idle firewall.'
            }
            Set-SessionFirewall $false
        }
        'Clean' {
            if ((Find-Task $sessionTask).State -notin @('Running','Queued') -and -not (Test-Game)) {
                Clear-Session
                Stop-Service -Name $game, $management
                Set-SessionFirewall $false
            }
        }
        'RetireLegacy' { Retire-Legacy }
    }
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
