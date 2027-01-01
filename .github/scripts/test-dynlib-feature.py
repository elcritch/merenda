#!/usr/bin/env python3
"""Exercise the Atlas feature from a separate project's configuration."""
import json
from pathlib import Path
import subprocess
import tempfile

root = Path.cwd()
atlas_config = (root / "nim.cfg").read_text(encoding="utf-8")
assert '--define:"features.merenda.dynlib"' in atlas_config
atlas_config = atlas_config.replace('--path:"deps/', f'--path:"{root}/deps/')
consumer = """\
static: doAssert defined(features.merenda.dynlib)
import merenda/nimkit
let view = newView()
doAssert view != nil
"""

with tempfile.TemporaryDirectory(prefix="merenda-feature-") as directory:
    project = Path(directory)
    (project / "nim.cfg").write_text(atlas_config, encoding="utf-8")
    (project / "config.nims").write_text(
        f'include "{root}/src/merenda/build/tasks.nims"\n', encoding="utf-8"
    )
    (project / "consumer.nim").write_text(consumer, encoding="utf-8")
    subprocess.run(["nim", "c", "-r", "consumer.nim"], cwd=project, check=True)

with tempfile.TemporaryDirectory(prefix="merenda-atlas-feature-") as directory:
    project = Path(directory)
    (project / "consumer.nimble").write_text(
        'version = "0.1.0"\nauthor = "Test"\ndescription = "Feature test"\n'
        'license = "MIT"\nrequires "https://github.com/elcritch/merenda [dynlib]"\n',
        encoding="utf-8",
    )
    (project / "consumer.nim").write_text(consumer, encoding="utf-8")
    # FigDraw also requires upstream Siwin. Select the fork while Merenda
    # tracks the Cocoa ownership fix from Siwin PR #76.
    (project / "atlas.config").write_text(
        json.dumps({"deps": "deps", "pkgOverrides": {"siwin": "https://github.com/elcritch/siwin"}}),
        encoding="utf-8",
    )
    # Resolve named dependency branches from Git in the consumer's workspace.
    subprocess.run(["atlas", "link", "--only", str(root)], cwd=project, check=True)
    assert '--define:"features.merenda.dynlib"' in (project / "nim.cfg").read_text(
        encoding="utf-8"
    )
    missing_flags = subprocess.run(
        ["nim", "c", "consumer.nim"], cwd=project, text=True, capture_output=True
    )
    assert missing_flags.returncode != 0 and "requires -d:useMalloc" in missing_flags.stderr
    orc_client = subprocess.run(
        ["nim", "c", "--mm:orc", "-d:useMalloc", "consumer.nim"],
        cwd=project, text=True, capture_output=True,
    )
    assert orc_client.returncode != 0 and "requires --mm:arc" in orc_client.stderr
    subprocess.run(
        ["nim", "c", "-r", "--mm:arc", "-d:useMalloc", "consumer.nim"],
        cwd=project, check=True,
    )
