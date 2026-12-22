#!/usr/bin/env bash
# Check SMART health for physical disks. Uses lsblk to find TYPE=disk devices
# unless --device is supplied. Unsupported devices (for example virtual disks
# without SMART) are reported as SKIP and do not fail the check.
#
# Usage: smart-health-check.sh [options]
#   -d, --device DEV     check this block device (repeatable)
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

devices=()
while (($#)); do
  case $1 in
    -d|--device)
      (($# >= 2)) || unknown "missing value for $1"
      devices+=("$2")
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

if ((${#devices[@]} == 0)); then
  require_cmd lsblk
  if ! mapfile -t devices < <(lsblk -dn -o NAME,TYPE | awk '$2 == "disk" { print "/dev/" $1 }'); then
    unknown "lsblk failed"
  fi
fi
if ((${#devices[@]} == 0)); then
  printf 'UNKNOWN: no physical disks found\n'
  exit 3
fi

require_cmd smartctl

crit=0
warn=0
unk=0
ok=0
skipped=0

for dev in "${devices[@]}"; do
  if [[ ! -b $dev ]]; then
    printf 'UNKNOWN: not a block device: %s\n' "$dev"
    unk=1
    continue
  fi
  set +e
  output=$(smartctl -H "$dev" 2>&1)
  rc=$?
  set -e

  if grep -qiE 'Permission denied|Operation not permitted' <<<"$output"; then
    printf 'UNKNOWN: %s: permission denied (run as root)\n' "$dev"
    unk=1
    continue
  fi
  if grep -qiE 'SMART support is: Unavailable|Device does not support SMART|Unknown USB bridge|Smartctl open device:.*failed' <<<"$output" && (( (rc & 0x02) != 0 )); then
    if (( (rc & 0x02) != 0 )) && ! grep -qiE 'Unavailable|does not support SMART|Unknown USB bridge' <<<"$output"; then
      printf 'UNKNOWN: %s: smartctl could not open device (exit %d)\n' "$dev" "$rc"
      unk=1
      continue
    fi
    printf 'SKIP: %s: SMART not supported or not exposed\n' "$dev"
    skipped=$((skipped + 1))
    continue
  fi

  if (( (rc & 0x01) != 0 )); then
    printf 'UNKNOWN: %s: smartctl rejected the command line (exit %d)\n' "$dev" "$rc"
    unk=1
    continue
  fi
  if (( (rc & 0x02) != 0 )); then
    if grep -qiE 'Unavailable|does not support SMART|Unknown USB bridge' <<<"$output"; then
      printf 'SKIP: %s: SMART not supported or not exposed\n' "$dev"
      skipped=$((skipped + 1))
    else
      printf 'UNKNOWN: %s: smartctl could not open device (exit %d)\n' "$dev" "$rc"
      unk=1
    fi
    continue
  fi

  if (( (rc & 0x18) != 0 )) || grep -qiE 'overall-health self-assessment test result: FAILED|SMART Health Status: FAILED' <<<"$output"; then
    printf 'CRITICAL: %s: SMART reports a failing disk (exit %d)\n' "$dev" "$rc"
    crit=1
  elif (( (rc & 0xe4) != 0 )); then
    printf 'WARNING: %s: smartctl reported warning bits (exit %d)\n' "$dev" "$rc"
    warn=1
  elif grep -qiE 'overall-health self-assessment test result: PASSED|SMART Health Status: OK' <<<"$output"; then
    printf 'OK: %s: SMART health passed\n' "$dev"
    ok=$((ok + 1))
  else
    printf 'WARNING: %s: smartctl exited 0 but no health result was parsed\n' "$dev"
    warn=1
  fi
done

if ((crit)); then
  exit 2
elif ((warn)); then
  exit 1
elif ((unk)); then
  exit 3
fi
printf 'OK: %d disk(s) healthy, %d skipped\n' "$ok" "$skipped"
exit 0
