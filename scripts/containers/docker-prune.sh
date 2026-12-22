#!/usr/bin/env bash
# Reclaim disk space by pruning stopped containers, unused networks, builder
# cache, and dangling images older than a duration. The default is a dry run;
# --apply performs the prune. Unused volumes are only touched with --volumes.
#
# Usage: docker-prune.sh [options]
#       --until DURATION     minimum age, e.g. 24h or 30m (default: 72h)
#       --all-images         also remove unused tagged images, not just dangling
#       --volumes            also prune unused volumes (data loss risk)
#       --apply              execute the prune commands
#   -h, --help               show this help
#
# Exit status: 0 success, 1 failure, 2 usage or configuration error.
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
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

until_age=72h
all_images=false
volumes=false
apply=false

while (($#)); do
  case $1 in
    --until)
      (($# >= 2)) || die "missing value for $1"
      until_age=$2
      shift 2
      ;;
    --all-images)
      all_images=true
      shift
      ;;
    --volumes)
      volumes=true
      shift
      ;;
    --apply)
      apply=true
      shift
      ;;
    --dry-run)
      apply=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1"
      ;;
  esac
done

[[ $until_age =~ ^[0-9]+(s|m|h)$ ]] || die "--until must look like 30m, 24h, or 3600s"
require_cmd docker
require_cmd flock

lock_file="${TMPDIR:-/tmp}/docker-prune.lock"
exec 9>"$lock_file"
flock -n 9 || die "another docker prune is already running"

run() {
  printf '+'
  printf ' %q' "$@"
  printf '\n'
  if $apply; then
    "$@" || fail "command failed: $*"
  fi
}

log() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
}

log "current Docker disk usage"
docker system df || fail "docker system df failed"

log "$($apply && echo applying || echo 'dry run:') pruning items older than $until_age"
run docker container prune --force --filter "until=$until_age"
run docker network prune --force --filter "until=$until_age"
run docker builder prune --force --filter "until=$until_age"
image_args=(image prune --force --filter "until=$until_age")
if $all_images; then
  image_args+=(--all)
fi
run docker "${image_args[@]}"
if $volumes; then
  log "pruning unused volumes (--volumes was requested)"
  run docker volume prune --force
fi

if $apply; then
  log "disk usage after prune"
  docker system df || true
fi
