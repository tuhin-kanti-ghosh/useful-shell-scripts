#!/usr/bin/env bash
# Audit kernel security sysctl values against a conservative baseline.
# Reads live values via sysctl, or a sysctl-style `key = value` snapshot with
# --file (for offline/mounted-root audits and tests). Non-compliant or
# unreadable keys are warnings. Routing-related keys (ip_forward) are not
# checked because routers and container hosts intentionally enable them.
#
# Usage: sysctl-audit.sh [options]
#       --file FILE    read key = value pairs from FILE instead of live sysctl
#       --verbose      print passing keys as well as findings
#   -h, --help         show this help
#
# Exit status: 0 OK, 1 WARNING, 3 UNKNOWN/usage error.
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

snapshot=''
verbose=false
while (($#)); do
  case $1 in
    --file)
      (($# >= 2)) || unknown "missing value for $1"
      snapshot=$2
      shift 2
      ;;
    --verbose)
      verbose=true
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

require_cmd awk
[[ -z $snapshot || (-f $snapshot && -r $snapshot) ]] || unknown "sysctl snapshot not readable: $snapshot"
if [[ -z $snapshot ]]; then
  require_cmd sysctl
fi

declare -A values=()
if [[ -n $snapshot ]]; then
  while IFS= read -r raw || [[ -n $raw ]]; do
    raw=${raw%$'\r'}
    [[ $raw =~ ^[[:space:]]*(#|$) ]] && continue
    if [[ $raw =~ ^[[:space:]]*([^[:space:]=]+)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
      key=${BASH_REMATCH[1]}
      value=${BASH_REMATCH[2]}
      value=${value%%#*}
      value=${value%"${value##*[![:space:]]}"}
      values["$key"]=$value
    fi
  done <"$snapshot"
fi

exact_keys=(
  kernel.randomize_va_space=2
  net.ipv4.conf.all.rp_filter=1
  net.ipv4.conf.default.rp_filter=1
  net.ipv4.conf.all.accept_redirects=0
  net.ipv4.conf.default.accept_redirects=0
  net.ipv4.conf.all.accept_source_route=0
  net.ipv4.conf.default.accept_source_route=0
  net.ipv4.conf.all.send_redirects=0
  net.ipv4.conf.default.send_redirects=0
  net.ipv4.icmp_echo_ignore_broadcasts=1
  net.ipv4.tcp_syncookies=1
  net.ipv6.conf.all.accept_redirects=0
  net.ipv6.conf.default.accept_redirects=0
  net.ipv6.conf.all.accept_source_route=0
  net.ipv6.conf.default.accept_source_route=0
  kernel.dmesg_restrict=1
  fs.protected_hardlinks=1
  fs.protected_symlinks=1
  vm.mmap_min_addr=65536
)
min_keys=(
  kernel.kptr_restrict=1
  kernel.yama.ptrace_scope=1
  kernel.unprivileged_bpf_disabled=1
  kernel.perf_event_paranoid=2
)

checks=0
passed=0
warnings=0
warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
}

get_value() {
  local key=$1
  if [[ -n $snapshot ]]; then
    printf '%s' "${values[$key]:-}"
  else
    sysctl -n "$key" 2>/dev/null || true
  fi
}

check_key() {
  local key=$1 expected=$2 mode=$3 value actual
  checks=$((checks + 1))
  value=$(get_value "$key")
  value=${value//$'\n'/ }
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  if [[ -z $value ]]; then
    warn "$key is missing/unreadable (expected $expected)"
    return
  fi
  if [[ $mode == exact ]]; then
    if [[ $value == "$expected" ]]; then
      passed=$((passed + 1))
      if $verbose; then printf 'OK: %s = %s\n' "$key" "$value"; fi
    else
      warn "$key = $value (expected $expected)"
    fi
  else
    if [[ ! $value =~ ^-?[0-9]+$ ]]; then
      warn "$key = $value (expected integer >= $expected)"
    elif ((value >= expected)); then
      passed=$((passed + 1))
      if $verbose; then printf 'OK: %s = %s (>= %s)\n' "$key" "$value" "$expected"; fi
    else
      warn "$key = $value (expected >= $expected)"
    fi
  fi
}

printf 'auditing sysctl baseline (%s)\n' "${snapshot:-live kernel}"
for entry in "${exact_keys[@]}"; do
  key=${entry%%=*}
  expected=${entry#*=}
  check_key "$key" "$expected" exact
done
for entry in "${min_keys[@]}"; do
  key=${entry%%=*}
  expected=${entry#*=}
  check_key "$key" "$expected" min
done

if ((warnings == 0)); then
  printf 'OK: all %d sysctl checks passed\n' "$checks"
  exit 0
fi
printf 'WARNING: %d of %d sysctl checks failed (%d passed)\n' "$warnings" "$checks" "$passed"
exit 1
