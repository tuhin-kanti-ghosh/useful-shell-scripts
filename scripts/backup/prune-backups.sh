#!/usr/bin/env bash
# Delete old backup files by count or age. Only files directly inside DIR
# whose names start with PREFIX and end with SUFFIX are considered.
#
# Usage: prune-backups.sh --prefix PREFIX [options] DIR
#   -p, --prefix PREFIX     required file-name prefix
#   -s, --suffix SUFFIX     file-name suffix (default: .tar.gz)
#   -k, --keep COUNT        keep the newest COUNT files (default: 7)
#   -d, --older-than DAYS   delete files older than DAYS instead of by count
#       --apply             delete candidates; default is a dry run
#   -h, --help              show this help
#
# Exit status: 0 success, 1 failure, 2 usage or configuration error.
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
log() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

prefix=''
suffix='.tar.gz'
keep=7
days=''
mode=count
apply=false

while (($#)); do
  case $1 in
    -p|--prefix)
      (($# >= 2)) || die "missing value for $1"
      prefix=$2
      shift 2
      ;;
    -s|--suffix)
      (($# >= 2)) || die "missing value for $1"
      suffix=$2
      shift 2
      ;;
    -k|--keep)
      (($# >= 2)) || die "missing value for $1"
      keep=$2
      mode=count
      shift 2
      ;;
    -d|--older-than)
      (($# >= 2)) || die "missing value for $1"
      days=$2
      mode=age
      shift 2
      ;;
    --apply)
      apply=true
      shift
      ;;
    --dry-run)
      apply=false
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
[[ -n $prefix ]] || die "--prefix is required"
[[ $prefix != */* && $suffix != */* ]] || die "prefix and suffix must not contain '/'"
[[ $keep =~ ^[1-9][0-9]*$ ]] || die "--keep must be a positive integer"
[[ -z $days || $days =~ ^[1-9][0-9]*$ ]] || die "--older-than must be a positive integer"
[[ -d $1 ]] || die "not a directory: $1"
dir=$(realpath -e -- "$1")
require_cmd find
require_cmd flock

safe_prefix=${prefix//[^A-Za-z0-9._-]/_}
lock_file="$dir/.prune-${safe_prefix}.lock"
exec 9>"$lock_file"
flock -n 9 || die "another prune for prefix '$prefix' is already running"

candidates=()
if [[ $mode == count ]]; then
  mapfile -d '' -t candidates < <(
    find "$dir" -maxdepth 1 -type f -name "${prefix}*${suffix}" -printf '%T@\t%p\0' |
      sort -z -rn |
      cut -z -f2- |
      tail -z -n +"$((keep + 1))"
  )
else
  mapfile -d '' -t candidates < <(
    find "$dir" -maxdepth 1 -type f -name "${prefix}*${suffix}" -mtime +"$days" -print0 |
      sort -z
  )
fi

if ((${#candidates[@]} == 0)); then
  printf 'nothing to prune in %s\n' "$dir"
  exit 0
fi

total_bytes=0
for file in "${candidates[@]}"; do
  size=$(stat -c %s -- "$file")
  total_bytes=$((total_bytes + size))
  if $apply; then
    printf 'deleting %s\n' "$file"
    rm -f -- "$file"
  else
    printf 'would delete %s\n' "$file"
  fi
done

printf '%s %d file(s), %d byte(s)\n' "$([[ $apply == true ]] && echo deleted || echo matched)" "${#candidates[@]}" "$total_bytes"
