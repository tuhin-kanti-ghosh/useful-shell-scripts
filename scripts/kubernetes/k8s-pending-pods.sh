#!/usr/bin/env bash
# Report pods that have been Pending longer than the warning or critical age
# threshold, usually because of unschedulable resources, volumes, or image
# pulls. Read-only.
#
# Usage: k8s-pending-pods.sh [options]
#   -n, --namespace NAME     namespace (default: all namespaces)
#       --warn-minutes N     warning age in minutes (default: 5)
#       --crit-minutes N     critical age in minutes (default: 30)
#   -h, --help               show this help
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

namespace=''
warn_minutes=5
crit_minutes=30
while (($#)); do
  case $1 in
    -n|--namespace)
      (($# >= 2)) || unknown "missing value for $1"
      namespace=$2
      shift 2
      ;;
    --warn-minutes)
      (($# >= 2)) || unknown "missing value for $1"
      warn_minutes=$2
      shift 2
      ;;
    --crit-minutes)
      (($# >= 2)) || unknown "missing value for $1"
      crit_minutes=$2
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

[[ $warn_minutes =~ ^[1-9][0-9]*$ && $crit_minutes =~ ^[1-9][0-9]*$ ]] || unknown "thresholds must be positive integers"
((warn_minutes < crit_minutes)) || unknown "--warn-minutes must be less than --crit-minutes"
require_cmd kubectl
require_cmd jq
require_cmd timeout

ns_args=(-A)
[[ -n $namespace ]] && ns_args=(-n "$namespace")

if ! pods_json=$(timeout "${CHECK_TIMEOUT:-30}" kubectl get pods --field-selector=status.phase=Pending "${ns_args[@]}" -o json 2>/dev/null); then
  printf 'UNKNOWN: kubectl get pods failed\n'
  exit 3
fi

pending=$(jq -r '
  .items[] |
  [
    .metadata.namespace,
    .metadata.name,
    ([((now - (.metadata.creationTimestamp | fromdateiso8601)) / 60 | floor), 0] | max | tostring),
    (.status.reason // "-"),
    ((.status.message // "-") | gsub("[\r\n\t]+"; " ") | .[0:140])
  ] | @tsv
' <<<"$pods_json") || unknown "failed to parse pod JSON"

if [[ -z $pending ]]; then
  printf 'OK: no Pending pods\n'
  exit 0
fi

worst=0
count=0
while IFS=$'\t' read -r ns pod age_minutes reason message; do
  [[ -n $pod ]] || continue
  count=$((count + 1))
  if ((age_minutes >= crit_minutes)); then
    printf 'CRITICAL: %s/%s Pending for %s min (reason=%s) %s\n' "$ns" "$pod" "$age_minutes" "$reason" "$message"
    worst=2
  elif ((age_minutes >= warn_minutes)); then
    printf 'WARNING: %s/%s Pending for %s min (reason=%s) %s\n' "$ns" "$pod" "$age_minutes" "$reason" "$message"
    if ((worst < 1)); then worst=1; fi
  fi
done <<<"$pending"

if ((worst == 0)); then
  printf 'OK: %d Pending pod(s), all below the %d minute warning threshold\n' "$count" "$warn_minutes"
fi
exit "$worst"
