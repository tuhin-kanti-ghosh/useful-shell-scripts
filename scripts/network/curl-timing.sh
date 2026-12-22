#!/usr/bin/env bash
# Diagnose where an HTTP request spends its time using curl's write-out
# timings: DNS lookup, TCP connect, TLS handshake, first byte, and total.
# It returns 0 when a complete HTTP response was received, even for 4xx/5xx.
#
# Usage: curl-timing.sh [options] URL
#       --timeout SEC   request timeout (default: 10)
#       --insecure      skip TLS certificate verification
#   -h, --help          show this help
#
# Exit status: 0 response received, 1 transport failure, 2 usage error,
#              3 required command missing.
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
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

timeout=10
insecure=false
url=''
while (($#)); do
  case $1 in
    --timeout)
      (($# >= 2)) || die "missing value for $1"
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
[[ $timeout =~ ^[1-9][0-9]*$ ]] || die "--timeout must be a positive integer"
require_cmd curl
require_cmd awk

write_out='%{http_code} %{time_namelookup} %{time_connect} %{time_appconnect} %{time_starttransfer} %{time_total}'
curl_args=(--silent --show-error --max-time "$timeout" --output /dev/null --write-out "$write_out")
$insecure && curl_args+=(--insecure)

if ! metrics=$(curl "${curl_args[@]}" -- "$url" 2>/dev/null); then
  fail "request failed: $url (DNS, connection, TLS, or timeout)"
fi

IFS=' ' read -r code t_dns t_connect t_tls t_first t_total <<<"$metrics"
[[ -n ${code:-} && -n ${t_total:-} ]] || fail "curl returned unexpected timing output"

awk -v code="$code" -v dns="$t_dns" -v conn="$t_connect" -v tls="$t_tls" \
  -v first="$t_first" -v total="$t_total" -v url="$url" '
  function ms(seconds) { return sprintf("%.0f ms", seconds * 1000) }
  BEGIN {
    base = (tls > 0 ? tls : conn)
    printf "URL:            %s\n", url
    printf "HTTP status:    %s\n", code
    printf "DNS lookup:     %s\n", ms(dns)
    printf "TCP connect:    %s\n", ms(conn - dns)
    printf "TLS handshake:  %s\n", (tls > 0 ? ms(tls - conn) : "n/a (plain HTTP)")
    printf "First byte:     %s\n", ms(first - base)
    printf "Total:          %s\n", ms(total)
  }
'
