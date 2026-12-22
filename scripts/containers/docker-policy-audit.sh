#!/usr/bin/env bash
# Read-only audit of running Docker containers for restart-policy gaps and
# high-risk runtime settings: privileged mode, host networking, and host PID
# namespace. Swarm tasks are skipped for the restart-policy check because Swarm
# controls task rescheduling.
#
# Usage: docker-policy-audit.sh [-h]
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

require_cmd docker
require_cmd timeout

if ! ids=$(timeout "${CHECK_TIMEOUT:-10}" docker ps -q 2>/dev/null); then
  printf 'UNKNOWN: cannot talk to Docker daemon\n'
  exit 3
fi

worst=0
total=0
while IFS= read -r id; do
  [[ -n $id ]] || continue
  info=$(timeout "${CHECK_TIMEOUT:-10}" docker inspect \
    --format '{{.Name}}|{{.HostConfig.RestartPolicy.Name}}|{{.HostConfig.Privileged}}|{{.HostConfig.NetworkMode}}|{{.HostConfig.PidMode}}|{{index .Config.Labels "com.docker.swarm.task.id"}}' \
    "$id" 2>/dev/null) || { printf 'UNKNOWN: failed to inspect container %s\n' "$id"; exit 3; }
  IFS='|' read -r name restart_policy privileged network pid_mode swarm_task <<<"$info"
  name=${name#/}
  total=$((total + 1))

  if [[ $privileged == true ]]; then
    printf 'CRITICAL: container %s is running privileged\n' "$name"
    worst=2
  fi
  if [[ $network == host ]]; then
    printf 'WARNING: container %s uses host networking\n' "$name"
    if ((worst < 1)); then worst=1; fi
  fi
  if [[ -n $pid_mode ]]; then
    printf 'WARNING: container %s uses host PID namespace\n' "$name"
    if ((worst < 1)); then worst=1; fi
  fi
  if [[ -z $swarm_task ]]; then
    case $restart_policy in
      always|unless-stopped)
        ;;
      *)
        printf 'WARNING: container %s has restart policy %q\n' "$name" "${restart_policy:-no}"
        if ((worst < 1)); then worst=1; fi
        ;;
    esac
  fi
done <<<"$ids"

if ((worst == 0)); then
  printf 'OK: %d running container(s) passed policy audit\n' "$total"
fi
exit "$worst"
