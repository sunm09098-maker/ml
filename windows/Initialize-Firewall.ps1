#Requires -RunAsAdministrator
[CmdletBinding()]
param([Parameter(Mandatory)][string]$JavaExe)
$ErrorActionPreference = 'Stop'
$JavaExe = (Get-Item -LiteralPath $JavaExe).FullName
if ([IO.Path]::GetFileName($JavaExe) -ine 'java.exe') { throw 'Select the server java.exe.' }
$marker = 'C:\ProgramData\MCLink\firewall-fresh-install.marker'
if (-not (Test-Path -LiteralPath (Split-Path $marker)) -or (Test-Path -LiteralPath $marker)) {
    throw 'Prepare a fresh protected MCLink layout first.'
}
$group = 'MCLinkPack'
if (Get-NetFirewallRule -Name 'MCLink-*' -ErrorAction SilentlyContinue) { throw 'MCLink rules already exist. Review before continuing.' }
$created = [Collections.Generic.List[string]]::new()
function Rule($name,$action,$local,$remote,$protocol,$port,$program='Any',$profile='Any') {
    $options = @{
        Name = "MCLink-$name"; DisplayName = "MCLink-$name"; Group = $group; PolicyStore = 'PersistentStore'
        Direction = 'Inbound'; Action = $action; LocalAddress = $local; RemoteAddress = $remote
        Protocol = $protocol; Enabled = 'False'; Profile = $profile; Program = $program
    }
    if ($port) { $options.LocalPort = $port }
    New-NetFirewallRule @options | Out-Null
    $created.Add($options.Name)
}
$players = '10.77.20.101-10.77.20.254'
$game = '10.77.20.2'
$mgmt = '10.77.10.2'
try {
    Rule 'Game-Block-OtherTCP' Block $game $players TCP @('1-25564','25566-65535')
    Rule 'Game-Block-UDP' Block $game $players UDP 'Any'
    Rule 'Game-Block-ICMP' Block $game $players ICMPv4 $null
    Rule 'Game-Allow-Minecraft' Allow $game $players TCP 25565 $JavaExe
    Rule 'Management-Allow-Daemon' Allow $mgmt '10.77.10.1' TCP 24444
    Rule 'Management-Block-Daemon-Others' Block $mgmt '10.77.10.2-10.77.10.254' TCP 24444
    Rule 'Management-Allow-ICMP' Allow $mgmt '10.77.10.1' ICMPv4 $null
    Rule 'Game-Allow-ICMP' Allow $game '10.77.20.1' ICMPv4 $null
    Rule 'Java-Block-OtherLocal' Block @('0.0.0.0-10.77.20.1','10.77.20.3-255.255.255.255','::/1','8000::/1') Any TCP 25565 $JavaExe Public
    Rule 'Java-Block-OtherRemote' Block $game @('0.0.0.0-10.77.20.0','10.77.20.2-10.77.20.100','10.77.20.255-255.255.255.255') TCP 25565 $JavaExe Public
    Rule 'PublicRelay-Allow-Minecraft' Allow $game '10.77.20.1' TCP 25565 $JavaExe
    New-Item -ItemType File -Path $marker -ErrorAction Stop | Out-Null
} catch {
    foreach ($name in $created) { Remove-NetFirewallRule -Name $name -PolicyStore PersistentStore }
    throw
}
