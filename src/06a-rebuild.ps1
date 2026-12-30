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
