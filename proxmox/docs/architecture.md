# Architecture

What Proxmox VE actually is and how it runs virtual machines.

For why specific choices were made, see [decisions.md](decisions.md).
For things that broke during setup, see [gotchas.md](gotchas.md).

## What Proxmox VE is

Proxmox VE is a Debian-based Linux distribution with a hypervisor management stack built on top.
It is not a hypervisor itself — it is a management layer over two underlying Linux virtualization technologies:

**KVM (Kernel-based Virtual Machine)** — the hypervisor.
A Linux kernel module that allows the kernel to act as a type-1 hypervisor, giving VMs direct access to hardware CPU virtualization extensions (AMD-V on this host).
Each VM runs as a KVM process on the host.

**QEMU** — the hardware emulator.
Provides the virtual hardware (CPU, disk controllers, network cards, firmware) that VMs see.
Proxmox uses QEMU with KVM acceleration — QEMU handles device emulation, KVM handles CPU and memory virtualization at near-native speed.

**The Proxmox management stack** runs on top:

- `pvedaemon` — the cluster and VM management daemon
- `pveproxy` — serves the web UI over HTTPS on port 8006
- `pve-manager` — the CLI tools (`qm`, `pvesm`, `pvesh`, etc.)
- `corosync` / `pve-cluster` — cluster coordination (not actively used on a single node)

## Storage

Proxmox supports multiple storage backends simultaneously.
This host uses four:

**`local` (directory)** — a standard filesystem directory (`/var/lib/vz/`) on the WD Black 2TB M.2.
Used for cloud-init snippets and container templates.
Content types are restricted to `snippets,vztmpl` so ISOs and backups can't silently accumulate on the system disk.

**`local-lvm` (LVM thin pool)** — a thin-provisioned LVM pool on the same WD Black 2TB M.2.
All VM disks live here.
Thin provisioning means a VM with a 100GB disk allocation only consumes actual written data — a freshly created VM uses ~3GB of physical space regardless of its declared disk size.
Supports snapshots and `discard` (TRIM) for reclaiming freed space.
Guests must run `fstrim` (or have `fstrim.timer` enabled) for freed blocks to return to the pool.

**`backup` (directory)** — `/mnt/backup` on the WD Red SA500 500GB SATA SSD, mounted by UUID with `nofail`.
Dedicated vzdump backup target — a separate physical drive from the VM disks, so a failure of the M.2 doesn't take the backups with it.
`is_mountpoint yes` makes Proxmox mark it inactive when the disk isn't mounted, instead of writing backups onto the root filesystem underneath.

**`stor` (CIFS)** — the `stor` share on `edgerunner`, mounted by Proxmox itself at `/mnt/pve/stor` as Samba user `pve`.
`content-dirs iso=x86_64` points ISO content at the share's `x86_64/` folder, so the `aarch64/` images on the same share never appear in the VM wizard.
Keeps installer images off the hypervisor's local disks, and Proxmox marks the storage inactive when the share is unreachable.

## Networking

The host sits on the LAN through a Linux bridge (`vmbr0`).
Lab VMs sit behind it in an SDN Simple zone, routed and NATed by the host:

```
Physical NIC (nic0)
        │
    vmbr0 (10.33.111.44/24) ── LAN, gateway 10.33.111.1
        │
   blackwall: forward + SNAT
        │
    labnet (10.33.200.1/24) ── dnsmasq@lab, DHCP .100–.199
        │
   ┌────┴────┐
   VM   VM   VM  ...
```

A VM on `vmbr0` would behave like a device plugged into the home switch.
Lab VMs attach to `labnet` instead: a bridge that exists only on this host, with `blackwall` as the gateway at `10.33.200.1`.
Outbound traffic is source-NATed to `10.33.111.44`, so the LAN never sees `10.33.200.0/24` and needs no route to it.

DHCP on `labnet` comes from `dnsmasq@lab`, an instance Proxmox manages and binds to `labnet` alone; it also answers DNS on `10.33.200.1`.
It runs in static mode: Proxmox registers each lab VM's MAC and address in its IPAM, and dnsmasq answers only those MACs.
Leases hand out Pi-hole on `netrunner` (`10.33.111.141`) as the DNS server.

IP forwarding is enabled per interface (`vmbr0`, `labnet`); the global `net.ipv4.ip_forward` stays 0.

## VM configuration

Each VM is defined by a configuration file in `/etc/pve/qemu-server/<vmid>.conf`.
Proxmox writes and manages these files — editing them directly is possible but `qm set` is the standard interface.

The configuration covers:
- Machine type (`q35` for all lab VMs — the modern QEMU machine type with PCIe support)
- vCPU count and type (`host` — passes through the physical CPU flags, maximizing performance and compatibility)
- RAM allocation
- Disk references (LVM volumes on `local-lvm`)
- Network interfaces
- Boot order
- Cloud-init settings (for template-based VMs)
- QEMU Guest Agent state

## Web UI

The Proxmox web interface runs at `https://blackwall.home.arpa:8006`.
It provides VM lifecycle management, console access, resource monitoring, storage management, and backup scheduling.
All operations available in the UI are also available via the `qm`, `pvesm`, and `pvesh` CLI tools.
