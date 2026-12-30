#region SAVE: THE SETTINGS OF A NODE THAT IS INSTALLED AGAIN ===========================================================
# Runs on   the server that will be installed again, BEFORE it is installed
# Changes   nothing. It writes NextNode-Saved.json
# Why       when the system of a server is newer than the cluster, Add-Server refuses it. It is installed again from an older
#           image, and goes back into the CURRENT cluster with its name, its address and the names of its ports
# After it  part 1 finds the file in its folder and asks whether it is meant

$SavedFile = Join-Path $Folder 'NextNode-Saved.json'

# Is this the plan of a node that goes back into the current cluster?
function Test-Rebuild($Plan) { return ("$($Plan.mode)" -eq 'rebuild') }

# The build of the system with its last update, such as 10.0.26100.32995.
function Get-SystemBuild {
    $windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    return "10.0.$($windows.CurrentBuildNumber).$($windows.UBR)"
}

# -1 when the first build is older than the second, 0 when both are the same, 1 when it is newer.
function Compare-Build([string]$One, [string]$Two) {
    $a = @($One -split '\.' | ForEach-Object { ConvertTo-Whole $_ }); $b = @($Two -split '\.' | ForEach-Object { ConvertTo-Whole $_ })
    foreach ($i in 0..3) { if ($a[$i] -lt $b[$i]) { return -1 }; if ($a[$i] -gt $b[$i]) { return 1 } }
    return 0
}

# The management port of this server and its network: the port with the default gateway. It must have exactly one address.
function Get-OwnNetwork($Ports) {
    $route = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' @Quiet | Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric })[0]
    if (-not $route) { throw 'this server has no default gateway, so its management port cannot be told' }
    $main = @($Ports | Where-Object { $_.Index -eq $route.InterfaceIndex })[0]
    if (-not $main) { throw 'the default gateway is not on a physical network port. Please ask us' }
    $own = @(Get-NetIPAddress -InterfaceIndex $main.Index -AddressFamily IPv4 @Quiet)
    if ($own.Count -ne 1) { throw "the port $($main.Name) has $($own.Count) addresses, and exactly one is expected. Please ask us" }
    if ("$($own[0].PrefixOrigin)" -eq 'Dhcp') { Write-Note 'The address came by DHCP. It will be set as a fixed address.' }
    $dns = @((Get-DnsClientServerAddress -InterfaceIndex $main.Index -AddressFamily IPv4).ServerAddresses | ForEach-Object { "$_" })
    return New-Row ([ordered]@{ port = $main.Name; vlan = [int]$main.Vlan; address = "$($own[0].IPAddress)"
        prefix = [int]$own[0].PrefixLength; gateway = "$($route.NextHop)"; dns = $dns })
}

# Everything that is kept of this server. It holds no password.
function Read-OwnSettings {
    $ports = @(Get-PortList)
    $net = Get-OwnNetwork $ports
    $time = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' @Quiet
    $azure = Read-OldAzure
    $kept = @($ports | ForEach-Object { New-Row ([ordered]@{ name = $_.Name; card = $_.Card; chip = $_.Chip; place = $_.Place; mac = $_.Mac
                link = $_.Link; speed = $_.Speed; vlan = $_.Vlan; maker = $_.Maker; driver = $_.Driver; roles = @() }) })
    return New-Row ([ordered]@{ about = 'Settings of a node before it is installed again. It holds no password.'; written = Get-Stamp
        name = $env:COMPUTERNAME; serial = "$((Get-CimInstance Win32_BIOS).SerialNumber)".Trim()
        model = "$((Get-CimInstance Win32_ComputerSystem).Model)".Trim(); build = Get-SystemBuild
        address = $net.address; prefix = $net.prefix; gateway = $net.gateway; dns = @($net.dns); vlan = $net.vlan; mainPort = $net.port
        zone = "$((Get-TimeZone).Id)"; timeServers = "$($time.NtpServer)"; proxy = $azure.proxy; azure = $azure; ports = $kept
        drives = @(Get-DataDrives | Select-Object Disk, Size, Media, Bus, Model, Content) })
}

function Show-Saved($Saved) {
    Write-Say "Name, tag     $($Saved.name), $($Saved.serial), $($Saved.model)"
    Write-Say "System        $($Saved.build)"
    Write-Say "Network       $($Saved.address)/$($Saved.prefix) on $($Saved.mainPort), VLAN $($Saved.vlan), gateway $($Saved.gateway)"
    Write-Say "DNS, proxy    $(@($Saved.dns) -join ', '); $(if ($Saved.proxy) { $Saved.proxy } else { 'no proxy' })"
    Write-Rows @($Saved.ports | Select-Object name, mac, vlan, speed, driver, card)
    Write-Head 'Saved. Nothing was changed.'
    Write-Ok "The file is $SavedFile"
    Write-Note 'The new installation erases this server. Copy the whole folder to a node of the current cluster NOW, then run part 1 there.'
}

function Invoke-Save {
    Write-Head 'SAVE the settings of this server before it is installed again. Nothing is changed.'
    if ("$((Get-Service -Name ClusSvc @Quiet).Status)" -eq 'Running' -or (Test-Path "$env:windir\Cluster\CLUSDB")) {
        throw ('this server is a node of a cluster. Do not install it again this way: the cluster would lose it. ' +
            'A node that is a member is repaired with Repair-Server')
    }
    $saved = Read-OwnSettings
    if (-not $saved.serial) { throw 'this server knows no service tag of its own, so it could not be recognized later. Please ask us' }
    if (Test-Path $SavedFile) {
        throw ("there is a file $SavedFile already, and it is not written over: after the new installation it holds the only good settings. " +
            'If it is out of date, give it another name and start this again')
    }
    Set-Content -LiteralPath $SavedFile -Value (ConvertTo-Json -InputObject $saved -Depth 6) -Encoding UTF8
    Show-Saved $saved
}
#endregion
