#!/usr/bin/env bash
# Report which firewall stacks are installed and their observable state:
# ufw, firewalld, nftables, and iptables. When run as root, nftables and
# iptables state reflects the live ruleset; otherwise systemd unit state is
# used where available. Exits 1 if ufw and firewalld are both active (two
# high-level managers).
#
# Usage: firewall-backend-report.sh [-h]
#   -h, --help    show this help
#
# Exit status: 0 inventory printed, 1 conflicting ufw+firewalld managers,
#              2 usage error, 3 no supported firewall tooling found.
set -Eeuo pipefail
IFS=$'\n\t'
export LC_ALL=C

SCRIPT=${0##*/}
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}
fail() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
  exit 2
}
have() {
  command -v "$1" >/dev/null 2>&1
}
unit_state() {
  local unit=$1 state
  if have systemctl && [[ -d /run/systemd/system ]]; then
    state=$(systemctl is-active "$unit" 2>/dev/null || true)
    case $state in
      active|inactive|failed|activating|deactivating) printf '%s' "$state" ;;
      *) printf 'unknown' ;;
    esac
  else
    printf 'unknown'
  fi
}

while (($#)); do
  case $1 in
    -h|--help)
      usage
      exit 0
      ;;
    *)
      fail "unknown option: $1"
      ;;
  esac
done

found_any=false
ufw_installed=false
ufw_state=n/a
ufw_note=''
if have ufw; then
  found_any=true
  ufw_installed=true
  set +e
  ufw_out=$(ufw status 2>&1)
  ufw_rc=$?
  set -e
  if ((ufw_rc == 0)) && [[ $ufw_out =~ ^Status:[[:space:]]*(active|inactive) ]]; then
    ufw_state=${BASH_REMATCH[1]}
  else
    ufw_state=unknown
    ufw_note="root needed to read status (ufw unit: $(unit_state ufw))"
  fi
fi

firewalld_installed=false
firewalld_state=n/a
firewalld_note=''
if have firewall-cmd; then
  found_any=true
  firewalld_installed=true
  set +e
  fwd_out=$(firewall-cmd --state 2>&1)
  fwd_rc=$?
  set -e
  if ((fwd_rc == 0)) && [[ ${fwd_out,,} == running ]]; then
    firewalld_state=running
  elif [[ ${fwd_out,,} == *not\ running* ]]; then
    firewalld_state=stopped
  else
    unit=$(unit_state firewalld)
    if [[ $unit == active ]]; then
      firewalld_state=running
      firewalld_note="state from systemd unit (firewall-cmd needs privileges)"
    else
      firewalld_state=unknown
      firewalld_note="cannot query firewalld (unit: $unit)"
    fi
  fi
fi

nft_installed=false
nft_state=n/a
nft_note=''
if have nft; then
  found_any=true
  nft_installed=true
  if ((EUID == 0)); then
    if nft_out=$(nft list ruleset 2>/dev/null); then
      if [[ -n ${nft_out//[[:space:]]/} ]]; then
        nft_state=active
        nft_note="ruleset loaded"
      else
        nft_state=inactive
        nft_note="empty ruleset"
      fi
    else
      nft_state=unknown
      nft_note="nft list ruleset failed"
    fi
  else
    unit=$(unit_state nftables)
    if [[ $unit == active || $unit == inactive || $unit == failed ]]; then
      nft_state=$unit
      nft_note="systemd unit state; run as root to inspect ruleset"
    else
      nft_state=unknown
      nft_note="run as root to inspect ruleset"
    fi
  fi
fi

iptables_installed=false
iptables_state=n/a
iptables_note=''
if have iptables; then
  found_any=true
  iptables_installed=true
  if ((EUID == 0)); then
    if ipt_out=$(iptables -w 2 -S 2>/dev/null); then
      if [[ $ipt_out == *$'\n-A '* || ${ipt_out:0:3} == '-A ' ]] ||
         [[ $ipt_out =~ ^-P[[:space:]]+(INPUT|FORWARD)[[:space:]]+(DROP|REJECT) ]]; then
        iptables_state=active
        iptables_note="custom rules or restrictive policy loaded"
      else
        iptables_state=inactive
        iptables_note="default ACCEPT policies, no rules"
      fi
    else
      iptables_state=unknown
      iptables_note="iptables -S failed"
    fi
  else
    unit=$(unit_state iptables)
    if [[ $unit == active || $unit == inactive || $unit == failed ]]; then
      iptables_state=$unit
      iptables_note="systemd unit state; run as root to inspect ruleset"
    else
      iptables_state=unknown
      iptables_note="run as root to inspect ruleset"
    fi
  fi
fi

$found_any || { printf '%s: no supported firewall tooling found (ufw, firewalld, nftables, iptables)\n' "$SCRIPT" >&2; exit 3; }

printf '%-11s %-10s %-9s %s\n' MANAGER INSTALLED STATE NOTES
printf '%-11s %-10s %-9s %s\n' ufw "$($ufw_installed && echo yes || echo no)" "$ufw_state" "${ufw_note:--}"
printf '%-11s %-10s %-9s %s\n' firewalld "$($firewalld_installed && echo yes || echo no)" "$firewalld_state" "${firewalld_note:--}"
printf '%-11s %-10s %-9s %s\n' nftables "$($nft_installed && echo yes || echo no)" "$nft_state" "${nft_note:--}"
printf '%-11s %-10s %-9s %s\n' iptables "$($iptables_installed && echo yes || echo no)" "$iptables_state" "${iptables_note:--}"

if [[ $ufw_state == active && $firewalld_state == running ]]; then
  printf 'WARNING: both ufw and firewalld are active; choose one high-level manager to avoid conflicting rules\n'
  exit 1
fi
printf 'OK: no conflicting ufw/firewalld managers detected\n'
