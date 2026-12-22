#!/usr/bin/env bash
# Show the largest directories inside a path without crossing filesystem
# boundaries (unless --cross-filesystems is given). Run as root to include
# directories your user cannot read; suppressed permission errors are normal.
#
# Usage: top-dirs.sh [options] PATH
#   -d, --depth N             directory depth to measure (default: 1)
#   -c, --count N             number of entries to print (default: 15)
#       --cross-filesystems   allow du to cross mount points
#   -h, --help                show this help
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
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

depth=1
count=15
cross=false
while (($#)); do
  case $1 in
    -d|--depth)
      (($# >= 2)) || die "missing value for $1"
      depth=$2
      shift 2
      ;;
    -c|--count)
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
path=$1
[[ -d $path ]] || die "not a directory: $path"
[[ $depth =~ ^[1-9][0-9]*$ ]] || die "--depth must be a positive integer"
[[ $count =~ ^[1-9][0-9]*$ ]] || die "--count must be a positive integer"
require_cmd du
require_cmd awk
require_cmd sort

path=$(realpath -e -- "$path")
du_args=(-k --max-depth="$depth")
$cross || du_args+=(-x)

# awk consumes every sorted line and only prints the first N, avoiding the
# SIGPIPE that `head` would cause under pipefail.
du "${du_args[@]}" -- "$path" 2>/dev/null |
  awk -F'\t' -v root="$path" '$2 != root { print $1 "\t" $2 }' |
  sort -t$'\t' -k1,1 -rn |
  awk -F'\t' -v n="$count" 'NR <= n { printf "%10.1f MiB  %s\n", $1 / 1024, $2 }'
