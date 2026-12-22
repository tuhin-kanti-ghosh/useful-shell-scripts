#!/usr/bin/env bash
# Find files and directories whose numeric owner UID or GID does not exist in
# the system account databases (getent passwd/group), which uses NSS and
# therefore includes LDAP/SSSD users. Read-only.
#
# Usage: orphan-file-audit.sh [options] PATH
#       --cross-filesystems  descend into mounted filesystems
#   -n, --limit N            maximum findings to print (default: 100; 0 = all)
#   -h, --help               show this help
#
# Exit status: 0 no orphan ownership found, 1 findings exist, 2 usage error.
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
fail() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 1
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

cross=false
limit=100
while (($#)); do
  case $1 in
    --cross-filesystems)
      cross=true
      shift
      ;;
    -n|--limit)
      (($# >= 2)) || die "missing value for $1"
      limit=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      break
      ;;
  esac
done

(($# == 1)) || { usage >&2; exit 2; }
path=$1
[[ -e $path ]] || die "path not found: $path"
[[ $limit =~ ^[0-9]+$ ]] || die "--limit must be a non-negative integer"
require_cmd find
require_cmd getent
require_cmd realpath
require_cmd mktemp

path=$(realpath -e -- "$path")
declare -A known_uid=()
declare -A known_gid=()
while IFS=: read -r name _ uid _; do
  [[ -n ${name:-} && -n ${uid:-} ]] && known_uid["$uid"]=1
done < <(getent passwd) || fail "getent passwd failed"
while IFS=: read -r name _ gid _; do
  [[ -n ${name:-} && -n ${gid:-} ]] && known_gid["$gid"]=1
done < <(getent group) || fail "getent group failed"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
records="$work/records"
errors="$work/errors"

find_args=("$path" -xdev -printf '%U\t%G\t%p\0')
if $cross; then
  find_args=("$path" -printf '%U\t%G\t%p\0')
fi
set +e
find "${find_args[@]}" >"$records" 2>"$errors"
find_rc=$?
set -e
if ((find_rc != 0)); then
  printf '%s: warning: find reported errors (run as root for complete results)\n' "$SCRIPT" >&2
  head -n 5 "$errors" >&2 || true
fi

total=0
printed=0
orphans=0
while IFS=$'\t' read -r -d '' uid gid file; do
  total=$((total + 1))
  missing_uid=0
  missing_gid=0
  [[ -n ${known_uid[$uid]:-} ]] || missing_uid=1
  [[ -n ${known_gid[$gid]:-} ]] || missing_gid=1
  ((missing_uid == 0 && missing_gid == 0)) && continue
  orphans=$((orphans + 1))
  if ((limit == 0 || printed < limit)); then
    printf 'orphan uid=%s gid=%s %s\n' "$uid" "$gid" "$file"
    printed=$((printed + 1))
  fi
done <"$records"

if ((orphans == 0)); then
  printf 'OK: scanned %d path(s), all UIDs/GIDs exist\n' "$total"
  exit 0
fi
printf 'found %d path(s) with unknown UID/GID (showing %d of %d)\n' "$orphans" "$printed" "$total" >&2
exit 1
