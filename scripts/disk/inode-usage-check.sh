#!/usr/bin/env bash
# Monitoring check for inode exhaustion. A filesystem can have plenty of free
# bytes and still fail writes when its inode table is full.
#
# Usage: inode-usage-check.sh [options]
#   --warn PERCENT          warning threshold (default: 80)
#   --crit PERCENT          critical threshold (default: 90)
#   --exclude-types LIST    comma-separated df -x filesystem types
#   -h, --help              show this help
#
# Exit status: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN/usage error.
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

warn=80
crit=90
exclude_types=tmpfs,devtmpfs,squashfs
while (($#)); do
  case $1 in
    --warn)
      (($# >= 2)) || unknown "missing value for $1"
      warn=$2
      shift 2
      ;;
    --crit)
      (($# >= 2)) || unknown "missing value for $1"
      crit=$2
      shift 2
      ;;
    --exclude-types)
      (($# >= 2)) || unknown "missing value for $1"
      exclude_types=$2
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

[[ $warn =~ ^[0-9]+$ && $crit =~ ^[0-9]+$ ]] || unknown "thresholds must be integers"
((warn < crit && crit <= 100)) || unknown "thresholds must satisfy warn < crit <= 100"
require_cmd df
require_cmd awk

df_args=(-P -i)
IFS=',' read -r -a types <<<"$exclude_types"
for type in "${types[@]}"; do
  [[ -n $type ]] || continue
  df_args+=(-x "$type")
done

if ! df_out=$(df "${df_args[@]}" 2>/dev/null); then
  unknown "df failed"
fi

worst=0
mounts=0
max_percent=0
max_mount='-'
while IFS=$' \t' read -r fs inodes iused ifree percent mount; do
  [[ $fs == Filesystem ]] && continue
  case ${percent:-} in
    ''|-|*[!0-9%]*) continue ;;
  esac
  pct=${percent%\%}
  mounts=$((mounts + 1))
  if ((pct > max_percent)); then
    max_percent=$pct
    max_mount=$mount
  fi
  if ((pct >= crit)); then
    printf 'CRITICAL: %s (%s) inodes at %s%% (used %s of %s)\n' "$mount" "$fs" "$pct" "$iused" "$inodes"
    worst=2
  elif ((pct >= warn)); then
    printf 'WARNING: %s (%s) inodes at %s%% (used %s of %s)\n' "$mount" "$fs" "$pct" "$iused" "$inodes"
    if ((worst < 1)); then worst=1; fi
  fi
done <<<"$df_out"

if ((worst == 0)); then
  printf 'OK: %d filesystem(s) below %d%% inode use; highest is %s at %d%%\n' "$mounts" "$warn" "$max_mount" "$max_percent"
fi
exit "$worst"
