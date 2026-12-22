#!/usr/bin/env bash
# Monitoring check for zombie processes (state Z). Zombies have exited but
# their parent has not reaped them; they hold a PID slot and usually mean the
# parent process needs fixing or restarting.
#
# Usage: zombie-process-check.sh [options]
#       --warn-count N   warning threshold (default: 1)
#       --crit-count N   critical threshold (default: 10)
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

warn_count=1
crit_count=10
while (($#)); do
  case $1 in
    --warn-count)
      (($# >= 2)) || unknown "missing value for $1"
      warn_count=$2
      shift 2
      ;;
    --crit-count)
      (($# >= 2)) || unknown "missing value for $1"
      crit_count=$2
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

[[ $warn_count =~ ^[1-9][0-9]*$ && $crit_count =~ ^[1-9][0-9]*$ ]] || unknown "thresholds must be positive integers"
((warn_count < crit_count)) || unknown "--warn-count must be less than --crit-count"
require_cmd ps
require_cmd awk

if ! raw=$(ps -eo stat=,pid=,ppid=,comm= 2>/dev/null); then
  unknown "ps failed"
fi

zombies=$(awk '$1 ~ /^Z/ {
  cmd = $4
  for (i = 5; i <= NF; i++) cmd = cmd " " $i
  printf "pid=%s ppid=%s cmd=%s; ", $2, $3, cmd
  n++
} END { if (n) printf " COUNT=%d", n }' <<<"$raw")
count=$(awk '$1 ~ /^Z/ { n++ } END { print n + 0 }' <<<"$raw")

if ((count == 0)); then
  printf 'OK: no zombie processes\n'
  exit 0
fi

detail=${zombies% COUNT=*}
if ((count >= crit_count)); then
  printf 'CRITICAL: %d zombie process(es): %s\n' "$count" "$detail"
  exit 2
elif ((count >= warn_count)); then
  printf 'WARNING: %d zombie process(es): %s\n' "$count" "$detail"
  exit 1
fi
printf 'OK: %d zombie process(es), below warning threshold %d\n' "$count" "$warn_count"
