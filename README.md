# vmxnet3-packet-loss-toolkit

Read-only scripts to find where packets are dropped for VMware VMs that use VMXNET3: in the physical uplink, in the virtual switch, or in the VM's own receive ring.

Written while investigating packet loss ("Packets Received Discarded") on Exchange servers. The cause turned out to be VMXNET3 Rx ring and buffer values left at their defaults inside Windows, not the network. All scripts only read; none of them change any setting.

## Scripts, in the order to run them

| Step | Script | Runs on | What to look at |
| --- | --- | --- | --- |
| 1. vCenter | `Collect-ExchNetVMware.ps1` | PowerCLI, against vCenter | `02_vnic_dropped_summary.csv`: Total and MaxPer20s per vNIC |
| 2. Physical uplink | `Exc-Uplink.ps1` | PowerCLI, against vCenter | The result message on screen and `uplink_delta.csv` |
| 3. VMXNET3 ring | `vmxnet3-ring-check.sh` | ESXi shell (SSH) | `1st ring size`, `ring is full`, `running out of buffers` |

Step 1 shows whether and when vNICs drop packets. Step 2 rules the physical uplink in or out. Step 3 shows whether the drops happen in the VM's own receive ring.

## Usage

```powershell
Connect-VIServer vcenter.domain.local

# Step 1: vCenter-side data; try a single VM first
.\Collect-ExchNetVMware.ps1 -VMName 'EXC01'
.\Collect-ExchNetVMware.ps1 -VMName 'EXC*' -Cluster 'PROD'

# Step 2: uplink counters, two measurements 10 minutes apart (-Minutes 2 for a quick test)
.\Exc-Uplink.ps1 -VMHost 'esxi01','esxi02' -VDSwitch 'DVS-PROD'
```

```sh
# Step 3: on each ESXi host, over SSH
sh vmxnet3-ring-check.sh EXC
```

## Reading the results

- Uplink drops and errors at 0, but `1st ring is full` or `running out of buffers` above 0 on the VM: the receive ring inside the guest is too small for traffic bursts.
- Fix (inside Windows, VMXNET3 adapter > Advanced): Rx Ring #1 Size and Rx Ring #2 Size to 4096, Small Rx Buffers and Large Rx Buffers to 8192. Ring #2 matters even with MTU 1500 when Recv Segment Coalescing is enabled.
- The change resets the NIC for a few seconds: do it in a maintenance window, one node at a time, from the vSphere console.
- If the rings no longer fill but `running out of buffers` still grows, check the VM's CPU Ready and Co-Stop.

## Notes

- The scripts are written without non-ASCII characters on purpose: Windows PowerShell 5.1 reads UTF-8 files without a BOM as ANSI, which breaks strings.
- Comments and messages in the scripts are in Turkish.
- Reference: [Packet loss in the guest OS using VMXNET3 in ESXi (Broadcom KB 324556)](https://knowledge.broadcom.com/external/article/324556/packet-loss-in-the-guest-os-using-vmxnet.html)

## License

MIT
