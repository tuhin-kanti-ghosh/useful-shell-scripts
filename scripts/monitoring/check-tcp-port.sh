#!/usr/bin/env bash
# Monitoring check that a TCP port accepts connections, with connect time
# thresholds. It only opens and closes a socket; no application data is sent.
# Uses Bash's /dev/tcp redirect, so no netcat flavour is required.
#
# Usage: check-tcp-port.sh [options] HOST PORT
#       --warn-ms N      warning threshold (default: 500)
#       --crit-ms N      critical threshold (default: 2000)
#       --timeout SEC    connection timeout (default: 5)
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

warn_ms=500
crit_ms=2000
timeout=5
while (($#)); do
  case $1 in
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

(($# == 2)) || unknown "usage: $SCRIPT [options] HOST PORT"
host=$1
port=$2
[[ -n $host ]] || unknown "HOST must not be empty"
[[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || unknown "PORT must be 1-65535"
[[ $warn_ms =~ ^[0-9]+$ && $crit_ms =~ ^[0-9]+$ ]] || unknown "latency thresholds must be integers (milliseconds)"
((warn_ms < crit_ms)) || unknown "--warn-ms must be less than --crit-ms"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
require_cmd timeout
require_cmd date
require_cmd awk

start=$(date +%s%N)
set +e
timeout "$timeout" bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$port" 2>/dev/null
rc=$?
set -e
end=$(date +%s%N)
elapsed_ms=$(((end - start) / 1000000))

if ((rc != 0)); then
  if ((rc == 124)); then
    printf 'CRITICAL: TCP %s:%s connect timed out after %ds\n' "$host" "$port" "$timeout"
  else
    printf 'CRITICAL: TCP %s:%s connection refused or unreachable (exit %d)\n' "$host" "$port" "$rc"
  fi
  exit 2
fi

if ((elapsed_ms >= crit_ms)); then
  printf 'CRITICAL: TCP %s:%s connected in %dms (limit %dms)\n' "$host" "$port" "$elapsed_ms" "$crit_ms"
  exit 2
elif ((elapsed_ms >= warn_ms)); then
  printf 'WARNING: TCP %s:%s connected in %dms (warning %dms)\n' "$host" "$port" "$elapsed_ms" "$warn_ms"
  exit 1
fi
printf 'OK: TCP %s:%s connected in %dms\n' "$host" "$port" "$elapsed_ms"
