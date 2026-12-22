#!/usr/bin/env bash
# Check that a PEM certificate and an unencrypted private key belong together
# and that the certificate is currently within its validity window. Encrypted
# private keys are rejected rather than prompting for a passphrase.
#
# Usage: cert-key-match.sh --cert FILE --key FILE
#       --cert FILE   PEM certificate (required)
#       --key FILE    unencrypted PEM private key (required)
#   -h, --help        show this help
#
# Exit status: 0 match and valid, 1 mismatch or invalid/expired certificate,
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
key=''
while (($#)); do
  case $1 in
    --cert)
      (($# >= 2)) || die "missing value for $1"
      cert=$2
      shift 2
      ;;
    --key)
      (($# >= 2)) || die "missing value for $1"
      key=$2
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

(($# == 0)) || { usage >&2; exit 2; }
[[ -n $cert ]] || die "--cert is required"
[[ -n $key ]] || die "--key is required"
[[ -f $cert && -r $cert ]] || die "certificate file not readable: $cert"
[[ -f $key && -r $key ]] || die "private key file not readable: $key"
require_cmd openssl
require_cmd sha256sum
require_cmd date

if ! cert_hash=$(openssl x509 -in "$cert" -noout -pubkey 2>/dev/null |
    openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | cut -d' ' -f1) || [[ -z $cert_hash ]]; then
  fail "cannot read public key from certificate: $cert"
fi
if ! key_hash=$(openssl pkey -in "$key" -pubout -outform DER -passin pass: </dev/null 2>/dev/null |
    sha256sum | cut -d' ' -f1) || [[ -z $key_hash ]]; then
  fail "cannot read unencrypted private key: $key (encrypted keys are not supported)"
fi

if [[ $cert_hash != "$key_hash" ]]; then
  printf '%s: FAIL: private key %s does not match certificate %s\n' "$SCRIPT" "$key" "$cert" >&2
  exit 1
fi

subject=$(openssl x509 -in "$cert" -noout -subject 2>/dev/null) || fail "cannot read certificate subject"
subject=${subject#subject=}
start_raw=$(openssl x509 -in "$cert" -noout -startdate 2>/dev/null) || fail "cannot read notBefore"
end_raw=$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null) || fail "cannot read notAfter"
not_before=${start_raw#notBefore=}
not_after=${end_raw#notAfter=}
start_epoch=$(date -d "$not_before" +%s 2>/dev/null) || fail "cannot parse notBefore: $not_before"
end_epoch=$(date -d "$not_after" +%s 2>/dev/null) || fail "cannot parse notAfter: $not_after"
now=$(date +%s)

if ((now < start_epoch)); then
  printf '%s: FAIL: key matches certificate, but certificate is not valid until %s\n' "$SCRIPT" "$not_before" >&2
  exit 1
fi
if ((now > end_epoch)); then
  printf '%s: FAIL: key matches certificate, but certificate expired on %s\n' "$SCRIPT" "$not_after" >&2
  exit 1
fi
days_left=$(((end_epoch - now) / 86400))
printf 'OK: private key matches certificate\n'
printf 'subject: %s\n' "$subject"
printf 'valid:   %s to %s (%d day(s) remaining)\n' "$not_before" "$not_after" "$days_left"
