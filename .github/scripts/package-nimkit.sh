#!/usr/bin/env bash
# Package the library with the bindings generated from this exact build. The
# library keeps its symbol table for crash backtraces. Its DWARF debug info
# ships in a separate symbols archive.
set -euo pipefail

platform=${1:?expected platform}
architecture=${2:?expected architecture}
package="nimkit-$platform-$architecture"
prefix=
case "$platform" in
  linux|freebsd) library=libmerenda_nimkit.so; format=tar.gz ;;
  macos) library=libmerenda_nimkit.dylib; format=zip ;;
  windows) library=libmerenda_nimkit.dll; format=zip; prefix=x86_64-w64-mingw32- ;;
  *) echo "Unsupported platform: $platform" >&2; exit 1 ;;
esac
test -s "build/$library"
test -s build/libmerenda_nimkit_bindings/merenda_nimkit_abi.nim
test -s build/libmerenda_nimkit_bindings/merenda_nimkit_terminal.nim

dist="$PWD/dist"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
stage="$scratch/$package"
symbols="$scratch/symbols"
mkdir -p "$dist" "$stage" "$symbols"
cp "build/$library" LICENSE "$stage/"
cp -R build/libmerenda_nimkit_bindings "$stage/"
git rev-parse HEAD > "$stage/merenda-revision"
printf '%s\n' "$PWD" > "$stage/build-source-path"
printf '%s\n' "${NIM_VERSION:?}" > "$stage/nim-version"
for repo in deps/*; do
  if [[ -d "$repo/.git" || -f "$repo/.git" ]]; then
    printf '%s %s\n' "${repo##*/}" "$(git -C "$repo" rev-parse HEAD)"
  fi
done | LC_ALL=C sort > "$stage/dependency-revisions"

binary="$stage/$library"
if [[ $platform == macos ]]; then
  if xcrun otool -L "$binary" | awk '
    NR > 1 && $1 ~ /\/lib(ssl|crypto)([.][0-9]+)*[.]dylib$/ { found = 1 }
    END { exit !found }'; then
    echo "The macOS NimKit release must not link an OpenSSL installation." >&2
    exit 1
  fi
  if ! grep -aFq /usr/lib/libssl.48.dylib "$binary"; then
    echo "The macOS NimKit release must load the system LibreSSL." >&2
    exit 1
  fi
  dsym="$symbols/$library.dSYM"
  xcrun dsymutil "$binary" -o "$dsym"
  if ! xcrun otool -l "$dsym/Contents/Resources/DWARF/$library" |
    awk '$1 == "sectname" && $2 == "__debug_info" { found = 1 } END { exit !found }'; then
    echo "Missing DWARF information in $dsym." >&2
    exit 1
  fi
  # Removing the debug map invalidates the linker's ad-hoc signature.
  xcrun strip -S "$binary"
  codesign --force --sign - "$binary"
  binary_uuid=$(xcrun dwarfdump --uuid "$binary" | awk '{ print $2 }')
  dsym_uuid=$(xcrun dwarfdump --uuid "$dsym" | awk '{ print $2 }')
  if [[ -z "$binary_uuid" || "$binary_uuid" != "$dsym_uuid" ]]; then
    echo "Library and dSYM UUIDs do not match." >&2
    exit 1
  fi
else
  debug="$symbols/$library.debug"
  "${prefix}objcopy" --only-keep-debug "$binary" "$debug"
  if ! "${prefix}objdump" -h "$debug" |
    awk '$2 == ".debug_info" && $3 !~ /^0+$/ { found = 1 } END { exit !found }'; then
    echo "Missing DWARF information in $debug." >&2
    exit 1
  fi
  "${prefix}objcopy" --strip-debug --add-gnu-debuglink="$debug" "$binary"
  if ! "${prefix}objdump" -h "$binary" | awk '
    $2 == ".debug_info" { debug = 1 }
    $2 == ".gnu_debuglink" { link = 1 }
    END { exit (debug || !link) }'; then
    echo "Failed to split debug information from $binary." >&2
    exit 1
  fi
fi

if [[ $format == zip ]]; then
  (cd "$stage" && zip -qry "$dist/$package.zip" .)
  (cd "$symbols" && zip -qry "$dist/$package-symbols.zip" .)
else
  tar -C "$stage" -czf "$dist/$package.tar.gz" .
  tar -C "$symbols" -czf "$dist/$package-symbols.tar.gz" .
fi
