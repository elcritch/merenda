## NimScript entry point for Merenda projects and package manifests.
import std/[compilesettings, os, strutils]

const
  merendaSourceDir* = currentSourcePath.parentDir.parentDir
  merendaRoot = merendaSourceDir.parentDir.parentDir
  nimkitDynlibDir* = merendaRoot / "build"
  nimkitBindingsDir* = nimkitDynlibDir / "libmerenda_nimkit_bindings"
  urlAssetBackend {.strdefine: "merendaUrlAssetBackend".} = "chronos"
  openSslPrefix {.strdefine: "sigilsOpenSSLPrefix".} = ""
  # Binny's incremental backend requires Nim 2.4.4 or newer. On Windows it keeps
  # Siwin's unused Vulkan import, which stops the library from starting on PCs
  # without vulkan-1.dll.
  nimkitBackend {.strdefine: "merenda.nimkitBackend".} = (
    when (NimMajor, NimMinor, NimPatch) >= (2, 4, 4) and not defined(windows): "ic"
    else: "c"
  )
  terminalEnabled = defined(features.merenda.terminal)
  chronosDownloads = urlAssetBackend == "chronos"

proc addDownloadFlags(args: var seq[string]) =
  when chronosDownloads:
    args.add "-d:features.merenda.chronos"
  when openSslPrefix.len > 0:
    args.add "-d:sigilsOpenSSLPrefix=" & openSslPrefix
  when defined(chronosBearSSL):
    args.add "-d:chronosBearSSL"
  when defined(ssl):
    args.add "-d:ssl"
  when urlAssetBackend.len > 0:
    args.add "-d:merendaUrlAssetBackend=" & urlAssetBackend

proc addDependencyFeatureFlags(args: var seq[string]) =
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

proc buildNimkitDynlib*() =
  ## Run Binny with the compiler and package paths of the calling project.
  # Scanning a debug build's native symbols and metadata can exhaust the default
  # NimScript iteration budget before binding generation starts.
  var args = @[
    getCurrentCompilerExe(), "e", "--maxLoopIterationsVM:100000000",
    "-d:merendaBuildingNimkit",
  ]
  for path in querySettingSeq(MultipleValueSetting.searchPaths):
    args.add "--path:" & path
  when defined(merenda.devControl):
    args.add "-d:merenda.devControl"
  when defined(merenda.softwareRenderer):
    args.add "-d:merenda.softwareRenderer"
  when defined(merenda.bindingsOnly):
    args.add "-d:merenda.bindingsOnly"
  when defined(merenda.nimkitDebugInfo):
    args.add "-d:merenda.nimkitDebugInfo"
  args.add "-d:merenda.nimkitBackend=" & nimkitBackend
  args.addDownloadFlags()
  args.addDependencyFeatureFlags()
  when terminalEnabled:
    args.add "-d:features.merenda.terminal"
  args.add currentSourcePath
  exec quoteShellCommand(args)

