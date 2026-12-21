#!/usr/bin/env python3
"""Check that packaged bindings still load their library from another directory."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile

archive = Path(sys.argv[1]).resolve()
root = Path.cwd()
with tempfile.TemporaryDirectory(prefix="merenda-bindings-test-") as directory:
    scratch = Path(directory)
    if archive.suffix == ".zip":
        with zipfile.ZipFile(archive) as package:
            package.extractall(scratch)
    else:
        with tarfile.open(archive, "r:gz") as package:
            package.extractall(scratch, filter="data")

    # The temporary directory has no .nimble file, so the stand-ins rely on
    # their packaged markers for the producer package and type identity.
    bindings = scratch / "libmerenda_nimkit_bindings"
    # Absolute imports would still resolve to the build tree on this runner.
    absolute = re.compile(r'"(?:/|[A-Za-z]:[/\\])[^"]*_standins[/\\]')
    stale = [str(file.relative_to(bindings)) for file in bindings.rglob("*.nim")
             if not file.name.startswith("._") and
             absolute.search(file.read_text(encoding="utf-8"))]
    if stale:
        sys.exit("bindings import stand-ins by absolute path: " + ", ".join(stale[:5]))

    library = next(scratch.glob("libmerenda_nimkit.*"))
    probe = scratch / "probe.nim"
    probe.write_text("import merenda_nimkit_terminal\n", encoding="utf-8")
    args = [
        "nim", "c", "-r", "--skipProjCfg", "--skipParentCfg", "--hints:off",
        "--mm:arc", "--threads:on", "--exceptions:goto", "-d:useMalloc",
        "-d:features.merenda.terminal", "-d:features.sigils.closures",
        "-d:figdrawTextBackend=harfnim", "-d:vkCustomLoader",
        "-d:nativeLibrary=" + str(library),
        "--path:" + str(root / "src"), "--path:" + str(bindings),
    ]
    for line in (root / "nim.cfg").read_text(encoding="utf-8").splitlines():
        match = re.match(r'--path:"([^"]+)"', line)
        if match:
            args.append("--path:" + str(root / match.group(1)))
    args.append(str(probe))
    subprocess.run(args, check=True, env=os.environ.copy())
