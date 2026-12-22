#!/usr/bin/env bash
# Check running Docker containers for unhealthy or restarting health probes.
# Optionally warn about running containers that define no HEALTHCHECK.
#
# Usage: docker-health-audit.sh [options]
#   --require-healthcheck   warn when a running container has no health check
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

require_healthcheck=false
while (($#)); do
  case $1 in
    --require-healthcheck)
      require_healthcheck=true
      shift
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

require_cmd docker
require_cmd timeout

if ! ids=$(timeout "${CHECK_TIMEOUT:-10}" docker ps -q 2>/dev/null); then
  printf 'CRITICAL: Docker daemon is not reachable\n'
  exit 2
fi

if [[ -z $ids ]]; then
  printf 'OK: no running containers\n'
  exit 0
fi

worst=0
total=0
while IFS= read -r id; do
  [[ -n $id ]] || continue
  info=$(timeout "${CHECK_TIMEOUT:-10}" docker inspect --format '{{.Name}}|{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id" 2>/dev/null) ||
    { printf 'UNKNOWN: failed to inspect container %s\n' "$id"; exit 3; }
  IFS='|' read -r name state health <<<"$info"
  name=${name#/}
  total=$((total + 1))
  case $health in
    healthy)
      ;;
    starting)
      printf 'WARNING: container %s health check is still starting\n' "$name"
      if ((worst < 1)); then worst=1; fi
      ;;
    unhealthy)
      printf 'CRITICAL: container %s is unhealthy\n' "$name"
      if ((worst < 2)); then worst=2; fi
      ;;
    none)
      if $require_healthcheck; then
        printf 'WARNING: container %s has no health check\n' "$name"
        if ((worst < 1)); then worst=1; fi
      fi
      ;;
    *)
      printf 'UNKNOWN: container %s reported health state %q\n' "$name" "$health"
      if ((worst < 2)); then worst=2; fi
      ;;
  esac
done <<<"$ids"

if ((worst == 0)); then
  printf 'OK: %d running container(s) healthy or without health checks\n' "$total"
fi
exit "$worst"
