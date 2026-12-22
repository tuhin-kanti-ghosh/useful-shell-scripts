#!/usr/bin/env bash
# Monitoring check for an HTTP endpoint: transport success, expected status
# code, optional body pattern, and response time thresholds.
#
# Usage: check-http-endpoint.sh [options] URL
#       --status LIST        comma-separated accepted codes (default: 200)
#       --expect-body REGEX  require the body to match this ERE
#       --warn-ms N          warning threshold for total time (default: 1000)
#       --crit-ms N          critical threshold for total time (default: 3000)
#       --timeout SEC        request timeout (default: 10)
#       --insecure           skip TLS certificate verification
#   -h, --help               show this help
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

status_list=200
expect_body=''
warn_ms=1000
crit_ms=3000
timeout=10
insecure=false
url=''

while (($#)); do
  case $1 in
    --status)
      (($# >= 2)) || unknown "missing value for $1"
      status_list=$2
      shift 2
      ;;
    --expect-body)
      (($# >= 2)) || unknown "missing value for $1"
      expect_body=$2
      shift 2
      ;;
    --warn-ms)
      (($# >= 2)) || unknown "missing value for $1"
      warn_ms=$2
      shift 2
      ;;
    --crit-ms)
      (($# >= 2)) || unknown "missing value for $1"
      crit_ms=$2
      shift 2
      ;;
    --timeout)
      (($# >= 2)) || unknown "missing value for $1"
      timeout=$2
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
      unknown "unknown option: $1"
      ;;
    *)
      break
      ;;
  esac
done

(($# == 1)) || unknown "usage: $SCRIPT [options] URL"
url=$1
[[ $url =~ ^https?:// ]] || unknown "URL must start with http:// or https://"
[[ $warn_ms =~ ^[0-9]+$ && $crit_ms =~ ^[0-9]+$ ]] || unknown "latency thresholds must be integers (milliseconds)"
((warn_ms < crit_ms)) || unknown "--warn-ms must be less than --crit-ms"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"

declare -A accepted=()
IFS=',' read -r -a codes <<<"$status_list"
for code in "${codes[@]}"; do
  code=${code//[[:space:]]/}
  [[ $code =~ ^[1-5][0-9][0-9]$ ]] || unknown "invalid HTTP status code: $code"
  accepted[$code]=1
done
((${#accepted[@]} > 0)) || unknown "--status must list at least one code"

require_cmd curl
require_cmd awk
body_file=$(mktemp)
trap 'rm -f -- "$body_file"' EXIT

curl_args=(
  --silent --show-error --max-time "$timeout"
  --output "$body_file" --write-out '%{http_code} %{time_total}'
)
$insecure && curl_args+=(--insecure)
! [[ -n $expect_body ]] || require_cmd grep

if ! metrics=$(curl "${curl_args[@]}" -- "$url" 2>/dev/null); then
  printf 'CRITICAL: %s request failed (DNS, connection, TLS, or timeout)\n' "$url"
  exit 2
fi

IFS=' ' read -r status time_total <<<"$metrics"
[[ $status =~ ^[0-9]{3}$ ]] || unknown "curl returned unparsable status: $status"
elapsed_ms=$(awk -v t="$time_total" 'BEGIN { printf "%d", t * 1000 + 0.5 }')

if [[ -z ${accepted[$status]:-} ]]; then
  printf 'CRITICAL: %s returned HTTP %s after %dms (accepted: %s)\n' \
    "$url" "$status" "$elapsed_ms" "$status_list"
  exit 2
fi

if [[ -n $expect_body ]] && ! grep -Eq -- "$expect_body" "$body_file"; then
  printf 'CRITICAL: %s returned HTTP %s but body did not match /%s/ (%dms)\n' \
    "$url" "$status" "$expect_body" "$elapsed_ms"
  exit 2
fi

if ((elapsed_ms >= crit_ms)); then
  printf 'CRITICAL: %s returned HTTP %s in %dms (limit %dms)\n' "$url" "$status" "$elapsed_ms" "$crit_ms"
  exit 2
elif ((elapsed_ms >= warn_ms)); then
  printf 'WARNING: %s returned HTTP %s in %dms (warning %dms)\n' "$url" "$status" "$elapsed_ms" "$warn_ms"
  exit 1
fi
printf 'OK: %s returned HTTP %s in %dms\n' "$url" "$status" "$elapsed_ms"
