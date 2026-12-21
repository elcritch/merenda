#!/usr/bin/env python3
"""Check that packaged bindings still load their library from another directory."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

archive = Path(sys.argv[1]).resolve()
root = Path.cwd()
with tempfile.TemporaryDirectory(prefix="merenda-bindings-test-") as directory:
    scratch = Path(directory)
    with tarfile.open(archive, "r:gz") as package:
        package.extractall(scratch, filter="data")

    bindings = scratch / "libmerenda_nimkit_bindings"
    # Older Binny output uses absolute build paths for imports. Retarget those
    # paths to the extracted bindings so the runtime identity check can run.
    pattern = re.compile(r'"[^"]*[/\\](merenda_nimkit_abi_standins[/\\][^"]*)"')
    for file in bindings.rglob("*.nim"):
        if file.name.startswith("._"):
            continue
        content = file.read_text(encoding="utf-8")
        content = pattern.sub(
            lambda match: '"' + str(bindings / match.group(1).replace("\\", "/")) + '"',
            content,
        )
        file.write_text(content, encoding="utf-8")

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
