#!/usr/bin/env bash
# Delete regular files older than a number of days under a directory. The
# default is a dry run; --apply is required for deletion. The search stays on
# one filesystem and aborts if more candidates are found than --max-delete.
#
# Usage: stale-file-cleanup.sh [options] DIR
#   -d, --days N         match files modified more than N*24h ago (default: 30)
#   -p, --pattern GLOB   only match this filename pattern (default: *)
#   -m, --max-delete N   safety cap before deleting anything (default: 100)
#       --apply          delete matched files; default is dry run
#   -h, --help           show this help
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
fail() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 1
}
log() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

days=30
pattern='*'
max_delete=100
apply=false

while (($#)); do
  case $1 in
    -d|--days)
      (($# >= 2)) || die "missing value for $1"
      days=$2
      shift 2
      ;;
    -p|--pattern)
      (($# >= 2)) || die "missing value for $1"
      pattern=$2
      shift 2
      ;;
    -m|--max-delete)
      (($# >= 2)) || die "missing value for $1"
      max_delete=$2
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
dir=$1
[[ -d $dir ]] || die "not a directory: $dir"
[[ $days =~ ^[1-9][0-9]*$ ]] || die "--days must be a positive integer"
[[ $max_delete =~ ^[1-9][0-9]*$ ]] || die "--max-delete must be a positive integer"
[[ -n $pattern ]] || die "--pattern must not be empty"
require_cmd find
require_cmd stat
require_cmd mktemp
require_cmd realpath

dir=$(realpath -e -- "$dir")
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT

if ! find "$dir" -xdev -type f -mtime +"$days" -name "$pattern" -print0 >"$tmp"; then
  fail "find failed; no files were deleted"
fi
mapfile -d '' -t files <"$tmp"
count=${#files[@]}
if ((count == 0)); then
  printf 'no files older than %d day(s) matched in %s\n' "$days" "$dir"
  exit 0
fi

total_bytes=0
for file in "${files[@]}"; do
  size=$(stat -c %s -- "$file" 2>/dev/null || echo 0)
  total_bytes=$((total_bytes + size))
done

if $apply && ((count > max_delete)); then
  fail "refusing to delete $count files: exceeds --max-delete $max_delete"
fi

printf '%s %d file(s), %d byte(s)\n' \
  "$($apply && echo deleting || echo 'dry run, matched')" "$count" "$total_bytes"
for file in "${files[@]}"; do
  if $apply; then
    printf 'delete %s\n' "$file"
    rm -f -- "$file" || fail "failed to delete $file"
  else
    printf 'would delete %s\n' "$file"
  fi
done
$apply && log "deleted $count file(s)"
