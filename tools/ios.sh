#!/bin/bash
# Build a single-scene Merenda app with Xcode's iOS or Simulator SDK.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo "Usage: tools/ios.sh [--build-only | --device] [--simulator UDID] [--dev-control] [example.nim]"
}

sdk=iphonesimulator
launch=1
device=
source=
dev_control=0
while (($#)); do
  case "$1" in
    --build-only) launch=0 ;;
    --device) sdk=iphoneos; launch=0 ;;
    --simulator) shift; device=${1:?Pass a simulator UDID} ;;
    --dev-control) dev_control=1 ;;
    --help|-h) usage; exit 0 ;;
    *.nim) [[ -z "$source" ]] || { usage >&2; exit 2; }; source=$1 ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done
source=${source:-examples/ios/tally.nim}

if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == /Library/Developer/CommandLineTools ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
build="$PWD/build/ios/$sdk"
app="$build/Merenda.app"
plist=examples/ios/Info.plist
minimum=$(plutil -extract MinimumOSVersion raw "$plist")
if [[ "$sdk" == iphoneos ]]; then
  if [[ -n "$device" || $dev_control -eq 1 ]]; then
    echo "--simulator and --dev-control are for simulator builds only." >&2
    exit 2
  fi
  cpu=arm64
  target="arm64-apple-ios$minimum"
else
  case "$(uname -m)" in
    arm64) cpu=arm64 ;;
    x86_64) cpu=amd64 ;;
    *) echo "Unsupported iOS simulator architecture" >&2; exit 1 ;;
  esac
  target="$(uname -m)-apple-ios$minimum-simulator"
fi

mkdir -p "$app/data"
SDKROOT=$(xcrun --sdk "$sdk" --show-sdk-path)
export SDKROOT
flags=(--os:ios --cpu:"$cpu" --cc:clang --path:src)
if (( dev_control )); then flags+=(-d:merenda.devControl); fi
nim c "${flags[@]}" \
  --passC:"-target $target" --passL:"-target $target" \
  --nimcache:"$build/nimcache" --out:"$build/Merenda" \
  "$source"
cp "$plist" "$app/Info.plist"
cp "$build/Merenda" "$app/Merenda"
for face in Regular Italic; do
  unzip -qo "data/IBMPlexSans-$face.ttf.zip" -d "$app/data"
done
cp data/FONT-LICENSES.md "$app/data/"
if [[ "$sdk" == iphonesimulator ]]; then
  codesign --force --sign - "$app"
fi
echo "Built $app"
if (( !launch )); then exit 0; fi

if [[ -z "$device" ]]; then
  device=$(xcrun simctl list devices available | awk '
    /iPhone|iPad/ {
      id = $(NF-1)
      gsub(/[()]/, "", id)
      if (!first) first = id
      if (/Booted/ && !running) running = id
    }
    END { print running ? running : first }')
fi
if [[ -z "$device" ]]; then
  echo "Install an iOS runtime and create a simulator in Xcode." >&2
  exit 1
fi
xcrun simctl bootstatus "$device" -b
if (( !dev_control )); then
  open "$(xcode-select -p)/Applications/Simulator.app" --args -CurrentDeviceUDID "$device"
fi
xcrun simctl install "$device" "$app"
if (( dev_control )); then export SIMCTL_CHILD_MERENDA_DEV_CONTROL=1; fi
xcrun simctl launch --terminate-running-process "$device" "$(plutil -extract CFBundleIdentifier raw "$plist")"
