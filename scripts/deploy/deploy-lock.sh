#!/usr/bin/env bash
# Run a deployment command while holding an exclusive flock on a lock file.
# The lock is non-blocking by default; use --wait to queue. The command runs
# with the lock file descriptor closed so a background child cannot keep the
# lock alive after this wrapper exits.
#
# Usage: deploy-lock.sh --lock-file FILE [options] -- COMMAND [ARGS...]
#   -l, --lock-file FILE   lock file path (required)
#   -n, --name NAME        label used in log lines (default: deploy)
#       --wait SECONDS     wait up to SECONDS for the lock (default: 0, fail fast)
#   -h, --help             show this help
#
# Exit status: the child's exit status, or 1 when the lock is busy,
#              2 for usage or setup errors.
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
  printf '%s [%s] %s\n' "$(date -u +%FT%TZ)" "$label" "$*" >&2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

lock_file=''
label=deploy
wait_seconds=0

while (($#)); do
  case $1 in
    -l|--lock-file)
      (($# >= 2)) || die "missing value for $1"
      lock_file=$2
      shift 2
      ;;
    -n|--name)
      (($# >= 2)) || die "missing value for $1"
      label=$2
      shift 2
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

[[ -n $lock_file ]] || die "--lock-file is required"
(($# >= 1)) || die "a command is required after --"
[[ $wait_seconds =~ ^[0-9]+$ ]] || die "--wait must be a non-negative integer"
require_cmd flock
require_cmd mkdir
require_cmd date

mkdir -p -- "$(dirname -- "$lock_file")" || fail "cannot create lock directory"
exec 9>"$lock_file" || fail "cannot open lock file: $lock_file"

if ((wait_seconds == 0)); then
  flock -n 9 || fail "lock is busy: $lock_file"
else
  flock -w "$wait_seconds" 9 || fail "timed out waiting for lock: $lock_file"
fi

log "starting: $*"
start=$SECONDS
set +e
"$@" 9>&-
rc=$?
set -e
elapsed=$((SECONDS - start))
log "finished: exit=$rc duration=${elapsed}s"
exit "$rc"
