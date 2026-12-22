#!/usr/bin/env bash
# Monitoring check for UFW. Reports CRITICAL when UFW is inactive, undefined,
# or its status cannot be read; WARNING when the default incoming policy is
# allow or logging is off. Needs root (or CAP_NET_ADMIN) to read `ufw status`.
#
# Usage: ufw-status-check.sh [-h]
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

require_cmd ufw
require_cmd awk

set +e
output=$(ufw status verbose 2>&1)
rc=$?
set -e
if ((rc != 0)); then
  detail=$(awk 'NF { line=$0 } END { print line }' <<<"$output")
  unknown "ufw status failed: ${detail:-exit $rc}"
fi

status=$(awk -F': ' '/^Status:/ { print $2; exit }' <<<"$output")
[[ -n $status ]] || unknown "could not parse Status from ufw output"

if [[ ${status,,} != active ]]; then
  printf 'CRITICAL: ufw is %s\n' "$status"
  exit 2
fi

incoming=$(awk '/^Default:/ {
  if (match($0, /(allow|deny|reject) \(incoming\)/)) {
    s = substr($0, RSTART, RLENGTH)
    sub(/ \(incoming\)$/, "", s)
    print s
    exit
  }
}' <<<"$output")

logging=$(awk -F': ' '/^Logging:/ { split($2, a, " "); print a[1]; exit }' <<<"$output")
worst=0
warnings=0
warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
  if ((worst < 1)); then worst=1; fi
}

if [[ $incoming == allow ]]; then
  warn "default incoming policy is allow"
elif [[ $incoming != deny && $incoming != reject ]]; then
  warn "could not determine default incoming policy (expected deny or reject)"
fi

if [[ ${logging,,} != on ]]; then
  warn "ufw logging is ${logging:-unknown} (expected on)"
fi

if ((worst == 0)); then
  printf 'OK: ufw active; default incoming %s; logging %s\n' "$incoming" "$logging"
  exit 0
fi
printf 'WARNING: ufw active with %d configuration finding(s) (incoming=%s logging=%s)\n' \
  "$warnings" "${incoming:-unknown}" "${logging:-unknown}"
exit 1
