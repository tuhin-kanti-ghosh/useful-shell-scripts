#!/usr/bin/env bash
# Report listening TCP/UDP sockets with their process names and mark each one
# EXPOSED (wildcard or non-loopback address) or LOCAL (loopback only). Run as
# root to see process ownership for sockets owned by other users.
#
# Usage: listening-ports-report.sh [options]
#       --tcp             show TCP only
#       --udp             show UDP only
#       --exposed-only    hide loopback-only listeners
#   -h, --help            show this help
#
# Exit status: 0 success, 1 ss failed, 2 usage error, 3 ss missing.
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
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

tcp=false
udp=false
exposed_only=false
while (($#)); do
  case $1 in
    --tcp)
      tcp=true
      shift
      ;;
    --udp)
      udp=true
      shift
      ;;
    --exposed-only)
      exposed_only=true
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

$tcp || $udp || { tcp=true; udp=true; }
require_cmd ss
require_cmd awk

ss_args=(-H -l -n)
if $tcp && $udp; then
  ss_args+=(-t -u -p)
elif $tcp; then
  ss_args+=(-t -p)
else
  ss_args+=(-u -p)
fi

tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
if ! ss "${ss_args[@]}" >"$tmp" 2>/dev/null; then
  fail "ss failed to list listening sockets"
fi

awk -v exposed_only="$exposed_only" '
  function is_loopback(addr) {
    return addr ~ /^127\./ || addr ~ /^localhost:/ || addr ~ /^\[::1\]:/ || addr ~ /^::1:/ || addr ~ /%lo:/
  }
  NF >= 4 {
    if ($1 == "tcp" || $1 == "udp") {
      proto = $1
      state = $2
      local = $5
      proc_start = 7
    } else {
      state = $1
      proto = (state == "LISTEN") ? "tcp" : "udp"
      local = $4
      proc_start = 6
    }
    proc = ""
    for (i = proc_start; i <= NF; i++) proc = proc (proc == "" ? "" : " ") $i
    if (proc == "") proc = "-"
    scope = is_loopback(local) ? "LOCAL" : "EXPOSED"
    counts[scope]++
    total++
    if (exposed_only && scope != "EXPOSED") next
    if (!printed_header) {
      printf "%-8s %-4s %-24s %s\n", "SCOPE", "PROTO", "LOCAL_ADDRESS", "PROCESS"
      printed_header = 1
    }
    printf "%-8s %-4s %-24s %s\n", scope, proto, local, proc
  }
  END {
    printf "%d listener(s): %d exposed, %d loopback-only\n", total, counts["EXPOSED"], counts["LOCAL"] > "/dev/stderr"
  }
' "$tmp"
