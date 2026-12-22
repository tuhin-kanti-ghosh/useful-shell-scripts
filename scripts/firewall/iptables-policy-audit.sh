#!/usr/bin/env bash
# Read-only heuristic audit of iptables (or ip6tables) rules from `-S` output.
# Flags ACCEPT default policies on INPUT/FORWARD and ACCEPT rules in those
# chains that have no source/interface/port/state restriction. This is not a
# full firewall review: it only catches trivially open rules and policies.
# Needs root (CAP_NET_ADMIN) to read the ruleset.
#
# Usage: iptables-policy-audit.sh [options]
#       --family ipv4|ipv6   iptables or ip6tables (default: ipv4)
#   -h, --help               show this help
#
# Exit status: 0 no findings, 1 WARNING findings, 3 UNKNOWN/usage error.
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

family=ipv4
while (($#)); do
  case $1 in
    --family)
      (($# >= 2)) || unknown "missing value for $1"
      family=$2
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

case $family in
  ipv4) bin=iptables ;;
  ipv6) bin=ip6tables ;;
  *) unknown "--family must be ipv4 or ipv6" ;;
esac

require_cmd "$bin"
require_cmd awk
require_cmd grep

if ! rules=$("$bin" -w 2 -S 2>&1); then
  detail=$(awk 'NF { line=$0 } END { print line }' <<<"$rules")
  unknown "$bin -S failed: ${detail:-exit non-zero} (run as root)"
fi
if ! grep -qE '^-P[[:space:]]' <<<"$rules"; then
  unknown "$bin -S produced no policy lines"
fi

analysis=$(awk '
function is_open_accept(rule,   r, src, m, st) {
  r = " " rule " "
  if (r ~ /[[:space:]]-i[[:space:]]lo[[:space:]]/) return 0
  if (match(r, /[[:space:]]-s[[:space:]][^[:space:]]+/)) {
    src = substr(r, RSTART, RLENGTH)
    sub(/^[[:space:]]-s[[:space:]]/, "", src)
    if (src != "0.0.0.0/0" && src != "::/0") return 0
  }
  if (r ~ /[[:space:]]-i[[:space:]][^[:space:]]+/) return 0
  if (r ~ /[[:space:]]--(dport|dports|destination-port|destination-ports|sport|sports|source-port|source-ports)([[:space:]]|=)/) return 0
  if (r ~ /[[:space:]]--(src-range|dst-range|match-set|src-type|dst-type|mac-source)([[:space:]]|=)/) return 0
  if (match(r, /[[:space:]]--(ctstate|state)[[:space:]][^[:space:]]+/)) {
    st = substr(r, RSTART, RLENGTH)
    sub(/^[[:space:]]--(ctstate|state)[[:space:]]/, "", st)
    if (st == "RELATED,ESTABLISHED" || st == "ESTABLISHED,RELATED") return 0
  }
  return 1
}
$1 == "-P" {
  policies++
  if (($2 == "INPUT" || $2 == "FORWARD") && $3 == "ACCEPT") {
    printf "WARNING: default %s policy is ACCEPT\n", $2
    warnings++
  } else if (($2 == "INPUT" || $2 == "FORWARD") && $3 != "DROP" && $3 != "REJECT") {
    printf "WARNING: default %s policy is %s (expected DROP or REJECT)\n", $2, $3
    warnings++
  }
}
$1 == "-A" && ($2 == "INPUT" || $2 == "FORWARD") {
  rules_seen++
  if ($0 ~ /(^|[[:space:]])-j[[:space:]]+ACCEPT([[:space:]]|$)/ && is_open_accept($0)) {
    printf "WARNING: unrestricted ACCEPT rule in %s: %s\n", $2, $0
    warnings++
  }
}
END {
  printf "SUMMARY %d %d %d\n", warnings + 0, policies + 0, rules_seen + 0
}
' <<<"$rules")

warnings=0
policies=0
rules_seen=0
while IFS= read -r line; do
  if [[ $line == SUMMARY\ * ]]; then
    IFS=' ' read -r _ warnings policies rules_seen <<<"$line"
  elif [[ -n $line ]]; then
    printf '%s\n' "$line"
  fi
done <<<"$analysis"

if ((warnings == 0)); then
  printf 'OK: %s has no permissive INPUT/FORWARD default policy and no unrestricted ACCEPT rules (%d chain(s), %d rule(s))\n' \
    "$bin" "$policies" "$rules_seen"
  exit 0
fi
printf 'WARNING: %d %s finding(s) across %d chain(s) and %d rule(s)\n' \
  "$warnings" "$bin" "$policies" "$rules_seen"
exit 1
