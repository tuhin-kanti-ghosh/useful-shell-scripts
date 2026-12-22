#!/usr/bin/env bash
# Estimate the IPv4 path MTU to a host by sending ICMP echo packets with the
# Don't Fragment bit and binary-searching the largest payload that succeeds.
# Requires iputils ping with -M do support and permission to use raw sockets.
# Hosts that drop ICMP echo will fail, even if TCP works.
#
# Usage: mtu-probe.sh [options] HOST
#       --timeout SEC   per-probe reply timeout (default: 2)
#   -h, --help          show this help
#
# Exit status: 0 answered, 1 no ICMP replies, 2 usage error, 3 ping unavailable.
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

timeout=2
host=''
while (($#)); do
  case $1 in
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
[[ -n $host ]] || die "HOST must not be empty"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || die "--timeout must be a positive integer"
require_cmd ping

probe() {
  ping -4 -n -c 1 -W "$timeout" -M do -s "$1" -- "$host" >/dev/null 2>&1
}

if ! probe 0; then
  fail "no IPv4 ICMP echo reply from $host (filtered, unreachable, or ping lacks -M do)"
fi

low=0
high=65507
while ((low < high)); do
  mid=$(((low + high + 1) / 2))
  if probe "$mid"; then
    low=$mid
  else
    high=$((mid - 1))
  fi
done

mtu=$((low + 28))
printf 'path MTU to %s: %d bytes (max IPv4 payload %d + 20 IP + 8 ICMP)\n' "$host" "$mtu" "$low"
