#!/usr/bin/env bash
# Check clock synchronization and offset. Prefers chronyc when present and
# falls back to systemd timedatectl (timesync-status, then show). Reports
# CRITICAL when the clock is unsynchronized or offset exceeds --crit-ms,
# WARNING when offset exceeds --warn-ms or leap status is abnormal.
#
# Usage: time-sync-check.sh [options]
#       --warn-ms N    offset warning threshold in ms (default: 500)
#       --crit-ms N    offset critical threshold in ms (default: 5000)
#   -h, --help         show this help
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

warn_ms=500
crit_ms=5000
while (($#)); do
  case $1 in
    --warn-ms)
      (($# >= 2)) || unknown "missing value for $1"
      warn_ms=$2
      shift 2
      ;;
    --crit-ms)
      (($# >= 2)) || unknown "missing value for $1"
      crit_ms=$2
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

[[ $warn_ms =~ ^[0-9]+$ ]] || unknown "--warn-ms must be a non-negative integer"
[[ $crit_ms =~ ^[0-9]+$ ]] || unknown "--crit-ms must be a non-negative integer"
((crit_ms >= warn_ms)) || unknown "--crit-ms must be >= --warn-ms"
require_cmd awk

offset_raw=''
server=''
stratum=''
leap=''
source=''

extract_field() {
  local key=$1
  awk -F':' -v key="$key" '
    {
      k = $1
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
      if (k == key) {
        v = substr($0, index($0, ":") + 1)
        sub(/^[[:space:]]+/, "", v)
        sub(/[[:space:]]+$/, "", v)
        print v
        exit
      }
    }'
}

classify_offset() {
  awk -v raw="$1" -v warn="$warn_ms" -v crit="$crit_ms" '
    function to_ms(v,   num, suffix) {
      if (!match(v, /^[-+]?[0-9]*\.?[0-9]+/)) return ""
      num = substr(v, RSTART, RLENGTH) + 0
      suffix = substr(v, RSTART + RLENGTH)
      if (suffix == "ms") return num
      if (suffix == "s") return num * 1000
      if (suffix == "ns") return num / 1000000
      if (suffix ~ /s$/) return num / 1000   # us, µs, μs
      return num
    }
    BEGIN {
      ms = to_ms(raw)
      if (ms == "") { print "PARSE_ERROR"; exit 0 }
      a = ms < 0 ? -ms : ms
      printf "MS\t%.3f\n", ms
      if (a >= crit) print "SEVERITY\tCRITICAL"
      else if (a >= warn) print "SEVERITY\tWARNING"
      else print "SEVERITY\tOK"
    }
  '
}

if command -v chronyc >/dev/null 2>&1 && chrony_out=$(chronyc tracking 2>/dev/null) && [[ -n $chrony_out ]]; then
  sys_time=$(extract_field 'System time' <<<"$chrony_out")
  server=$(extract_field 'Reference ID' <<<"$chrony_out")
  stratum=$(extract_field 'Stratum' <<<"$chrony_out")
  leap=$(extract_field 'Leap status' <<<"$chrony_out")
  if [[ -n $sys_time ]]; then
    source='chronyc tracking'
    secs=$(awk '{print $1}' <<<"$sys_time")
    offset_raw="${secs}s"
    printf 'source: %s\nserver/reference: %s\nstratum: %s\nleap: %s\n' \
      "$source" "${server:--}" "${stratum:--}" "${leap:--}"
  fi
fi

if [[ -z $offset_raw ]] && command -v timedatectl >/dev/null 2>&1; then
  if sync_out=$(timedatectl timesync-status --no-pager 2>/dev/null) && [[ -n $sync_out ]]; then
    server=$(extract_field 'Server' <<<"$sync_out")
    stratum=$(extract_field 'Stratum' <<<"$sync_out")
    leap=$(extract_field 'Leap' <<<"$sync_out")
    offset_raw=$(extract_field 'Offset' <<<"$sync_out")
    if [[ -n $offset_raw ]]; then
      source='timedatectl timesync-status'
      printf 'source: %s\nserver: %s\nstratum: %s\nleap: %s\n' \
        "$source" "${server:--}" "${stratum:--}" "${leap:--}"
    fi
  fi
fi

if [[ -z $offset_raw ]] && command -v timedatectl >/dev/null 2>&1; then
  synced=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)
  ntp_enabled=$(timedatectl show -p NTP --value 2>/dev/null || true)
  if [[ $synced == yes ]]; then
    printf 'source: timedatectl show\nsynchronized: yes (NTP=%s); offset not reported by systemd-timesyncd\n' "${ntp_enabled:-unknown}"
    printf 'OK: clock is synchronized (offset unavailable)\n'
    exit 0
  fi
  printf 'source: timedatectl show\nsynchronized: %s (NTP=%s)\n' "${synced:-unknown}" "${ntp_enabled:-unknown}"
  printf 'CRITICAL: system clock is not synchronized\n'
  exit 2
fi

if [[ -z $offset_raw ]]; then
  unknown "neither chronyc nor timedatectl reported clock offset"
fi

parsed=$(classify_offset "$offset_raw" 2>/dev/null) || unknown "failed to parse clock offset: $offset_raw"
offset_line=$(awk -F'\t' '$1 == "MS" { print $2 }' <<<"$parsed")
severity=$(awk -F'\t' '$1 == "SEVERITY" { print $2 }' <<<"$parsed")
if [[ -z $severity ]]; then
  unknown "could not parse clock offset value: $offset_raw"
fi
printf 'offset: %s ms\n' "${offset_line:-unknown}"

if [[ -n ${leap:-} && ${leap,,} != normal ]]; then
  case ${leap,,} in
    *not*synchron*)
      printf 'CRITICAL: clock leap/sync state is abnormal: %s\n' "$leap"
      exit 2
      ;;
    *)
      printf 'WARNING: clock leap status is %s (expected normal)\n' "$leap"
      severity=WARNING
      ;;
  esac
fi

case $severity in
  CRITICAL)
    printf 'CRITICAL: clock offset %s ms exceeds crit threshold %d ms\n' "$offset_line" "$crit_ms"
    exit 2
    ;;
  WARNING)
    printf 'WARNING: clock offset %s ms exceeds warn threshold %d ms\n' "$offset_line" "$warn_ms"
    exit 1
    ;;
  OK)
    printf 'OK: clock synchronized; offset %s ms is within warn threshold %d ms\n' "$offset_line" "$warn_ms"
    exit 0
    ;;
  *)
    unknown "unexpected offset parse result for $offset_raw"
    ;;
esac