# Nim runs config tasks while it is still loading compiler settings. Start Binny
# in a fresh NimScript VM so the library compiler sees the complete configuration.
when isMainModule:
  when defined(windows):
    import ./windowsdynlib
  else:
    import binny/native_dynlib/build
  when terminalEnabled:
    import std/json

  when defined(linux):
    from figdraw/build/tasks import
      pkgConfigFlags, XorgDependencies, WaylandDependencies, AuxDependencies

  const kitSources = merendaSourceDir / "nimkit"

  var config = initNativeDynlibBuildConfig(
    merendaSourceDir / "nimkit.nim",
    "libmerenda_nimkit",
    sourceRoot = kitSources / "bindings",
    # IC embeds its cache path in C object names. Keep Windows paths short.
    buildRoot =
      merendaRoot / "deps" / ".nimcache" /
      (when defined(windows): "m" else: "merenda-native"),
    bindingsPath = nimkitBindingsDir / "merenda_nimkit_abi.nim",
    exportConfigPath = kitSources / "bindings/native_dynlib.json",
    backend = nimkitBackend,
    # IC rejects a stale root within seconds. `nim c` would first recheck every
    # module, so a line-shifting edit would cost more than it saves.
    reusePreparedRoot = nimkitBackend == "ic",
  )
  # Binny matches the Nim C backend's names when it promotes archive symbols.
  # Register Sigils declarations here so Merenda controls the Binny revision.
  # Binny transfers CatchableErrors to the client. A Defect must stop the host
  # before an export can return a default result.
  config.nimArgs = @[
    "--mm:arc", "--exceptions:goto", "--panics:on", "-d:useMalloc", "--mangle:nim",
    "-d:features.sigils.binny", "-d:merendaBuildingNimkit",
  ]
  # Release archives ship native debug info separately for crash reports.
  when defined(merenda.nimkitDebugInfo):
    config.nimArgs.add "--debugger:native"
  else:
    config.nimArgs.add "--debugger:off"
  for path in querySettingSeq(MultipleValueSetting.searchPaths):
    config.nimArgs.add "--path:" & path
  when defined(merenda.devControl):
    config.nimArgs.add "-d:merenda.devControl"
  when defined(merenda.softwareRenderer):
    config.nimArgs.add "-d:merenda.softwareRenderer"
  config.nimArgs.addDownloadFlags()
  config.nimArgs.addDependencyFeatureFlags()
  when terminalEnabled:
    config.nimArgs.add "-d:features.merenda.terminal"
    let
      exports = parseJson(readFile(config.exportConfigPath))
      terminalExports =
        parseJson(readFile(kitSources / "bindings" / "terminal_dynlib.json"))
    for section, entries in terminalExports.pairs:
      for entry in entries.items:
        exports[section].add entry
    mkDir(config.nativeBuildDir)
    config.exportConfigPath = config.nativeBuildDir / "nimkit_exports.json"
    writeFile(config.exportConfigPath, $exports)
  when defined(macosx):
    config.linkerArgs = @[
      "-framework", "Cocoa", "-framework", "CoreFoundation", "-framework",
      "CoreGraphics", "-framework", "CoreServices", "-framework", "CoreText",
      "-framework", "Metal", "-framework", "OpenGL", "-framework", "QuartzCore",
      "-framework", "Security", "-lobjc", "-lc++",
    ]
    let arch = getEnv("MERENDA_MACOS_ARCH")
    if arch.len > 0:
      let cpu = (if arch == "x86_64": "amd64" else: arch)
      config.nimArgs.add ["--cpu:" & cpu, "--passC:-arch " & arch]
      config.linkerArgs.add ["-arch", arch]
  elif defined(linux):
    config.linkerArgs =
      pkgConfigFlags(
        "libs",
        XorgDependencies.splitWhitespace() & WaylandDependencies.splitWhitespace() &
          AuxDependencies.splitWhitespace(),
      )
      .splitWhitespace() & @["-lutil", "-lstdc++", "-pthread"]
  elif defined(freebsd):
    # FreeBSD's executable supplies environ from crt1. Override Binny's -z defs
    # and resolve all imports when the library loads, including in the CI smoke test.
    config.linkerArgs = @[
      "-L/usr/local/lib", "-Wl,-rpath,/usr/local/lib", "-lutil", "-lbacktrace", "-lc++",
      "-pthread", "-Wl,-z,undefs,-z,now",
    ]
  elif defined(windows):
    # MinGW's POSIX libgcc can add pthread references after our explicit
    # libraries. Keep the runtime static through the end of the DLL link.
    config.linkerArgs = @[
      "-static", "-lstdc++", "-lwinpthread", "-lpsapi", "-lws2_32", "-luser32",
      "-lgdi32", "-lshell32", "-lole32", "-limm32",
    ]
  # Chronos loads the system LibreSSL at runtime on macOS, and compiles BearSSL in.
  when not defined(windows) and not defined(macosx) and not defined(chronosBearSSL) and
      (chronosDownloads or terminalEnabled):
    when openSslPrefix.len > 0:
      config.linkerArgs.add "-L" & (openSslPrefix / "lib")
    config.linkerArgs.add ["-lssl", "-lcrypto"]
  config.libraryNameStrdefine = true
  # -d:merenda.bindingsOnly regenerates bindings for an existing library.
  when not defined(merenda.bindingsOnly):
    # Binny scans this directory for compiler metadata. A previous set of
    # compiler flags or imports can leave extra modules in it. IC builds keep
    # their cache: Binny reads only the modules of the current program.
    let producerCache = config.nativeBuildDir / "producer"
    if config.backend == "c" and dirExists(producerCache):
      rmDir(producerCache)
    config.buildNativeDynlib()
  let stagedLibrary = nimkitDynlibDir / config.libraryName
  mkDir(nimkitDynlibDir)
  mkDir(nimkitBindingsDir)
  cpFile(config.nativeLibraryPath, stagedLibrary)
  let layoutLibrary = getEnv("MERENDA_LAYOUT_LIBRARY", stagedLibrary)
  config.generateNativeDynlibBindings(libraryPath = layoutLibrary)
