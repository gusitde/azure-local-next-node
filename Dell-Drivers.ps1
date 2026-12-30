#Requires -Version 5.1
<#
  Dell-Drivers.ps1: the drivers of Dell's support matrix 2606 for Azure Local (14G, 15G and 16G servers)

  Dell's own image already holds these drivers. Use this script when the image of Microsoft was installed, or when part 5
  names a device or a network port without the driver of its maker. It installs drivers only, no firmware and no BIOS.

      .\Dell-Drivers.ps1 -Download -Model 'AX-650'    on any PC with internet: gets the files for this model from dell.com
      .\Dell-Drivers.ps1 -Check                       on the server: which of them fit. Changes nothing
      .\Dell-Drivers.ps1 -Install                     on the server: installs those that fit. The network can drop for a moment

  dell-drivers.csv must lie next to this script. Each file is checked against its SHA256 there, and must carry Dell's signature
  before it is started.
#>
param([switch]$Download, [switch]$Check, [switch]$Install, [string]$Model = '', [string]$Proxy = '',
    [string]$Folder = (Join-Path $PSScriptRoot 'drivers'))
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$matrix = 'https://dell.github.io/azurestack-docs/docs/hci/supportmatrix/2606/'
if (@($Download, $Check, $Install | Where-Object { $_ }).Count -ne 1) { throw 'Start it with one of -Download, -Check or -Install' }
if (-not $Model) {
    if ($Download) { throw "Name the model of the server, such as: -Download -Model 'AX-650'" }
    $Model = "$((Get-CimInstance Win32_ComputerSystem).Model)"
}
$short = ($Model -replace '^(PowerEdge|APEX)\s+', '').Trim()
$list = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'dell-drivers.csv') | Where-Object { ($_.Models -split ';') -contains $short })
if ($list.Count -eq 0) { throw "The list has no drivers for '$Model'. See Dell's support matrix: $matrix" }

# Is this the file that is meant? On the server, the signature is checked too.
function Test-Package($Row, [string]$Path, [switch]$Signed) {
    if (-not (Test-Path -LiteralPath $Path)) { return 'is not there' }
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne $Row.Sha256) { return 'has another SHA256 than the list' }
    if ($Signed) {
        $sign = Get-AuthenticodeSignature -LiteralPath $Path
        if ("$($sign.Status)" -ne 'Valid' -or "$($sign.SignerCertificate.Subject)" -notmatch 'O="?Dell') { return 'has no valid signature of Dell' }
    }
    return ''
}

if ($Download) {
    if (-not (Test-Path -LiteralPath $Folder)) { $null = New-Item -ItemType Directory -Path $Folder }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $way = @{ UseBasicParsing = $true; UserAgent = 'Mozilla/5.0' }
    if ($Proxy) { $way.Proxy = $Proxy }
    foreach ($row in $list) {
        $path = Join-Path $Folder $row.File
        if (Test-Package $row $path) {
            Write-Host "Getting $($row.Name) $($row.Version) ..."
            Invoke-WebRequest -Uri $row.Url -OutFile $path @way
        }
        $bad = Test-Package $row $path
        if ($bad) { throw "$($row.File) $bad. Delete it and start again" }
        Write-Host "OK  $($row.File)" -ForegroundColor Green
    }
    Write-Host "Copy this folder to the server: $PSScriptRoot"
    return
}

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Start PowerShell as Administrator'
}
if ("$((Get-Service -Name ClusSvc -ErrorAction SilentlyContinue).Status)" -eq 'Running') {
    throw 'This server is a node of a running cluster. Its drivers come through the updates of the cluster'
}
$means = @{ 0 = 'done'; 2 = 'done, a restart is needed'; 3 = 'this version or a newer one is there already'
    5 = 'no such device in this server, or this system is not supported' }
$restart = $false; $failed = 0
foreach ($row in $list) {
    $path = Join-Path $Folder $row.File
    $bad = Test-Package $row $path -Signed
    if ($bad) { throw "$($row.File) $bad. Nothing more was started" }
    $log = Join-Path $Folder "$($row.Id).log"
    $how = @('/s')
    if ($Check) { $how += '/c' }
    $how += "/l=`"$log`""
    $code = (Start-Process -FilePath $path -ArgumentList $how -Wait -PassThru).ExitCode
    $text = $means[[int]$code]
    if ($Check -and $code -eq 0) { $text = 'fits, and can be installed' }
    if (-not $text) { $text = "did not work, code $code, see $log"; $failed++ }
    if ($code -eq 2) { $restart = $true }
    Write-Host ('{0,-34} {1,-16} {2}' -f $row.Name, $row.Version, $text)
}
if ($restart) { Write-Host 'Restart the server now.' -ForegroundColor Yellow }
if ($Install) { Write-Host 'NEXT  run part 3 of AzLocal-NextNode.ps1 (new drivers can bring new ports), and then part 5. Do this before part 6.' }
if ($failed) { exit 1 }
