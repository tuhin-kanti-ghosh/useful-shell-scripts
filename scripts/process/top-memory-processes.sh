#!/usr/bin/env bash
# Show the processes using the most resident memory (RSS), largest first.
# A snapshot for quick triage; use a metrics agent for history and alerting.
#
# Usage: top-memory-processes.sh [options]
#   -n, --count N    number of processes to show (default: 15)
#   -h, --help       show this help
#
# Exit status: 0 success, 1 ps failed, 2 usage error, 3 ps missing.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C

SCRIPT=${0##*/}
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}
die() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 2
}
fail() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 1
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

count=15
while (($#)); do
  case $1 in
    -n|--count)
      (($# >= 2)) || die "missing value for $1"
      count=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1"
      ;;
  esac
done

[[ $count =~ ^[1-9][0-9]*$ ]] || die "--count must be a positive integer"
require_cmd ps
require_cmd awk
require_cmd sort

if ! raw=$(ps -eo pid=,user=,rss=,comm= --sort=-rss 2>/dev/null); then
  fail "ps failed"
fi

awk -v limit="$count" '
  NF >= 4 {
    pid = $1; user = $2; rss_kb = $3 + 0
    cmd = $4
    for (i = 5; i <= NF; i++) cmd = cmd " " $i
    if (++n > limit) exit
    printf "%-8s %-12s %10.1f  %s\n", pid, user, rss_kb / 1024, cmd
  }
  BEGIN { printf "%-8s %-12s %10s  %s\n", "PID", "USER", "RSS MiB", "COMMAND" }
' <<<"$raw"
