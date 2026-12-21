#!/usr/bin/env python3
"""Build and run a NimKit consumer from a separate source tree."""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile

archive = Path(sys.argv[1]).resolve()
root = Path.cwd()
with tempfile.TemporaryDirectory(prefix="merenda-bindings-test-") as directory:
    scratch = Path(directory)
    build = scratch / "build"
    build.mkdir()
    if archive.suffix == ".zip":
        with zipfile.ZipFile(archive) as package:
            package.extractall(build)
    else:
        with tarfile.open(archive, "r:gz") as package:
            package.extractall(build, filter="data")

    bindings = build / "libmerenda_nimkit_bindings"
    # Absolute imports would still resolve to the build tree on this runner.
    absolute = re.compile(r'"(?:/|[A-Za-z]:[/\\])[^"]*_standins[/\\]')
    stale = [str(file.relative_to(bindings)) for file in bindings.rglob("*.nim")
             if not file.name.startswith("._") and
             absolute.search(file.read_text(encoding="utf-8"))]
    if stale:
        sys.exit("bindings import stand-ins by absolute path: " + ", ".join(stale[:5]))

    # Bindings are installed under Merenda's build directory. Copy the source
    # tree and each dependency package, including its Nimble package marker.
    shutil.copytree(root / "src", scratch / "src")
    shutil.copytree(root / "data", scratch / "data")
    shutil.copy2(root / "merenda.nimble", scratch)
    library = next(build.glob("libmerenda_nimkit.*"))
    probe = scratch / "probe.nim"
    probe.write_text("""\
import merenda/nimkit
import sigils/selectors

type ConsumerView = ref object of View

let parent = newView()
let child = ConsumerView()
child.initViewFields()
parent.addSubview(child)

let agent: Agent = parent
doAssert agent of DynamicAgent
doAssert agent of View
doAssert View(agent) == parent
doAssert parent.subviews()[0] of ConsumerView
doAssert ConsumerView(parent.subviews()[0]) == child
""", encoding="utf-8")
    args = [
        "nim", "c", "-r", "--skipProjCfg", "--skipParentCfg", "--hints:off",
        "--mm:arc", "--threads:on", "--exceptions:goto", "-d:useMalloc",
        "--noNimblePath", "-d:merendaNimkitDynlib",
        "-d:figdrawTextBackend=harfnim", "-d:vkCustomLoader",
        "-d:nativeLibrary=" + str(library),
        "--nimcache:" + str(scratch / "cache"),
        "--path:" + str(scratch / "src"), "--path:" + str(bindings),
    ]
    packages = set()
    for line in (root / "nim.cfg").read_text(encoding="utf-8").splitlines():
        match = re.fullmatch(r'--(path|define):"([^"]+)"', line.strip())
        if not match:
            continue
        option, value = match.groups()
        if option == "define":
            args.append("-d:" + value)
        else:
            path = Path(value)
            package = Path("deps") / path.relative_to("deps").parts[0]
            if package not in packages:
                shutil.copytree(root / package, scratch / package,
                                ignore=shutil.ignore_patterns(".git", ".nimcache"))
                packages.add(package)
            args.append("--path:" + str(scratch / path))
    args.append(str(probe))
    subprocess.run(args, check=True, cwd=scratch)
