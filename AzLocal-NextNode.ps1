#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
  AzLocal-NextNode.ps1                                                           version 1.1.1, 31 December 2026

  WHAT IT IS FOR
  You run an Azure Local cluster. Another server, with a fresh installation of Azure Local, becomes the first node of
  a NEW cluster. This script reads how a node of the current cluster is built and prepares the new node by it, up to
  its registration with Azure Arc. The new cluster itself is then deployed in the Azure portal. The VMs move later.

  HOW IT WORKS
  There are six parts. You start every part on its own. Each part first says what it does and what it changes, and it
  asks before it changes anything. You can start any part again: what is right already stays as it is.

      Part  Runs on                       What it does                                       Does it change something?
      ----  ----------------------------  -------------------------------------------------  -------------------------
      1     a node of the current cluster reads the cluster, asks for the name and the       no (it writes files)
                                          address of the new node, writes the plan
      2     the new node                  shows what differs from the plan                   no
      3     the new node                  sets names, address, VLAN, DNS, time               yes, and it restarts once
      4     the new node                  WIPES the data drives of the old cluster           yes, it cannot be undone
      5     the new node                  checks that the node is ready for Azure            no
      6     the new node                  registers the node with Azure Arc                  yes, in Azure

  A NODE THAT IS INSTALLED AGAIN and goes back into the CURRENT cluster: start the script with -Save on that server before
  the installation, and copy the folder to a node of the cluster. Part 1 finds the saved settings and does the rest.

  HOW TO START A PART (in PowerShell as Administrator; the number at the end is the part)
      powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 1
  Without a number, the script shows the list of the parts and does nothing else.

  THE FILES, all in C:\AzLocal
      NextNode-Saved.json          only with -Save: the settings of a node before it is installed again
      NextNode-Plan.json           the plan: part 1 writes it, parts 2 to 6 read it
      NextNode-Portal-Values.txt   what you enter in the Azure portal
      NextNode-Result.txt          what parts 5 and 6 found on the new node
      NextNode-<computer>.log      everything that was shown on the screen
  No file holds a password, and the script never asks for one.
#>
param(
    [ValidateRange(0, 6)][int]$Part = 0,      # the part that is started; 0 shows the list
    [string]$Folder = 'C:\AzLocal',           # where the plan and the log files lie
    [switch]$Save                             # on a server that is installed again: save its settings first
)

#region SETTINGS AND HELPERS ==========================================================================================
# Used by all parts. Nothing in this section changes the server.
# Cluster nodes often run with Application Control. PowerShell is then restricted: it takes Microsoft's commands and
# simple types only. This is why no .NET class such as [math] is used in this script, and why New-Row makes the objects.

$ErrorActionPreference = 'Stop'               # an error ends the part, so that nothing goes on half done
$Quiet = @{ ErrorAction = 'SilentlyContinue' } # for reads that may find nothing: Get-Something @Quiet
$PlanFile = Join-Path $Folder 'NextNode-Plan.json'
$PortalFile = Join-Path $Folder 'NextNode-Portal-Values.txt'
$ResultFile = Join-Path $Folder 'NextNode-Result.txt'
$ArcAgent = "$env:ProgramFiles\AzureConnectedMachineAgent\azcmagent.exe"   # the program of Azure Arc

# An object with named values, in the order in which they are written.
function New-Row($Values) { return (New-Object -TypeName PSObject -Property $Values) }

# The six parts in words. Each part shows its lines before it starts.
$Parts = @(
    New-Row ([ordered]@{ No = 1; Title = 'Read the current cluster and write the plan'; Where = 'a node of the current cluster'
        Purpose = 'Picks up how a node of the current cluster is built: network ports, addresses, VLAN, storage, VMs, Azure. ' +
            'Asks for the name and the address of the new node. Writes all of it into the plan that the other parts use.'
        Changes = 'Nothing in the cluster. It only writes files into its own folder.'
        Back = 'Not needed.' })
    New-Row ([ordered]@{ No = 2; Title = 'Look at the new node'; Where = 'the new node'
        Purpose = 'Compares the new node with the plan: is it the right server, which network port is which, ' +
            'what will part 3 set, what is still on the drives.'
        Changes = 'Nothing.'
        Back = 'Not needed.' })
    New-Row ([ordered]@{ No = 3; Title = 'Set the names, the address and the basic settings'; Where = 'the new node'
        Purpose = 'Azure takes over the name and the network of the node as they are when it is registered, ' +
            'and they cannot be changed afterwards. So they are set first.'
        Changes = 'Computer name, names of the network ports, fixed address, VLAN, gateway, DNS, time. DHCP goes off. ' +
            'Windows Update no longer installs by itself. The node restarts once.'
        Back = 'Run part 1 again with other answers, copy the plan to the new node, and run part 3 again. This works until part 6.' })
    New-Row ([ordered]@{ No = 4; Title = 'Wipe the data drives and the old cluster configuration on them'; Where = 'the new node'
        Purpose = 'The data drives were part of a cluster and still carry its storage pool. A new cluster takes empty drives only.'
        Changes = 'ERASES every data drive of this node. The drive of the operating system is not touched.'
        Back = 'None. What was on these drives is gone.' })
    New-Row ([ordered]@{ No = 5; Title = 'Check that the node is ready for Azure'; Where = 'the new node'
        Purpose = 'Checks what Azure checks again at the deployment, so that a problem shows now and not in the portal.'
        Changes = 'Nothing.'
        Back = 'Not needed.' })
    New-Row ([ordered]@{ No = 6; Title = 'Register the node with Azure Arc'; Where = 'the new node'
        Purpose = 'Makes the node visible in your Azure subscription. The portal picks it from there when you deploy the cluster.'
        Changes = 'Registers this server in the resource group of the plan, with the command of Microsoft. ' +
            'That command may install an update first and restart the server.'
        Back = 'Only a new installation of the operating system undoes it.' })
)

# One text on the screen, behind its mark. A long text goes on several lines and is cut between two words. A text that
# begins with a space is a command to copy: it always stays on one line.
function Write-Marked([string]$Mark, [string]$Text, [string]$Color) {
    $look = @{}
    if ($Color) { $look.ForegroundColor = $Color }
    while ($Text.Length -gt 104 -and $Text -match '^\S') {
        $cut = $Text.LastIndexOf(' ', 104)
        if ($cut -lt 1) { break }
        Write-Host "  $Mark$($Text.Substring(0, $cut))" @look
        $Text = $Text.Substring($cut + 1)
        $Mark = ' ' * $Mark.Length
    }
    Write-Host "  $Mark$Text" @look
}

# The kinds of lines: a heading, a plain line, a good result, a point to look at, a text with a label before it.
function Write-Head([string]$Text) { Write-Host ''; Write-Host "== $Text" -ForegroundColor Cyan }
function Write-Say([string]$Text) { Write-Marked '' $Text }
function Write-Ok([string]$Text) { Write-Marked 'OK    ' $Text Green }
function Write-Note([string]$Text) { Write-Marked 'NOTE  ' $Text Yellow }
function Write-Long([string]$Label, [string]$Text) { Write-Marked ('{0,-10}' -f $Label) $Text }

# Objects as a table.
function Write-Rows($Rows) {
    $text = @($Rows) | Format-Table -AutoSize -Wrap | Out-String -Width 116
    foreach ($line in ($text -split "`r?`n")) { if ($line.Trim()) { Write-Host "  $line" } }
}

# What a part is for and what it changes. Every part begins with it.
function Show-Part([int]$No) {
    $one = @($Parts | Where-Object { $_.No -eq $No })[0]
    Write-Head "PART $No of 6: $($one.Title)"
    Write-Long 'Runs on' $one.Where
    Write-Long 'Purpose' $one.Purpose
    Write-Long 'Changes' $one.Changes
    Write-Long 'Way back' $one.Back
}

# One question. Enter takes the value in [ ]. Keys that were pressed before the question was shown do not answer it.
function Read-Text([string]$Question, [string]$Proposal = '') {
    try { $Host.UI.RawUI.FlushInputBuffer() } catch { $null = $_ }
    $shown = ''
    if ($Proposal) { $shown = " [$Proposal]" }
    $typed = Read-Host "  ? $Question$shown"
    # Enter gives an empty text. A window without a keyboard gives nothing at all, and asking again would never end.
    if ($null -eq $typed) {
        throw ('this window passes no keys on to the script, as in a PowerShell session over the network. ' +
            'Sign in at the console of the server or with Remote Desktop, and start the part there')
    }
    if ("$typed".Trim()) { return "$typed".Trim() }
    return $Proposal
}

# A change is made only after the word yes.
function Confirm-Change([string]$Question) { return ((Read-Text "$Question Type yes to go on") -eq 'yes') }

# A read that may fail: then the value of $Else.
function Read-Try([scriptblock]$Read, $Else = $null) { try { & $Read } catch { $Else } }

# The time now in UTC, written the same way in every language of Windows.
function Get-Stamp { return ([datetime]::UtcNow.ToString('yyyy-MM-dd HH:mm', [cultureinfo]::InvariantCulture) + ' UTC') }

# A number out of any text, 0 when there is none.
function ConvertTo-Whole($Value) { return [int]("$Value" -as [int]) }

