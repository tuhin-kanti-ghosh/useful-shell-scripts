#!/usr/bin/env bash
# Monitoring check that a DNS name resolves to at least one answer with an
# acceptable status. Optionally require one or more exact rdata values (with
# quotes and trailing dots ignored for comparison).
#
# Usage: resolve-check.sh [options] NAME
#       --type TYPE      record type (default: A)
#       --server SERVER  resolver to query (default: system resolver)
#       --expect VALUE   required rdata value (repeatable)
#       --timeout SEC    dig timeout per try (default: 3)
#   -h, --help           show this help
#
# Exit status: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN/usage error.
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

rtype=A
server=''
timeout=3
expected=()
name=''
while (($#)); do
  case $1 in
    --type)
      (($# >= 2)) || unknown "missing value for $1"
      rtype=$2
      shift 2
      ;;
    --server)
      (($# >= 2)) || unknown "missing value for $1"
      server=$2
      shift 2
      ;;
    --expect)
      (($# >= 2)) || unknown "missing value for $1"
      expected+=("$2")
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
name=$1
[[ $name =~ ^[A-Za-z0-9._-]+$ && $name != -* ]] || unknown "invalid DNS name: $name"
rtype=${rtype^^}
[[ $rtype =~ ^[A-Z0-9]+$ ]] || unknown "invalid record type: $rtype"
[[ -z $server || $server =~ ^[A-Za-z0-9._:%-]+$ ]] || unknown "invalid resolver: $server"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
require_cmd dig

dig_args=(+time="$timeout" +tries=1 +noall +comments +answer)
[[ -n $server ]] && dig_args+=("@$server")

if ! raw=$(dig "${dig_args[@]}" "$name" "$rtype" 2>/dev/null); then
  printf 'CRITICAL: DNS query failed for %s %s%s\n' "$name" "$rtype" "${server:+ @$server}"
  exit 2
fi

status=$(awk 'match($0, /status: [A-Z]+/) { print substr($0, RSTART + 8, RLENGTH - 8); exit }' <<<"$raw")
[[ -n $status ]] || unknown "could not parse dig status for $name"

if [[ $status != NOERROR ]]; then
  printf 'CRITICAL: %s %s returned DNS status %s\n' "$name" "$rtype" "$status"
  exit 2
fi

mapfile -t answers < <(awk '
  /^;; ANSWER SECTION:/ { in_answer = 1; next }
  /^;;/ { in_answer = 0; next }
  in_answer && NF >= 5 {
    rdata = $5
    for (i = 6; i <= NF; i++) rdata = rdata " " $i
    print rdata
  }
' <<<"$raw")

if ((${#answers[@]} == 0)); then
  printf 'CRITICAL: %s %s returned NOERROR with no answers\n' "$name" "$rtype"
  exit 2
fi

normalize() {
  local value=$1
  value=${value//\"/}
  printf '%s' "${value%.}"
}

if ((${#expected[@]} > 0)); then
  for want in "${expected[@]}"; do
    want_norm=$(normalize "$want")
    found=false
    for answer in "${answers[@]}"; do
      if [[ $(normalize "$answer") == "$want_norm" ]]; then
        found=true
        break
      fi
    done
    if ! $found; then
      printf 'CRITICAL: %s %s missing expected value %q (got: %s)\n' \
        "$name" "$rtype" "$want" "${answers[*]}"
      exit 2
    fi
  done
  printf 'OK: %s %s resolved to %d answer(s) including all expected values\n' \
    "$name" "$rtype" "${#answers[@]}"
else
  printf 'OK: %s %s resolved to %s\n' "$name" "$rtype" "${answers[*]}"
fi
