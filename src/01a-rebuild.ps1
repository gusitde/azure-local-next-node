#region REBUILD: A NODE THAT IS INSTALLED AGAIN AND GOES BACK INTO THE CURRENT CLUSTER =================================
# When      the system of a server is newer than the cluster, Add-Server refuses it. It is installed again from an older image
# -Save     runs on that server BEFORE it is installed again. It changes nothing and writes NextNode-Saved.json
# Part 1    finds this file in its folder, asks whether it is meant, and takes the saved settings into the plan
# Part 6    then passes the solution version of the cluster to Microsoft's command. Every image needs one update at the
#           registration; without a version that update goes to a newer one than the cluster has

$SavedFile = Join-Path $Folder 'NextNode-Saved.json'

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

# Dell's image of June 2026 for this model, with Dell's drivers in it. Dell names it for clusters on 12.2604.1003 to 12.2609.1003.
function Get-DellImage([string]$Model, [string]$Solution) {
    if ($Solution -notmatch '^12\.260[4-9]\.1003\.') { return '' }
    $id = ''
    switch -Regex ($Model) {
        '(AX-|PowerEdge R)(770|670)$' { $id = '0TDCJ' }
        '(AX-|MC-|PowerEdge R)(760|660)$|(AX|MC)-45[12]0c$' { $id = '5C7XG' }
        'AX-(750|650)$' { $id = 'W2JYX' }
        'AX-(7525|6515)$' { $id = 'P59GW' }
        'AX-(640|740xd)$' { $id = 'F0X07' }
    }
    if ($id) { return "https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=$id" }
    return ''
}

# Reads this server and writes its settings into the file. It holds no password.
function Invoke-Save {
    Write-Head 'SAVE the settings of this server before it is installed again. Nothing is changed.'
    if ("$((Get-Service -Name ClusSvc @Quiet).Status)" -eq 'Running' -or (Test-Path "$env:windir\Cluster\CLUSDB")) {
        throw ('this server is a node of a cluster. Do not install it again this way: the cluster would lose it. ' +
            'A node that is a member is repaired with Repair-Server')
    }
    $route = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' @Quiet | Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric })[0]
    if (-not $route) { throw 'this server has no default gateway, so its management port cannot be told' }
    $ports = @(Get-PortList)
    $main = @($ports | Where-Object { $_.Index -eq $route.InterfaceIndex })[0]
    if (-not $main) { throw 'the default gateway is not on a physical network port. Please ask us' }
    $own = @(Get-NetIPAddress -InterfaceIndex $main.Index -AddressFamily IPv4 @Quiet)
    if ($own.Count -ne 1) { throw "the port $($main.Name) has $($own.Count) addresses, and exactly one is expected. Please ask us" }
    if ("$($own[0].PrefixOrigin)" -eq 'Dhcp') { Write-Note 'The address came by DHCP. It will be set as a fixed address.' }
    $dns = @((Get-DnsClientServerAddress -InterfaceIndex $main.Index -AddressFamily IPv4).ServerAddresses | ForEach-Object { "$_" })
    $time = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' @Quiet
    $azure = Read-OldAzure
    $saved = New-Row ([ordered]@{ about = 'Settings of a node before it is installed again. It holds no password.'; written = Get-Stamp
        name = $env:COMPUTERNAME; serial = "$((Get-CimInstance Win32_BIOS).SerialNumber)".Trim()
        model = "$((Get-CimInstance Win32_ComputerSystem).Model)".Trim(); build = Get-SystemBuild
        address = "$($own[0].IPAddress)"; prefix = [int]$own[0].PrefixLength; gateway = "$($route.NextHop)"; dns = $dns
        vlan = [int]$main.Vlan; mainPort = $main.Name; zone = "$((Get-TimeZone).Id)"; timeServers = "$($time.NtpServer)"; proxy = $azure.proxy
        azure = $azure
        ports = @($ports | ForEach-Object { New-Row ([ordered]@{ name = $_.Name; card = $_.Card; chip = $_.Chip; place = $_.Place
                    mac = $_.Mac; link = $_.Link; speed = $_.Speed; vlan = $_.Vlan; maker = $_.Maker; driver = $_.Driver; roles = @() }) })
        drives = @(Get-DataDrives | Select-Object Disk, Size, Media, Bus, Model, Content) })
    if (-not $saved.serial) { throw 'this server knows no service tag of its own, so it could not be recognized later. Please ask us' }
    if (Test-Path $SavedFile) {
        throw ("there is a file $SavedFile already, and it is not written over: after the new installation it holds the only good settings. " +
            'If it is out of date, give it another name and start this again')
    }
    Set-Content -LiteralPath $SavedFile -Value (ConvertTo-Json -InputObject $saved -Depth 6) -Encoding UTF8
    Write-Say "Name, tag     $($saved.name), $($saved.serial), $($saved.model)"
    Write-Say "System        $($saved.build)"
    Write-Say "Network       $($saved.address)/$($saved.prefix) on $($saved.mainPort), VLAN $($saved.vlan), gateway $($saved.gateway)"
    Write-Say "DNS, proxy    $($dns -join ', '); $(if ($saved.proxy) { $saved.proxy } else { 'no proxy' })"
    Write-Rows @($saved.ports | Select-Object name, mac, vlan, speed, driver, card)
    Write-Head 'Saved. Nothing was changed.'
    Write-Ok "The file is $SavedFile"
    Write-Note 'The new installation erases this server. Copy the whole folder to a node of the current cluster NOW, then run part 1 there.'
}

