#!/usr/bin/env bash
# Audit effective OpenSSH server configuration by parsing `sshd -T -f FILE`.
# Because `sshd -T` needs a readable host key, a throwaway Ed25519 key is
# generated in a private temporary directory for the lookup. Flags critical
# root login / empty passwords, and warns on password auth, X11 forwarding,
# weak legacy algorithms, slow login grace, and missing idle timeouts.
#
# Usage: sshd-config-audit.sh [options]
#       --file FILE    sshd_config path (default: /etc/ssh/sshd_config)
#   -h, --help         show this help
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

config=/etc/ssh/sshd_config
while (($#)); do
  case $1 in
    --file)
      (($# >= 2)) || unknown "missing value for $1"
      config=$2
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

[[ -f $config ]] || unknown "sshd config not found: $config"
[[ -r $config ]] || unknown "sshd config is not readable: $config"

sshd_bin=''
for candidate in /usr/sbin/sshd /usr/bin/sshd /sbin/sshd; do
  if [[ -x $candidate ]]; then
    sshd_bin=$candidate
    break
  fi
done
if [[ -z $sshd_bin ]]; then
  sshd_bin=$(command -v sshd 2>/dev/null || true)
fi
[[ -n $sshd_bin ]] || unknown "sshd not found"
require_cmd ssh-keygen
require_cmd mktemp
require_cmd awk

work=$(mktemp -d "${TMPDIR:-/tmp}/sshd-audit.XXXXXX") || unknown "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"
ssh-keygen -q -t ed25519 -N '' -f "$work/hostkey" </dev/null >/dev/null 2>&1 ||
  unknown "could not generate temporary host key"

set +e
effective=$("$sshd_bin" -T -f "$config" -h "$work/hostkey" 2>"$work/stderr")
rc=$?
set -e
if ((rc != 0)); then
  detail=$(awk 'NF { line=$0 } END { print line }' "$work/stderr")
  printf 'CRITICAL: sshd rejected config %s: %s\n' "$config" "${detail:-exit $rc}"
  exit 2
fi

declare -A cfg=()
while IFS=' ' read -r key value; do
  [[ -n $key ]] || continue
  cfg["${key,,}"]=$value
done <<<"$effective"

get() {
  printf '%s' "${cfg[$1]:-}"
}

worst=0
warnings=0
criticals=0
warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
  if ((worst < 1)); then worst=1; fi
}
crit() {
  printf 'CRITICAL: %s\n' "$*"
  criticals=$((criticals + 1))
  worst=2
}

root_login=$(get permitrootlogin)
case ${root_login,,} in
  yes) crit "PermitRootLogin is yes (root can log in with any allowed method)" ;;
  prohibit-password|without-password|no|forced-commands-only) ;;
  '') warn "could not determine PermitRootLogin from effective config" ;;
  *) warn "PermitRootLogin has unexpected value: $root_login" ;;
esac

if [[ $(get passwordauthentication) == yes ]]; then
  warn "PasswordAuthentication is yes (prefer public-key authentication)"
fi
if [[ $(get permitemptypasswords) == yes ]]; then
  crit "PermitEmptyPasswords is yes (accounts without passwords can log in)"
fi
if [[ $(get x11forwarding) == yes ]]; then
  warn "X11Forwarding is yes (consider disabling if X11 is not needed)"
fi
if [[ $(get permituserenvironment) == yes ]]; then
  warn "PermitUserEnvironment is yes (users may set arbitrary environment variables)"
fi
if [[ $(get strictmodes) == no ]]; then
  warn "StrictModes is no (sshd will not reject insecure key/home permissions)"
fi
if [[ $(get kbdinteractiveauthentication) == yes ]]; then
  warn "KbdInteractiveAuthentication is yes (PAM may still allow password prompts)"
fi

max_auth=$(get maxauthtries)
if [[ $max_auth =~ ^[0-9]+$ ]]; then
  ((max_auth > 4)) && warn "MaxAuthTries is $max_auth (recommended <= 4)"
else
  warn "could not parse MaxAuthTries: ${max_auth:-missing}"
fi

to_seconds() {
  local value=$1
  if [[ $value =~ ^([0-9]+)([smhd]?)$ ]]; then
    case ${BASH_REMATCH[2]} in
      '') printf '%s' "${BASH_REMATCH[1]}" ;;
      s) printf '%s' "${BASH_REMATCH[1]}" ;;
      m) printf '%s' $((BASH_REMATCH[1] * 60)) ;;
      h) printf '%s' $((BASH_REMATCH[1] * 3600)) ;;
      d) printf '%s' $((BASH_REMATCH[1] * 86400)) ;;
    esac
  else
    printf ''
  fi
}

grace=$(get logingracetime)
grace_s=$(to_seconds "$grace")
if [[ -z $grace_s ]]; then
  warn "could not parse LoginGraceTime: ${grace:-missing}"
elif ((grace_s == 0 || grace_s > 60)); then
  warn "LoginGraceTime is ${grace} (recommended 60 seconds or less)"
fi

alive=$(get clientaliveinterval)
alive_s=$(to_seconds "$alive")
if [[ -z $alive_s ]]; then
  warn "could not parse ClientAliveInterval: ${alive:-missing}"
elif ((alive_s == 0)); then
  warn "ClientAliveInterval is 0 (no idle session timeout)"
fi
alive_count=$(get clientalivecountmax)
if [[ $alive_count =~ ^[0-9]+$ ]] && ((alive_s > 0 && alive_count > 3)); then
  warn "ClientAliveCountMax is $alive_count (with interval ${alive_s}s, idle sessions persist a long time)"
fi

weak_algo_check() {
  local opt=$1 value=$2 pattern=$3
  [[ -n $value ]] || return 0
  local lower=${value,,}
  if [[ $lower =~ $pattern ]]; then
    warn "$opt includes legacy/weak algorithm(s): $value"
  fi
}
weak_algo_check Ciphers "$(get ciphers)" '(^|,)(3des-cbc|arcfour|arcfour128|arcfour256|aes(128|192|256)-cbc|blowfish-cbc|cast128-cbc)(,|$)'
weak_algo_check MACs "$(get macs)" '(^|,)(hmac-md5|hmac-md5-96|hmac-sha1-96)(,|$)'
weak_algo_check KexAlgorithms "$(get kexalgorithms)" '(^|,)(diffie-hellman-group1-sha1|diffie-hellman-group14-sha1)(,|$)'
weak_algo_check HostKeyAlgorithms "$(get hostkeyalgorithms)" '(^|,)(ssh-dss|ssh-rsa)(,|$)'
weak_algo_check PubkeyAcceptedAlgorithms "$(get pubkeyacceptedalgorithms)" '(^|,)(ssh-dss)(,|$)'

if ((worst == 2)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) in effective config for %s\n' "$criticals" "$warnings" "$config"
  exit 2
elif ((worst == 1)); then
  printf 'WARNING: %d warning finding(s) in effective config for %s\n' "$warnings" "$config"
  exit 1
fi
printf 'OK: effective config for %s has no findings (root=%s passwordauth=%s kbdinteractive=%s)\n' \
  "$config" "${root_login:-unknown}" "$(get passwordauthentication)" "$(get kbdinteractiveauthentication)"
