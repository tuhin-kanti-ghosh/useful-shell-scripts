#!/usr/bin/env bash
# Fetch a URL (following redirects) and audit its cache headers: missing
# Cache-Control/Expires policy, contradictory directives (public+private,
# no-store with caching directives, immutable with no-cache/no-store),
# Set-Cookie on explicitly cacheable responses without private/no-store,
# revalidation directives without ETag/Last-Modified validators, and
# non-numeric max-age/s-maxage values. Set-Cookie values are not printed.
#
# Usage: http-cache-audit.sh [options] URL
#       --timeout SEC    request timeout in seconds (default: 10)
#       --insecure       skip TLS certificate verification (testing only)
#   -h, --help           show this help
#
# Exit status: 0 OK, 1 WARNING findings, 3 UNKNOWN/request failed/usage error.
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
timeout=10
insecure=false
while (($#)); do
  case $1 in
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
[[ $timeout =~ ^[1-9][0-9]*$ ]] || unknown "--timeout must be a positive integer"
require_cmd curl
require_cmd awk
require_cmd mktemp

work=$(mktemp -d "${TMPDIR:-/tmp}/cache-audit.XXXXXX") || unknown "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"

curl_args=(-sS --max-time "$timeout" --max-redirs 5 --proto '=http,https'
  --proto-redir '=http,https' -A 'http-cache-audit/1.0')
$insecure && curl_args+=(-k)

set +e
meta=$(curl "${curl_args[@]}" -L -D "$work/headers" -o /dev/null \
  -w '%{http_code} %{url_effective}' "$url" 2>"$work/curl.err")
rc=$?
set -e
if ((rc != 0)); then
  detail=$(awk 'NF { line=$0 } END { print line }' "$work/curl.err")
  unknown "request failed (curl exit $rc): ${detail:-no detail}"
fi
IFS=' ' read -r status final_url <<<"$meta"
[[ $status =~ ^[0-9]{3}$ ]] || unknown "could not determine HTTP status code"
[[ -s $work/headers ]] || unknown "server returned no HTTP headers"

tr -d '\r' <"$work/headers" >"$work/headers.clean"
final_block=$(awk 'BEGIN { RS=""; ORS="\n" } { last=$0 } END { print last }' "$work/headers.clean")
declare -A hdr=()
cookies=()
while IFS= read -r line; do
  [[ $line == *:* ]] || continue
  name=${line%%:*}
  value=${line#*:}
  name=${name,,}
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  case $name in
    set-cookie) cookies+=("$value") ;;
    *) hdr["$name"]=$value ;;
  esac
done <<<"$final_block"

warnings=0
warn() {
  printf 'WARNING: %s\n' "$*"
  warnings=$((warnings + 1))
}

printf 'url: %s\nstatus: %s\nfinal_url: %s\n' "$url" "$status" "$final_url"

if [[ $status =~ ^[45][0-9][0-9]$ ]]; then
  warn "response status is $status; cache headers may be for an error page"
fi

cc=${hdr[cache-control]:-}
expires=${hdr[expires]:-}
etag=${hdr[etag]:-}
lastmod=${hdr[last-modified]:-}
printf 'cache-control: %s\nexpires: %s\netag: %s\nlast-modified: %s\nset-cookie-count: %d\n' \
  "${cc:-(missing)}" "${expires:-(missing)}" "${etag:-(missing)}" "${lastmod:-(missing)}" "${#cookies[@]}"

if [[ -z $cc && -z $expires ]]; then
  warn "no Cache-Control or Expires header (caching policy is implicit/heuristic)"
fi

declare -A dir=()
if [[ -n $cc ]]; then
  IFS=',' read -r -a parts <<<"$cc"
  for part in "${parts[@]}"; do
    part=${part#"${part%%[![:space:]]*}"}
    part=${part%"${part##*[![:space:]]}"}
    [[ -n $part ]] || continue
    lower_part=${part,,}
    if [[ $lower_part == *=* ]]; then
      key=${lower_part%%=*}
      val=${lower_part#*=}
      key=${key%"${key##*[![:space:]]}"}
      val=${val#"${val%%[![:space:]]*}"}
      val=${val//\"/}
    else
      key=$lower_part
      val=''
    fi
    dir["$key"]=$val
  done
fi

for key in max-age s-maxage; do
  if [[ -n ${dir[$key]+x} ]]; then
    val=${dir[$key]}
    if [[ ! $val =~ ^[0-9]+$ ]]; then
      warn "Cache-Control $key has non-numeric value: '$val'"
      dir["$key"]=0
    fi
  fi
done

if [[ -n ${dir[public]+x} && -n ${dir[private]+x} ]]; then
  warn "Cache-Control contains both public and private"
fi
if [[ -n ${dir[no-store]+x} ]]; then
  if [[ -n ${dir[public]+x} || -n ${dir[private]+x} ]]; then
    warn "Cache-Control combines no-store with public/private"
  fi
  if [[ ${dir[max-age]:-0} =~ ^[0-9]+$ && ${dir[max-age]:-0} -gt 0 ]]; then
    warn "Cache-Control combines no-store with positive max-age"
  fi
fi
if [[ -n ${dir[immutable]+x} && (-n ${dir[no-cache]+x} || -n ${dir[no-store]+x}) ]]; then
  warn "Cache-Control combines immutable with no-cache/no-store"
fi

cookie_cacheable=false
if ((${#cookies[@]} > 0)) && [[ -z ${dir[private]+x} && -z ${dir[no-store]+x} ]]; then
  if [[ -n ${dir[public]+x} ]]; then
    cookie_cacheable=true
  elif [[ -n ${dir[max-age]+x} && ${dir[max-age]:-0} -gt 0 ]]; then
    cookie_cacheable=true
  elif [[ -n ${dir[s-maxage]+x} && ${dir[s-maxage]:-0} -gt 0 ]]; then
    cookie_cacheable=true
  fi
fi
if $cookie_cacheable; then
  warn "response sets ${#cookies[@]} cookie(s) while explicitly cacheable without private/no-store"
fi

if [[ -n ${dir[no-cache]+x} || -n ${dir[must-revalidate]+x} ]] && [[ -z $etag && -z $lastmod ]]; then
  warn "response requires revalidation but has no ETag or Last-Modified validator"
fi

if ((warnings == 0)); then
  printf 'OK: no cache header findings for %s\n' "$final_url"
  exit 0
fi
printf 'WARNING: %d cache header finding(s) for %s\n' "$warnings" "$final_url"
exit 1
