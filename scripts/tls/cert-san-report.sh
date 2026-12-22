#!/usr/bin/env bash
# Print the subject, issuer, serial, validity window, days remaining, and
# Subject Alternative Names of a PEM certificate. Only the first certificate
# in a bundle is inspected. This is a read-only report; expiry alerting is in
# check-cert-expiry.sh. The script exits 0 even when the certificate is
# expired, so the report can always be read.
#
# Usage: cert-san-report.sh [options] CERTFILE
#   -h, --help    show this help
#
# Exit status: 0 report printed, 1 unreadable/unparsable certificate,
#              2 usage error, 3 required command missing.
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

cert=''
while (($#)); do
  case $1 in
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
cert=$1
[[ -f $cert && -r $cert ]] || die "certificate file not readable: $cert"
require_cmd openssl
require_cmd date
require_cmd awk

subject=$(openssl x509 -in "$cert" -noout -subject 2>/dev/null) || fail "not a valid PEM certificate: $cert"
subject=${subject#subject=}
issuer=$(openssl x509 -in "$cert" -noout -issuer 2>/dev/null) || fail "cannot read issuer"
issuer=${issuer#issuer=}
serial=$(openssl x509 -in "$cert" -noout -serial 2>/dev/null) || fail "cannot read serial"
serial=${serial#serial=}
start_raw=$(openssl x509 -in "$cert" -noout -startdate 2>/dev/null) || fail "cannot read notBefore"
end_raw=$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null) || fail "cannot read notAfter"
not_before=${start_raw#notBefore=}
not_after=${end_raw#notAfter=}
end_epoch=$(date -d "$not_after" +%s 2>/dev/null) || fail "cannot parse notAfter: $not_after"
now=$(date +%s)
if ((end_epoch <= now)); then
  validity="EXPIRED (ended $not_after)"
else
  validity="$(((end_epoch - now) / 86400)) day(s) remaining (until $not_after)"
fi

san_raw=$(openssl x509 -in "$cert" -noout -ext subjectAltName 2>/dev/null || true)
san=$(awk 'NR > 1 { printf "%s%s", (out++ ? " " : ""), $0 } END { print "" }' <<<"$san_raw" |
  sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//')
[[ -n $san ]] || san="(none or extension unsupported)"

printf 'File:       %s\n' "$cert"
printf 'Subject:    %s\n' "$subject"
printf 'Issuer:     %s\n' "$issuer"
printf 'Serial:     %s\n' "$serial"
printf 'Not before: %s\n' "$not_before"
printf 'Validity:   %s\n' "$validity"
printf 'SANs:       %s\n' "$san"
