#!/usr/bin/env bash
# Read-only audit of local accounts in /etc/passwd and /etc/shadow. Reports:
#   - accounts other than root with UID 0 (superuser-equivalent),
#   - accounts with empty password hashes (needs root to read /etc/shadow),
#   - non-root system accounts (UID < 1000) with an interactive login shell.
# Run as root for the complete check; without shadow access it warns and skips
# empty-password checks. NSS/LDAP accounts are outside this local-file audit.
#
# Usage: local-user-audit.sh [-h]
#
# Exit status: 0 clean, 1 WARNING, 2 CRITICAL, 3 UNKNOWN/usage error.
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

[[ -r /etc/passwd ]] || unknown "/etc/passwd is not readable"

worst=0
crit_count=0
warn_count=0
crit() {
  printf 'CRITICAL: %s\n' "$*"
  worst=2
  crit_count=$((crit_count + 1))
}
warn() {
  printf 'WARNING: %s\n' "$*"
  if ((worst < 1)); then worst=1; fi
  warn_count=$((warn_count + 1))
}

is_interactive_shell() {
  case $1 in
    */bash|*/sh|*/zsh|*/dash|*/ksh|*/fish|*/csh|*/tcsh) return 0 ;;
    *) return 1 ;;
  esac
}

has_root=false
while IFS=: read -r name _ uid _ _ _ shell; do
  [[ -z $name || $name == \#* ]] && continue
  [[ $uid =~ ^[0-9]+$ ]] || { warn "account '$name' has non-numeric UID '$uid'"; continue; }
  if ((uid == 0)); then
    if [[ $name == root ]]; then
      has_root=true
    else
      crit "account '$name' has UID 0 (superuser-equivalent, shell $shell)"
    fi
  elif ((uid < 1000)) && is_interactive_shell "$shell"; then
    warn "system account '$name' (UID $uid) has interactive shell $shell"
  fi
done </etc/passwd

if ! $has_root; then
  crit "no 'root' account (UID 0) found in /etc/passwd"
fi

# Empty password fields in shadow are a critical finding. Locked hashes begin
# with '!' or '*' and are intentionally unusable.
if [[ -r /etc/shadow ]]; then
  shadow_users=0
  while IFS=: read -r name hash _rest; do
    [[ -z $name || $name == \#* ]] && continue
    shadow_users=$((shadow_users + 1))
    if [[ -z $hash ]]; then
      crit "account '$name' has an empty password hash in /etc/shadow"
    fi
  done </etc/shadow
  ((shadow_users > 0)) || warn "/etc/shadow contains no entries"
else
  warn "cannot read /etc/shadow; empty-password check skipped (run as root)"
fi

if ((crit_count == 0 && warn_count == 0)); then
  printf 'OK: local accounts passed UID, shell, and password checks\n'
else
  printf 'SUMMARY: %d critical, %d warning finding(s)\n' "$crit_count" "$warn_count"
fi
exit "$worst"
