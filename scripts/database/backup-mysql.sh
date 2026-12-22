#!/usr/bin/env bash
# Dump a MySQL database to a gzip-compressed SQL file with mysqldump and
# rotate old dumps. Passwords are never accepted on the command line; use a
# mode-600 defaults file (--defaults-file) or an existing ~/.my.cnf.
#
# Usage: backup-mysql.sh --dbname NAME --output-dir DIR [options]
#   -d, --dbname NAME         database to dump (required)
#   -D, --output-dir DIR      destination directory (required)
#       --defaults-file FILE  MySQL option file containing credentials
#       --host HOST           database host
#       --port PORT           database port
#       --user USER           database user
#   -k, --keep COUNT          keep newest COUNT dumps (default: 7)
#   -h, --help                show this help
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

dbname=''
output_dir=''
defaults_file=''
host=''
port=''
user=''
keep=7

while (($#)); do
  case $1 in
    -d|--dbname)
      (($# >= 2)) || die "missing value for $1"
      dbname=$2
      shift 2
      ;;
    -D|--output-dir)
      (($# >= 2)) || die "missing value for $1"
      output_dir=$2
      shift 2
      ;;
    --defaults-file)
      (($# >= 2)) || die "missing value for $1"
      defaults_file=$2
      shift 2
      ;;
    --host)
      (($# >= 2)) || die "missing value for $1"
      host=$2
      shift 2
      ;;
    --port)
      (($# >= 2)) || die "missing value for $1"
      port=$2
      shift 2
      ;;
    --user)
      (($# >= 2)) || die "missing value for $1"
      user=$2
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
[[ -n $dbname ]] || die "--dbname is required"
[[ $dbname != -* ]] || die "database name must not start with '-'"
[[ -n $output_dir ]] || die "--output-dir is required"
[[ $keep =~ ^[1-9][0-9]*$ ]] || die "--keep must be a positive integer"
[[ -z $port || $port =~ ^[0-9]+$ ]] || die "--port must be numeric"
if [[ -n $defaults_file ]]; then
  [[ -f $defaults_file ]] || die "defaults file not found: $defaults_file"
  [[ -r $defaults_file ]] || die "defaults file is not readable: $defaults_file"
fi

require_cmd mysqldump
require_cmd gzip
require_cmd sha256sum
require_cmd flock
require_cmd realpath
require_cmd mktemp
require_cmd date

mkdir -p -- "$output_dir" || die "cannot create output directory: $output_dir"
output_dir=$(realpath -e -- "$output_dir")
safe_name=${dbname//[^A-Za-z0-9._-]/_}
[[ -n $safe_name ]] || die "database name is empty after sanitizing"

lock_file="$output_dir/.backup-mysql-${safe_name}.lock"
exec 9>"$lock_file"
flock -n 9 || die "a backup for '$dbname' is already running"

# MySQL client tools require --defaults-extra-file to be the first option.
client_args=()
[[ -n $defaults_file ]] && client_args+=("--defaults-extra-file=$defaults_file")
[[ -n $host ]] && client_args+=("--host=$host")
[[ -n $port ]] && client_args+=("--port=$port")
[[ -n $user ]] && client_args+=("--user=$user")

dump_args=(
  "${client_args[@]}"
  --single-transaction
  --quick
  --routines
  --triggers
  --events
  --hex-blob
  --default-character-set=utf8mb4
)

timestamp=$(date -u +%Y%m%dT%H%M%SZ)
final="$output_dir/${safe_name}-${timestamp}.sql.gz"
tmp=$(mktemp --tmpdir="$output_dir" ".${safe_name}.XXXXXX.sql.gz.partial")
cleanup() {
  rm -f -- "$tmp"
}
trap cleanup EXIT

log "dumping database '$dbname'"
if ! mysqldump "${dump_args[@]}" "$dbname" | gzip -9 -c >"$tmp"; then
  fail "mysqldump failed for '$dbname'"
fi
if ! gzip -t "$tmp"; then
  fail "compressed dump failed integrity check"
fi
mv -- "$tmp" "$final" || fail "cannot move dump into place"
trap - EXIT

(cd -- "$output_dir" && sha256sum -- "$(basename -- "$final")" >"$(basename -- "$final").sha256") ||
  fail "cannot write checksum for $final"

mapfile -t dumps < <(
  find "$output_dir" -maxdepth 1 -type f -name "${safe_name}-*.sql.gz" -printf '%T@\t%p\n' |
    sort -rn |
    cut -f2-
)
if ((${#dumps[@]} > keep)); then
  for old in "${dumps[@]:keep}"; do
    log "removing old dump: $old"
    rm -f -- "$old" "$old.sha256"
  done
fi

printf 'dump: %s\n' "$final"
printf 'size: %s\n' "$(du -h -- "$final" | cut -f1)"
