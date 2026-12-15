#!/usr/bin/env bash
# Build the two shared-library clients with the same compiler as NimKit.
set -euo pipefail

platform=$(uname -s)
if [[ $platform == FreeBSD ]]; then
  # The FreeBSD package used for Kosmo can lag behind the BIF tools.
  (
    cd deps
    curl -fsSLO --retry 3 https://nim-lang.org/download/nim-2.4.2.tar.xz
    sha256 -c b28bf4da1fce46dba9d16685c981b3d5e98de8db1b60d66f279b0bd2af2d8211 nim-2.4.2.tar.xz
    tar -xf nim-2.4.2.tar.xz
    cd nim-2.4.2
    sh build.sh
    # The bootstrap compiler accepts --genBif but omits the metadata Binny reads.
    mv bin/nim bin/nim-bootstrap
    bin/nim-bootstrap c --skipParentCfg -d:release --out:bin/nim compiler/nim.nim
    for tool in nifler nifmake; do
      bin/nim c --skipParentCfg -d:release --out:"bin/$tool" "dist/nimony/src/$tool/$tool.nim"
    done
  )
elif [[ $platform != Darwin || ${MACOS_ARCH:?} == "$(uname -m)" ]]; then
  # Use the Atlas installed by CI ahead of the older copy bundled with Nim.
  PATH="$HOME/.local/bin:$PATH" atlas env 2.4.2 --binary
fi
export PATH="$PWD/deps/nim-2.4.2/bin:$PATH"
nim --version

if [[ $platform == Darwin && ${MACOS_ARCH:?} != "$(uname -m)" ]]; then
  # Binny reads layouts from the library staged during the native build.
  test -s "${MERENDA_LAYOUT_LIBRARY:?}"
  export MERENDA_MACOS_ARCH="$MACOS_ARCH"

  # Binny invokes clang directly for its runtime object, without Nim's
  # --passC flags. Only that object needs the override. Host tools stay native.
  shim=$(mktemp -d)
  trap 'rm -rf "$shim"' EXIT
  cat > "$shim/clang" <<'CLANG'
#!/bin/bash
if [[ $1 == -c && $2 == -fPIC && $3 == */runtime.c ]]; then
  exec /usr/bin/clang -arch "$MERENDA_MACOS_ARCH" "$@"
fi
exec /usr/bin/clang "$@"
CLANG
  chmod +x "$shim/clang"
  PATH="$shim:$PATH" nim buildDynlib
elif [[ ${KOSMO_WINDOWS_RENDERER:-} == software ]]; then
  nim -d:merenda.softwareRenderer buildDynlib
else
  nim buildDynlib
fi
if [[ $platform == Darwin ]] && ! command -v magick && ! python3 -c 'import PIL'; then
  brew install imagemagick
fi
nim c -r --skipParentCfg --hints:off --nimcache:deps/.nimcache/release-apps \
  --out:build/install_local packaging/install_local.nim release

case $platform in
  Darwin)
    cp build/libmerenda_nimkit.dylib build/release/
    for binary in build/release/*.app/Contents/MacOS/* build/release/*.app/Contents/Frameworks/*.dylib build/release/*.dylib; do
      xcrun lipo "$binary" -verify_arch "$MACOS_ARCH"
    done
    ;;
  MINGW*|MSYS*)
    test -s build/release/fixpoint.exe
    test -s build/release/libmerenda_nimkit.dll
    build/release/yoggy.exe --version
    ;;
  *)
    test -x build/release/fixpoint
    test -s build/release/libmerenda_nimkit.so
    build/release/yoggy --version
    ;;
esac
