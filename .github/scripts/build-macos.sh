#!/usr/bin/env bash
# The second architecture reads layout probes from the native archive.
set -euo pipefail

native_arch=$(uname -m)
case "$native_arch" in
  arm64) native_cpu=arm64; other_arch=x86_64 ;;
  x86_64) native_cpu=amd64; other_arch=arm64 ;;
  *) echo "Unsupported macOS architecture: $native_arch" >&2; exit 1 ;;
esac
case ${1:?expected native or cross} in
  native) arch="$native_arch" ;;
  cross)
    arch="$other_arch"
    export MERENDA_MACOS_ARCH="$arch"
    export MERENDA_LAYOUT_LIBRARY="$RUNNER_TEMP/kosmo-macos-$native_cpu/libmerenda_nimkit.dylib"
    ;;
  *) echo "Unknown Mac build: $1" >&2; exit 1 ;;
esac
if [[ ${2:?expected a release component or package} != package ]]; then
  exec bash .github/scripts/build-release-apps.sh "$2"
fi

cpu=${arch/x86_64/amd64}
package="kosmo-macos-$cpu"
stage="$RUNNER_TEMP/$package"
app="$stage/Kosmo.app/Contents"
symbols=$(mktemp -d)
trap 'rm -rf "$symbols"' EXIT
version="${KOSMO_RELEASE_VERSION#v}"
mkdir -p "$app/MacOS" "$app/Frameworks" "$app/Resources/text-library-licenses"
mv build/release/{Fixpoint.app,Yoggy.app} "$stage/"
mv build/release/kosmo "$app/MacOS/"
mv build/release/kosmo-remote "$stage/"
cp build/libmerenda_nimkit.dylib "$stage/"
cp build/libmerenda_nimkit.dylib "$app/Frameworks/"
cp packaging/macos/Info.plist "$app/Info.plist"
cp packaging/macos/Kosmo.icns data/FONT-LICENSES.md "$app/Resources/"
cp -R data/font-licenses "$app/Resources/font-licenses"
cp deps/harfnim/LICENSE "$app/Resources/text-library-licenses/harfnim.txt"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$app/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $GITHUB_RUN_NUMBER" "$app/Info.plist"
plutil -lint "$app/Info.plist"

for binary in "$app/MacOS/kosmo" \
  "$stage/Fixpoint.app/Contents/MacOS/fixpoint" \
  "$stage/Yoggy.app/Contents/MacOS/yoggy"; do
  dsym="$symbols/${binary##*/}.dSYM"
  xcrun dsymutil "$binary" -o "$dsym"
  if ! xcrun otool -l "$dsym/Contents/Resources/DWARF/${binary##*/}" |
    awk '$1 == "sectname" && $2 == "__debug_info" { found = 1 } END { exit !found }'; then
    echo "Missing DWARF information in $dsym." >&2
    exit 1
  fi
  # Remove the debug map before the final code signature.
  xcrun strip -S "$binary"
  binary_uuid=$(xcrun dwarfdump --uuid "$binary" | awk '{ print $2 }')
  dsym_uuid=$(xcrun dwarfdump --uuid "$dsym" | awk '{ print $2 }')
  if [[ -z "$binary_uuid" || "$binary_uuid" != "$dsym_uuid" ]]; then
    echo "Binary and dSYM UUIDs do not match for $binary." >&2
    exit 1
  fi
done
nm "$app/MacOS/kosmo" |
  awk '$NF == "_backtrace_create_state" { found = 1 } END { exit !found }'
for binary in "$stage/kosmo-remote" "$stage"/*.app/Contents/MacOS/* "$stage"/*.app/Contents/Frameworks/*.dylib "$stage"/*.dylib; do
  if [[ -f $binary ]]; then
    xcrun lipo "$binary" -verify_arch "$arch"
  fi
done

if [[ $NOTARIZE_MACOS == true ]]; then
  for item in "$stage/kosmo-remote" "$stage"/*.dylib "$stage"/*.app/Contents/Frameworks/*.dylib "$stage"/*.app; do
    codesign --force --options runtime --timestamp --sign "$KOSMO_SIGNING_IDENTITY" "$item"
    codesign --verify --deep --strict --verbose=2 "$item"
  done
else
  codesign --force --sign - "$stage/kosmo-remote"
  codesign --force --sign - "$stage/libmerenda_nimkit.dylib"
  codesign --force --sign - "$app/Frameworks/libmerenda_nimkit.dylib"
  codesign --force --options runtime --sign - \
    --entitlements packaging/macos/debug.entitlements "$stage/Kosmo.app"
  for item in "$stage"/{Fixpoint,Yoggy}.app; do
    codesign --force --sign - "$item"
    codesign --verify --deep --strict --verbose=2 "$item"
  done
  codesign --verify --deep --strict --verbose=2 "$stage/Kosmo.app"
  entitlements=$(codesign --display --entitlements - --xml "$stage/Kosmo.app" 2>/dev/null)
  if [[ $(plutil -extract 'com\.apple\.security\.get-task-allow' raw -o - - <<< "$entitlements") != true ]]; then
    echo 'Kosmo is missing the debugger attachment entitlement.' >&2
    exit 1
  fi
fi
if [[ $arch == "$native_arch" ]]; then
  test "$("$app/MacOS/kosmo" --version)" = "$version"
  "$app/MacOS/kosmo" --help
  "$stage/Yoggy.app/Contents/MacOS/yoggy" --version
fi
ditto -c -k --sequesterRsrc "$stage" "dist/$package.zip"
ditto -c -k --sequesterRsrc "$symbols" "dist/$package-symbols.zip"
if [[ $arch == "$native_arch" ]]; then
  bash .github/scripts/test-remote-install.sh "dist/$package.zip" "$stage/kosmo-remote"
fi
