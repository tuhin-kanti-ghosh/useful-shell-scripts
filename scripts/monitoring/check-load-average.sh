#!/usr/bin/env bash
# Monitoring check for 1-minute load average normalised by online CPU count.
# A load of 1.0 per CPU means every CPU has one runnable task. Note that
# /proc/loadavg is host-wide when run inside a container.
#
# Usage: check-load-average.sh [options]
#       --warn PERCPU    warning threshold per CPU (default: 1.0)
#       --crit PERCPU    critical threshold per CPU (default: 2.0)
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

warn=1.0
crit=2.0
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
    -h|--help)
      usage
      exit 0
      ;;
    *)
      unknown "unknown option: $1"
      ;;
  esac
done

num_re='^[0-9]+([.][0-9]+)?$'
[[ $warn =~ $num_re && $crit =~ $num_re ]] || unknown "thresholds must be non-negative numbers"
awk -v w="$warn" -v c="$crit" 'BEGIN { exit !(w < c) }' || unknown "--warn must be less than --crit"
[[ -r /proc/loadavg ]] || unknown "/proc/loadavg is not readable"
require_cmd awk

if command -v nproc >/dev/null 2>&1; then
  cpus=$(nproc 2>/dev/null) || unknown "nproc failed"
else
  cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || unknown "cannot determine online CPU count"
fi
[[ $cpus =~ ^[1-9][0-9]*$ ]] || unknown "invalid CPU count: $cpus"

IFS=' ' read -r load1 load5 load15 _ < /proc/loadavg || unknown "cannot read /proc/loadavg"
result=$(awk -v l1="$load1" -v l5="$load5" -v l15="$load15" -v c="$cpus" -v w="$warn" -v cr="$crit" '
  BEGIN {
    ratio = l1 / c
    if (ratio >= cr) {
      status = "CRITICAL"; rc = 2
    } else if (ratio >= w) {
      status = "WARNING"; rc = 1
    } else {
      status = "OK"; rc = 0
    }
    printf "%s %d %.2f %.2f %.2f %.2f %d %s %s\n", status, rc, l1, l5, l15, ratio, c, w, cr
  }
') || unknown "failed to evaluate load average"
IFS=' ' read -r status rc load1 load5 load15 ratio cpus warn crit <<<"$result"
printf '%s: load1=%s load5=%s load15=%s on %s CPU(s) = %s per CPU (warn %s, crit %s)\n' \
  "$status" "$load1" "$load5" "$load15" "$cpus" "$ratio" "$warn" "$crit"
exit "$rc"
