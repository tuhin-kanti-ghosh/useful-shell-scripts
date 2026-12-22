#!/usr/bin/env bash
# Monitoring check for the expiry date of a TLS certificate served on a TCP
# port. It performs a TLS handshake only; no HTTP request is sent. Use
# --starttls for protocols that begin in plaintext (smtp, imap, pop3, ftp...).
#
# Usage: check-cert-expiry.sh [options] HOST
#       --port PORT         TCP port (default: 443)
#       --servername NAME   SNI and certificate hostname (default: HOST)
#       --starttls PROTO    negotiate STARTTLS for PROTO
#       --warn-days N       warning threshold in days (default: 30)
#       --crit-days N       critical threshold in days (default: 7)
#       --timeout SEC       handshake timeout (default: 10)
#   -h, --help              show this help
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

port=443
sni=''
starttls=''
warn_days=30
crit_days=7
timeout=10
host=''
while (($#)); do
  case $1 in
    --port)
      (($# >= 2)) || unknown "missing value for $1"
      port=$2
      shift 2
      ;;
    --servername)
      (($# >= 2)) || unknown "missing value for $1"
      sni=$2
      shift 2
      ;;
    --starttls)
      (($# >= 2)) || unknown "missing value for $1"
      starttls=$2
      shift 2
      ;;
    --warn-days)
      (($# >= 2)) || unknown "missing value for $1"
      warn_days=$2
      shift 2
      ;;
    --crit-days)
      (($# >= 2)) || unknown "missing value for $1"
      crit_days=$2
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

(($# == 1)) || unknown "usage: $SCRIPT [options] HOST"
host=$1
[[ -n $host && $host != -* && $host =~ ^[A-Za-z0-9._:-]+$ ]] || unknown "invalid host: $host"
[[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || unknown "--port must be 1-65535"
[[ $warn_days =~ ^[1-9][0-9]*$ && $crit_days =~ ^[1-9][0-9]*$ ]] || unknown "day thresholds must be positive integers"
((crit_days < warn_days)) || unknown "--crit-days must be less than --warn-days"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
[[ -z $starttls || $starttls =~ ^[a-z0-9-]+$ ]] || unknown "invalid --starttls protocol: $starttls"
[[ -z $sni || $sni =~ ^[A-Za-z0-9._-]+$ ]] || unknown "invalid --servername: $sni"
require_cmd openssl
require_cmd timeout
require_cmd date
require_cmd awk

if [[ $host == *:* && $host != \[* ]]; then
  connect="[$host]:$port"
else
  connect="$host:$port"
fi
[[ -n $sni ]] || sni=$host
is_ip=false
[[ $sni =~ ^[0-9]+(\.[0-9]+){3}$ || $sni == *:* ]] && is_ip=true

ssl_args=(-connect "$connect")
$is_ip || ssl_args+=(-servername "$sni")
[[ -n $starttls ]] && ssl_args+=(-starttls "$starttls")

if ! enddate=$(printf '' | timeout "$timeout" openssl s_client "${ssl_args[@]}" 2>/dev/null |
    openssl x509 -noout -enddate 2>/dev/null); then
  printf 'CRITICAL: could not retrieve a TLS certificate from %s\n' "$connect"
  exit 2
fi
not_after=${enddate#notAfter=}
[[ -n $not_after && $not_after != "$enddate" ]] || unknown "openssl did not return a notAfter date"
end_epoch=$(date -d "$not_after" +%s 2>/dev/null) || unknown "cannot parse certificate expiry: $not_after"
now=$(date +%s)
seconds_left=$((end_epoch - now))

if ((seconds_left <= 0)); then
  printf 'CRITICAL: certificate for %s expired on %s\n' "$connect" "$not_after"
  exit 2
fi
days_left=$((seconds_left / 86400))

if ((days_left <= crit_days)); then
  printf 'CRITICAL: certificate for %s expires in %d day(s) on %s\n' "$connect" "$days_left" "$not_after"
  exit 2
elif ((days_left <= warn_days)); then
  printf 'WARNING: certificate for %s expires in %d day(s) on %s\n' "$connect" "$days_left" "$not_after"
  exit 1
fi
printf 'OK: certificate for %s expires in %d day(s) on %s\n' "$connect" "$days_left" "$not_after"
