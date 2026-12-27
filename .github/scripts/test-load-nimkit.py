#!/usr/bin/env python3
"""Load a packaged NimKit library and initialize it as its bindings do."""
from pathlib import Path
import ctypes
import platform
import re
import sys
import tempfile
import zipfile

with tempfile.TemporaryDirectory(prefix="nimkit-load-test-") as directory:
    with zipfile.ZipFile(sys.argv[1]) as package:
        package.extractall(directory)
    root = Path(directory)
    initializer = re.compile(r'proc nativeNimMain\(\) \{\.cdecl, importc: "(\w+)"')
    symbols = {match[1] for file in root.rglob("*.nim")
               for match in initializer.finditer(file.read_text(encoding="utf-8"))}
    if len(symbols) != 1:
        sys.exit(f"Expected one NimKit initializer in the bindings, found {symbols}")

    # Loading alone is not enough. The initializer opens libraries that NimKit
    # does not link, such as the system LibreSSL, and exits if one is missing.
    library = ctypes.CDLL(str(root / "libmerenda_nimkit.dylib"))
    getattr(library, symbols.pop())()
    print("Initialized NimKit on macOS", platform.mac_ver()[0])