# Is there a saved node, and is it the one that is meant now? A file that was left from another time must not decide this.
function Confirm-Rebuild {
    if (-not (Test-Path $SavedFile)) { return $false }
    $saved = Get-Content -LiteralPath $SavedFile -Raw | ConvertFrom-Json
    Write-Head "Saved settings were found: $($saved.name), service tag $($saved.serial), saved $($saved.written)"
    if (-not (Confirm-Change 'Is this server installed again and added to the CURRENT cluster?')) {
        Write-Say 'Then this plan is for the first node of a NEW cluster.'
        return $false
    }
    # When Add-Server has added the node in part, the cluster knows it already, and Microsoft wants Repair-Server then.
    if (-not (Confirm-Change 'Did every earlier Add-Server for it stop at the checks, before it added anything (or was there none)?')) {
        throw ('then the cluster may know this node already, and Microsoft repairs it with Repair-Server. Ask Microsoft before you ' +
            'install it again. Nothing was changed')
    }
    return $true
}

# The version that the cluster runs now. Everything after it depends on this value, so it is read and never guessed.
function Read-ClusterTarget {
    $version = "$((Read-Try { Get-SolutionUpdateEnvironment }).CurrentVersion)"
    $form = '^12\.\d{4}\.\d+\.\d+$'
    if ($version -match '^1[01]\.') {
        throw "the cluster runs $version. This way needs a cluster on version 12. Update the cluster first. Do not install the node again now"
    }
    if ($version -notmatch $form) {
        Write-Note 'The solution version could not be read. The Azure portal shows it on the page of the cluster, under Updates.'
        $version = Read-Value 'Solution version of the current cluster, such as 12.2606.1003.205' '' $form
    }
    return New-Row ([ordered]@{ solution = $version; build = Get-SystemBuild })
}

# The new node keeps its name, its address and its port names. Only the place in Azure is asked: Enter takes that of the cluster.
function Read-RebuildAnswers($Network, [string]$Cluster, $Azure, $Saved) {
    if (@($Network.nodes | ForEach-Object { $_.name }) -contains $Saved.name) {
        throw "$($Saved.name) is a node of this cluster already. Then it is repaired with Repair-Server, and not added"
    }
    if (@(@($Network.nodes | ForEach-Object { $_.address }) + @($Network.shared)) -contains $Saved.address) {
        throw "the saved address $($Saved.address) belongs to the current cluster"
    }
    if (-not (Test-SameNetwork $Saved.address $Network.address $Network.prefix)) {
        throw "the saved address $($Saved.address) is not in the management network of $($Network.address)/$($Network.prefix)"
    }
    $account = Get-DomainAccount $Saved.name
    if ($account -ne 'no') {
        $there = "The domain has a computer account $($Saved.name) already."
        if ($account -eq 'unknown') { $there = "The domain could not be asked for a computer account $($Saved.name)." }
        Write-Note ("$there An old account can stop the joining of the domain. " +
            'Let the administrator of the domain look at it before Add-Server.')
    }
    Write-Head "The node $($Saved.name) is built again with its saved settings. Enter takes the value in [ ]."
    $id = '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
    $tenant = Read-Value 'Azure tenant ID' $Azure.tenant $id
    $subscription = Read-Value 'Azure subscription ID' $Azure.subscription $id
    $region = (Read-Value 'Azure region' $Azure.region '^[A-Za-z0-9 ]{4,30}$').ToLower() -replace '\s', ''
    $group = Read-Value 'Resource group of the nodes of the current cluster' $Azure.group '^[\w().-]{0,89}[\w()-]$'
    $proxy = "$($Azure.proxy)"
    if (-not $proxy) { $proxy = "$($Saved.proxy)" }
    return New-Row ([ordered]@{ name = $Saved.name; address = $Saved.address; vlan = [int]$Saved.vlan; cluster = $Cluster; rangeStart = ''
        rangeEnd = ''; tenant = $tenant; subscription = $subscription; region = $region; group = $group; proxy = $proxy })
}

