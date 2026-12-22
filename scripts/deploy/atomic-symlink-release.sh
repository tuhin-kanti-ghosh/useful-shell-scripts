#!/usr/bin/env bash
# Install a staged directory as releases/NAME and atomically switch the
# "current" symlink to it. The previous target is recorded in "previous" so
# rollback-symlink-release.sh can switch back without guessing.
#
# Usage: atomic-symlink-release.sh --source DIR --release-root DIR [options]
#   -s, --source DIR         staged release directory (required)
#   -r, --release-root DIR   existing directory for releases/ and current (required)
#   -n, --name NAME          release name (default: UTC timestamp)
#   -k, --keep N             keep N newest releases after switching (default: 5)
#       --apply              copy files and switch links; default dry run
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

source_dir=''
release_root=''
name=''
keep=5
apply=false

while (($#)); do
  case $1 in
    -s|--source)
      (($# >= 2)) || die "missing value for $1"
      source_dir=$2
      shift 2
      ;;
    -r|--release-root)
      (($# >= 2)) || die "missing value for $1"
      release_root=$2
      shift 2
      ;;
    -n|--name)
      (($# >= 2)) || die "missing value for $1"
      name=$2
      shift 2
      ;;
    -k|--keep)
      (($# >= 2)) || die "missing value for $1"
      keep=$2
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

[[ -n $source_dir ]] || die "--source is required"
[[ -n $release_root ]] || die "--release-root is required"
[[ -d $source_dir ]] || die "source directory not found: $source_dir"
[[ -d $release_root ]] || die "release root not found: $release_root"
[[ $keep =~ ^[1-9][0-9]*$ ]] || die "--keep must be a positive integer"

require_cmd realpath
require_cmd flock
require_cmd ln
require_cmd mv
require_cmd cp
require_cmd find
require_cmd sort

source_dir=$(realpath -e -- "$source_dir")
release_root=$(realpath -e -- "$release_root")
case "$release_root/" in
  "$source_dir/"*) die "release root must not be inside source" ;;
esac

if [[ -z $name ]]; then
  name=$(date -u +%Y%m%dT%H%M%SZ)
fi
[[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "release name may only contain letters, digits, dot, underscore, dash"
[[ $name != .* && $name != *..* ]] || die "release name must not contain '..' or start with '.'"

releases_dir="$release_root/releases"
target="$releases_dir/$name"
current_link="$release_root/current"
previous_link="$release_root/previous"

[[ ! -e $target && ! -L $target ]] || die "release already exists: $name"
[[ ! -e $current_link || -L $current_link ]] || die "$current_link exists and is not a symlink"
[[ ! -e $previous_link || -L $previous_link ]] || die "$previous_link exists and is not a symlink"

old_target=''
if [[ -L $current_link ]]; then
  old_target=$(readlink -- "$current_link" || true)
fi

if ! $apply; then
  printf 'dry run: would install %s -> %s\n' "$source_dir" "$target"
  printf 'dry run: would switch %s' "$current_link"
  [[ -n $old_target ]] && printf ' from %s' "$old_target"
  printf ' to releases/%s\n' "$name"
  exit 0
fi

require_cmd install
install -d -m 0755 -- "$releases_dir" || fail "cannot create $releases_dir"

lock_file="$release_root/.deploy.lock"
exec 9>"$lock_file"
flock -n 9 || fail "another deployment is holding $lock_file"

incoming="$releases_dir/.incoming-${name}.$$"
cleanup() {
  rm -rf -- "$incoming"
}
trap cleanup EXIT

mkdir -- "$incoming" || fail "cannot create staging directory"
cp -a -- "$source_dir/." "$incoming/" || fail "copying release files failed"
mv -- "$incoming" "$target" || fail "cannot move release into place"
touch -- "$target" || fail "cannot update release timestamp"
trap - EXIT

tmp_current="$release_root/.current.$$"
ln -s -- "releases/$name" "$tmp_current" || fail "cannot create new current symlink"
mv -Tf -- "$tmp_current" "$current_link" || fail "cannot switch current symlink"

if [[ -n $old_target ]]; then
  tmp_previous="$release_root/.previous.$$"
  ln -s -- "$old_target" "$tmp_previous" || fail "cannot create previous symlink"
  mv -Tf -- "$tmp_previous" "$previous_link" || fail "cannot update previous symlink"
fi

mapfile -t releases < <(
  find "$releases_dir" -mindepth 1 -maxdepth 1 -type d -printf '%T@\t%p\n' |
    sort -rn |
    cut -f2-
)
current_resolved=$(readlink -f -- "$current_link" 2>/dev/null || true)
if ((${#releases[@]} > keep)); then
  for old in "${releases[@]:keep}"; do
    [[ $old == "$current_resolved" ]] && continue
    log "removing old release: $old"
    rm -rf -- "$old"
  done
fi

log "release $name is now current"
printf 'current -> releases/%s\n' "$name"
