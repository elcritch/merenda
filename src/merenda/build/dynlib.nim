## NimScript entry point for Merenda projects and package manifests.
import std/[compilesettings, os]

const
  buildSources = currentSourcePath.parentDir
  merendaRoot = buildSources.parentDir.parentDir.parentDir
  nimkitDynlibDir* = merendaRoot / "build"

proc buildNimkitDynlib*() =
  ## Run Binny with the compiler and package paths of the calling project.
  var args = @[getCurrentCompilerExe(), "e"]
  for path in querySettingSeq(MultipleValueSetting.searchPaths):
    args.add "--path:" & path
  when defined(merenda.devControl):
    args.add "-d:merenda.devControl"
  when defined(merenda.bindingsOnly):
    args.add "-d:merenda.bindingsOnly"
  args.add currentSourcePath
  exec quoteShellCommand(args)

# Nim runs config tasks while it is still loading compiler settings. Start Binny
# in a fresh NimScript VM so both compiler passes see the complete configuration.
when isMainModule:
  import binny/native_dynlib/build

  when defined(linux):
    import std/strutils
    from figdraw/build/tasks import
      pkgConfigFlags, XorgDependencies, WaylandDependencies, AuxDependencies

  const kitSources = buildSources.parentDir / "nimkit"

  var config = initNativeDynlibBuildConfig(
    buildSources.parentDir / "nimkit.nim",
    "libmerenda_nimkit",
    sourceRoot = kitSources / "bindings",
    buildRoot = merendaRoot / ".nimcache/merenda-native",
    bindingsPath = nimkitDynlibDir / "merenda_nimkit_abi.nim",
    exportConfigPath = kitSources / "bindings/native_dynlib.json",
  )
  when defined(features.merenda.terminal) or defined(features.merenda.kosmo):
    import std/json

    var exports = parseJson(readFile(config.exportConfigPath))
    var fragments = @["terminal_dynlib.json"]
    when defined(features.merenda.kosmo):
      fragments.add "kosmo_dynlib.json"
    for fragment in fragments:
      let featureExports = parseJson(readFile(kitSources / "bindings" / fragment))
      for section, entries in featureExports:
        for entry in entries:
          exports[section].add entry
    mkDir(config.nativeBuildDir)
    config.exportConfigPath = config.nativeBuildDir / "terminal_export_config.json"
    writeFile(config.exportConfigPath, pretty(exports))
  # Binny matches the Nim C backend's names when it promotes archive symbols.
  config.nimArgs =
    @["--mm:arc", "--exceptions:goto", "-d:useMalloc", "--mangle:nim", "--debugger:off"]
  for path in querySettingSeq(MultipleValueSetting.searchPaths):
    config.nimArgs.add "--path:" & path
  when defined(merenda.devControl):
    config.nimArgs.add "-d:merenda.devControl"
  when defined(macosx):
    config.linkerArgs = @[
      "-framework", "Cocoa", "-framework", "CoreFoundation", "-framework",
      "CoreGraphics", "-framework", "CoreServices", "-framework", "CoreText",
      "-framework", "Metal", "-framework", "QuartzCore", "-framework", "Security",
      "-lobjc", "-lc++",
    ]
  elif defined(linux):
    config.linkerArgs =
      pkgConfigFlags(
        "libs",
        XorgDependencies.splitWhitespace() & WaylandDependencies.splitWhitespace() &
          AuxDependencies.splitWhitespace(),
      )
      .splitWhitespace() & @["-lutil", "-lstdc++", "-pthread"]
  elif defined(freebsd):
    config.linkerArgs = @["-lutil", "-lbacktrace", "-lc++", "-pthread"]
  elif defined(windows):
    config.linkerArgs = @[
      "-lstdc++", "-lpsapi", "-lws2_32", "-luser32", "-lgdi32", "-lshell32", "-lole32",
      "-limm32",
    ]
  config.libraryNameStrdefine = true
  # -d:merenda.bindingsOnly regenerates bindings for an existing library.
  when not defined(merenda.bindingsOnly):
    # Binny scans this directory for compiler metadata. A previous set of
    # compiler flags or imports can leave extra modules in it.
    let producerCache = config.nativeBuildDir / "producer"
    if dirExists(producerCache):
      rmDir(producerCache)
    config.buildNativeDynlib()
  config.stageNativeDynlib(nimkitDynlibDir)
