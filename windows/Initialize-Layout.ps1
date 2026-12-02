#Requires -RunAsAdministrator
#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = 'C:\ProgramData\MCLink'
$groupName = 'MCLinkSessions'
if ((Test-Path -LiteralPath $root) -or (Get-LocalGroup -Name $groupName -ErrorAction SilentlyContinue)) {
    throw 'Fresh installations only. Check the existing layout before migrating.'
}
$group = New-LocalGroup -Name $groupName -Description 'MCLink temporary game node file permissions'
New-Item -Path $root -ItemType Directory | Out-Null
$acl = Get-Acl -LiteralPath $root
$acl.SetAccessRuleProtection($true, $false)
foreach ($sid in 'S-1-5-18','S-1-5-32-544') {
    $id = [Security.Principal.SecurityIdentifier]::new($sid)
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($id,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
}
$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($group.SID,'ReadAndExecute','Allow'))
Set-Acl -LiteralPath $root -AclObject $acl
function Grant-Access($path, $right) {
    $acl = Get-Acl -LiteralPath $path
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($group.SID,$right,'ContainerInherit,ObjectInherit','None','Allow'))
    Set-Acl -LiteralPath $path -AclObject $acl
}
foreach ($dir in 'Backups','Daemon','Instances','Daemon\mcsmanager\daemon\data','Daemon\mcsmanager\daemon\logs','Daemon\mcsmanager\daemon\tmp') {
    New-Item -ItemType Directory -Path (Join-Path $root $dir) -Force | Out-Null
}
Grant-Access "$root\Daemon" ReadAndExecute
foreach ($dir in 'Instances','Daemon\mcsmanager\daemon\data','Daemon\mcsmanager\daemon\logs','Daemon\mcsmanager\daemon\tmp') {
    Grant-Access (Join-Path $root $dir) Modify
}
& (Join-Path (Split-Path $PSScriptRoot) 'mc-tui-node.ps1') -Action AllowBatch
Write-Host 'Layout ready. Install Daemon and server files inside the dedicated directories.'
