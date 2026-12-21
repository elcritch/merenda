#!/usr/bin/env bash
# Package the library and the bindings generated from this exact build.
set -euo pipefail

platform=${1:?expected platform}
architecture=${2:?expected architecture}
case "$platform" in
  linux|freebsd) library=libmerenda_nimkit.so ;;
  macos) library=libmerenda_nimkit.dylib ;;
  windows) library=libmerenda_nimkit.dll ;;
  *) echo "Unsupported platform: $platform" >&2; exit 1 ;;
esac
test -s "build/$library"
test -s build/libmerenda_nimkit_bindings/merenda_nimkit_abi.nim
test -s build/libmerenda_nimkit_bindings/merenda_nimkit_terminal.nim

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp "build/$library" LICENSE "$stage/"
cp -R build/libmerenda_nimkit_bindings "$stage/"
git rev-parse HEAD > "$stage/merenda-revision"
printf '%s\n' "${NIM_VERSION:?}" > "$stage/nim-version"
for repo in deps/*; do
  if [[ -d "$repo/.git" || -f "$repo/.git" ]]; then
    printf '%s %s\n' "${repo##*/}" "$(git -C "$repo" rev-parse HEAD)"
  fi
done | LC_ALL=C sort > "$stage/dependency-revisions"
mkdir -p dist
COPYFILE_DISABLE=1 tar -C "$stage" -czf "dist/nimkit-$platform-$architecture.tar.gz" .
