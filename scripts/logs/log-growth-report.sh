#!/usr/bin/env bash
# Sample file sizes twice and report the fastest-growing matching files.
# Read-only; intended for spotting noisy or leaking logs. Files that shrink
# during the interval (rotated or truncated) are counted separately rather
# than shown as negative growth.
#
# Usage: log-growth-report.sh [options] DIR
#   -i, --interval SEC    seconds between samples (default: 10)
#   -n, --count N         number of files to print (default: 10)
#   -p, --pattern GLOB    filename pattern (default: *.log)
#   -h, --help            show this help
#
# Exit status: 0 success, 2 usage error.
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
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

interval=10
count=10
pattern='*.log'
while (($#)); do
  case $1 in
    -i|--interval)
      (($# >= 2)) || die "missing value for $1"
      interval=$2
      shift 2
      ;;
    -n|--count)
      (($# >= 2)) || die "missing value for $1"
      count=$2
      shift 2
      ;;
    -p|--pattern)
      (($# >= 2)) || die "missing value for $1"
      pattern=$2
      shift 2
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
[[ $interval =~ ^[1-9][0-9]*$ ]] || die "--interval must be a positive integer"
[[ $count =~ ^[1-9][0-9]*$ ]] || die "--count must be a positive integer"
[[ -n $pattern ]] || die "--pattern must not be empty"
require_cmd find
require_cmd stat
require_cmd sleep
require_cmd sort
require_cmd awk
require_cmd realpath
require_cmd mktemp

dir=$(realpath -e -- "$dir")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
start="$work/start"
growth="$work/growth"
err="$work/err"

set +e
find "$dir" -xdev -type f -name "$pattern" -printf '%s\t%p\0' >"$start" 2>"$err"
find_rc=$?
set -e
if ((find_rc != 0)); then
  printf '%s: warning: find reported errors (run as root for complete results)\n' "$SCRIPT" >&2
  head -n 5 "$err" >&2 || true
fi
if [[ ! -s $start ]]; then
  printf 'no files matching %s under %s\n' "$pattern" "$dir"
  exit 0
fi

printf 'sampling %s for %ds...\n' "$dir" "$interval" >&2
sleep "$interval"

total=0
shrunk=0
: >"$growth"
while IFS=$'\t' read -r -d '' before file; do
  total=$((total + 1))
  if [[ ! -f $file ]]; then
    continue
  fi
  after=$(stat -c %s -- "$file" 2>/dev/null || continue)
  delta=$((after - before))
  if ((delta > 0)); then
    printf '%s\t%s\n' "$delta" "$file" >>"$growth"
  elif ((delta < 0)); then
    shrunk=$((shrunk + 1))
  fi
done <"$start"

if [[ ! -s $growth ]]; then
  printf 'no growth observed across %d file(s) in %ds' "$total" "$interval"
  ((shrunk > 0)) && printf ' (%d rotated/truncated)' "$shrunk"
  printf '\n'
  exit 0
fi

printf '%-12s %14s  %s\n' "GROWTH" "RATE" "FILE"
sort -rn -- "$growth" |
  awk -F'\t' -v max="$count" -v interval="$interval" '
    function human(bytes, units, i, val) {
      split("B KiB MiB GiB TiB", units, " ")
      val = bytes
      i = 1
      while (val >= 1024 && i < 5) { val /= 1024; i++ }
      return sprintf("%.1f %s", val, units[i])
    }
    NR <= max {
      printf "%-12s %11.1f KiB/s  %s\n", human($1), $1 / 1024 / interval, $2
    }
  '
if ((shrunk > 0)); then
  printf '%d file(s) shrank or rotated during the sample and were not ranked\n' "$shrunk" >&2
fi
