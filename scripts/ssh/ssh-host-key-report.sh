#!/usr/bin/env bash
# Inventory OpenSSH host keys in an sshd directory and check their hygiene.
# Prints type, size, fingerprint, and private-key permissions for each
# *.pub file, and flags obsolete DSA keys, undersized RSA keys, unsafe
# private-key permissions, missing private keys, and unexpected owners.
#
# Usage: ssh-host-key-report.sh [options]
#       --dir DIR     directory containing ssh_host_*_key[.pub]
#                     (default: /etc/ssh)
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
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || unknown "required command not found: $1"
}

dir=/etc/ssh
while (($#)); do
  case $1 in
    --dir)
      (($# >= 2)) || unknown "missing value for $1"
      dir=$2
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

[[ -d $dir ]] || unknown "host key directory not found: $dir"
require_cmd ssh-keygen
require_cmd find
require_cmd sort
require_cmd stat

mapfile -t pubs < <(find "$dir" -maxdepth 1 -type f -name 'ssh_host_*_key.pub' -print | sort)
if ((${#pubs[@]} == 0)); then
  printf 'WARNING: no ssh_host_*_key.pub files found in %s\n' "$dir"
  exit 1
fi

worst=0
warnings=0
criticals=0
found=0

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

printf '%-8s %-6s %-52s %-6s %s\n' TYPE BITS FINGERPRINT MODE STATUS

for pub in "${pubs[@]}"; do
  found=$((found + 1))
  priv=${pub%.pub}
  pub_type=$(awk '{print $1}' "$pub")
  if ! fp_out=$(ssh-keygen -lf "$pub" 2>/dev/null); then
    warn "$pub is not a valid public key"
    continue
  fi
  fp_out=${fp_out#"${fp_out%%[![:space:]]*}"}
  IFS=' ' read -r bits fp rest <<<"$fp_out"
  mode='missing'
  owner=''
  status='ok'
  if [[ -e $priv ]]; then
    if [[ -L $priv ]]; then
      warn "$priv is a symbolic link"
    fi
    if stat_out=$(stat -c '%a %u' -- "$priv" 2>/dev/null); then
      IFS=' ' read -r perm owner <<<"$stat_out"
      mode=$perm
      if (( (8#$perm & 8#022) != 0 || (8#$perm & 8#007) != 0 )); then
        crit "$priv has permissions $perm (private key must not be writable by group/others or accessible by others)"
        status='CRITICAL perms'
      elif (( (8#$perm & 8#040) != 0 )); then
        warn "$priv is group-readable (mode $perm); acceptable only for trusted ssh_keys group"
        status='WARN perms'
      fi
      if [[ $owner != 0 ]]; then
        warn "$priv is owned by uid $owner (expected root)"
        [[ $status == ok ]] && status='WARN owner'
      fi
    fi
  else
    warn "$pub has no matching private key $priv"
    status='no private key'
  fi

  case ${pub_type,,} in
    ssh-dss)
      crit "$pub uses obsolete DSA host key"
      status='CRITICAL type'
      ;;
    ssh-rsa)
      if [[ $bits =~ ^[0-9]+$ ]] && ((bits < 2048)); then
        crit "$pub is an RSA key with $bits bits (< 2048)"
        status='CRITICAL size'
      elif [[ $bits =~ ^[0-9]+$ ]] && ((bits < 3072)); then
        warn "$pub is an RSA key with $bits bits (prefer >= 3072)"
        [[ $status == ok ]] && status='WARN size'
      fi
      ;;
    ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|ssh-ed25519)
      ;;
    *)
      warn "$pub has unusual key type $pub_type"
      [[ $status == ok ]] && status='WARN type'
      ;;
  esac

  printf '%-8s %-6s %-52s %-6s %s\n' "$pub_type" "$bits" "$fp" "$mode" "$status"
done

if ((worst == 2)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) across %d host key pair(s) in %s\n' \
    "$criticals" "$warnings" "$found" "$dir"
  exit 2
elif ((worst == 1)); then
  printf 'WARNING: %d warning finding(s) across %d host key pair(s) in %s\n' \
    "$warnings" "$found" "$dir"
  exit 1
fi
printf 'OK: %d host key pair(s) in %s look healthy\n' "$found" "$dir"
