#!/usr/bin/env bash
# Read-only audit of SSH authorized_keys files. Checks file and ~/.ssh
# permissions, malformed or obsolete ssh-dss entries, duplicate key material,
# and summarizes each key with its fingerprint and restrictions such as
# from=, command=, and restrict. By default scans home directories from
# getent passwd; use --file for specific files (repeatable) or fixtures.
#
# Usage: authorized-keys-audit.sh [options]
#       --file FILE    audit FILE (repeatable; replaces passwd scan)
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

files=()
while (($#)); do
  case $1 in
    --file)
      (($# >= 2)) || unknown "missing value for $1"
      files+=("$2")
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      unknown "unknown option or argument: $1"
      ;;
  esac
done

require_cmd ssh-keygen
require_cmd awk
require_cmd stat
require_cmd sort

if ((${#files[@]} == 0)); then
  while IFS=: read -r _ _ _ _ _ home _; do
    [[ -n $home && -d $home ]] || continue
    candidate="$home/.ssh/authorized_keys"
    if [[ -e $candidate ]]; then
      files+=("$candidate")
    fi
  done < <(getent passwd 2>/dev/null || cat /etc/passwd)
fi

if ((${#files[@]} == 0)); then
  printf 'OK: no authorized_keys files found for local users\n'
  exit 0
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/authkeys-audit.XXXXXX") || unknown "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"
: >"$work/seen-keys"
key_id=0

worst=0
warnings=0
criticals=0
keys_total=0
files_audited=0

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

for file in "${files[@]}"; do
  if [[ ! -e $file ]]; then
    warn "$file does not exist"
    continue
  fi
  if [[ -L $file ]]; then
    warn "$file is a symbolic link ($(readlink -- "$file" 2>/dev/null || printf 'target unknown'))"
  fi
  if [[ ! -f $file ]]; then
    warn "$file is not a regular file"
    continue
  fi
  if [[ ! -r $file ]]; then
    warn "$file is not readable (run as root for full coverage)"
    continue
  fi
  files_audited=$((files_audited + 1))

  if stat_out=$(stat -c '%a %u %g' -- "$file" 2>/dev/null); then
    IFS=' ' read -r mode uid gid <<<"$stat_out"
    if (( (8#$mode & 8#022) != 0 )); then
      crit "$file is writable by group or others (mode $mode)"
    elif (( (8#$mode & 8#044) != 0 )); then
      warn "$file is readable by group or others (mode $mode; OpenSSH strict modes may reject it)"
    fi
  else
    warn "cannot stat $file"
  fi

  parent=${file%/*}
  if [[ -d $parent ]] && pstat=$(stat -c '%a %u' -- "$parent" 2>/dev/null); then
    IFS=' ' read -r pmode puid <<<"$pstat"
    if (( (8#$pmode & 8#022) != 0 )); then
      crit "$parent is writable by group or others (mode $pmode)"
    elif (( (8#$pmode & 8#044) != 0 )); then
      warn "$parent is accessible by group or others (mode $pmode)"
    fi
  fi

  printf 'FILE %s\n' "$file"
  line_no=0
  key_count=0
  while IFS= read -r raw || [[ -n $raw ]]; do
    line_no=$((line_no + 1))
    raw=${raw%$'\r'}
    [[ $raw =~ ^[[:space:]]*(#|$) ]] && continue
    line=$raw
    line=${line#"${line%%[![:space:]]*}"}
    if [[ ! $line =~ ^(.*[[:space:]])?((ssh-[A-Za-z0-9@.-]+|ecdsa-sha2-[A-Za-z0-9@.-]+|sk-[A-Za-z0-9@.-]+)[[:space:]]+[A-Za-z0-9+/=]+)([[:space:]]+.*)?$ ]]; then
      warn "$file:$line_no malformed authorized_keys line (no recognizable key type)"
      continue
    fi
    prefix=${BASH_REMATCH[1]:-}
    keypart=${BASH_REMATCH[2]}
    rest=${BASH_REMATCH[4]:-}
    key_type=${keypart%%[[:space:]]*}
    key_data=${keypart#*[[:space:]]}
    prefix=${prefix%"${prefix##*[![:space:]]}"}
    comment=${rest#"${rest%%[![:space:]]*}"}

    key_id=$((key_id + 1))
    key_count=$((key_count + 1))
    keys_total=$((keys_total + 1))
    printf '%s %s\n' "$key_type" "$key_data" >"$work/key.pub"
    fp_line=$(ssh-keygen -lf "$work/key.pub" 2>/dev/null || true)
    fp=${fp_line##* }
    fp_line_clean=${fp_line#"${fp_line%%[![:space:]]*}"}
    bits=${fp_line_clean%% *}
    fp_field=$(printf '%s' "$fp_line_clean" | awk '{print $2}')

    options=${prefix% }
    if [[ -z $options ]]; then
      restrictions='none'
    else
      restrictions=$options
    fi

    if [[ ${key_type,,} == ssh-dss ]]; then
      crit "$file:$line_no uses obsolete ssh-dss key (fingerprint ${fp_field:-unknown})"
    fi

    if grep -Fqx -- "$key_type $key_data" "$work/seen-keys" 2>/dev/null; then
      warn "$file:$line_no duplicates an earlier key (${fp_field:-unknown})"
    else
      printf '%s %s\n' "$key_type" "$key_data" >>"$work/seen-keys"
    fi

    printf '  key %d line %d: %s %s bits fingerprint=%s comment=%s restrictions=%s\n' \
      "$key_id" "$line_no" "$key_type" "${bits:-?}" "${fp_field:-unknown}" \
      "${comment:--}" "$restrictions"
  done <"$file"
  printf '  %d key(s) in %s\n' "$key_count" "$file"
done

if ((files_audited == 0)); then
  printf 'WARNING: no authorized_keys files could be audited\n'
  exit 1
fi

if ((worst == 2)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) across %d file(s), %d key(s)\n' \
    "$criticals" "$warnings" "$files_audited" "$keys_total"
  exit 2
elif ((worst == 1)); then
  printf 'WARNING: %d warning finding(s) across %d file(s), %d key(s)\n' \
    "$warnings" "$files_audited" "$keys_total"
  exit 1
fi
printf 'OK: audited %d file(s) with %d key(s); permissions and key entries look clean\n' \
  "$files_audited" "$keys_total"
