#!/usr/bin/env bash
# Verify that the certificate chain served by a TLS endpoint is trusted and
# matches the expected hostname. Uses the system trust store unless --cafile
# is given. No application-layer data is sent.
#
# Usage: tls-verify-endpoint.sh [options] HOST
#       --port PORT          TCP port (default: 443)
#       --servername NAME    SNI and hostname to verify (default: HOST)
#       --cafile FILE        custom CA bundle instead of system defaults
#       --timeout SEC        handshake timeout (default: 10)
#   -h, --help               show this help
#
# Exit status: 0 verified, 1 verification or connection failed, 2 usage error,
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

port=443
sni=''
cafile=''
timeout=10
host=''
while (($#)); do
  case $1 in
    --port)
      (($# >= 2)) || die "missing value for $1"
      port=$2
      shift 2
      ;;
    --servername)
      (($# >= 2)) || die "missing value for $1"
      sni=$2
      shift 2
      ;;
    --cafile)
      (($# >= 2)) || die "missing value for $1"
      cafile=$2
      shift 2
      ;;
    --timeout)
      (($# >= 2)) || die "missing value for $1"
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
      die "unknown option: $1"
      ;;
    *)
      break
      ;;
  esac
done

(($# == 1)) || { usage >&2; exit 2; }
host=$1
[[ $host =~ ^[A-Za-z0-9._:-]+$ && $host != -* ]] || die "invalid host: $host"
[[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || die "--port must be 1-65535"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || die "--timeout must be a positive integer"
[[ -z $sni || $sni =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid --servername: $sni"
if [[ -n $cafile ]]; then
  [[ -f $cafile && -r $cafile ]] || die "CA file not readable: $cafile"
fi
require_cmd openssl
require_cmd timeout
require_cmd grep

if [[ $host == *:* && $host != \[* ]]; then
  connect="[$host]:$port"
else
  connect="$host:$port"
fi
verify_name=${sni:-$host}
is_ip=false
[[ $verify_name =~ ^[0-9]+(\.[0-9]+){3}$ || $verify_name == *:* ]] && is_ip=true

ssl_args=(-connect "$connect" -verify_return_error -brief)
if [[ -n $sni ]]; then
  ssl_args+=(-servername "$sni")
elif ! $is_ip; then
  ssl_args+=(-servername "$host")
fi
if $is_ip; then
  ssl_args+=(-verify_ip "$verify_name")
else
  ssl_args+=(-verify_hostname "$verify_name")
fi
[[ -n $cafile ]] && ssl_args+=(-CAfile "$cafile")

set +e
output=$(printf '' | timeout "$timeout" openssl s_client "${ssl_args[@]}" 2>&1)
rc=$?
set -e

if ((rc == 0)) && grep -q '^Verification: OK$' <<<"$output"; then
  printf 'OK: %s certificate chain and hostname %s verified\n' "$connect" "$verify_name"
  exit 0
fi

detail=$(grep -Ei 'Verification|Verify return code|verify error|hostname|IP address|unable to get|self-signed|expired|alert|timed out|Connection refused' <<<"$output" |
  head -n 3 | tr '\n' ';' | sed 's/;$//; s/; */; /g')
[[ -n $detail ]] || detail="openssl exited $rc without a verification result"
printf 'FAIL: could not verify %s as %s: %s\n' "$connect" "$verify_name" "$detail" >&2
exit 1
