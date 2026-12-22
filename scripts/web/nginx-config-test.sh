#!/usr/bin/env bash
# Validate nginx configuration with `nginx -t` (optionally with -c FILE).
# Reports OK when `nginx -t` succeeds with no warnings, WARNING when it
# succeeds but emits [warn]/[alert] messages (for example conflicting server
# names), CRITICAL when the configuration test fails, and UNKNOWN when nginx
# or the specified config file is unavailable.
#
# Usage: nginx-config-test.sh [options]
#       --conf FILE    nginx config file to test (passed as -c FILE)
#   -h, --help         show this help
#
# Exit status: 0 OK, 1 WARNING (test passed with warnings), 2 CRITICAL
#              (configuration test failed), 3 UNKNOWN/usage error.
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

conf=''
while (($#)); do
  case $1 in
    --conf)
      (($# >= 2)) || unknown "missing value for $1"
      conf=$2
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

require_cmd awk
if [[ -n $conf && (! -f $conf || ! -r $conf) ]]; then
  unknown "nginx config not readable: $conf"
fi

nginx_bin=''
for candidate in /usr/sbin/nginx /usr/bin/nginx /usr/local/sbin/nginx /usr/local/bin/nginx; do
  if [[ -x $candidate ]]; then
    nginx_bin=$candidate
    break
  fi
done
if [[ -z $nginx_bin ]]; then
  nginx_bin=$(command -v nginx 2>/dev/null || true)
fi
[[ -n $nginx_bin ]] || unknown "nginx executable not found"

args=(-t)
[[ -n $conf ]] && args+=(-c "$conf")

set +e
output=$("$nginx_bin" "${args[@]}" 2>&1)
rc=$?
set -e
if [[ -n $output ]]; then
  printf '%s\n' "$output"
fi

if ((rc != 0)); then
  printf 'CRITICAL: nginx configuration test failed for %s (exit %d)\n' "${conf:-default config}" "$rc"
  exit 2
fi
if [[ $output =~ \[(warn|alert)\] ]]; then
  printf 'WARNING: nginx configuration test passed with warnings for %s\n' "${conf:-default config}"
  exit 1
fi
printf 'OK: nginx configuration test passed for %s\n' "${conf:-default config}"
