#!/usr/bin/env bash
# List loaded systemd timer units with their active state, next elapse, last
# trigger, and activated unit. Fails critically when a timer or the service it
# activates is in the failed state. Disabled timers are intentionally shown as
# inactive and are not treated as failures.
#
# Usage: systemd-timer-report.sh [-h]
#
# Exit status: 0 OK, 1 WARNING (a timer could not be queried), 2 CRITICAL
#              (failed timer or activated unit), 3 UNKNOWN/usage error.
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
require_cmd date
require_cmd awk

if ! raw=$(systemctl list-units --type=timer --all --plain --no-legend --no-pager 2>/dev/null); then
  unknown "systemctl list-units failed (is systemd running?)"
fi
mapfile -t timers < <(awk 'NF >= 1 && $1 ~ /\.timer$/ { print $1 }' <<<"$raw")

if ((${#timers[@]} == 0)); then
  printf 'OK: no timer units found\n'
  exit 0
fi

format_timestamp() {
  local value=$1 epoch=''
  if [[ -z $value || $value == n/a ]]; then
    printf 'n/a'
    return
  elif [[ $value =~ ^@([0-9]+)$ ]]; then
    epoch=${BASH_REMATCH[1]}
  elif [[ $value =~ ^[0-9]+$ ]] && ((value > 0)); then
    # Some systemd versions report raw microseconds instead of formatted text.
    epoch=$((value / 1000000))
  fi
  if [[ -n $epoch ]]; then
    date -u -d "@$epoch" '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || printf '%s' "$value"
  else
    date -u -d "$value" '+%Y-%m-%d %H:%M:%S UTC' 2>/dev/null || printf '%s' "$value"
  fi
}

printf '%-28s %-9s %-22s %-22s %s\n' "TIMER" "ACTIVE" "NEXT" "LAST" "ACTIVATES"
worst=0
failures=0
warnings=0
total=0
for unit in "${timers[@]}"; do
  total=$((total + 1))
  if ! props=$(systemctl show --timestamp=unix --property=ActiveState,SubState,Unit,NextElapseUSecRealtime,LastTriggerUSec "$unit" 2>/dev/null); then
    printf 'WARNING: could not query properties of %s\n' "$unit"
    warnings=$((warnings + 1))
    if ((worst < 1)); then worst=1; fi
    continue
  fi
  active=''; sub=''; activates=''; next_usec=''; last_usec=''
  while IFS= read -r line; do
    case ${line%%=*} in
      ActiveState) active=${line#*=} ;;
      SubState) sub=${line#*=} ;;
      Unit) activates=${line#*=} ;;
      NextElapseUSecRealtime) next_usec=${line#*=} ;;
      LastTriggerUSec) last_usec=${line#*=} ;;
    esac
  done <<<"$props"

  next_str=$(format_timestamp "$next_usec")
  last_str=$(format_timestamp "$last_usec")
  note=''
  if [[ $active == failed ]]; then
    note=" timer is failed"
    failures=$((failures + 1))
    worst=2
  elif [[ $active == active && -n $activates ]] && systemctl is-failed --quiet "$activates" 2>/dev/null; then
    note=" activated unit $activates is failed"
    failures=$((failures + 1))
    worst=2
  fi
  printf '%-28s %-9s %-22s %-22s %s%s\n' "$unit" "${active:-unknown}" "$next_str" "$last_str" "${activates:--}" "$note"
done

if ((failures > 0)); then
  printf 'CRITICAL: %d failure(s) across %d timer unit(s)\n' "$failures" "$total"
elif ((warnings > 0)); then
  printf 'WARNING: %d timer unit(s) could not be queried\n' "$warnings"
else
  printf 'OK: %d timer unit(s) present, none failed\n' "$total"
fi
exit "$worst"
