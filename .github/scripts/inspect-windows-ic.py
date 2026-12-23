#!/usr/bin/env python3
"""Report missing and empty IC backend artifacts after a Wine build failure."""
from pathlib import Path
import os

root = Path(os.environ["GITHUB_WORKSPACE"])
producer = root / "deps/.nimcache/m/ic/producer"
for manifest in producer.rglob("ic.backend.live.txt"):
    paths = manifest.read_text(encoding="utf-8").splitlines()
    print(f"IC manifest {manifest.relative_to(root)} has {len(paths)} entries", flush=True)
    missing = 0
    for path in paths:
        normalized = path.replace("\\", "/")
        if normalized.lower().startswith("m:/"):
            file = root / normalized[3:]
        elif normalized.lower().startswith("z:/"):
            file = Path(normalized[2:])
        else:
            print(f"Unrecognized IC path: {path}", flush=True)
            missing += 1
            continue
        if not file.is_file() or file.stat().st_size == 0:
            if missing < 5:
                print(f"Missing or empty IC artifact: {path}", flush=True)
            missing += 1
    print(f"Missing or empty artifacts: {missing}", flush=True)

artifacts = list(producer.rglob("*.c.nif"))
print(f"Found {len(artifacts)} .c.nif artifacts under {producer}", flush=True)
for artifact in artifacts[:10]:
    print(f"Existing IC artifact: {artifact.relative_to(root)}", flush=True)
