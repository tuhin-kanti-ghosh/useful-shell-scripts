#!/usr/bin/env bash
# Take a consistent online backup of a SQLite database using the .backup
# command, run PRAGMA integrity_check on the copy, compress it, and rotate
# old backups. The source database is opened read-only.
#
# Usage: backup-sqlite.sh --db FILE --output-dir DIR [options]
#   -d, --db FILE           SQLite database file (required)
#   -D, --output-dir DIR    destination directory (required)
#   -k, --keep COUNT        keep newest COUNT backups (default: 7)
#   -h, --help              show this help
#
# Exit status: 0 success, 1 backup failure, 2 usage or configuration error.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C
umask 077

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

db_file=''
output_dir=''
keep=7

while (($#)); do
  case $1 in
    -d|--db)
      (($# >= 2)) || die "missing value for $1"
      db_file=$2
      shift 2
      ;;
    -D|--output-dir)
      (($# >= 2)) || die "missing value for $1"
      output_dir=$2
      shift 2
      ;;
    -k|--keep)
      (($# >= 2)) || die "missing value for $1"
      keep=$2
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
      die "unexpected argument: $1"
      ;;
  esac
done

(($# == 0)) || die "unexpected argument: $1"
[[ -n $db_file ]] || die "--db is required"
[[ -f $db_file ]] || die "database file not found: $db_file"
[[ -n $output_dir ]] || die "--output-dir is required"
[[ $keep =~ ^[1-9][0-9]*$ ]] || die "--keep must be a positive integer"

require_cmd sqlite3
require_cmd gzip
require_cmd sha256sum
require_cmd flock
require_cmd realpath
require_cmd mktemp
require_cmd date

db_file=$(realpath -e -- "$db_file")
mkdir -p -- "$output_dir" || die "cannot create output directory: $output_dir"
output_dir=$(realpath -e -- "$output_dir")
base=$(basename -- "$db_file")
safe_name=${base//[^A-Za-z0-9._-]/_}
[[ -n $safe_name ]] || die "database name is empty after sanitizing"

lock_file="$output_dir/.backup-sqlite-${safe_name}.lock"
exec 9>"$lock_file"
flock -n 9 || die "a backup for '$db_file' is already running"

tmpdir=$(mktemp -d --tmpdir="$output_dir" ".${safe_name}.XXXXXX")
cleanup() {
  rm -rf -- "$tmpdir"
}
trap cleanup EXIT

log "backing up $db_file"
if ! (cd -- "$tmpdir" && sqlite3 -readonly -bail "$db_file" ".timeout 5000" ".backup 'backup.sqlite'"); then
  fail "sqlite3 backup failed for $db_file"
fi

integrity=$(sqlite3 -readonly -bail "$tmpdir/backup.sqlite" "PRAGMA integrity_check;") ||
  fail "integrity_check could not run on the backup"
if [[ $integrity != "ok" ]]; then
  fail "integrity_check failed on the backup: ${integrity:0:200}"
fi

timestamp=$(date -u +%Y%m%dT%H%M%SZ)
final="$output_dir/${safe_name}-${timestamp}.sqlite.gz"
tmp_gz=$(mktemp --tmpdir="$output_dir" ".${safe_name}.XXXXXX.sqlite.gz.partial")
cleanup_gz() {
  rm -rf -- "$tmpdir"
  rm -f -- "$tmp_gz"
}
trap cleanup_gz EXIT
gzip -9 -c "$tmpdir/backup.sqlite" >"$tmp_gz" || fail "gzip failed"
gzip -t "$tmp_gz" || fail "compressed backup failed integrity check"
mv -- "$tmp_gz" "$final" || fail "cannot move backup into place"
rm -rf -- "$tmpdir"
trap - EXIT

(cd -- "$output_dir" && sha256sum -- "$(basename -- "$final")" >"$(basename -- "$final").sha256") ||
  fail "cannot write checksum for $final"

mapfile -t dumps < <(
  find "$output_dir" -maxdepth 1 -type f -name "${safe_name}-*.sqlite.gz" -printf '%T@\t%p\n' |
    sort -rn |
    cut -f2-
)
if ((${#dumps[@]} > keep)); then
  for old in "${dumps[@]:keep}"; do
    log "removing old backup: $old"
    rm -f -- "$old" "$old.sha256"
  done
fi

printf 'backup: %s\n' "$final"
printf 'size: %s\n' "$(du -h -- "$final" | cut -f1)"
