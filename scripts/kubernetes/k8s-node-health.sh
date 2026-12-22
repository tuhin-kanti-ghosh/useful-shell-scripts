#!/usr/bin/env bash
# Check Kubernetes nodes for NotReady, pressure conditions, and scheduling
# cordons. Read-only; uses the current kubectl context.
#
# Usage: k8s-node-health.sh [-h]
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

require_cmd kubectl
require_cmd jq
require_cmd timeout

if ! nodes_json=$(timeout "${CHECK_TIMEOUT:-30}" kubectl get nodes -o json 2>/dev/null); then
  printf 'UNKNOWN: kubectl get nodes failed\n'
  exit 3
fi

total=$(jq '.items | length' <<<"$nodes_json") || unknown "failed to parse node JSON"
if ((total == 0)); then
  printf 'UNKNOWN: no nodes returned by the API server\n'
  exit 3
fi

findings=$(jq -r '
  .items[] |
  .metadata.name as $name |
  .spec.unschedulable as $unsched |
  (.status.conditions // []) as $conds |
  ($conds | map(select(.type == "Ready")) | length) as $ready_count |
  (
    if $unsched == true then ["WARNING", $name, "unschedulable (cordoned)"] | @tsv else empty end,
    if $ready_count == 0 then ["CRITICAL", $name, "Ready condition missing"] | @tsv else empty end,
    ($conds[] | select(.type == "Ready" and .status != "True") |
      ["CRITICAL", $name, "Ready=\(.status)"] | @tsv),
    ($conds[] | select(
      (.type == "MemoryPressure" or .type == "DiskPressure" or .type == "PIDPressure") and
      .status == "True") |
      ["CRITICAL", $name, "\(.type)=True"] | @tsv),
    ($conds[] | select(.type == "NetworkUnavailable" and .status == "True") |
      ["CRITICAL", $name, "NetworkUnavailable=True"] | @tsv)
  )
' <<<"$nodes_json") || unknown "failed to parse node conditions"

if [[ -z $findings ]]; then
  printf 'OK: %d node(s) Ready without pressure conditions\n' "$total"
  exit 0
fi

worst=0
while IFS=$'\t' read -r severity node message; do
  printf '%s: node=%s %s\n' "$severity" "$node" "$message"
  [[ $severity == CRITICAL ]] && worst=2
  if [[ $severity == WARNING && $worst -lt 1 ]]; then
    worst=1
  fi
done <<<"$findings"
exit "$worst"
