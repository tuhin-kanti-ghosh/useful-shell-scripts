#!/usr/bin/env bash
# Show pending at(1) jobs from `atq`. atq output format varies between
# implementations, so lines are printed as reported under a job count.
# Non-root users only see their own at queue; run as root to see all jobs.
#
# Usage: at-job-report.sh [-h]
#   -h, --help    show this help
#
# Exit status: 0 success, 1 atq failed, 2 usage error, 3 atq missing.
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

while (($#)); do
  case $1 in
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option or argument: $1"
      ;;
  esac
done

require_cmd atq

set +e
output=$(atq 2>&1)
rc=$?
set -e
if ((rc != 0)); then
  fail "atq failed: ${output:-exit $rc}"
fi

count=0
while IFS= read -r line; do
  [[ -n $line ]] && count=$((count + 1))
done <<<"$output"

if ((count == 0)); then
  printf 'no pending at jobs\n'
  exit 0
fi

printf 'pending at jobs: %d\n' "$count"
printf '%s\n' "$output"
if ((EUID != 0)); then
  printf 'note: non-root atq lists only your own jobs; run as root to see all queues\n'
fi
