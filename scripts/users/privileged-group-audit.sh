#!/usr/bin/env bash
# Report members of groups that commonly grant root-equivalent or sensitive
# access on Linux: sudo and wheel (admin commands), docker/lxd/libvirt (daemon
# or device access that can escape isolation), disk (raw block devices), and
# root. Membership is not automatically wrong, but should be reviewed.
# Uses getent so NSS (LDAP/SSSD) groups are included when available.
#
# Usage: privileged-group-audit.sh [options]
#       --group NAME   audit this group instead of the default list (repeatable)
#   -h, --help         show this help
#
# Exit status: 0 success, 1 cannot read group data, 2 usage error, 3 getent
#              missing and /etc/group unreadable.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C

SCRIPT=${0##*/}
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}
die() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 2
}
fail() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 1
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

groups=()
while (($#)); do
  case $1 in
    --group)
      (($# >= 2)) || die "missing value for $1"
      groups+=("$2")
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1"
      ;;
  esac
done

if ((${#groups[@]} == 0)); then
  groups=(sudo wheel admin docker lxd libvirt disk root)
fi
for g in "${groups[@]}"; do
  [[ $g =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid group name: $g"
done
require_cmd awk

lookup_group() {
  local group=$1
  if command -v getent >/dev/null 2>&1; then
    getent group "$group" 2>/dev/null | head -n 1
  elif [[ -r /etc/group ]]; then
    awk -F: -v g="$group" '$1 == g { print; exit }' /etc/group
  else
    printf '%s: required command not found: getent\n' "$SCRIPT" >&2
    exit 3
  fi
}

printf '%-12s %-8s %s\n' "GROUP" "GID" "MEMBERS"
found=0
for group in "${groups[@]}"; do
  entry=$(lookup_group "$group") || true
  if [[ -z $entry ]]; then
    printf '%-12s %-8s %s\n' "$group" "-" "(group not present)"
    continue
  fi
  found=$((found + 1))
  IFS=: read -r name _ gid members <<<"$entry"
  [[ -n ${members:-} ]] || members="(none)"
  printf '%-12s %-8s %s\n' "$name" "$gid" "${members//,/, }"
done

if ((found == 0)); then
  printf 'note: none of the requested groups exist on this host\n' >&2
fi
