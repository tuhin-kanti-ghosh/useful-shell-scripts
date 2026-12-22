#!/usr/bin/env bash
# Audit filesystem mount options from a mount table. Warns when tmpfs-style
# shared paths (/tmp, /var/tmp, /dev/shm) are missing nosuid, nodev, or noexec
# (when actually mounted at that path), and when network filesystems (nfs,
# nfs4, cifs, smb3, sshfs/fuse.sshfs) allow suid or device nodes. Exact
# mount-point matching avoids false findings on paths merely living under /.
#
# Usage: mount-option-audit.sh [options]
#       --mounts FILE    mount table to audit (default: /proc/self/mounts)
#   -h, --help           show this help
#
# Exit status: 0 OK, 1 WARNING, 3 UNKNOWN/usage error.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C

SCRIPT=${0##*/}
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}
unknown() {
  printf 'UNKNOWN: %s\n' "$*"
  exit 3
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || unknown "required command not found: $1"
}

mounts=/proc/self/mounts
while (($#)); do
  case $1 in
    --mounts)
      (($# >= 2)) || unknown "missing value for $1"
      mounts=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      unknown "unknown option: $1"
      ;;
  esac
done

[[ -r $mounts ]] || unknown "mount table not readable: $mounts"
require_cmd awk

work=$(mktemp "${TMPDIR:-/tmp}/mounts-audit.XXXXXX") || unknown "cannot create temporary file"
trap 'rm -f -- "$work"' EXIT
awk '{ print $2 "\t" $3 "\t" $4 }' "$mounts" >"$work" || unknown "cannot parse $mounts"

warnings=0
checked=0
sensitives=0
remotes=0

opt_present() {
  local opts=$1 option=$2
  case ",$opts," in
    *",$option,"*) return 0 ;;
    *) return 1 ;;
  esac
}

warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
}

while IFS=$'\t' read -r mp fstype opts; do
  [[ -n $mp ]] || continue
  checked=$((checked + 1))
  case $mp in
    /tmp|/var/tmp|/dev/shm|/run/shm)
      sensitives=$((sensitives + 1))
      for required in nosuid nodev noexec; do
        if ! opt_present "$opts" "$required"; then
          warn "$mp ($fstype) is missing mount option $required (options: $opts)"
        fi
      done
      ;;
  esac
  case ${fstype,,} in
    nfs|nfs4|cifs|smb3|sshfs|fuse.sshfs)
      remotes=$((remotes + 1))
      for required in nosuid nodev; do
        if ! opt_present "$opts" "$required"; then
          warn "network mount $mp ($fstype) is missing mount option $required (options: $opts)"
        fi
      done
      ;;
  esac
done <"$work"

if ((warnings == 0)); then
  printf 'OK: %d mount(s) audited; %d temp/shared and %d network mount(s) have required hardening options\n' \
    "$checked" "$sensitives" "$remotes"
  exit 0
fi
printf 'WARNING: %d mount option finding(s) across %d audit(s) (%d temp/shared, %d network)\n' \
  "$warnings" "$checked" "$sensitives" "$remotes"
exit 1
