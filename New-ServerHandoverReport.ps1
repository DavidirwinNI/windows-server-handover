[CmdletBinding()]
param(
    [Parameter()]
    [string]$DataPath = (Join-Path $PWD 'Server-Handover-Data'),

    [Parameter()]
    [string]$OutputFile = (Join-Path $PWD 'RDS-HyperV-Server-Handover.html'),

    [Parameter()]
    [string]$Title = 'RDS / Hyper-V Server Handover',

    [Parameter()]
    [string]$PreparedBy = $env:USERNAME
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Import-OptionalCsv {
    param([string]$Name)
    $path = Join-Path $DataPath $Name
    if (Test-Path $path) { return @(Import-Csv $path) }
    return @()
}

function ConvertTo-HtmlTable {
    param(
        [object[]]$Rows,
        [string[]]$Properties,
        [string]$EmptyMessage = 'No data was collected.'
    )
    if (@($Rows).Count -eq 0) { return "<p class='empty'>$EmptyMessage</p>" }
    return ($Rows | Select-Object $Properties | ConvertTo-Html -Fragment)
}

if (-not (Test-Path $DataPath)) {
    throw "Data folder not found: $DataPath"
}

$summary = @(Import-OptionalCsv 'ServerSummary.csv')
if ($summary.Count -eq 0) { throw "ServerSummary.csv is missing or empty in $DataPath" }
$cpu = @(Import-OptionalCsv 'Processors.csv')
$disks = @(Import-OptionalCsv 'Disks.csv')
$roles = @(Import-OptionalCsv 'InstalledRolesAndFeatures.csv')
$nics = @(Import-OptionalCsv 'NetworkInterfaces.csv')
$rdsWeb = @(Import-OptionalCsv 'RDSWebAccess.csv')
$errors = @(Import-OptionalCsv 'CollectionErrors.csv')

$serverIndex = foreach ($server in ($summary | Sort-Object ComputerName)) {
    $anchor = 'server-' + ($server.ComputerName -replace '[^A-Za-z0-9_-]', '-')
    $encodedName = [System.Net.WebUtility]::HtmlEncode($server.ComputerName)
    "<li><a href='#$anchor'>$encodedName</a></li>"
}

$sections = foreach ($server in ($summary | Sort-Object ComputerName)) {
    $name = $server.ComputerName
    $anchor = 'server-' + ($name -replace '[^A-Za-z0-9_-]', '-')
    $serverSummary = @($server | Select-Object ComputerName, Manufacturer, Model, SerialNumber, Domain,
        OperatingSystem, OSVersion, OSBuild, LastBootTime, SystemType, LogicalProcessors,
        ProcessorSockets, MemoryGB, TimeZone, PowerShellVersion, CollectedAt)

    $serverCpu = @($cpu | Where-Object ComputerName -eq $name)
    $serverDisks = @($disks | Where-Object ComputerName -eq $name)
    $serverRoles = @($roles | Where-Object ComputerName -eq $name)
    $serverNics = @($nics | Where-Object ComputerName -eq $name)
    $serverRdsWeb = @($rdsWeb | Where-Object ComputerName -eq $name)

    @"
<section class="server" id="$anchor">
  <h2>$([System.Net.WebUtility]::HtmlEncode($name))</h2>
  <p class="back"><a href="#server-index">Back to server index</a></p>
  <h3>Server specification</h3>
  $(ConvertTo-HtmlTable $serverSummary @('ComputerName','Manufacturer','Model','SerialNumber','Domain','OperatingSystem','OSVersion','OSBuild','LastBootTime','SystemType','LogicalProcessors','ProcessorSockets','MemoryGB','TimeZone','PowerShellVersion','CollectedAt'))
  <h3>Processors</h3>
  $(ConvertTo-HtmlTable $serverCpu @('Socket','Name','Manufacturer','Cores','LogicalProcessors','MaxClockMHz'))
  <h3>Disk volumes</h3>
  $(ConvertTo-HtmlTable $serverDisks @('Drive','VolumeName','FileSystem','SizeGB','FreeGB','FreePercent'))
  <h3>Network interfaces and IP configuration</h3>
  $(ConvertTo-HtmlTable $serverNics @('Interface','Description','Status','MacAddress','LinkSpeed','VlanID','DHCP','IPv4','IPv6','Gateway','DNSServers'))
  <h3>RDS Web Access and certificate</h3>
  $(ConvertTo-HtmlTable $serverRdsWeb @('SiteName','URL','Protocol','Binding','CertificateInstalled','CertificateStatus','CertificateSubject','CertificateIssuer','CertificateThumbprint','CertificateStore','CertificateValidFrom','CertificateExpires','DaysUntilExpiry') 'RDS Web Access is not installed on this server.')
  <h3>Installed roles and features</h3>
  $(ConvertTo-HtmlTable $serverRoles @('Type','Name','DisplayName','InstallState'))
</section>
"@
}

$errorSection = if ($errors.Count -gt 0) {
    "<section class='server warning'><h2>Collection warnings</h2>$(ConvertTo-HtmlTable $errors @('ComputerName','CollectedAt','Error'))</section>"
} else { '' }

$encodedTitle = [System.Net.WebUtility]::HtmlEncode($Title)
$encodedAuthor = [System.Net.WebUtility]::HtmlEncode($PreparedBy)
$generated = (Get-Date).ToString('dd MMMM yyyy HH:mm zzz')
$html = @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$encodedTitle</title>
<style>
  body { font-family: Segoe UI, Arial, sans-serif; color: #202830; margin: 36px; line-height: 1.4; }
  h1 { color: #17365d; margin-bottom: 6px; }
  h2 { color: #1f4e78; border-bottom: 2px solid #5b9bd5; padding-bottom: 5px; }
  h3 { color: #385d7a; margin-top: 24px; }
  .meta { color: #59636e; margin-bottom: 30px; }
  .index { background: #eef4f8; border: 1px solid #b8c2cc; padding: 12px 22px; margin: 20px 0 32px; }
  .index ul { columns: 2; padding-left: 22px; }
  .index li { margin: 5px 0; }
  a { color: #1f4e78; }
  .back { float: right; margin-top: -45px; font-size: 12px; }
  .server { page-break-before: always; margin-bottom: 45px; }
  .server:first-of-type { page-break-before: auto; }
  table { border-collapse: collapse; width: 100%; font-size: 12px; margin: 8px 0 18px; }
  th { background: #1f4e78; color: white; text-align: left; }
  th, td { border: 1px solid #b8c2cc; padding: 6px 8px; vertical-align: top; overflow-wrap: anywhere; }
  tr:nth-child(even) { background: #eef4f8; }
  .empty { color: #69737d; font-style: italic; }
  .warning { border: 2px solid #c65911; padding: 15px; }
  @media print { body { margin: 14mm; } }
</style>
</head>
<body>
<h1>$encodedTitle</h1>
<div class="meta">Prepared by $encodedAuthor &bull; Generated $generated &bull; $($summary.Count) server(s)</div>
<nav class="index" id="server-index">
  <h2>Server index</h2>
  <ul>$($serverIndex -join "`n")</ul>
</nav>
$($sections -join "`n")
$errorSection
</body>
</html>
"@

$parent = Split-Path -Parent $OutputFile
if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
[System.IO.File]::WriteAllText($OutputFile, $html, [System.Text.UTF8Encoding]::new($false))
Write-Host "Handover report created: $((Resolve-Path $OutputFile).Path)" -ForegroundColor Green
