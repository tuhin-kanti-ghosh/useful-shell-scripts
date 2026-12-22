#!/usr/bin/env bash
# Dry-run logrotate configuration validation using `logrotate -d`, which
# parses the configuration without rotating any files. Any line beginning with
# "error:" or a non-zero exit status fails the check.
#
# Usage: check-logrotate-config.sh [options]
#   -c, --config FILE   logrotate config file (default: /etc/logrotate.conf)
#   -h, --help          show this help
#
# Exit status: 0 valid, 1 errors found, 2 usage error, 3 tool missing.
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
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

config=/etc/logrotate.conf
while (($#)); do
  case $1 in
    -c|--config)
      (($# >= 2)) || die "missing value for $1"
      config=$2
      shift 2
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

[[ -f $config ]] || die "config file not found: $config"
require_cmd logrotate
require_cmd grep

set +e
output=$(logrotate -d -- "$config" 2>&1)
rc=$?
set -e

errors=$(grep -E '^error:' <<<"$output" || true)
if ((rc != 0)) || [[ -n $errors ]]; then
  if [[ -n $errors ]]; then
    printf '%s\n' "$errors" >&2
  else
    printf '%s\n' "$output" >&2
  fi
  printf 'FAIL: logrotate configuration has errors: %s\n' "$config" >&2
  exit 1
fi
printf 'OK: logrotate configuration parsed without errors: %s\n' "$config"
