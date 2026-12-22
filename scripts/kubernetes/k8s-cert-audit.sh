#!/usr/bin/env bash
# Check expiry dates of certificates stored in kubernetes.io/tls Secrets.
# Only tls.crt is decoded; private key data is not written anywhere.
#
# Usage: k8s-cert-audit.sh [options]
#   -n, --namespace NAME    namespace (default: all namespaces)
#       --warn-days N       warning threshold in days (default: 30)
#       --crit-days N       critical threshold in days (default: 7)
#   -h, --help              show this help
#
# Exit status: 0 OK, 1 WARNING, 2 CRITICAL, 3 UNKNOWN/usage error.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C
umask 077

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

namespace=''
warn_days=30
crit_days=7
while (($#)); do
  case $1 in
    -n|--namespace)
      (($# >= 2)) || unknown "missing value for $1"
      namespace=$2
      shift 2
      ;;
    --warn-days)
      (($# >= 2)) || unknown "missing value for $1"
      warn_days=$2
      shift 2
      ;;
    --crit-days)
      (($# >= 2)) || unknown "missing value for $1"
      crit_days=$2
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

[[ $warn_days =~ ^[1-9][0-9]*$ && $crit_days =~ ^[1-9][0-9]*$ ]] || unknown "thresholds must be positive integers"
((crit_days < warn_days)) || unknown "--crit-days must be less than --warn-days"
require_cmd kubectl
require_cmd jq
require_cmd openssl
require_cmd base64
require_cmd date
require_cmd timeout
require_cmd mktemp

ns_args=(-A)
[[ -n $namespace ]] && ns_args=(-n "$namespace")

secrets_json=$(timeout "${CHECK_TIMEOUT:-30}" kubectl get secrets "${ns_args[@]}" -o json 2>/dev/null) ||
  { printf 'UNKNOWN: kubectl get secrets failed\n'; exit 3; }

tmp=$(mktemp)
trap 'rm -f -- "$tmp"' EXIT
if ! jq -r '
  .items[] |
  select(.type == "kubernetes.io/tls") |
  [.metadata.namespace, .metadata.name, (.data["tls.crt"] // "")] | @tsv
' <<<"$secrets_json" >"$tmp"; then
  unknown "failed to parse Secret JSON"
fi
unset secrets_json

now=$(date +%s)
total=0
worst=0
min_days=''
min_label=''

while IFS=$'\t' read -r ns name crt_b64; do
  [[ -n $name ]] || continue
  total=$((total + 1))
  if [[ -z $crt_b64 ]]; then
    printf 'WARNING: Secret %s/%s has no tls.crt data\n' "$ns" "$name"
    if ((worst < 1)); then worst=1; fi
    continue
  fi
  if ! enddate=$(printf '%s\n' "$crt_b64" | base64 -d | openssl x509 -inform PEM -noout -enddate 2>/dev/null) ||
    ! end_epoch=$(date -d "${enddate#notAfter=}" +%s 2>/dev/null); then
    printf 'WARNING: Secret %s/%s contains a certificate that could not be parsed\n' "$ns" "$name"
    if ((worst < 1)); then worst=1; fi
    continue
  fi
  days_left=$(((end_epoch - now) / 86400))
  label="$ns/$name"
  if [[ -z $min_days || $days_left -lt $min_days ]]; then
    min_days=$days_left
    min_label=$label
  fi
  if ((days_left < 0)); then
    printf 'CRITICAL: Secret %s expired %d day(s) ago\n' "$label" "$((-days_left))"
    worst=2
  elif ((days_left < crit_days)); then
    printf 'CRITICAL: Secret %s expires in %d day(s)\n' "$label" "$days_left"
    worst=2
  elif ((days_left < warn_days)); then
    printf 'WARNING: Secret %s expires in %d day(s)\n' "$label" "$days_left"
    if ((worst < 1)); then worst=1; fi
  fi
done <"$tmp"

if ((total == 0)); then
  printf 'OK: no kubernetes.io/tls Secrets found\n'
  exit 0
fi
if ((worst == 0)); then
  printf 'OK: %d TLS Secret(s); nearest expiry is %s in %d day(s)\n' "$total" "$min_label" "$min_days"
fi
exit "$worst"
