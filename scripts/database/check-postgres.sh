#!/usr/bin/env bash
# Monitoring check for PostgreSQL availability and, with --replica, replay lag.
# Uses standard PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDATABASE variables or
# ~/.pgpass when connection options are not supplied.
#
# Usage: check-postgres.sh [options]
#   -d, --dbname NAME       database (default: PGDATABASE or postgres)
#       --host HOST         database host
#       --port PORT         database port
#       --username USER     database user
#       --replica           check replay lag instead of primary query health
#       --warn-lag SEC      warning threshold (default: 30)
#       --crit-lag SEC      critical threshold (default: 300)
#   -h, --help              show this help
#
# Exit status: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN/usage error.
#
# Note: now() - pg_last_xact_replay_timestamp() can grow on an idle primary
# even when the replica is healthy; confirm with WAL LSN metrics before paging.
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

dbname=${PGDATABASE:-postgres}
host=''
port=''
username=''
replica=false
warn_lag=30
crit_lag=300

while (($#)); do
  case $1 in
    -d|--dbname)
      (($# >= 2)) || unknown "missing value for $1"
      dbname=$2
      shift 2
      ;;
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
    --username)
      (($# >= 2)) || unknown "missing value for $1"
      username=$2
      shift 2
      ;;
    --replica)
      replica=true
      shift
      ;;
    --warn-lag)
      (($# >= 2)) || unknown "missing value for $1"
      warn_lag=$2
      shift 2
      ;;
    --crit-lag)
      (($# >= 2)) || unknown "missing value for $1"
      crit_lag=$2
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
    *)
      unknown "unknown option: $1"
      ;;
  esac
done

(($# == 0)) || unknown "unexpected argument: $1"
[[ $warn_lag =~ ^[0-9]+$ && $crit_lag =~ ^[0-9]+$ ]] || unknown "lag thresholds must be integers"
((warn_lag < crit_lag)) || unknown "--warn-lag must be less than --crit-lag"
require_cmd psql
require_cmd timeout

psql_args=(--no-psqlrc --no-align --tuples-only --set=ON_ERROR_STOP=1)
[[ -n $host ]] && psql_args+=(--host="$host")
[[ -n $port ]] && psql_args+=(--port="$port")
[[ -n $username ]] && psql_args+=(--username="$username")
psql_args+=(--dbname="$dbname")

run_sql() {
  PGCONNECT_TIMEOUT=${PGCONNECT_TIMEOUT:-5} timeout "${CHECK_TIMEOUT:-10}" \
    psql "${psql_args[@]}" --command="$1" 2>/dev/null
}

if ! run_sql 'SELECT 1;' >/dev/null; then
  printf 'CRITICAL: cannot query PostgreSQL database %s\n' "$dbname"
  exit 2
fi

if ! $replica; then
  printf 'OK: PostgreSQL accepted a query on database %s\n' "$dbname"
  exit 0
fi

if ! result=$(run_sql "SELECT CASE WHEN pg_is_in_recovery() THEN COALESCE(EXTRACT(EPOCH FROM (now() - pg_last_xact_replay_timestamp()))::bigint, -1) ELSE -2 END;"); then
  printf 'CRITICAL: replica lag query failed on database %s\n' "$dbname"
  exit 2
fi
result=${result//[[:space:]]/}
case $result in
  -2)
    printf 'CRITICAL: connected server is not in recovery (not a replica)\n'
    exit 2
    ;;
  -1)
    printf 'WARNING: no replayed transaction timestamp is available yet\n'
    exit 1
    ;;
  ''|*[!0-9]*)
    printf 'UNKNOWN: unexpected lag result: %s\n' "$result"
    exit 3
    ;;
esac

if ((result >= crit_lag)); then
  printf 'CRITICAL: replica replay lag is %ss (limit %ss)\n' "$result" "$crit_lag"
  exit 2
elif ((result >= warn_lag)); then
  printf 'WARNING: replica replay lag is %ss (warning %ss)\n' "$result" "$warn_lag"
  exit 1
fi
printf 'OK: replica replay lag is %ss\n' "$result"
