#!/usr/bin/env bash
# Monitoring check for local password and account expiry using /etc/shadow
# aging fields (no chage parsing). Only accounts with UID >= 1000 or root,
# an active password hash, and a login shell other than nologin/false are
# checked. --passwd/--shadow enable offline checks against alternate files.
#
# Usage: password-expiry-report.sh [options]
#       --warn-days N   warning window in days (default: 30)
#       --crit-days N   critical window in days (default: 7)
#       --passwd FILE   passwd file (default: /etc/passwd)
#       --shadow FILE   shadow file (default: /etc/shadow)
#   -h, --help          show this help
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

warn_days=30
crit_days=7
passwd_file=/etc/passwd
shadow_file=/etc/shadow
while (($#)); do
  case $1 in
    --warn-days)
      (($# >= 2)) || unknown "missing value for $1"
      warn_days=$2
      shift 2
      ;;
    --crit-days)
      (($# >= 2)) || unknown "missing value for $1"
      crit_days=$2
      shift 2
      ;;
    --passwd)
      (($# >= 2)) || unknown "missing value for $1"
      passwd_file=$2
      shift 2
      ;;
    --shadow)
      (($# >= 2)) || unknown "missing value for $1"
      shadow_file=$2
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

[[ $warn_days =~ ^[1-9][0-9]*$ && $crit_days =~ ^[1-9][0-9]*$ ]] || unknown "day thresholds must be positive integers"
((crit_days < warn_days)) || unknown "--crit-days must be less than --warn-days"
[[ -r $passwd_file ]] || unknown "passwd file not readable: $passwd_file"
[[ -r $shadow_file ]] || unknown "shadow file not readable: $shadow_file (run as root for /etc/shadow)"
require_cmd date
require_cmd awk

declare -A shell_of=() uid_of=()
while IFS=: read -r name _ uid _ _ _ shell; do
  [[ -z $name || $name == \#* ]] && continue
  shell_of[$name]=$shell
  uid_of[$name]=$uid
done <"$passwd_file"

today_day=$(($(date -u +%s) / 86400))
worst=0
audited=0
findings=0
warn_count=0
crit_count=0

format_day() {
  date -u -d "@$(($1 * 86400))" +%Y-%m-%d 2>/dev/null || printf 'day %s' "$1"
}

report_warn() {
  printf 'WARNING: %s\n' "$*"
  if ((worst < 1)); then worst=1; fi
  warn_count=$((warn_count + 1))
  findings=$((findings + 1))
}
report_crit() {
  printf 'CRITICAL: %s\n' "$*"
  worst=2
  crit_count=$((crit_count + 1))
  findings=$((findings + 1))
}

while IFS=: read -r name hash lastchg min max warn inactive expire _rest; do
  [[ -z $name || $name == \#* ]] && continue
  [[ -n ${uid_of[$name]:-} ]] || continue
  uid=${uid_of[$name]}
  [[ $uid =~ ^[0-9]+$ ]] || continue
  ((uid >= 1000)) || [[ $name == root ]] || continue

  shell=${shell_of[$name]}
  case $shell in
    */nologin|*/false|'') continue ;;
  esac

  # Locked or disabled password hashes cannot authenticate with a password.
  [[ -n $hash && $hash != '!'* && $hash != '*'* ]] || continue
  audited=$((audited + 1))

  if [[ $lastchg =~ ^[0-9]+$ ]]; then
    if ((lastchg == 0)); then
      report_crit "user $name must change password at next login (shadow last-change day is 0)"
    elif [[ $max =~ ^[0-9]+$ ]] && ((max > 0 && max < 99999)); then
      expiry_day=$((lastchg + max))
      days_left=$((expiry_day - today_day))
      expiry_date=$(format_day "$expiry_day")
      if ((days_left < 0)); then
        report_crit "user $name password expired $((-days_left)) day(s) ago on $expiry_date"
      elif ((days_left <= crit_days)); then
        report_crit "user $name password expires in $days_left day(s) on $expiry_date"
      elif ((days_left <= warn_days)); then
        report_warn "user $name password expires in $days_left day(s) on $expiry_date"
      fi
    fi
  fi

  if [[ $expire =~ ^[0-9]+$ ]] && ((expire > 0)); then
    acct_days=$((expire - today_day))
    acct_date=$(format_day "$expire")
    if ((acct_days < 0)); then
      report_crit "user $name account expired $((-acct_days)) day(s) ago on $acct_date"
    elif ((acct_days <= crit_days)); then
      report_crit "user $name account expires in $acct_days day(s) on $acct_date"
    elif ((acct_days <= warn_days)); then
      report_warn "user $name account expires in $acct_days day(s) on $acct_date"
    fi
  fi
done <"$shadow_file"

if ((audited == 0)); then
  printf 'OK: no active login accounts with a local password hash found\n'
  exit 0
fi
if ((findings == 0)); then
  printf 'OK: %d login account(s) audited; no password/account expiry within %d day(s)\n' "$audited" "$warn_days"
  exit 0
fi
if ((worst == 2)); then
  printf 'CRITICAL: %d finding(s) (%d critical, %d warning) across %d audited account(s)\n' \
    "$findings" "$crit_count" "$warn_count" "$audited"
else
  printf 'WARNING: %d finding(s) across %d audited account(s)\n' "$findings" "$audited"
fi
exit "$worst"
