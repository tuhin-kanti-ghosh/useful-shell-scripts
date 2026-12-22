#!/usr/bin/env bash
# Switch the release "current" symlink to another installed release. The
# default target is the release recorded in the "previous" symlink by
# atomic-symlink-release.sh.
#
# Usage: rollback-symlink-release.sh --release-root DIR [options]
#   -r, --release-root DIR   release root containing current and releases/ (required)
#   -t, --to NAME            release name to switch to (default: previous target)
#       --apply              switch the symlink; default dry run
#   -h, --help               show this help
#
# Exit status: 0 success, 1 runtime failure, 2 usage or configuration error.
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
log() {
  printf '%s: %s\n' "$SCRIPT" "$*" >&2
}
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

release_root=''
target_name=''
apply=false

while (($#)); do
  case $1 in
    -r|--release-root)
      (($# >= 2)) || die "missing value for $1"
      release_root=$2
      shift 2
      ;;
    -t|--to)
      (($# >= 2)) || die "missing value for $1"
      target_name=$2
      shift 2
      ;;
    --apply)
      apply=true
      shift
      ;;
    --dry-run)
      apply=false
      shift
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

[[ -n $release_root ]] || die "--release-root is required"
[[ -d $release_root ]] || die "release root not found: $release_root"
require_cmd realpath
require_cmd flock
require_cmd ln
require_cmd mv

release_root=$(realpath -e -- "$release_root")
releases_dir="$release_root/releases"
current_link="$release_root/current"
previous_link="$release_root/previous"
[[ -L $current_link ]] || die "current symlink not found: $current_link"
[[ ! -e $previous_link || -L $previous_link ]] || die "$previous_link exists and is not a symlink"

current_target=$(readlink -- "$current_link") || fail "cannot read current symlink"
current_name=${current_target##*/}

if [[ -z $target_name && -L $previous_link ]]; then
  previous_target=$(readlink -- "$previous_link") || fail "cannot read previous symlink"
  target_name=${previous_target##*/}
fi
[[ -n $target_name ]] || die "no previous release recorded; pass --to NAME"
[[ $target_name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid release name: $target_name"
[[ $target_name != *..* ]] || die "invalid release name: $target_name"
target_dir="$releases_dir/$target_name"
[[ -d $target_dir ]] || die "release not found: $target_name"

if [[ $target_name == "$current_name" ]]; then
  printf 'already current: %s\n' "$target_name"
  exit 0
fi

if ! $apply; then
  printf 'dry run: would switch current from %s to %s\n' "$current_name" "$target_name"
  exit 0
fi

lock_file="$release_root/.deploy.lock"
exec 9>"$lock_file"
flock -n 9 || fail "another deployment is holding $lock_file"

tmp_current="$release_root/.current.$$"
ln -s -- "releases/$target_name" "$tmp_current" || fail "cannot create new current symlink"
mv -Tf -- "$tmp_current" "$current_link" || fail "cannot switch current symlink"

tmp_previous="$release_root/.previous.$$"
ln -s -- "releases/$current_name" "$tmp_previous" || fail "cannot create previous symlink"
mv -Tf -- "$tmp_previous" "$previous_link" || fail "cannot update previous symlink"

log "rolled back current from $current_name to $target_name"
printf 'current -> releases/%s\n' "$target_name"
