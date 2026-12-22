#!/usr/bin/env bash
# Report processes by how close they are to their open-file soft limit, using
# /proc/PID/fd and /proc/PID/limits. Run as root to include processes owned by
# other users; unreadable processes are skipped. This is a snapshot and can
# include short-lived processes that disappear during the scan.
#
# Usage: process-fd-usage.sh [options]
#       --warn PERCENT   warning threshold (default: 80)
#       --crit PERCENT   critical threshold (default: 95)
#   -n, --count N        rows to print, highest percentage first (default: 15)
#   -h, --help           show this help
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
crit=95
count=15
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
    -n|--count)
      (($# >= 2)) || unknown "missing value for $1"
      count=$2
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

[[ $warn =~ ^[0-9]+$ && $crit =~ ^[0-9]+$ && $count =~ ^[1-9][0-9]*$ ]] ||
  unknown "thresholds and count must be integers"
((warn < crit && crit <= 100)) || unknown "thresholds must satisfy warn < crit <= 100"
[[ -d /proc/self/fd ]] || unknown "/proc is not available"
require_cmd awk
require_cmd sort
require_cmd mktemp

tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
shopt -s nullglob

worst=0
over_warn=0
checked=0
skipped=0
for fd_dir in /proc/[0-9]*/fd; do
  pid=${fd_dir#/proc/}
  pid=${pid%/fd}
  if [[ ! -r $fd_dir || ! -x $fd_dir ]]; then
    skipped=$((skipped + 1))
    continue
  fi
  fds=("$fd_dir"/*)
  used=${#fds[@]}
  comm=$(<"/proc/$pid/comm") 2>/dev/null || continue
  comm=${comm//$'\t'/ }
  soft=$(awk '/^Max open files/ { print $4; exit }' "/proc/$pid/limits" 2>/dev/null || true)
  if [[ $soft =~ ^[0-9]+$ && $soft -gt 0 ]]; then
    pct=$((used * 100 / soft))
    if ((pct >= crit)); then
      worst=2
    elif ((pct >= warn)); then
      if ((worst < 1)); then worst=1; fi
    fi
    ((pct >= warn)) && over_warn=$((over_warn + 1))
    printf '%d\t%d\t%d\t%s\t%s\n' "$pct" "$used" "$soft" "$pid" "$comm" >>"$tmp"
  else
    printf '%d\t%d\t%s\t%s\t%s\n' 0 "$used" "unlimited" "$pid" "$comm" >>"$tmp"
  fi
  checked=$((checked + 1))
done
unset fds

if ((checked == 0)); then
  unknown "no process file descriptor directories were readable"
fi

printf '%5s %7s %10s %7s  %s\n' "USE%" "FDS" "SOFT_LIMIT" "PID" "COMMAND"
sort -t$'\t' -k1,1 -rn -k2,2 -rn -- "$tmp" |
  awk -F'\t' -v limit="$count" '
    NR <= limit {
      pct = ($3 == "unlimited") ? "-" : $1 "%"
      printf "%5s %7d %10s %7d  %s\n", pct, $2, $3, $4, $5
    }
  '

if ((worst == 0)); then
  printf 'OK: %d readable process(es), none at or above %d%% of their FD soft limit\n' "$checked" "$warn"
else
  if ((worst == 2)); then
    status=CRITICAL
  else
    status=WARNING
  fi
  printf '%s: %d process(es) at or above %d%% of their FD soft limit (%d checked, %d unreadable)\n' \
    "$status" "$over_warn" "$warn" "$checked" "$skipped"
fi
if ((skipped > 0)); then
  printf 'note: %d process(es) skipped due to permission (run as root for complete results)\n' "$skipped" >&2
fi
exit "$worst"
