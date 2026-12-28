#!/usr/bin/env bash
# Cross-build Windows test programs with the Windows compiler under Wine. Run
# setup-windows-nimkit.sh first. The programs go to build/windows-tests/, and
# run-windows-tests.ps1 runs them on a Windows runner.
set -euo pipefail

group=${1:?expected a group: nimkit, tekton, apps, integrations, renderers or examples}
output=build/windows-tests

# Tests embed source paths. A short checkout path on Wine's Z: drive keeps object
# names within Windows limits, and the Windows runner can map the same path.
ln -sfn "$PWD" /tmp/m
mkdir -p "$output"

compile() {
  local name=$1
  shift
  echo "::group::Compile $name"
  /usr/lib/wine/wine64 cmd.exe /c "Z: && cd \\tmp\\m && nim.exe c --cc:gcc --hints:off \
--nimcache:deps/.nimcache/windows/$name --out:$output/$name.exe $*"
  test -s "$output/$name.exe"
  echo "::endgroup::"
}

case "$group" in
  nimkit | tekton | apps | integrations)
    compile "t$group" --opt:none "tests/t$group.nim"
    ;;
  renderers)
    compile backend_opengl --stackTrace:on --lineTrace:on \
      -d:figdrawTestVulkanInitFailure tests/nimkit/backend.nim
    compile backend_software --stackTrace:on --lineTrace:on \
      -d:figdrawTestVulkanInitFailure -d:merendaTestGpuFailure tests/nimkit/backend.nim
    compile textbackends -d:merendaTestTextBackend=harfnim -d:figdrawTestMissingVulkan \
      -d:figdrawVulkanDynlib=merenda-missing-vulkan tests/nimkit/textbackends.nim
    ;;
  examples)
    compile all_compile examples/all_compile.nim
    ;;
  *)
    echo "Unknown Windows test group: $group" >&2
    exit 1
    ;;
esac
