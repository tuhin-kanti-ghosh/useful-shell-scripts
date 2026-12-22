#!/usr/bin/env bash
# Find and optionally remove dangling symlinks under a directory. A broken
# symlink can also mean a required filesystem is not mounted yet, so check
# mounts before using --apply in production.
#
# Usage: broken-symlink-cleanup.sh [options] DIR
#   -m, --max-delete N   refuse to delete more than N links (default: 100)
#       --apply          remove broken symlinks; default is dry run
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

max_delete=100
apply=false
while (($#)); do
  case $1 in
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
[[ $max_delete =~ ^[1-9][0-9]*$ ]] || die "--max-delete must be a positive integer"
require_cmd find
require_cmd mktemp
require_cmd realpath

dir=$(realpath -e -- "$dir")
tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT

if ! find "$dir" -xdev -type l ! -exec test -e {} \; -print0 >"$tmp"; then
  fail "find failed; no links were removed"
fi
mapfile -d '' -t links <"$tmp"
count=${#links[@]}
if ((count == 0)); then
  printf 'no broken symlinks found under %s\n' "$dir"
  exit 0
fi
if $apply && ((count > max_delete)); then
  fail "refusing to delete $count links: exceeds --max-delete $max_delete"
fi

printf '%s %d broken symlink(s)\n' "$($apply && echo removing || echo 'dry run, found')" "$count"
for link in "${links[@]}"; do
  if $apply; then
    printf 'remove %s\n' "$link"
    rm -f -- "$link" || fail "failed to remove $link"
  else
    printf 'broken %s\n' "$link"
  fi
done
$apply && log "removed $count broken symlink(s)"
