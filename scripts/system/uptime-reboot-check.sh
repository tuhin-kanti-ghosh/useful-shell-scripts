#!/usr/bin/env bash
# Report system uptime and boot time, and warn when the host appears to have
# rebooted recently (possible reboot loop), has been up longer than the
# configured maximum, or has a pending reboot marker (for example Debian's
# /run/reboot-required after a kernel or libc upgrade).
#
# Usage: uptime-reboot-check.sh [options]
#       --min-seconds N       warn if uptime < N (default: 300)
#       --max-days N          warn if uptime > N days (default: 30)
#       --uptime-file FILE    read uptime from FILE (default: /proc/uptime)
#       --reboot-marker FILE  check FILE for pending reboot (repeatable;
#                             replaces default /run/reboot-required markers)
#   -h, --help                show this help
#
# Exit status: 0 OK, 1 WARNING, 3 UNKNOWN/usage error.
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

min_seconds=300
max_days=30
uptime_file=/proc/uptime
markers=()
markers_set=false
while (($#)); do
  case $1 in
    --min-seconds)
      (($# >= 2)) || unknown "missing value for $1"
      min_seconds=$2
      shift 2
      ;;
    --max-days)
      (($# >= 2)) || unknown "missing value for $1"
      max_days=$2
      shift 2
      ;;
    --uptime-file)
      (($# >= 2)) || unknown "missing value for $1"
      uptime_file=$2
      shift 2
      ;;
    --reboot-marker)
      (($# >= 2)) || unknown "missing value for $1"
      markers+=("$2")
      markers_set=true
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

[[ $min_seconds =~ ^[0-9]+$ ]] || unknown "--min-seconds must be a non-negative integer"
[[ $max_days =~ ^[1-9][0-9]*$ ]] || unknown "--max-days must be a positive integer"
[[ -r $uptime_file ]] || unknown "uptime file not readable: $uptime_file"
require_cmd awk
require_cmd date

IFS=' ' read -r up_seconds _ <"$uptime_file" || unknown "cannot parse $uptime_file"
up_int=${up_seconds%%.*}
if [[ ! $up_int =~ ^[0-9]+$ ]]; then
  unknown "unexpected uptime format in $uptime_file: ${up_seconds:-empty}"
fi

now=$(date +%s)
boot_epoch=$((now - up_int))
if ((boot_epoch < 0)); then
  boot_epoch=0
fi
boot_human=$(date -u -d "@$boot_epoch" '+%Y-%m-%d %H:%M:%S UTC')
up_human=$(awk -v s="$up_int" 'BEGIN {
  d = int(s / 86400); s %= 86400
  h = int(s / 3600); s %= 3600
  m = int(s / 60); s %= 60
  if (d > 0) printf "%dd %dh %dm %ds", d, h, m, s
  else if (h > 0) printf "%dh %dm %ds", h, m, s
  else if (m > 0) printf "%dm %ds", m, s
  else printf "%ds", s
}')

printf 'uptime: %s (%d seconds)\nboot time: %s\n' "$up_human" "$up_int" "$boot_human"

if ! $markers_set; then
  markers=(/run/reboot-required /var/run/reboot-required /run/reboot-required.pkgs /boot/reboot-required)
fi

worst=0
warnings=0
warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
  if ((worst < 1)); then worst=1; fi
}

if ((up_int < min_seconds)); then
  warn "uptime ${up_int}s is below --min-seconds $min_seconds (recent reboot or reboot loop?)"
fi
max_seconds=$((max_days * 86400))
if ((up_int > max_seconds)); then
  warn "uptime ${up_int}s exceeds --max-days $max_days (review patch/reboot cadence)"
fi

for marker in "${markers[@]}"; do
  if [[ -e $marker ]]; then
    warn "pending reboot marker exists: $marker"
    if [[ -r $marker && -s $marker ]]; then
      while IFS= read -r pkg; do
        [[ -n $pkg ]] || continue
        printf '  packages: %s\n' "$pkg"
      done <"$marker"
    fi
  fi
done

if ((worst == 0)); then
  printf 'OK: uptime is within configured bounds and no reboot marker exists\n'
  exit 0
fi
printf 'WARNING: %d reboot/uptime finding(s)\n' "$warnings"
exit 1
