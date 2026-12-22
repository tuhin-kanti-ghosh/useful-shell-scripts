#!/usr/bin/env bash
# Verify server SSH host keys against a known_hosts file offline (--key) or
# by fetching live keys from the server (--live via ssh-keyscan). Handles
# hashed known_hosts entries and non-default ports (`[host]:port`), and
# reports @revoked key matches as critical. Without --key or --live, prints
# stored host keys for HOST. Matching is by SHA256 key fingerprint.
#
# Usage: ssh-known-host-check.sh --host HOST [options]
#       --host HOST             hostname or IP to look up
#       --port PORT             SSH port (default: 22)
#       --known-hosts FILE      known_hosts path
#                               (default: ${HOME}/.ssh/known_hosts)
#       --key FILE              public key file to verify (repeatable)
#       --live                  fetch host keys from server with ssh-keyscan
#   -h, --help                  show this help
#
# Exit status: 0 OK, 1 WARNING (no known_hosts entry), 2 CRITICAL (key
#              mismatch or revoked key), 3 UNKNOWN/usage error.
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

host=''
port=22
known_hosts=${HOME:-}/.ssh/known_hosts
key_files=()
live=false
while (($#)); do
  case $1 in
    --host)
      (($# >= 2)) || unknown "missing value for $1"
      host=$2
      shift 2
      ;;
    --port)
      (($# >= 2)) || unknown "missing value for $1"
      port=$2
      shift 2
      ;;
    --known-hosts)
      (($# >= 2)) || unknown "missing value for $1"
      known_hosts=$2
      shift 2
      ;;
    --key)
      (($# >= 2)) || unknown "missing value for $1"
      key_files+=("$2")
      shift 2
      ;;
    --live)
      live=true
      shift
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

[[ -n $host ]] || unknown "--host is required"
[[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || unknown "--port must be 1-65535"
[[ -f $known_hosts && -r $known_hosts ]] || unknown "known_hosts file not readable: $known_hosts"
if (( ${#key_files[@]} > 0 )) && $live; then
  unknown "use either --key or --live, not both"
fi
for key in "${key_files[@]}"; do
  [[ -f $key && -r $key ]] || unknown "key file not readable: $key"
done

require_cmd ssh-keygen
require_cmd awk
require_cmd mktemp
require_cmd sort

if ((port == 22)); then
  lookup=$host
else
  lookup="[$host]:$port"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/knownhost-check.XXXXXX") || unknown "cannot create temporary directory"
trap 'rm -rf -- "$work"' EXIT
chmod 700 "$work"

set +e
matched=$(ssh-keygen -F "$lookup" -f "$known_hosts" 2>/dev/null)
rc=$?
set -e
if ((rc != 0)) || [[ -z ${matched//[[:space:]]/} ]]; then
  printf 'WARNING: no known_hosts entry for %s in %s\n' "$lookup" "$known_hosts"
  exit 1
fi

extract_keys() {
  awk '
    /^#/ { next }
    {
      start = 1
      if ($1 ~ /^@/) start = 2
      for (i = start; i <= NF; i++) {
        if ($i ~ /^(ssh-|ecdsa-sha2-|sk-)/ && $(i + 1) ~ /^[A-Za-z0-9+\/=]+$/) {
          print $i, $(i + 1)
          break
        }
      }
    }
  '
}

printf '%s\n' "$matched" >"$work/known.raw"
awk '/^@revoked[[:space:]]/ { print }' "$work/known.raw" | extract_keys >"$work/revoked.pub"
awk '!/^@revoked[[:space:]]/ && !/^@cert-authority[[:space:]]/' "$work/known.raw" | extract_keys >"$work/known.pub"
if [[ ! -s $work/known.pub ]] && [[ ! -s $work/revoked.pub ]]; then
  unknown "no usable host keys parsed from known_hosts entry for $lookup"
fi

known_fps=''
known_count=0
if [[ -s $work/known.pub ]]; then
  known_fps=$(ssh-keygen -lf "$work/known.pub" 2>/dev/null | awk '{print $2}' | sort -u) ||
    unknown "could not fingerprint known_hosts keys for $lookup"
  known_count=$(grep -c . <<<"$known_fps" || true)
fi
revoked_fps=''
if [[ -s $work/revoked.pub ]]; then
  revoked_fps=$(ssh-keygen -lf "$work/revoked.pub" 2>/dev/null | awk '{print $2}' | sort -u) || true
fi

printf 'host: %s\n' "$lookup"
if ((known_count > 0)); then
  printf 'known_hosts fingerprints (%d):\n' "$known_count"
  while IFS= read -r fp; do
    [[ -n $fp ]] && printf '  %s\n' "$fp"
  done <<<"$known_fps"
else
  printf 'known_hosts fingerprints: none (only revoked entries present)\n'
fi

if (( ${#key_files[@]} == 0 )) && ! $live; then
  if ((known_count > 0)); then
    printf 'OK: %s has %d stored host key fingerprint(s) in known_hosts\n' "$lookup" "$known_count"
    exit 0
  fi
  printf 'WARNING: %s has only revoked known_hosts entries\n' "$lookup"
  exit 1
fi

if $live; then
  require_cmd ssh-keyscan
  if ! ssh-keyscan -T 5 -p "$port" -t ed25519,ecdsa,rsa -- "$host" >"$work/keyscan.raw" 2>"$work/keyscan.err"; then
    detail=$(awk 'NF { line=$0 } END { print line }' "$work/keyscan.err")
    unknown "ssh-keyscan failed for $host:$port: ${detail:-exit non-zero}"
  fi
  awk '!/^#/ { $1=""; sub(/^[[:space:]]+/, ""); print }' "$work/keyscan.raw" >"$work/provided.pub"
  if [[ ! -s $work/provided.pub ]]; then
    unknown "ssh-keyscan returned no host keys for $host:$port"
  fi
  source_desc="live keys from $host:$port"
else
  cat "${key_files[@]}" >"$work/provided.raw"
  extract_keys <"$work/provided.raw" >"$work/provided.pub"
  if [[ ! -s $work/provided.pub ]]; then
    unknown "no valid public keys parsed from --key input"
  fi
  source_desc="provided key file(s)"
fi

provided_fps=$(ssh-keygen -lf "$work/provided.pub" 2>/dev/null | awk '{print $2}' | sort -u) ||
  unknown "could not fingerprint provided keys"
provided_count=$(grep -c . <<<"$provided_fps" || true)
printf 'provided fingerprints (%d, %s):\n' "$provided_count" "$source_desc"
while IFS= read -r fp; do
  [[ -n $fp ]] && printf '  %s\n' "$fp"
done <<<"$provided_fps"

if [[ -n $revoked_fps ]]; then
  while IFS= read -r fp; do
    [[ -n $fp ]] || continue
    if grep -Fqx -- "$fp" <<<"$provided_fps"; then
      printf 'CRITICAL: provided host key %s is marked @revoked in known_hosts\n' "$fp"
      exit 2
    fi
  done <<<"$revoked_fps"
fi

if ((known_count == 0)); then
  printf 'CRITICAL: %s has no trusted host key in known_hosts (only revoked entries)\n' "$lookup"
  exit 2
fi

matches=0
while IFS= read -r fp; do
  [[ -n $fp ]] || continue
  if grep -Fqx -- "$fp" <<<"$known_fps"; then
    printf 'MATCH: %s\n' "$fp"
    matches=$((matches + 1))
  fi
done <<<"$provided_fps"

if ((matches == 0)); then
  printf 'CRITICAL: none of the provided host keys match known_hosts for %s\n' "$lookup"
  exit 2
fi
printf 'OK: %d of %d provided host key fingerprint(s) match known_hosts for %s\n' \
  "$matches" "$provided_count" "$lookup"
