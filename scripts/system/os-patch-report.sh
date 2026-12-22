#!/usr/bin/env bash
# Report pending OS package updates using the available package manager.
# Supports apt (apt-get), dnf, yum, zypper, pacman, and apk. Prints the count
# and the first --limit pending packages. With --warn N, returns WARNING when
# at least N updates are pending (default 0 disables the threshold and always
# reports status 0 when the query succeeds).
#
# Usage: os-patch-report.sh [options]
#       --manager NAME   force apt|dnf|yum|zypper|pacman|apk
#       --warn N         exit 1 when pending updates >= N (default: 0)
#       --limit N        show at most N pending packages (default: 30)
#   -h, --help           show this help
#
# Exit status: 0 report complete within threshold, 1 package query failed or
#              threshold reached, 2 usage error, 3 required tool/manager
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
fatal() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 3
}

manager=''
warn_at=0
limit=30
while (($#)); do
  case $1 in
    --manager)
      (($# >= 2)) || die "missing value for $1"
      manager=$2
      shift 2
      ;;
    --warn)
      (($# >= 2)) || die "missing value for $1"
      warn_at=$2
      shift 2
      ;;
    --limit)
      (($# >= 2)) || die "missing value for $1"
      limit=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1"
      ;;
  esac
done

[[ $warn_at =~ ^[0-9]+$ ]] || die "--warn must be a non-negative integer"
[[ $limit =~ ^[1-9][0-9]*$ ]] || die "--limit must be a positive integer"
if [[ -n $manager ]]; then
  case $manager in
    apt|dnf|yum|zypper|pacman|apk) ;;
    *) die "--manager must be one of: apt dnf yum zypper pacman apk" ;;
  esac
fi

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fatal "required command not found: $1"
}
require_cmd awk
require_cmd mktemp

work=$(mktemp -d "${TMPDIR:-/tmp}/patch-report.XXXXXX") || fatal "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"
: >"$work/list"

if [[ -z $manager ]]; then
  for candidate in apt dnf yum zypper pacman apk; do
    case $candidate in
      apt) cmd=apt-get ;;
      *) cmd=$candidate ;;
    esac
    if command -v "$cmd" >/dev/null 2>&1; then
      manager=$candidate
      break
    fi
  done
  [[ -n $manager ]] || fatal "no supported package manager found (apt-get, dnf, yum, zypper, pacman, apk)"
fi

query_failed=false
case $manager in
  apt)
    require_cmd apt-get
    set +e
    apt-get -s -o Debug::NoLocking=true upgrade >"$work/raw" 2>"$work/err"
    rc=$?
    set -e
    if ((rc != 0)); then
      query_failed=true
    else
      awk '/^Inst / { sub(/^Inst /, ""); print }' "$work/raw" >"$work/list"
    fi
    ;;
  dnf|yum)
    require_cmd "$manager"
    set +e
    "$manager" -q check-update >"$work/raw" 2>"$work/err"
    rc=$?
    set -e
    if ((rc == 100)); then
      awk '
        /^Obsoleting Packages/ { exit }
        /^Security:/ || /^Last metadata/ { next }
        NF >= 3 && $1 !~ /^[[:space:]]*[0-9]+$/ { print }
      ' "$work/raw" >"$work/list"
    elif ((rc == 0)); then
      : # up to date
    else
      query_failed=true
    fi
    ;;
  zypper)
    require_cmd zypper
    set +e
    zypper -q list-updates >"$work/raw" 2>"$work/err"
    rc=$?
    set -e
    if ((rc != 0)); then
      query_failed=true
    else
      awk -F'|' '/^v[[:space:]]*\|/ {
        for (i = 1; i <= NF; i++) gsub(/^[[:space:]]+|[[:space:]]+$/, "", $i)
        print $3 " " $4
      }' "$work/raw" >"$work/list"
    fi
    ;;
  pacman)
    require_cmd pacman
    set +e
    pacman -Qu >"$work/raw" 2>"$work/err"
    rc=$?
    set -e
    if ((rc == 0)); then
      awk 'NF { print }' "$work/raw" >"$work/list"
    elif ((rc == 1)); then
      if [[ -s $work/err ]]; then
        query_failed=true
      fi
    else
      query_failed=true
    fi
    ;;
  apk)
    require_cmd apk
    set +e
    apk version -l '<' >"$work/raw" 2>"$work/err"
    rc=$?
    set -e
    if ((rc != 0)); then
      query_failed=true
    else
      awk '/ < / { print }' "$work/raw" >"$work/list"
    fi
    ;;
esac

if $query_failed; then
  detail=$(awk 'NF { line=$0 } END { print line }' "$work/err" 2>/dev/null || true)
  printf 'manager: %s\n' "$manager"
  printf 'ERROR: %s query failed: %s (exit %s)\n' "$manager" "${detail:-unknown error}" "${rc:-unknown}"
  exit 1
fi

pending=$(awk 'END { print NR + 0 }' "$work/list")
printf 'manager: %s\npending updates: %d\n' "$manager" "$pending"
if ((pending > 0)); then
  shown=0
  while IFS= read -r line; do
    [[ -n $line ]] || continue
    shown=$((shown + 1))
    ((shown <= limit)) || break
    printf '  %s\n' "$line"
  done <"$work/list"
  if ((pending > limit)); then
    printf '  ... and %d more\n' "$((pending - limit))"
  fi
fi

if ((warn_at > 0 && pending >= warn_at)); then
  printf 'WARNING: %d pending updates reached warn threshold %d\n' "$pending" "$warn_at"
  exit 1
fi
if ((pending > 0)); then
  printf 'OK: package query succeeded; %d update(s) pending (no warning threshold reached)\n' "$pending"
else
  printf 'OK: no pending package updates\n'
fi
