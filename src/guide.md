# Azure Local: prepare the next node

You run an Azure Local cluster. Another server, with a fresh installation of Azure Local, becomes the first node of a **new** cluster. This script reads how a node of your current cluster is built, and prepares the new node by it: computer name, names of the network ports, address, VLAN, DNS, time, empty data drives, and the registration with Azure Arc. After that, you deploy the new cluster in the Azure portal as a cluster of one node. Your VMs move later.

The same script also helps with a server that goes back into your **current** cluster: [install a node again and add it to the current cluster](#install-a-node-again-and-add-it-to-the-current-cluster).

{{only readme}}
**Download** [the script, AzLocal-NextNode.ps1]({{release}}/AzLocal-NextNode.ps1), and [this guide as one web page]({{release}}/Azure-Local-Next-Node.html) for reading it offline.
{{end}}
{{only html}}
**Download the script:** [AzLocal-NextNode.ps1]({{release}}/AzLocal-NextNode.ps1) from [GitHub]({{repo}}). If you cannot download it, the whole script also stands [at the end of this page](#the-whole-script).
{{end}}

## Install a node again and add it to the current cluster

Use this way when `Add-Server` stops with "All cluster nodes must run the same OS version as the orchestrator", because the server that you want to add has a newer system than the cluster. The system is installed again, and the registration with Azure Arc then brings it to exactly the version of the cluster.

**Why this happens.** The images of Azure Local from 2606 to 2610, from Microsoft and from Dell (June 2026), all start with the system 26100.32230. The registration with Azure Arc installs one update on top. Without a fixed version, that can be a newer one than your cluster has. So the update itself cannot be left out, but its version can be fixed: part 6 passes the version of your cluster to the command of Microsoft (`TargetSolutionVersion`).

**This way is only for a server that is not a member of the cluster.** A node that is a member is repaired with `Repair-Server`. The script refuses it.

**The current cluster gets no update and no restart.** It keeps its version, and only the new server is updated. Two things can still mean work on the current nodes, so part 1 looks at them before anything is installed: an update of the cluster that is running or has failed, and storage ports that are connected directly from node to node. Nobody should start an update on the cluster until the new server is added. After that, data is spread onto its drives in the background. This can take days, so start at a quiet time.

1. **Save the old settings.** Open PowerShell as Administrator on the server that will be installed again. These lines get the script and save the name, address, VLAN, DNS, proxy, time, network ports, drivers and service tag in `NextNode-Saved.json`. They change nothing else. If the server has no way to GitHub, download the file on another PC and copy it to `C:\AzLocal`.

```
New-Item -ItemType Directory -Path C:\AzLocal -Force
Invoke-WebRequest -UseBasicParsing {{release}}/AzLocal-NextNode.ps1 -OutFile C:\AzLocal\AzLocal-NextNode.ps1
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Save
```

If the server is installed again already, give it its old computer name, its old address and the gateway first, restart it, and save after that. Part 1 then takes the names of the ports from the cluster.

2. **Copy the folder `C:\AzLocal` to a node of the current cluster now.** The new installation erases it on the server. Put the name of your node and your domain into these lines, and enter them one after the other. The first one asks for the password:

```
net use \\NODE01\c$ * /user:DOMAIN\administrator
robocopy C:\AzLocal \\NODE01\c$\AzLocal
```

3. **Run part 1 on that node of the cluster.** It must say "Saved settings were found" with the name of the server. When it asks about a NEW cluster instead, the file of step 1 is missing there. It asks whether this server is meant, whether every earlier `Add-Server` has stopped at the checks, before it added anything, and whether the storage ports go through a switch. When the server had been added in part, stop here: Microsoft repairs it with `Repair-Server`. Part 1 then reads the version of the cluster, and asks for the place in Azure: Enter takes that of the cluster. At the end it shows the version and the right image for the model of the server.

```
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 1
```

4. **Delete the old entry of this server in the Azure portal** (type *Machine - Azure Arc*), and only this one. If part 1 has named an old computer account in the domain, let the administrator of the domain look at it now.
5. **Install the image** through the iDRAC on the system drive. Do not run Windows Update, and do not join the domain.
6. **Give the node its network, copy the folder back, and run parts 2 to 6.** Part 1 shows the lines. Part 3 runs at the console and restarts once. **Part 4 erases all data drives of this server.** It takes no plan that is older than a day: then run part 1 again and copy the folder again. Part 6 restarts the server for the update. Start part 6 again after it: it says when the system is the same as in the cluster.
7. **Give the server its rights in Azure:** *Azure Stack HCI Device Management Role*, *Connected InfraVMs* and *Key Vault Secrets User*, at the same places as the other nodes have them.
8. **Add the server.** Run this on a node of the cluster, signed in with the deployment account, with your name and address. The window asks for the local administrator of the new server:

```
Add-Server -Name 'NODE03' -HostIpv4 '10.0.0.13' -LocalAdminCredential (Get-Credential)
```

9. **Wait for the end.** `Start-MonitoringActionplanInstanceToComplete -ActionPlanInstanceID <number>` follows the operation. After it, `Get-VirtualDisk | Get-StorageJob` shows nothing when the storage is ready, which can take days. If your cluster has storage addresses of its own, set those of the new server by hand.

If an earlier `Add-Server` has stopped at the checks, before it added anything, `Add-Server -Rerun` goes on with it. If it had added the server in part, it is repaired with `Repair-Server` ([Microsoft's table](https://learn.microsoft.com/en-us/azure/azure-local/manage/add-server#recovery-scenarios)).

| Servers | Image of Dell for clusters on 12.2604.1003 to 12.2609.1003 with Dell SBE 5.0.2606 |
|---|---|
| AX-670, AX-770, PowerEdge R670, R770 | [0TDCJ](https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=0TDCJ) |
| AX-660, AX-760, AX-4510c, AX-4520c, APEX MC models, PowerEdge R660, R760 | [5C7XG](https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=5C7XG) |
| AX-650, AX-750 | [W2JYX](https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=W2JYX) |
| AX-6515, AX-7525 | [P59GW](https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=P59GW) |
| AX-640, AX-740xd | [F0X07](https://www.dell.com/support/home/en-us/drivers/driversdetails?driverid=F0X07) |

The table is from [Dell's page on its images](https://dell.github.io/azurestack-docs/docs/hci/supportmatrix/2606/goldenimages/). PowerEdge servers need Dell Private Cloud for it. The image holds the drivers of Dell. Compare the firmware with [Dell's support matrix](https://dell.github.io/azurestack-docs/docs/hci/supportmatrix/2606/) yourself.

**Drivers without the image of Dell.** If you install the image of Microsoft, or if part 5 names a device without a driver, take [Dell-Drivers.ps1]({{release}}/Dell-Drivers.ps1) and [dell-drivers.csv]({{release}}/dell-drivers.csv) into one folder. The list covers AX-640, 740xd, 650, 750, 6515, 7525, 660 and 760, the same PowerEdge models, and APEX MC-660 and MC-760. The first line runs on a PC with internet. Then copy the whole folder, with `drivers` in it, to the server and run the others there:

```
powershell -ExecutionPolicy Bypass -File .\Dell-Drivers.ps1 -Download -Model 'AX-650'
powershell -ExecutionPolicy Bypass -File .\Dell-Drivers.ps1 -Check
powershell -ExecutionPolicy Bypass -File .\Dell-Drivers.ps1 -Install
```

After new network drivers, run part 3 again and then part 5, both before part 6: the ports must have the names that the cluster knows, and after the registration they cannot be changed.

**Two nodes that become three** need a storage network with a switch. A cluster of two nodes whose storage ports are connected directly cannot take a third node. The storage ports of the new server go into the same switch, and their switch ports carry the same storage VLANs as those of the current nodes.

## The six parts

| Part | What it does | Where you run it | What it changes | Takes about |
|---|---|---|---|---|
| [1](#part-1-read-the-current-cluster-and-write-the-plan) | Reads the current cluster and writes the plan | One node of the current cluster | Nothing. It writes files | 5 minutes |
| [2](#part-2-look-at-the-new-node) | Looks at the new node | The new node | Nothing | 1 minute |
| [3](#part-3-set-the-names-the-address-and-the-basic-settings) | Sets the names, the address, VLAN, DNS and time | The new node, at its console | The new node. It restarts once | 10 minutes |
| [4](#part-4-wipe-the-data-drives-and-the-old-cluster-configuration-on-them) | Wipes the data drives | The new node | **Erases the data drives for good** | 5 minutes |
| [5](#part-5-check-that-the-node-is-ready-for-azure) | Checks that the node is ready for Azure | The new node | Nothing | 1 minute |
| [6](#part-6-register-the-node-with-azure-arc) | Registers the node with Azure Arc | The new node | Registers the node in Azure | 15 minutes, or an hour when an update comes first |

No part changes your current cluster, and its VMs keep running.

You start every part on its own. Each part first says what it is for and what it changes, and it asks before it changes anything. You can stop after any part and go on later. You can also start any part again: what is right already stays as it is.

## Before you start

These points are for the first node of a **new** cluster. For a server that goes back into the current cluster, see [the section above](#install-a-node-again-and-add-it-to-the-current-cluster): it keeps its old name and address, needs no other free addresses, and must match the drives of the current nodes.

- **The current cluster is healthy.** All its volumes are online, and you have a backup of its VMs.
- **The new node is out of the current cluster.** If this server was one of its nodes, remove it from the cluster first. Then install Azure Local fresh on it (24H2 or newer, build 26100 or newer), with the drivers and the firmware of the maker of the server.
- **Its data drives fit a cluster of one node.** It has at least two data drives, all of one type, SSD or NVMe, each of 500 GB or more. A cluster of one node takes no hard disks and no mix of types ([Microsoft's requirements](https://learn.microsoft.com/en-us/azure/azure-local/concepts/system-requirements-23h2?view=azloc-2611)). If your node has other drives, please ask us before you start.
- **You can sign in** to a node of the current cluster as a domain administrator, and to the new node as its local Administrator. The local password needs 14 or more characters, with capital letters, small letters, digits and signs, because the deployment asks for it.
- **You can see the console of the new node** (iDRAC, iLO, or a screen and keyboard). Part 3 changes its address, and that cuts off a remote session.
- **You have a free computer name and free addresses** in the management network: one for the new node, and six in a row for the new cluster. Take none from the range that was reserved for your current cluster when it was deployed: some of those addresses do not answer, so they only look free. Do not use the old name of this server again: your domain and Azure still know it.
- **Somebody can sign in to Azure for part 6:** an Owner of the resource group, or a person who has the roles *Azure Connected Machine Onboarding* and *Azure Connected Machine Resource Administrator* on it ([Microsoft's page on the rights](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deployment-arc-register-server-permissions?view=azloc-2611)).
- **The new node can reach Azure** on the ports 443 and 80, directly or through a proxy ([Microsoft's list of addresses](https://learn.microsoft.com/en-us/azure/azure-local/concepts/firewall-requirements?view=azloc-2611)).

The script never asks for a password, and no file that it writes holds one. It sends nothing to us. It talks to your own servers. Part 5 also tests whether the new node can reach Azure, and part 6 registers it there.

## Bring the script to the current cluster

1. On any PC, download [AzLocal-NextNode.ps1]({{release}}/AzLocal-NextNode.ps1).
2. On one node of the current cluster, make the folder `C:\AzLocal` and copy the file into it. From your PC, Explorer opens the disk of the node under `\\NODE01\c$`, with the name of your node instead of NODE01.
3. Sign in to this node at its console or with Remote Desktop, and open PowerShell as Administrator. If the menu SConfig opens, choose 15. A PowerShell session over the network (`Enter-PSSession`) does not work: it passes no keys on to the script.

You do not have to bring the script to the new node yourself. At its end, part 1 shows the lines that do it.

Every part starts with the same line. Only the number at the end changes. Without a number, the script shows the list of its parts and does nothing else. The words `-ExecutionPolicy Bypass` hold for this one start only and change no setting of the server.

## Part 1: Read the current cluster and write the plan

{{kind read}}

| | |
|---|---|
| **Purpose** | What the new node needs to know is already set up in your current cluster: network, VLAN, port names, DNS, time, virtual switch, Azure. Part 1 reads it, so that nobody has to copy it by hand. It asks for the few values that are new. The result is the plan, and all other parts work with it. |
| **Run it on** | One node of the current cluster, signed in as a domain administrator |
| **What it changes** | Nothing in the cluster. It writes three files into `C:\AzLocal`: the plan, the values for the Azure portal, and a log |
| **Way back** | Not needed |

```powershell
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 1
```

It asks these questions. Enter takes the value in the brackets. When you run part 1 again, the brackets hold the answers that you gave the last time.

| Question | What to answer |
|---|---|
| Will the new node be the first one of a NEW cluster? | yes. A server that goes back into the current cluster needs its [saved settings](#install-a-node-again-and-add-it-to-the-current-cluster) first, and part 1 stops here |
| Computer name of the new node | A free name of up to 15 letters, digits and hyphens. The script proposes the next one in your row, and asks the domain whether it is free |
| Fixed address of the new node | A free address in the management network. The script looks whether a computer answers there. When that is the new node itself, because it has this address already, type yes |
| VLAN tag of the management network | Enter, unless the switch ports of the new node are set up in another way |
| Name of the new cluster | The name that you will use in the portal. Enter leaves it open. If the new node uses a proxy, part 6 needs this name |
| First of 6 free addresses in a row | The new cluster needs six addresses of its own, and none from the range of the current cluster. Keep them free for it. Enter leaves it open |
| Azure tenant, subscription and region | The first time, the brackets hold those of the current cluster |
| Resource group for the NEW cluster | A group of its own keeps the new cluster and the current one apart in Azure. The registration makes it when it does not exist. If the person of part 6 has rights on this one group only, make the group in the portal first |
| Proxy to the internet | Enter, unless the new node goes out another way |

{{screen 1}}

**Read the yellow NOTE lines.** They name what needs your decision, such as a volume that is not online.

**Go on when** it says "Part 1 is done". Then go to the console of the new node and enter the lines that stand under NEXT, one after the other. They give the new node its first network and bring the folder over:

1. `Get-NetAdapter -Physical` shows the network ports. Take the one that is cabled to your management network. Its status is Up.
2. `Set-NetAdapter` sets the VLAN tag. The line is only shown when your network has one.
3. `New-NetIPAddress` gives this port the planned address. If the new node reaches the current cluster already, leave out these first three lines.
4. `net use` opens the disk of the current node. Windows asks for the password of your administrator.
5. `robocopy` copies the folder with the script and the plan.

{{code 1}}

## Part 2: Look at the new node

{{kind read}}

| | |
|---|---|
| **Purpose** | Before anything is changed, you see whether this is the right server, which of its network ports belongs to which port of a current node, what part 3 will set, and what is still on the drives. The script finds the matching port by the card and its place in the server, whatever its name is. |
| **Run it on** | The new node |
| **What it changes** | Nothing |
| **Way back** | Not needed |

```powershell
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 2
```

{{screen 2}}

**Check three things yourself:**

1. **Is this the right server?** Compare the service tag with the label on the server or with its iDRAC.
2. **Do the ports fit your cables?** Each line shows a port, its planned name, what it will carry, its speed and its hardware address.
3. **Are these the drives that you expect?** Part 4 erases them.

**Stop when** it says that this server is not the new node. This is a safety lock: a server that belongs to a domain or a cluster, or that holds VMs, is refused by all parts from 2 to 6.

**Go on when** all three are right.

{{code 2}}

## Part 3: Set the names, the address and the basic settings

{{kind change}}

| | |
|---|---|
| **Purpose** | Azure takes over the name and the network of the node as they are when it is registered, and they cannot be changed afterwards. So they are set first. The network ports get the same names as in your current nodes, so that both clusters are built alike. |
| **Run it on** | The new node, at its console. In a PowerShell session over the network the script refuses to run, because the new address would cut it off half way |
| **What it changes** | Computer name, names of the network ports, VLAN, fixed address, gateway, DNS servers, time zone and time servers. DHCP goes off, and PowerShell remoting goes on. Windows Update no longer installs by itself, because Azure Local gets its updates through Azure. The node restarts once |
| **Way back** | Run part 1 again with other answers, copy the folder to the new node again, and run part 3 again. This works until part 6 |

```powershell
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 3
```

It asks three times:

1. **The number of the port that gets the address.** Enter takes the port that the script has found.
2. **The word yes**, after it has shown every setting as it is now and as it will be. Any other answer changes nothing.
3. **Enter** for the restart.

{{screen 3}}

**Go on when** the node has restarted and you have signed in again.

{{code 3}}

## Part 4: Wipe the data drives and the old cluster configuration on them

{{kind erase}}

| | |
|---|---|
| **Purpose** | The data drives were part of a cluster. Each of them still carries a piece of its storage pool, of its configuration and of its data. A new cluster takes empty drives only. |
| **Run it on** | The new node |
| **What it changes** | **It erases every data drive of this server.** It does not touch the drive of the operating system, USB drives, or disks of a SAN over iSCSI or Fibre Channel. If a storage system is connected to this server with SAS cables, disconnect it first: its disks look like drives of the server |
| **Way back** | **None.** What was on these drives is gone |

**Make sure that you have a backup of the VMs of your current cluster before you start this part.**

```powershell
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 4
```

It shows the drives and what is on them. It starts only after you have typed the service tag of the new node. Then it removes the old storage pool, resets every data drive and clears all partitions.

It erases nothing when

- this server is not the new node of the plan, belongs to a domain or a cluster, or holds VMs,
- a volume of the current cluster was not online when part 1 read it, because its data may still need these drives,
- the plan is older than 24 hours; then run part 1 again and copy the folder again,
- Windows cannot tell what kind of drive one of them is, because it may belong to a storage system outside of this server,
- the service tag that you type is not the one of this server.

{{screen 4}}

**Go on when** it says that all data drives are empty. If it names a drive that is not free yet, restart the node and run part 4 again.

This makes the drives ready for a new cluster. It is no certified erasure for drives that leave your company.

{{code 4}}

## Part 5: Check that the node is ready for Azure

{{kind read}}

| | |
|---|---|
| **Purpose** | The portal checks the node again at the deployment. What shows here is repaired in minutes. In the portal, it costs you a failed deployment. |
| **Run it on** | The new node |
| **What it changes** | Nothing. It writes the result into `C:\AzLocal\NextNode-Result.txt` |
| **Way back** | Not needed |

```powershell
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 5
```

{{screen 5}}

**Go on when** every line says OK. Under a line with CHECK stands what to do. Repair it, and run part 5 again. One line may stay open: "System drive is a mirror" goes by the name of the drive only. When you know that the system lies on two mirrored drives, go on.

{{code 5}}

## Part 6: Register the node with Azure Arc

{{kind azure}}

| | |
|---|---|
| **Purpose** | The registration makes the node visible in your Azure subscription. The portal picks it from there when you deploy the cluster. |
| **Run it on** | The new node |
| **What it changes** | It registers the node in the resource group of the plan, with Microsoft's own command. That command may install an update first and restart the node |
| **Way back** | Only a new installation of the operating system undoes it. So look at the name, the address, the subscription and the resource group once more before you type yes |

```powershell
powershell -ExecutionPolicy Bypass -File C:\AzLocal\AzLocal-NextNode.ps1 -Part 6
```

The person with the rights in Azure does not have to be at the server. The command shows a web address and a code. This person opens the address on any PC, types the code, and signs in there.

{{screen 6}}

**Go on when** it says that the node is registered with Azure Arc and connected, and names the resource group of your plan. If an update was installed and the node has restarted, sign in again and start part 6 once more.

{{code 6}}

## Next: deploy the new cluster in the Azure portal

1. **Prepare Active Directory.** The deployment needs an organizational unit (OU) of its own and a deployment account. A domain administrator makes both with these two commands of Microsoft, on a computer of the domain. The name of the account has at most 20 characters, and its password at least 14.
2. **Deploy the cluster in the portal** with the values from `C:\AzLocal\NextNode-Portal-Values.txt`. The file lists them page by page.
3. **Take the same network intents with the same names as in the current cluster.** The virtual switch gets its name from the intent. When the name is the same, your VMs find their switch on the new cluster and can move without a change.
4. **If more nodes will join later**, choose the network layout that the larger cluster will have, already now for the first node.

```powershell
Install-Module AsHciADArtifactsPreCreationTool -Repository PSGallery -Force
New-HciAdObjectsPreCreation -AzureStackLCMUserCredential (Get-Credential) -AsHciOUName "OU=HCI-CL02,DC=corp,DC=example"
```

{{portal-values}}

Microsoft's pages for this step: [Active Directory](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deployment-prep-active-directory?view=azloc-2611), [network planning](https://learn.microsoft.com/en-us/azure/azure-local/plan/cloud-deployment-network-considerations?view=azloc-2611), [deployment in the portal](https://learn.microsoft.com/en-us/azure/azure-local/deploy/deploy-via-portal?view=azloc-2611).

## If something goes wrong

A line that begins with STOP says why a part has ended. It changes nothing after that point, and you can start the part again.

| What you see | What to do |
|---|---|
| "running scripts is disabled" or "is not digitally signed" | A group policy of your domain decides which scripts may run. Ask the person who looks after these policies |
| "#requires statement for running as Administrator" | Open PowerShell as Administrator |
| STOP: there is no plan in C:\AzLocal | The folder was not copied to the new node. Enter the lines that part 1 showed under NEXT |
| STOP: this server is not the new node, or it is not ready | A safety lock. The text names the reason, for example that the server still belongs to a domain. Nothing was changed |
| STOP: this window passes no keys on to the script | You are in a PowerShell session over the network. Sign in at the console of the server or with Remote Desktop, and start the part there |
| STOP: this server is registered with Azure Arc already | A safety lock. After part 6, the name and the network must stay as they are. Look whether the right plan was copied to this server. When only DHCP is still on at a port, no new installation is needed: part 5 shows the command that switches it off |
| STOP: another computer answers at the address | The planned address is in use. Run part 1 again, choose another address, and copy the folder again |
| After part 3, the node has no network | The address is on the wrong port, or the VLAN is wrong. Run part 3 again at the console and choose another port. For another VLAN, begin with part 1 |
| STOP: no drive was erased | A safety lock of part 4. The text names the reason |
| The server is not connected yet | Wait ten minutes and run part 6 again. If it stays so, run `Collect-ArcBootstrapSupportLogs` and send us its file |

## Send us the result

Please send us the two files `NextNode-Portal-Values.txt` and `NextNode-Result.txt` from the folder `C:\AzLocal` of the new node. If a part has stopped and you cannot solve it, send us the whole folder: its log holds everything that was shown on the screen.

"Us" is the team that gave you this script. The files hold names, addresses and serial numbers of your servers, but no password. Please do not put them into a public issue on GitHub.

## What was tested

- All six parts run against a made-up server in {{tests}} automatic checks, among them every safety lock.
- Parts 1 to 5 ran on two virtual machines with a real Azure Local system (build 26100), and every change was made for real: the computer name, port names that had to be swapped, a VLAN tag, the address, a port that was chosen wrongly and corrected in a second run, the restart, and the wipe of four drives that carried the storage pool of another cluster. Part 1 ran there under an enforced Application Control policy, as current clusters have it.
- The reads of part 1 ran on a node of a real cluster of two physical servers.
- Parts 2 to 6 ran at the iDRAC console of a physical server that was prepared and registered already. They recognised that, and changed nothing. With a plan for another resource group, part 6 stopped.
- The way for a node that is installed again ran against the made-up server only, not yet on a real one. The Windows commands and parameters in both scripts were compared with Microsoft's list for Windows PowerShell 5.1. The download of `Dell-Drivers.ps1` was tried for real; its check and its installation were not.
- **Not tested yet:** a new registration by part 6 up to the end, and, on a physical server, new port names and a VLAN. For part 6, the command of Microsoft and all its parameters were compared with the real system.

{{only readme}}
## In this repository

| File | What it is |
|---|---|
| `AzLocal-NextNode.ps1` | The script, one file. It is built from `src/` |
| `Azure-Local-Next-Node.html` | This guide as one web page, with the script inside |
| `Dell-Drivers.ps1`, `dell-drivers.csv` | Gets the drivers of Dell's support matrix 2606 and installs those that fit |
| `src/` | The parts of the script, the text of this guide (`guide.md`), and the example screens |
| `build.py` | Builds the script, this page and the web page: `python build.py`. With `--check` it only compares |
| `tests/standin.ps1` | The automatic checks: `powershell -ExecutionPolicy Bypass -File tests\standin.ps1`. They change nothing on your computer |

License: [MIT](LICENSE). The script comes without any warranty.
{{end}}
{{only html}}
## The whole script

This is the same file as on GitHub. Use it when you cannot download the file: press the button, paste the text into Notepad, and save it as `AzLocal-NextNode.ps1` with the file type "All files".

{{script}}

Version {{version}}, {{date}}. License: MIT. The script comes without any warranty.
{{end}}
