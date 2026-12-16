#!/usr/bin/env bash
# The bootstrap compiler accepts --genBif but omits the metadata Binny reads.
set -euo pipefail
version=${NIM_VERSION:?}
cd deps
archive="nim-$version.tar.xz"
curl -fsSLO --retry 3 "https://nim-lang.org/download/$archive"
sha256 -c cbca6a1e440c2b76bd79ba0de4930c7095431609f916c99835a96eb9d67418f0 "$archive"
tar -xf "$archive"
cd "nim-$version"
sh build.sh
mv bin/nim bin/nim-bootstrap
bin/nim-bootstrap c --skipParentCfg -d:release --out:bin/nim compiler/nim.nim
for tool in nifler nifmake; do
  bin/nim c --skipParentCfg -d:release --out:"bin/$tool" "dist/nimony/src/$tool/$tool.nim"
done
