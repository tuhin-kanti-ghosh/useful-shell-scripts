#!/usr/bin/env bash
# Find files that have been unlinked from the filesystem but are still held
# open, usually by a process that kept writing to a rotated log file. The space
# is not released until the process closes the descriptor or is restarted.
# Run as root to see processes owned by other users.
#
# Usage: deleted-open-files.sh [options]
#   --min-mb N       only report files at least N MiB (default: 1)
#   -h, --help       show this help
#
# Exit status: 0 none found, 1 files found, 2 usage error, 3 lsof missing.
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
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

min_mb=1
while (($#)); do
  case $1 in
    --min-mb)
      (($# >= 2)) || die "missing value for $1"
      min_mb=$2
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

[[ $min_mb =~ ^[0-9]+$ ]] || die "--min-mb must be a non-negative integer"
require_cmd lsof
require_cmd mktemp
require_cmd sort
require_cmd awk

min_bytes=$((min_mb * 1024 * 1024))
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT

set +e
lsof_output=$(lsof -nP +L1 -F pcsn 2>/dev/null)
lsof_rc=$?
set -e
if ((lsof_rc != 0 && lsof_rc != 1)); then
  printf '%s: lsof failed with exit %d\n' "$SCRIPT" "$lsof_rc" >&2
  exit 3
fi

pid=''
cmd=''
size=0
while IFS= read -r line; do
  case $line in
    p*) pid=${line#p} ;;
    c*) cmd=${line#c} ;;
    s*)
      value=${line#s}
      if [[ $value =~ ^[0-9]+$ ]]; then
        size=$value
      else
        size=0
      fi
      ;;
    n*)
      path=${line#n}
      if ((size >= min_bytes)); then
        printf '%s\t%s\t%s\t%s\n' "$size" "$pid" "$cmd" "$path" >>"$tmp"
      fi
      size=0
      ;;
  esac
done <<<"$lsof_output"

if [[ ! -s $tmp ]]; then
  printf 'OK: no deleted open files at or above %d MiB\n' "$min_mb"
  exit 0
fi

count=$(wc -l <"$tmp")
printf '%s\n' "Found $count deleted open file(s):"
sort -t$'\t' -k1,1 -rn -- "$tmp" |
  awk -F'\t' '{ printf "%9.1f MiB  pid=%s  cmd=%s  %s\n", $1 / 1048576, $2, $3, $4 }'
exit 1
