#!/usr/bin/env bash
# Check the size of Docker json-file container logs. Docker should normally
# rotate these via daemon.json max-size/max-file; this check catches containers
# that are missing that configuration. The script is read-only and usually
# needs root to stat the log files under Docker's data root.
#
# Usage: docker-log-size.sh [options]
#   --warn-mb MB      warning threshold per log (default: 100)
#   --crit-mb MB      critical threshold per log (default: 500)
#   -h, --help        show this help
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

warn_mb=100
crit_mb=500
while (($#)); do
  case $1 in
    --warn-mb)
      (($# >= 2)) || unknown "missing value for $1"
      warn_mb=$2
      shift 2
      ;;
    --crit-mb)
      (($# >= 2)) || unknown "missing value for $1"
      crit_mb=$2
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

[[ $warn_mb =~ ^[1-9][0-9]*$ && $crit_mb =~ ^[1-9][0-9]*$ ]] || unknown "thresholds must be positive integers"
((warn_mb < crit_mb)) || unknown "--warn-mb must be less than --crit-mb"
require_cmd docker
require_cmd timeout
require_cmd stat

if ! ids=$(timeout "${CHECK_TIMEOUT:-10}" docker ps -aq 2>/dev/null); then
  printf 'UNKNOWN: cannot talk to Docker daemon\n'
  exit 3
fi

warn_bytes=$((warn_mb * 1024 * 1024))
crit_bytes=$((crit_mb * 1024 * 1024))
worst=0
checked=0
largest_name=''
largest_bytes=0

while IFS= read -r id; do
  [[ -n $id ]] || continue
  info=$(timeout "${CHECK_TIMEOUT:-10}" docker inspect --format '{{.Name}}|{{.LogPath}}' "$id" 2>/dev/null) ||
    { printf 'UNKNOWN: failed to inspect container %s\n' "$id"; exit 3; }
  IFS='|' read -r name log_path <<<"$info"
  name=${name#/}
  [[ -n $log_path ]] || continue
  if [[ ! -e $log_path ]]; then
    continue
  fi
  if [[ ! -r $log_path ]]; then
    printf 'UNKNOWN: cannot read log file for container %s (run as root)\n' "$name"
    exit 3
  fi
  size=$(stat -c %s -- "$log_path")
  checked=$((checked + 1))
  if ((size > largest_bytes)); then
    largest_bytes=$size
    largest_name=$name
  fi
  if ((size >= crit_bytes)); then
    printf 'CRITICAL: container %s log is %d MiB (%s)\n' "$name" "$((size / 1024 / 1024))" "$log_path"
    worst=2
  elif ((size >= warn_bytes)); then
    printf 'WARNING: container %s log is %d MiB (%s)\n' "$name" "$((size / 1024 / 1024))" "$log_path"
    if ((worst < 1)); then worst=1; fi
  fi
done <<<"$ids"

if ((worst == 0)); then
  if ((checked == 0)); then
    printf 'OK: no json-file container logs found\n'
  else
    printf 'OK: %d container log(s) checked; largest is %s at %d MiB\n' \
      "$checked" "$largest_name" "$((largest_bytes / 1024 / 1024))"
  fi
fi
exit "$worst"
