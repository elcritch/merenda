#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
temp_dir=$(mktemp -d)
trap 'rm -rf "$temp_dir"' EXIT

generate_icon() {
  local name=$1 source=$2
  local iconset="$temp_dir/$name.iconset" size retina
  mkdir "$iconset"
  for size in 16 32 128 256 512; do
    retina=$((size * 2))
    sips -z "$size" "$size" "$source" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$retina" "$retina" "$source" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$iconset" -o "$temp_dir/$name.icns"
}

generate_icon Kosmo data/kosmo-icon.png
generate_icon Fixpoint apps/fixpoint/fixpoint-icon.png
generate_icon Yoggy apps/yoggy/yoggy-icon.png
cp "$temp_dir/"{Kosmo,Fixpoint,Yoggy}.icns packaging/macos/
