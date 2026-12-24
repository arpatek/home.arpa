# Gotchas

Issues encountered during the Proxmox installation and initial setup.

## Enterprise subscription repository blocks apt on a fresh install

**Symptom.**
Running `apt update` immediately after a fresh Proxmox install returns errors:

```
Err:1 https://enterprise.proxmox.com/debian/pve trixie InRelease
  401 Unauthorized [IP: ...]
W: Failed to fetch https://enterprise.proxmox.com/debian/pve/dists/trixie/InRelease
   401 Unauthorized
```

`apt upgrade` and any package installation fail until this is resolved.

**Cause.**
Proxmox is free to use but the default install configures the enterprise package repository (`enterprise.proxmox.com`), which requires an active paid subscription.
Without a valid subscription key, apt cannot authenticate to the enterprise repo and all package operations fail.

**Fix.**
Disable the enterprise repository and enable the no-subscription community repository.
A community post-install script handles this automatically alongside other common setup tasks (removing the subscription nag, enabling dark mode, etc.):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/community-scripts/ProxmoxVE/main/tools/pve/post-pve-install.sh)"
```

Or manually:

```bash
# PVE 9 ships deb822 .sources files: disable both enterprise repos (pve, ceph)
echo "Enabled: false" >> /etc/apt/sources.list.d/pve-enterprise.sources
echo "Enabled: false" >> /etc/apt/sources.list.d/ceph.sources

# Add the no-subscription repo
cat > /etc/apt/sources.list.d/proxmox.sources <<'EOF'
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: trixie
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
EOF

apt update && apt full-upgrade
```

This is the PVE 9 form `blackwall` runs since the 2026-12-23 reinstall.
The `.list` lines and the `bookworm` suite belong to PVE 8 and older.

**Broken assumption.**
I assumed a fresh Proxmox install would be usable without a subscription.
It is — but not without first switching the package repository.
The enterprise repo is the default and must be explicitly replaced.

## Directory storage over a CIFS subdir mount reports wrong capacity and has no offline guard

**Symptom.**
`pvesm status` shows `nas-isos` with the same total/used as the root filesystem instead of the NAS share's capacity.
Worse: if the CIFS mount drops, the storage stays "active" — Proxmox sees an empty directory on the root disk and silently writes ISO uploads there.

**Cause.**
`nas-isos` is a `dir` storage at `/mnt/nas-isostore`, but the CIFS share (`//netrunner.home.arpa/NAS/ISOs`) is mounted one level deeper, at `/mnt/nas-isostore/template/iso` — the subdir Proxmox uses for ISO content.
Directory storage measures capacity at the storage root, which lives on the root filesystem.
And without `is_mountpoint`, Proxmox has no way to know the path is supposed to be a mount — a missing mount looks identical to an empty storage.

**Fix.**
`is_mountpoint` accepts an explicit path, so it can point at the subdir where the mount actually lives:

```bash
pvesm set nas-isos --is_mountpoint /mnt/nas-isostore/template/iso
```

With this set, Proxmox marks the storage inactive whenever the mount is down and refuses to write to it.
Capacity reporting stays wrong (still measured at the storage root) — cosmetic, tolerated.

**Broken assumption.**
I assumed an active directory storage implied its backing mount was healthy.
Proxmox treats a `dir` storage as just a path — mounted, unmounted, it doesn't care unless `is_mountpoint` tells it to check.

**Resolved 2026-12-23.** The reinstall replaced `nas-isos` with native CIFS storage, which knows it is remote: see [decisions.md](decisions.md#native-cifs-storage-for-isos).

## Proxmox only lists ISOs at the top of the ISO directory

**Symptom.**
The ISOs on `stor` sit in `x86_64/` and `aarch64/`, and none of them show up in the VM wizard or in `pvesm list`.

**Cause.**
Proxmox scans exactly one directory per content type, `template/iso/` by default for ISOs, and does not descend into subdirectories.

**Fix.**
Point the ISO content type at the folder itself with `content-dirs`, which `cifs` storage supports:

```bash
read -rs PW   # pve's Samba password
pvesm add cifs stor --server 10.33.111.142 --share stor --username pve --password "$PW" \
  --smbversion 3.11 --content iso --content-dirs iso=x86_64 --create-subdirs 0
unset PW
pvesm list stor --content iso
```

`--create-subdirs 0` stops Proxmox building its default `template/iso/` tree on the share.
One directory per content type means `aarch64/` stays invisible, which is intended: `blackwall` runs x86_64 only.
arpa-iac's `playbooks/pve-stor.yml` does all of this, including the `pve` account on `edgerunner`.

**Broken assumption.**
I assumed a folder of ISOs anywhere under the storage would be found.
Proxmox looks in one place per content type, and nowhere else.

## Installing dnsmasq for SDN DHCP starts a stray DNS server

**Symptom.**
After `apt install dnsmasq`, a dnsmasq process answers DNS on port 53 on every interface, LAN included, before any SDN zone uses it.

**Cause.**
Debian's package enables and starts `dnsmasq.service` with its default config.
SDN doesn't use that unit: Proxmox runs one instance per zone, `dnsmasq@<zone>`, bound to that zone's bridge.

**Fix.**
Keep the stock unit from starting during the install, then disable it:

```bash
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d && chmod +x /usr/sbin/policy-rc.d
apt install dnsmasq
rm /usr/sbin/policy-rc.d
systemctl disable --now dnsmasq
ss -lunp | grep -E ':(53|67) '   # only dnsmasq@lab, only on labnet / 10.33.200.1
```

**Broken assumption.**
I assumed installing a package Proxmox needs would leave its configuration to Proxmox.
Debian starts services on install; the SDN docs say to disable this one.

## SDN DHCP only answers VMs that Proxmox knows about

**Symptom.**
A client on `labnet` that isn't a Proxmox VM NIC (a network namespace on the host, a nested VM, a MAC changed inside the guest) never gets a lease, while static addressing on the same bridge works.

**Cause.**
SDN DHCP runs dnsmasq in static mode (`dhcp-range=...,static,...`): it answers only MACs that Proxmox registered in its IPAM for a VM NIC.

**Fix.**
Test the DHCP path with a real VM on `labnet`, and check what IPAM holds:

```bash
pvesh get /cluster/sdn/ipams/pve/status
```

**Broken assumption.**
I assumed a DHCP range meant any client in it gets an address.
Here the range only bounds the addresses Proxmox picks; the MAC list decides who is answered.
