#!/usr/bin/env bash
# =============================================================================
# Script Name: tank-snapshot.sh
# Description: Pull the irreplaceable folders of netrunner's tank share into a
#              dated, hard-linked snapshot on edgerunner; keep the newest 14.
# Author: Juan Garcia (arpatek)
# Created: 2026-12-23
# Version: 1.0
# =============================================================================

if ((BASH_VERSINFO[0] < 4)); then
  printf "tank-snapshot.sh requires bash 4 or higher (detected: %s)\n" "$BASH_VERSION" >&2
  exit 1
fi

set -eo pipefail

# ──[ Configuration ]───────────────────────────────────────────────────────────

# On netrunner this key is locked to `rrsync -ro /srv/nas/`: paths are relative
# to the tank share root, and nothing can be written or deleted there.
readonly REMOTE="nasbackup@10.33.111.141"
readonly SSH_KEY="/root/.ssh/tank-backup"

# Top-level tank folders that cannot be re-downloaded. Books, ROMs and Video
# are on the mirror only, by decision — see ../docs/decisions.md.
readonly KEEP_DIRS=(Docs Git Backups Images Assets Learning Misc ZClip DATA)

# Vetoed in smb.conf and root-only, so SMB clients can neither see nor touch it.
readonly SHARE_MOUNT="/srv/shares/nas"
readonly SNAP_ROOT="${SHARE_MOUNT}/.snapshots/tank"

# Snapshots kept, newest first. One run a night means two weeks of history.
readonly KEEP=14

# ──[ Logging ]─────────────────────────────────────────────────────────────────

# sd-daemon severity prefixes — `journalctl -p err -u tank-snapshot` surfaces
# only failures.
log_info() { printf '<6>%s\n' "$*"; }
log_err()  { printf '<3>%s\n' "$*" >&2; }

# ──[ Error handling ]──────────────────────────────────────────────────────────

trap 'log_err "tank-snapshot.sh failed unexpectedly at line ${LINENO}"' ERR

# ──[ Usage ]───────────────────────────────────────────────────────────────────

usage() {
  cat <<'EOF'
Usage: tank-snapshot.sh [-h]

Pull Docs, Git, Backups, Images, Assets, Learning, Misc, ZClip and DATA from
netrunner's tank share into /srv/shares/nas/.snapshots/tank/<timestamp>.
Unchanged files are hard links to the previous snapshot. Keeps the newest 14.

Restore: copy files out of a dated folder; `latest` points at the newest.

Exit status:
  0  snapshot taken (rsync 24, files vanished mid-run, counts as success)
  1  snapshot failed; no new snapshot, older ones untouched
  2  bad arguments
EOF
}

# ──[ Functions ]───────────────────────────────────────────────────────────────

# remove_stale_partials — a failed run leaves .partial-<stamp> for inspection;
# it is cleared by the next run.
remove_stale_partials() {
  local partial

  for partial in "${SNAP_ROOT}"/.partial-*; do
    [[ -d "$partial" ]] || continue
    rm -rf -- "$partial"
    log_info "removed stale ${partial##*/}"
  done
}

# take_snapshot — rsync KEEP_DIRS into a new snapshot, hard-linking unchanged
# files against `latest`, then promote it and repoint `latest`.
take_snapshot() {
  local stamp partial dir rc
  local -a filters=() link=()

  stamp="$(date +%Y-%m-%dT%H%M)"
  partial="${SNAP_ROOT}/.partial-${stamp}"

  for dir in "${KEEP_DIRS[@]}"; do
    filters+=(--include="/${dir}/***")
  done
  filters+=(--exclude='*')

  if [[ -d "${SNAP_ROOT}/latest" ]]; then
    link=(--link-dest="${SNAP_ROOT}/latest")
  fi

  rc=0
  rsync -aH --numeric-ids --delete --stats "${link[@]}" "${filters[@]}" \
    -e "ssh -i ${SSH_KEY} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no" \
    "${REMOTE}:./" "${partial}/" || rc=$?

  # 24: files vanished during the run. The share is live, so that is expected.
  if ((rc != 0 && rc != 24)); then
    log_err "rsync exited ${rc}; ${partial##*/} left for inspection"
    return 1
  fi

  mv -- "$partial" "${SNAP_ROOT}/${stamp}"
  ln -sfn -- "$stamp" "${SNAP_ROOT}/latest"
  log_info "snapshot ${stamp} complete (rsync exit ${rc})"
}

# prune_snapshots — delete all but the newest KEEP dated snapshots.
prune_snapshots() {
  local old
  local -a snaps=()

  mapfile -t snaps < <(find "$SNAP_ROOT" -mindepth 1 -maxdepth 1 -type d -name '20*' -printf '%f\n' | sort)
  ((${#snaps[@]} > KEEP)) || return 0

  for old in "${snaps[@]:0:${#snaps[@]}-KEEP}"; do
    rm -rf -- "${SNAP_ROOT:?}/${old}"
    log_info "pruned ${old}"
  done
}

# ──[ Main ]────────────────────────────────────────────────────────────────────

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if ((EUID != 0)); then
  log_err "must run as root: the key and the snapshots are root-only"
  exit 1
fi

# nofail mount: if the disk dropped, the path is an empty directory on the SD card.
if ! findmnt -rn "$SHARE_MOUNT" >/dev/null 2>&1; then
  log_err "${SHARE_MOUNT} is not mounted; refusing to write snapshots to the SD card"
  exit 1
fi

umask 077
mkdir -p -- "$SNAP_ROOT"

remove_stale_partials

# take_snapshot logs its own failure; the guard keeps the ERR trap from adding
# a misleading "unexpectedly" line on top of it.
if ! take_snapshot; then
  exit 1
fi

prune_snapshots
