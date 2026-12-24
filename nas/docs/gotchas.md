# Gotchas

Issues encountered during the NAS restructure.

## USB-attached disks can hang boot without `nofail`

**Symptom.**
A Pi with a USB-attached disk in `/etc/fstab` drops to an emergency shell at boot, or hangs waiting on the mount, when the disk is slow to enumerate or absent.

**Cause.**
USB storage on a Pi enumerates later and less reliably than internal storage. A standard `fstab` entry is treated as required — if the device isn't ready when `systemd` tries to mount it, the boot fails. On a headless Pi that means an unreachable box.

**Fix.**
Mount USB-backed stores with `nofail` and a device timeout:

```
UUID=<uuid>  /srv/shares/nas  ext4  defaults,noatime,nofail,x-systemd.device-timeout=30  0  2
```

`nofail` lets the boot proceed if the disk is missing; `x-systemd.device-timeout=30` caps the wait at 30 seconds instead of the default 90. Applies to both `edgerunner` disks and, on `netrunner`, to the RAID1 mount — a failure to assemble the full array should never wedge a box that also serves DNS, DHCP, and the VPN.

**Verify netrunner.** The original `/srv/nas` line predates this convention and may lack `nofail`. Confirm:

```bash
grep /srv/nas /etc/fstab
```

If `nofail` is absent, add it. `mdadm` still assembles a RAID1 degraded on single-disk loss; `nofail` only covers the full-assembly-failure edge.

---

## The "NVMe" in the Argon ONE M.2 case is SATA, not NVMe

**Symptom.**
Expecting `/dev/nvme0n1` on `edgerunner`; the drive shows up as `/dev/sdb` instead.

**Cause.**
The Raspberry Pi 4B has no PCIe lanes exposed. The Argon ONE M.2 case for the Pi 4 accepts M.2 **SATA** (B-key/B+M-key) drives and bridges them to the Pi over internal USB 3.0. True NVMe (M-key/PCIe) drives don't function in it. Either way the drive presents as a USB block device, not an NVMe namespace.

**Implication.**
Reference it by UUID, never by `/dev/nvme*`. Its throughput is also capped by the Pi's single 1GbE NIC (~110 MB/s) for anything served over SMB — the SSD's speed only helps local work on `edgerunner`, not the `stor` share over the network.

**Broken assumption.**
"M.2 in a case" implied NVMe. On the Pi 4 platform, M.2 means SATA-over-USB. The speed rating is irrelevant to the network share.

---

## USB SATA-SSD bridges drop off the bus under UAS (stor, 2026-08-14)

**Symptom.**
A share silently stops working. `findmnt` shows the mount with a `shutdown` flag in its options, `lsblk` shows the device re-lettered (`sdb` → `sdc`) or missing, and `dmesg` logs `Buffer I/O error`, `JBD2: I/O error`, then repeated `EXT4-fs warning ... error -5 reading directory block ... comm smbd`. Samba serves EIO to clients until it's remounted.

**Cause.**
Both SSDs enumerate over USB on the `uas` (USB Attached SCSI) driver. The `stor` SSD sits behind a JMicron JMS583 bridge (`152d:0583`) — a chip with known UAS instability on the Pi. Under a glitch the bridge resets, the device drops off the bus, ext4 shuts the filesystem down, and the mount goes stale pointing at a now-gone device. USB re-enumeration reassigns the device letter on return — which is exactly why the shares mount by UUID, not `/dev/sdX`.

**Fix / status.**
The filesystem survived (journal replayed clean under `fsck.ext4 -f`). One drop on 2026-08-14, treated as a one-off rather than chronic, so the UAS quirk is **deferred**, not applied. If it recurs, disable UAS for the bridge(s) by appending to `/boot/firmware/cmdline.txt` (it is a single line — back it up first, a malformed line makes the Pi unbootable):

```
usb-storage.quirks=152d:0583:u,174c:1156:u
```

The `:u` flag (IGNORE_UAS) drops the bridge to plain BOT — slower, but stable, and invisible behind the Pi's 1GbE for the shares.

**Detection.**
The `nas-health` timer ([health/](../health/)) probes both mounts every 5 minutes and logs a journald error on failure, so a recurrence surfaces in minutes instead of the 3 days this one went unnoticed. Check with `journalctl -p err -u nas-health`.

