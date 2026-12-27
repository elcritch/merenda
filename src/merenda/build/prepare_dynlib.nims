## Prepare the shared library for a consumer compiling with the dynlib feature.
import std/[compilesettings, os, strutils, tables]
import ./dynlib

const
  packageRoot = merendaSourceDir.parentDir.parentDir
  downloadRoot = packageRoot / "build" / ".nimkit-download"
  versionLine = staticRead(packageRoot / "merenda.nimble").splitLines()[0]
  packageVersion = versionLine.split('"')[1]
  archivePlatform = (
    when defined(macosx): "macos"
    elif defined(windows): "windows"
    elif defined(linux): "linux"
    elif defined(freebsd): "freebsd"
    else: ""
  )
  archiveArch = (when defined(amd64): "amd64"
  elif defined(arm64): "arm64"
  else: "")
  libraryName = (
    when defined(macosx): "libmerenda_nimkit.dylib"
    elif defined(windows): "libmerenda_nimkit.dll"
    else: "libmerenda_nimkit.so"
  )
  archiveExtension = (when defined(macosx) or defined(windows): ".zip" else: ".tar.gz")
  archiveName = "nimkit-" & archivePlatform & "-" & archiveArch & archiveExtension
  releaseUrl =
    "https://github.com/elcritch/merenda/releases/download/v" & packageVersion & "/"
  urlBackend {.strdefine: "merendaUrlAssetBackend".} = ""
  openSslPrefix {.strdefine: "sigilsOpenSSLPrefix".} = ""
  targetPlatform {.strdefine: "merendaTargetPlatform".} = archivePlatform
  targetArch {.strdefine: "merendaTargetArch".} = archiveArch

if targetPlatform != archivePlatform or targetArch != archiveArch:
  quit "Automatic NimKit preparation does not support cross-compilation."

proc command(args: openArray[string]): tuple[output: string, exitCode: int] =
  gorgeEx(quoteShellCommand(args))

