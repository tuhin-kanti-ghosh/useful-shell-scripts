#!/usr/bin/env bash
# Fetch a URL (following up to 5 redirects) and audit HTTP security headers:
# HSTS on HTTPS, Content-Security-Policy, X-Content-Type-Options, X-Frame-
# Options (or CSP frame-ancestors), Referrer-Policy, cookie flags (Secure on
# HTTPS, HttpOnly, SameSite), and version/technology disclosure via Server and
# X-Powered-By. Warnings are findings; the script exits 1 if any are found.
#
# Usage: http-header-audit.sh [options] URL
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

work=$(mktemp -d "${TMPDIR:-/tmp}/hdr-audit.XXXXXX") || unknown "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"

curl_args=(-sS --max-time "$timeout" --max-redirs 5 --proto '=http,https'
  --proto-redir '=http,https' -A 'http-header-audit/1.0')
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
  warn "response status is $status; headers may come from an error page"
fi

if [[ $final_url == https://* ]]; then
  hsts=${hdr[strict-transport-security]:-}
  if [[ -z $hsts ]]; then
    warn "missing Strict-Transport-Security header on HTTPS response"
  else
    lower_hsts=${hsts,,}
    if [[ $lower_hsts =~ max-age=([0-9]+) ]]; then
      max_age=${BASH_REMATCH[1]}
      if ((max_age < 15552000)); then
        warn "HSTS max-age=$max_age is below 15552000 (180 days)"
      fi
    else
      warn "HSTS header has no valid max-age directive: $hsts"
    fi
  fi
else
  warn "final response URL is plain HTTP (no HTTPS upgrade): $final_url"
fi

csp=${hdr[content-security-policy]:-}
if [[ -z $csp ]]; then
  warn "missing Content-Security-Policy header"
else
  lower_csp=${csp,,}
  if [[ $lower_csp == *"'unsafe-inline'"* || $lower_csp == *'unsafe-inline'* ]]; then
    warn "Content-Security-Policy allows unsafe-inline"
  fi
  if [[ $lower_csp == *"'unsafe-eval'"* || $lower_csp == *'unsafe-eval'* ]]; then
    warn "Content-Security-Policy allows unsafe-eval"
  fi
fi

xcto=${hdr[x-content-type-options]:-}
if [[ -z $xcto ]]; then
  warn "missing X-Content-Type-Options header"
elif [[ ${xcto,,} != nosniff ]]; then
  warn "X-Content-Type-Options is '$xcto' (expected nosniff)"
fi

xfo=${hdr[x-frame-options]:-}
if [[ -n $xfo ]]; then
  case ${xfo^^} in
    DENY|SAMEORIGIN) ;;
    *) warn "X-Frame-Options has non-standard value '$xfo'" ;;
  esac
elif [[ -z $csp || ${csp,,} != *frame-ancestors* ]]; then
  warn "missing X-Frame-Options header and no CSP frame-ancestors directive"
fi

referrer=${hdr[referrer-policy]:-}
if [[ -z $referrer ]]; then
  warn "missing Referrer-Policy header"
elif [[ ${referrer,,} == *unsafe-url* ]]; then
  warn "Referrer-Policy allows unsafe-url"
fi

server=${hdr[server]:-}
if [[ $server =~ [0-9]+\.[0-9]+ ]]; then
  warn "Server header discloses version information: $server"
fi
if [[ -n ${hdr[x-powered-by]:-} ]]; then
  warn "X-Powered-By header discloses technology: ${hdr[x-powered-by]}"
fi

for cookie in "${cookies[@]}"; do
  cname=${cookie%%=*}
  cname=${cname#"${cname%%[![:space:]]*}"}
  cname=${cname%"${cname##*[![:space:]]}"}
  have_secure=false
  have_httponly=false
  have_samesite=false
  samesite_value=''
  IFS=';' read -r -a attrs <<<"$cookie"
  for attr in "${attrs[@]}"; do
    attr=${attr#"${attr%%[![:space:]]*}"}
    attr=${attr%"${attr##*[![:space:]]}"}
    lower_attr=${attr,,}
    case $lower_attr in
      secure) have_secure=true ;;
      httponly) have_httponly=true ;;
      samesite=*) have_samesite=true; samesite_value=${lower_attr#samesite=} ;;
    esac
  done
  if [[ $final_url == https://* ]] && ! $have_secure; then
    warn "cookie '${cname:-unnamed}' is missing the Secure attribute"
  fi
  if ! $have_httponly; then
    warn "cookie '${cname:-unnamed}' is missing the HttpOnly attribute"
  fi
  if ! $have_samesite; then
    warn "cookie '${cname:-unnamed}' is missing the SameSite attribute"
  elif [[ $samesite_value == none && $final_url == https://* ]] && ! $have_secure; then
    warn "cookie '${cname:-unnamed}' uses SameSite=None without Secure"
  fi
done

if ((warnings == 0)); then
  printf 'OK: no HTTP security header findings for %s\n' "$final_url"
  exit 0
fi
printf 'WARNING: %d HTTP security header finding(s) for %s\n' "$warnings" "$final_url"
exit 1
