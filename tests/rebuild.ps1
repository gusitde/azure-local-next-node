# The cases of a node that is installed again and goes back into the current cluster. standin.ps1 starts this file: it uses the
# made-up server and the helpers there.
'a node that is installed again'
$tag = '7TAG123'
function Remove-Saved { foreach ($f in $SavedFile, $PlanFile) { if (Microsoft.PowerShell.Management\Test-Path $f) { Microsoft.PowerShell.Management\Remove-Item $f } } }
# the server before it is installed again: too new for the cluster, with its names and its fixed address
function New-Before([scriptblock]$Change = {}) {
    New-Machine 'new'; $Sim.Name = 'NODE04'; $Sim.Pending = 'NODE04'; $Sim.Serial = $tag; $Sim.Ubr = 33438; $Sim.Model = 'AX-650'
    $names = @{ 11 = 'pNIC01'; 12 = 'pNIC02'; 13 = 'SMB01'; 14 = 'SMB02' }
    foreach ($p in $Sim.Ports) { if ($names[$p.Index]) { $p.Name = $names[$p.Index]; $p.Status = 'Up'; $p.Dhcp = 'Disabled' } }
    (Get-FakePort 11).Ips = @('10.20.30.14/24 Manual'); (Get-FakePort 11).Vlan = 30; & $Change }
function Invoke-SaveCase { $Sim.Screen = @(); $Sim.Log = @(); $env:COMPUTERNAME = $Sim.Name; try { Invoke-Save; '' } catch { "$($_.Exception.Message)" } }
function New-RebuildPlan([scriptblock]$Before = {}, [scriptblock]$Change = {}, [string[]]$Answers = @('yes', 'yes', 'yes', '', '', '', '')) {
    Remove-Saved; New-Before $Before; $said = Invoke-SaveCase; if ($said) { throw "save refused: $said" }
    New-Machine 'old'; $Sim.Build = 26100; $Sim.Ubr = 32995; $Sim.Solution = '12.2606.1003.205'; & $Change; return (Invoke-Case 1 $Answers) }
# the same server after the installation: the build of the image, other port names, DHCP
function New-After([scriptblock]$Change = {}) { New-Machine 'new'; $Sim.Serial = $tag; $Sim.Ubr = 32230; $Sim.UbrAfter = 32995; $Sim.Model = 'AX-650'; $Sim.Boot = 'NotStarted'; $Sim.BootAfter = 'Succeeded'; & $Change }
function New-AfterPrepared([scriptblock]$Change = {}) { New-After; $said = Invoke-Case 3 @('', 'yes', ''); if ($said) { throw "part 3 refused: $said" }; & $Change }

Remove-Saved; New-Before; $said = Invoke-SaveCase; $saved = Get-Content $SavedFile -Raw | ConvertFrom-Json
Test-That "the settings are saved ($said)" ("$said" -eq '' -and $saved.name -eq 'NODE04' -and $saved.serial -eq $tag -and $saved.build -eq '10.0.26100.33438' -and $saved.address -eq '10.20.30.14' -and $saved.prefix -eq 24 -and $saved.vlan -eq 30 -and $saved.gateway -eq '10.20.30.1' -and @($saved.ports).Count -eq 4)
Test-That 'saving changes nothing' ($Sim.Log.Count -eq 0)
New-Before { $Sim.ClusSvc = 'Running' }; Test-That 'a node that is in a cluster is refused' ((Invoke-SaveCase) -match 'Repair-Server')
New-Before { $Sim.Routes = @() }; Test-That 'a server without a gateway is refused' ((Invoke-SaveCase) -match 'no default gateway')

