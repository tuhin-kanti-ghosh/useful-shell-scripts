#!/usr/bin/env bash
# Compare DNS answers for a name and type across several recursive resolvers.
# Useful after changing records to see whether caches have converged. Public
# resolvers are only contacted over the network; pass --resolver to use your
# own list (for example internal resolvers for a split-horizon zone).
#
# Usage: dns-propagation-check.sh [options] NAME
#       --type TYPE        record type (default: A)
#       --resolver SERVER  resolver to query (repeatable; defaults to four public resolvers)
#       --timeout SEC      dig timeout per resolver (default: 3)
#   -h, --help             show this help
#
# Exit status: 0 all resolvers returned the same non-empty answer, 1 mismatch
#              or a resolver failed/returned empty, 2 usage error, 3 dig missing.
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
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

rtype=A
timeout=3
resolvers=()
name=''
while (($#)); do
  case $1 in
    --type)
      (($# >= 2)) || die "missing value for $1"
      rtype=$2
      shift 2
      ;;
    --resolver)
      (($# >= 2)) || die "missing value for $1"
      resolvers+=("$2")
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
name=$1
[[ $name =~ ^[A-Za-z0-9._-]+$ && $name != -* ]] || die "invalid DNS name: $name"
rtype=${rtype^^}
[[ $rtype =~ ^[A-Z0-9]+$ ]] || die "invalid record type: $rtype"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || die "--timeout must be a positive integer"
if ((${#resolvers[@]} == 0)); then
  resolvers=(1.1.1.1 8.8.8.8 9.9.9.9 208.67.222.222)
fi
for resolver in "${resolvers[@]}"; do
  [[ $resolver =~ ^[A-Za-z0-9._:%-]+$ ]] || die "invalid resolver: $resolver"
done
require_cmd dig
require_cmd sort

baseline=''
baseline_resolver=''
mismatches=0
failures=0

for resolver in "${resolvers[@]}"; do
  if ! raw=$(dig +time="$timeout" +tries=1 +noall +comments +answer "@$resolver" "$name" "$rtype" 2>/dev/null); then
    printf 'FAIL     %-18s query failed\n' "$resolver"
    failures=$((failures + 1))
    continue
  fi
  status=$(awk 'match($0, /status: [A-Z]+/) { print substr($0, RSTART + 8, RLENGTH - 8); exit }' <<<"$raw")
  values=$(awk '
    /^;; ANSWER SECTION:/ { in_answer = 1; next }
    /^;;/ { in_answer = 0; next }
    in_answer && NF >= 5 {
      rdata = $5
      for (i = 6; i <= NF; i++) rdata = rdata " " $i
      print rdata
    }
  ' <<<"$raw" | sort -u)

  if [[ $status != NOERROR || -z $values ]]; then
    printf 'FAIL     %-18s status=%s answers=%s\n' "$resolver" "${status:-unparsable}" "$(wc -l <<<"${values:-}")"
    failures=$((failures + 1))
    continue
  fi

  if [[ -z $baseline ]]; then
    baseline=$values
    baseline_resolver=$resolver
    printf 'BASELINE %-18s %s\n' "$resolver" "$(tr '\n' ' ' <<<"$values" | sed 's/ $//')"
  elif [[ $values == "$baseline" ]]; then
    printf 'MATCH    %-18s %s\n' "$resolver" "$(tr '\n' ' ' <<<"$values" | sed 's/ $//')"
  else
    printf 'MISMATCH %-18s %s (baseline from %s)\n' \
      "$resolver" "$(tr '\n' ' ' <<<"$values" | sed 's/ $//')" "$baseline_resolver"
    mismatches=$((mismatches + 1))
  fi
done

if ((failures == 0 && mismatches == 0)); then
  printf 'OK: %d resolver(s) agree on %s %s\n' "${#resolvers[@]}" "$name" "$rtype"
  exit 0
fi
printf 'INCONSISTENT: %d mismatch(es), %d failed resolver(s) for %s %s\n' \
  "$mismatches" "$failures" "$name" "$rtype"
exit 1
