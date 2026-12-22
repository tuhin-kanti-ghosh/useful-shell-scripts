#!/usr/bin/env bash
# Verify a single release artifact against an expected SHA-256 digest. The
# digest must be exactly 64 hexadecimal characters; no manifest parsing is done
# here, so there is no ambiguity about which entry is being checked.
#
# Usage: verify-artifact.sh --sha256 HEX FILE
#       verify-artifact.sh -h | --help
#
# Exit status: 0 digest matches, 1 mismatch or read failure, 2 usage error.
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
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

expected=''
while (($#)); do
  case $1 in
    --sha256)
      (($# >= 2)) || die "missing value for $1"
      expected=$2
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

(($# == 1)) || { usage >&2; exit 2; }
[[ -n $expected ]] || die "--sha256 is required"
file=$1
[[ -f $file ]] || die "artifact is not a regular file: $file"
expected=${expected,,}
[[ $expected =~ ^[0-9a-f]{64}$ ]] || die "--sha256 must be 64 hex characters"

require_cmd sha256sum
actual=$(sha256sum -- "$file") || fail "cannot hash $file"
actual=${actual%% *}
if [[ $actual != "$expected" ]]; then
  printf 'MISMATCH: %s\nexpected: %s\nactual:   %s\n' "$file" "$expected" "$actual" >&2
  exit 1
fi

printf 'OK: %s\nsha256: %s\n' "$file" "$actual"
