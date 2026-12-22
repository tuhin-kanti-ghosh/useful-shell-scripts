#!/usr/bin/env bash
# Read-only inventory of scheduled cron commands from /etc/crontab,
# /etc/cron.d, user spool crontabs under /var/spool/cron/crontabs and
# /var/spool/cron, and executable run-parts entries in /etc/cron.{hourly,
# daily,weekly,monthly}. Environment assignments and comments are skipped.
# --root supports auditing a mounted filesystem root. Non-root runs may not
# be able to read other users' spool files and will report a partial result.
#
# Usage: cron-job-report.sh [options]
#       --root DIR    inspect cron files under DIR (default: /)
#   -h, --help        show this help
#
# Exit status: 0 complete report, 1 partial report (unreadable source or
#              malformed line skipped), 2 usage error, 3 required command
#              missing.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C

SCRIPT=${0##*/}
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}
die() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 2
}
note() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

root_arg=/
while (($#)); do
  case $1 in
    --root)
      (($# >= 2)) || die "missing value for $1"
      root_arg=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option or argument: $1"
      ;;
  esac
done

[[ -d $root_arg ]] || die "--root is not a directory: $root_arg"
require_cmd find
require_cmd sort

root=${root_arg%/}
etc_dir="$root/etc"
total=0
sources=0
incomplete=0

print_job() {
  printf '%-42s  %-20s  %-12s  %s\n' "$1" "$2" "$3" "$4"
  total=$((total + 1))
}

report_file() {
  local file=$1 kind=$2 source=$3 default_user=$4
  local raw line_no=0 schedule cmd first i start user=''
  local -a fields=()

  if [[ ! -r $file ]]; then
    note "cannot read $file (run as root for complete results)"
    incomplete=1
    return
  fi
  sources=$((sources + 1))
  while IFS= read -r raw || [[ -n $raw ]]; do
    line_no=$((line_no + 1))
    raw=${raw%$'\r'}
    [[ $raw =~ ^[[:space:]]*(#|$) ]] && continue
    [[ $raw =~ ^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*= ]] && continue
    IFS=$' \t' read -r -a fields <<<"$raw"

    if [[ ${fields[0]} == @* ]]; then
      if [[ $kind == system ]]; then
        ((${#fields[@]} >= 3)) || { note "$file:$line_no malformed cron line skipped"; incomplete=1; continue; }
        schedule=${fields[0]}
        user=${fields[1]}
        start=2
      else
        ((${#fields[@]} >= 2)) || { note "$file:$line_no malformed cron line skipped"; incomplete=1; continue; }
        schedule=${fields[0]}
        user=$default_user
        start=1
      fi
    else
      if [[ $kind == system ]]; then
        ((${#fields[@]} >= 7)) || { note "$file:$line_no malformed cron line skipped"; incomplete=1; continue; }
        schedule=${fields[0]}
        for ((i = 1; i < 5; i++)); do schedule+=" ${fields[i]}"; done
        user=${fields[5]}
        start=6
      else
        ((${#fields[@]} >= 6)) || { note "$file:$line_no malformed cron line skipped"; incomplete=1; continue; }
        schedule=${fields[0]}
        for ((i = 1; i < 5; i++)); do schedule+=" ${fields[i]}"; done
        user=$default_user
        start=5
      fi
    fi

    cmd=${fields[start]}
    for ((i = start + 1; i < ${#fields[@]}; i++)); do
      cmd+=" ${fields[i]}"
    done
    print_job "$source" "$schedule" "$user" "$cmd"
  done <"$file"
}

process_dir() {
  local dir=$1 kind=$2 file base
  [[ -d $dir ]] || return 0
  if [[ ! -r $dir || ! -x $dir ]]; then
    note "cannot read directory $dir (run as root for complete results)"
    incomplete=1
    return 0
  fi
  while IFS= read -r -d '' file; do
    base=${file##*/}
    if [[ $kind == system ]]; then
      [[ $base =~ ^[A-Za-z0-9_-]+$ ]] || continue
      report_file "$file" system "$file" ''
    else
      report_file "$file" spool "$file" "$base"
    fi
  done < <(find "$dir" -maxdepth 1 -type f -print0 2>/dev/null | sort -z)
}

printf '%-42s  %-20s  %-12s  %s\n' SOURCE SCHEDULE USER COMMAND

if [[ -f $etc_dir/crontab ]]; then
  report_file "$etc_dir/crontab" system "$etc_dir/crontab" ''
fi
process_dir "$etc_dir/cron.d" system
process_dir "$root/var/spool/cron/crontabs" spool
process_dir "$root/var/spool/cron" spool

for entry in "cron.hourly:@hourly" "cron.daily:@daily" "cron.weekly:@weekly" "cron.monthly:@monthly"; do
  dirname=${entry%%:*}
  schedule=${entry#*:}
  dir="$etc_dir/$dirname"
  [[ -d $dir ]] || continue
  if [[ ! -r $dir || ! -x $dir ]]; then
    note "cannot read directory $dir (run as root for complete results)"
    incomplete=1
    continue
  fi
  sources=$((sources + 1))
  while IFS= read -r -d '' file; do
    base=${file##*/}
    [[ $base =~ ^[A-Za-z0-9_-]+$ ]] || continue
    print_job "$dir" "$schedule" root "$base"
  done < <(find "$dir" -maxdepth 1 -type f -perm /111 -print0 2>/dev/null | sort -z)
done

if ((total == 0)); then
  printf 'no scheduled cron jobs found\n'
fi
printf 'total: %d scheduled command(s) from %d cron source(s)\n' "$total" "$sources"
((incomplete == 0)) || exit 1
