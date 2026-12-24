# NAS

## Hosts

Two Raspberry Pis serve network storage over SMB. Each backs one or more shares with its own block devices.

### netrunner

|          |                                                                 |
| -------- | --------------------------------------------------------------- |
| Hardware | Raspberry Pi 4B, 8GB RAM, 256GB MicroSD, Argon NEO Case          |
| OS       | Raspberry Pi OS Lite (based on Debian 13 Trixie)                |
| IP       | 10.33.111.141                                                   |
| Hostname | netrunner.home.arpa                                            |
| Storage  | 2 × 500GB USB-attached drives, `mdadm` RAID1 mirror (`/dev/md0`) |
| Serves   | `tank`                                                          |

### edgerunner

|          |                                                                     |
| -------- | ------------------------------------------------------------------- |
| Hardware | Raspberry Pi 4B, 4GB RAM, 128GB MicroSD, Argon ONE M.2 Case          |
| OS       | Raspberry Pi OS Lite (based on Debian 13 Trixie)                    |
| IP       | 10.33.111.142                                                       |
| Hostname | edgerunner.home.arpa                                                |
| Storage  | 500GB USB drive (ex-netrunner NAS) + 250GB M.2 SATA SSD (USB3 bridge) |
| Serves   | `nas`, `stor`                                                      |

## Overview

Network-attached storage for the lab, exported over SMB (Samba) from two Raspberry Pis.
What each share holds matches how much its disk can be trusted: only the mirror carries data that can't be replaced.

- **`tank`** (`netrunner`) — `mdadm` RAID1 mirror. The keep tier: Docs, Git, Backups, Images, Assets, Learning, Misc, ZClip and DATA, plus Books, ROMs, Video and UTM. The first nine are also snapshotted nightly to `nas`.
- **`nas`** (`edgerunner`) — single 500GB disk. Replaceable media, plus 14 nightly snapshots of `tank` in a `.snapshots/` tree that SMB clients never see.
- **`stor`** (`edgerunner`) — single 250GB SSD. The ISO library, one folder per architecture (`x86_64/`, `aarch64/`). The only share `blackwall` mounts.

This layout dates from 2026-12-23, when the shares turned out to be allocated backwards: movies on the mirror, Docs and Git on single disks with no backup. See [decisions.md](docs/decisions.md).

`edgerunner` also runs the redundant Pi-hole replica — see [pihole/](../pihole/). The two roles are independent; this document covers only storage.

## Shares

| Share  | Host         | UNC path                          | Backing store                       | Mount point         |
| ------ | ------------ | --------------------------------- | ----------------------------------- | ------------------- |
| `tank` | `netrunner`  | `//netrunner.home.arpa/tank`      | RAID1 mirror (`/dev/md0`, ext4)     | `/srv/nas`          |
| `nas`  | `edgerunner` | `//edgerunner.home.arpa/nas`      | WD Red SA500 500GB SSD (USB)        | `/srv/shares/nas`   |
| `stor` | `edgerunner` | `//edgerunner.home.arpa/stor`     | WD Blue 250GB SATA SSD (USB, M.2)   | `/srv/shares/stor`  |

Backing stores are referenced by model, not `/dev/sdX` — the USB SSDs re-letter across reboots (see [gotchas.md](docs/gotchas.md)), so all mounts are by UUID.

Clients that bookmarked folders under `//edgerunner.home.arpa/nas` before 2026-12-23 must repoint. The keep tier (Docs, Git, Books and the rest) is on `//netrunner.home.arpa/tank`, and the ISOs that were in `nas/ISOs` are in `//edgerunner.home.arpa/stor/x86_64` and `/aarch64`. The older `//netrunner.home.arpa/NAS` share is long gone: its disk is `nas`.

## Access model

Standalone Samba on both hosts (`tdbsam` passdb, not tied to FreeIPA — see [decisions.md](docs/decisions.md)).

| Property        | Value                                            |
| --------------- | ------------------------------------------------ |
| Share owner     | `root:nas`                                       |
| Group           | `nas` (GID `1002`)                               |
| Directory mode  | `2770` (setgid)                                  |
| File mode       | `0660`                                           |
| Allowed users   | `@nas` (any member of the `nas` group)           |

