#!/usr/bin/env bash
# Monitoring check for RAM and swap usage based on /proc/meminfo. "Used"
# memory is MemTotal - MemAvailable, which accounts for reclaimable page cache.
#
# Usage: check-memory.sh [options]
#       --warn PERCENT        RAM warning threshold (default: 85)
#       --crit PERCENT        RAM critical threshold (default: 95)
#       --warn-swap PERCENT   swap warning threshold (default: 50)
#       --crit-swap PERCENT   swap critical threshold (default: 80)
#   -h, --help                show this help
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

warn=85
crit=95
warn_swap=50
crit_swap=80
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
    --warn-swap)
      (($# >= 2)) || unknown "missing value for $1"
      warn_swap=$2
      shift 2
      ;;
    --crit-swap)
      (($# >= 2)) || unknown "missing value for $1"
      crit_swap=$2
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

[[ $warn =~ ^[1-9][0-9]*$ && $crit =~ ^[1-9][0-9]*$ ]] || unknown "RAM thresholds must be positive integers"
[[ $warn_swap =~ ^[1-9][0-9]*$ && $crit_swap =~ ^[1-9][0-9]*$ ]] || unknown "swap thresholds must be positive integers"
((warn < crit && crit <= 100)) || unknown "RAM thresholds must satisfy 0 < warn < crit <= 100"
((warn_swap < crit_swap && crit_swap <= 100)) || unknown "swap thresholds must satisfy 0 < warn < crit <= 100"
[[ -r /proc/meminfo ]] || unknown "/proc/meminfo is not readable"

mem_values=$(awk '
  /^MemTotal:/     { total = $2 }
  /^MemAvailable:/ { avail = $2 }
  /^MemFree:/      { free = $2 }
  /^Buffers:/      { buffers = $2 }
  /^Cached:/       { cached = $2 }
  /^SwapTotal:/    { stotal = $2 }
  /^SwapFree:/     { sfree = $2 }
  END {
    if (!avail) avail = free + buffers + cached
    used = total - avail
    if (used < 0) used = 0
    sused = stotal - sfree
    if (sused < 0) sused = 0
    printf "%d %d %d %d %d\n", total, used, stotal, sused, avail
  }
' /proc/meminfo) || unknown "failed to parse /proc/meminfo"
IFS=' ' read -r total_kb used_kb stotal_kb sused_kb avail_kb <<<"$mem_values"
((total_kb > 0)) || unknown "MemTotal is zero or unparsable"

mem_pct=$((used_kb * 100 / total_kb))
swap_pct=0
if ((stotal_kb > 0)); then
  swap_pct=$((sused_kb * 100 / stotal_kb))
fi
mem_mib=$((used_kb / 1024))
total_mib=$((total_kb / 1024))
swap_mib=$((sused_kb / 1024))
stotal_mib=$((stotal_kb / 1024))

status=OK
rc=0
if ((mem_pct >= crit || (stotal_kb > 0 && swap_pct >= crit_swap))); then
  status=CRITICAL
  rc=2
elif ((mem_pct >= warn || (stotal_kb > 0 && swap_pct >= warn_swap))); then
  status=WARNING
  rc=1
fi

if ((stotal_kb > 0)); then
  printf '%s: RAM %d%% used (%d/%d MiB), swap %d%% used (%d/%d MiB)\n' \
    "$status" "$mem_pct" "$mem_mib" "$total_mib" "$swap_pct" "$swap_mib" "$stotal_mib"
else
  printf '%s: RAM %d%% used (%d/%d MiB), no swap configured\n' \
    "$status" "$mem_pct" "$mem_mib" "$total_mib"
fi
exit "$rc"
