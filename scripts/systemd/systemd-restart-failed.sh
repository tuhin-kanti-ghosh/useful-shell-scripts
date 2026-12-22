#!/usr/bin/env bash
# Restart failed systemd services. The default is a dry run; --apply restarts
# each failed .service unit once and verifies it is no longer failed. Only
# service units are touched (not mounts, sockets, or timers). A lock prevents
# two invocations from racing. Check the unit logs first if a service is
# crash-looping.
#
# Usage: systemd-restart-failed.sh [options]
#       --apply     restart failed services (requires root)
#       --dry-run   show what would be restarted (default)
#   -h, --help      show this help
#
# Exit status: 0 nothing to do or all restarted, 1 one or more restarts failed,
#              2 usage/configuration error, 3 systemctl unavailable.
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
while (($#)); do
  case $1 in
    --apply)
      apply=true
      shift
      ;;
    --dry-run)
      apply=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1"
      ;;
  esac
done

require_cmd systemctl
require_cmd awk
require_cmd flock

if ! raw=$(systemctl --failed --type=service --no-legend --plain --no-pager 2>/dev/null); then
  fail "systemctl --failed failed (is systemd running?)"
fi
mapfile -t units < <(awk 'NF >= 1 && $1 ~ /\.service$/ { print $1 }' <<<"$raw")
if ((${#units[@]} == 0)); then
  printf 'no failed services\n'
  exit 0
fi

if ! $apply; then
  printf 'dry run: %d failed service(s) would be restarted:\n' "${#units[@]}"
  for unit in "${units[@]}"; do
    printf 'would restart %s\n' "$unit"
  done
  exit 0
fi

((EUID == 0)) || fail "--apply requires root"
lock_file="${TMPDIR:-/tmp}/systemd-restart-failed.lock"
exec 9>"$lock_file"
flock -n 9 || fail "another restart-failed run is already in progress"

failed=0
for unit in "${units[@]}"; do
  log "restarting $unit"
  if systemctl restart "$unit"; then
    if systemctl is-failed --quiet "$unit" 2>/dev/null; then
      printf 'FAILED: %s is still in failed state after restart\n' "$unit" >&2
      failed=$((failed + 1))
    else
      printf 'restarted: %s\n' "$unit"
    fi
  else
    printf 'FAILED: systemctl restart %s returned non-zero\n' "$unit" >&2
    failed=$((failed + 1))
  fi
done

if ((failed > 0)); then
  fail "$failed of ${#units[@]} failed service(s) did not recover"
fi
printf 'restarted %d service(s); none remain failed\n' "${#units[@]}"
