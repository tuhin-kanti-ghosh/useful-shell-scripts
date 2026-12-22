#!/usr/bin/env bash
# Validate a tar archive and restore it into an existing directory. Archive
# member names are checked for absolute paths and parent-directory traversal
# before anything is extracted. The default is a dry run.
#
# Usage: restore-archive.sh [options] ARCHIVE DESTINATION
#   -a, --apply             extract the archive; default only validates
#   -h, --help              show this help
#
# Exit status: 0 success, 1 extraction or archive failure, 2 usage error.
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

apply=false
while (($#)); do
  case $1 in
    -a|--apply)
      apply=true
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

(($# == 2)) || { usage >&2; exit 2; }
archive=$1
destination=$2
[[ -f $archive ]] || die "archive not found: $archive"
[[ -d $destination ]] || die "destination must already exist: $destination"

require_cmd tar
require_cmd realpath
require_cmd flock
archive=$(realpath -e -- "$archive")
destination=$(realpath -e -- "$destination")

lock_id=$(printf '%s\n' "$destination" | sha256sum | cut -d' ' -f1)
lock_file="${TMPDIR:-/tmp}/restore-archive-${lock_id}.lock"
exec 9>"$lock_file"
flock -n 9 || die "another restore into this destination is already running"

entries=$(tar -tf "$archive") || die "cannot read archive: $archive"
count=0
while IFS= read -r entry; do
  [[ -n $entry ]] || continue
  case $entry in
    /*) die "archive contains an absolute path: $entry" ;;
    ..|../*|*/..|*/../*) die "archive contains a parent path: $entry" ;;
  esac
  count=$((count + 1))
done <<<"$entries"
((count > 0)) || die "archive contains no entries"

if ! $apply; then
  printf 'archive: %s\n' "$archive"
  printf 'destination: %s\n' "$destination"
  printf 'entries: %d\n' "$count"
  printf 'dry run: pass --apply to extract\n'
  exit 0
fi

log "extracting $archive into $destination"
tar_args=(--extract --file "$archive" --directory "$destination" --no-overwrite-dir)
if ((EUID == 0)); then
  tar_args+=(--same-owner --preserve-permissions)
else
  tar_args+=(--no-same-owner)
fi
if ! tar "${tar_args[@]}"; then
  die "extraction failed"
fi
printf 'restored %d entries into %s\n' "$count" "$destination"
