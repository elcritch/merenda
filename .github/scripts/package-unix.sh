#!/usr/bin/env bash
# Check the files from the same directory layout users get after extraction.
set -euo pipefail

archive="dist/kosmo-${1:?expected linux or freebsd}-${2:?expected amd64 or arm64}.tar.gz"
stage=build/release
case "$2" in
  amd64) arch='ELF 64-bit.*x86-64' ;;
  arm64) arch='ELF 64-bit.*ARM aarch64' ;;
  *) exit 1 ;;
esac
for file in kosmo fixpoint yoggy libmerenda_nimkit.so; do
  file -b "$stage/$file" | grep -E "$arch"
  libraries=$(ldd "$stage/$file")
  if grep -qi 'not found' <<< "$libraries"; then
    echo "$libraries" >&2
    exit 1
  fi
done
readelf --sections "$stage/kosmo" |
  awk '/\.debug_info/ { found = 1 } END { exit !found }'
nm "$stage/kosmo" |
  awk '$NF == "backtrace_create_state" { found = 1 } END { exit !found }'
tar -czf "$archive" -C "$stage" \
  kosmo fixpoint yoggy libmerenda_nimkit.so fixpoint-icon.png yoggy-icon.png \
  FONT-LICENSES.md font-licenses text-library-licenses

smoke=$(mktemp -d)
trap 'rm -rf "$smoke"' EXIT
tar -xzf "$archive" -C "$smoke"
test "$("$smoke/kosmo" --version)" = "${KOSMO_RELEASE_VERSION#v}"
"$smoke/kosmo" --help
"$smoke/yoggy" --version
