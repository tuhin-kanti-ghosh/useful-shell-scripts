#!/usr/bin/env bash
# Read-only heuristic audit of the live nftables ruleset (`nft list ruleset`).
# Flags an empty ruleset, a missing filter base chain hooked to input, input
# or forward base chains whose policy is accept (explicit or default), and
# unconditional `accept` rules at the top level of an input chain. Needs root
# (CAP_NET_ADMIN) to read the ruleset.
#
# Usage: nftables-policy-audit.sh [-h]
#   -h, --help    show this help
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

while (($#)); do
  case $1 in
    -h|--help)
      usage
      exit 0
      ;;
    *)
      unknown "unknown option: $1"
      ;;
  esac
done

require_cmd nft
require_cmd awk

if ! ruleset=$(nft list ruleset 2>&1); then
  detail=$(awk 'NF { line=$0 } END { print line }' <<<"$ruleset")
  unknown "nft list ruleset failed: ${detail:-exit non-zero} (run as root)"
fi

mapfile -t findings < <(awk '
{
  line = $0
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
  header = 0
  if (line ~ /^chain[[:space:]]+[^[:space:]{}]+[[:space:]]*\{/) {
    c = line
    sub(/^chain[[:space:]]+/, "", c)
    sub(/[[:space:]]*\{.*$/, "", c)
    chain = c
    header = 1
  }
  if (chain != "" && depth == chain_depth) {
    if (line ~ /^(counter[[:space:]]+)?accept([[:space:]]|$)/) {
      open_accept[chain]++
    } else if (line ~ /^type[[:space:]]+filter[[:space:]]+hook[[:space:]]+(input|forward)([[:space:]]|;)/) {
      hook = line
      sub(/^type[[:space:]]+filter[[:space:]]+hook[[:space:]]+/, "", hook)
      sub(/[[:space:];].*$/, "", hook)
      pol = "accept"
      if (match(line, /policy[[:space:]]+(accept|drop|reject)/)) {
        pol = substr(line, RSTART, RLENGTH)
        sub(/^policy[[:space:]]+/, "", pol)
      }
      if (hook == "input") {
        has_input = 1
        base_input[chain] = 1
        if (pol == "accept") input_accept[chain] = 1
      } else if (hook == "forward") {
        base_forward[chain] = 1
        if (pol == "accept") forward_accept[chain] = 1
      }
    }
  }
  if (line ~ /^table[[:space:]]/) tables++
  tmp = $0
  opens = gsub(/\{/, "{", tmp)
  tmp = $0
  closes = gsub(/\}/, "}", tmp)
  depth += opens - closes
  if (header) chain_depth = depth
  if (chain != "" && chain_depth >= 0 && depth < chain_depth) {
    chain = ""
    chain_depth = -1
  }
}
END {
  if (tables == 0) {
    print "WARNING: nftables ruleset contains no tables"
  } else {
    if (!has_input) print "WARNING: no nftables base chain is hooked to input"
    for (c in base_input) {
      if (input_accept[c]) printf "WARNING: input base chain %s has an accept default policy\n", c
      if (open_accept[c] > 0) printf "WARNING: input base chain %s has %d unconditional accept rule(s)\n", c, open_accept[c]
    }
    for (c in base_forward) {
      if (forward_accept[c]) printf "WARNING: forward base chain %s has an accept default policy\n", c
    }
  }
}
' <<<"$ruleset")

if ((${#findings[@]} == 0)); then
  printf 'OK: nftables input/forward base chains restrict unmatched traffic and no unconditional input accept rule was found\n'
  exit 0
fi
for line in "${findings[@]}"; do
  [[ -n $line ]] && printf '%s\n' "$line"
done
printf 'WARNING: %d nftables policy finding(s)\n' "${#findings[@]}"
exit 1