# The saved ports with what each carries in the cluster. The names must be those of the cluster's intents. When they are not,
# the ports of the current node stay in the plan, and part 2 matches them by the place of the cards.
function Get-RebuildPorts($Plan, $Saved) {
    $have = @($Saved.ports | ForEach-Object { "$($_.name)" })
    $lost = @($Plan.intents | ForEach-Object { $_.ports } | Where-Object { $have -notcontains $_ } | Sort-Object -Unique)
    if ($lost.Count -gt 0) {
        Write-Note ("The saved node had no port called $($lost -join ', '), and the cluster needs these names. " +
            'The names of the current node are taken instead. Compare the table of part 2 with the cables.')
        return @($Plan.ports)
    }
    foreach ($port in @($Saved.ports)) {
        $port.roles = @($Plan.intents | Where-Object { @($_.ports) -contains $port.name } | ForEach-Object { $_.types } | Where-Object { $_ })
    }
    return @($Saved.ports)
}

function Read-RebuildPlan($Plan, $Azure) {
    $saved = Get-Content -LiteralPath $SavedFile -Raw | ConvertFrom-Json
    if (@($Plan.intents).Count -eq 0) {
        throw 'the network intents of the cluster could not be read, and the port names of the node must fit them. Run part 1 on another node'
    }
    $target = Read-ClusterTarget
    $Plan.new = Read-RebuildAnswers $Plan.network $Plan.old.cluster $Azure $saved
    $Plan.ports = @(Get-RebuildPorts $Plan $saved)
    foreach ($pair in @('mode', 'rebuild'), @('target', $target), @('saved', $saved)) {
        $Plan | Add-Member -MemberType NoteProperty -Name $pair[0] -Value $pair[1]
    }
}

# What comes between part 1 and part 2: the image, and the old entry in Azure.
function Show-RebuildNext($Plan) {
    $to = $Plan.target; $link = Get-DellImage $Plan.saved.model $to.solution
    Write-Head "THE CLUSTER RUNS $($to.solution), system $($to.build)"
    Write-Say "$($Plan.saved.name) had the system $($Plan.saved.build)."
    Write-Head 'NEXT: install the node again'
    Write-Say "1. Leave the folder $Folder on this server. The new installation erases the copy on $($Plan.new.name)."
    if ($link) {
        Write-Say "2. Download the Dell image for $($Plan.saved.model), with the drivers of Dell and its SBE 5.0.2606 in it:"
        Write-Say "    $link"
    }
    else {
        Write-Say "2. No Dell image is listed for $($Plan.saved.model) and this version. Take the image of Microsoft of the same release:"
        Write-Say "    https://aka.ms/hcireleaseimage/$(($to.solution -split '\.')[1])"
        Write-Say '   and install the drivers of the maker after it (Dell: Dell-Drivers.ps1).'
    }
    Write-Say "3. In the Azure portal, delete the old entry of $($Plan.new.name) (Machine - Azure Arc), and only this one."
    Write-Say '4. Install the image through the iDRAC on the system drive. No Windows Update, and no domain.'
    Write-Say '5. Give the node its network, copy the folder back, and run parts 2 to 6. Part 4 erases all data drives of the node.'
    Write-Note 'Part 4 takes no plan that is older than a day. If the installation takes longer, run part 1 again and copy the folder again.'
}

# What the cluster needs from the ports of this node and does not find, as a text; nothing when all is right. Every intent of
# the cluster names its ports, and after the registration these names cannot be changed any more.
function Get-PortDoubt($Plan) {
    $ports = @(Get-PortList)
    $lost = @($Plan.intents | ForEach-Object { $_.ports } | Where-Object { @($ports | ForEach-Object { $_.Name }) -notcontains $_ } |
            Sort-Object -Unique)
    if ($lost.Count -gt 0) { return "no port is called $($lost -join ', ')" }
    $holder = @(Get-NetIPAddress -IPAddress $Plan.new.address @Quiet)[0]
    $main = @($ports | Where-Object { $_.Index -eq $holder.InterfaceIndex })[0]
    if (-not $main) { return "no port has the address $($Plan.new.address)" }
    if ($main.Vlan -ne [int]$Plan.new.vlan) { return "$($main.Name) has the VLAN $($main.Vlan), planned is $($Plan.new.vlan)" }
}

