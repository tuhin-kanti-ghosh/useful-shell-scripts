#!/usr/bin/env bash
# Create a timestamped tar archive of a directory and a SHA-256 checksum.
# The archive is written to a temporary file first, so an interrupted backup
# never leaves a file that looks complete.
#
# Usage: backup-directory.sh [options] SOURCE DESTINATION
#   -n, --name NAME          archive prefix (default: source directory name)
#   -k, --keep COUNT         keep the newest COUNT archives (default: 7)
#   -c, --compression TYPE   gzip or zstd (default: gzip)
#   -e, --exclude PATTERN    tar exclude pattern (repeatable)
#   -h, --help               show this help
#
# Exit status: 0 success, 1 backup failure, 2 usage or configuration error.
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

name=''
keep=7
compression=gzip
excludes=()

while (($#)); do
  case $1 in
    -n|--name)
      (($# >= 2)) || die "missing value for $1"
      name=$2
      shift 2
      ;;
    -k|--keep)
      (($# >= 2)) || die "missing value for $1"
      keep=$2
      shift 2
      ;;
    -c|--compression)
      (($# >= 2)) || die "missing value for $1"
      compression=$2
      shift 2
      ;;
    -e|--exclude)
      (($# >= 2)) || die "missing value for $1"
      excludes+=("$2")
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

(($# == 2)) || { usage >&2; exit 2; }
[[ $keep =~ ^[1-9][0-9]*$ ]] || die "--keep must be a positive integer"
case $compression in
  gzip) extension=tar.gz ;;
  zstd) extension=tar.zst ;;
  *) die "--compression must be gzip or zstd" ;;
esac

require_cmd tar
require_cmd sha256sum
require_cmd realpath
require_cmd flock
[[ $compression == zstd ]] && require_cmd zstd

source_dir=$1
destination=$2
[[ -d $source_dir ]] || die "source is not a directory: $source_dir"
mkdir -p -- "$destination" || die "cannot create destination: $destination"

source_dir=$(realpath -e -- "$source_dir")
destination=$(realpath -e -- "$destination")
[[ $source_dir != "$destination" ]] || die "source and destination are the same directory"
case "$destination/" in
  "$source_dir/"*) die "destination must not be inside source (would back up the archive itself)" ;;
esac

if [[ -z $name ]]; then
  name=$(basename -- "$source_dir")
fi
name=${name//[^A-Za-z0-9._-]/_}
[[ -n $name ]] || die "archive name is empty after sanitizing"

lock_file="$destination/.${name}.backup.lock"
exec 9>"$lock_file"
flock -n 9 || die "another backup for '$name' is already running"

timestamp=$(date -u +%Y%m%dT%H%M%SZ)
final="$destination/${name}-${timestamp}.${extension}"
tmp=$(mktemp --tmpdir="$destination" ".${name}.XXXXXX.partial")
cleanup() {
  rm -f -- "$tmp"
}
trap cleanup EXIT

tar_args=(--create --file "$tmp" --numeric-owner --sparse)
case $compression in
  gzip) tar_args+=(--gzip) ;;
  zstd) tar_args+=(--zstd) ;;
esac
for pattern in "${excludes[@]}"; do
  tar_args+=(--exclude="$pattern")
done

log "archiving $source_dir"
if ! tar "${tar_args[@]}" -C "$(dirname -- "$source_dir")" "$(basename -- "$source_dir")"; then
  die "tar failed; partial archive removed"
fi

if ! mv -- "$tmp" "$final"; then
  die "cannot move completed archive into place"
fi
trap - EXIT

if ! (cd -- "$destination" && sha256sum -- "$(basename -- "$final")" >"$(basename -- "$final").sha256"); then
  die "cannot write checksum for $final"
fi

mapfile -t archives < <(
  find "$destination" -maxdepth 1 -type f -name "${name}-*.${extension}" -printf '%T@\t%p\n' |
    sort -rn |
    cut -f2-
)
if ((${#archives[@]} > keep)); then
  for old in "${archives[@]:keep}"; do
    log "pruning old archive: $old"
    rm -f -- "$old" "$old.sha256"
  done
fi

printf 'archive: %s\n' "$final"
printf 'size: %s\n' "$(du -h -- "$final" | cut -f1)"
printf 'checksum: %s\n' "$(cut -d' ' -f1 "$final.sha256")"