**Broken assumption.**
"Mounted and healthy in `lsblk`" is not "device stable." A `shutdown` flag in `findmnt` options, or a device that changed letters, is the tell that a USB drive dropped and came back.

---

## An assembled RAID array is not a mounted, in-service array

**Symptom.**
`cat /proc/mdstat` shows `md0` healthy (`[UU]`), so the array looks "live" — but the filesystem is empty and writes seem to vanish.

**Cause.**
`mdadm` can assemble an array as `auto-read-only` and leave it unmounted. If Samba's share path (`/srv/nas`) exists as a plain directory while the array isn't mounted there, Samba serves the empty SD-card directory underneath the mountpoint, and writes land on the root disk instead of the mirror. The first real write also flips the array out of `auto-read-only`.

**Fix.**
Confirm the array is actually mounted before pointing a share at it:

```bash
findmnt /srv/nas          # SOURCE must be /dev/md0
```

An assembled array (`/proc/mdstat`), a mounted filesystem (`findmnt`), and a persisted config (`mdadm.conf` + initramfs) are three separate facts — verify all three, not just the first.

---

## `inherit permissions` overrides the create/directory masks

**Symptom.**
New files and directories don't get exactly the mode set in `create mask` / `directory mask`.

**Cause.**
`inherit permissions = yes` tells Samba to take permission bits from the parent directory instead of applying the masks. When the parent is a `2770` setgid directory the result matches what the masks would give, so the two settings agree here — but the parent, not the mask, is authoritative.

**Implication.**
This is harmless as configured (setgid parents produce `2770`/`0660`), just be aware the masks are belt-and-suspenders, not the source of truth, whenever `inherit permissions` is on.

---

## Statically-configured clients don't follow share or DNS changes

**Symptom.**
A device keeps mounting the old `//netrunner/NAS` path, or keeps using a single Pi-hole, after the network-wide change.

**Cause.**
SMB mounts are configured per client, and statically-addressed hosts (e.g. `mizutani`, which uses a manual IP) never pick up DHCP-delivered changes. There is no push mechanism — each client's mounts must be updated by hand.

**Fix.**
Repoint every client that mounted the old NAS:

- Unmount `//netrunner.home.arpa/NAS`.
- Mount `//edgerunner.home.arpa/nas` (the relocated data), plus `//netrunner.home.arpa/tank` and `//edgerunner.home.arpa/stor` as needed.

Keep an inventory of which devices mount which shares; there's no server-side list of expected clients.

