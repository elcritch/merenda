#!/usr/bin/env python3
"""Let `nim ic` reuse a restored compiler cache after a fresh checkout.

`nim ic` rebuilds every input that is newer than its outputs, and a checkout
makes all of them new. Compare each file with the hash recorded when the cache
was built: unchanged files get an old modification time and the rest the current
time. Then record the hashes for the next build.

Run it after restoring the cache and installing dependencies, and before the
build. Save the cache only when that build succeeds. Do not run it in a working
checkout, where other build caches could then miss real edits.
"""
import hashlib
import json
import os
from pathlib import Path
import sys
import time

# Older than any compiler output.
UNCHANGED_TIME = 1_000_000_000
SKIPPED_NAMES = {".git", ".nimcache", "__pycache__"}


def source_files():
    for directory, names, files in os.walk("."):
        names[:] = [name for name in names if name not in SKIPPED_NAMES]
        if directory == ".":
            names[:] = [name for name in names if name != "build"]
        for name in files:
            path = os.path.join(directory, name)
            if os.path.isfile(path) and not os.path.islink(path):
                yield path


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: restore-source-times.py <compiler cache directory>")
    record = Path(sys.argv[1]) / "source-hashes.json"
    previous = json.loads(record.read_text()) if record.exists() else {}
    now = time.time()
    current = {}
    changed = []
    for path in source_files():
        with open(path, "rb") as source:
            current[path] = hashlib.file_digest(source, "sha256").hexdigest()
        unchanged = previous.get(path) == current[path]
        if not unchanged:
            changed.append(path)
        modified = UNCHANGED_TIME if unchanged else now
        os.utime(path, (modified, modified))
    record.parent.mkdir(parents=True, exist_ok=True)
    record.write_text(json.dumps(current, sort_keys=True))
    print(f"{len(current) - len(changed)} of {len(current)} source files are unchanged")
    if previous:
        for path in sorted(changed)[:50]:
            print(f"  changed: {path}")


main()
