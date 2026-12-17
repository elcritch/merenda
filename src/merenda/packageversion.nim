## Compile-time version shared by app bundles and protocol clients.
import std/[os, strutils]

func nimblePackageVersion(manifest: string): string =
  for line in manifest.splitLines():
    let fields = line.split('=', maxsplit = 1)
    if fields.len == 2 and fields[0].strip() == "version":
      let value = fields[1].strip()
      if value.len >= 2 and value[0] == '"' and value[^1] == '"':
        return value[1 ..^ 2]
  raise newException(ValueError, "merenda.nimble does not declare a package version")

const MerendaVersion* = nimblePackageVersion(
  staticRead(currentSourcePath().parentDir / "../../merenda.nimble")
)
