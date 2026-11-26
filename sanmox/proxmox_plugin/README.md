# SANtricity Proxmox Plugin (LVM over SAN)

- [SANtricity Proxmox Plugin (LVM over SAN)](#santricity-proxmox-plugin-lvm-over-san)
  - [NVMe/RoCE vs. Others](#nvmeroce-vs-others)
  - [Quick start](#quick-start)
  - [About `santricity_lvm`](#about-santricity_lvm)
  - [Architecture: "The Big LUN" Approach](#architecture-the-big-lun-approach)
  - [Installation](#installation)
    - [Workflow: Pre-provisioned (Bring Your Own LUN) for shared LVM](#workflow-pre-provisioned-bring-your-own-lun-for-shared-lvm)
    - [Workflow: single-host filesystems (ZFS, Btrfs...)](#workflow-single-host-filesystems-zfs-btrfs)
  - [Security Profile and Least-Privilege Design](#security-profile-and-least-privilege-design)


This plugin enables Proxmox VE to natively interact with SANtricity E-Series arrays in ways suitable for PVE 9 with NVMe/RoCE and supported protocols.

Get its SANtricity cousin SANmox [here](https://github.com/scaleoutsean/santricity-powershell/tree/master/sanmox).

## NVMe/RoCE vs. Others

NVMe/RoCE users should know that, although NVMe/RoCE driver is in v9.3.1, PVE still ignores NVMe/RoCE volumes: 

| PVE version | Difference |
| :------ | :----------|
| 9.3.1   | `nvme` CLI is pre-installed, but PVE scans only NVMe/TCP targets |
| 9.1, 9.2| `nvme` not pre-installed, PVE completely unaware of NVMe |

- **If you are on NVMe/RoCE**, you still have to manually configure the storage fabric for RoCE and connect to LUNs on your own, so SANmox PowerShell TUI or other method needs to be used. Then, as you use add `santricity_lvm` storage type, you **must provide the LUN EUI** as per examples below or screenshots from [this post](https://scaleoutsean.github.io/2026/11/26/promox-93-netapp-solidfire-plugin.html#disappointing-roce-support)
- If you **are not using NVMe/RoCE**, i.e. you are using one of the "supported" block protocols, set up multi-pathing, present LUNs to PVE cluster, and simply pick one of the supported options - **Shared LVM on iSCSI** or whatever you have. You can simply follow the "official" "Add Storage" wizard. You could also use `santricity_lvm` (with standard options), but there's no need to.

## Quick start

Copy the plugin to **all** PVE nodes and activate it.

```sh
mkdir - /usr/share/perl5/PVE/Storage/Custom/
chmopd +x /usr/share/perl5/PVE/Storage/Custom/SANtricityPlugin.pm
perl -c /usr/share/perl5/PVE/Storage/Custom/SANtricityPlugin.pm

systemctl restart pvedaemon pvestatd
```

If you don't see an EUI prompt in storage wizard when running with NVMe/RoCE for `santricity_lvm` storage type, clear your browser cache or reboot the PVE node.

Add shared LVM from the CLI (run this on a single PVE node only, such as the first node; Proxmox's cluster filesystem will automatically replicate the configuration to all other nodes):

```sh
pvesm add santricity_lvm my_pve_disk1 \
  --vgname my_pve_lvm1 \
  --array_serial 952103002724 \
  --shared 1 \
  --saferemove 1 \
  --content "images,rootdir" \
  --snapshot-as-volume-chain 1
```

You'll see a new entry in `/etc/pve/storage.cfg`:

```sh
santricity_lvm: my_pve_disk1
	array_serial 952419000943
	shared 1
	vgname my_pve_lvm1
	content images,rootdir
	saferemove 1
	snapshot-as-volume-chain 1
```

## About `santricity_lvm`

The initial release used a custom health-check. 

That has been removed to simplify and improve the plugin. The plugin requires no credentials of any kind. It stores metadata for SANmox and can optionally initialize a pre-provisioned NVMe-oF namespace as an LVM volume group.

On PVE 9.3 with the current SAN/LVM helpers, the plugin can also initialize an already connected NVMe-oF namespace as a volume group when adding a storage. 

This is opt-in and does not require array credentials. SANmox or another tool must still create and map the array volume, connect the nodes, and rescan. **The current SANmox automated workflow does not yet use this new option as it'd have to distinguish between NVMe/RoCE and other protocols.**

SANmox TUI requires `santricity_lvm` "to finish the job" and because SANmox is the brain, it knows *which* SANtricity systems and datastores are being used, which means SANmox can perform maintenance, management and monitoring actions without prompting user to identify SANtricity-based LVM datastores or arrays.

## Architecture: "The Big LUN" Approach

This plugin extends Proxmox's native `LVMPlugin`. 

Instead of creating dozens or hundreds of individual LUNs directly on the array (which can hit scaling limits and complex failover dependencies), an administrator provisions large SANtricity volumes backed by DDPs. These "Big LUNs" are mapped to the PVE Host Group (PVE Datacenter).

The administrator creates the volume group beforehand or explicitly opts in to initialization when adding the plugin storage. Proxmox can then provision VM disks as LVM logical volumes, optionally using snapshot backing chains.

At the same time - thanks to experimental snapshot support on LVM in PVE 9 - this also eliminates the need for storage snapshots which, while supported and available, add little to no value to PVE with shared LVM datastores.

## Installation

Copy `SANtricityPlugin.pm` to `/usr/share/perl5/PVE/Storage/Custom/SANtricityPlugin.pm` on **all** Proxmox nodes and make it executable with `chmod +x`. If you use SANmox, simply answer "yes" when asked whether to deploy this to Proxmox nodes during the initial configuration wizard and SANmox will automatically handle SCP, making the directory, injecting the plugin, and restarting the daemons across your entire cluster.

As you consume E-Series LUNs, register them using the plugin via the usual `pvesm` command or API calls, which uses `santricity_lvm` to register datastores and stores LVM configuration in Proxmox Datacenter storage config (`/etc/pve/storage.cfg`).

### Workflow: Pre-provisioned (Bring Your Own LUN) for shared LVM

Rather than aggressively hijacking the Proxmox UI or automatically provisioning storage upon plugin addition, this plugin relies on a **"Bring Your Own LUN"** approach.

Admins pre-provision the base SANtricity volume and configure the local Volume Group (`vgcreate`). The plugin then attaches to this VG via Proxmox's native LVM engine, "tagging" LVM datastore with SANtricity system details. 

Alternatively, explicitly select an already connected namespace by its stable `eui.*` identifier and enable initialization when creating the storage. The plugin initializes it on the node handling the add request, using Proxmox's guarded SAN/LVM creation helper; it does not initialize on every node. The namespace must be a recognized SAN device using native NVMe multipath. The
option is available in the custom plugin dialog and through the PVE API.

```sh
# Replace the example EUI, serial and names with values for your unused LUN.
pvesm add santricity_lvm my_pve_disk1 \
  --vgname my_pve_lvm1 \
  --array_serial YOUR_ARRAY_SERIAL \
  --shared 1 \
  --content images,rootdir \
  --santricity_namespace_eui eui.0123456789abcdef0123456789abcdef \
  --santricity_initialize 1
```

Where do you get the EUI? Use `ls /dev/disk/by-id`. For SANtricity serial: `nvme list`.

**Initialization writes LVM metadata to the selected LUN.** Verify its EUI and confirm that the LUN is unused on every host before proceeding. Proxmox checks local signatures, active users, and storage references, but it cannot prove that another host or an external system is not using the LUN. A failed storage add can leave a newly created PV or VG behind; inspect before retrying.

Run the add request on a node where the namespace is already visible and, if `nodes` is set, included in that list. Without `santricity_initialize`, the existing pre-created-VG workflow is unchanged. This initialization path needs the SAN/LVM helpers in PVE 9.3; it does not connect or rescan namespaces.

This is the lowest-risk approach: it prevents PVE upgrades from breaking custom UI patches and doesn't require any array credentials. Terraform recipes for creating these foundational LUNs (for both shared LVM and single-host ZFS/Btrfs) are provided alongside the plugin.

```sh
pvesm add santricity_lvm my_pve_disk1 \
  --vgname my_pve_lvm1 \
  --array_serial 952103002724 \
  --shared 1 \
  --saferemove 1 \
  --content "images,rootdir" \
  --snapshot-as-volume-chain 1

```

There are several basic decisions to make on how you want to use LUNs:

- `shared` - mandatory for LVMs on shared storage that need to be able to failover (i.e. be used from another host)
- `saferemove` - whether to perform VM/CT disk wipe after un-allocation, it's recommended to enable
- `content` - images and rootdir are common choices, both are recommended 
- `snapshot-as-volume-chain` is a new PVE tech preview feature, recommended to enable as it enables VM snapshots and improved backup

You may get your array's serial number with:

```sh
curl -ks -X GET 'https://USER:PASS@CONTROLLER:8443/devmgr/v2/storage-systems/1' | jq .chassisSerialNumber
```

### Workflow: single-host filesystems (ZFS, Btrfs...)

Instead of mapping the same LUN to multiple hosts (HA pairs or entire PVE datacenter) and creating LVMs on shared storage, this approach creates LUNs in same-sized pairs and maps each to dedicated individual PVE host. Filesystem-level replication must be used to provide HA for data access.

These hosts essentially use E-Series as DAS. If filesystem compression is enabled (ZFS, Btrfs), replication can be set up between pairs of hosts, and overall space utilization will still be lower thanks to savings from filesystem compression.

This is useful for high-churn data stores, especially where VMs or CTs are cloned or deleted many times, and application workload is lighter than VM/CT workload.

This workflow works the same way (with the difference that each LUN is mapped to just one host) and can be easily set up with any SANtricity client or Terraform Provider, so shared LVM plugin does not need be used for that. Map E-Series devices to the host, and ensure the host accesses it on boot. All SANtricity clients (Terraform Provider, Go, PowerShell, Python) can automate this.

In the case of unplanned host failure, its LUN(s) can be mapped to a new (replacement) host, which can be done in seconds from SANtricity UI or in a Terraform Provider SANtricity workflow which has host replacement documented.

## Security Profile and Least-Privilege Design

This plugin uses a "Bring Your Own LUN" architecture rather than provisioning array volumes. Opt-in LVM initialization writes to the selected LUN, so its identity and use across hosts must be verified before adding the storage.

By design, **zero** array API credentials are kept on the Proxmox nodes. The plugin stores routing metadata such as `array_serial`; a compromised PVE host can still damage LUNs presented to it.

Because the storage lifecycle is offloaded to your pre-configured Proxmox Logical Volume loops, external TUIs, or Terraform CI/CD pipelines, the Proxmox environment never needs dangerous Admin, Storage, or even Read-Only provisioning bindings sent across the hypervisor management plane.

Proxmox simply utilizes native LVM I/O paths for health checks, offloading rich analytics and management to air-gapped external tooling that can safely utilize the metadata bridges defined in this plugin. 
