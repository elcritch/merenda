#!/usr/bin/env bash
# Replace the official Windows Nim compiler with a faster build of the same
# version. The official one enables threads, and MinGW emulates each of the
# thread-local accesses that the compiler makes constantly. Without threads it
# generates the same C in about two thirds of the time. Run
# setup-windows-nimkit.sh and install the Linux Nim first.
set -euo pipefail

compiled="$RUNNER_TEMP/windows-nim/nim.exe"
if [[ ! -f "$compiled" ]]; then
  prefix=x86_64-w64-mingw32
  sudo apt-get install -y --no-install-recommends gcc-mingw-w64-x86-64-posix
  mkdir -p "$(dirname "$compiled")"
  cd "$(dirname "$(readlink -f "$(command -v nim)")")/.."
  (cd icons && "$prefix-windres" nim.rc -o nim_icon.o)
  nim c --skipParentCfg --os:windows --cpu:amd64 -d:mingw --threads:off -d:release \
    --gcc.exe:"$prefix-gcc-posix" --gcc.linkerexe:"$prefix-gcc-posix" --passL:-static \
    --hints:off --warnings:off --nimcache:"$RUNNER_TEMP/windows-nim-cache" \
    --out:"$compiled" compiler/nim.nim
fi
cp "$compiled" "$RUNNER_TEMP/windows/nim-${NIM_VERSION:?}/bin/nim.exe"
/usr/lib/wine/wine64 nim.exe --version