# What Microsoft's registration says about itself: Succeeded, Failed, InProgress, or that nothing could be read.
function Get-RegistrationState { return "$(Read-Try { (Get-ArcBootstrapStatus).Response.Status } 'no state')" }

# The lines of part 5 that only a rebuild has.
function Get-RebuildChecks($Plan) {
    $now = Get-SystemBuild; $to = $Plan.target
    $side = Compare-Build $now $to.build
    $shown = "$now, cluster $($to.build)"
    if ($side -lt 0) { $shown += ' (part 6 brings it there)' }
    New-CheckLine 'System not newer than the cluster' ($side -le 0) $shown `
        'Add-Server refuses this node. Install it again from the image that part 1 names, and do not run Windows Update.'
    $doubt = "$(Get-PortDoubt $Plan)"
    New-CheckLine 'Port names fit the cluster' (-not $doubt) $doubt `
        'Install the drivers of the maker when ports are missing, then run part 3 again, BEFORE part 6. After part 6 it is too late.'
    if (-not (Get-Command -Name Invoke-AzStackHciArcInitialization @Quiet)) { return }   # another line says that it is not there yet
    New-CheckLine 'Version can be fixed' (Test-VersionSwitch) $to.solution `
        'The command of Microsoft on this image takes no TargetSolutionVersion. Do not register. Take the image that part 1 names.'
}

# Does Microsoft's command on this image know the switch for the version?
function Test-VersionSwitch {
    return (@((Get-Command -Name Invoke-AzStackHciArcInitialization @Quiet).Parameters.Keys) -contains 'TargetSolutionVersion')
}

# Stops part 6 before anything is registered when the node could not get, or could not keep, the version of the cluster.
function Assert-Target($Plan) {
    $now = Get-SystemBuild
    if ((Compare-Build $now $Plan.target.build) -gt 0) {
        throw ("the system $now is newer than the cluster ($($Plan.target.build)), and Add-Server would refuse the node. " +
            'It must be installed again. Nothing was registered now')
    }
    $doubt = "$(Get-PortDoubt $Plan)"
    if ($doubt -and -not (Get-ArcPlace)) {
        throw "$doubt. Run part 3 again. After the registration it could not be changed. Nothing was registered"
    }
    if (-not (Test-VersionSwitch)) {
        throw 'the command of Microsoft on this image takes no TargetSolutionVersion, so the version could not be fixed. Nothing was registered'
    }
}

# Why the node is not ready for Add-Server yet, on the screen. True when it is ready.
function Test-RebuildDone($Plan) {
    $now = Get-SystemBuild; $state = Get-RegistrationState
    $side = Compare-Build $now $Plan.target.build
    if ($side -gt 0) { throw "the system is $now now, newer than the cluster. Do not run Add-Server" }
    if ($side -eq 0 -and $state -eq 'Succeeded') { return $true }
    Write-Note "The system is $now, planned $($Plan.target.build). The registration says: $state. Do not run Add-Server yet."
    if ($state -in 'Failed', 'Succeeded') {
        Write-Say "Waiting does not help here. Run part 6 once more. If it stays so, Azure may not offer $($Plan.target.solution) any more:"
        Write-Say "run Collect-ArcBootstrapSupportLogs, and send us its file and the folder $Folder."
    }
    else { Write-Say 'Let it finish (about 45 minutes and a restart), then run part 6 again.' }
    return $false
}

# The end of part 6: the way back into the cluster.
function Show-AddNode($Plan) {
    $new = $Plan.new
    Write-Ok "The system is $(Get-SystemBuild), the same as in the cluster."
    Write-Head 'NEXT: add the node to the cluster'
    Write-Say "1. In Azure, give the machine $($new.name) the same roles that the other nodes have:"
    Write-Say '   Azure Stack HCI Device Management Role, Connected InfraVMs, Key Vault Secrets User.'
    Write-Say '2. On a node of the cluster, signed in with the deployment account. The window asks for the local'
    Write-Say "   administrator of $($new.name):"
    Write-Say "    Add-Server -Name '$($new.name)' -HostIpv4 '$($new.address)' -LocalAdminCredential (Get-Credential)"
    Write-Say '   Did the earlier Add-Server stop at the checks, before it added anything? Then this line goes on with it:'
    Write-Say '    Add-Server -Rerun'
    Write-Say '   If it had added the node in part already, take Repair-Server, or ask Microsoft first.'
    Write-Say '3. Follow it with the number that Add-Server shows. After it, wait until the storage has no job left:'
    Write-Say '    Start-MonitoringActionplanInstanceToComplete -ActionPlanInstanceID <number>'
    Write-Say '    Get-VirtualDisk | Get-StorageJob'
}
#endregion
