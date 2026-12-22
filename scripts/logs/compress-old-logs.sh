#!/usr/bin/env bash
# gzip plain log files older than N days. The default is a dry run; --apply
# compresses candidates and refuses to overwrite an existing .gz file. It only
# touches regular files directly matching the name pattern below DIR.
#
# Usage: compress-old-logs.sh [options] DIR
#   -d, --days N          files older than N days (default: 7)
#   -p, --pattern GLOB    filename pattern (default: *.log)
#   -m, --max-files N     abort if more candidates exist (default: 1000)
#       --apply           compress files; default is dry run
#   -h, --help            show this help
#
# Exit status: 0 success, 1 one or more compressions failed, 2 usage error.
# Note: gzip on a file being actively written can fail or race with the writer.
# Prefer logrotate with proper reopen semantics when the application supports it.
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

days=7
pattern='*.log'
max_files=1000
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
    -m|--max-files)
      (($# >= 2)) || die "missing value for $1"
      max_files=$2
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
[[ $max_files =~ ^[1-9][0-9]*$ ]] || die "--max-files must be a positive integer"
[[ -n $pattern && $pattern != */* && $pattern != *.gz ]] || die "pattern must be a filename glob that does not end in .gz"
require_cmd find
require_cmd gzip
require_cmd flock
require_cmd sha256sum
require_cmd realpath

dir=$(realpath -e -- "$dir")
lock_id=$(printf '%s\n' "$dir" | sha256sum | cut -d' ' -f1)
lock_file="${TMPDIR:-/tmp}/compress-old-logs-${lock_id}.lock"
exec 9>"$lock_file"
flock -n 9 || fail "another log compression is already running for $dir"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
list="$work/files"
if ! find "$dir" -xdev -type f -name "$pattern" ! -name '*.gz' -mtime +"$days" -size +0c -print0 >"$list" 2>/dev/null; then
  fail "find failed; nothing compressed"
fi
mapfile -d '' -t files <"$list"
count=${#files[@]}
if ((count == 0)); then
  printf 'no matching uncompressed logs older than %d day(s) in %s\n' "$days" "$dir"
  exit 0
fi
if ((count > max_files)); then
  fail "refusing to compress $count files: exceeds --max-files $max_files"
fi

printf '%s %d log file(s)\n' "$($apply && echo compressing || echo 'dry run, found')" "$count"
failures=0
for file in "${files[@]}"; do
  if [[ -e "${file}.gz" ]]; then
    log "skipping $file: ${file}.gz already exists"
    continue
  fi
  if ! $apply; then
    printf 'would compress %s\n' "$file"
    continue
  fi
  printf 'compress %s\n' "$file"
  if ! gzip -- "$file"; then
    printf '%s: gzip failed for %s\n' "$SCRIPT" "$file" >&2
    failures=$((failures + 1))
  fi
done
if ((failures > 0)); then
  fail "$failures compression(s) failed"
fi
