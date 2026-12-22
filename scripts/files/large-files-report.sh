#!/usr/bin/env bash
# Report the largest files under a directory. Read-only; use it to find disk
# consumers before deciding what to archive or remove. Stays on one filesystem
# unless --cross-filesystems is passed.
#
# Usage: large-files-report.sh [options] DIR
#   -m, --min-mb N           minimum file size in MiB (default: 100)
#   -n, --count N            number of files to print (default: 20)
#       --cross-filesystems  descend into mounted filesystems
#   -h, --help               show this help
#
# Exit status: 0 success, 1 failure, 2 usage error.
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
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

min_mb=100
count=20
cross=false
while (($#)); do
  case $1 in
    -m|--min-mb)
      (($# >= 2)) || die "missing value for $1"
      min_mb=$2
      shift 2
      ;;
    -n|--count)
      (($# >= 2)) || die "missing value for $1"
      count=$2
      shift 2
      ;;
    --cross-filesystems)
      cross=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      break
      ;;
  esac
done

(($# == 1)) || { usage >&2; exit 2; }
dir=$1
[[ -d $dir ]] || die "not a directory: $dir"
[[ $min_mb =~ ^[1-9][0-9]*$ ]] || die "--min-mb must be a positive integer"
[[ $count =~ ^[1-9][0-9]*$ ]] || die "--count must be a positive integer"
require_cmd find
require_cmd sort
require_cmd awk
require_cmd realpath
require_cmd mktemp

dir=$(realpath -e -- "$dir")
min_bytes=$((min_mb * 1024 * 1024))
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT

find_args=("$dir" -xdev -type f -size +"${min_mb}"M -printf '%s\t%p\n')
if $cross; then
  find_args=("$dir" -type f -size +"${min_mb}"M -printf '%s\t%p\n')
fi
if ! find "${find_args[@]}" >"$tmp" 2>/dev/null; then
  fail "find failed while walking $dir"
fi

sort -t$'\t' -k1,1 -rn -- "$tmp" |
  awk -F'\t' -v min="$min_bytes" -v max="$count" '
    function human(bytes, units, i, val) {
      split("B KiB MiB GiB TiB", units, " ")
      val = bytes
      i = 1
      while (val >= 1024 && i < 5) { val /= 1024; i++ }
      return sprintf("%.1f %s", val, units[i])
    }
    $1 >= min && ++shown <= max {
      printf "%12s  %s\n", human($1), $2
    }
    END {
      if (shown == 0) print "no matching files"
    }
  '