The same thing happened on 2026-12-23, when the keep tier moved to `tank` and the ISOs to `stor`: every client bookmark into `//edgerunner.home.arpa/nas` pointed at folders that were no longer there. The new locations are in the [README](../README.md#shares).

---

## SMB case-only renames must be done on the server

**Symptom.**
Renaming a share directory or file by case only (e.g. `NAS` → `nas`) fails from a macOS client.

**Cause.**
macOS SMB and the case-insensitive client filesystem can't perform a case-only rename over the wire.

**Fix.**
SSH into the serving Pi and rename locally. The disk label was changed the same way (`e2label /dev/sda1 nas`) rather than through any client. (Same gotcha noted for the `home.arpa` rename in [../../docs/hostnames.md](../../docs/hostnames.md).)

---

## iOS reports every share read-only without `vfs_fruit` (2026-09-14)

**Symptom.**
An iPad mounts a share in the Files app, lists its contents fine, but shows "Read Only" at the bottom of the folder view and greys out New Folder. The same account (`sysadmin`) on the same share from macOS reads and writes normally. Affects every share on both Pis simultaneously.

**Cause.**
Apple clients send an `AAPL` create context on the first SMB2 CREATE against the share root, asking the server to advertise its Apple capabilities. Samba only answers that context when `vfs_fruit` is loaded. With no `vfs objects` line the blob is silently ignored, and the iOS Files app treats an unanswered AAPL negotiation as a read-only volume. macOS sends the same context and degrades gracefully when it goes unanswered, so a Mac keeps full read/write and masks the problem.

The client never attempts a write — it decides at negotiation time. Nothing is denied, so nothing appears in the Samba logs as a failure.

**Fix.**
Load `fruit` on every share serving Apple clients:

```
   vfs objects         = catia fruit streams_xattr
   fruit:metadata      = stream
   fruit:model         = MacSamba
   fruit:posix_rename  = yes
   fruit:veto_appledouble = no
   fruit:nfs_aces      = no
   fruit:wipe_intentionally_left_blank_rfork = yes
   fruit:delete_empty_adfiles = yes
```

Module order matters — `fruit` must sit between `catia` and `streams_xattr`. Apply with `smbcontrol smbd reload-config`, not a restart; existing client mounts survive a reload.

`fruit:metadata = stream` stores Apple metadata in xattrs. It was safe here only because neither share held any AppleDouble (`._*`) files — nothing was ever served by netatalk. **Check before setting it on a share with migrated data**, since `stream` will not read existing `._*` sidecars and their metadata will appear lost:

```bash
find /srv/shares/nas -name '._*' -type f | wc -l
```

If that returns non-zero, use `fruit:metadata = netatalk` instead.

**Diagnosis.**
Two things in `smbstatus` output mislead on this:

- The `R/W` column in the **Locked files** table is the access mode of one open file handle, not the share's permissions. A writable share shows `RDONLY` whenever a client happens to be reading a file.
- The `Machine` column is the only reliable way to tell which client a session belongs to. Check it against the device's own IP before drawing conclusions — the Mac and the iPad both authenticate as `sysadmin` and are otherwise indistinguishable in the session list.

To capture what a client is actually doing, `log file = /var/log/samba/log.%m` is useless: `%m` is the NetBIOS name, which SMB3 clients (macOS, iOS, Windows 10+) don't send, so they all collapse into a single `log.` file. Use `%I` (client IP) for real per-client logs, and set the level in `smb.conf` rather than via `smbcontrol` so every forked child inherits it:

```
   log file     = /var/log/samba/log.%I
   log level    = 3 smb2:10 auth_audit:3
   max log size = 0
```

Revert `log level` and `max log size` afterwards — `smb2:10` writes ~180KB for a single share browse.

**Broken assumption.**
"The client says read-only, so the server is denying something." The server denied nothing — it was never asked. A client-side capability decision looks identical to a permissions problem from the client, and produces no server-side evidence at all. When one client works and another doesn't under identical credentials, the difference is in what the clients negotiate, not in what the server permits.

---

## `rsync --no-g` into a share drops the `nas` group (2026-12-23)

**Symptom.**
The first nightly snapshot failed with rsync exit 23, `Permission denied` under `Assets/arpatek-identity` and `Git/arpatek.dev` on `tank`. The same 57 files were unreadable to any SMB user outside group `sysadmin`.

**Cause.**
The keep tier was copied onto `tank` as `sysadmin` with `rsync -a --no-g`. With `--no-g`, the filesystem picks the group: a new file takes the creating user's primary group unless its parent directory is setgid. `-p` copied the source directories' modes, a few source trees had lost their setgid bit, and so the directories rsync created lacked it too. Everything below them landed in group `sysadmin`.

**Fix.**
After any copy into a share, put the group and the setgid bit back:

```bash
sudo find /srv/nas -path /srv/nas/lost+found -prune -o ! -group nas -exec chgrp -h nas {} +
sudo find /srv/nas -path /srv/nas/lost+found -prune -o -type d ! -perm -2000 -exec chmod g+s {} +
```

**Broken assumption.**
"The share root is setgid, so everything under it gets the group." Setgid is inherited one directory at a time. A copy that sets modes explicitly can break the chain anywhere, and everything below the break follows.

---

## Leftover `aquota.*` files can't be deleted, even by root (2026-12-23)

**Symptom.**
`sudo rm /srv/shares/stor/aquota.user` fails with `Operation not permitted`.

**Cause.**
`lsattr` shows `i` (immutable) and `A` (no atime) on both files. ext4 sets exactly those flags on its quota files when quotas are turned on, and clears them when quotas are turned off cleanly. Quotas were on for this filesystem at some point and never turned off, so the flags outlived them. No quota tools are installed on `edgerunner`, and nothing reads the files.

**Fix.**

```bash
sudo lsattr /srv/shares/stor/aquota.*
sudo chattr -i /srv/shares/stor/aquota.user /srv/shares/stor/aquota.group
sudo rm /srv/shares/stor/aquota.user /srv/shares/stor/aquota.group
```

**Broken assumption.**
"Root can delete anything." Not a file marked immutable: the attribute has to come off first, and only `lsattr` shows it.
