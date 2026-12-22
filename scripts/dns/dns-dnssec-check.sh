#!/usr/bin/env bash
# Monitoring check that a domain's DNSSEC chain is published and validated.
# Queries DS at the parent and asks a validating resolver (default 1.1.1.1)
# for a signed answer, checking the AD (Authenticated Data) flag. An unsigned
# delegation is reported as WARNING because it is not a validation failure.
#
# Usage: dns-dnssec-check.sh [options] NAME
#       --server SERVER  validating resolver (default: 1.1.1.1)
#       --timeout SEC    dig timeout (default: 3)
#   -h, --help           show this help
#
# Exit status: 0 OK (signed and validated), 1 WARNING (unsigned or AD missing),
#              2 CRITICAL (SERVFAIL or other DNS failure), 3 UNKNOWN/usage.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C

SCRIPT=${0##*/}
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}
unknown() {
  printf 'UNKNOWN: %s\n' "$*"
  exit 3
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || unknown "required command not found: $1"
}

server=1.1.1.1
timeout=3
name=''
while (($#)); do
  case $1 in
    --server)
      (($# >= 2)) || unknown "missing value for $1"
      server=$2
      shift 2
      ;;
    --timeout)
      (($# >= 2)) || unknown "missing value for $1"
      timeout=$2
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
      unknown "unknown option: $1"
      ;;
    *)
      break
      ;;
  esac
done

(($# == 1)) || unknown "usage: $SCRIPT [options] NAME"
name=${1%.}
[[ $name =~ ^[A-Za-z0-9._-]+$ && $name != -* && $name == *.* ]] || unknown "invalid domain name: $name"
[[ $server =~ ^[A-Za-z0-9._:%-]+$ ]] || unknown "invalid resolver: $server"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
require_cmd dig
require_cmd awk

if ! ds_raw=$(dig +short +time="$timeout" +tries=1 "@$server" "$name" DS 2>/dev/null); then
  unknown "DS query to $server failed"
fi
ds_records=$(awk 'NF { print }' <<<"$ds_raw")

if ! response=$(dig +dnssec +time="$timeout" +tries=1 +noall +comments +answer "@$server" "$name" A 2>/dev/null); then
  unknown "DNS query to $server failed"
fi
status=$(awk 'match($0, /status: [A-Z]+/) { print substr($0, RSTART + 8, RLENGTH - 8); exit }' <<<"$response")
[[ -n $status ]] || unknown "could not parse dig status"

if [[ $status == SERVFAIL ]]; then
  printf 'CRITICAL: %s validation failed at %s (SERVFAIL; zone may be misconfigured or bogus)\n' "$name" "$server"
  exit 2
elif [[ $status == NXDOMAIN ]]; then
  printf 'CRITICAL: %s does not exist (NXDOMAIN from %s)\n' "$name" "$server"
  exit 2
elif [[ $status != NOERROR ]]; then
  printf 'CRITICAL: %s query returned DNS status %s from %s\n' "$name" "$status" "$server"
  exit 2
fi

if [[ -z $ds_records ]]; then
  printf 'WARNING: %s has no DS record at its parent; zone is unsigned or not signed by its parent\n' "$name"
  exit 1
fi

flags=$(awk '/^;; flags:/ { line = $0; sub(/^;; flags: /, "", line); sub(/;.*/, "", line); print line; exit }' <<<"$response")
if [[ " $flags " == *" ad "* ]]; then
  printf 'OK: %s is DNSSEC-signed and validated (%d DS record(s), AD set by %s)\n' \
    "$name" "$(wc -l <<<"$ds_records")" "$server"
  exit 0
fi
printf 'WARNING: %s has %d DS record(s) but %s did not set the AD flag (resolver may not validate or chain is incomplete)\n' \
  "$name" "$(wc -l <<<"$ds_records")" "$server"
exit 1
