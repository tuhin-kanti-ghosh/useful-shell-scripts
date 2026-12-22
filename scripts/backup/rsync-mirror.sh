#!/usr/bin/env bash
# Mirror a directory with rsync. The default is a dry run; --apply is required
# before anything is transferred or deleted. Trailing slashes are normalized so
# the contents of SRC are copied into DEST, not DEST/SRC.
#
# Usage: rsync-mirror.sh [options] SRC DEST
#   -n, --dry-run           show what would change (default)
#       --apply             perform the transfer
#       --delete            delete files in DEST that are absent from SRC
#   -e, --exclude PATTERN   rsync exclude pattern (repeatable)
#       --rsh COMMAND       remote shell command for rsync -e
#       --bwlimit KBPS      limit bandwidth in KiB/s
#   -h, --help              show this help
#
# Exit status: 0 success (including rsync code 24 for vanished source files),
#              1 failure, 2 usage or configuration error.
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
delete=false
rsh=''
bwlimit=''
excludes=()

while (($#)); do
  case $1 in
    -n|--dry-run)
      apply=false
      shift
      ;;
    --apply)
      apply=true
      shift
      ;;
    --delete)
      delete=true
      shift
      ;;
    -e|--exclude)
      (($# >= 2)) || die "missing value for $1"
      excludes+=("$2")
      shift 2
      ;;
    --rsh)
      (($# >= 2)) || die "missing value for $1"
      rsh=$2
      shift 2
      ;;
    --bwlimit)
      (($# >= 2)) || die "missing value for $1"
      bwlimit=$2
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
[[ -n $bwlimit && ! $bwlimit =~ ^[1-9][0-9]*$ ]] && die "--bwlimit must be a positive integer"

src=$1
dest=$2
[[ -n $src && -n $dest ]] || die "source and destination must not be empty"
src=${src%/}/
dest=${dest%/}/

if [[ $src != *:* ]]; then
  [[ -d $src ]] || die "source is not a directory: $src"
fi

if [[ $dest == *:* ]]; then
  remote_path=${dest#*:}
  [[ -n $remote_path && $remote_path != "/" ]] || die "refusing to mirror into a remote root path"
else
  [[ $dest != "/" ]] || die "refusing to mirror into /"
  mkdir -p -- "$dest" || die "cannot create destination: $dest"
fi

require_cmd rsync
require_cmd flock
require_cmd sha256sum

lock_id=$(printf '%s\n%s\n' "$src" "$dest" | sha256sum | cut -d' ' -f1)
lock_file="${TMPDIR:-/tmp}/rsync-mirror-${lock_id}.lock"
exec 9>"$lock_file"
flock -n 9 || die "another mirror for this source/destination pair is already running"

args=(--archive --hard-links --acls --xattrs --numeric-ids --partial --human-readable --stats)
if $delete; then
  args+=(--delete --delete-delay)
fi
$apply || args+=(--dry-run)
[[ -n $rsh ]] && args+=(--rsh "$rsh")
[[ -n $bwlimit ]] && args+=(--bwlimit "$bwlimit")
for pattern in "${excludes[@]}"; do
  args+=(--exclude="$pattern")
done

log "$($apply && echo mirroring || echo 'dry run:') $src -> $dest"
set +e
rsync "${args[@]}" -- "$src" "$dest"
rc=$?
set -e
if ((rc == 24)); then
  log "rsync reported vanished source files (code 24); treating as success"
  rc=0
fi
exit "$rc"
