#!/usr/bin/env bash
# Analyze active systemd timer units for scheduling problems. Reports failed
# timers or failed activated units critically, active timers with no next
# elapse or an overdue next elapse (past --grace) as warnings, and prints
# active timers due within --horizon. Monotonic-only next elapse values are
# approximated with /proc/uptime when no realtime value is reported.
#
# Usage: systemd-timer-analyze.sh [options]
#       --grace SEC     allowed lateness before overdue warning (default: 60)
#       --horizon MIN   list timers elapsing within MIN minutes (default: 1440)
#   -h, --help          show this help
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

grace=60
horizon=1440
while (($#)); do
  case $1 in
    --grace)
      (($# >= 2)) || unknown "missing value for $1"
      grace=$2
      shift 2
      ;;
    --horizon)
      (($# >= 2)) || unknown "missing value for $1"
      horizon=$2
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

[[ $grace =~ ^[0-9]+$ ]] || unknown "--grace must be a non-negative integer"
[[ $horizon =~ ^[1-9][0-9]*$ ]] || unknown "--horizon must be a positive integer"
require_cmd systemctl
require_cmd date

if ! raw=$(systemctl list-units --type=timer --all --plain --no-legend --no-pager 2>&1); then
  detail=$(awk 'NF { line=$0 } END { print line }' <<<"$raw")
  unknown "systemctl list-units failed: ${detail:-exit non-zero}"
fi

timers=()
while IFS= read -r line; do
  [[ -n $line ]] || continue
  unit=${line%%[[:space:]]*}
  if [[ $unit == *.timer ]]; then
    timers+=("$unit")
  fi
done <<<"$raw"

if ((${#timers[@]} == 0)); then
  printf 'OK: no timer unit files found\n'
  exit 0
fi

now=$(date +%s)
horizon_end=$((now + horizon * 60))
worst=0
warnings=0
criticals=0
active=0
upcoming=0

warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
  if ((worst < 1)); then worst=1; fi
}
crit() {
  printf 'CRITICAL: %s\n' "$*"
  criticals=$((criticals + 1))
  worst=2
}

for unit in "${timers[@]}"; do
  if ! props=$(systemctl show --timestamp=unix \
      --property=ActiveState,SubState,Unit,NextElapseUSecRealtime,NextElapseUSecMonotonic \
      "$unit" 2>/dev/null); then
    warn "could not query properties of $unit"
    continue
  fi
  active_state=''
  sub_state=''
  activates=''
  next_rt=''
  next_mono=''
  while IFS= read -r line; do
    case ${line%%=*} in
      ActiveState) active_state=${line#*=} ;;
      SubState) sub_state=${line#*=} ;;
      Unit) activates=${line#*=} ;;
      NextElapseUSecRealtime) next_rt=${line#*=} ;;
      NextElapseUSecMonotonic) next_mono=${line#*=} ;;
    esac
  done <<<"$props"

  if [[ $active_state == failed ]]; then
    crit "timer $unit is failed (${sub_state:-unknown})"
    continue
  fi
  if [[ -n $activates && $activates != "$unit" ]] && systemctl is-failed --quiet "$activates" 2>/dev/null; then
    crit "timer $unit activates failed unit $activates"
  fi
  [[ $active_state == active ]] || continue
  active=$((active + 1))

  next_epoch=''
  if [[ $next_rt =~ ^@([0-9]+) ]]; then
    next_epoch=${BASH_REMATCH[1]}
  elif [[ $next_mono =~ ^([1-9][0-9]*)(us)?$ ]]; then
    if [[ -r /proc/uptime ]]; then
      IFS=' ' read -r up _ < /proc/uptime || up=''
      if [[ $up =~ ^([0-9]+) ]]; then
        now_mono_us=$(awk -v s="${BASH_REMATCH[1]}" 'BEGIN { printf "%.0f", s * 1000000 }')
        delta_us=$((next_mono - now_mono_us))
        if ((delta_us >= 0)); then
          next_epoch=$((now + delta_us / 1000000))
        else
          next_epoch=$((now + delta_us / 1000000))
        fi
      fi
    fi
  fi

  if [[ -z $next_epoch ]]; then
    warn "active timer $unit reports no next elapse"
    continue
  fi

  if ((next_epoch < now - grace)); then
    overdue=$((now - next_epoch))
    warn "timer $unit is overdue by ${overdue}s (scheduled $(date -u -d "@$next_epoch" '+%Y-%m-%d %H:%M:%S UTC'))"
    continue
  fi

  if ((next_epoch <= horizon_end)); then
    if ((next_epoch <= now)); then
      rel='now (within grace)'
    else
      rel="in $((next_epoch - now))s"
    fi
    printf 'UPCOMING: %s (%s)  %s -> %s\n' \
      "$(date -u -d "@$next_epoch" '+%Y-%m-%d %H:%M:%S UTC')" "$rel" "$unit" "${activates:--}"
    upcoming=$((upcoming + 1))
  fi
done

if ((worst == 2)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) across %d active timer(s)\n' \
    "$criticals" "$warnings" "$active"
  exit 2
elif ((worst == 1)); then
  printf 'WARNING: %d warning finding(s) across %d active timer(s)\n' "$warnings" "$active"
  exit 1
fi
printf 'OK: %d active timer(s); none overdue, unscheduled, or failed; %d due within %d minute(s)\n' \
  "$active" "$upcoming" "$horizon"
