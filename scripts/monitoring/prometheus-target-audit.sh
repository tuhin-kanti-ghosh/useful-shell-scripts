#!/usr/bin/env bash
# Monitoring check for unhealthy Prometheus scrape targets via the HTTP API.
# The endpoint must be reachable without authentication from this host; put
# Prometheus behind a local reverse proxy if the API is protected.
#
# Usage: prometheus-target-audit.sh [options]
#       --url URL        Prometheus base URL (default: http://127.0.0.1:9090)
#       --timeout SEC    API request timeout (default: 10)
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

url=http://127.0.0.1:9090
timeout=10
while (($#)); do
  case $1 in
    --url)
      (($# >= 2)) || unknown "missing value for $1"
      url=$2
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
    *)
      unknown "unknown option: $1"
      ;;
  esac
done

url=${url%/}
[[ $url =~ ^https?:// ]] || unknown "--url must start with http:// or https://"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
require_cmd curl
require_cmd jq

if ! response=$(curl --silent --show-error --fail --max-time "$timeout" \
    "$url/api/v1/targets?state=active" 2>/dev/null); then
  unknown "Prometheus API request failed: $url"
fi

api_status=$(jq -r '.status // empty' <<<"$response" 2>/dev/null) || unknown "Prometheus returned invalid JSON"
if [[ $api_status != success ]]; then
  error=$(jq -r '.error // "unknown API error"' <<<"$response" 2>/dev/null || echo "unknown API error")
  unknown "Prometheus API error: $error"
fi

total=$(jq -r '.data.activeTargets | length' <<<"$response" 2>/dev/null) || unknown "Prometheus response has no activeTargets list"
if ((total == 0)); then
  printf 'WARNING: Prometheus reports no active scrape targets\n'
  exit 1
fi

rows=$(jq -r '
  .data.activeTargets[] |
  select(.health != "up") |
  [
    (.labels.job // "-"),
    (.labels.instance // "-"),
    (.scrapePool // "-"),
    (.health // "unknown"),
    ((.lastError // "") | gsub("[\t\r\n]+"; " ") | .[0:160])
  ] | @tsv
' <<<"$response" 2>/dev/null) || unknown "failed to parse Prometheus activeTargets"

worst=0
issues=0
while IFS=$'\t' read -r job instance pool health last_error; do
  [[ -n $job ]] || continue
  issues=$((issues + 1))
  if [[ $health == down ]]; then
    printf 'CRITICAL: target job=%s instance=%s pool=%s health=%s error=%s\n' \
      "$job" "$instance" "$pool" "$health" "${last_error:-none}"
    worst=2
  else
    printf 'WARNING: target job=%s instance=%s pool=%s health=%s error=%s\n' \
      "$job" "$instance" "$pool" "$health" "${last_error:-none}"
    if ((worst < 1)); then worst=1; fi
  fi
done <<<"$rows"

if ((worst == 0)); then
  printf 'OK: %d active scrape target(s) healthy\n' "$total"
fi
exit "$worst"
