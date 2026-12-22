#!/usr/bin/env bash
# Read-only check of firewalld and its active zones. Reports CRITICAL when
# firewalld is not running, WARNING when a zone target is ACCEPT, the trusted
# zone is active, or no zone is bound to an interface/source. Needs privileges
# to talk to firewalld (usually root).
#
# Usage: firewalld-service-audit.sh [-h]
#   -h, --help    show this help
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

require_cmd firewall-cmd
require_cmd awk

set +e
state_out=$(firewall-cmd --state 2>&1)
state_rc=$?
set -e
if [[ ${state_out,,} == *not\ running* ]]; then
  printf 'CRITICAL: firewalld is not running\n'
  exit 2
fi
if ((state_rc != 0)) || [[ ${state_out,,} != *running* ]]; then
  detail=$(awk 'NF { line=$0 } END { print line }' <<<"$state_out")
  unknown "firewall-cmd --state failed: ${detail:-exit $state_rc}"
fi

if ! zones_raw=$(firewall-cmd --get-active-zones 2>&1); then
  detail=$(awk 'NF { line=$0 } END { print line }' <<<"$zones_raw")
  unknown "firewall-cmd --get-active-zones failed: ${detail:-exit non-zero}"
fi

zones=()
while IFS= read -r zone; do
  [[ -n $zone ]] && zones+=("$zone")
done < <(awk '
  NF && $0 !~ /^[[:space:]]/ {
    z = $1
    sub(/^\(active\)$/, "", z)
    if (!(z in seen)) { seen[z] = 1; print z }
  }
' <<<"$zones_raw")

worst=0
warnings=0
warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
  if ((worst < 1)); then worst=1; fi
}

if ((${#zones[@]} == 0)); then
  default_zone=$(firewall-cmd --get-default-zone 2>/dev/null || true)
  if [[ -z $default_zone ]]; then
    unknown "firewalld reported no active zones and no default zone"
  fi
  warn "no active zones are bound to interfaces or sources (inspecting default zone $default_zone)"
  zones=("$default_zone")
fi

inspected=0
for zone in "${zones[@]}"; do
  if ! zone_info=$(firewall-cmd --zone="$zone" --list-all 2>&1); then
    detail=$(awk 'NF { line=$0 } END { print line }' <<<"$zone_info")
    warn "could not inspect zone $zone: ${detail:-exit non-zero}"
    continue
  fi
  inspected=$((inspected + 1))
  target=$(awk -F': *' '$1 ~ /^[[:space:]]*target$/ { print $2; exit }' <<<"$zone_info")
  services=$(awk -F': *' '$1 ~ /^[[:space:]]*services$/ { print $2; exit }' <<<"$zone_info")
  ports=$(awk -F': *' '$1 ~ /^[[:space:]]*ports$/ { print $2; exit }' <<<"$zone_info")
  masquerade=$(awk -F': *' '$1 ~ /^[[:space:]]*masquerade$/ { print $2; exit }' <<<"$zone_info")
  printf 'zone %-12s target=%-8s masquerade=%-4s services=[%s] ports=[%s]\n' \
    "$zone" "${target:-unknown}" "${masquerade:--}" "${services:--}" "${ports:--}"
  if [[ ${target^^} == ACCEPT ]]; then
    warn "zone $zone target is ACCEPT (all unmatched traffic is accepted)"
  fi
  if [[ $zone == trusted ]]; then
    warn "zone trusted accepts all traffic; verify it is only bound to trusted interfaces/sources"
  fi
done

((inspected > 0)) || unknown "no active or default zone could be inspected"

if ((worst == 0)); then
  printf 'OK: firewalld running; %d zone(s) inspected; no permissive target configuration found\n' "$inspected"
  exit 0
fi
printf 'WARNING: %d finding(s) across %d inspected zone(s)\n' "$warnings" "$inspected"
exit 1
