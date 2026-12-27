#!/usr/bin/env bash
# Pair the packaged compiler with the complete upstream source tree.
set -euo pipefail
version=${NIM_VERSION:?}
cd deps
archive="nim-$version.tar.xz"
curl -fsSLO --retry 3 "https://nim-lang.org/download/$archive"
sha256 -c cbca6a1e440c2b76bd79ba0de4930c7095431609f916c99835a96eb9d67418f0 "$archive"
tar -xf "$archive"
cd "nim-$version"

probe=$(mktemp -d)
trap 'rm -rf "$probe"' EXIT
printf 'proc merendaBifProbe*(): int = 42\n' > "$probe/merendaBifProbe.nim"
if [[ $(nim --version) == "Nim Compiler Version $version ["* ]]; then
  mkdir -p bin
  cp "$(command -v nim)" bin/nim
  if bin/nim c --skipParentCfg --compileOnly --genBif:on --hints:off \
      --nimcache:"$probe/cache" "$probe/merendaBifProbe.nim" &&
      grep -aq merendaBifProbe "$probe"/cache/*.s.bif; then
    echo "Using packaged Nim $version with upstream sources."
  else
    mv bin/nim bin/nim-bootstrap
  fi
fi

if [[ ! -x bin/nim ]]; then
  # The C bootstrap compiler itself omits the metadata Binny needs.
  if [[ ! -x bin/nim-bootstrap ]]; then
    sh build.sh
    mv bin/nim bin/nim-bootstrap
  fi
  bin/nim-bootstrap c --skipParentCfg -d:release --out:bin/nim compiler/nim.nim
fi
for tool in nifler nifmake; do
  bin/nim c --skipParentCfg -d:release --out:"bin/$tool" "dist/nimony/src/$tool/$tool.nim"
done