# Arithmetic with addresses: an address is a number of 32 bits, and so the next address is that number plus 1.
function Test-IpText([string]$Ip) {
    if ($Ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { return $false }
    return (@($Ip -split '\.' | Where-Object { [int]$_ -gt 255 }).Count -eq 0)
}
function ConvertTo-IpNumber([string]$Ip) {
    $sum = [long]0
    foreach ($byte in ($Ip -split '\.')) { $sum = $sum * 256 + [long]$byte }
    return $sum
}
function ConvertFrom-IpNumber([long]$Number) { return (@(24, 16, 8, 0 | ForEach-Object { ($Number -shr $_) -band 255 }) -join '.') }
function Get-NetworkSize([int]$Prefix) { return ([long]1 -shl (32 - $Prefix)) }
function ConvertTo-Mask([int]$Prefix) { return (ConvertFrom-IpNumber ([long]4294967296 - (Get-NetworkSize $Prefix))) }

# True when $Ip is an address that a computer can have in the network that $Other is in.
function Test-SameNetwork([string]$Ip, [string]$Other, [int]$Prefix) {
    $size = Get-NetworkSize $Prefix
    $base = ConvertTo-IpNumber $Other
    $first = $base - ($base % $size)
    $number = ConvertTo-IpNumber $Ip
    return ($number -gt $first -and $number -lt ($first + $size - 1))
}

# True when some computer has this address. It is asked with a ping. A computer that refuses pings still answers with
# its hardware address, and Windows notes that address in its neighbour table.
function Test-AddressUsed([string]$Ip) {
    if (@(ping.exe -n 1 -w 1000 $Ip) -match 'TTL=') { return $true }
    foreach ($look in 1..12) {
        $seen = @(Get-NetNeighbor -IPAddress $Ip @Quiet | Where-Object { "$($_.LinkLayerAddress)" -replace '[-:0]', '' })
        if (@($seen | Where-Object { "$($_.State)" -in 'Reachable', 'Permanent' }).Count -gt 0) { return $true }
        if (@($seen | Where-Object { "$($_.State)" -in 'Stale', 'Delay', 'Probe' }).Count -eq 0) { return $false }
        Start-Sleep -Seconds 1
    }
    return $true
}

# How many seconds the clock of this server differs from the clock of $Source; nothing when $Source does not answer.
function Get-ClockOffset([string]$Source) {
    $chart = "$(w32tm.exe /stripchart "/computer:$Source" /samples:1 /dataonly | Out-String)"
    if ($chart -match '([+-]\d+)[.,](\d+)s') { return [double]"$($Matches[1]).$($Matches[2])" }
}

# The network ports of this server, without the USB port of the iDRAC. Place says where the card sits (PCI segment, bus,
# device, function), and Chip what it is. Both are equal in two servers of the same build: this is how the script
# finds the port of the new node that belongs to a port of the current node, whatever the two are called.
function Get-PortList {
    $place = @{}   # the name of a port -> its place. Windows versions name these four fields in two ways
    $fields = @('SegmentNumber', 'Segment'), @('BusNumber', 'Bus'), @('DeviceNumber', 'Device'), @('FunctionNumber', 'Function')
    foreach ($card in @(Get-NetAdapterHardwareInfo @Quiet)) {
        $spot = foreach ($names in $fields) {
            "$(@($names | Where-Object { $card.PSObject.Properties[$_] } | ForEach-Object { $card.$_ })[0])"
        }
        $place["$($card.Name)"] = $spot -join ':'
    }
    foreach ($port in @(Get-NetAdapter -Physical | Sort-Object Name)) {
        if ("$($port.PnPDeviceID)" -like 'USB\*' -or "$($port.InterfaceDescription)" -match 'Remote NDIS|USB') { continue }
        $chip = ''   # most cards name it as VEN_15B3&DEV_1017, those of QLogic and Marvell as PCI_80701077
        if ("$($port.PnPDeviceID)" -match 'VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4}|PCI_[0-9A-F]{8}') { $chip = $Matches[0] }
        New-Row ([ordered]@{ Name = "$($port.Name)"; Card = ("$($port.InterfaceDescription)" -replace '\s*#\d+$', '').Trim(); Chip = $chip
            Place = "$($place["$($port.Name)"])"; Link = ("$($port.Status)" -eq 'Up'); Speed = "$($port.LinkSpeed)"
            Mac = "$($port.MacAddress)"; Vlan = (ConvertTo-Whole $port.VlanID); Index = [int]$port.ifIndex
            Maker = "$($port.DriverProvider)"; Driver = "$($port.DriverVersion)" })
    }
}

# The names of the ports that have a link and still ask for an address by DHCP. Ports without a link do not count:
# Windows takes no setting for them.
function Get-DhcpPorts($Ports) {
    $dhcp = @(Get-NetIPInterface -AddressFamily IPv4 -Dhcp Enabled @Quiet | ForEach-Object { [int]$_.InterfaceIndex })
    return @($Ports | Where-Object { $_.Link -and $dhcp -contains $_.Index } | ForEach-Object { $_.Name })
}

# What the agent of Azure Arc on this server says about itself; nothing when there is no agent.
function Get-ArcAgent {
    $ErrorActionPreference = 'Continue'
    if (Test-Path $ArcAgent) { return (Read-Try { & $ArcAgent show -j 2>$null | Out-String | ConvertFrom-Json }) }
}

# Where this server is registered in Azure, and the state of its agent, such as Connected; nothing when it is not registered.
function Get-ArcPlace {
    $agent = Get-ArcAgent
    if (-not "$($agent.subscriptionId)") { return }
    return New-Row ([ordered]@{ State = "$($agent.status)"; Subscription = "$($agent.subscriptionId)"; Group = "$($agent.resourceGroup)"
        Region = "$($agent.location)" })
}
#endregion

#region PART 1: READ THE CURRENT CLUSTER AND WRITE THE PLAN ===========================================================
# Runs on   a node of the current cluster
# Changes   nothing in the cluster: every command here is a read. It writes the plan and the portal values.
# Steps     1. read the network, the ports, the storage, the VMs and the Azure registration of this cluster
#           2. ask for the values of the new node, and check that its name and its address are free
#           3. write the plan and the values for the Azure portal

# The network intents of the cluster. An intent says which ports carry which traffic (management, VMs, storage). Its
# name matters: the virtual switch of the VMs is called ConvergedSwitch(<name of the intent>). When the new cluster gets
# the same names, the VMs find a switch of the same name there and can move without a change.
function Read-OldIntents {
    foreach ($intent in @(Get-NetIntent | Sort-Object IntentName)) {
        $types = @()
        if ($intent.IsManagementIntentSet) { $types += 'Management' }
        if ($intent.IsComputeIntentSet) { $types += 'Compute' }
        if ($intent.IsStorageIntentSet) { $types += 'Storage' }
        New-Row ([ordered]@{ name = "$($intent.IntentName)"; types = $types
            ports = @($intent.NetAdapterNamesAsList | ForEach-Object { "$_" })
            storageVlans = @($intent.StorageVLANs | Where-Object { "$_" } | ForEach-Object { "$_" })
            managementVlan = (ConvertTo-Whole $intent.ManagementVLAN) })
    }
}

# The VLAN tag of the management network, 0 when there is none. It is noted in the intent, or on the virtual network
# card of this server, or on the port itself.
function Read-OldVlan([int]$Index, $Intents) {
    foreach ($intent in @($Intents)) { if ([int]$intent.managementVlan -gt 0) { return [int]$intent.managementVlan } }
    $port = Get-NetAdapter -InterfaceIndex $Index
    $mac = "$($port.MacAddress)" -replace '[^0-9A-Fa-f]', ''
    $card = @(Get-VMNetworkAdapter -ManagementOS @Quiet | Where-Object { "$($_.MacAddress)" -eq $mac })[0]
    if ($card -and "$($card.IsolationSetting.IsolationMode)" -eq 'Vlan') {
        $vlan = ConvertTo-Whole $card.IsolationSetting.DefaultIsolationID
        if ($vlan -gt 0) { return $vlan }
    }
    if ($card -and "$($card.VlanSetting.OperationMode)" -eq 'Access') { return (ConvertTo-Whole $card.VlanSetting.AccessVlanId) }
    return (ConvertTo-Whole $port.VlanID)
}

# The management network: it is the one with the default gateway. The addresses of the cluster itself can lie on this
# node too; they are kept apart (shared), so that they are not taken for the address of the node.
function Read-OldNetwork($Intents) {
    $route = Get-NetRoute -DestinationPrefix '0.0.0.0/0' |
        Sort-Object { [int]$_.RouteMetric + [int]$_.InterfaceMetric } | Select-Object -First 1
    $shared = @(Get-ClusterResource | Where-Object { "$($_.ResourceType)" -eq 'IP Address' } |
            ForEach-Object { "$(($_ | Get-ClusterParameter -Name Address).Value)" })
    $own = @(Get-NetIPAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4 |
            Where-Object { $shared -notcontains "$($_.IPAddress)" })[0]
    $nodes = foreach ($node in @(Get-ClusterNode | Sort-Object Name)) {
        $all = @(Get-ClusterNetworkInterface -Node "$($node.Name)" @Quiet | ForEach-Object { "$($_.Address)" } |
                Where-Object { Test-IpText $_ })
        $here = @($all | Where-Object { Test-SameNetwork $_ "$($own.IPAddress)" $own.PrefixLength })[0]
        New-Row ([ordered]@{ name = "$($node.Name)"; state = "$($node.State)"; address = "$here" })
    }
    $dns = @((Get-DnsClientServerAddress -InterfaceIndex $route.InterfaceIndex -AddressFamily IPv4).ServerAddresses |
            ForEach-Object { "$_" })
    return New-Row ([ordered]@{ address = "$($own.IPAddress)"; prefix = [int]$own.PrefixLength; gateway = "$($route.NextHop)"; dns = $dns
        vlan = (Read-OldVlan $route.InterfaceIndex $Intents); shared = $shared; nodes = @($nodes) })
}

# The ports of this node: where each card sits, what it carries, its jumbo frames and its RDMA.
function Read-OldPorts($Intents) {
    foreach ($port in @(Get-PortList)) {
        $mine = @($Intents | Where-Object { @($_.ports) -contains $port.Name })
        $jumbo = "$(@(Get-NetAdapterAdvancedProperty -Name $port.Name -RegistryKeyword '*JumboPacket' @Quiet)[0].RegistryValue)"
        $rdma = [bool](Get-NetAdapterRdma -Name $port.Name @Quiet).Enabled
        $code = "$(@(Get-NetAdapterAdvancedProperty -Name $port.Name -RegistryKeyword '*NetworkDirectTechnology' @Quiet)[0].RegistryValue)"
        $rdmaKind = "$(@{ '1' = 'iWARP'; '3' = 'RoCE'; '4' = 'RoCEv2' }[$code])"
        New-Row ([ordered]@{ name = $port.Name; card = $port.Card; chip = $port.Chip; place = $port.Place; mac = $port.Mac
            link = $port.Link; speed = $port.Speed
            maker = $port.Maker; driver = $port.Driver; jumbo = $jumbo; rdma = $rdma; rdmaKind = $rdmaKind
            roles = @($mine | ForEach-Object { $_.types } | Where-Object { $_ }) })
    }
}

# The volumes and the drives. Part 4 looks at this before it erases a drive:
#   bad    a volume is not online: the cluster may still need the drives of the new node, so they are not erased
#   weak   a volume has lost a copy of its data: this is normal when a node was taken out, but it must be known
function Read-OldStorage {
    $volumes = foreach ($volume in @(Get-ClusterSharedVolume | Sort-Object Name)) {
        $room = @($volume.SharedVolumeInfo)[0].Partition
        New-Row ([ordered]@{ name = "$($volume.Name)"; state = "$($volume.State)"
            sizeGB = [long]($room.Size / 1GB); usedGB = [long]($room.UsedSpace / 1GB) })
    }
    $disks = @(Get-VirtualDisk)
    $bad = @($volumes | Where-Object { $_.state -ne 'Online' } | ForEach-Object { "the volume $($_.name) is $($_.state)" })
    $bad += @($disks | Where-Object { "$($_.HealthStatus)" -eq 'Unhealthy' } |
            ForEach-Object { "the virtual disk $($_.FriendlyName) is unhealthy" })
    if (@($volumes).Count -eq 0) { $bad += 'no volume of the cluster could be read' }
    $weak = @($disks | Where-Object { "$($_.HealthStatus)" -eq 'Warning' } | ForEach-Object { "$($_.FriendlyName)" })
    $pooled = @(Get-StoragePool -IsPrimordial $false | Get-PhysicalDisk | ForEach-Object { "$($_.UniqueId)" })
    # Windows lists this server twice as a storage node: once for itself and once in the cluster. Both are asked.
    $me = @(Get-StorageNode | Where-Object { ("$($_.Name)" -split '\.')[0] -eq $env:COMPUTERNAME })
    $own = @($me | ForEach-Object { Get-PhysicalDisk -StorageNode $_ -PhysicallyConnected @Quiet } |
            Where-Object { $pooled -contains "$($_.UniqueId)" } | Sort-Object UniqueId -Unique)
    $store = @($own | Where-Object { "$($_.Usage)" -ne 'Journal' })   # a drive that serves as cache holds no data of its own
    $drives = @($own | Group-Object { "$($_.MediaType) $([long]($_.Size / 1GB)) GB" } | ForEach-Object { "$($_.Count) x $($_.Name)" })
    return New-Row ([ordered]@{ volumes = @($volumes); bad = $bad; weak = $weak; drives = $drives
        media = @($own | ForEach-Object { "$($_.MediaType)" } | Sort-Object -Unique)
        rawGB = [long](($store | Measure-Object -Property Size -Sum).Sum / 1GB) })
}

# What the VMs will need on the new cluster: memory, virtual switches and VLANs. The names of the VMs are not kept.
function Read-OldVms($Nodes) {
    $count = 0; $memory = [double]0; $vlans = @(); $switches = @(); $unread = @()
    foreach ($node in @($Nodes | Where-Object { $_.state -eq 'Up' })) {
        Write-Say "Reading the VMs of $($node.name) ..."
        try { if ($node.name -eq $env:COMPUTERNAME) { $vms = @(Get-VM) } else { $vms = @(Get-VM -ComputerName $node.name) } }
        catch { $unread += $node.name; continue }
        foreach ($vm in $vms) {
            $count++
            if ($vm.MemoryAssigned -gt $vm.MemoryStartup) { $memory += $vm.MemoryAssigned } else { $memory += $vm.MemoryStartup }
            foreach ($card in @($vm.NetworkAdapters)) {
                if ("$($card.SwitchName)") { $switches += "$($card.SwitchName)" }
                if ("$($card.VlanSetting.OperationMode)" -eq 'Access') { $vlans += (ConvertTo-Whole $card.VlanSetting.AccessVlanId) }
                if ("$($card.IsolationSetting.IsolationMode)" -eq 'Vlan') {
                    $vlans += (ConvertTo-Whole $card.IsolationSetting.DefaultIsolationID)
                }
            }
        }
    }
    return New-Row ([ordered]@{ count = $count; memoryGB = [long]($memory / 1GB); switches = @($switches | Sort-Object -Unique)
        vlans = @($vlans | Where-Object { $_ -gt 0 } | Sort-Object -Unique); unread = $unread })
}

# Where this cluster is registered in Azure, and the proxy through which this node reaches Azure (empty = none).
function Read-OldAzure {
    $ErrorActionPreference = 'Continue'
    $agent = Get-ArcAgent
    $proxy = "$((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' @Quiet).HTTPS_PROXY)"
    if (-not $proxy -and (Test-Path $ArcAgent)) { $proxy = "$(Read-Try { & $ArcAgent config get proxy.url 2>$null })".Trim() }
    if ($proxy -notmatch '^https?://') { $proxy = '' }
    return New-Row ([ordered]@{ tenant = "$($agent.tenantId)"; subscription = "$($agent.subscriptionId)"; group = "$($agent.resourceGroup)"
        region = "$($agent.location)"; proxy = $proxy })
}

# Is there a computer account of this name in the domain? yes, no, or unknown when the domain could not be asked.
function Get-DomainAccount([string]$Name) {
    try {
        $found = ([adsisearcher]"(&(objectCategory=computer)(sAMAccountName=$Name`$))").FindOne()
        if ($null -ne $found) { return 'yes' } else { return 'no' }
    }
    catch { return 'unknown' }
}

# The next free name in the row of the nodes: NODE05 after NODE01 to NODE04. Nothing when the names form no row.
function Get-NameProposal([string[]]$Names) {
    $rows = foreach ($name in $Names) {
        if ($name -match '^(.*?)(\d+)(\D*)$') { New-Row ([ordered]@{ a = $Matches[1]; n = $Matches[2]; z = $Matches[3] }) }
    }
    $rows = @($rows)
    if ($rows.Count -ne $Names.Count -or @($rows | Group-Object { "$($_.a)|$($_.z)" }).Count -ne 1) { return '' }
    $last = [long](@($rows | ForEach-Object { [long]$_.n } | Measure-Object -Maximum).Maximum)
    foreach ($step in 1..20) {
        $name = $rows[0].a + ("$($last + $step)").PadLeft($rows[0].n.Length, '0') + $rows[0].z
        if ($name.Length -le 15 -and (Get-DomainAccount $name) -ne 'yes') { return $name }
    }
    return ''
}

# Asks for a computer name until it is one that Azure Local takes and that is free. With -Open, Enter leaves it open.
function Read-NewName([string]$Question, [string]$Proposal, [string[]]$Known, [switch]$Open) {
    while ($true) {
        $name = Read-Text $Question $Proposal
        if (-not $name -and $Open) { return '' }
        if ($name -notmatch '^[A-Za-z0-9]([A-Za-z0-9-]{0,13}[A-Za-z0-9])?$' -or $name -match '^\d+$') {
            Write-Note 'A name has 1 to 15 characters: letters, digits and the hyphen. No underscore, and not digits alone.'
            continue
        }
        if ($Known -contains $name) { Write-Note "$name is in use in the current cluster. Please take another name."; continue }
        $there = Get-DomainAccount $name
        if ($there -eq 'no') { return $name }
        if ($there -eq 'unknown') {
            Write-Note "The domain could not be asked. Please make sure yourself that $name is free."
            return $name
        }
        Write-Note "The domain already has a computer account $name. The deployment joins the node to the domain and fails on it."
        if (Confirm-Change "Take $name anyway, and delete that account before the deployment?") { return $name }
    }
}

# Asks for the first of $Count free addresses in a row, until all of them are in the management network and free.
function Read-NewAddress([string]$Question, [string]$Proposal, $Network, [string[]]$Taken, [int]$Count = 1, [switch]$Open) {
    while ($true) {
        $first = Read-Text $Question $Proposal
        if (-not $first -and $Open) { return '' }
        if (-not (Test-IpText $first)) { Write-Note 'Please type an address such as 10.0.0.15.'; continue }
        $all = @(0..($Count - 1) | ForEach-Object { ConvertFrom-IpNumber ((ConvertTo-IpNumber $first) + $_) })
        $out = @($all | Where-Object { -not (Test-SameNetwork $_ $Network.address $Network.prefix) })
        if ($out.Count -gt 0) {
            Write-Note "$($out -join ', ') is not in the management network of $($Network.address)/$($Network.prefix)."
            continue
        }
        $held = @($all | Where-Object { $Taken -contains $_ })
        if ($held.Count -gt 0) {
            Write-Note "$($held -join ', ') belongs to the current cluster, the gateway, a DNS server or the new node."
            continue
        }
        Write-Say "Looking whether $first $(if ($Count -gt 1) { "to $($all[-1]) are" } else { 'is' }) free ..."
        $used = @($all | Where-Object { Test-AddressUsed $_ })
        if ($used.Count -eq 0) { return $first }
        Write-Note "A computer answers at $($used -join ', ')."
        if ($Count -eq 1 -and (Confirm-Change 'Is that the new node itself?')) { return $first }
    }
}

# Asks for a value until it has the right form.
function Read-Value([string]$Question, [string]$Proposal, [string]$Pattern) {
    while ($true) {
        $value = Read-Text $Question $Proposal
        if ($value -match $Pattern) { return $value }
        Write-Note 'This does not look right. Please type it again.'
    }
}

# All questions about the new node. $Before holds the answers of an earlier run. All of them are proposed again: whoever runs
# part 1 a second time and only presses Enter gets the same plan. One word more is needed when the new node already answers at
# its address: yes, it is the new node.
function Read-NewAnswers($Network, [string]$Cluster, $Azure, $Before) {
    $earlier = { param($name, $else) if ($Before) { "$($Before.$name)" } else { "$else" } }
    Write-Head 'The new node. Enter takes the value in [ ].'
    if ($Before) { Write-Say 'There is a plan already. The values in [ ] are the answers that you gave then.' }
    Write-Note ('Take no address from the range that was reserved for the current cluster when it was deployed. ' +
        'Some of those addresses do not answer, so they only look free.')
    $names = @($Network.nodes | ForEach-Object { $_.name }) + $Cluster
    $taken = @(@($Network.nodes | ForEach-Object { $_.address }) + @($Network.shared) + $Network.gateway + @($Network.dns) |
            Where-Object { $_ })
    $idea = "$($Before.name)"
    if (-not $idea) { $idea = Get-NameProposal @($Network.nodes | ForEach-Object { $_.name }) }
    $name = Read-NewName 'Computer name of the new node' $idea $names
    $address = Read-NewAddress 'Fixed address of the new node' "$($Before.address)" $Network $taken
    do { $vlan = Read-Text 'VLAN tag of the management network (0 = none)' (& $earlier 'vlan' $Network.vlan) }
    until ($vlan -match '^\d{1,4}$' -and [int]$vlan -le 4094)
    $new = Read-NewName 'Name of the new cluster (Enter = decide later)' "$($Before.cluster)" ($names + $name) -Open
    $ask = 'First of 6 free addresses in a row for the new cluster (Enter = decide later)'
    $start = Read-NewAddress $ask "$($Before.rangeStart)" $Network ($taken + $address) 6 -Open
    $end = ''
    if ($start) { $end = ConvertFrom-IpNumber ((ConvertTo-IpNumber $start) + 5) }
    $id = '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
    $tenant = Read-Value 'Azure tenant ID' (& $earlier 'tenant' $Azure.tenant) $id
    $subscription = Read-Value 'Azure subscription ID' (& $earlier 'subscription' $Azure.subscription) $id
    $region = (Read-Value 'Azure region' (& $earlier 'region' $Azure.region) '^[A-Za-z0-9 ]{4,30}$').ToLower() -replace '\s', ''
    $group = "$($Before.group)"
    if (-not $group) { $group = "rg-$(if ($new) { $new } else { $name })".ToLower() }
    $current = "$($Azure.group)"
    if (-not $current) { $current = 'a group that could not be read' }
    $group = Read-Value "Resource group for the NEW cluster (the current cluster is in $current)" $group '^[\w().-]{0,89}[\w()-]$'
    $shown = & $earlier 'proxy' $Azure.proxy
    if (-not $shown) { $shown = 'none' }
    $proxy = Read-Value 'Proxy to the internet, such as http://proxy:8080, or none' $shown '^(none|https?://\S+)$'
    if ($proxy -eq 'none') { $proxy = '' }
    if ($proxy -and -not $new) {
        Write-Note ('With a proxy, part 6 needs the name of the new cluster. When you have decided it, run part 1 again and ' +
            'copy the plan to the new node.')
    }
    return New-Row ([ordered]@{ name = $name; address = $address; vlan = [int]$vlan; cluster = $new; rangeStart = $start; rangeEnd = $end
        tenant = $tenant; subscription = $subscription; region = $region; group = $group; proxy = $proxy })
}

# The values for the Azure portal, in the order of the pages there.
function Write-PortalValues($Plan) {
    $new = $Plan.new; $net = $Plan.network; $open = '(still to be decided)'
    $cluster = $new.cluster; $start = $new.rangeStart; $end = $new.rangeEnd
    if (-not $cluster) { $cluster = $open }
    if (-not $start) { $start = $open; $end = $open }
    $lines = @("VALUES FOR THE AZURE PORTAL (Azure Local: deploy a cluster), written $($Plan.written)"
        ''
        'PAGE BASICS'
        "  Subscription          $($new.subscription)"
        "  Resource group        $($new.group)"
        "  Instance name         $cluster"
        "  Region                $($new.region)"
        '  Cluster options       Standard, with Storage Spaces Direct'
        "  Machine               $($new.name)"
        ''
        'PAGE CONFIGURATION'
        "  Domain                $($Plan.old.domain)"
        '  OU and account        an OU of its own and a deployment account, made before with New-HciAdObjectsPreCreation'
        ''
        'PAGE NETWORKING'
        '  Take the same groups of traffic and the same intent names as in the current cluster. The virtual switch of'
        '  the VMs then has the same name, and the VMs can move without a change.')
    foreach ($intent in @($Plan.intents)) {
        $ports = @($Plan.ports | Where-Object { @($intent.ports) -contains $_.name })
        $rdma = @($ports | ForEach-Object { if ($_.rdma) { "on $($_.rdmaKind)".Trim() } else { 'off' } } | Sort-Object -Unique) -join ', '
        $jumbo = @($ports | ForEach-Object { $_.jumbo } | Where-Object { $_ } | Sort-Object -Unique) -join ', '
        $lines += "  Intent                $($intent.name): $(@($intent.types) -join ' + ') on $(@($intent.ports) -join ', ')"
        $vlans = ''
        if (@($intent.storageVlans).Count -gt 0) { $vlans = ", storage VLANs $(@($intent.storageVlans) -join ', ')" }
        $lines += "                        jumbo frames $jumbo, RDMA $rdma$vlans"
    }
    $lines += @('  IP allocation         Manual'
        "  Starting IP           $start"
        "  Ending IP             $end"
        "  Subnet mask           $(ConvertTo-Mask $net.prefix)"
        "  Default gateway       $($net.gateway)"
        "  DNS servers           $(@($net.dns) -join ', ')"
        ''
        'THE NEW NODE'
        "  Name and address      $($new.name), $($new.address)/$($net.prefix), VLAN $($new.vlan)"
        ''
        'FOR MOVING THE VMS LATER'
        "  Virtual switches      $(@($Plan.vms.switches) -join ', ')"
        "  VLANs of the VMs      $(@($Plan.vms.vlans) -join ', ')   (the switch ports of the new node must carry them)"
        "  VMs now               $($Plan.vms.count), with $($Plan.vms.memoryGB) GB of memory together"
        "  Data in the volumes   $((@($Plan.storage.volumes) | Measure-Object -Property usedGB -Sum).Sum) GB"
        "  A current node has    $($Plan.old.memoryGB) GB of memory and $(@($Plan.storage.drives) -join ', ')"
        "  Room in the new one   about $([long]($Plan.storage.rawGB / 2)) GB when it is built the same (each piece of data is kept twice)")
    Set-Content -LiteralPath $PortalFile -Value $lines -Encoding UTF8
}

# What was read, on the screen, with the points that need a decision.
function Show-OldCluster($Plan) {
    $net = $Plan.network
    Write-Head "Cluster $($Plan.old.cluster), Azure Local $($Plan.old.build), $($Plan.old.model)"
    Write-Rows @($net.nodes | Select-Object @{ n = 'Node'; e = { $_.name } }, @{ n = 'State'; e = { $_.state } },
        @{ n = 'Address'; e = { $_.address } })
    Write-Rows @($Plan.ports | Select-Object @{ n = 'Port'; e = { $_.name } }, @{ n = 'Carries'; e = { @($_.roles) -join ', ' } },
        @{ n = 'Link'; e = { if ($_.link) { $_.speed } else { 'no link' } } }, @{ n = 'Card'; e = { $_.card } })
    Write-Say "Network       $($net.address)/$($net.prefix), gateway $($net.gateway), DNS $(@($net.dns) -join ', '), VLAN $($net.vlan)"
    Write-Say "Virtual switch of the VMs  $(@($Plan.vms.switches) -join ', ')"
    Write-Say "VMs           $($Plan.vms.count) with $($Plan.vms.memoryGB) GB of memory; this node has $($Plan.old.memoryGB) GB"
    Write-Say "Data drives   $(@($Plan.storage.drives) -join ', ') in this node"
    foreach ($node in @($net.nodes | Where-Object { $_.state -ne 'Up' })) { Write-Note "$($node.name) is $($node.state) in this cluster." }
    foreach ($node in @($Plan.vms.unread)) { Write-Note "The VMs of $node could not be read." }
    foreach ($why in @($Plan.storage.bad)) { Write-Note "$why. Part 4 erases no drive until this is repaired and part 1 has run again." }
    if (@($Plan.storage.weak).Count -gt 0) {
        Write-Note ("One copy of the data is missing in: $(@($Plan.storage.weak) -join ', '). This is normal after a node was " +
            'taken out. Make a backup of the VMs before part 4.')
    }
    if (@($Plan.storage.media) -contains 'HDD') {
        Write-Note ('This node has hard disks. A cluster of one node takes no hard disks, only SSD or NVMe drives. ' +
            'Please tell us if the new node has hard disks too.')
    }
}

# What the administrator does next, with the real values, for the console of the new node.
function Show-NextStep($Plan) {
    $net = $Plan.network; $new = $Plan.new
    Write-Head 'NEXT: at the console of the NEW node, in PowerShell (SConfig: number 15), one line after the other'
    Write-Say 'Only when the new node has no network yet. The first line shows the names of its ports:'
    Write-Say '    Get-NetAdapter -Physical'
    if ([int]$new.vlan -gt 0) { Write-Say "    Set-NetAdapter -Name '<its management port>' -VlanID $($new.vlan) -Confirm:`$false" }
    $values = "-IPAddress $($new.address) -PrefixLength $($net.prefix) -DefaultGateway $($net.gateway)"
    Write-Say "    New-NetIPAddress -InterfaceAlias '<its management port>' $values"
    Write-Say 'Then get the folder with the plan from this server, and start part 2:'
    Write-Say "    net use '\\$($net.address)\c`$' * /user:$($Plan.old.domain)\<your administrator>"
    Write-Say "    robocopy '\\$($net.address)\c`$\$(($Folder -split '\\', 2)[1])' $Folder"
    Write-Say "    powershell -ExecutionPolicy Bypass -File $Folder\AzLocal-NextNode.ps1 -Part 2"
}

function Invoke-Part1 {
    if ("$((Get-Service -Name ClusSvc @Quiet).Status)" -ne 'Running') {
        throw 'this server is no node of a running cluster. Part 1 runs on a node of the current cluster'
    }
    $before = $null
    if (Test-Path $PlanFile) {
        $earlier = Read-Try { Get-Content -LiteralPath $PlanFile -Raw | ConvertFrom-Json }
        if (-not (Test-Rebuild $earlier)) { $before = $earlier.new }   # the answers of a rebuild do not fit a new cluster
    }
    $windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $system = Get-CimInstance Win32_ComputerSystem
    Write-Say 'Reading the cluster ...'
    $intents = @(Read-Try { Read-OldIntents } @())
    if ($intents.Count -eq 0) { Write-Note 'No network intent could be read. What each port carries is not in the plan then.' }
    $network = Read-OldNetwork $intents
    $plan = New-Row ([ordered]@{ about = 'The plan for the new node. AzLocal-NextNode.ps1, part 1, wrote it. It holds no password.'
        written = Get-Stamp
        old = New-Row ([ordered]@{ cluster = "$((Get-Cluster).Name)"; node = $env:COMPUTERNAME; domain = "$($system.Domain)"
            model = "$($system.Model)"
            serial = "$((Get-CimInstance Win32_BIOS).SerialNumber)".Trim(); memoryGB = [long]($system.TotalPhysicalMemory / 1GB)
            build = "$($windows.DisplayVersion) ($($windows.CurrentBuildNumber).$($windows.UBR))" })
        network = $network; intents = $intents; ports = @(Read-OldPorts $intents); storage = (Read-OldStorage)
        vms = (Read-OldVms $network.nodes)
        time = $null; new = $null })
    # The new node is in no domain yet, so it needs a time server: the DNS servers of a domain usually are one.
    $clocks = @(@($network.dns) | Where-Object { $null -ne (Get-ClockOffset $_) })
    if ($clocks.Count -eq 0) {
        $clocks = @($network.dns)
        Write-Note 'No DNS server answers as a time server. Part 5 checks the clock of the new node.'
    }
    $plan.time = New-Row ([ordered]@{ zone = "$((Get-TimeZone).Id)"; servers = $clocks })
    Show-OldCluster $plan
    $rebuild = Confirm-Rebuild
    if ($rebuild) { Read-RebuildPlan $plan (Read-OldAzure) }
    else { $plan.new = Read-NewAnswers $network $plan.old.cluster (Read-OldAzure) $before }
    Set-Content -LiteralPath $PlanFile -Value (ConvertTo-Json -InputObject $plan -Depth 8) -Encoding UTF8
    if (-not $rebuild) { Write-PortalValues $plan }
    Write-Head 'Part 1 is done. Nothing was changed in the cluster.'
    Write-Ok "The plan                     $PlanFile"
    if ($rebuild) { Show-RebuildNext $plan } else { Write-Ok "The values for the portal    $PortalFile" }
    Show-NextStep $plan
}
#endregion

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

#region REBUILD: THE PLAN FOR A NODE THAT GOES BACK INTO THE CURRENT CLUSTER ===========================================
# Runs on   a node of the current cluster, inside part 1, when the folder holds NextNode-Saved.json
# Changes   nothing. The current cluster gets no update and no restart
# Steps     1. ask whether the saved node is meant, and whether the cluster can take a node as it is now
#           2. read the solution version of the cluster. Part 6 passes it to Microsoft's command: every image needs one update
#              at the registration, and without a version that update goes to a newer one than the cluster has
#           3. take the saved settings into the plan, and show which image to install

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

# Which of the two ways is meant? A saved node decides it only together with a yes, because the file can be left from another time.
# And without a file, a server for the current cluster must not get the plan of a new one.
function Confirm-Rebuild {
    if (-not (Test-Path $SavedFile)) {
        if (Confirm-Change 'Will the new node be the first one of a NEW cluster?') { return $false }
        throw ('a server that goes into the CURRENT cluster needs its saved settings here. Start this script with -Save on that server, ' +
            "copy its folder $Folder to this one, and run part 1 again. Nothing was changed")
    }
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
function Read-ClusterTarget($Update) {
    $version = "$($Update.CurrentVersion)"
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

# The states of its updates in which a cluster takes a node. In any other state an update is at work, or it has stopped half way.
function Assert-UpdateState([string]$State) {
    if ($State -in 'AppliedSuccessfully', 'UpdateAvailable') { Write-Ok "Updates of the cluster: $State"; return }
    $ask = 'Has your support said that a node can be added in this state?'
    if ($State) { Write-Note "The cluster says about its updates: $State. An update that is at work or has failed can stop Add-Server." }
    else {
        Write-Note 'The state of the updates could not be read. The Azure portal shows it on the page of the cluster, under Updates.'
        $ask = 'Does the portal show no update that is running or has failed?'
    }
    if (Confirm-Change $ask) { return }
    throw 'solve this first, and do not install the node again now. Nothing was changed'
}

# Can the cluster take a node without a change to its own nodes? What speaks against it is said now, before the node is erased.
function Assert-ClusterReady($Plan, $Update, [string]$Image) {
    Write-Head 'Can the current cluster take a node as it is? It gets no update and no restart'
    Assert-UpdateState "$($Update.State)"
    $sbe = "$($Update.CurrentSbeVersion)"
    if ($Image -and $sbe -notmatch '^5\.0\.2606\.') {
        if (-not $sbe) { $sbe = 'that could not be read' }
        Write-Note ("The cluster has the SBE $sbe. Dell names its image for clusters with the SBE 5.0.2606. " +
            'Please ask us before you install it.')
    }
    # Ports that carry storage alone can be connected directly from node to node. Then there is no place for one more node.
    $alone = @($Plan.intents | Where-Object { @($_.types) -contains 'Storage' -and @($_.types) -notcontains 'Management' })
    if ($alone.Count -eq 0 -or @($Plan.network.nodes).Count -lt 2) { return }
    if (Confirm-Change 'Are the storage ports of the current nodes connected to a switch, and not directly to each other?') { return }
    throw ('a node can only be added when the storage ports go through a switch. To change that, the current nodes must be touched, so it ' +
        'needs a plan of its own. Do not install the node again now. Nothing was changed')
}

# Do the saved name and the saved address still fit the cluster? And does the domain know the name from before?
function Assert-SavedFits($Network, $Saved) {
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
}

# The new node keeps its name, its address and its port names. Only the place in Azure is asked: Enter takes that of the cluster.
function Read-RebuildAnswers([string]$Cluster, $Azure, $Saved) {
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
    $update = Read-Try { Get-SolutionUpdateEnvironment }
    $target = Read-ClusterTarget $update
    Assert-SavedFits $Plan.network $saved
    Assert-ClusterReady $Plan $update (Get-DellImage $saved.model $target.solution)
    $Plan.new = Read-RebuildAnswers $Plan.old.cluster $Azure $saved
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
    Write-Say 'The current cluster stays as it is: no update, no restart. Nobody starts an update on it until this node is added.'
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
    $vlans = @($Plan.intents | ForEach-Object { $_.storageVlans } | Where-Object { $_ } | Sort-Object -Unique)
    if ($vlans.Count -gt 0) {
        Write-Say "   The switch ports of its storage ports must carry the VLANs $($vlans -join ', '), as for the current nodes."
    }
    Write-Note 'Part 4 takes no plan that is older than a day. If the installation takes longer, run part 1 again and copy the folder again.'
}
#endregion

#region PART 2: LOOK AT THE NEW NODE ===================================================================================
# Runs on   the new node
# Changes   nothing
# Steps     1. is this server one that may be prepared? If not, the script stops here (parts 3 to 6 ask the same)
#           2. which port of this server belongs to which port of the current node
#           3. what differs from the plan (part 3 sets it) and what is on the data drives (part 4 wipes them)

# Reads the plan, and stops when this server must not be prepared. Parts 2 to 6 begin with it. It protects the current
# cluster: a server that is a node, a member of a domain, or that holds VMs is refused, so it can never be wiped.
function Read-Plan {
    if (-not (Test-Path $PlanFile)) {
        throw "there is no plan in $Folder. Run part 1 on a node of the current cluster and copy the folder to this server"
    }
    $plan = Get-Content -LiteralPath $PlanFile -Raw | ConvertFrom-Json
    $windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $system = Get-CimInstance Win32_ComputerSystem
    $why = @()
    if ("$($windows.ProductName)" -notmatch 'Azure Stack HCI|Azure Local') {
        $why += "its system is $($windows.ProductName) and not Azure Local"
    }
    if ([int]$windows.CurrentBuildNumber -lt 26100) {
        $why += "its build is $($windows.CurrentBuildNumber), and a new cluster needs 26100 or newer"
    }
    if ($system.PartOfDomain) { $why += "it is a member of the domain $($system.Domain). Take it out first: the deployment joins it" }
    if (Test-Path "$env:windir\Cluster\CLUSDB") { $why += 'it holds the database of a cluster' }
    if ("$((Get-Service -Name ClusSvc @Quiet).Status)" -eq 'Running') { $why += 'its cluster service is running' }
    $vms = @(Read-Try { Get-VM } @())
    if ($vms.Count -gt 0) { $why += "it holds $($vms.Count) VM(s)" }
    $serial = "$((Get-CimInstance Win32_BIOS).SerialNumber)".Trim()
    if ($serial -eq "$($plan.old.serial)") { $why += 'it is the server on which part 1 was run' }
    if ((Test-Rebuild $plan) -and $serial -ne "$($plan.saved.serial)") {
        $why += "its service tag is $serial, and the settings were saved on $($plan.saved.serial)"
    }
    if ($why.Count -gt 0) {
        throw "this server is not the new node, or it is not ready to be prepared: $($why -join '; '). Nothing was changed"
    }
    return $plan
}

# Parts 4 and 6 cannot be undone. They run only on the server that part 3 has given its name and its address.
function Assert-Prepared($Plan) {
    $address = @(Get-NetIPAddress -IPAddress $Plan.new.address @Quiet).Count
    if ($env:COMPUTERNAME -eq $Plan.new.name -and $address -gt 0) { return }
    throw "this server is $env:COMPUTERNAME and not yet $($Plan.new.name) with the address $($Plan.new.address). Run part 3 first"
}

# The ports that can be matched: those of which the chip is known. A port that is switched off tells no place. Beside ports of
# the same chip that tell theirs, it would push them out of their order, so it is left out.
function Select-KnownPorts($Ports) {
    $told = @($Ports | Where-Object { "$($_.place)" -match '\d' } | ForEach-Object { "$($_.chip)" })
    return @($Ports | Where-Object { "$($_.chip)" -and ("$($_.place)" -match '\d' -or $told -notcontains "$($_.chip)") })
}

# Which port of this server belongs to which port of the current node: the one with the same chip in the same place. When the
# places are numbered in another way here, or a card does not tell its place, the ports are matched in their order (chip,
# place, hardware address); By says which of the two it was. When the cards differ, there is no match at all, and the
# ports of this server keep their names.
function Get-PortMap($Plan, $Ports) {
    $old = @(Select-KnownPorts $Plan.ports); $new = @(Select-KnownPorts $Ports)
    if ($old.Count -eq 0 -or $new.Count -eq 0) { return @() }
    $map = foreach ($port in $old) {
        $same = @($new | Where-Object { $_.Chip -eq $port.chip -and $_.Place -match '\d' -and $_.Place -eq $port.place })[0]
        if ($same) { New-Row ([ordered]@{ Planned = "$($port.name)"; Roles = @($port.roles); Port = $same; By = 'place' }) }
    }
    # each port of the new node belongs to one planned name only
    $found = @($map | Where-Object { $_ } | ForEach-Object { $_.Port.Index } | Sort-Object -Unique).Count
    if ($found -eq $old.Count) { return @($map) }
    $order = {
        $one = $_
        $place = ("$($one.place)" -split ':' | ForEach-Object { ([string](ConvertTo-Whole $_)).PadLeft(6, '0') }) -join ':'
        "$($one.chip) $place $($one.mac)"
    }
    $old = @($old | Sort-Object $order); $new = @($new | Sort-Object $order)
    if ((@($old | ForEach-Object { $_.chip }) -join ',') -ne (@($new | ForEach-Object { $_.Chip }) -join ',')) { return @() }
    return @(foreach ($i in 0..($old.Count - 1)) {
            New-Row ([ordered]@{ Planned = "$($old[$i].name)"; Roles = @($old[$i].roles); Port = $new[$i]; By = 'order' })
        })
}

# The port that should get the address of the node: the one that has it already; else a management port with a link,
# first the one through which this server reaches its gateway now; else the first port with a link.
function Get-MainPort($Plan, $Ports, $Map) {
    $holder = @(Get-NetIPAddress -IPAddress $Plan.new.address @Quiet)[0]
    if ($holder) { $has = @($Ports | Where-Object { $_.Index -eq $holder.InterfaceIndex })[0]; if ($has) { return $has } }
    $may = @($Map | Where-Object { @($_.Roles) -contains 'Management' -and $_.Port.Link } | ForEach-Object { $_.Port })
    if ($may.Count -eq 0) { $may = @($Ports | Where-Object { $_.Link }) }
    $route = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' @Quiet | ForEach-Object { $_.InterfaceIndex })
    $first = @($may | Where-Object { $route -contains $_.Index })[0]
    if ($first) { return $first }
    return $may[0]
}

# The VLAN tag that a port should have: the one of the management network on the port of the address and on every other
# management port, and none on all the others.
function Get-PlannedVlan($Plan, $Map, $Main, $Port) {
    $tagged = @($Map | Where-Object { @($_.Roles) -contains 'Management' } | ForEach-Object { $_.Port.Index }) + $Main.Index
    if ($tagged -contains $Port.Index) { return [int]$Plan.new.vlan }
    return 0
}

# Everything that is not yet as planned: what it is, how it is now, how it is planned. Part 3 sets exactly these.
# Group says which step of part 3 sets it.
function Get-Gaps($Plan, $Ports, $Map, $Main) {
    $new = $Plan.new; $net = $Plan.network
    $row = { param($group, $what, $now, $then)
        if ("$now" -ne "$then") { New-Row ([ordered]@{ Group = $group; Setting = $what; Now = "$now"; Planned = "$then" }) }
    }
    & $row 'name' 'Computer name' $env:COMPUTERNAME $new.name
    foreach ($m in @($Map)) { & $row 'ports' "Name of port $($m.Port.Mac)" $m.Port.Name $m.Planned }
    foreach ($port in @($Ports)) { & $row 'network' "VLAN of $($port.Name)" $port.Vlan (Get-PlannedVlan $Plan $Map $Main $port) }
    $ips = @(Get-NetIPAddress -InterfaceIndex $Main.Index -AddressFamily IPv4 @Quiet |
            ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength) $("$($_.PrefixOrigin)".ToLower())" })
    & $row 'network' "Address of $($Main.Name)" ($ips -join ', ') "$($new.address)/$($net.prefix) manual"
    $hops = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' @Quiet | ForEach-Object { "$($_.NextHop)" })
    & $row 'network' 'Gateway' ($hops -join ', ') $net.gateway
    $dns = @((Get-DnsClientServerAddress -InterfaceIndex $Main.Index -AddressFamily IPv4 @Quiet).ServerAddresses)
    & $row 'network' 'DNS servers' ($dns -join ', ') (@($net.dns) -join ', ')
    & $row 'network' 'Ports with DHCP' (@(Get-DhcpPorts $Ports) -join ', ') ''
    & $row 'time' 'Time zone' (Get-TimeZone).Id $Plan.time.zone
    $time = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters' @Quiet
    & $row 'time' 'Time servers' "$($time.Type) $($time.NtpServer)" "NTP $(@($Plan.time.servers | ForEach-Object { "$_,0x8" }) -join ' ')"
    $lock = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' @Quiet).NoAutoUpdate
    & $row 'updates' 'Updates install by themselves' $(if ($lock -eq 1) { 'no' } else { 'yes' }) 'no'
}

# The ports of this server, each with the port of the current node that it belongs to.
function Show-Ports($Plan, $Ports, $Map) {
    $number = 0
    Write-Rows @($Ports | ForEach-Object {
            $number++; $port = $_
            $m = @($Map | Where-Object { $_.Port.Index -eq $port.Index })[0]
            New-Row ([ordered]@{ No = $number; 'Port now' = $port.Name; 'Planned name' = "$($m.Planned)"; Carries = (@($m.Roles) -join ', ')
                Link = $(if ($port.Link) { $port.Speed } else { 'no link' }); Hardware = $port.Mac; Card = $port.Card })
        })
    $lost = @($Plan.ports | ForEach-Object { "$($_.name)" } | Where-Object { @($Map | ForEach-Object { $_.Planned }) -notcontains $_ })
    if (@($Map).Count -eq 0) {
        Write-Note 'The network cards of this server are not the same as in the current node. The ports keep their names.'
    }
    elseif ($lost.Count -gt 0) {
        Write-Note "No port of this server was found for $($lost -join ', '). The ports without a planned name keep their names."
    }
    if (@($Map | Where-Object { $_.By -eq 'order' }).Count -gt 0) {
        Write-Note ('The cards sit in other places here, so the ports were matched in their order. ' +
            'Please compare this table with the cables.')
    }
}

function Invoke-Part2 {
    $plan = Read-Plan
    $windows = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $system = Get-CimInstance Win32_ComputerSystem
    Write-Head "This server (the plan was written at $($plan.written))"
    Write-Say "Name now        $env:COMPUTERNAME, planned $($plan.new.name)"
    $serial = "$((Get-CimInstance Win32_BIOS).SerialNumber)".Trim()
    Write-Say "Service tag     $serial   (the serial number of the server; part 4 asks for it)"
    Write-Say "Model           $($system.Model), $([long]($system.TotalPhysicalMemory / 1GB)) GB of memory"
    Write-Say "System          Azure Local $($windows.DisplayVersion) ($($windows.CurrentBuildNumber).$($windows.UBR))"
    if ("$($system.Model)" -ne "$($plan.old.model)") { Write-Note "The current node is another model: $($plan.old.model)." }
    $ports = @(Get-PortList)
    $map = @(Get-PortMap $plan $ports)
    $main = Get-MainPort $plan $ports $map
    Write-Head 'Its network ports'
    Show-Ports $plan $ports $map
    if (-not $main) { throw 'no network port of this server has a link. Check the cables and the switch ports' }
    $gaps = @(Get-Gaps $plan $ports $map $main)
    Write-Head 'What differs from the plan'
    if ($gaps.Count -eq 0) { Write-Ok 'Nothing. Part 3 has nothing to do.' }
    else { Write-Rows @($gaps | Select-Object Setting, Now, Planned) }
    Write-Head 'Its data drives'
    $drives = @(Get-DataDrives)
    if ($drives.Count -eq 0) { Write-Note 'No data drive was found. Check the storage controller.' }
    else { Write-Rows @($drives | Select-Object Disk, Size, Media, Bus, Model, Content) }
    $full = @($drives | Where-Object { $_.Content -ne 'empty' }).Count
    Write-Head 'Part 2 is done. Nothing was changed.'
    if ($gaps.Count -gt 0) { Write-Say 'NEXT  part 3 sets what differs.' }
    elseif ($full -gt 0) { Write-Say "NEXT  part 4 wipes the $full data drive(s) that are not empty." }
    else { Write-Say 'NEXT  part 5 checks the node.' }
}
#endregion

#region PART 3: SET THE NAMES, THE ADDRESS AND THE BASIC SETTINGS =======================================================
# Runs on   the new node, at its console (iDRAC or another remote console): its address changes
# Changes   only what part 2 showed as different from the plan. The node restarts once at the end
# Steps     1. show the ports, ask which one gets the address, show what will be set, ask for the word yes
#           2. basic settings, names of the ports, VLAN and address, time, computer name
#           3. restart, because Windows takes a new computer name only then

# Gives the ports the names of the plan. Two ports may have to swap their names, and Windows does not allow the same
# name twice. So every port gets a name of its own first (wait ...) and the planned name after that. Any other network
# card that holds a planned name, such as the USB port of the iDRAC, gives it up.
function Rename-Ports($Ports, $Map) {
    $todo = @($Map | Where-Object { $_.Port.Name -ne $_.Planned })
    $matched = @($Map | ForEach-Object { $_.Port.Index })
    $wanted = @($todo | ForEach-Object { $_.Planned })
    foreach ($card in @(Get-NetAdapter | Where-Object { $matched -notcontains [int]$_.ifIndex -and $wanted -contains "$($_.Name)" })) {
        Rename-NetAdapter -Name $card.Name -NewName "$($card.Name) (other)"
        foreach ($port in @($Ports | Where-Object { $_.Index -eq [int]$card.ifIndex })) { $port.Name = "$($card.Name) (other)" }
    }
    foreach ($m in $todo) {
        $wait = "wait $($m.Port.Mac)"   # a port has this name already when an earlier run ended half way
        if ($m.Port.Name -ne $wait) { Rename-NetAdapter -Name $m.Port.Name -NewName $wait; $m.Port.Name = $wait }
    }
    foreach ($m in $todo) { Rename-NetAdapter -Name $m.Port.Name -NewName $m.Planned; $m.Port.Name = $m.Planned }
}

# Sets the VLAN tags, takes DHCP and old addresses from every port, and gives the main port the fixed address. Azure Local
# wants exactly one port with an address and one default gateway before the deployment.
function Set-NodeAddress($Plan, $Ports, $Map, $Main) {
    $new = $Plan.new; $net = $Plan.network
    foreach ($port in @($Ports)) {
        $vlan = Get-PlannedVlan $Plan $Map $Main $port
        if ($port.Vlan -ne $vlan) { Set-NetAdapter -Name $port.Name -VlanID $vlan -Confirm:$false }
    }
    # A new VLAN tag takes the link away for some seconds, and Windows takes no setting for a port without a link. So this
    # waits until every port that had a link has it again.
    $linked = @($Ports | Where-Object { $_.Link -or $_.Index -eq $Main.Index })
    foreach ($look in 1..15) {
        if (@($linked | Where-Object { "$((Get-NetAdapter -InterfaceIndex $_.Index).Status)" -ne 'Up' }).Count -eq 0) { break }
        Start-Sleep -Seconds 2
    }
    foreach ($port in @($Ports)) {
        Set-NetIPInterface -InterfaceIndex $port.Index -AddressFamily IPv4 -Dhcp Disabled @Quiet
    }
    Start-Sleep -Seconds 4   # Windows takes the DHCP addresses away by itself; what is left is removed here
    foreach ($port in @($Ports)) {
        Get-NetRoute -InterfaceIndex $port.Index -DestinationPrefix '0.0.0.0/0' @Quiet | Remove-NetRoute -Confirm:$false @Quiet
        Get-NetIPAddress -InterfaceIndex $port.Index -AddressFamily IPv4 @Quiet | Remove-NetIPAddress -Confirm:$false @Quiet
    }
    $values = @{ IPAddress = $new.address; PrefixLength = [int]$net.prefix; DefaultGateway = $net.gateway }
    $null = New-NetIPAddress -InterfaceIndex $Main.Index @values
    Set-DnsClientServerAddress -InterfaceIndex $Main.Index -ServerAddresses @($net.dns)
    # Windows first asks the network whether another computer has this address. Only then is it Preferred.
    foreach ($look in 1..30) {
        $state = "$(@(Get-NetIPAddress -InterfaceIndex $Main.Index -IPAddress $new.address @Quiet)[0].AddressState)"
        if ($state -eq 'Preferred') { return }
        if ($state -eq 'Duplicate') {
            throw "another computer uses $($new.address). Run part 1 again, choose another address, and copy the plan here"
        }
        Start-Sleep -Seconds 2
    }
    throw ("the address $($new.address) is set but not in use. Does the port $($Main.Name) have a link, and is its VLAN " +
        'right? Then run part 3 again')
}

# The time zone and the time servers of the plan. Azure refuses a sign-in when the clock is wrong by some minutes.
function Set-NodeTime($Plan) {
    Set-TimeZone -Id $Plan.time.zone
    Set-Service -Name W32Time -StartupType Automatic
    Start-Service -Name W32Time
    $servers = @($Plan.time.servers | ForEach-Object { "$_,0x8" }) -join ' '
    $null = w32tm.exe /config "/manualpeerlist:$servers" /syncfromflags:manual /update
    $null = w32tm.exe /resync /force
    $clock = Get-ClockOffset @($Plan.time.servers)[0]
    if ($null -eq $clock) {
        Write-Note "The time server $(@($Plan.time.servers)[0]) does not answer. Is the cable in the right port, and is the VLAN right?"
    }
    else { Write-Ok "The time server answers. The clock differs by $('{0:N1}' -f $clock) seconds." }
}

# Azure Local gets its updates through Azure only. This stops Windows Update from installing updates by itself.
function Set-UpdateLock {
    $key = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    if (-not (Test-Path $key)) { $null = New-Item -Path $key -Force }
    Set-ItemProperty -Path $key -Name NoAutoUpdate -Value 1 -Type DWord
}

# Asks which port gets the address. The proposal is the port that the script found, by its number in the table.
function Read-MainPort($Ports, $Found) {
    $number = 0
    $proposal = @($Ports | ForEach-Object { $number++; if ($Found -and $_.Index -eq $Found.Index) { $number } })[0]
    while ($true) {
        $typed = Read-Text 'Number of the port that gets the address (it is cabled to the management network)' "$proposal"
        if ($typed -match '^\d{1,2}$' -and [int]$typed -ge 1 -and [int]$typed -le @($Ports).Count) { return @($Ports)[[int]$typed - 1] }
        Write-Note "Please type a number from 1 to $(@($Ports).Count)."
    }
}

function Invoke-Part3 {
    $plan = Read-Plan
    # Windows runs everything that was started over the network in its session 0. A person at the console, or in a window of
    # Remote Desktop, has a session of its own. The new address would cut a session over the network off half way.
    if ((Get-Process -Id $PID).SessionId -eq 0) {
        throw 'this is a session over the network, and the new address would cut it off. Start part 3 at the console of the server (iDRAC)'
    }
    $ports = @(Get-PortList)
    $map = @(Get-PortMap $plan $ports)
    Write-Head 'The network ports of this server'
    Show-Ports $plan $ports $map
    $main = Read-MainPort $ports (Get-MainPort $plan $ports $map)
    $gaps = @(Get-Gaps $plan $ports $map $main)
    if ($gaps.Count -eq 0) {
        Write-Ok 'Everything is as planned. Nothing was changed.'
        Write-Say 'NEXT  part 4 wipes the data drives.'
        return
    }
    # Azure has taken over the name and the network when the server was registered. A change now would break the registration.
    $fixed = @($gaps | Where-Object { $_.Group -in 'name', 'ports', 'network' } |
            ForEach-Object { "$($_.Setting) is '$($_.Now)', planned '$($_.Planned)'" })
    if ($fixed.Count -gt 0 -and (Get-ArcPlace)) {
        throw ("this server is registered with Azure Arc already, so its name and its network must stay as they are. $($fixed -join '; '). " +
            'Is this the right plan? Only a new installation of the operating system undoes the registration. Nothing was changed')
    }
    Write-Head 'This will be set'
    Write-Rows @($gaps | Select-Object Setting, Now, Planned)
    $held = @(Get-NetIPAddress -IPAddress $plan.new.address @Quiet).Count -gt 0
    if (-not $held -and (Test-AddressUsed $plan.new.address)) {
        throw "another computer answers at $($plan.new.address). Run part 1 again and choose another address. Nothing was changed"
    }
    if (-not (Confirm-Change 'Set this now? The server may restart at the end.')) { Write-Say 'Nothing was changed.'; return }

    $groups = @($gaps | ForEach-Object { $_.Group } | Sort-Object -Unique)
    if ($groups -contains 'updates') { Set-UpdateLock; Write-Ok 'Windows Update no longer installs by itself.' }
    $null = Enable-PSRemoting -Force -SkipNetworkProfileCheck 3>$null
    if ($groups -contains 'ports') { Rename-Ports $ports $map; Write-Ok 'The network ports have their planned names.' }
    if ($groups -contains 'network') {
        Set-NodeAddress $plan $ports $map $main
        Write-Ok "$($main.Name) has the address $($plan.new.address). No other port of the table has one."
    }
    if ($groups -contains 'time' -or $groups -contains 'network') { Set-NodeTime $plan }
    if ($groups -notcontains 'name') {
        Write-Head 'Part 3 is done. No restart is needed.'
        Write-Say 'NEXT  part 4 wipes the data drives.'
        return
    }

    # A second run before the restart must not rename again: the new name is noted already and only waits.
    $waits = "$((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName').ComputerName)"
    if ($waits -ne $plan.new.name) { Rename-Computer -NewName $plan.new.name -Force 3>$null }
    Write-Ok "The name $($plan.new.name) is set. It is valid after the restart."
    Write-Head 'Part 3 is done after the restart.'
    Write-Say 'NEXT  sign in again after the restart, and start part 4.'
    $null = Read-Text 'Press Enter to restart this server now'
    Restart-Computer -Force
}
#endregion

#region PART 4: WIPE THE DATA DRIVES OF THE OLD CLUSTER ================================================================
# Runs on   the new node
# Changes   ERASES every data drive of this server. There is no way back
# Why       the drives were part of the storage pool of the old cluster. Each still carries a piece of that pool and its
#           configuration. The deployment takes only drives that are empty
# Safety    it never touches the drive of the operating system, a boot card, a USB drive, or a disk of a SAN over iSCSI
#           or Fibre Channel. It refuses when the old cluster is not healthy, when the plan is older than a day, when a
#           disk may belong to a storage system outside of this server, or when the wrong service tag is typed. It
#           clears the drives for a new use. It is no certified erasure for drives that you give away.

# The data drives of this server and what is on them. A data drive is a drive inside the server (SAS, SATA, NVMe) that
# does not hold the operating system.
function Get-DataDrives {
    $system = @(Get-Disk | Where-Object { $_.IsBoot -or $_.IsSystem } | ForEach-Object { "$($_.Number)" })
    $pool = @{}   # which drive is in which old storage pool
    foreach ($p in @(Get-StoragePool @Quiet | Where-Object { -not $_.IsPrimordial })) {
        foreach ($d in @($p | Get-PhysicalDisk)) { $pool["$($d.UniqueId)"] = "$($p.FriendlyName)" }
    }
    # A drive with a number is in this server. The drives of the old pool without a number are in the other old nodes.
    foreach ($drive in @(Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" -match '^\d+$' } | Sort-Object { [int]$_.DeviceId })) {
        if ($system -contains "$($drive.DeviceId)") { continue }
        if ("$($drive.BusType)" -notin 'SAS', 'SATA', 'NVMe', 'SCM', 'RAID') { continue }
        if ("$($drive.FriendlyName)" -match 'BOSS') { continue }
        $disk = Get-Disk -Number ([int]$drive.DeviceId) @Quiet
        $old = "$($pool["$($drive.UniqueId)"])"
        # Empty is a drive that a new pool can take. Windows names the reason when it cannot, also for a drive without partitions.
        $content = 'empty'
        if (-not $drive.CanPool) { $content = "not free: $(@($drive.CannotPoolReason) -join ', ')" }
        if ($disk -and "$($disk.PartitionStyle)" -ne 'RAW') {
            $content = "$($disk.PartitionStyle), $($disk.NumberOfPartitions) partition(s)"
        }
        if ($old) { $content = "in the old pool $old" }
        New-Row ([ordered]@{ Disk = [int]$drive.DeviceId; Size = "$([long]($drive.Size / 1GB)) GB"
            Media = "$($drive.MediaType)"; Bus = "$($drive.BusType)"; Model = "$($drive.FriendlyName)"; Content = $content
            Free = [bool]$drive.CanPool; Id = "$($drive.UniqueId)"; InPool = [bool]$old })
    }
}

# Clears these drives, in the order of Microsoft's page on Storage Spaces Direct:
#   1. the old pool: make it writable, remove its virtual disks, remove the pool. Only a pool of which every drive in
#      this server is named; most of its drives are elsewhere, so some of these steps may fail, and that is fine
#   2. reset each drive: this takes the mark of the old pool from it
#   3. clear each drive: this removes every partition and all data
function Clear-Drives($Named) {
    $Ids = @($Named | ForEach-Object { $_.Id }); $places = @($Named | ForEach-Object { "$($_.Disk)" })
    $here = @(Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" -match '^\d+$' } | ForEach-Object { "$($_.UniqueId)" })
    foreach ($p in @(Get-StoragePool @Quiet | Where-Object { -not $_.IsPrimordial })) {
        $held = @($p | Get-PhysicalDisk @Quiet | ForEach-Object { "$($_.UniqueId)" })
        $mine = @($here | Where-Object { $held -contains $_ })
        if ($mine.Count -eq 0 -or @($mine | Where-Object { $Ids -notcontains $_ }).Count -gt 0) { continue }
        $p | Set-StoragePool -IsReadOnly:$false @Quiet
        $p | Get-VirtualDisk @Quiet | Remove-VirtualDisk -Confirm:$false @Quiet
        $p | Remove-StoragePool -Confirm:$false @Quiet
    }
    Update-StorageProviderCache -DiscoveryLevel Full @Quiet
    $drives = @(Get-PhysicalDisk | Where-Object { $Ids -contains "$($_.UniqueId)" -and $places -contains "$($_.DeviceId)" })
    foreach ($drive in @($drives | Where-Object { -not $_.CanPool })) { $drive | Reset-PhysicalDisk @Quiet }
    Update-StorageProviderCache -DiscoveryLevel Full @Quiet
    $numbers = @($drives | ForEach-Object { "$($_.DeviceId)" })
    foreach ($disk in @(Get-Disk | Where-Object { $numbers -contains "$($_.Number)" -and -not $_.IsBoot -and -not $_.IsSystem })) {
        try {
            if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
            if ($disk.IsReadOnly) { Set-Disk -Number $disk.Number -IsReadOnly $false }
            if ("$($disk.PartitionStyle)" -ne 'RAW') { Clear-Disk -Number $disk.Number -RemoveData -RemoveOEM -Confirm:$false }
        }
        catch { Write-Note "Disk $($disk.Number): $($_.Exception.Message)" }
    }
    Update-StorageProviderCache -DiscoveryLevel Full @Quiet
}

# Why none of these drives may be erased now, as a text; nothing when it may be done.
function Get-WipeDoubt($Plan, $Drives) {
    if (@($Plan.storage.bad).Count -gt 0) {
        return "in the current cluster $(@($Plan.storage.bad) -join '; '). Its data may still need these drives. " +
            'Repair it first, then run part 1 again and copy the plan here'
    }
    $age = [datetime]::UtcNow - [datetime]("$($Plan.written)" -replace ' UTC$', '')
    if ($age.TotalHours -gt 24) {
        return 'the plan is older than a day. Run part 1 again on the current cluster, so that its volumes are read now, ' +
            'and copy the plan here'
    }
    if ($age.TotalMinutes -lt -10) {
        return "the clock of this server is behind: by it, the plan was written in the future ($($Plan.written)). Nobody can tell then " +
            'how old the plan is. Set the clock right (w32tm /resync /force), and run part 4 again'
    }
    # A disk of a storage system outside of this server looks like a drive of its own when it is connected by a SAS cable. For
    # most of them, Windows does not know whether they are an SSD or a hard disk.
    $strange = @($Drives | Where-Object { -not $_.InPool -and $_.Media -notin 'SSD', 'HDD', 'SCM' } |
            ForEach-Object { "disk $($_.Disk) ($($_.Model))" })
    if ($strange.Count -gt 0) {
        return "Windows does not know what kind of drive this is: $($strange -join ', '). It may belong to a storage system " +
            'outside of this server. If so, disconnect that system and run part 4 again. If not, please ask us'
    }
    # The drives are cleared by their unique number. Two disks with the same number could be mixed up, so all disks are asked.
    $all = @(Get-PhysicalDisk | Where-Object { "$($_.DeviceId)" } | ForEach-Object { "$($_.UniqueId)" })
    foreach ($drive in $Drives) {
        if (-not $drive.Id -or @($all | Where-Object { $_ -eq $drive.Id }).Count -ne 1) {
            return "Windows gives disk $($drive.Disk) no unique number of its own. Please tell us before you go on"
        }
    }
}

function Invoke-Part4 {
    $plan = Read-Plan
    Assert-Prepared $plan
    $drives = @(Get-DataDrives)
    Write-Head 'The data drives of this server'
    if ($drives.Count -eq 0) { throw 'no data drive was found. Check the storage controller' }
    Write-Rows @($drives | Select-Object Disk, Size, Media, Bus, Model, Content)
    $full = @($drives | Where-Object { $_.Content -ne 'empty' })
    if ($full.Count -eq 0) {
        Write-Ok "All $($drives.Count) data drives are empty. Nothing was changed."
        Write-Say 'NEXT  part 5 checks the node.'
        return
    }
    $doubt = Get-WipeDoubt $plan $full
    if ($doubt) { throw "no drive was erased: $doubt" }

    Write-Head "ALL DATA on these $($full.Count) drive(s) will be erased for good: disk $(@($full | ForEach-Object { $_.Disk }) -join ', ')"
    Write-Say "The volumes of the current cluster were online at $($plan.written)."
    if (@($plan.storage.weak).Count -gt 0) {
        Write-Note ("The current cluster has only one copy left of: $(@($plan.storage.weak) -join ', '). " +
            'After the wipe, no other copy exists.')
        if (-not (Confirm-Change 'Do you have a backup of its VMs?')) { Write-Say 'Nothing was erased.'; return }
    }
    # Typing the tag from the label makes sure that this console belongs to the server that is meant.
    $serial = "$((Get-CimInstance Win32_BIOS).SerialNumber)".Trim()
    if (-not $serial) {
        throw ('no drive was erased: this server knows no service tag of its own, so nobody can prove that it is the right one. ' +
            'The maker of the server can write the tag back into it')
    }
    if ((Read-Text 'To erase them, type the service tag of the NEW node (see its label, its iDRAC or part 2)') -ne $serial) {
        Write-Note 'This server has another service tag. Nothing was erased.'
        return
    }
    Clear-Drives $full
    $after = @(Get-DataDrives)
    Write-Head 'After the wipe'
    Write-Rows @($after | Select-Object Disk, Size, Media, Bus, Model, Content)
    $left = @($after | Where-Object { $_.Content -ne 'empty' -or -not $_.Free })
    if ($left.Count -gt 0) {
        Write-Note ("Disk $(@($left | ForEach-Object { $_.Disk }) -join ', ') is not free yet. Restart the server and run part 4 again. " +
            'If it stays so, please ask us: the column Content says why.')
        return
    }
    Write-Ok "All $($after.Count) data drives are empty."
    Write-Head 'Part 4 is done.'
    Write-Say 'NEXT  part 5 checks the node.'
}
#endregion

#region PART 5: CHECK THAT THE NODE IS READY FOR AZURE =================================================================
# Runs on   the new node
# Changes   nothing. It writes the result into C:\AzLocal\NextNode-Result.txt
# Why       the portal checks the node again at the deployment. A problem that shows here is solved in minutes

# One line of the check. $Good: is it right; $Found: what was read; $Do: what to do when it is not right.
function New-CheckLine([string]$What, $Good, [string]$Found, [string]$Do) {
    return New-Row ([ordered]@{ Good = [bool]$Good; What = $What; Found = $Found; Do = $Do })
}

# The names in a list as one text; $Empty when the list is empty.
function Join-Names($Names, [string]$Empty) { if (@($Names).Count -gt 0) { return (@($Names) -join ', ') } else { return $Empty } }

# The network, the names and the way to Azure.
function Get-NetworkChecks($Plan, $Ports) {
    $new = $Plan.new
    $good = $env:COMPUTERNAME -eq $new.name -and @(Get-NetIPAddress -IPAddress $new.address @Quiet).Count -gt 0
    New-CheckLine 'Name and address as planned' $good "$env:COMPUTERNAME" "Run part 3. Planned are $($new.name) and $($new.address)."

    $hops = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' @Quiet | ForEach-Object { $_.NextHop })
    New-CheckLine 'One default gateway' ($hops.Count -eq 1) (Join-Names $hops 'none') `
        'Only the management port may have a gateway. Before part 6, run part 3 again. After it, solve the line on DHCP first, or ask us.'

    $with = @(Get-DhcpPorts $Ports)
    New-CheckLine 'No port with DHCP' ($with.Count -eq 0) (Join-Names $with 'none') `
        "Before part 6, run part 3 again. After it, enter: Set-NetIPInterface '$($with -join "', '")' -Dhcp Disabled"

    $inbox = @($Ports | Where-Object { $_.Maker -match '^Microsoft' } | ForEach-Object { $_.Name })
    New-CheckLine 'Network drivers of the maker' ($inbox.Count -eq 0) (Join-Names $inbox 'all ports') `
        'These ports run with the driver that came with the system. Azure refuses it. Install the driver of the maker.'

    $found = @(Resolve-DnsName -Name "_ldap._tcp.dc._msdcs.$($Plan.old.domain)" -Type SRV @Quiet).Count
    New-CheckLine 'The domain is found' ($found -gt 0) "$($Plan.old.domain)" 'The DNS servers of the plan must know the domain.'

    $clock = Get-ClockOffset @($Plan.time.servers)[0]
    $good = $null -ne $clock -and $clock -lt 60 -and $clock -gt -60
    $shown = 'the time server does not answer'
    if ($null -ne $clock) { $shown = "$('{0:N1}' -f $clock) seconds off" }
    New-CheckLine 'Clock' $good $shown 'The node must reach its time server (port UDP 123).'

    # With a proxy, the node reaches Azure only through it, so the way to the proxy is what counts.
    $places = @('login.microsoftonline.com:443', 'management.azure.com:443', 'gbl.his.arc.azure.com:443')
    $do = 'The firewall must let this server out to Azure.'
    if ("$($new.proxy)" -match '^https?://([^/:]+)(:(\d+))?') {
        $places = @("$($Matches[1]):$(if ($Matches[3]) { $Matches[3] } else { 80 })")
        $do = 'This server must reach the proxy of the plan. If the proxy is wrong, run part 1 again and copy the plan here.'
    }
    foreach ($place in $places) {
        $to = $place -split ':'
        $open = Read-Try { Test-NetConnection -ComputerName $to[0] -Port ([int]$to[1]) -InformationLevel Quiet 3>$null } $false
        New-CheckLine "Way to $($to[0])" $open "port $($to[1])" $do
    }
}

# The memory, the drives, the devices and the firmware settings.
function Get-HardwareChecks([bool]$Rebuild) {
    $memory = [long]((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
    New-CheckLine 'Memory of 32 GB or more' ($memory -ge 31) "$memory GB" `
        'Azure Local needs 32 GB for itself. The memory of the VMs comes on top.'

    # Windows counts in units of 1024: a drive that is sold as 200 GB shows as 186 GB, and one of 500 GB as 465 GB.
    $start = @(Get-Disk | Where-Object { $_.IsBoot })[0]
    $size = [long]($start.Size / 1GB)
    New-CheckLine 'System drive of 200 GB or more' ($size -ge 186) "$size GB" 'Azure Local needs a system drive of at least 200 GB.'
    $mirror = "$($start.FriendlyName)" -match 'BOSS|RAID|Mirror|NS204|M\.2'
    New-CheckLine 'System drive is a mirror' $mirror "$($start.FriendlyName)" `
        'Its name does not tell. Make sure that the system lies on two mirrored drives. If it does, go on.'

    $drives = @(Get-DataDrives)
    $free = @($drives | Where-Object { $_.Free -and $_.Content -eq 'empty' }).Count
    New-CheckLine 'Data drives are empty' ($drives.Count -ge 2 -and $free -eq $drives.Count) "$free of $($drives.Count)" `
        'Run part 4. At least two empty data drives are needed.'
    $small = @($drives | Where-Object { [int]("$($_.Size)" -replace '\D', '') -lt 465 } | ForEach-Object { $_.Disk })
    $shown = 'all'
    if ($small.Count -gt 0) { $shown = "too small: disk $($small -join ', ')" }
    New-CheckLine 'Data drives of 500 GB or more' ($small.Count -eq 0) $shown `
        'Azure Local takes data drives of at least 500 GB. Please ask us before you go on.'
    # A cluster of one node takes one type of drive: all NVMe, or all SSD. Hard disks are not taken, and drives behind a RAID
    # controller neither.
    $types = @($drives | ForEach-Object { "$($_.Media) $($_.Bus)" } | Sort-Object -Unique)
    $one = $types.Count -eq 1 -and $types[0] -match '^SSD (NVMe|SAS|SATA)$'
    if (-not $Rebuild) {
        New-CheckLine 'One type of flash drive' $one (Join-Names $types 'none') `
            ('A cluster of one node takes one type of drive only, SSD or NVMe, no hard disks, and no drives behind a RAID controller. ' +
                'Please ask us before you go on.')
    }

    $broken = @(Get-PnpDevice -Status Error @Quiet | Select-Object -First 3 | ForEach-Object { "$($_.FriendlyName)" })
    New-CheckLine 'All devices have a driver' ($broken.Count -eq 0) (Join-Names $broken 'yes') `
        'Install the driver package of the maker of the server.'
    New-CheckLine 'Secure Boot is on' (Read-Try { Confirm-SecureBootUEFI } $false) '' 'Switch it on in the BIOS.'
    New-CheckLine 'TPM 2.0 is ready' (Read-Try { (Get-Tpm).TpmReady } $false) '' 'Switch the TPM on in the BIOS.'

    $disc = @(Get-CimInstance Win32_CDROMDrive @Quiet | Where-Object { $_.MediaLoaded } | ForEach-Object { 'one is in the drive' })
    New-CheckLine 'No installation disc left' ($disc.Count -eq 0) (Join-Names $disc 'none') 'Disconnect the ISO file in the iDRAC.'
    New-CheckLine 'Command for Azure Arc is there' (Get-Command -Name Invoke-AzStackHciArcInitialization @Quiet) '' `
        ('It comes with the system and appears some minutes after the first start. ' +
            'Restart once, wait ten minutes, run part 5 again.')
}

# The result file: the checks, the ports and the drives of the new node, for the people who do the deployment.
function Write-ResultFile($Plan, $Lines, $Ports) {
    $place = Get-ArcPlace
    $arc = 'not registered'
    if ($place) { $arc = "$($place.State), resource group $($place.Group), $($place.Region), subscription $($place.Subscription)" }
    $text = @("NEW NODE $env:COMPUTERNAME, $(Get-Stamp)"
        "Service tag   $("$((Get-CimInstance Win32_BIOS).SerialNumber)".Trim())"
        "Address       $($Plan.new.address)/$($Plan.network.prefix), VLAN $($Plan.new.vlan)"
        "Azure Arc     $arc"
        '')
    $text += @($Lines | ForEach-Object { '{0,-6} {1,-32} {2}' -f $(if ($_.Good) { 'OK' } else { 'CHECK' }), $_.What, $_.Found })
    $tables = "$($Ports | Format-Table Name, Link, Speed, Mac, Vlan, Maker, Driver, Card -AutoSize | Out-String -Width 220)"
    $tables += "$(Get-DataDrives | Format-Table Disk, Size, Media, Bus, Model, Content, Free -AutoSize | Out-String -Width 220)"
    $text += @(($tables -replace '(\r?\n){3,}', "`n`n") -split '\r?\n')
    Set-Content -LiteralPath $ResultFile -Value @($text | ForEach-Object { "$_".TrimEnd() }) -Encoding UTF8
}

# Reads everything, shows it, and writes the result file. It gives back the number of lines that need a look.
function Show-Checks($Plan) {
    $ports = @(Get-PortList)
    Write-Say 'Reading. This takes about a minute ...'
    $lines = @(Get-NetworkChecks $Plan $ports) + @(Get-HardwareChecks (Test-Rebuild $Plan))
    if (Test-Rebuild $Plan) { $lines += @(Get-RebuildChecks $Plan) }
    foreach ($line in $lines) {
        if ($line.Good) { Write-Host ('  OK     {0,-32} {1}' -f $line.What, $line.Found) -ForegroundColor Green; continue }
        Write-Host ('  CHECK  {0,-32} {1}' -f $line.What, $line.Found) -ForegroundColor Yellow
        Write-Marked '       -> ' $line.Do Yellow
    }
    Write-ResultFile $Plan $lines $ports
    return @($lines | Where-Object { -not $_.Good }).Count
}

function Invoke-Part5 {
    $plan = Read-Plan
    Write-Head 'The checks'
    $open = Show-Checks $plan
    Write-Head 'Part 5 is done. Nothing was changed.'
    Write-Ok "The result is in $ResultFile"
    if ($open -eq 0) { Write-Say 'NEXT  part 6 registers the node with Azure Arc.' }
    else { Write-Note "$open line(s) need a look. Solve them and run part 5 again, or ask us. Then start part 6." }
}
#endregion

#region PART 6: REGISTER THE NODE WITH AZURE ARC =======================================================================
# Runs on   the new node
# Changes   registers this server in the subscription and the resource group of the plan
# Why       the Azure portal can deploy a cluster only on machines that are registered this way
# Needs     a person with the right to register machines in this subscription. The command shows a code. That person
#           types it on any PC at the web address that is shown, and signs in there. No password is typed here.

# What the node reaches without the proxy: itself, the new cluster, their network and the domain. Nothing when there is no
# proxy. Microsoft's command takes this list once, at the registration, and asks for the name of the cluster in it.
function Get-ProxyBypass($Plan) {
    $new = $Plan.new
    if (-not "$($new.proxy)") { return '' }
    if (-not "$($new.cluster)") {
        throw ('the plan has a proxy but no name for the new cluster. The registration needs this name, because the node must reach the ' +
            'cluster without the proxy. Run part 1 again, type the name, and copy the plan here. Nothing was registered')
    }
    $bytes = "$($new.address)" -split '\.'
    $near = "$($bytes[0]).$($bytes[1]).*.*"
    if ([int]$Plan.network.prefix -ge 24) { $near = "$($bytes[0]).$($bytes[1]).$($bytes[2]).*" }
    $all = @('localhost', '127.0.0.1', "*.$($Plan.old.domain)", $new.name, $new.address, $new.cluster, $near)
    if (Test-Rebuild $Plan) { $all += @($Plan.network.nodes | ForEach-Object { $_.name }) }
    return ($all -join ',')
}

# Is the server registered where the plan says? The Azure portal looks for it there.
function Assert-ArcPlace($Plan, $Place) {
    $new = $Plan.new
    $region = "$($Place.Region)" -replace '\s', ''
    if ($Place.Subscription -eq $new.subscription -and $Place.Group -eq $new.group -and $region -eq $new.region) { return }
    throw ("this server is registered in another place than planned: in the resource group $($Place.Group), $($Place.Region), " +
        "subscription $($Place.Subscription). The plan says $($new.group), $($new.region), subscription $($new.subscription). " +
        'If the registration is right, run part 1 again with its values and copy the plan here. If the plan is right, only a new ' +
        'installation of the operating system undoes the registration')
}

# Runs Microsoft's command with the values of the plan.
function Register-Node($Plan) {
    $new = $Plan.new
    $values = @{ TenantId = $new.tenant; SubscriptionID = $new.subscription; ResourceGroup = $new.group
        Region = $new.region; Cloud = 'AzureCloud' }
    $bypass = Get-ProxyBypass $Plan
    if (Test-Rebuild $Plan) { $values.TargetSolutionVersion = "$($Plan.target.solution)" }
    if ($bypass) { $values.Proxy = "$($new.proxy)"; $values.ProxyBypass = $bypass }
    # Microsoft's command shows its sign-in code as an ordinary message. It gets the usual settings of PowerShell while
    # it runs, because the strict setting of this script would stop it at its first small error.
    $strict = $global:ErrorActionPreference
    $global:ErrorActionPreference = 'Continue'; $ErrorActionPreference = 'Continue'
    try { Invoke-AzStackHciArcInitialization @values | Out-Host }
    finally { $global:ErrorActionPreference = $strict }
}

function Invoke-Part6 {
    $plan = Read-Plan
    Assert-Prepared $plan
    $new = $plan.new
    $rebuild = Test-Rebuild $plan
    if ($rebuild -and (Get-Command -Name Invoke-AzStackHciArcInitialization @Quiet)) { Assert-Target $plan }
    # After its update and restart, the command of Microsoft is started once more.
    $behind = $rebuild -and ((Compare-Build (Get-SystemBuild) $plan.target.build) -ne 0 -or (Get-RegistrationState) -ne 'Succeeded')
    if ($behind -or -not (Get-ArcPlace)) {
        if (-not (Get-Command -Name Invoke-AzStackHciArcInitialization @Quiet)) {
            throw 'the command of Microsoft for the registration is not there yet. Restart the server, wait ten minutes, and run part 6 again'
        }
        Write-Head 'This server will be registered with these values'
        Write-Say "Machine          $env:COMPUTERNAME"
        Write-Say "Subscription     $($new.subscription)"
        Write-Say "Resource group   $($new.group) (it is made when it does not exist)"
        Write-Say "Region           $($new.region)"
        $bypass = Get-ProxyBypass $plan
        if ($bypass) { Write-Say "Proxy            $($new.proxy), but not for $bypass" } else { Write-Say 'Proxy            none' }
        Write-Head 'What happens next'
        Write-Say '1. A web address and a code are shown. Open the address on any PC, type the code, and sign in.'
        Write-Say '2. The registration takes some minutes.'
        if ($rebuild) {
            Write-Say "3. The node is brought to $($plan.target.solution), the version of the cluster, and to no newer one."
            Write-Say '   This takes about 45 minutes and a restart. Then start part 6 again.'
        }
        else { Write-Say '3. An update may come first: about 45 minutes and a restart. Then start part 6 again.' }
        if ($rebuild -and (Get-RegistrationState) -eq 'InProgress') {
            Write-Note ('A registration is noted as still at work. Has this server restarted since? Then type yes, it goes on. ' +
                'If not, press Enter, and wait until it has restarted.')
        }
        if (-not (Confirm-Change 'Register this server now? Its name and network cannot be changed afterwards.')) {
            Write-Say 'Nothing was registered.'
            return
        }
        Register-Node $plan
        foreach ($look in 1..10) { if ((Get-ArcPlace).State -eq 'Connected') { break }; Start-Sleep -Seconds 15 }
    }
    $place = Get-ArcPlace
    if ($place) { Assert-ArcPlace $plan $place }
    if ($place.State -ne 'Connected') {
        $state = Read-Try { (Get-ArcBootstrapStatus).Response.Status } 'no state'
        Write-Note "The server is not connected yet. The registration says: $state"
        Write-Say ('Wait ten minutes and run part 6 again. If it stays so, run Collect-ArcBootstrapSupportLogs, ' +
            "and send us its file and the folder $Folder.")
        return
    }
    if ($rebuild -and -not (Test-RebuildDone $plan)) { return }
    Write-Ok "$env:COMPUTERNAME is registered with Azure Arc and connected."
    Write-Ok "It is in the resource group $($place.Group), $($place.Region), subscription $($place.Subscription)."
    Write-Head 'The checks once more, for the result file'
    $open = Show-Checks $plan
    Write-Head 'Part 6 is done. The node is registered with Azure Arc.'
    if ($rebuild) {
        if ($open -gt 0) { Write-Note "$open line(s) above need a look BEFORE Add-Server." }
        Show-AddNode $plan
        return
    }
    if ($open -eq 0) { Write-Ok 'The node is ready for the deployment in the Azure portal.' }
    else { Write-Note "$open line(s) above need a look BEFORE the cluster is deployed. Please ask us when you cannot solve them." }
    Write-Say "Please send us these two files: $PortalFile and $ResultFile"
}
#endregion

#region REBUILD: THE CHECKS AND THE END ON THE NODE ITSELF =============================================================
# Runs on   the node that was installed again, inside parts 5 and 6
# Changes   nothing. It stops part 6 when the node would not fit the cluster, and says when it is ready for Add-Server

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
    Write-Say '   The cluster keeps running. Data is spread onto the new drives in the background, so start at a quiet time.'
    Write-Say '3. Follow it with the number that Add-Server shows. After it, wait until the storage has no job left:'
    Write-Say '    Start-MonitoringActionplanInstanceToComplete -ActionPlanInstanceID <number>'
    Write-Say '    Get-VirtualDisk | Get-StorageJob'
}
#endregion

#region START ==========================================================================================================
# Starts the part that was asked for. Everything that is shown on the screen also goes into the log file.

if ($Part -eq 0 -and -not $Save) {
    Write-Head 'AzLocal-NextNode: the six parts'
    Write-Rows @($Parts | Select-Object @{ n = 'Part'; e = { $_.No } }, @{ n = 'What it does'; e = { $_.Title } },
        @{ n = 'Runs on'; e = { $_.Where } })
    Write-Say "Start a part with:  powershell -ExecutionPolicy Bypass -File $Folder\AzLocal-NextNode.ps1 -Part 1"
    return
}

if (-not (Test-Path $Folder)) { $null = New-Item -ItemType Directory -Path $Folder }
# The script lies next to the plan, so that both are copied to the new node together.
$own = Join-Path $Folder 'AzLocal-NextNode.ps1'
if ($PSCommandPath -and $PSCommandPath -ne $own) { Copy-Item -LiteralPath $PSCommandPath -Destination $own -Force }
try { $null = Start-Transcript -Path (Join-Path $Folder "NextNode-$env:COMPUTERNAME.log") -Append } catch { $null = $_ }
$failed = $false
try {
    if ($Save) { Invoke-Save } else { Show-Part $Part }
    switch ($Part) {
        1 { Invoke-Part1 }
        2 { Invoke-Part2 }
        3 { Invoke-Part3 }
        4 { Invoke-Part4 }
        5 { Invoke-Part5 }
        6 { Invoke-Part6 }
    }
}
catch {
    $failed = $true
    Write-Host ''
    Write-Marked 'STOP  ' "$($_.Exception.Message)." Red
    $where = "(Part $Part, line $($_.InvocationInfo.ScriptLineNumber) of the script.)"
    Write-Marked '      ' "$where If you cannot solve it, please send us the folder $Folder." Red
}
finally { try { $null = Stop-Transcript } catch { $null = $_ } }
if ($failed) { exit 1 }
#endregion
