#!/usr/bin/env bash
# Stop process(es) listening on a TCP port. The default is a dry run; --apply
# sends SIGTERM and waits for exit. If processes remain after --wait seconds,
# --force escalates to SIGKILL. PID 1 is never signalled. Use this for a
# stuck local listener, not as a substitute for service management.
#
# Usage: stop-listener.sh [options] PORT
#       --apply          send SIGTERM and wait for the processes to exit
#       --force          with --apply, send SIGKILL after the wait expires
#       --wait SEC       seconds to wait after SIGTERM (default: 10)
#   -h, --help           show this help
#
# Exit status: 0 stopped (or nothing listening), 1 failed/signal refused,
#              2 usage error, 3 required command missing.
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
log() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

apply=false
force=false
wait_seconds=10
port=''
while (($#)); do
  case $1 in
    --apply)
      apply=true
      shift
      ;;
    --force)
      force=true
      shift
      ;;
    --wait)
      (($# >= 2)) || die "missing value for $1"
      wait_seconds=$2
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
port=$1
[[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || die "PORT must be 1-65535"
[[ $wait_seconds =~ ^[0-9]+$ ]] || die "--wait must be a non-negative integer"
$force && ! $apply && die "--force requires --apply"
require_cmd ss
require_cmd ps
require_cmd sort
require_cmd grep
require_cmd cut
require_cmd sleep

if ! listeners=$(ss -H -lntp "sport = :$port" 2>/dev/null); then
  fail "ss failed to query TCP listeners on port $port"
fi
if [[ -z $listeners ]]; then
  printf 'no TCP listener found on port %s\n' "$port"
  exit 0
fi

mapfile -t pids < <(grep -o 'pid=[0-9]*' <<<"$listeners" | cut -d= -f2 | sort -un)
if ((${#pids[@]} == 0)); then
  fail "port $port has a listener but its PID is hidden; run as root"
fi
for pid in "${pids[@]}"; do
  ((pid == 1)) && fail "refusing to signal PID 1 (listener on port $port); manage the service or container instead"
done

for pid in "${pids[@]}"; do
  if ! ps -o pid=,ppid=,user=,args= -p "$pid" >/dev/null 2>&1; then
    log "PID $pid exited before it could be signalled"
    continue
  fi
  detail=$(ps -o ppid=,user=,args= -p "$pid" | awk '{$1=$1; print}')
  if $apply; then
    printf 'sending SIGTERM to pid=%s (%s)\n' "$pid" "$detail"
    kill -TERM "$pid" 2>/dev/null || fail "failed to send SIGTERM to PID $pid (check ownership/permissions)"
  else
    printf 'dry run: would send SIGTERM to pid=%s (%s)\n' "$pid" "$detail"
  fi
done
$apply || exit 0

remaining=("${pids[@]}")
deadline=$((SECONDS + wait_seconds))
while ((${#remaining[@]} > 0 && SECONDS < deadline)); do
  sleep 1
  alive=()
  for pid in "${remaining[@]}"; do
    kill -0 "$pid" 2>/dev/null && alive+=("$pid")
  done
  remaining=("${alive[@]}")
done

if ((${#remaining[@]} > 0)); then
  if $force; then
    for pid in "${remaining[@]}"; do
      printf 'still running; sending SIGKILL to pid=%s\n' "$pid"
      kill -KILL "$pid" 2>/dev/null || log "SIGKILL failed for PID $pid"
    done
    sleep 1
    alive=()
    for pid in "${remaining[@]}"; do
      kill -0 "$pid" 2>/dev/null && alive+=("$pid")
    done
    remaining=("${alive[@]}")
  fi
  if ((${#remaining[@]} > 0)); then
    fail "process(es) still running: ${remaining[*]} (use --force after verifying)"
  fi
fi

printf 'stopped listener process(es) on port %s\n' "$port"
