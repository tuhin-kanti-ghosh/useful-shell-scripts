#!/usr/bin/env bash
# Check Deployments, StatefulSets, and DaemonSets for missing ready replicas.
# Workloads scaled to zero are skipped because that is usually intentional.
#
# Usage: k8s-workload-audit.sh [options]
#   -n, --namespace NAME    namespace (default: all namespaces)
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
while (($#)); do
  case $1 in
    -n|--namespace)
      (($# >= 2)) || unknown "missing value for $1"
      namespace=$2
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

require_cmd kubectl
require_cmd jq
require_cmd timeout

ns_args=(-A)
[[ -n $namespace ]] && ns_args=(-n "$namespace")

if ! workloads_json=$(timeout "${CHECK_TIMEOUT:-30}" kubectl get deployments,statefulsets,daemonsets "${ns_args[@]}" -o json 2>/dev/null); then
  printf 'UNKNOWN: kubectl get workloads failed\n'
  exit 3
fi

rows=$(jq -r '
  .items[] |
  .kind as $kind |
  .metadata.namespace as $ns |
  .metadata.name as $name |
  if $kind == "DaemonSet" then
    [ $kind, $ns, $name,
      ((.status.numberReady // 0) | tostring),
      ((.status.desiredNumberScheduled // 0) | tostring)
    ] | @tsv
  else
    [ $kind, $ns, $name,
      ((.status.readyReplicas // 0) | tostring),
      ((.spec.replicas // 1) | tostring)
    ] | @tsv
  end
' <<<"$workloads_json") || unknown "failed to parse workload JSON"

worst=0
checked=0
while IFS=$'\t' read -r kind ns name ready desired; do
  [[ -n $name ]] || continue
  ((desired == 0)) && continue
  checked=$((checked + 1))
  if ((ready == desired)); then
    continue
  fi
  if ((ready == 0)); then
    printf 'CRITICAL: %s %s/%s has 0/%d ready\n' "$kind" "$ns" "$name" "$desired"
    worst=2
  else
    printf 'WARNING: %s %s/%s has %d/%d ready\n' "$kind" "$ns" "$name" "$ready" "$desired"
    if ((worst < 1)); then worst=1; fi
  fi
done <<<"$rows"

if ((worst == 0)); then
  printf 'OK: %d active workload(s) fully ready\n' "$checked"
fi
exit "$worst"
