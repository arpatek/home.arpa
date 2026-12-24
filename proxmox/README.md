# Proxmox

## Host

|              |                                        |
| ------------ | -------------------------------------- |
| Hardware     | ASUS PN51 Mini PC                      |
| CPU          | AMD Ryzen 7 (8 cores / 16 threads)     |
| RAM          | 32GB                                   |
| Storage      | WD Black 2TB M.2 SSD, WD Red SA500 500GB SATA SSD |
| OS           | Proxmox VE 9.3.1 (Debian 13 Trixie)    |
| Kernel       | 7.0.14-36-pve                          |
| IP           | 10.33.111.44                           |
| Hostname     | blackwall.home.arpa                      |

## Overview

Proxmox VE hypervisor for the Linux learning lab: RHCSA practice on RHEL 10 x86_64 VMs.
It is the lab's only x86_64 machine, the architecture the exam runs on; the UTM VMs on darwin are aarch64.
Reinstalled 2026-12-23. The VMs that ran the old lab (FreeIPA, Gitea, monitoring, k3s) were dismantled on 2026-12-16 and don't come back here.
Single-node deployment — no cluster, no HA.
All VMs run on a single LVM thin pool (`local-lvm`) on the primary drive.

## Storage

| Pool        | Type     | Total    | Backing                    | Content           | Notes                                     |
| ----------- | -------- | -------- | -------------------------- | ----------------- | ----------------------------------------- |
| `local`     | dir      | 98GB     | WD Black 2TB M.2           | `vztmpl,snippets` | Container templates, cloud-init snippets  |
| `local-lvm` | lvmthin  | 1.79TB   | WD Black 2TB M.2           | `images,rootdir`  | All VM disks                              |
| `backup`    | dir      | 479GB    | WD Red SA500 500GB SSD     | `backup`          | vzdump target at `/mnt/backup`, separate drive |
| `stor`      | cifs     | 239GB    | `//edgerunner/stor` (SMB)  | `iso`             | ISO library; reads `x86_64/` only         |

All VM disks use `local-lvm`.
ISOs come only from `stor`, and neither ISOs nor backups can land on the system disk.
LVM thin provisioning means storage is allocated on write, not upfront.
Snapshots and `discard=on` (TRIM) are supported.

## Backups

No backup job is configured on the new install.
`backup` still holds the old lab's last vzdumps (VMs 100–105, October 2026, 65GB) until they are deleted from the UI.

## Network

|          | `vmbr0`                      | `labnet` (SDN zone `lab`)                                  |
| -------- | ---------------------------- | ---------------------------------------------------------- |
| Subnet   | `10.33.111.0/24`             | `10.33.200.0/24`                                           |
| Gateway  | `10.33.111.1`                | `10.33.200.1` (blackwall), SNAT out `vmbr0`                |
| DHCP     | none, host is static         | dnsmasq on blackwall, `.100–.199`, IPAM-registered MACs only |
| DNS      | Pi-hole                      | `10.33.111.141` (Pi-hole on netrunner)                     |
| Members  | the host, `10.33.111.44`     | lab VMs                                                    |

Lab VMs attach to `labnet`, never to `vmbr0`.
Reach them through the host with `ProxyJump blackwall`, from darwin or over WireGuard.

## VM inventory

None since the 2026-12-23 reinstall.
The first build is a RHEL 10 GOLD VM on `labnet`, cloned for practice. List VMs here as they are built.

## Repository layout

```
proxmox/
├── README.md                   # this file — host info and VM inventory
├── provision-k3s.sh            # k3s VM provisioning (old lab; no k3s on this install)
└── docs/
    ├── architecture.md         # KVM/QEMU stack, storage backends, bridge networking
    ├── decisions.md            # Proxmox vs XCP-ng, storage layout, ISO storage, lab network
    ├── gotchas.md              # enterprise repo, ISO listing, SDN dnsmasq and DHCP
    └── upgrading.md            # package and major version upgrade procedures
```

## Useful commands

Run as `root`: a stock Proxmox install has no `sudo`.

```bash
# List all VMs
qm list

# Check resource usage on the host
pvesh get /nodes/blackwall/status

# Start / stop a VM
qm start <vmid>
qm stop <vmid>

# Check storage pools
pvesm status

# ISOs Proxmox can see on stor
pvesm list stor --content iso

# Get VM config
qm config <vmid>

# Apply pending SDN changes
pvesh set /cluster/sdn
```
