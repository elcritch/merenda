#!/bin/bash

set -euo pipefail

if [[ "$(uname -s)" != Darwin ]]; then
  echo 'install-local.sh: a macOS host is required' >&2
  exit 1
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

build_root="$repo_root/build/kosmo"
built_app="$build_root/Kosmo.app"

require_commands() {
  for required_command in "$@"; do
    if ! command -v "$required_command" >/dev/null 2>&1; then
      echo "install-local.sh: missing required command: $required_command" >&2
      exit 1
    fi
  done
}

build_bundle() (
  require_commands nim git awk sips iconutil xcrun nm plutil codesign
  version="$(awk -F '"' '/^version[[:space:]]*=/ { print $2; exit }' merenda.nimble)"
  if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    echo "install-local.sh: invalid macOS bundle version: $version" >&2
    exit 1
  fi
  revision="$(git rev-parse --short=12 HEAD)"
  build_number="$(date -u '+%Y%m%d%H%M%S')"

  staged_build="$build_root/.bundle"
  app_path="$staged_build/Kosmo.app"
  iconset_path="$staged_build/Kosmo.iconset"
  rm -rf "$staged_build"
  trap 'rm -rf "$staged_build"' EXIT

  mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources/text-library-licenses" "$iconset_path"
  cp packaging/macos/Info.plist "$app_path/Contents/Info.plist"
  cp data/FONT-LICENSES.md "$app_path/Contents/Resources/FONT-LICENSES.md"
  cp -R data/font-licenses "$app_path/Contents/Resources/font-licenses"
  cp deps/harfnim/LICENSE "$app_path/Contents/Resources/text-library-licenses/harfnim.txt"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" \
    "$app_path/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_number" \
    "$app_path/Contents/Info.plist"

  for size in 16 32 128 256 512; do
    retina_size=$((size * 2))
    sips -z "$size" "$size" data/kosmo-icon.png \
      --out "$iconset_path/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina_size" "$retina_size" data/kosmo-icon.png \
      --out "$iconset_path/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$iconset_path" -o "$app_path/Contents/Resources/Kosmo.icns"

  echo "install-local.sh: building Kosmo.app $version ($revision)"
  # Keep C objects for this deployment target separate from general builds.
  local flags=(--nimcache:deps/.nimcache/kosmo-local/)
  if [[ "$nimkit_dynlib" == 1 ]]; then
    local frameworks="$app_path/Contents/Frameworks"
    mkdir -p "$frameworks"
    cp build/libmerenda_nimkit.dylib "$frameworks/"
    codesign --force --sign - "$frameworks/libmerenda_nimkit.dylib"
    flags+=(-d:merenda.nimkitDynlib
            -d:nativeLibrary=@executable_path/../Frameworks/libmerenda_nimkit.dylib)
  fi
  export MACOSX_DEPLOYMENT_TARGET=13.0
  SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
  CC="$(xcrun --find clang)"
  CXX="$(xcrun --find clang++)"
  export SDKROOT CC CXX
  nim c "${flags[@]}" \
    --passC:-mmacosx-version-min=13.0 \
    --passL:-mmacosx-version-min=13.0 \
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
  xcrun dsymutil "$app_path/Contents/MacOS/kosmo" \
    -o "$app_path/Contents/MacOS/kosmo.dSYM"
  binary_uuid="$(xcrun dwarfdump --uuid "$app_path/Contents/MacOS/kosmo" | awk '{ print $2 }')"
  dsym_uuid="$(xcrun dwarfdump --uuid "$app_path/Contents/MacOS/kosmo.dSYM" | awk '{ print $2 }')"
  if [[ -z "$binary_uuid" || "$binary_uuid" != "$dsym_uuid" ]]; then
    echo 'install-local.sh: Kosmo binary and dSYM UUIDs do not match' >&2
    exit 1
  fi
  nm "$app_path/Contents/MacOS/kosmo" |
    awk '$NF == "_backtrace_create_state" { found = 1 } END { exit !found }'
  "$app_path/Contents/MacOS/kosmo" --help >/dev/null
  plutil -lint "$app_path/Contents/Info.plist"
  codesign --force --options runtime --sign - \
    --entitlements packaging/macos/debug.entitlements "$app_path"
  codesign --verify --deep --strict "$app_path"
  "$app_path/Contents/MacOS/kosmo" --help >/dev/null

  rm -rf "$built_app"
  mv "$app_path" "$built_app"
  echo "install-local.sh: built $built_app"
)

action=""
skip_atlas=0
nimkit_dynlib=0
for arg in "$@"; do
  case "$arg" in
    --skip-atlas) skip_atlas=1 ;;
    --nimkit-dynlib) nimkit_dynlib=1 ;;
    build|install)
      if [[ -n "$action" ]]; then
        echo 'install-local.sh: choose only one action' >&2
        exit 1
      fi
      action="$arg"
      ;;
    *)
      echo 'Usage: install-local.sh [build|install] [--skip-atlas]' >&2
      exit 1
      ;;
  esac
done

case "$action" in
  build)
    build_bundle
    exit 0
    ;;
  install) ;;
  "")
    if [[ "$skip_atlas" == 0 ]]; then
      require_commands atlas
      if ! atlas install -tk --features:kosmo,chronos; then
        echo 'Atlas install failed, retrying with dependency updates' >&2
        atlas install -tuk --features:kosmo,chronos
      fi
    fi
    build_bundle
    ;;
esac

require_commands codesign ditto
if [[ ! -d "$built_app" ]]; then
  echo "install-local.sh: missing $built_app; run nim build_apps kosmo first" >&2
  exit 1
fi
install_dir="${KOSMO_INSTALL_DIR:-$HOME/Applications}"
bin_dir="${KOSMO_BIN_DIR:-$HOME/.local/bin}"
installed_app="$install_dir/Kosmo.app"
installed_command="$bin_dir/kosmo"

if [[ -d "$installed_command" && ! -L "$installed_command" ]]; then
  echo "install-local.sh: cannot replace directory: $installed_command" >&2
  exit 1
fi

staged_app=""
staged_command=""
backup_app=""
restore_install=0

cleanup() {
  local status=$?
  trap - EXIT
  if [[ "$restore_install" -eq 1 ]]; then
    rm -rf "$installed_app"
    if [[ -n "$backup_app" ]]; then
      mv "$backup_app" "$installed_app"
    fi
  fi
  if [[ -n "$staged_app" ]]; then
    rm -rf "$staged_app"
  fi
  if [[ -n "$staged_command" ]]; then
    rm -f "$staged_command"
  fi
  exit "$status"
}
trap cleanup EXIT

mkdir -p "$install_dir" "$bin_dir"
staged_app="$install_dir/.Kosmo.app.install.$$"
staged_command="$bin_dir/.kosmo.install.$$"
ditto "$built_app" "$staged_app"
codesign --verify --deep --strict "$staged_app"
"$staged_app/Contents/MacOS/kosmo" --help >/dev/null

if [[ -e "$installed_app" || -L "$installed_app" ]]; then
  backup_app="$install_dir/.Kosmo.app.backup.$$"
  mv "$installed_app" "$backup_app"
fi
restore_install=1
mv "$staged_app" "$installed_app"
staged_app=""
ln -s "$installed_app/Contents/MacOS/kosmo" "$staged_command"
"$staged_command" --help >/dev/null
mv -f "$staged_command" "$installed_command"
staged_command=""
restore_install=0

if [[ -n "$backup_app" ]]; then
  rm -rf "$backup_app"
fi
echo "install-local.sh: installed $installed_app"
echo "install-local.sh: linked $installed_command"
