#!/usr/bin/env bash
# Audit key password and account-default settings in /etc/login.defs:
# PASS_MAX_DAYS, PASS_MIN_DAYS, PASS_WARN_AGE, UMASK, and ENCRYPT_METHOD.
# Values here are defaults for new local accounts and tools like chage; they
# do not override per-user shadow entries. Use --file to audit a staged file.
#
# Usage: login-defs-audit.sh [options]
#       --file FILE   login.defs file to read (default: /etc/login.defs)
#   -h, --help        show this help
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

file=/etc/login.defs
while (($#)); do
  case $1 in
    --file)
      (($# >= 2)) || unknown "missing value for $1"
      file=$2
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

[[ -r $file ]] || unknown "cannot read login.defs file: $file"

declare -A defs=()
while IFS= read -r raw || [[ -n $raw ]]; do
  line=${raw%%#*}
  [[ $line =~ ^[[:space:]]*$ ]] && continue
  IFS=$' \t' read -r key value _ <<<"$line"
  [[ -n ${key:-} && -n ${value:-} ]] || continue
  defs[$key]=$value
done <"$file"

worst=0
warn_count=0
crit_count=0
ok() {
  printf 'OK: %s\n' "$*"
}
warn() {
  printf 'WARNING: %s\n' "$*"
  if ((worst < 1)); then worst=1; fi
  warn_count=$((warn_count + 1))
}
crit() {
  printf 'CRITICAL: %s\n' "$*"
  worst=2
  crit_count=$((crit_count + 1))
}

if [[ -z ${defs[PASS_MAX_DAYS]:-} ]]; then
  warn "PASS_MAX_DAYS is not set (password rotation policy is unclear)"
elif [[ ! ${defs[PASS_MAX_DAYS]} =~ ^[0-9]+$ ]]; then
  warn "PASS_MAX_DAYS has non-numeric value '${defs[PASS_MAX_DAYS]}'"
elif ((defs[PASS_MAX_DAYS] < 1)); then
  warn "PASS_MAX_DAYS=${defs[PASS_MAX_DAYS]} is not a useful positive maximum"
elif ((defs[PASS_MAX_DAYS] > 365)); then
  crit "PASS_MAX_DAYS=${defs[PASS_MAX_DAYS]} exceeds 365 days"
elif ((defs[PASS_MAX_DAYS] > 90)); then
  warn "PASS_MAX_DAYS=${defs[PASS_MAX_DAYS]} is above the 90-day baseline"
else
  ok "PASS_MAX_DAYS=${defs[PASS_MAX_DAYS]}"
fi

if [[ -z ${defs[PASS_MIN_DAYS]:-} ]]; then
  warn "PASS_MIN_DAYS is not set"
elif [[ ! ${defs[PASS_MIN_DAYS]} =~ ^[0-9]+$ ]]; then
  warn "PASS_MIN_DAYS has non-numeric value '${defs[PASS_MIN_DAYS]}'"
elif ((defs[PASS_MIN_DAYS] < 1)); then
  warn "PASS_MIN_DAYS=${defs[PASS_MIN_DAYS]} allows immediate password cycling"
else
  ok "PASS_MIN_DAYS=${defs[PASS_MIN_DAYS]}"
fi

if [[ -z ${defs[PASS_WARN_AGE]:-} ]]; then
  warn "PASS_WARN_AGE is not set"
elif [[ ! ${defs[PASS_WARN_AGE]} =~ ^[0-9]+$ ]]; then
  warn "PASS_WARN_AGE has non-numeric value '${defs[PASS_WARN_AGE]}'"
elif ((defs[PASS_WARN_AGE] < 7)); then
  warn "PASS_WARN_AGE=${defs[PASS_WARN_AGE]} gives users less than 7 days notice"
else
  ok "PASS_WARN_AGE=${defs[PASS_WARN_AGE]}"
fi

if [[ -z ${defs[UMASK]:-} ]]; then
  warn "UMASK is not set (fallback defaults vary by tool)"
elif [[ ! ${defs[UMASK]} =~ ^[0-7]{3,4}$ ]]; then
  warn "UMASK has unparsable value '${defs[UMASK]}'"
elif (( (8#${defs[UMASK]} & 8#022) != 8#022 )); then
  warn "UMASK=${defs[UMASK]} does not mask group/other write bits (022)"
else
  ok "UMASK=${defs[UMASK]}"
fi

if [[ -z ${defs[ENCRYPT_METHOD]:-} ]]; then
  warn "ENCRYPT_METHOD is not set; cannot confirm strong password hashing"
else
  method=${defs[ENCRYPT_METHOD]^^}
  case $method in
    YESCRYPT|SHA512|SHA256)
      ok "ENCRYPT_METHOD=$method"
      ;;
    DES|MD5)
      crit "ENCRYPT_METHOD=$method uses a deprecated password hash"
      ;;
    *)
      warn "ENCRYPT_METHOD=$method is not a recognised strong crypt method"
      ;;
  esac
fi

if ((worst == 0)); then
  printf 'OK: login.defs password policy settings look reasonable\n'
else
  printf 'SUMMARY: %d critical, %d warning setting(s) in %s\n' "$crit_count" "$warn_count" "$file"
fi
exit "$worst"
