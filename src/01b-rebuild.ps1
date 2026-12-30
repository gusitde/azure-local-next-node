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
