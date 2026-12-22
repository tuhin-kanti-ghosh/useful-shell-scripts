#!/usr/bin/env bash
# Audit web document root permissions and exposed sensitive files. Flags
# group/other-writable files or directories (CRITICAL), executable regular
# files and backup/archive files in the webroot (WARNING), and exposed
# secrets or VCS metadata such as .env, .git, .htpasswd, *.key, id_rsa,
# id_ed25519, .svn, .hg (CRITICAL). Audits --root paths if given, otherwise
# automatically selects existing common roots (/var/www,
# /usr/share/nginx/html, /srv/www).
#
# Usage: webroot-permission-audit.sh [options]
#       --root DIR     web root to audit (repeatable)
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

roots=()
while (($#)); do
  case $1 in
    --root)
      (($# >= 2)) || unknown "missing value for $1"
      roots+=("$2")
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

require_cmd find
require_cmd awk

if ((${#roots[@]} == 0)); then
  for candidate in /var/www /usr/share/nginx/html /srv/www; do
    [[ -d $candidate ]] || continue
    duplicate=false
    for existing in "${roots[@]}"; do
      if [[ $candidate == "$existing" || $candidate == "$existing"/* ]]; then
        duplicate=true
        break
      fi
    done
    $duplicate || roots+=("$candidate")
  done
  if ((${#roots[@]} == 0)); then
    unknown "no default web root found (/var/www, /usr/share/nginx/html, /srv/www); use --root DIR"
  fi
fi

for root in "${roots[@]}"; do
  [[ -d $root ]] || unknown "web root is not a directory: $root"
  [[ -r $root && -x $root ]] || unknown "web root is not readable/searchable: $root"
done

worst=0
warnings=0
criticals=0
files=0
dirs=0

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

for root in "${roots[@]}"; do
  printf 'root: %s\n' "$root"
  while IFS=$'\t' read -r -d '' mode type path; do
    [[ -n $path ]] || continue
    if [[ $type == d ]]; then
      dirs=$((dirs + 1))
    elif [[ $type == f ]]; then
      files=$((files + 1))
    fi

    if [[ $mode =~ ^[0-7]+$ ]] && (( (8#$mode & 8#022) != 0 )); then
      if [[ $type == d ]]; then
        crit "directory is writable by group/others: $path (mode $mode)"
      else
        crit "file is writable by group/others: $path (mode $mode)"
      fi
    fi

    if [[ $type == f && $mode =~ ^[0-7]+$ ]] && (( (8#$mode & 8#111) != 0 )); then
      warn "regular file has execute bit set: $path (mode $mode)"
    fi

    base=${path##*/}
    lower=${base,,}
    case $lower in
      .git|.svn|.hg)
        crit "version control metadata exposed in web root: $path"
        ;;
      .env|.env.*)
        crit "environment file exposed in web root: $path"
        ;;
      .htpasswd)
        crit "HTTP password file exposed in web root: $path"
        ;;
      id_rsa|id_rsa.*|id_ed25519|id_ed25519.*|id_ecdsa|id_ecdsa.*|*.key|*.pem)
        crit "private-key-like file exposed in web root: $path"
        ;;
      *.bak|*.old|*.orig|*.swp|*~|*.tmp|*.sql|*.tar|*.tar.gz|*.tgz|*.zip)
        warn "backup or archive file present in web root: $path"
        ;;
    esac
  done < <(find "$root" -printf '%m\t%y\t%p\0' 2>/dev/null || true)
done

if ((worst == 2)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) across %d file(s) and %d director(ies)\n' \
    "$criticals" "$warnings" "$files" "$dirs"
  exit 2
elif ((worst == 1)); then
  printf 'WARNING: %d warning finding(s) across %d file(s) and %d director(ies)\n' \
    "$warnings" "$files" "$dirs"
  exit 1
fi
printf 'OK: audited %d file(s) and %d director(ies) across %d root(s); no findings\n' \
  "$files" "$dirs" "${#roots[@]}"
