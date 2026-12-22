#!/usr/bin/env bash
# Monitoring check for the filesystem holding Docker's data root. With no
# --path, the Docker daemon is asked for its root directory; that also verifies
# the daemon is reachable.
#
# Usage: docker-disk-usage.sh [options]
#   --path DIR        check this filesystem instead of Docker's root
#   --warn PERCENT    warning threshold (default: 80)
#   --crit PERCENT    critical threshold (default: 90)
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

path=''
warn=80
crit=90

while (($#)); do
  case $1 in
    --path)
      (($# >= 2)) || unknown "missing value for $1"
      path=$2
      shift 2
      ;;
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

[[ $warn =~ ^[0-9]+$ && $crit =~ ^[0-9]+$ ]] || unknown "thresholds must be integers"
((warn < crit && crit <= 100)) || unknown "thresholds must satisfy warn < crit <= 100"
require_cmd df
require_cmd awk
require_cmd timeout

if [[ -z $path ]]; then
  require_cmd docker
  path=$(timeout "${CHECK_TIMEOUT:-10}" docker info --format '{{.DockerRootDir}}' 2>/dev/null) ||
    { printf 'CRITICAL: Docker daemon is not reachable\n'; exit 2; }
  [[ -n $path ]] || { printf 'UNKNOWN: Docker did not report a root directory\n'; exit 3; }
fi
[[ -d $path ]] || { printf 'UNKNOWN: directory does not exist: %s\n' "$path"; exit 3; }

IFS=$' \t' read -r filesystem blocks used avail percent mount < <(df -P -k -- "$path" | awk 'NR == 2') || true
[[ -n ${percent:-} ]] || { printf 'UNKNOWN: df produced no result for %s\n' "$path"; exit 3; }
percent=${percent%\%}
[[ $percent =~ ^[0-9]+$ ]] || { printf 'UNKNOWN: could not parse df output for %s\n' "$path"; exit 3; }

message="$mount is ${percent}% full (${used}K used, ${avail}K available)"
if ((percent >= crit)); then
  printf 'CRITICAL: %s\n' "$message"
  exit 2
elif ((percent >= warn)); then
  printf 'WARNING: %s\n' "$message"
  exit 1
fi
printf 'OK: %s\n' "$message"
