#!/usr/bin/env bash
set -euo pipefail
case "${KOSMO_WINDOWS_RENDERER:?}" in
  standard) archive=kosmo-windows-amd64.zip ;;
  software) archive=kosmo-windows-amd64-software.zip ;;
  *) exit 1 ;;
esac

cd build/release
objdump=x86_64-w64-mingw32-objdump
"$objdump" -h kosmo.exe |
  awk '/\.debug_info/ { found = 1 } END { exit !found }'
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
zip -qr "../../dist/$archive" \
  kosmo.exe fixpoint.exe yoggy.exe libmerenda_nimkit.dll \
  FONT-LICENSES.md font-licenses text-library-licenses

# Test the extracted apps without the toolchain's DLLs on the Windows PATH.
smoke=$(mktemp -d)
trap 'rm -rf "$smoke"' EXIT
unzip -q "../../dist/$archive" -d "$smoke"
cd "$smoke"
export WINEPATH=""
version=$(/usr/lib/wine/wine64 ./kosmo.exe --version | tr -d '\r')
test "$version" = "${KOSMO_RELEASE_VERSION#v}"
/usr/lib/wine/wine64 ./yoggy.exe --version
