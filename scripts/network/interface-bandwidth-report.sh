#!/usr/bin/env bash
# Sample /sys/class/net byte counters and report average RX/TX throughput for
# selected interfaces. With no interfaces given, all non-loopback UP
# interfaces are sampled. Rates are averaged over the interval.
#
# Usage: interface-bandwidth-report.sh [options] [INTERFACE...]
#       --interval SEC   sample window in seconds (default: 2)
#   -h, --help           show this help
#
# Exit status: 0 success, 1 read failure, 2 usage error, 3 sysfs unavailable.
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
log() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

interval=2
interfaces=()
while (($#)); do
  case $1 in
    --interval)
      (($# >= 2)) || die "missing value for $1"
      interval=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      interfaces+=("$@")
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      interfaces+=("$@")
      break
      ;;
  esac
done

[[ $interval =~ ^[1-9][0-9]*$ ]] || die "--interval must be a positive integer"
[[ -d /sys/class/net ]] || { printf '%s: /sys/class/net is not available\n' "$SCRIPT" >&2; exit 3; }
require_cmd awk
require_cmd sleep

if ((${#interfaces[@]} == 0)); then
  for entry in /sys/class/net/*; do
    name=${entry##*/}
    [[ -r $entry/operstate ]] || continue
    [[ $name == lo ]] && continue
    [[ $(<"$entry/operstate") == up ]] || continue
    interfaces+=("$name")
  done
fi
((${#interfaces[@]} > 0)) || fail "no non-loopback UP interfaces found"

declare -A rx_before=() tx_before=()
sampled=()
for iface in "${interfaces[@]}"; do
  [[ $iface =~ ^[A-Za-z0-9_.:-]+$ ]] || die "invalid interface name: $iface"
  stats="/sys/class/net/$iface/statistics"
  if [[ ! -r $stats/rx_bytes || ! -r $stats/tx_bytes ]]; then
    log "skipping $iface: interface not found or counters unreadable"
    continue
  fi
  rx_before[$iface]=$(<"$stats/rx_bytes") || fail "cannot read RX counters for $iface"
  tx_before[$iface]=$(<"$stats/tx_bytes") || fail "cannot read TX counters for $iface"
  sampled+=("$iface")
done
((${#sampled[@]} > 0)) || fail "none of the requested interfaces could be sampled"

log "sampling ${#sampled[@]} interface(s) for ${interval}s"
sleep "$interval"

printf '%-12s %12s %12s\n' "INTERFACE" "RX Mbit/s" "TX Mbit/s"
ok=0
for iface in "${sampled[@]}"; do
  stats="/sys/class/net/$iface/statistics"
  if [[ ! -r $stats/rx_bytes || ! -r $stats/tx_bytes ]]; then
    log "interface disappeared while sampling: $iface"
    continue
  fi
  rx_after=$(<"$stats/rx_bytes") || fail "cannot read RX counters for $iface"
  tx_after=$(<"$stats/tx_bytes") || fail "cannot read TX counters for $iface"
  drx=$((rx_after - rx_before[$iface]))
  dtx=$((tx_after - tx_before[$iface]))
  # Counter resets can make a delta negative when the interface was recreated.
  if ((drx < 0)); then drx=0; fi
  if ((dtx < 0)); then dtx=0; fi
  awk -v name="$iface" -v rx="$drx" -v tx="$dtx" -v secs="$interval" '
    BEGIN { printf "%-12s %12.2f %12.2f\n", name, rx * 8 / secs / 1000000, tx * 8 / secs / 1000000 }
  '
  ok=$((ok + 1))
done
((ok > 0)) || fail "no interfaces could be sampled"
