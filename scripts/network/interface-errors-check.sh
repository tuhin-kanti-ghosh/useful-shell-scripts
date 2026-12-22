#!/usr/bin/env bash
# Monitoring check for cumulative RX/TX errors and drops on interfaces that
# are currently UP (loopback excluded). Counters are since boot, so a single
# old drop can keep this in WARNING until the interface or host is reset; use
# rate-based metrics when you need to page on new errors only.
#
# Usage: interface-errors-check.sh [options]
#       --warn N   warning threshold, total errors+drops per interface (default: 1)
#       --crit N   critical threshold (default: 100)
#   -h, --help     show this help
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

warn=1
crit=100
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

[[ $warn =~ ^[0-9]+$ && $crit =~ ^[0-9]+$ ]] || unknown "thresholds must be non-negative integers"
((warn < crit)) || unknown "--warn must be less than --crit"
require_cmd ip
require_cmd jq

if ! json=$(ip -s -j link 2>/dev/null); then
  unknown "ip -s -j link failed"
fi

rows=$(jq -r '
  .[] | select(.ifname != "lo" and (.operstate // "") == "UP") |
  [
    .ifname,
    ((.stats64.rx.errors // 0) + (.stats64.rx.dropped // 0) +
     (.stats64.tx.errors // 0) + (.stats64.tx.dropped // 0)),
    (.stats64.rx.errors // 0),
    (.stats64.rx.dropped // 0),
    (.stats64.tx.errors // 0),
    (.stats64.tx.dropped // 0)
  ] | @tsv
' <<<"$json" 2>/dev/null) || unknown "failed to parse ip link statistics"

worst=0
checked=0
while IFS=$'\t' read -r iface total rx_err rx_drop tx_err tx_drop; do
  [[ -n $iface ]] || continue
  checked=$((checked + 1))
  if ((total >= crit)); then
    printf 'CRITICAL: %s errors+drops=%d (rx_err=%d rx_drop=%d tx_err=%d tx_drop=%d)\n' \
      "$iface" "$total" "$rx_err" "$rx_drop" "$tx_err" "$tx_drop"
    worst=2
  elif ((total >= warn)); then
    printf 'WARNING: %s errors+drops=%d (rx_err=%d rx_drop=%d tx_err=%d tx_drop=%d)\n' \
      "$iface" "$total" "$rx_err" "$rx_drop" "$tx_err" "$tx_drop"
    if ((worst < 1)); then worst=1; fi
  fi
done <<<"$rows"

if ((checked == 0)); then
  unknown "no non-loopback interfaces are UP"
elif ((worst == 0)); then
  printf 'OK: %d UP interface(s) have no recorded errors or drops\n' "$checked"
fi
exit "$worst"
