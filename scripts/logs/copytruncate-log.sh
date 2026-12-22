#!/usr/bin/env bash
# Rotate an active log file using copytruncate: copy the current contents to a
# timestamped .gz archive, verify it, then truncate the original file in place.
# This works when a process cannot reopen its log, but writes that arrive
# between the copy and the truncate can be lost. Prefer logrotate copytruncate
# or a service signal/reopen when the application supports it.
#
# Usage: copytruncate-log.sh [options] LOGFILE
#   -d, --dest-dir DIR    directory for rotated archives (default: log's directory)
#   -k, --keep N          keep N newest archives (default: 7)
#       --apply           copy and truncate; default is dry run
#   -h, --help            show this help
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

dest_dir=''
keep=7
apply=false
while (($#)); do
  case $1 in
    -d|--dest-dir)
      (($# >= 2)) || die "missing value for $1"
      dest_dir=$2
      shift 2
      ;;
    -k|--keep)
      (($# >= 2)) || die "missing value for $1"
      keep=$2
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
logfile=$1
[[ -f $logfile ]] || die "log file not found: $logfile"
[[ ! -L $logfile ]] || die "refusing to rotate a symlink: $logfile"
[[ $keep =~ ^[1-9][0-9]*$ ]] || die "--keep must be a positive integer"
require_cmd gzip
require_cmd flock
require_cmd sha256sum
require_cmd stat
require_cmd truncate
require_cmd find
require_cmd realpath
require_cmd mktemp
require_cmd chmod
require_cmd date

logfile=$(realpath -e -- "$logfile")
logdir=$(dirname -- "$logfile")
base=$(basename -- "$logfile")
[[ $base != *[*?[]* ]] || die "log filename contains glob characters: $base"
[[ -n $dest_dir ]] || dest_dir=$logdir
mkdir -p -- "$dest_dir" || die "cannot create destination directory: $dest_dir"
dest_dir=$(realpath -e -- "$dest_dir")
size=$(stat -c %s -- "$logfile")
if ((size == 0)); then
  printf 'log file is empty; nothing to rotate: %s\n' "$logfile"
  exit 0
fi

timestamp=$(date -u +%Y%m%dT%H%M%SZ)
final="$dest_dir/${base}.${timestamp}.gz"
if [[ -e $final ]]; then
  die "rotated archive already exists: $final"
fi
if ! $apply; then
  printf 'dry run: would rotate %s (%d bytes) -> %s and truncate original\n' "$logfile" "$size" "$final"
  exit 0
fi

lock_id=$(printf '%s\n' "$logfile" | sha256sum | cut -d' ' -f1)
lock_file="${TMPDIR:-/tmp}/copytruncate-log-${lock_id}.lock"
exec 9>"$lock_file"
flock -n 9 || fail "another rotation of $logfile is already running"

tmp=$(mktemp --tmpdir="$dest_dir" ".${base}.XXXXXX.gz")
cleanup() {
  rm -f -- "$tmp"
}
trap cleanup EXIT

log "compressing $logfile -> $final"
if ! gzip -c -- "$logfile" >"$tmp"; then
  fail "gzip failed while copying $logfile"
fi
if ! gzip -t "$tmp"; then
  fail "compressed copy failed integrity check; original left untouched"
fi
chmod --reference="$logfile" -- "$tmp" 2>/dev/null || chmod 0640 -- "$tmp"
mv -- "$tmp" "$final" || fail "cannot move rotated archive into place"
trap - EXIT

log "truncating $logfile"
truncate -s 0 -- "$logfile" || fail "archive saved as $final, but truncating the original failed"

mapfile -t archives < <(
  find "$dest_dir" -maxdepth 1 -type f -name "${base}.*.gz" -printf '%T@\t%p\n' |
    sort -rn |
    cut -f2-
)
if ((${#archives[@]} > keep)); then
  for old in "${archives[@]:keep}"; do
    log "removing old archive: $old"
    rm -f -- "$old"
  done
fi
printf 'rotated: %s\n' "$final"