proc tryDownload(): bool =
  when defined(merenda.devControl) or defined(merenda.softwareRenderer) or defined(ssl) or
      defined(chronosBearSSL) or openSslPrefix.len > 0 or urlBackend.len > 0:
    return false
  if archivePlatform.len == 0 or archiveArch.len == 0:
    return false
  if dirExists(downloadRoot):
    rmDir(downloadRoot)
  mkDir(downloadRoot)
  let
    archive = downloadRoot / archiveName
    sums = downloadRoot / "NIMKIT-SHA256SUMS.txt"
  for item in [(archiveName, archive), ("NIMKIT-SHA256SUMS.txt", sums)]:
    if command(
      [
        "curl",
        "--fail",
        "--location",
        "--silent",
        "--show-error",
        "--connect-timeout",
        "10",
        "--max-time",
        "120",
        "--output",
        item[1],
        releaseUrl & item[0],
      ]
    ).exitCode != 0:
      return false
  var expected = ""
  for line in readFile(sums).splitLines():
    let fields = line.splitWhitespace()
    if fields.len == 2 and fields[1].strip(chars = {'*'}) == archiveName:
      expected = fields[0].toLowerAscii()
  if expected.len != 64:
    return false
  let checksum =
    when defined(macosx):
      command(["shasum", "-a", "256", archive])
    elif defined(freebsd):
      command(["sha256", "-q", archive])
    elif defined(windows):
      command(
        [
          "powershell",
          "-NoProfile",
          "-Command",
          "(Get-FileHash -Algorithm SHA256 -LiteralPath '" & archive.replace("'", "''") &
            "').Hash",
        ]
      )
    else:
      command(["sha256sum", archive])
  if checksum.exitCode != 0 or checksum.output.splitWhitespace().len == 0 or
      checksum.output.splitWhitespace()[0].toLowerAscii() != expected:
    return false
  let files = command(["tar", "-tf", archive])
  let fileDetails = command(["tar", "-tvf", archive])
  if files.exitCode != 0 or fileDetails.exitCode != 0:
    return false
  for line in fileDetails.output.splitLines():
    if line.len > 0 and line[0] notin {'-', 'd'}:
      return false
  for entry in files.output.splitLines():
    let normalized = entry.replace('\\', '/')
    if normalized.startsWith("/") or ":" in normalized or ".." in normalized.split('/'):
      return false
  if command(["tar", "-xf", archive, "-C", downloadRoot]).exitCode != 0:
    return false
  let revision = command(["git", "-C", packageRoot, "rev-parse", "HEAD"])
  let sourceChanges =
    command(["git", "-C", packageRoot, "status", "--porcelain", "--untracked-files=no"])
  if revision.exitCode != 0 or not fileExists(downloadRoot / "merenda-revision") or
      readFile(downloadRoot / "merenda-revision").strip() != revision.output.strip() or
      not fileExists(downloadRoot / "nim-version") or
      readFile(downloadRoot / "nim-version").strip() != NimVersion or
      sourceChanges.exitCode != 0 or sourceChanges.output.strip().len != 0:
    return false
  if not fileExists(downloadRoot / "dependency-revisions"):
    return false
  var dependencies: Table[string, string]
  for line in readFile(downloadRoot / "dependency-revisions").splitLines():
    let fields = line.splitWhitespace()
    if fields.len == 2:
      dependencies[fields[0]] = fields[1]
  var checked: seq[string]
  for path in querySettingSeq(MultipleValueSetting.searchPaths):
    var directory = path
    while directory.len > 0 and directory.parentDir != directory:
      if dirExists(directory / ".git") or fileExists(directory / ".git"):
        break
      directory = directory.parentDir
    if directory.len == 0 or directory == packageRoot or directory in checked:
      continue
    let name = directory.extractFilename
    if name in dependencies:
      let actual = command(["git", "-C", directory, "rev-parse", "HEAD"])
      let dirty = command(
        ["git", "-C", directory, "status", "--porcelain", "--untracked-files=no"]
      )
      if actual.exitCode != 0 or actual.output.strip() != dependencies[name] or
          dirty.exitCode != 0 or dirty.output.strip().len != 0:
        return false
      checked.add directory
    elif "/deps/" in directory.replace('\\', '/'):
      return false
  if not fileExists(downloadRoot / libraryName) or
      not fileExists(
        downloadRoot / "libmerenda_nimkit_bindings" / "merenda_nimkit_abi.nim"
      ):
    return false
  for area in [
    "accessibility", "app", "containers", "controls", "core", "debug", "drawing",
    "interaction", "mainthread", "resources", "responder", "tables", "terminal", "text",
    "themes", "view", "viewgeometry",
  ]:
    if not fileExists(
      downloadRoot / "libmerenda_nimkit_bindings" / ("merenda_nimkit_" & area & ".nim")
    ):
      return false
  # Release bindings contain the builder's absolute path. Point them to the
  # staged library so the consumer can load it without a compiler define.
  let stagedLibrary = nimkitDynlibDir / libraryName
  mkDir(nimkitDynlibDir)
  cpFile(downloadRoot / libraryName, stagedLibrary)
  let stagedBindings = downloadRoot / "libmerenda_nimkit_bindings"
  for path in walkDirRec(stagedBindings):
    if path.endsWith(".nim"):
      var lines = readFile(path).splitLines()
      var changed = false
      for line in lines.mitems:
        if line.startsWith("const nativeLibrary") and " = " in line:
          line = line[0 .. line.find(" = ") + 2] & stagedLibrary.escape()
          changed = true
      if changed:
        writeFile(path, lines.join("\n"))
  if dirExists(nimkitBindingsDir):
    rmDir(nimkitBindingsDir)
  mvDir(stagedBindings, nimkitBindingsDir)
  result = true

let lockDir = nimkitDynlibDir / ".nimkit-prepare-lock"
mkDir(nimkitDynlibDir)
var locked = false
for attempt in 0 ..< 900:
  if command(["mkdir", lockDir]).exitCode == 0:
    locked = true
    break
  when defined(windows):
    discard command(["powershell", "-NoProfile", "-Command", "Start-Sleep -Seconds 1"])
  else:
    discard command(["sleep", "1"])
if not locked:
  quit "Timed out waiting for NimKit preparation. If no build is running, remove " &
    lockDir
try:
  if not fileExists(nimkitBindingsDir / "merenda_nimkit_abi.nim") or
      not fileExists(nimkitDynlibDir / libraryName):
    let downloaded =
      try:
        tryDownload()
      except CatchableError:
        echo "Could not prepare the NimKit release"
        false
    if downloaded:
      echo "Using Merenda NimKit release v", packageVersion
    else:
      echo "No matching NimKit release available; building from source"
      buildNimkitDynlib()
finally:
  rmDir(lockDir)