$said = New-RebuildPlan; $plan = Get-Content $PlanFile -Raw | ConvertFrom-Json
Test-That "part 1 takes the saved settings and the version of the cluster ($said)" ("$said" -eq '' -and $plan.mode -eq 'rebuild' -and $plan.target.solution -eq '12.2606.1003.205' -and $plan.target.build -eq '10.0.26100.32995' -and $plan.new.name -eq 'NODE04' -and $plan.new.address -eq '10.20.30.14' -and $plan.new.vlan -eq 30 -and $plan.new.group -eq 'rg-oldcl' -and $plan.new.cluster -eq 'OLDCL')
Test-That 'part 1 changes nothing and names the Dell image' ($Sim.Log.Count -eq 0 -and (Test-Screen 'driverid=W2JYX') -and (Test-Screen 'delete the old entry of NODE04'))
Test-That 'the ports keep their names and get their roles' ((@($plan.ports | ForEach-Object { $_.name }) -join ',') -eq 'pNIC01,pNIC02,SMB01,SMB02' -and @($plan.ports | Where-Object { $_.name -eq 'SMB01' })[0].roles -contains 'Storage')
$said = New-RebuildPlan { $Sim.Name = 'NODE02' }; Test-That "a name that is in the cluster is refused ($said)" ($said -match 'is a node of this cluster already')
$said = New-RebuildPlan { (Get-FakePort 11).Ips = @('10.20.30.20/24 Manual') }; Test-That "an address of the cluster is refused ($said)" ($said -match 'belongs to the current cluster')
$said = New-RebuildPlan { (Get-FakePort 11).Ips = @('10.99.0.4/24 Manual') }; Test-That "an address of another network is refused ($said)" ($said -match 'not in the management network')
$said = New-RebuildPlan { (Get-FakePort 13).Name = 'Ethernet 9' }; $plan = Get-Content $PlanFile -Raw | ConvertFrom-Json
Test-That "port names that the cluster does not know: those of the cluster are taken ($said)" ((Test-Screen 'no port called SMB01') -and @($plan.ports | ForEach-Object { $_.name }) -contains 'SMB01')
$said = New-RebuildPlan {} { $Sim.Solution = '' } @('yes', 'yes', 'newest', '12.2606.1003.205', 'yes', 'yes', '', '', '', ''); $plan = Get-Content $PlanFile -Raw | ConvertFrom-Json
Test-That "a version that cannot be read is asked, never guessed ($said)" ("$said" -eq '' -and $plan.target.solution -eq '12.2606.1003.205')
$said = New-RebuildPlan { $Sim.Model = 'PowerEdge R650' }; Test-That 'a model without a Dell image gets the image of Microsoft' ((Test-Screen 'aka.ms/hcireleaseimage/2606') -and -not (Test-Screen 'driverid='))
$said = New-RebuildPlan {} {} (@('no') + $goodAnswers); $plan = Get-Content $PlanFile -Raw | ConvertFrom-Json
Test-That "a file that was left over does not decide: with no it is a new cluster ($said)" ("$said" -eq '' -and "$($plan.mode)" -eq '' -and $plan.new.cluster -eq 'NEWCL' -and (Test-Screen 'service tag 7TAG123') -and (Test-Screen 'NextNode-Portal-Values'))
$null = New-RebuildPlan; New-Machine 'old'; $said = Invoke-Case 1 (@('no') + $goodAnswers); $plan = Get-Content $PlanFile -Raw | ConvertFrom-Json
Test-That "the answers of a rebuild are not proposed for a new cluster ($said)" ("$said" -eq '' -and $plan.new.group -eq 'rg-newcl')
$said = New-RebuildPlan {} { $Sim.DomainNames = @('NODE04') }; Test-That "an old account in the domain is said ($said)" ("$said" -eq '' -and (Test-Screen 'computer account NODE04 already'))
$said = New-RebuildPlan {} { $Sim.DomainNames = 'none' }; Test-That "a domain that does not answer is said ($said)" ("$said" -eq '' -and (Test-Screen 'could not be asked for a computer account'))
Remove-Saved; New-Machine 'old'; $said = Invoke-Case 1 @('no') -AsTyped
Test-That "without saved settings, a server for the current cluster gets no plan of a new one ($said)" ($said -match 'Start this script with -Save' -and $Sim.Log.Count -eq 0 -and -not (Microsoft.PowerShell.Management\Test-Path $PlanFile))
$said = New-RebuildPlan; Test-That "the VLANs of the storage are said ($said)" (Test-Screen 'must carry the VLANs 711, 712')
Test-That "a cluster that is ready stays as it is ($said)" ((Test-Screen 'Updates of the cluster: UpdateAvailable') -and (Test-Screen 'no update, no restart') -and -not (Test-Screen 'ask us before you install'))
$said = New-RebuildPlan {} { $Sim.UpdateState = 'NeedsAttention' } @('yes', 'yes', 'no'); Test-That "an update that has failed is said before the installation ($said)" ($said -match 'solve this first' -and (Test-Screen 'about its updates: NeedsAttention') -and $Sim.Log.Count -eq 0 -and -not (Microsoft.PowerShell.Management\Test-Path $PlanFile))
$said = New-RebuildPlan {} { $Sim.UpdateState = 'NeedsAttention' } @('yes', 'yes', 'yes', 'yes', '', '', '', ''); Test-That "with the word of the support it goes on ($said)" ("$said" -eq '' -and (Test-Screen 'THE CLUSTER RUNS 12.2606.1003.205'))
$said = New-RebuildPlan {} {} @('yes', 'yes', 'no'); Test-That "storage cables from node to node stop it before the installation ($said)" ($said -match 'go through a switch' -and $Sim.Log.Count -eq 0)
$said = New-RebuildPlan {} { $Sim.Intents = 'one' } @('yes', 'yes', '', '', '', ''); Test-That "storage on the management ports needs no question about cables ($said)" ("$said" -eq '' -and -not (Test-Screen 'directly to each other'))
$said = New-RebuildPlan {} { $Sim.Sbe = '4.2.2512.1514' }; Test-That "another SBE is said ($said)" ("$said" -eq '' -and (Test-Screen 'has the SBE 4.2.2512.1514'))
$said = New-RebuildPlan { $Sim.Model = 'PowerEdge R650' } { $Sim.Sbe = '' }; Test-That "without a Dell image nothing is said about the SBE ($said)" ("$said" -eq '' -and -not (Test-Screen 'SBE'))
foreach ($pair in @('AX-760', '5C7XG'), @('PowerEdge R660', '5C7XG'), @('AX-4510c', '5C7XG'), @('AX-770', '0TDCJ'), @('AX-7525', 'P59GW'), @('AX-740xd', 'F0X07'), @('PowerEdge R7600', ''), @('ProLiant', '')) {
    $link = Get-DellImage $pair[0] '12.2606.1003.205'; Test-That "the image for $($pair[0])" ($(if ($pair[1]) { $link -like "*driverid=$($pair[1])" } else { $link -eq '' })) }
