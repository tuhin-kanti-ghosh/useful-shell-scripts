#!/usr/bin/env bash
# Heuristic security audit of running system services. Flags services that
# still run as root (no User= or User=root, not DynamicUser) while missing at
# least three of five hardening directives: NoNewPrivileges, PrivateTmp,
# ProtectSystem (yes/full/strict), ProtectHome (yes/tmpfs/read-only), and
# DynamicUser. This is a prompt for review, not a compliance verdict.
#
# Usage: systemd-service-audit.sh [-h]
#
# Exit status: 0 no root services with 3+ gaps, 1 warnings found,
#              3 UNKNOWN/usage error or systemctl failed.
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

require_cmd systemctl
require_cmd awk

if ! raw=$(systemctl list-units --type=service --state=running --plain --no-legend --no-pager 2>/dev/null); then
  unknown "systemctl list-units failed (is systemd running?)"
fi
mapfile -t services < <(awk 'NF >= 1 && $1 ~ /\.service$/ { print $1 }' <<<"$raw")
if ((${#services[@]} == 0)); then
  printf 'OK: no running systemd services found\n'
  exit 0
fi

audited=0
flagged=0
unreadable=0
for unit in "${services[@]}"; do
  if ! props=$(systemctl show --property=User,NoNewPrivileges,PrivateTmp,ProtectSystem,ProtectHome,DynamicUser "$unit" 2>/dev/null); then
    unreadable=$((unreadable + 1))
    continue
  fi
  user=''; nnp=''; private_tmp=''; protect_system=''; protect_home=''; dynamic_user=''
  while IFS= read -r line; do
    case ${line%%=*} in
      User) user=${line#*=} ;;
      NoNewPrivileges) nnp=${line#*=} ;;
      PrivateTmp) private_tmp=${line#*=} ;;
      ProtectSystem) protect_system=${line#*=} ;;
      ProtectHome) protect_home=${line#*=} ;;
      DynamicUser) dynamic_user=${line#*=} ;;
    esac
  done <<<"$props"

  runs_root=true
  [[ $dynamic_user == yes ]] && runs_root=false
  [[ -n $user && $user != root && $user != 0 ]] && runs_root=false
  $runs_root || continue
  audited=$((audited + 1))

  missing=()
  [[ $nnp == yes ]] || missing+=("NoNewPrivileges=${nnp:-no}")
  [[ $private_tmp == yes ]] || missing+=("PrivateTmp=${private_tmp:-no}")
  case $protect_system in
    yes|full|strict) ;;
    *) missing+=("ProtectSystem=${protect_system:-no}") ;;
  esac
  case $protect_home in
    yes|tmpfs|read-only) ;;
    *) missing+=("ProtectHome=${protect_home:-no}") ;;
  esac
  [[ $dynamic_user == yes ]] || missing+=("DynamicUser=${dynamic_user:-no}")

  if ((${#missing[@]} >= 3)); then
    missing_str=''
    for item in "${missing[@]}"; do
      missing_str+="${missing_str:+, }$item"
    done
    printf 'WARNING: %s runs as root with %d hardening gap(s): %s\n' \
      "$unit" "${#missing[@]}" "$missing_str"
    flagged=$((flagged + 1))
  fi
done

if ((flagged > 0)); then
  printf 'WARNING: %d of %d root-running service(s) have 3 or more hardening gaps\n' "$flagged" "$audited"
  exit 1
fi
printf 'OK: %d root-running service(s) audited, none with 3 or more hardening gaps' "$audited"
((unreadable > 0)) && printf ' (%d unreadable)' "$unreadable"
printf '\n'
exit 0
