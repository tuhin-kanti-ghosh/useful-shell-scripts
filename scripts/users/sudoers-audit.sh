#!/usr/bin/env bash
# Validate sudoers syntax with `visudo -c` and flag risky passwordless rules
# (NOPASSWD, Defaults !authenticate). When auditing the default /etc/sudoers,
# also checks /etc/sudoers.d files for unsafe permissions and ownership.
# Read-only; run as root for the default configuration. Use --file to check a
# staged file before installing it (ownership checks apply only to the system
# configuration).
#
# Usage: sudoers-audit.sh [options]
#       --file FILE   sudoers file to check (default: /etc/sudoers)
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

config=/etc/sudoers
custom=false
while (($#)); do
  case $1 in
    --file)
      (($# >= 2)) || unknown "missing value for $1"
      config=$2
      custom=true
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

[[ -f $config && -r $config ]] || unknown "sudoers file not readable: $config"
require_cmd visudo
require_cmd grep
require_cmd find
require_cmd stat
require_cmd awk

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

if ! visudo_out=$(visudo -cf "$config" 2>&1); then
  printf 'CRITICAL: sudoers syntax check failed for %s\n' "$config"
  printf '%s\n' "$visudo_out" | awk 'NF { print "  " $0 }'
  exit 2
fi

files=("$config")
if ! $custom && [[ -d /etc/sudoers.d ]]; then
  mapfile -d '' -t extra < <(find /etc/sudoers.d -maxdepth 1 -type f -print0 2>/dev/null)
  files+=("${extra[@]}")
fi

for file in "${files[@]}"; do
  [[ -r $file ]] || { warn "included sudoers file is not readable: $file"; continue; }
  if ! $custom; then
    IFS=' ' read -r mode owner < <(stat -c '%a %u' -- "$file" 2>/dev/null || echo '')
    if [[ -z ${mode:-} || -z ${owner:-} ]]; then
      warn "cannot stat $file"
    else
      if ((8#$mode & 8#022)); then
        crit "$file is writable by group or others (mode $mode)"
      fi
      if ((owner != 0)); then
        crit "$file is not owned by root (uid $owner)"
      fi
    fi
  fi

  while IFS= read -r numbered; do
    lineno=${numbered%%:*}
    line=${numbered#*:}
    clean=${line%%#*}
    [[ $clean =~ ^[[:space:]]*$ ]] && continue
    if [[ $clean =~ ^[[:space:]]*Defaults[[:space:]] && $clean == *'!authenticate'* ]]; then
      crit "$file:$lineno disables sudo authentication: $clean"
    fi
    if [[ $clean == *NOPASSWD* ]]; then
      if [[ $clean =~ NOPASSWD:[[:space:]]*ALL([[:space:]]|$) ]]; then
        crit "$file:$lineno passwordless ALL command: $clean"
      else
        warn "$file:$lineno uses NOPASSWD: $clean"
      fi
    fi
  done < <(grep -nEv '^[[:space:]]*(#|$)' -- "$file" || true)
done

if ! $custom && [[ -d /etc/sudoers.d ]]; then
  IFS=' ' read -r dir_mode dir_owner < <(stat -c '%a %u' -- /etc/sudoers.d 2>/dev/null || echo '')
  if [[ -z ${dir_mode:-} || -z ${dir_owner:-} ]]; then
    warn "cannot stat /etc/sudoers.d"
  else
    if ((8#$dir_mode & 8#022)); then
      crit "/etc/sudoers.d is writable by group or others (mode $dir_mode)"
    fi
    if ((dir_owner != 0)); then
      crit "/etc/sudoers.d is not owned by root (uid $dir_owner)"
    fi
  fi
fi

if ((crit_count > 0)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) in sudoers\n' "$crit_count" "$warn_count"
  exit 2
elif ((warn_count > 0)); then
  printf 'WARNING: %d warning finding(s) in sudoers\n' "$warn_count"
  exit 1
fi
printf 'OK: sudoers syntax valid, no NOPASSWD or !authenticate rules found\n'
