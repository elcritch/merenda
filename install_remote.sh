#!/bin/sh
# Standalone installer for the machine that runs the agent clients.
set -eu

fail() {
  echo "install_remote.sh: $*" >&2
  exit 1
}

case "${1:-}" in
  -h|--help)
    echo 'Usage: [KOSMO_VERSION=vX.Y.Z] [KOSMO_INSTALL_DIR=DIR] sh install_remote.sh'
    exit 0 ;;
esac
[ "$#" -eq 0 ] || fail "unexpected argument: $1"

platform=$(uname -s)
machine=$(uname -m)
case "$platform:$machine" in
  Linux:x86_64|Linux:amd64) archive=kosmo-linux-amd64.tar.gz ;;
  Linux:arm64|Linux:aarch64) archive=kosmo-linux-arm64.tar.gz ;;
  Darwin:x86_64|Darwin:amd64) archive=kosmo-macos-amd64.zip ;;
  Darwin:arm64|Darwin:aarch64) archive=kosmo-macos-arm64.zip ;;
  FreeBSD:amd64|FreeBSD:x86_64) archive=kosmo-freebsd-amd64.tar.gz ;;
  *) fail "no kosmo-remote release for $platform/$machine" ;;
esac

repo=${KOSMO_GITHUB_REPO:-elcritch/merenda}
base=${KOSMO_RELEASE_BASE_URL:-}
if [ -z "$base" ]; then
  if [ -n "${KOSMO_VERSION:-}" ]; then
    base="https://github.com/$repo/releases/download/$KOSMO_VERSION"
  else
    base="https://github.com/$repo/releases/latest/download"
  fi
fi

download() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 "$base/$1" -o "$scratch/$1"
  elif command -v fetch >/dev/null 2>&1; then
    fetch -q -o "$scratch/$1" "$base/$1"
  else
    fail "curl or fetch is required"
  fi
}

destination=${KOSMO_INSTALL_DIR:-"$HOME/.local/bin"}
target="$destination/kosmo-remote"
[ ! -d "$target" ] || fail "cannot replace directory: $target"
scratch=$(mktemp -d "${KOSMO_TMP_ROOT:-${TMPDIR:-/tmp}}/kosmo-remote.XXXXXXXX")
staged=''
cleanup() {
  if [ -n "$staged" ]; then rm -f "$staged"; fi
  rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

download SHA256SUMS.txt
expected=$(awk -v file="$archive" '$2 == file || $2 == "*" file { print $1; exit }' "$scratch/SHA256SUMS.txt")
[ -n "$expected" ] || fail "missing checksum for $archive"
echo "Downloading $archive" >&2
download "$archive"
if command -v sha256sum >/dev/null 2>&1; then
  digest=$(sha256sum < "$scratch/$archive")
elif command -v sha256 >/dev/null 2>&1; then
  digest=$(sha256 -q "$scratch/$archive")
else
  digest=$(shasum -a 256 < "$scratch/$archive")
fi
[ "${digest%% *}" = "$expected" ] || fail "checksum verification failed for $archive"

# Stage beside the destination so upgrading an active helper is atomic.
mkdir -p "$destination"
staged=$(mktemp "$destination/.kosmo-remote.XXXXXXXX")
case "$archive" in
  *.zip) unzip -p "$scratch/$archive" kosmo-remote > "$staged" ;;
  *.tar.gz) tar -xOzf "$scratch/$archive" kosmo-remote > "$staged" ;;
esac
[ -s "$staged" ] || fail "missing kosmo-remote in $archive"
chmod 755 "$staged"
mv -f "$staged" "$target"
staged=''
echo "Installed $target" >&2
