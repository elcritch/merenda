#!/usr/bin/env bash
# Start the built Windows NimKit library under Wine without vulkan-1.dll. PCs
# without Vulkan must be able to load it and fall back to OpenGL.
set -euo pipefail

library="$PWD/build/libmerenda_nimkit.dll"
init=$(x86_64-w64-mingw32-objdump -p "$library" | grep -o 'libmerenda_nimkit_NimMain[[:alnum:]_]*')
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
cat > start.c <<'EOF'
#include <stdio.h>
#include <windows.h>

int main(int argc, char **argv) {
  if (LoadLibraryA("vulkan-1.dll")) {
    puts("vulkan-1.dll is still available, so this checks nothing");
    return 1;
  }
  HMODULE library = LoadLibraryA(argv[1]);
  void (*init)(void) = library ? (void (*)(void))GetProcAddress(library, argv[2]) : NULL;
  if (!init) {
    printf("could not load %s: error %lu\n", argv[1], GetLastError());
    return 1;
  }
  init();
  puts("NimKit started without Vulkan");
  return 0;
}
EOF
wine64=/usr/lib/wine/wine64
"$wine64" gcc.exe start.c -o start.exe
WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-};vulkan-1=" "$wine64" start.exe "Z:${library//\//\\}" "$init"
