#!/usr/bin/env bash
# Read-only audit of system and spool cron files for unsafe permissions and
# suspicious commands. Checks /etc/crontab, /etc/cron.d/* (cron ignores names
# containing dots), and user crontabs under /var/spool/cron/crontabs and
# /var/spool/cron. Flags group/other-writable files, non-root-owned system
# cron files, globally readable spool crontabs, malformed lines, commands
# executed from world-writable temp directories, /dev/tcp usage, and
# curl/wget/base64 output piped directly to a shell. Heuristic only; run as
# root for full coverage.
#
# Usage: cron-file-audit.sh [options]
#       --root DIR    inspect cron files under DIR (default: /, for mounted images)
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

root_arg=/
while (($#)); do
  case $1 in
    --root)
      (($# >= 2)) || unknown "missing value for $1"
      root_arg=$2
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

[[ -d $root_arg ]] || unknown "--root is not a directory: $root_arg"
require_cmd find
require_cmd sort
require_cmd stat

root=${root_arg%/}
etc_dir="$root/etc"
worst=0
crit_count=0
warn_count=0
file_count=0

crit() {
  printf 'CRITICAL: %s\n' "$*"
  crit_count=$((crit_count + 1))
  worst=2
}
warn() {
  printf 'WARNING: %s\n' "$*"
  warn_count=$((warn_count + 1))
  if ((worst < 1)); then worst=1; fi
}

audit_file() {
  local file=$1 kind=$2 mode owner stat_out raw line_no=0
  local -a fields=()
  local start i cmd first lower user=''
  [[ $kind == spool ]] && user=${file##*/}

  file_count=$((file_count + 1))
  if ! stat_out=$(stat -c '%a %u' -- "$file" 2>/dev/null); then
    warn "cannot stat $file"
    return
  fi
  IFS=' ' read -r mode owner <<<"$stat_out"

  if (( (8#$mode & 8#022) != 0 )); then
    crit "$file is writable by group or others (mode $mode)"
  fi
  if [[ $kind == system && $owner != 0 ]]; then
    crit "$file is not owned by root (uid $owner)"
  fi
  if [[ $kind == spool ]] && (( (8#$mode & 8#044) != 0 )); then
    warn "$file is readable by group or others (mode $mode)"
  fi

  if [[ ! -r $file ]]; then
    warn "cannot read $file (run as root for complete results)"
    return
  fi

  while IFS= read -r raw || [[ -n $raw ]]; do
    line_no=$((line_no + 1))
    raw=${raw%$'\r'}
    [[ $raw =~ ^[[:space:]]*(#|$) ]] && continue
    [[ $raw =~ ^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*= ]] && continue

    IFS=$' \t' read -r -a fields <<<"$raw"
    if [[ ${fields[0]} == @* ]]; then
      if [[ $kind == system ]]; then
        ((${#fields[@]} >= 3)) || { warn "$file:$line_no malformed cron line (expected @macro, user, command)"; continue; }
        user=${fields[1]}
        start=2
      else
        ((${#fields[@]} >= 2)) || { warn "$file:$line_no malformed cron line (expected @macro and command)"; continue; }
        start=1
      fi
    else
      if [[ $kind == system ]]; then
        ((${#fields[@]} >= 7)) || { warn "$file:$line_no malformed cron line (expected 5 schedule fields, user, command)"; continue; }
        user=${fields[5]}
        start=6
      else
        ((${#fields[@]} >= 6)) || { warn "$file:$line_no malformed cron line (expected 5 schedule fields and command)"; continue; }
        start=5
      fi
    fi
    [[ -n ${fields[start]:-} ]] || { warn "$file:$line_no cron line has an empty command"; continue; }

    cmd=${fields[start]}
    for ((i = start + 1; i < ${#fields[@]}; i++)); do
      cmd+=" ${fields[i]}"
    done

    first=$cmd
    while [[ $first =~ ^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]+[[:space:]]+(.*)$ ]]; do
      first=${BASH_REMATCH[1]}
    done
    if [[ $first =~ ^(/tmp/|/var/tmp/|/dev/shm/) ]]; then
      warn "$file:$line_no command executes from a world-writable temp path (user $user): $first"
    elif [[ $first =~ ^cd[[:space:]]+(/tmp|/var/tmp|/dev/shm)([[:space:]]|$) ]]; then
      warn "$file:$line_no command changes into a world-writable temp directory (user $user): $cmd"
    fi

    lower=${cmd,,}
    if [[ $lower =~ (^|[^[:alnum:]_])(curl|wget)[^|]*\|[[:space:]]*([^[:space:]]*/)?(ba|z|da)?sh([[:space:]]|$) ]]; then
      warn "$file:$line_no pipes downloaded content to a shell (user $user)"
    fi
    if [[ $lower =~ base64[^|]*(-d|--decode)[^|]*\|[[:space:]]*([^[:space:]]*/)?(ba|z|da)?sh([[:space:]]|$) ]]; then
      warn "$file:$line_no decodes base64 and pipes it to a shell (user $user)"
    fi
    if [[ $lower == *'/dev/tcp/'* ]]; then
      warn "$file:$line_no references /dev/tcp (user $user)"
    fi
  done <"$file"
}

process_dir() {
  local dir=$1 kind=$2 file base
  [[ -d $dir ]] || return 0
  if [[ ! -r $dir || ! -x $dir ]]; then
    warn "cannot read directory $dir (run as root for complete results)"
    return 0
  fi
  while IFS= read -r -d '' file; do
    base=${file##*/}
    if [[ $kind == system && ! $base =~ ^[A-Za-z0-9_-]+$ ]]; then
      continue
    fi
    audit_file "$file" "$kind"
  done < <(find "$dir" -maxdepth 1 -type f -print0 2>/dev/null | sort -z)
}

if [[ -f $etc_dir/crontab ]]; then
  audit_file "$etc_dir/crontab" system
fi
process_dir "$etc_dir/cron.d" system
process_dir "$root/var/spool/cron/crontabs" spool
process_dir "$root/var/spool/cron" spool

if ((file_count == 0 && crit_count == 0 && warn_count == 0)); then
  printf 'OK: no cron files found under %s\n' "$root_arg"
  exit 0
fi
if ((crit_count > 0)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) across %d cron file(s)\n' \
    "$crit_count" "$warn_count" "$file_count"
  exit 2
elif ((warn_count > 0)); then
  printf 'WARNING: %d warning finding(s) across %d cron file(s)\n' "$warn_count" "$file_count"
  exit 1
fi
printf 'OK: audited %d cron file(s); permissions and commands look clean\n' "$file_count"
