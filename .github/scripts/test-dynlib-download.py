#!/usr/bin/env python3
"""Exercise release validation and fallback without downloading or building NimKit."""
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tarfile
import tempfile
import zipfile

root = Path.cwd()
system = {"Darwin": "macos", "Linux": "linux", "FreeBSD": "freebsd"}[platform.system()]
arch = {"x86_64": "amd64", "arm64": "arm64", "aarch64": "arm64"}[platform.machine()]
extension = ".zip" if system == "macos" else ".tar.gz"
library = "libmerenda_nimkit.dylib" if system == "macos" else "libmerenda_nimkit.so"
archive_name = f"nimkit-{system}-{arch}{extension}"
nim_version = subprocess.check_output(["nim", "--version"], text=True).splitlines()[0].split()[3]

with tempfile.TemporaryDirectory(prefix="merenda-release-test-") as directory:
    base = Path(directory)
    package = base / "package"
    build = package / "src/merenda/build"
    build.mkdir(parents=True)
    shutil.copy2(root / "src/merenda/build/prepare_dynlib.nims", build)
    (package / "merenda.nimble").write_text('version = "0.40.1"\n')
    (build / "dynlib.nim").write_text("""\
import std/os
const merendaSourceDir* = currentSourcePath.parentDir.parentDir
const nimkitDynlibDir* = merendaSourceDir.parentDir.parentDir / "build"
const nimkitBindingsDir* = nimkitDynlibDir / "libmerenda_nimkit_bindings"
proc buildNimkitDynlib*() =
  exec "sleep 1"
  let marker = nimkitDynlibDir / "fallback"
  let previous = (if fileExists(marker): readFile(marker) else: "")
  writeFile(marker, previous & "built\\n")
  mkDir(nimkitBindingsDir)
  writeFile(nimkitBindingsDir / "merenda_nimkit_abi.nim", "binding")
  let library = (when defined(macosx): "libmerenda_nimkit.dylib" else: "libmerenda_nimkit.so")
  writeFile(nimkitDynlibDir / library, "library")
""")
    fixture = base / "fixture"
    stage = fixture / "stage"
    bindings = stage / "libmerenda_nimkit_bindings"
    bindings.mkdir(parents=True)
    (stage / "merenda-revision").write_text("testrevision\n")
    (stage / "nim-version").write_text(nim_version + "\n")
    (stage / "dependency-revisions").write_text("")
    (stage / library).write_text("library")
    (bindings / "merenda_nimkit_abi.nim").write_text(
        'const nativeLibrary {.strdefine.} = "/old/location"\n'
    )
    for area in ["accessibility", "app", "containers", "controls", "core", "debug",
                 "drawing", "interaction", "mainthread", "resources", "responder",
                 "tables", "terminal", "text", "themes", "view", "viewgeometry"]:
        (bindings / f"merenda_nimkit_{area}.nim").write_text("# binding\n")
    archive = fixture / archive_name
    if extension == ".zip":
        with zipfile.ZipFile(archive, "w") as z:
            for path in stage.rglob("*"):
                if path.is_file():
                    z.write(path, path.relative_to(stage))
    else:
        with tarfile.open(archive, "w:gz") as tar:
            for path in stage.iterdir():
                tar.add(path, path.name)
    checksum = hashlib.sha256(archive.read_bytes()).hexdigest()
    sums = fixture / "NIMKIT-SHA256SUMS.txt"
    sums.write_text(f"{checksum}  {archive_name}\n")
    fakebin = base / "bin"
    fakebin.mkdir()
    (fakebin / "git").write_text('#!/bin/sh\ncase "$*" in *rev-parse*) echo "$MERENDA_TEST_REVISION";; esac\n')
    (fakebin / "curl").write_text("""\
#!/bin/sh
while [ "$#" -gt 0 ]; do
  case "$1" in --output) dest="$2"; shift 2;; http*) url="$1"; shift;; *) shift;; esac
done
cp "$MERENDA_TEST_FIXTURE/${url##*/}" "$dest"
""")
    for path in fakebin.iterdir():
        path.chmod(0o755)
    env = os.environ.copy()
    env["PATH"] = str(fakebin) + os.pathsep + env["PATH"]
    env["MERENDA_TEST_FIXTURE"] = str(fixture)
    env["MERENDA_TEST_REVISION"] = "testrevision"

    def prepare():
        subprocess.run(
            ["nim", "e", "--skipParentCfg", "--skipProjCfg",
             "--maxLoopIterationsVM:100000000", "-d:merendaBuildingNimkit",
             str(build / "prepare_dynlib.nims")], cwd=package, env=env, check=True
        )

    prepare()
    installed = package / "build/libmerenda_nimkit_bindings/merenda_nimkit_abi.nim"
    assert str(package / "build" / library) in installed.read_text()
    shutil.rmtree(package / "build")
    sums.write_text(f"{'0' * 64}  {archive_name}\n")
    prepare()
    assert (package / "build/fallback").read_text() == "built\n"
    shutil.rmtree(package / "build")
    sums.write_text(f"{checksum}  {archive_name}\n")
    env["MERENDA_TEST_REVISION"] = "differentrevision"
    prepare()
    assert (package / "build/fallback").read_text() == "built\n"
    shutil.rmtree(package / "build")
    args = ["nim", "e", "--skipParentCfg", "--skipProjCfg",
            "--maxLoopIterationsVM:100000000", "-d:merendaBuildingNimkit",
            str(build / "prepare_dynlib.nims")]
    processes = [subprocess.Popen(args, cwd=package, env=env) for _ in range(2)]
    assert all(process.wait() == 0 for process in processes)
    assert (package / "build/fallback").read_text() == "built\n"
    shutil.rmtree(package / "build")
    dependency = package / "deps/mock"
    (dependency / ".git").mkdir(parents=True)
    (stage / "dependency-revisions").write_text("mock differentrevision\n")
    if extension == ".zip":
        with zipfile.ZipFile(archive, "w") as z:
            for path in stage.rglob("*"):
                if path.is_file():
                    z.write(path, path.relative_to(stage))
    else:
        with tarfile.open(archive, "w:gz") as tar:
            for path in stage.iterdir():
                tar.add(path, path.name)
    sums.write_text(f"{hashlib.sha256(archive.read_bytes()).hexdigest()}  {archive_name}\n")
    env["MERENDA_TEST_REVISION"] = "testrevision"
    subprocess.run(args[:3] + ["--path:" + str(dependency)] + args[3:],
                   cwd=package, env=env, check=True)
    assert (package / "build/fallback").read_text() == "built\n"
