#!/usr/bin/env bash
# Verify backup checksum manifests. A manifest is a file named *.sha256 that
# was produced by sha256sum and is relative to the manifest's directory.
#
# Usage: verify-backups.sh [options]
#   -d, --dir DIR           search DIR for *.sha256 manifests (default: .)
#   -m, --manifest FILE     verify one manifest instead of searching
#   -q, --quiet             only print failures and the summary
#   -h, --help              show this help
#
# Exit status: 0 all manifests verified, 1 one or more failed or none found,
#              2 usage or configuration error.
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

dir='.'
manifest=''
quiet=false

while (($#)); do
  case $1 in
    -d|--dir)
      (($# >= 2)) || die "missing value for $1"
      dir=$2
      shift 2
      ;;
    -m|--manifest)
      (($# >= 2)) || die "missing value for $1"
      manifest=$2
      shift 2
      ;;
    -q|--quiet)
      quiet=true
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

(($# == 0)) || { usage >&2; exit 2; }
require_cmd sha256sum
require_cmd realpath

verify_one() {
  local file=$1
  local file_dir file_base
  file_dir=$(dirname -- "$file")
  file_base=$(basename -- "$file")
  if (cd -- "$file_dir" && sha256sum --check --strict --quiet -- "$file_base"); then
    $quiet || printf 'OK   %s\n' "$file"
    return 0
  fi
  printf 'FAIL %s\n' "$file" >&2
  return 1
}

manifests=()
if [[ -n $manifest ]]; then
  [[ -f $manifest ]] || die "manifest not found: $manifest"
  manifests=("$(realpath -e -- "$manifest")")
else
  [[ -d $dir ]] || die "not a directory: $dir"
  dir=$(realpath -e -- "$dir")
  mapfile -d '' -t manifests < <(find "$dir" -maxdepth 1 -type f -name '*.sha256' -print0 | sort -z)
fi

if ((${#manifests[@]} == 0)); then
  log "no .sha256 manifests found in $dir"
  exit 1
fi

failures=0
for file in "${manifests[@]}"; do
  verify_one "$file" || failures=$((failures + 1))
done

printf 'verified %d manifest(s), %d failure(s)\n' "${#manifests[@]}" "$failures"
((failures == 0))
