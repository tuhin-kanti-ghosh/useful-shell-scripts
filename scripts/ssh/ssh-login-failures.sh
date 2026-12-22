#!/usr/bin/env bash
# Summarize failed SSH authentication attempts from auth logs or the systemd
# journal. Extracts failed SSH password/publickey/keyboard-interactive attempts
# per source IP and username (PAM "authentication failure" duplicates are
# ignored). Returns a monitoring status based on --warn and --crit counts.
#
# Usage: ssh-login-failures.sh [options]
#       --file FILE       read FILE instead of auto-detecting journal/log
#       --since TIME      journalctl --since value when auto-detecting
#                         (default: -24h; ignored with --file)
#       --warn N          WARNING when failed attempts >= N (default: 20)
#       --crit N          CRITICAL when failed attempts >= N (default: 100)
#   -h, --help            show this help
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

file=''
since='-24h'
warn_at=20
crit_at=100
while (($#)); do
  case $1 in
    --file)
      (($# >= 2)) || unknown "missing value for $1"
      file=$2
      shift 2
      ;;
    --since)
      (($# >= 2)) || unknown "missing value for $1"
      since=$2
      shift 2
      ;;
    --warn)
      (($# >= 2)) || unknown "missing value for $1"
      warn_at=$2
      shift 2
      ;;
    --crit)
      (($# >= 2)) || unknown "missing value for $1"
      crit_at=$2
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

[[ $warn_at =~ ^[0-9]+$ ]] || unknown "--warn must be a non-negative integer"
[[ $crit_at =~ ^[0-9]+$ ]] || unknown "--crit must be a non-negative integer"
((crit_at >= warn_at)) || unknown "--crit must be >= --warn"
require_cmd awk
require_cmd sort

work=$(mktemp -d "${TMPDIR:-/tmp}/ssh-fails.XXXXXX") || unknown "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"

source_desc=''
if [[ -n $file ]]; then
  if [[ ! -f $file || ! -r $file ]]; then
    unknown "auth log file not readable: $file"
  fi
  cp -- "$file" "$work/log" 2>/dev/null || unknown "cannot read auth log: $file"
  source_desc=$file
elif [[ -r /var/log/auth.log ]]; then
  cp /var/log/auth.log "$work/log" 2>/dev/null || unknown "cannot copy /var/log/auth.log"
  source_desc=/var/log/auth.log
elif [[ -r /var/log/secure ]]; then
  cp /var/log/secure "$work/log" 2>/dev/null || unknown "cannot copy /var/log/secure"
  source_desc=/var/log/secure
elif command -v journalctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
  set +e
  journalctl --no-pager -o short-iso --since "$since" _COMM=sshd >"$work/log" 2>"$work/journal.err"
  rc=$?
  set -e
  if ((rc != 0)); then
    detail=$(awk 'NF { line=$0 } END { print line }' "$work/journal.err")
    unknown "journalctl failed: ${detail:-exit $rc}"
  fi
  source_desc="journalctl _COMM=sshd since $since"
else
  unknown "no readable SSH auth log (tried /var/log/auth.log, /var/log/secure, journalctl)"
fi

: >"$work/events"
awk '
BEGIN {
  # Force mawk to type these as arrays even when the log has no matches.
  failures[""] = 0; delete failures[""]
  users[""] = 0; delete users[""]
}
function emit(ip, user, invalid) {
  if (ip != "") {
    total++
    if (!(ip in failures)) ip_uniq++
    failures[ip]++
    if (user != "" && user != "-") {
      if (!(user in users)) user_uniq++
      users[user]++
    }
  }
}
{
  line = $0
  if (match(line, /Failed (password|publickey|keyboard-interactive|none|gssapi-with-mic) for /)) {
    rest = substr(line, RSTART + RLENGTH)
    invalid = 0
    if (rest ~ /^invalid user /) {
      invalid = 1
      rest = substr(rest, 14)
    }
    user = rest
    sub(/[[:space:]].*$/, "", user)
    if (match(line, / from [^[:space:]]+/)) {
      ip = substr(line, RSTART + 6, RLENGTH - 6)
      sub(/[[:space:]]+$/, "", ip)
      emit(ip, user, invalid)
      if (invalid) invalid_count++
    }
  }
}
END {
  printf "TOTAL\t%d\n", total + 0
  printf "INVALID\t%d\n", invalid_count + 0
  printf "IPS\t%d\n", ip_uniq + 0
  printf "USERS\t%d\n", user_uniq + 0
  for (ip in failures) printf "IP\t%d\t%s\n", failures[ip], ip
  for (user in users) printf "USER\t%d\t%s\n", users[user], user
}
' "$work/log" >"$work/summary"

total=$(awk -F'\t' '$1 == "TOTAL" { print $2 }' "$work/summary")
invalid=$(awk -F'\t' '$1 == "INVALID" { print $2 }' "$work/summary")
ip_count=$(awk -F'\t' '$1 == "IPS" { print $2 }' "$work/summary")
user_count=$(awk -F'\t' '$1 == "USERS" { print $2 }' "$work/summary")
total=${total:-0}

printf 'source: %s\n' "$source_desc"
printf 'failed SSH authentications: %d (invalid-user attempts: %d, unique source IPs: %d, unique usernames: %d)\n' \
  "$total" "${invalid:-0}" "${ip_count:-0}" "${user_count:-0}"

top_ips=$(awk -F'\t' '$1 == "IP" { printf "%d\t%s\n", $2, $3 }' "$work/summary" | sort -t $'\t' -k1,1nr -k2,2 | head -10)
if [[ -n $top_ips ]]; then
  printf 'top source IPs:\n'
  while IFS=$'\t' read -r count ip; do
    [[ -n $ip ]] && printf '  %6d  %s\n' "$count" "$ip"
  done <<<"$top_ips"
fi
top_users=$(awk -F'\t' '$1 == "USER" { printf "%d\t%s\n", $2, $3 }' "$work/summary" | sort -t $'\t' -k1,1nr -k2,2 | head -10)
if [[ -n $top_users ]]; then
  printf 'top target usernames:\n'
  while IFS=$'\t' read -r count user; do
    [[ -n $user ]] && printf '  %6d  %s\n' "$count" "$user"
  done <<<"$top_users"
fi

if ((total >= crit_at)); then
  printf 'CRITICAL: %d failed SSH authentications (crit threshold %d)\n' "$total" "$crit_at"
  exit 2
elif ((total >= warn_at)); then
  printf 'WARNING: %d failed SSH authentications (warn threshold %d)\n' "$total" "$warn_at"
  exit 1
fi
printf 'OK: %d failed SSH authentications (warn threshold %d)\n' "$total" "$warn_at"
