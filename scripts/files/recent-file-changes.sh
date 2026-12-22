#!/usr/bin/env bash
# List regular files modified within the last N minutes under a directory,
# newest first. Useful after a deployment or as a quick incident-response
# triage; it is read-only and does not follow symlinks.
#
# Usage: recent-file-changes.sh [options] PATH
#   -m, --minutes N          modified within the last N minutes (default: 60)
#   -l, --limit N            maximum entries to print (default: 100)
#       --cross-filesystems  descend into mounted filesystems
#   -h, --help               show this help
#
# Exit status: 0 success, 1 find failure, 2 usage error.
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

minutes=60
limit=100
cross=false
while (($#)); do
  case $1 in
    -m|--minutes)
      (($# >= 2)) || die "missing value for $1"
      minutes=$2
      shift 2
      ;;
    -l|--limit)
      (($# >= 2)) || die "missing value for $1"
      limit=$2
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
path=$1
[[ -e $path ]] || die "path not found: $path"
[[ $minutes =~ ^[1-9][0-9]*$ ]] || die "--minutes must be a positive integer"
[[ $limit =~ ^[1-9][0-9]*$ ]] || die "--limit must be a positive integer"
require_cmd find
require_cmd sort
require_cmd date
require_cmd realpath
require_cmd mktemp

path=$(realpath -e -- "$path")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
raw="$work/raw"
sorted="$work/sorted"
err="$work/err"

find_args=("$path" -xdev -type f -mmin -"$minutes" -printf '%T@\t%p\0')
if $cross; then
  find_args=("$path" -type f -mmin -"$minutes" -printf '%T@\t%p\0')
fi
set +e
find "${find_args[@]}" >"$raw" 2>"$err"
find_rc=$?
set -e
if ((find_rc != 0)); then
  printf '%s: warning: find reported errors (run as root for complete results)\n' "$SCRIPT" >&2
  head -n 5 "$err" >&2 || true
fi
sort -z -rn -- "$raw" >"$sorted"

count=0
while IFS=$'\t' read -r -d '' epoch file; do
  count=$((count + 1))
  if ((count > limit)); then
    printf '... output limited to %d entries\n' "$limit"
    break
  fi
  when=$(date -u -d "@${epoch%.*}" +%FT%TZ)
  printf '%s  %s\n' "$when" "$file"
done <"$sorted"
if ((count == 0)); then
  printf 'no files modified in the last %d minute(s) under %s\n' "$minutes" "$path"
fi
