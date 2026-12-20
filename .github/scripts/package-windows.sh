#!/usr/bin/env bash
set -euo pipefail
case "${KOSMO_WINDOWS_RENDERER:?}" in
  standard) package=kosmo-windows-amd64 ;;
  software) package=kosmo-windows-amd64-software ;;
  *) exit 1 ;;
esac

archive="$PWD/dist/$package.zip"
symbols_archive="$PWD/dist/$package-symbols.zip"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
# shellcheck source=.github/scripts/split-debug-symbols.sh
source .github/scripts/split-debug-symbols.sh

cd build/release
objdump=x86_64-w64-mingw32-objdump
split_debug_symbols x86_64-w64-mingw32- "$scratch/symbols" kosmo.exe fixpoint.exe yoggy.exe
(cd "$scratch/symbols" && zip -q "$symbols_archive" kosmo.exe.debug fixpoint.exe.debug yoggy.exe.debug)
x86_64-w64-mingw32-nm kosmo.exe |
  awk '$NF == "backtrace_create_state" { found = 1 } END { exit !found }'
for binary in kosmo.exe fixpoint.exe yoggy.exe libmerenda_nimkit.dll; do
  "$objdump" -f "$binary" | grep 'file format pei-x86-64'
  imports=$("$objdump" -p "$binary" | awk '/DLL Name:/')
  if grep -Ei 'DLL Name: *(libgcc_s[^ ]*|libstdc\+\+-6|libwinpthread-1)\.dll' <<< "$imports"; then
    echo "$binary must link the MinGW runtimes statically." >&2
    exit 1
  fi
done
zip -qr "$archive" \
  kosmo.exe fixpoint.exe yoggy.exe libmerenda_nimkit.dll \
  FONT-LICENSES.md font-licenses text-library-licenses

# Test the extracted apps without the toolchain's DLLs on the Windows PATH.
smoke="$scratch/extracted"
unzip -q "$archive" -d "$smoke"
cd "$smoke"
export WINEPATH=""
version=$(/usr/lib/wine/wine64 ./kosmo.exe --version | tr -d '\r')
test "$version" = "${KOSMO_RELEASE_VERSION#v}"
/usr/lib/wine/wine64 ./yoggy.exe --version