Test-That 'no Dell image of 2606 for a cluster that is newer or older' ((Get-DellImage 'AX-760' '12.2610.1004.54') -eq '' -and (Get-DellImage 'AX-760' '12.2603.1002.15') -eq '')
Test-That 'builds are compared as numbers' ((Compare-Build '10.0.26100.9999' '10.0.26100.32995') -eq -1 -and (Compare-Build '10.0.26100.33438' '10.0.26100.32995') -eq 1 -and (Compare-Build '10.0.26100.32995' '10.0.26100.32995') -eq 0)

$null = New-RebuildPlan
New-After; $said = Invoke-Case 3 @('', 'yes', '')
Test-That "part 3 gives name, address, VLAN and port names back ($said)" ("$said" -eq '' -and $Sim.Name -eq 'NODE04' -and (Get-FakePort 11).Name -eq 'pNIC01' -and (Get-FakePort 11).Vlan -eq 30 -and (Get-FakePort 11).Ips -contains '10.20.30.14/24 Manual' -and (Get-FakePort 13).Name -eq 'SMB01')
New-After { $Sim.Serial = 'OTHER' }; Test-That 'another server is refused' ((Invoke-Case 3 @('', 'yes', '')) -match 'service tag is OTHER' -and $Sim.Log.Count -eq 0)
New-AfterPrepared; $null = Invoke-Case 4 @($tag); $said = Invoke-Case 5
Test-That "part 5: an older image is right ($said)" (-not (Test-Screen '^  CHECK') -and (Test-Screen 'part 6 brings it there'))
New-AfterPrepared { $Sim.Ubr = 33438 }; $null = Invoke-Case 5; Test-That 'part 5 finds a system that is too new' (Test-Screen 'CHECK +System not newer than the cluster')
New-AfterPrepared { $Sim.Ubr = 33438 }; $said = Invoke-Case 6 @('yes'); Test-That "part 6 does not register a system that is too new ($said)" ($said -match 'newer than the cluster' -and -not ($Sim.Log -match '^arc'))
New-AfterPrepared { $Sim.NoSwitch = $true }; $said = Invoke-Case 6 @('yes'); Test-That "part 6 never registers without a fixed version ($said)" ($said -match 'takes no TargetSolutionVersion' -and -not ($Sim.Log -match '^arc'))
New-AfterPrepared; $said = Invoke-Case 6 @('yes')
Test-That "the version of the cluster goes to Microsoft's command ($said)" ("$said" -eq '' -and $Sim.Log -contains 'target=12.2606.1003.205' -and ($Sim.Log -join '|') -match 'rg-oldcl eastus' -and (Test-Screen 'the same as in the cluster') -and (Test-Screen "Add-Server -Name 'NODE04' -HostIpv4 '10.20.30.14'"))
New-AfterPrepared { $Sim.UbrAfter = 33438 }; $said = Invoke-Case 6 @('yes'); Test-That "a system that became too new is said ($said)" ($said -match 'Do not run Add-Server' -and -not (Test-Screen 'NEXT: add the node'))
New-AfterPrepared { $Sim.UbrAfter = 0; $Sim.BootAfter = 'InProgress' }; $said = Invoke-Case 6 @('yes'); Test-That "an update that is not finished: no Add-Server yet ($said)" ((Test-Screen 'Do not run Add-Server yet') -and -not (Test-Screen 'NEXT: add the node'))
$Sim.Boot = 'InProgress'; $said = Invoke-Case 6 @(''); Test-That "while the update works, Enter starts nothing ($said)" (-not ($Sim.Log -match '^arc') -and (Test-Screen 'still at work') -and -not (Test-Screen 'NEXT: add the node'))
$Sim.UbrAfter = 32995; $Sim.BootAfter = 'Succeeded'; $said = Invoke-Case 6 @('yes'); Test-That "after the restart it is started once more, with the version ($said)" ($Sim.Log -contains 'target=12.2606.1003.205' -and (Test-Screen 'NEXT: add the node'))
$said = Invoke-Case 6; Test-That 'a finished node is not registered again' (-not ($Sim.Log -match '^arc') -and (Test-Screen 'NEXT: add the node'))
$Sim.Boot = 'Failed'; $Sim.BootAfter = 'Failed'; $said = Invoke-Case 6 @('yes'); Test-That "a failed registration is never called ready ($said)" ((Test-Screen 'registration says: Failed') -and (Test-Screen 'Waiting does not help') -and -not (Test-Screen 'NEXT: add the node'))
New-AfterPrepared { $Sim.UbrAfter = 0 }; $said = Invoke-Case 6 @('yes'); Test-That "a version that was not reached is said ($said)" ((Test-Screen 'Waiting does not help') -and -not (Test-Screen 'NEXT: add the node'))
New-AfterPrepared { (Get-FakePort 13).Name = 'Ethernet 3' }; $null = Invoke-Case 5; Test-That 'part 5 finds a port name that the cluster does not know' (Test-Screen 'CHECK +Port names fit the cluster +no port is called SMB01')
$said = Invoke-Case 6 @('yes'); Test-That "part 6 does not register wrong port names ($said)" ($said -match 'no port is called SMB01' -and -not ($Sim.Log -match '^arc'))
New-AfterPrepared { (Get-FakePort 11).Vlan = 0 }; $said = Invoke-Case 6 @('yes'); Test-That "part 6 does not register a wrong VLAN ($said)" ($said -match 'VLAN 0, planned is 30' -and -not ($Sim.Log -match '^arc'))
New-AfterPrepared { $Sim.ArcCommand = $false }; $null = Invoke-Case 5; Test-That 'a command that is only late asks for no other image' ((Test-Screen 'CHECK +Command for Azure Arc') -and -not (Test-Screen 'takes no TargetSolutionVersion'))
New-Before; $said = Invoke-SaveCase; Test-That "saved settings are not written over ($said)" ($said -match 'not written over')
$said = New-RebuildPlan {} {} @('yes', 'no'); Test-That "a node that was added in part is not built again this way ($said)" ($said -match 'Repair-Server')
$said = New-RebuildPlan {} { $Sim.Solution = '11.2510.1002.93' }; Test-That "a cluster on version 11 is refused before the installation ($said)" ($said -match 'Update the cluster first')
$said = New-RebuildPlan {} { $Sim.Intents = 'no' }; Test-That "without the intents of the cluster there is no plan ($said)" ($said -match 'intents of the cluster could not be read')
$null = New-RebuildPlan
New-AfterPrepared; $said = Invoke-Case 6 @('no'); Test-That 'without yes nothing is registered (rebuild)' (-not ($Sim.Log -match '^arc'))
$null = New-RebuildPlan {} { $Sim.Proxy = 'http://proxy.corp.example:8080' }
New-AfterPrepared; $null = Invoke-Case 6 @('yes'); Test-That 'the proxy exceptions name every node of the cluster' (($Sim.Log -join '|') -match 'OLDCL,10.20.30.\*,NODE01,NODE02,NODE03')
Test-That 'no line is wider than the window' (@($script:Wide | Where-Object { $_ -notmatch 'https://' }).Count -eq 0)
Remove-Saved; $null = New-Plan; New-Prepared; $null = Invoke-Case 6 @('yes'); Test-That 'a new cluster is registered as before, without a version' (-not ($Sim.Log -match '^target='))
