#!/usr/bin/env bash
# Build the native archive first so the cross-build can reuse its NimKit layout probes.
set -euo pipefail

native_arch=$(uname -m)
case "$native_arch" in
  arm64) other_arch=x86_64 ;;
  x86_64) other_arch=arm64 ;;
  *) echo "Unsupported macOS architecture: $native_arch" >&2; exit 1 ;;
esac

version="${KOSMO_RELEASE_VERSION#v}"
revision="${GITHUB_SHA:0:12}"
template="$RUNNER_TEMP/Kosmo.app"
iconset_path="$RUNNER_TEMP/Kosmo.iconset"

mkdir -p \
  "$template/Contents/MacOS" \
  "$template/Contents/Resources/text-library-licenses" \
  "$iconset_path" \
  dist
cp packaging/macos/Info.plist "$template/Contents/Info.plist"
cp data/FONT-LICENSES.md \
  "$template/Contents/Resources/FONT-LICENSES.md"
cp -R data/font-licenses "$template/Contents/Resources/font-licenses"
cp deps/harfnim/LICENSE "$template/Contents/Resources/text-library-licenses/harfnim.txt"
/usr/libexec/PlistBuddy \
  -c "Set :CFBundleShortVersionString $version" \
  "$template/Contents/Info.plist"
/usr/libexec/PlistBuddy \
  -c "Set :CFBundleVersion $GITHUB_RUN_NUMBER" \
  "$template/Contents/Info.plist"

for size in 16 32 128 256 512; do
  retina_size=$((size * 2))
  sips -z "$size" "$size" data/kosmo-icon.png \
    --out "$iconset_path/icon_${size}x${size}.png" >/dev/null
  sips -z "$retina_size" "$retina_size" data/kosmo-icon.png \
    --out "$iconset_path/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset_path" \
  -o "$template/Contents/Resources/Kosmo.icns"

for arch in "$native_arch" "$other_arch"; do
  cpu=$arch
  if [[ $arch == x86_64 ]]; then
    cpu=amd64
  fi
  package="kosmo-macos-$cpu"
  stage="$RUNNER_TEMP/$package"
  app_path="$stage/Kosmo.app"
  dsym_path="$app_path/Contents/MacOS/kosmo.dSYM"

  echo "::group::Build $package"
  mkdir -p "$stage"
  ditto "$template" "$app_path"
  nim c \
    --cpu:"$cpu" \
    --passC:"-arch $arch" \
    --passL:"-arch $arch" \
    --nimcache:"deps/.nimcache/kosmo-$cpu" \
    --opt:size \
    --debugger:native \
    --lineTrace:off \
    --stackTrace:off \
    -d:nimStackTraceOverride \
    -d:moe.embedded \
    -d:KosmoVersion="$version" \
    -d:KosmoGitHashOverride="$revision" \
    --out:"$app_path/Contents/MacOS/kosmo" \
    src/merenda/kosmo/kosmo.nim
  xcrun dsymutil \
    "$app_path/Contents/MacOS/kosmo" \
    -o "$dsym_path"
  binary_uuid="$(
    xcrun dwarfdump --uuid "$app_path/Contents/MacOS/kosmo" |
      awk '{ print $2 }'
  )"
  dsym_uuid="$(
    xcrun dwarfdump --uuid "$dsym_path" |
      awk '{ print $2 }'
  )"
  if [[ -z "$binary_uuid" || "$binary_uuid" != "$dsym_uuid" ]]; then
    echo 'Kosmo binary and bundled dSYM UUIDs do not match.' >&2
    exit 1
  fi
  nm "$app_path/Contents/MacOS/kosmo" |
    awk '$NF == "_backtrace_create_state" { found = 1 } END { exit !found }'
  xcrun lipo "$app_path/Contents/MacOS/kosmo" -verify_arch "$arch"
  plutil -lint "$app_path/Contents/Info.plist"

  MACOS_ARCH="$arch" bash .github/scripts/build-release-apps.sh
  mv build/release/{Fixpoint.app,Yoggy.app,libmerenda_nimkit.dylib} "$stage/"
  if [[ $arch == "$native_arch" ]]; then
    "$app_path/Contents/MacOS/kosmo" --help
  fi
  echo "::endgroup::"

  echo "::group::Sign and package $package"
  if [[ $NOTARIZE_MACOS == true ]]; then
    for item in "$stage"/*.dylib "$stage"/*.app/Contents/Frameworks/*.dylib "$stage"/*.app; do
      codesign --force --options runtime --timestamp --sign "$KOSMO_SIGNING_IDENTITY" "$item"
      codesign --verify --deep --strict --verbose=2 "$item"
    done
  else
    codesign --force --sign - "$stage"/libmerenda_nimkit.dylib
    codesign \
      --force \
      --options runtime \
      --sign - \
      --entitlements packaging/macos/debug.entitlements \
      "$app_path"
    codesign --verify --deep --strict --verbose=2 "$app_path"
    entitlements="$(
      codesign --display --entitlements - --xml "$app_path" 2>/dev/null
    )"
    if [[ "$(
      plutil \
        -extract 'com\.apple\.security\.get-task-allow' \
        raw \
        -o - \
        - <<< "$entitlements"
    )" != true ]]; then
      echo 'Kosmo is missing the debugger attachment entitlement.' >&2
      exit 1
    fi
  fi
  if [[ $arch == "$native_arch" ]]; then
    "$app_path/Contents/MacOS/kosmo" --help
    "$stage/Yoggy.app/Contents/MacOS/yoggy" --version
    export MERENDA_LAYOUT_LIBRARY="$stage/libmerenda_nimkit.dylib"
  fi
  ditto -c -k --sequesterRsrc "$stage" "dist/$package.zip"
  echo "::endgroup::"
done
