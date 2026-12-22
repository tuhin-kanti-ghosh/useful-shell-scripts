#!/usr/bin/env bash
# Monitoring check for failed systemd units using `systemctl --failed`.
#
# Usage: systemd-failed-units.sh [-h]
#
# Exit status: 0 no failed units, 2 one or more failed units, 3 UNKNOWN
#              (systemctl missing or failed to query systemd).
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

while (($#)); do
  case $1 in
    -h|--help)
      usage
      exit 0
      ;;
    *)
      unknown "unknown option: $1"
      ;;
  esac
done

require_cmd systemctl
require_cmd awk

if ! raw=$(systemctl --failed --no-legend --plain --no-pager 2>/dev/null); then
  unknown "systemctl --failed failed (is systemd running?)"
fi
units=$(awk 'NF >= 1 && $1 ~ /\./ { print }' <<<"$raw")
if [[ -z $units ]]; then
  printf 'OK: no failed systemd units\n'
  exit 0
fi

count=$(wc -l <<<"$units")
summary=$(awk '{ printf "%s%s", (n++ ? ", " : ""), $1 }' <<<"$units")
printf 'CRITICAL: %d failed systemd unit(s): %s\n' "$count" "$summary"
exit 2
