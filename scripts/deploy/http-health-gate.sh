#!/usr/bin/env bash
# Poll a URL until it returns an acceptable HTTP status (and optional body
# pattern) or a deadline expires. Useful between restarting a service and
# sending traffic to it.
#
# Usage: http-health-gate.sh [options] URL
#   -t, --timeout SEC     total wait in seconds (default: 60)
#   -i, --interval SEC    delay between attempts (default: 2)
#   -s, --status LIST     comma-separated accepted status codes (default: 200)
#       --body-regex RE   require the response body to match this ERE
#       --insecure        do not verify the TLS certificate
#   -h, --help            show this help
#
# Exit status: 0 healthy before deadline, 1 timed out or bad response,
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

timeout_total=60
interval=2
status_list=200
body_regex=''
insecure=false
url=''

while (($#)); do
  case $1 in
    -t|--timeout)
      (($# >= 2)) || die "missing value for $1"
      timeout_total=$2
      shift 2
      ;;
    -i|--interval)
      (($# >= 2)) || die "missing value for $1"
      interval=$2
      shift 2
      ;;
    -s|--status)
      (($# >= 2)) || die "missing value for $1"
      status_list=$2
      shift 2
      ;;
    --body-regex)
      (($# >= 2)) || die "missing value for $1"
      body_regex=$2
      shift 2
      ;;
    --insecure)
      insecure=true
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
url=$1
[[ $url =~ ^https?:// ]] || die "URL must start with http:// or https://"
[[ $timeout_total =~ ^[1-9][0-9]*$ ]] || die "--timeout must be a positive integer"
[[ $interval =~ ^[1-9][0-9]*$ ]] || die "--interval must be a positive integer"
[[ -n $status_list ]] || die "--status must not be empty"
declare -A accepted=()
IFS=',' read -r -a codes <<<"$status_list"
for code in "${codes[@]}"; do
  [[ $code =~ ^[1-5][0-9][0-9]$ ]] || die "invalid HTTP status code: $code"
  accepted[$code]=1
done

require_cmd curl
require_cmd grep
require_cmd mktemp
[[ -n $body_regex ]] && require_cmd grep

body_file=$(mktemp)
trap 'rm -f -- "$body_file"' EXIT

attempt_timeout=$((timeout_total < 5 ? timeout_total : 5))
curl_args=(--silent --show-error --location --max-redirs 5
  --connect-timeout "$attempt_timeout" --max-time "$attempt_timeout"
  --output "$body_file" --write-out '%{http_code}')
$insecure && curl_args+=(--insecure)

start=$SECONDS
deadline=$((start + timeout_total))
last_reason='no request made'
while :; do
  : >"$body_file"
  if status=$(curl "${curl_args[@]}" -- "$url" 2>/dev/null); then
    if [[ -n ${accepted[$status]:-} ]]; then
      if [[ -z $body_regex ]] || grep -Eq -- "$body_regex" "$body_file"; then
        printf 'healthy: %s returned HTTP %s after %ds\n' "$url" "$status" "$((SECONDS - start))"
        exit 0
      fi
      last_reason="HTTP $status but body did not match /$body_regex/"
    else
      last_reason="unexpected HTTP $status"
    fi
  else
    last_reason="curl failed (exit $?)"
  fi
  log "attempt failed: $last_reason"
  if ((SECONDS >= deadline)); then
    break
  fi
  remaining=$((deadline - SECONDS))
  [[ $remaining -gt 0 ]] || break
  sleep "$((interval < remaining ? interval : remaining))"
done

printf '%s: gave up after %ds (last: %s)\n' "$SCRIPT" "$timeout_total" "$last_reason" >&2
exit 1
