#!/usr/bin/env bash
# Run a command under a non-blocking flock lock so overlapping cron runs are
# skipped. The lock is released when this wrapper exits; the command does not
# inherit the lock file descriptor, so an orphaned child cannot keep the lock
# held. With --log, start/end markers and command output are appended to FILE
# and are not echoed to stdout/stderr (omit --log to let cron mail output).
#
# Usage: cron-lock-runner.sh [options] -- COMMAND [ARGS...]
#       --name NAME       lock/log name (default: basename of COMMAND)
#       --lock-dir DIR    private lock directory (default:
#                         ${TMPDIR:-/tmp}/cron-lock-runner-UID)
#       --timeout SEC     kill COMMAND after SEC seconds (default: 0 = none)
#       --log FILE        append start, output, and exit status to FILE
#   -h, --help            show this help
#
# Exit status: COMMAND's exit status; 0 when skipped because another instance
#              holds the lock; 124 (or timeout's status) on timeout; 2 usage
#              or command validation error; 3 runtime/dependency error.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C
umask 077

SCRIPT=${0##*/}
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}
die() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 2
}
fatal() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 3
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fatal "required command not found: $1"
}

name=''
lock_dir=''
timeout_sec=0
log_file=''
while (($#)); do
  case $1 in
    --name)
      (($# >= 2)) || die "missing value for $1"
      name=$2
      [[ -n $name ]] || die "--name must not be empty"
      shift 2
      ;;
    --lock-dir)
      (($# >= 2)) || die "missing value for $1"
      lock_dir=$2
      [[ -n $lock_dir ]] || die "--lock-dir must not be empty"
      shift 2
      ;;
    --timeout)
      (($# >= 2)) || die "missing value for $1"
      timeout_sec=$2
      shift 2
      ;;
    --log)
      (($# >= 2)) || die "missing value for $1"
      log_file=$2
      [[ -n $log_file ]] || die "--log must not be empty"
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

(($# >= 1)) || { usage >&2; exit 2; }
[[ $timeout_sec =~ ^[0-9]+$ ]] || die "--timeout must be a non-negative integer"
if [[ -n $name && ! $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  die "invalid --name '$name' (use letters, digits, dot, underscore, hyphen)"
fi
if [[ -z $name ]]; then
  name=${1##*/}
  [[ -n $name ]] || die "cannot derive a name from the command; use --name"
  [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid derived name '$name'; use --name"
fi

if [[ $1 == */* ]]; then
  [[ -x $1 ]] || die "command is not executable: $1"
else
  command -v -- "$1" >/dev/null 2>&1 || die "command not found: $1"
fi

require_cmd flock
require_cmd stat
((timeout_sec > 0)) && require_cmd timeout
if [[ -n $log_file ]]; then
  require_cmd date
  : >>"$log_file" || fatal "cannot write log file: $log_file"
fi

lock_dir=${lock_dir:-${TMPDIR:-/tmp}/cron-lock-runner-${EUID}}
if [[ -e $lock_dir || -L $lock_dir ]]; then
  [[ -L $lock_dir ]] && fatal "lock directory is a symlink: $lock_dir"
  [[ -d $lock_dir ]] || fatal "lock path is not a directory: $lock_dir"
else
  mkdir -p -- "$lock_dir" || fatal "cannot create lock directory: $lock_dir"
fi
stat_out=$(stat -c '%a %u' -- "$lock_dir" 2>/dev/null) || fatal "cannot stat lock directory: $lock_dir"
IFS=' ' read -r dir_mode dir_owner <<<"$stat_out"
((dir_owner == EUID)) || fatal "lock directory is not owned by the current user: $lock_dir"
if (( (8#$dir_mode & 8#077) != 0 )); then
  fatal "lock directory is accessible by group or others; use a private directory (chmod 700): $lock_dir"
fi

lock_file="$lock_dir/$name.lock"
[[ ! -L $lock_file ]] || fatal "lock file is a symlink: $lock_file"
exec 9>>"$lock_file" || fatal "cannot open lock file: $lock_file"
if ! flock -n 9; then
  printf '%s: %s is already running; skipping\n' "$SCRIPT" "$name" >&2
  if [[ -n $log_file ]]; then
    printf '%s [%s] skipped: previous run still holds lock\n' "$(date -Is)" "$name" >>"$log_file" || true
  fi
  exit 0
fi

printf -v cmd_display '%q ' "$@"
cmd_display=${cmd_display% }
if [[ -n $log_file ]]; then
  printf '%s [%s] start: %s\n' "$(date -Is)" "$name" "$cmd_display" >>"$log_file"
fi

run_cmd() {
  if ((timeout_sec > 0)); then
    if timeout --kill-after=5 "$timeout_sec" "$@" 9>&-; then
      return 0
    else
      return $?
    fi
  else
    if "$@" 9>&-; then
      return 0
    else
      return $?
    fi
  fi
}

if [[ -n $log_file ]]; then
  if run_cmd "$@" >>"$log_file" 2>&1; then
    rc=0
  else
    rc=$?
  fi
  printf '%s [%s] end: exit %d\n' "$(date -Is)" "$name" "$rc" >>"$log_file"
else
  if run_cmd "$@"; then
    rc=0
  else
    rc=$?
  fi
fi
exit "$rc"
