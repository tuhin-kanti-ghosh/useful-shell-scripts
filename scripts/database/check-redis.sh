#!/usr/bin/env bash
# Monitoring check for Redis: PING, replication link, background save status,
# and memory use relative to maxmemory. Authentication is read from the
# REDISCLI_AUTH environment variable so the password is not exposed in argv.
#
# Usage: check-redis.sh [options]
#   --host HOST           server hostname (default: 127.0.0.1)
#   --port PORT           server port (default: 6379)
#   --socket PATH         Unix socket path instead of host/port
#   --tls                 connect using TLS
#   --warn-mem PERCENT    memory warning threshold (default: 80)
#   --crit-mem PERCENT    memory critical threshold (default: 90)
#   -h, --help            show this help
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

host=127.0.0.1
port=6379
socket=''
tls=false
warn_mem=80
crit_mem=90

while (($#)); do
  case $1 in
    --host)
      (($# >= 2)) || unknown "missing value for $1"
      host=$2
      shift 2
      ;;
    --port)
      (($# >= 2)) || unknown "missing value for $1"
      port=$2
      shift 2
      ;;
    --socket)
      (($# >= 2)) || unknown "missing value for $1"
      socket=$2
      shift 2
      ;;
    --tls)
      tls=true
      shift
      ;;
    --warn-mem)
      (($# >= 2)) || unknown "missing value for $1"
      warn_mem=$2
      shift 2
      ;;
    --crit-mem)
      (($# >= 2)) || unknown "missing value for $1"
      crit_mem=$2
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

[[ $port =~ ^[0-9]+$ ]] || unknown "--port must be numeric"
[[ $warn_mem =~ ^[0-9]+$ && $crit_mem =~ ^[0-9]+$ ]] || unknown "memory thresholds must be integers"
((warn_mem < crit_mem && crit_mem <= 100)) || unknown "thresholds must satisfy 0 <= warn < crit <= 100"
require_cmd redis-cli
require_cmd timeout

redis_args=()
if [[ -n $socket ]]; then
  redis_args+=(--socket "$socket")
else
  redis_args+=(--host "$host" --port "$port")
fi
$tls && redis_args+=(--tls)

run_redis() {
  timeout "${CHECK_TIMEOUT:-5}" redis-cli --raw "${redis_args[@]}" "$@" 2>/dev/null
}

status=OK
messages=()
if ! pong=$(run_redis PING) || [[ $pong != "PONG" ]]; then
  printf 'CRITICAL: Redis did not answer PING\n'
  exit 2
fi
messages+=("PING ok")

if ! info=$(run_redis INFO); then
  printf 'CRITICAL: INFO command failed\n'
  exit 2
fi
info=${info//$'\r'/}

field() {
  awk -F: -v key="$1" '$1 == key { print $2; exit }' <<<"$info"
}

used_memory=$(field used_memory)
maxmemory=$(field maxmemory)
if [[ -n $maxmemory && $maxmemory =~ ^[0-9]+$ && $maxmemory -gt 0 ]]; then
  if [[ -z $used_memory || ! $used_memory =~ ^[0-9]+$ ]]; then
    printf 'CRITICAL: unable to read memory usage from INFO\n'
    exit 2
  fi
  pct=$((used_memory * 100 / maxmemory))
  messages+=("memory ${pct}%")
  if ((pct >= crit_mem)); then
    status=CRITICAL
  elif ((pct >= warn_mem)) && [[ $status == OK ]]; then
    status=WARNING
  fi
else
  messages+=("memory limit not set")
fi

rdb_status=$(field rdb_last_bgsave_status)
if [[ $rdb_status == err ]]; then
  status=CRITICAL
  messages+=("rdb_last_bgsave_status=err")
fi
aof_enabled=$(field aof_enabled)
if [[ $aof_enabled == 1 ]]; then
  aof_rewrite=$(field aof_last_bgrewrite_status)
  aof_write=$(field aof_last_write_status)
  if [[ $aof_rewrite == err || $aof_write == err ]]; then
    status=CRITICAL
    messages+=("aof status error")
  fi
fi

role=$(field role)
messages+=("role ${role:-unknown}")
if [[ $role == slave ]]; then
  link=$(field master_link_status)
  messages+=("master_link=${link:-unknown}")
  if [[ $link != up ]]; then
    status=CRITICAL
  fi
elif [[ $role != master && -n $role ]]; then
  [[ $status == OK ]] && status=WARNING
fi

IFS=$', '
printf '%s: %s\n' "$status" "${messages[*]}"
case $status in
  OK) exit 0 ;;
  WARNING) exit 1 ;;
  *) exit 2 ;;
esac
