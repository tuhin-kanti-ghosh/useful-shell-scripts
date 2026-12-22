#!/usr/bin/env bash
# Show systemd journal disk usage and optionally vacuum old entries. The
# default is a dry run; --apply executes journalctl --vacuum-time/--vacuum-size
# and therefore normally needs root.
#
# Usage: vacuum-systemd-journal.sh [options]
#   -d, --keep-days N     vacuum entries older than N days (default: 14)
#   -s, --max-size SIZE   also vacuum until below SIZE, e.g. 500M or 2G
#       --apply           run the vacuum; default only prints the plan
#   -h, --help            show this help
#
# Exit status: 0 success, 1 vacuum failed, 2 usage error, 3 tool missing.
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

keep_days=14
max_size=''
apply=false
while (($#)); do
  case $1 in
    -d|--keep-days)
      (($# >= 2)) || die "missing value for $1"
      keep_days=$2
      shift 2
      ;;
    -s|--max-size)
      (($# >= 2)) || die "missing value for $1"
      max_size=$2
      shift 2
      ;;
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

[[ $keep_days =~ ^[1-9][0-9]*$ ]] || die "--keep-days must be a positive integer"
[[ -z $max_size || $max_size =~ ^[0-9]+[KMGTPE]?$ ]] || die "--max-size must look like 500M, 2G, or bytes"
require_cmd journalctl

log "current journal disk usage:"
if ! journalctl --disk-usage; then
  fail "journalctl --disk-usage failed"
fi

vacuum_cmd=(journalctl --vacuum-time="${keep_days}d")
[[ -n $max_size ]] && vacuum_cmd+=(--vacuum-size="$max_size")

if ! $apply; then
  printf 'dry run: would run'
  printf ' %q' "${vacuum_cmd[@]}"
  printf '\n'
  exit 0
fi
if ((EUID != 0)); then
  fail "--apply must be run as root (journal vacuum modifies /var/log/journal)"
fi

log "running ${vacuum_cmd[*]}"
if ! "${vacuum_cmd[@]}"; then
  fail "journal vacuum failed"
fi
log "journal disk usage after vacuum:"
journalctl --disk-usage || true
