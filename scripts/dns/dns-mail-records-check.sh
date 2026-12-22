#!/usr/bin/env bash
# Audit the DNS records that control email delivery and authentication for a
# domain: MX, SPF (apex TXT), and DMARC (_dmarc TXT). DKIM is not checked
# because selectors are site-specific and cannot be enumerated from DNS.
#
# Usage: dns-mail-records-check.sh [options] DOMAIN
#       --timeout SEC   dig timeout (default: 3)
#   -h, --help          show this help
#
# Exit status: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN/usage error.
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

timeout=3
domain=''
while (($#)); do
  case $1 in
    --timeout)
      (($# >= 2)) || unknown "missing value for $1"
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
      unknown "unknown option: $1"
      ;;
    *)
      break
      ;;
  esac
done

(($# == 1)) || unknown "usage: $SCRIPT [options] DOMAIN"
domain=${1%.}
[[ $domain =~ ^[A-Za-z0-9._-]+$ && $domain != -* && $domain == *.* ]] || unknown "invalid domain: $domain"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
require_cmd dig

worst=0
ok() {
  printf 'OK: %s\n' "$*"
}
warn() {
  printf 'WARNING: %s\n' "$*"
  if ((worst < 1)); then worst=1; fi
}
crit() {
  printf 'CRITICAL: %s\n' "$*"
  worst=2
}

dig_short() {
  local name=$1 type=$2
  dig +short +time="$timeout" +tries=1 "$name" "$type" 2>/dev/null
}

# MX records
if ! mx_raw=$(dig_short "$domain" MX); then
  unknown "MX query failed for $domain"
fi
mx_records=$(awk 'NF { print }' <<<"$mx_raw")
if [[ -z $mx_records ]]; then
  warn "$domain has no MX records"
else
  ok "$domain has $(wc -l <<<"$mx_records") MX record(s)"
fi

# SPF lives in apex TXT records. Strip quotes and concatenate quoted strings.
if ! txt_raw=$(dig_short "$domain" TXT); then
  unknown "TXT query failed for $domain"
fi
mapfile -t spf_records < <(tr -d '"' <<<"$txt_raw" | grep -Ei '^v=spf1([[:space:]]|$)' || true)
if ((${#spf_records[@]} == 0)); then
  warn "$domain has no SPF record"
elif ((${#spf_records[@]} > 1)); then
  crit "$domain publishes ${#spf_records[@]} SPF records (RFC 7208 allows only one)"
else
  spf=${spf_records[0]}
  IFS=' ' read -r -a terms <<<"$spf"
  verdict=''
  for term in "${terms[@]:1}"; do
    case ${term,,} in
      all|+all) verdict=allow_all; break ;;
      '?all') verdict=neutral_all; break ;;
      '~all') verdict=softfail; break ;;
      '-all') verdict=hardfail; break ;;
    esac
  done
  case $verdict in
    allow_all) crit "SPF for $domain allows every sender (all or +all): $spf" ;;
    neutral_all) warn "SPF for $domain uses ?all (neutral, not a real restriction): $spf" ;;
    hardfail) ok "SPF for $domain ends with -all (hardfail)" ;;
    softfail) ok "SPF for $domain ends with ~all (softfail)" ;;
    '') warn "SPF for $domain has no all mechanism; unlisted senders are not explicitly rejected" ;;
  esac
fi

# DMARC lives at _dmarc.DOMAIN
if ! dmarc_raw=$(dig_short "_dmarc.$domain" TXT); then
  unknown "DMARC TXT query failed for _dmarc.$domain"
fi
mapfile -t dmarc_records < <(tr -d '"' <<<"$dmarc_raw" | grep -Ei '^v=DMARC1(;|$)' || true)
if ((${#dmarc_records[@]} == 0)); then
  warn "$domain has no DMARC record at _dmarc.$domain"
elif ((${#dmarc_records[@]} > 1)); then
  crit "$domain publishes ${#dmarc_records[@]} DMARC records (only one is allowed)"
else
  dmarc=${dmarc_records[0]}
  if [[ $dmarc =~ (^|;)[[:space:]]*p=([A-Za-z]+) ]]; then
    policy=${BASH_REMATCH[2],,}
    case $policy in
      none) warn "DMARC policy for $domain is p=none (monitoring only, no enforcement)" ;;
      quarantine|reject) ok "DMARC policy for $domain is p=$policy" ;;
      *) crit "DMARC for $domain has invalid policy p=$policy" ;;
    esac
  else
    crit "DMARC for $domain has no p= policy tag: $dmarc"
  fi
fi

exit "$worst"
