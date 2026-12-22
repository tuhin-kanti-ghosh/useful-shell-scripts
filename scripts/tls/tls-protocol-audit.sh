#!/usr/bin/env bash
# Probe which TLS protocol versions an endpoint accepts. Deprecated TLS 1.0
# and 1.1 are reported when the local OpenSSL can still offer them; modern
# OpenSSL builds often disable them locally, in which case they are SKIPped.
# This is not a cipher-suite audit.
#
# Usage: tls-protocol-audit.sh [options] HOST
#       --port PORT        TCP port (default: 443)
#       --servername NAME  SNI to send (default: HOST when it is a name)
#       --timeout SEC      handshake timeout per protocol (default: 5)
#   -h, --help             show this help
#
# Exit status: 0 no deprecated protocol accepted and TLS 1.2/1.3 works,
#              1 deprecated protocol accepted, 2 no modern TLS accepted,
#              3 UNKNOWN/usage or local OpenSSL cannot test modern TLS.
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
die() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || unknown "required command not found: $1"
}

port=443
sni=''
timeout=5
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
require_cmd openssl
require_cmd timeout
require_cmd grep

if [[ $host == *:* && $host != \[* ]]; then
  connect="[$host]:$port"
else
  connect="$host:$port"
fi
if [[ -z $sni ]]; then
  if [[ $host =~ ^[0-9]+(\.[0-9]+){3}$ || $host == *:* ]]; then
    sni=''
  else
    sni=$host
  fi
fi

probe() {
  local flag=$1
  local args=(-connect "$connect" -brief "$flag")
  [[ -n $sni ]] && args+=(-servername "$sni")
  set +e
  PROBE_OUTPUT=$(printf '' | timeout "$timeout" openssl s_client "${args[@]}" 2>&1)
  PROBE_RC=$?
  set -e
  if ((PROBE_RC == 0)) && grep -q '^Protocol version:' <<<"$PROBE_OUTPUT"; then
    PROBE_STATE=accepted
  elif grep -qiE 'no protocols available|unsupported protocol|unknown option|unrecognized option|invalid option|option .* not supported' <<<"$PROBE_OUTPUT"; then
    PROBE_STATE=local_skip
  else
    PROBE_STATE=refused
  fi
}

modern_accepted=0
modern_tested=0
legacy_accepted=0
legacy_tested=0

printf '%-8s %s\n' "PROTOCOL" "RESULT"
for entry in "TLSv1.2:-tls1_2:modern" "TLSv1.3:-tls1_3:modern" "TLSv1.1:-tls1_1:legacy" "TLSv1.0:-tls1:legacy"; do
  IFS=':' read -r label flag kind <<<"$entry"
  probe "$flag"
  case $PROBE_STATE in
    accepted)
      printf '%-8s ACCEPTED\n' "$label"
      if [[ $kind == modern ]]; then
        modern_accepted=$((modern_accepted + 1))
        modern_tested=$((modern_tested + 1))
      else
        legacy_accepted=$((legacy_accepted + 1))
        legacy_tested=$((legacy_tested + 1))
      fi
      ;;
    refused)
      printf '%-8s refused\n' "$label"
      if [[ $kind == modern ]]; then
        modern_tested=$((modern_tested + 1))
      else
        legacy_tested=$((legacy_tested + 1))
      fi
      ;;
    local_skip)
      printf '%-8s SKIP (local OpenSSL cannot offer this protocol)\n' "$label"
      ;;
  esac
done

if ((modern_accepted == 0)); then
  if ((modern_tested == 0)); then
    printf 'UNKNOWN: local OpenSSL could not test TLS 1.2 or 1.3 against %s\n' "$connect"
    exit 3
  fi
  printf 'CRITICAL: %s accepts neither TLS 1.2 nor TLS 1.3\n' "$connect"
  exit 2
fi
if ((legacy_accepted > 0)); then
  printf 'WARNING: %s accepts %d deprecated legacy protocol version(s)\n' "$connect" "$legacy_accepted"
  exit 1
fi
printf 'OK: %s accepts modern TLS and no testable legacy protocol\n' "$connect"
