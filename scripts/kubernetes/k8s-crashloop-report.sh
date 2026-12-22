#!/usr/bin/env bash
# Report Kubernetes pods with failed phases, waiting container errors
# (CrashLoopBackOff, image pull errors, bad config), or high restart counts.
#
# Usage: k8s-crashloop-report.sh [options]
#   -n, --namespace NAME    namespace (default: all namespaces)
#       --restarts COUNT    warn when restartCount reaches COUNT (default: 5)
#   -h, --help              show this help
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
restarts=5
while (($#)); do
  case $1 in
    -n|--namespace)
      (($# >= 2)) || unknown "missing value for $1"
      namespace=$2
      shift 2
      ;;
    --restarts)
      (($# >= 2)) || unknown "missing value for $1"
      restarts=$2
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

[[ $restarts =~ ^[0-9]+$ ]] || unknown "--restarts must be a non-negative integer"
require_cmd kubectl
require_cmd jq
require_cmd timeout

ns_args=(-A)
[[ -n $namespace ]] && ns_args=(-n "$namespace")

if ! pods_json=$(timeout "${CHECK_TIMEOUT:-30}" kubectl get pods "${ns_args[@]}" -o json 2>/dev/null); then
  printf 'UNKNOWN: kubectl get pods failed\n'
  exit 3
fi

# jq emits tab-separated: severity, namespace, pod, container, reason
problem_lines=$(jq -r '
  .items[] |
  .metadata as $meta |
  .status as $status |
  if $status.phase == "Failed" then
    ["CRITICAL", $meta.namespace, $meta.name, "-", "phase=Failed"] | @tsv
  else
    (
      ((($status.initContainerStatuses // []) | map(. + {kind: "init"})) +
       (($status.containerStatuses // []) | map(. + {kind: "app"})))[] |
      (.state.waiting.reason // "") as $reason |
      select([
        "CrashLoopBackOff", "ImagePullBackOff", "ErrImagePull",
        "CreateContainerConfigError", "InvalidImageName"
      ] | index($reason)) |
      ["CRITICAL", $meta.namespace, $meta.name, "\(.kind):\(.name)", $reason] | @tsv
    )
  end
' <<<"$pods_json") || unknown "failed to parse pod JSON"

warning_lines=$(jq -r --argjson threshold "$restarts" '
  .items[] |
  .metadata as $meta |
  .status as $status |
  (
    (($status.initContainerStatuses // []) | map(. + {kind: "init"})) +
    (($status.containerStatuses // []) | map(. + {kind: "app"}))
  )[] |
  select((.state.waiting.reason // "") == "" and .restartCount >= $threshold) |
  ["WARNING", $meta.namespace, $meta.name, "\(.kind):\(.name)", "restarts=\(.restartCount)"] | @tsv
' <<<"$pods_json") || unknown "failed to parse pod JSON"

worst=0
if [[ -n $problem_lines ]]; then
  while IFS=$'\t' read -r severity ns pod container reason; do
    printf '%s: %s/%s container=%s reason=%s\n' "$severity" "$ns" "$pod" "$container" "$reason"
  done <<<"$problem_lines"
  worst=2
fi
if [[ -n $warning_lines ]]; then
  while IFS=$'\t' read -r severity ns pod container reason; do
    printf '%s: %s/%s container=%s %s\n' "$severity" "$ns" "$pod" "$container" "$reason"
  done <<<"$warning_lines"
  if ((worst < 1)); then worst=1; fi
fi

if ((worst == 0)); then
  printf 'OK: no crash-looping, failed, or high-restart pods\n'
fi
exit "$worst"
