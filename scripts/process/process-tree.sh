#!/usr/bin/env bash
# Print the process tree rooted at a PID using ASCII branches. Defaults to
# PID 1. Shows PID, owner, state, and command for each descendant.
#
# Usage: process-tree.sh [options] [ROOT_PID]
#   -h, --help    show this help
#
# Exit status: 0 success, 1 root PID not found or ps failed, 2 usage error,
#              3 required command missing.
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
  command -v "$1" >/dev/null 2>&1 || { printf '%s: required command not found: %s\n' "$SCRIPT" "$1" >&2; exit 3; }
}

root=''
while (($#)); do
  case $1 in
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

(($# <= 1)) || { usage >&2; exit 2; }
root=${1:-1}
[[ $root =~ ^[1-9][0-9]*$ ]] || die "ROOT_PID must be a positive integer"
require_cmd ps
require_cmd awk

if ! raw=$(ps -eo pid=,ppid=,user=,stat=,args= 2>/dev/null); then
  fail "ps failed"
fi

awk -v root="$root" '
  {
    pid = $1; ppid = $2; user = $3; state = $4
    cmd = $5
    for (i = 6; i <= NF; i++) cmd = cmd " " $i
    if (length(cmd) > 90) cmd = substr(cmd, 1, 87) "..."
    USER[pid] = user; STATE[pid] = state; CMD[pid] = cmd; PPID[pid] = ppid
    known[pid] = 1
    children[ppid] = children[ppid] (children[ppid] == "" ? "" : " ") pid
  }
  function walk(pid, prefix,   kids, n, i, child, last, branch) {
    n = split(children[pid], kids, " ")
    for (i = 1; i <= n; i++) {
      child = kids[i]
      if (child in seen) continue
      seen[child] = 1
      last = (i == n)
      branch = (last ? "`-- " : "|-- ")
      printf "%s%s%s %-10s %-5s %s\n", prefix, branch, child, USER[child], STATE[child], CMD[child]
      walk(child, prefix (last ? "    " : "|   "))
    }
  }
  END {
    if (!(root in known)) {
      printf "process %s not found\n", root > "/dev/stderr"
      exit 1
    }
    printf "%s %-10s %-5s %s\n", root, USER[root], STATE[root], CMD[root]
    seen[root] = 1
    walk(root, "")
  }
' <<<"$raw"
