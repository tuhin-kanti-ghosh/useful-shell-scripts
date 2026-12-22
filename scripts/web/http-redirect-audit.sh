#!/usr/bin/env bash
# Walk a URL's redirect chain hop by hop and audit it: detects redirect loops,
# chains longer than --max-hops, HTTPS-to-HTTP downgrades, non-HTTP(S)
# redirect targets, redirects without a Location header, final plain-HTTP
# URLs, and final 4xx/5xx responses. Uses curl's resolved redirect_url so
# relative Location headers work.
#
# Usage: http-redirect-audit.sh [options] URL
#       --max-hops N     maximum redirects to follow (default: 5)
#       --timeout SEC    per-request timeout in seconds (default: 10)
#       --insecure       skip TLS certificate verification (testing only)
#   -h, --help           show this help
#
# Exit status: 0 OK (HTTPS chain, 2xx final), 1 WARNING (plain HTTP or final
#              4xx/5xx), 2 CRITICAL (loop, too many redirects, downgrade,
#              non-HTTP redirect, broken redirect target), 3 UNKNOWN initial
#              request failed / usage error.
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

url=''
max_hops=5
timeout=10
insecure=false
while (($#)); do
  case $1 in
    --max-hops)
      (($# >= 2)) || unknown "missing value for $1"
      max_hops=$2
      shift 2
      ;;
    --timeout)
      (($# >= 2)) || unknown "missing value for $1"
      timeout=$2
      shift 2
      ;;
    --insecure)
      insecure=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      unknown "unknown option: $1"
      ;;
    *)
      (($# == 1)) || unknown "only one URL may be given"
      url=$1
      shift
      ;;
  esac
done

[[ -n $url ]] || unknown "URL is required"
[[ $url == http://* || $url == https://* ]] || unknown "URL must start with http:// or https://"
[[ $max_hops =~ ^[1-9][0-9]*$ ]] || unknown "--max-hops must be a positive integer"
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
require_cmd curl
require_cmd awk
require_cmd mktemp

work=$(mktemp -d "${TMPDIR:-/tmp}/redir-audit.XXXXXX") || unknown "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"

curl_args=(-sS --max-time "$timeout" --proto '=http,https'
  --proto-redir '=http,https' -A 'http-redirect-audit/1.0')
$insecure && curl_args+=(-k)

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

declare -A seen=()
current=$url
hop=0
hops_done=0
final_status=''

while :; do
  seen["$current"]=1
  hdr="$work/hdr.$hop"
  set +e
  meta=$(curl "${curl_args[@]}" -D "$hdr" -o /dev/null \
    -w '%{http_code} %{redirect_url}' "$current" 2>"$work/curl.err")
  rc=$?
  set -e
  if ((rc != 0)); then
    detail=$(awk 'NF { line=$0 } END { print line }' "$work/curl.err")
    if ((hop == 0)); then
      unknown "request failed for $current (curl exit $rc): ${detail:-no detail}"
    fi
    crit "redirect target request failed at hop $hop ($current): ${detail:-curl exit $rc}"
    break
  fi
  IFS=' ' read -r status next_url <<<"$meta"
  if [[ ! $status =~ ^[0-9]{3}$ ]]; then
    if ((hop == 0)); then
      unknown "could not determine HTTP status code for $current"
    fi
    crit "could not determine HTTP status code at hop $hop ($current)"
    break
  fi
  hops_done=$hop
  if [[ -n ${next_url:-} ]]; then
    printf 'hop %d: %s -> %s -> %s\n' "$hop" "$current" "$status" "$next_url"
  else
    printf 'hop %d: %s -> %s\n' "$hop" "$current" "$status"
  fi

  if [[ $status =~ ^3[0-9][0-9]$ ]]; then
    if [[ -z ${next_url:-} ]]; then
      warn "redirect status $status from $current has no Location header"
      final_status=$status
      break
    fi
    if [[ $current == https://* && $next_url == http://* ]]; then
      crit "HTTPS downgrade redirect: $current -> $next_url"
    fi
    if [[ $next_url != http://* && $next_url != https://* ]]; then
      crit "redirect to unsupported non-HTTP(S) URL: $next_url"
      break
    fi
    if [[ -n ${seen[$next_url]:-} ]]; then
      crit "redirect loop detected: $next_url was already visited"
      break
    fi
    hop=$((hop + 1))
    if ((hop > max_hops)); then
      crit "redirect chain exceeds --max-hops $max_hops"
      break
    fi
    current=$next_url
    continue
  fi

  final_status=$status
  if [[ $current == http://* ]]; then
    warn "final URL is plain HTTP: $current"
  fi
  if [[ $status =~ ^2[0-9][0-9]$ ]]; then
    :
  elif [[ $status =~ ^[45][0-9][0-9]$ ]]; then
    warn "final response status is $status at $current"
  else
    warn "unexpected final response status $status at $current"
  fi
  break
done

if ((worst == 2)); then
  printf 'CRITICAL: %d critical, %d warning finding(s) in redirect chain (%d redirect(s) followed, final status %s)\n' \
    "$criticals" "$warnings" "$hops_done" "${final_status:-unknown}"
  exit 2
elif ((worst == 1)); then
  printf 'WARNING: %d warning finding(s) in redirect chain (%d redirect(s) followed, final status %s)\n' \
    "$warnings" "$hops_done" "${final_status:-unknown}"
  exit 1
fi
printf 'OK: redirect chain clean (%d redirect(s) followed, final status %s at %s)\n' \
  "$hops_done" "${final_status:-$status}" "$current"
