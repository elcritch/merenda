#!/usr/bin/env bash
# Build exactly one release component with the same compiler as its library.
set -euo pipefail

compiler=(nim)
if [[ -n ${KOSMO_WINDOWS_RENDERER:-} ]]; then
  compiler=(/usr/lib/wine/wine64 nim.exe)
elif [[ $(uname -s) == FreeBSD && -n ${NIM_VERSION:-} ]]; then
  export PATH="$PWD/deps/nim-$NIM_VERSION/bin:/usr/local/bin:$PATH"
  export PKG_CONFIG_PATH="/usr/local/libdata/pkgconfig:/usr/local/share/pkgconfig:${PKG_CONFIG_PATH:-}"
fi

case ${1:?expected nimkit, kosmo, fixpoint or yoggy} in
  nimkit)
    mkdir -p build/release dist
    if [[ -n ${MERENDA_MACOS_ARCH:-} ]]; then
      # Binny loads the native dylib to read the layouts, even on the second build.
      test -s "${MERENDA_LAYOUT_LIBRARY:?}"
      # Only Binny's runtime object bypasses Nim's --passC architecture flags.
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
      export PATH="$shim:$PATH"
    fi
    if [[ ${KOSMO_WINDOWS_RENDERER:-} == software ]]; then
      compiler+=(-d:merenda.softwareRenderer)
    fi
    "${compiler[@]}" buildDynlib
    test -s build/libmerenda_nimkit_bindings/merenda_nimkit_terminal.nim
    ;;
  kosmo|fixpoint|yoggy)
    "${compiler[@]}" c -r --skipParentCfg --hints:off \
      --nimcache:deps/.nimcache/release-apps --out:build/install_local \
      packaging/install_local.nim release "$1"
    ;;
  *)
    echo "Unknown release component: $1" >&2
    exit 1
    ;;
esac
