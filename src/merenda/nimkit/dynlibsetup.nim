## Prepare shared NimKit bindings before an area module includes them.
import std/[compilesettings, os]

when not defined(useMalloc):
  {.error: "Merenda's dynlib feature requires -d:useMalloc.".}
when not defined(gcArc):
  {.error: "Merenda's dynlib feature requires --mm:arc.".}
when not compileOption("threads"):
  {.error: "Merenda's dynlib feature requires --threads:on.".}
when not compileOption("exceptions", "goto"):
  {.error: "Merenda's dynlib feature requires --exceptions:goto.".}

const
  sourceRoot = currentSourcePath.parentDir.parentDir
  packageRoot = sourceRoot.parentDir.parentDir
  bindingsDir = packageRoot / "build" / "libmerenda_nimkit_bindings"
  urlBackend {.strdefine: "merendaUrlAssetBackend".} = ""
  openSslPrefix {.strdefine: "sigilsOpenSSLPrefix".} = ""
  targetPlatform = (
    when defined(macosx): "macos"
    elif defined(windows): "windows"
    elif defined(linux): "linux"
    elif defined(freebsd): "freebsd"
    else: "unknown"
  )
  targetArch =
    (when defined(amd64): "amd64"
    elif defined(arm64): "arm64"
    else: "unknown")

static:
  if not fileExists(bindingsDir / "merenda_nimkit_abi.nim"):
    echo "Preparing the NimKit shared library; this may take several minutes."
  var args = @[
    getCurrentCompilerExe(),
    "e",
    "--maxLoopIterationsVM:100000000",
    "-d:merendaBuildingNimkit",
    "-d:merendaTargetPlatform=" & targetPlatform,
    "-d:merendaTargetArch=" & targetArch,
  ]
  for path in querySettingSeq(MultipleValueSetting.searchPaths):
    args.add "--path:" & path
  when defined(features.merenda.terminal):
    args.add "-d:features.merenda.terminal"
  when defined(features.merenda.chronos):
    args.add "-d:features.merenda.chronos"
  when openSslPrefix.len > 0:
    args.add "-d:sigilsOpenSSLPrefix=" & openSslPrefix
  when defined(chronosSystemLibreSSL):
    args.add "-d:chronosSystemLibreSSL"
  when defined(features.merenda.mermaid):
    args.add "-d:features.merenda.mermaid"
  when defined(features.merenda.uirelays):
    args.add "-d:features.merenda.uirelays"
  when defined(features.merenda.nifDemo):
    args.add "-d:features.merenda.nifDemo"
  when defined(features.figdraw.siwin):
    args.add "-d:features.figdraw.siwin"
  when defined(features.harfbuzzy.runtime):
    args.add "-d:features.harfbuzzy.runtime"
  when defined(features.sigils.closures):
    args.add "-d:features.sigils.closures"
  when defined(features.sigils.sigNameAsString):
    args.add "-d:features.sigils.sigNameAsString"
  when defined(features.sigils.siwin):
    args.add "-d:features.sigils.siwin"
  when defined(ssl):
    args.add "-d:ssl"
  when defined(merenda.devControl):
    args.add "-d:merenda.devControl"
  when defined(merenda.softwareRenderer):
    args.add "-d:merenda.softwareRenderer"
  when urlBackend.len > 0:
    args.add "-d:merendaUrlAssetBackend=" & urlBackend
  args.add sourceRoot / "build" / "prepare_dynlib.nims"
  discard staticExec(quoteShellCommand(args))
