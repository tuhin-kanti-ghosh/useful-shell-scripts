#!/usr/bin/env bash
# Show systemd's boot timing summary and the slowest units from the most
# recent boot using `systemd-analyze time` and `systemd-analyze blame`.
# Read-only. In containers or systems not booted with systemd, systemd-analyze
# may have no boot data; the script reports that as an error instead of
# inventing numbers.
#
# Usage: systemd-boot-report.sh [options]
#   -n, --count N   number of slow units to show (default: 10)
#   -h, --help      show this help
#
# Exit status: 0 success, 1 systemd-analyze failed, 2 usage error,
#              3 systemd-analyze missing.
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

count=10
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
require_cmd systemd-analyze
require_cmd awk

if ! time_output=$(systemd-analyze time 2>&1); then
  fail "systemd-analyze time failed (not booted with systemd or no boot data): ${time_output##*$'\n'}"
fi
printf '%s\n\n' "$time_output"
printf 'Slowest %d unit(s):\n' "$count"
if ! blame_output=$(systemd-analyze blame --no-pager 2>&1); then
  fail "systemd-analyze blame failed: ${blame_output##*$'\n'}"
fi
awk -v limit="$count" 'NR <= limit { print }' <<<"$blame_output"
