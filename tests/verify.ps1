#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -Filter *.ps1 -File) {
    $errorsFound = $null
    $tokens = $null
    [void][Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$tokens,[ref]$errorsFound)
    if ($errorsFound.Count) { throw "$($file.Name): $($errorsFound[0].Message)" }
}
$config = Get-Content -LiteralPath "$root\config.example.json" -Raw | ConvertFrom-Json
if ($config.publicHost -ne '203.0.113.10') { throw 'Use a documentation address in the example.' }
$nodeSource = Get-Content -LiteralPath "$root\mc-tui-node.ps1" -Raw -Encoding UTF8
$firewall = Get-Content -LiteralPath "$root\windows\Initialize-Firewall.ps1" -Raw -Encoding UTF8
$expected = @([regex]::Matches($nodeSource, "'(MCLink-(?:Game|Java|Management|PublicRelay)-[^']+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
$provided = @([regex]::Matches($firewall, "(?m)^\s*Rule '([^']+)'") | ForEach-Object { 'MCLink-'+$_.Groups[1].Value } | Sort-Object -Unique)
if ($expected.Count -ne 11 -or (Compare-Object $expected $provided)) { throw 'Firewall lifecycle and initialization differ.' }
foreach ($net in 'mgmt','game') {
    $sub = if ($net -eq 'mgmt') { 10 } else { 20 }
    $port = if ($net -eq 'mgmt') { 51820 } else { 51821 }
    $cloud = Get-Content -LiteralPath "$root\wireguard\cloud\mc-$net.conf.example" -Raw
    $win = Get-Content -LiteralPath "$root\wireguard\windows\mc-$net.conf.example" -Raw
    if (!$cloud.Contains("ListenPort = $port") -or !$cloud.Contains("AllowedIPs = 10.77.$sub.2/32") -or
        !$win.Contains("AllowedIPs = 10.77.$sub.0/24") -or !$win.Contains("Endpoint = 203.0.113.10:$port")) { throw "Tunnel mismatch: $net" }
}
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('mclink-test-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
try {
    Copy-Item -LiteralPath "$root\mc-tui.ps1" -Destination $fixture
    $config.instanceUuid = '1' * 32
    $config | ConvertTo-Json | Set-Content -LiteralPath "$fixture\config.local.json" -Encoding UTF8
    $output = & {
        function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{Status='Stopped'} }
        & "$fixture\mc-tui.ps1" -Mode Status 6>&1
    } | Out-String
    if (!$output.Contains('203.0.113.10:25565') -or !$output.Contains('本地节点不可达')) {
        throw 'The idle TUI did not use the example configuration.'
    }
} finally {
    foreach ($file in 'mc-tui.ps1','config.local.json') {
        if (Test-Path -LiteralPath "$fixture\$file") { Remove-Item -LiteralPath "$fixture\$file" }
    }
    [IO.Directory]::Delete($fixture)
}
& node --check "$root\cloud\mc-tui-daemon.cjs"
if ($LASTEXITCODE) { throw 'Node.js syntax check failed.' }
& node --test "$root\tests\daemon.test.cjs"
if ($LASTEXITCODE) { throw 'Daemon protocol tests failed.' }
Write-Host 'PASS: PowerShell syntax, sample configuration, 11 firewall names, WireGuard pairs and simulated Daemon operations.'