`root:nas` ownership means no single user owns the share tree — group membership grants write, and the setgid bit propagates group ownership down. `force group = nas` in each share stanza guarantees new files land in the group even outside setgid paths.

Add a share user:

```bash
sudo useradd -M -s /usr/sbin/nologin -G nas <user>   # share-only account
sudo smbpasswd -a <user>                             # set Samba password
```

Membership in `nas` is all that's required — the shares allow `@nas`, so `smb.conf` never needs editing per user.

### Service accounts

Two accounts exist for machines, not people. Neither has a password, and neither can open a shell.

| Account     | Host         | Access                                                                                 | Used by                              |
| ----------- | ------------ | -------------------------------------------------------------------------------------- | ------------------------------------ |
| `nasbackup` | `netrunner`  | SSH from `10.33.111.142` only, one key forced to `rrsync -ro /srv/nas/`; in `nas` to read | `edgerunner`'s nightly snapshot pull |
| `pve`       | `edgerunner` | Samba only, and only on `stor` (`valid users = @nas pve`); not in group `nas`             | `blackwall`'s CIFS ISO storage       |

## Repository layout

```
nas/
├── README.md               # this file — hosts, shares, access model
├── backup/                 # tank-snapshot.sh + systemd units (edgerunner)
├── health/                 # nas-health.sh + systemd units
├── samba/                  # smb.conf as deployed, one per host
└── docs/
    ├── architecture.md     # RAID1 layer, Samba, share topology
    ├── decisions.md        # design choices and rationale
    ├── gotchas.md          # things that will trip you up
    └── upgrading.md        # backups and restores, disks, adding a share
```

## Installation

Condensed stand-up. See [docs/architecture.md](docs/architecture.md) for the layering, [docs/gotchas.md](docs/gotchas.md) for the `nofail`/USB rationale, and [docs/upgrading.md](docs/upgrading.md) for adding shares or replacing disks.

### netrunner — RAID1 mirror

```bash
# assemble the mirror, create ext4, label it tank
sudo mdadm --create /dev/md0 --level=1 --raid-devices=2 /dev/sdb1 /dev/sdc1
sudo mkfs.ext4 -L tank /dev/md0

# persist the array so it reassembles as /dev/md0 across reboots
sudo mdadm --detail --scan | sudo tee -a /etc/mdadm/mdadm.conf
sudo update-initramfs -u

# mount by filesystem UUID
sudo mkdir -p /srv/nas
echo 'UUID=<fs-uuid>  /srv/nas  ext4  defaults,noatime,nofail,x-systemd.device-timeout=30  0  2' | sudo tee -a /etc/fstab
sudo mount -a && findmnt /srv/nas
```

### edgerunner — two independent disks

```bash
sudo mkdir -p /srv/shares/nas /srv/shares/stor
# add both disks to /etc/fstab by UUID with nofail, then:
sudo mount -a && findmnt /srv/shares/nas /srv/shares/stor
```

### Both hosts — Samba

```bash
sudo apt install -y samba
sudo groupadd -g 1002 nas          # matching GID on both hosts
sudo usermod -aG nas <user>

# per-share ownership and stanzas — see docs/architecture.md
sudo chown root:nas /srv/<share> && sudo chmod 2770 /srv/<share>

sudo smbpasswd -a <user>
sudo testparm -s
sudo systemctl enable --now smbd nmbd
smbclient -L localhost -U <user>   # confirm shares list
```

### edgerunner — nightly tank snapshots

Deployed from [arpa-iac](https://codeberg.org/arpatek/arpa-iac). The playbook creates `nasbackup` on `netrunner` and the pull key on `edgerunner`, pins `netrunner`'s host key, and installs `backup/` and `samba/smb.conf.edgerunner` from this repo:

```bash
cd ~/Git/arpa-iac && ansible-playbook playbooks/nas-backup.yml
systemctl list-timers tank-snapshot.timer   # on edgerunner: next run
```
