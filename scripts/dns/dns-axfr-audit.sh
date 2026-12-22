#!/usr/bin/env bash
# Check whether a zone's authoritative nameservers allow unauthenticated AXFR
# zone transfers. Only run this against zones you own or are explicitly
# authorised to assess: a successful transfer discloses every record in the
# zone, and third-party testing without permission is not acceptable.
#
# Usage: dns-axfr-audit.sh [options] ZONE
#       --server SERVER  resolver used to discover NS records (default: system)
#       --timeout SEC    dig timeout per nameserver (default: 5)
#   -h, --help           show this help
#
# Exit status: 0 every nameserver refused or timed out, 1 at least one
#              nameserver allowed a transfer or could not be classified,
#              2 usage error, 3 prerequisite/discovery failure.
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
unknown() {
  printf '%s: UNKNOWN: %s\n' "$SCRIPT" "$*" >&2
  exit 3
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || unknown "required command not found: $1"
}

server=''
timeout=5
zone=''
while (($#)); do
  case $1 in
    --server)
      (($# >= 2)) || die "missing value for $1"
      server=$2
      shift 2
      ;;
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
zone=${1%.}
[[ $zone =~ ^[A-Za-z0-9._-]+$ && $zone != -* ]] || die "invalid zone name: $zone"
[[ $zone == *.* || $zone == .* ]] || die "zone must look like a fully qualified domain name"
[[ -z $server || $server =~ ^[A-Za-z0-9._:%-]+$ ]] || die "invalid resolver: $server"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || die "--timeout must be a positive integer"
require_cmd dig
require_cmd timeout
require_cmd sort

resolver_args=()
[[ -n $server ]] && resolver_args+=("@$server")

if ! ns_raw=$(dig +time="$timeout" +tries=1 +short NS "$zone" "${resolver_args[@]}" 2>/dev/null); then
  unknown "NS lookup failed for $zone"
fi
mapfile -t nameservers < <(awk 'NF { sub(/\.$/, "", $0); print tolower($0) }' <<<"$ns_raw" | sort -u)
if ((${#nameservers[@]} == 0)); then
  unknown "no NS records found for $zone"
fi

overall=0
for ns in "${nameservers[@]}"; do
  [[ $ns =~ ^[A-Za-z0-9._-]+$ ]] || { printf 'INCONCLUSIVE %s invalid nameserver name\n' "$ns"; overall=1; continue; }
  set +e
  output=$(timeout "$((timeout * 3 + 5))" dig +time="$timeout" +tries=1 "@$ns" "$zone" AXFR 2>&1)
  rc=$?
  set -e
  if grep -q 'XFR size:' <<<"$output"; then
    size=$(grep -o 'XFR size: [0-9]* records' <<<"$output" | head -n 1)
    printf 'OPEN: %s allowed AXFR (%s) - restrict transfers to trusted secondaries\n' "$ns" "${size:-size unknown}"
    overall=1
  elif grep -qiE 'Transfer failed|REFUSED|connection timed out|communications error|no servers could be reached|network is unreachable|connection refused' <<<"$output"; then
    printf 'OK: %s refused or did not answer AXFR\n' "$ns"
  else
    printf 'INCONCLUSIVE: %s could not be classified (dig exit %d)\n' "$ns" "$rc"
    overall=1
  fi
done

if ((overall == 0)); then
  printf 'OK: %d nameserver(s) for %s did not allow AXFR\n' "${#nameservers[@]}" "$zone"
fi
exit "$overall"
