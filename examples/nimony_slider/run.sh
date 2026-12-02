#!/bin/sh
set -eu

example_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
build_dir="$example_dir/../../build/nimony_slider"
mkdir -p "$build_dir"
build_dir=$(cd "$build_dir" && pwd)

"${NIM:-nim}" c --app:lib --nimMainPrefix:merendaVolume_ \
  --outdir:"$build_dir" --nimcache:"$build_dir/nimcache" "$example_dir/volumeslider.nim"
"${NIMONY:-nimony}" c --path:"$build_dir" --nimcache:"$build_dir/nimony" \
  --out:"$build_dir/volume_demo" "$example_dir/volume_demo.nim"
exec "$build_dir/volume_demo" "$@"
