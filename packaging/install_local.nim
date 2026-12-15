## Build and install a Merenda desktop app for the current user.

import std/[os, osproc, sequtils, strutils, tempfiles]

when defined(linux) or defined(bsd) or defined(windows):
  import std/sha1

when defined(windows):
  import std/winlean
else:
  proc lockFile(fd, operation: cint): cint {.importc: "flock", header: "<sys/file.h>".}

type InstallApp = object
  command, name, source, icon, features, categories: string
  sharedNimkit: bool

const apps = [
  InstallApp(
    command: "fixpoint",
    name: "Fixpoint",
    source: "apps/fixpoint/fixpoint.nim",
    icon: "apps/fixpoint/fixpoint-icon.png",
    features: "chronos",
    categories: "Network;News;",
    sharedNimkit: true,
  ),
  InstallApp(
    command: "yoggy",
    name: "Yoggy",
    source: "apps/yoggy/yoggy.nim",
    icon: "apps/yoggy/yoggy-icon.png",
    features: "yoggy",
    categories: "Development;Documentation;",
    sharedNimkit: true,
  ),
  InstallApp(
    command: "kosmo",
    name: "Kosmo",
    source: "src/merenda/kosmo/kosmo.nim",
    icon: "data/kosmo-icon.png",
    features: "kosmo,chronos",
    categories: "Development;TextEditor;",
    # Keep standalone Kosmo builds available on older Nim toolchains.
    sharedNimkit: (NimMajor, NimMinor, NimPatch) > (2, 4, 2),
  ),
]

const nimkitLibraryName = "libmerenda_nimkit" & DynlibFormat.splitFile.ext

proc run(tool: string, args: openArray[string], workingDir = "") =
  let process = startProcess(
    tool, workingDir = workingDir, args = args, options = {poParentStreams, poUsePath}
  )
  defer:
    process.close()
  let code = process.waitForExit()
  if code != 0:
    raise newException(IOError, tool & " exited with status " & $code)

proc requireNewerTool(tool, versionPrefix: string, minimum: array[3, int]) =
  let required = $minimum[0] & "." & $minimum[1] & "." & $minimum[2]
  let (output, code) = execCmdEx(tool & " --version")
  if code == 0:
    for line in output.splitLines():
      if line.startsWith(versionPrefix):
        let fields = line[versionPrefix.len .. ^1].splitWhitespace()
        if fields.len > 0:
          let found = fields[0]
          let parts = found.split('-', maxsplit = 1)[0].split('.')
          if parts.len == 3:
            let version =
              (parts[0].parseInt(), parts[1].parseInt(), parts[2].parseInt())
            if version > (minimum[0], minimum[1], minimum[2]):
              return
            raise newException(
              IOError, tool & " must be newer than " & required & "; found " & found
            )
  raise newException(
    IOError, "could not verify " & tool & " version (requires > " & required & ")"
  )

proc installDirectory(variable, default: string): string =
  let override = getEnv(variable)
  absolutePath(expandTilde((if override.len == 0: default else: override)))

when defined(linux) or defined(bsd) or defined(windows):
  proc installDataDirectory(): string =
    let dataDir = getDataDir()
    if dataDir.isAbsolute:
      dataDir
    else:
      getHomeDir() / ".local" / "share"

proc replaceFile(source, target: string) =
  ## Stage beside the destination so replacement works across filesystems.
  createDir(target.parentDir)
  let stage = createTempDir(".merenda-", "", target.parentDir)
  defer:
    removeDir(stage)
  let stagedFile = stage / target.extractFilename
  copyFileWithPermissions(source, stagedFile)
  moveFile(stagedFile, target)

when defined(macosx):
  const desktopAppPlist = staticRead("macos/desktop-app.plist")

  proc buildMacBundle(app: InstallApp, binary, buildDir, library: string) =
    let
      bundleName = app.name & ".app"
      stagingDir = buildDir / ".bundle"
      bundle = stagingDir / bundleName
      contents = bundle / "Contents"
      binaries = contents / "MacOS"
      resources = contents / "Resources"

    removeDir(stagingDir)
    defer:
      removeDir(stagingDir)
    createDir(binaries)
    createDir(resources)
    copyFileWithPermissions(binary, binaries / app.command)
    copyFile("packaging/macos" / (app.name & ".icns"), resources / "AppIcon.icns")
    writeFile(
      contents / "Info.plist",
      desktopAppPlist.multiReplace(("$NAME", app.name), ("$COMMAND", app.command)),
    )
    if library.len > 0:
      let frameworks = bundle / "Contents" / "Frameworks"
      let installedLibrary = frameworks / library.extractFilename
      createDir(frameworks)
      copyFileWithPermissions(library, installedLibrary)
      run("codesign", ["--force", "--sign", "-", installedLibrary])
    run("codesign", ["--force", "--sign", "-", bundle])
    run("codesign", ["--verify", "--deep", "--strict", bundle])
    let builtBundle = buildDir / bundleName
    removeDir(builtBundle)
    moveDir(bundle, builtBundle)
    echo "Built ", builtBundle

  proc installMacBundle(app: InstallApp, builtBundle: string) =
    let
      prefix = app.command.toUpperAscii()
      appDir = installDirectory(prefix & "_INSTALL_DIR", getHomeDir() / "Applications")
      binDir = installDirectory(prefix & "_BIN_DIR", getHomeDir() / ".local" / "bin")
      bundleName = builtBundle.extractFilename
      installedBundle = appDir / bundleName
      installedCommand = binDir / app.command
    createDir(appDir)
    createDir(binDir)
    let
      appStage = createTempDir("." & app.command & "-", "", appDir)
      bundle = appStage / bundleName
      previousBundle = appStage / "previous.app"
    defer:
      if not dirExists(previousBundle) and not symlinkExists(previousBundle):
        removeDir(appStage)
    let
      binStage = createTempDir("." & app.command & "-", "", binDir)
      link = binStage / app.command
    defer:
      removeDir(binStage)
    run("ditto", [builtBundle, bundle])
    run("codesign", ["--verify", "--deep", "--strict", bundle])
    createSymlink(installedBundle / "Contents" / "MacOS" / app.command, link)

    let replacing = dirExists(installedBundle) or symlinkExists(installedBundle)
    if replacing:
      moveDir(installedBundle, previousBundle)
    try:
      moveDir(bundle, installedBundle)
      try:
        moveFile(link, installedCommand)
      except OSError:
        removeDir(installedBundle)
        raise
    except OSError:
      if replacing:
        moveDir(previousBundle, installedBundle)
      raise
    if symlinkExists(previousBundle):
      removeFile(previousBundle)
    elif replacing:
      removeDir(previousBundle)
    echo "Installed ", installedBundle
    echo "Linked ", installedCommand

when defined(linux) or defined(bsd):
  func desktopExec*(path: string): string =
    ## Exec argument quoting precedes escaping the desktop entry string value.
    var argument = "\""
    for ch in path.replace("%", "%%"):
      if ch in {'"', '\\', '$', '`'}:
        argument.add '\\'
      argument.add ch
    argument.add '"'
    argument.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r").replace(
      "\t", "\\t"
    )

  proc installDesktopEntry(app: InstallApp, binary, buildDir: string) =
    let
      dataDir = installDataDirectory()
      iconName = "io.github.elcritch." & app.command
      icon = dataDir / "icons" / "hicolor" / "512x512" / "apps" / (iconName & ".png")
      filename = app.name & ".desktop"
      launcher = dataDir / "applications" / filename
      stage = createTempDir("merenda-desktop-", "")
      entry = stage / filename
    defer:
      removeDir(stage)
    writeFile(
      entry,
      "[Desktop Entry]\nType=Application\nName=" & app.name & "\nExec=" &
        desktopExec(binary) & "\nIcon=" & iconName & "\nTerminal=false\nStartupWMClass=" &
        app.name & "\nCategories=" & app.categories & "\n",
    )
    replaceFile(buildDir / app.icon.extractFilename, icon)
    replaceFile(entry, launcher)
    echo "Installed ", launcher

when defined(windows):
  proc compileIcon(app: InstallApp, buildDir: string): string =
    let
      resourceDir = absolutePath(app.icon.parentDir)
      script = app.command & ".rc"
      resource = buildDir / (app.command & ".res")
    run("windres", ["-O", "coff", script, "-o", resource], workingDir = resourceDir)
    relativePath(resource, getCurrentDir())

  proc installWindowsShortcut(app: InstallApp, binary: string) =
    putEnv("MERENDA_SHORTCUT_NAME", app.name)
    putEnv("MERENDA_SHORTCUT_TARGET", binary)
    run(
      "powershell.exe",
      [
        "-NoProfile", "-NonInteractive", "-Command",
        """
$ErrorActionPreference = 'Stop'
$programs = [Environment]::GetFolderPath('Programs', 'Create')
$link = Join-Path $programs ($env:MERENDA_SHORTCUT_NAME + '.lnk')
$shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
$shortcut.TargetPath = $env:MERENDA_SHORTCUT_TARGET
$shortcut.IconLocation = $env:MERENDA_SHORTCUT_TARGET + ',0'
$shortcut.Save()
Write-Output ('Installed ' + $link)
""",
      ],
    )

proc build(app: InstallApp, buildDir: string, forRelease = false) =
  echo "Building ", app.name
  when defined(macosx):
    if app.command == "kosmo" and not forRelease:
      var args = @["packaging/macos/install-local.sh", "build"]
      if app.sharedNimkit:
        args.add "--nimkit-dynlib"
      run("bash", args)
      return

  createDir(buildDir)
  let
    cacheName =
      if forRelease:
        app.command & "-release-" & getEnv("MERENDA_MACOS_ARCH", hostCPU)
      else:
        app.command & "-local-build"
    cacheDir = absolutePath("deps/.nimcache" / cacheName)
    binary = cacheDir / addFileExt(app.command, ExeExt)
  createDir(cacheDir)
  var flags = @["c", "--hints:off", "--nimcache:" & cacheDir, "--out:" & binary]
  if forRelease:
    flags.add "--opt:size"
    if app.command == "kosmo":
      var version = getEnv("KOSMO_RELEASE_VERSION", "0.0.0")
      version.removePrefix('v')
      let revision = getEnv("GITHUB_SHA")
      flags.add [
        "--debugger:native",
        "--lineTrace:off",
        "--stackTrace:off",
        "-d:nimStackTraceOverride",
        "-d:moe.embedded",
        "-d:KosmoVersion=" & version,
        "-d:KosmoGitHashOverride=" & revision[0 ..< min(revision.len, 12)],
      ]
    else:
      flags.add "--debugger:off"
    when defined(macosx):
      let arch = getEnv("MERENDA_MACOS_ARCH")
      if arch.len > 0:
        let cpu = (if arch == "x86_64": "amd64" else: arch)
        flags.add ["--cpu:" & cpu, "--passC:-arch " & arch, "--passL:-arch " & arch]
    when defined(windows):
      # MinGW's C++ linker can switch back to a dynamic pthread runtime after
      # -static-libstdc++. Keep all compiler runtimes static for release builds.
      flags.add "--passL:-static"
      if getEnv("KOSMO_WINDOWS_RENDERER") == "software":
        flags.add "-d:merenda.softwareRenderer"
  var library: string
  if app.sharedNimkit or forRelease:
    let builtLibrary = buildDir.parentDir / nimkitLibraryName
    when defined(macosx):
      library = cacheDir / builtLibrary.extractFilename
      flags.add "-d:nativeLibrary=@executable_path/../Frameworks/" &
        library.extractFilename
    elif defined(linux) or defined(bsd) or defined(windows):
      # Release apps ship together. Independent local installs need distinct names.
      if forRelease:
        library = buildDir / nimkitLibraryName
      else:
        let fingerprint = $secureHashFile(builtLibrary)
        library =
          buildDir /
          (app.command & "-nimkit-" & fingerprint & builtLibrary.splitFile.ext)
      flags.add "-d:nativeLibrary=" & library.extractFilename
      when defined(linux) or defined(bsd):
        flags.add "--passL:" & quoteShell("-Wl,-rpath,$ORIGIN")
    copyFileWithPermissions(builtLibrary, library)
    flags.add "-d:merenda.nimkitDynlib"
  when defined(windows):
    flags.add ["--cc:gcc", "--passL:" & compileIcon(app, cacheDir)]
    if app.command != "yoggy":
      flags.add "--app:gui"
  when defined(freebsd):
    flags.add "--passL:-L/usr/local/lib -Wl,-rpath,/usr/local/lib"
  flags.add app.source
  run("nim", flags)

  when defined(macosx):
    if app.command == "kosmo":
      # The release workflow packages Kosmo's plist, debugger symbols and entitlements.
      moveFile(binary, buildDir / app.command)
    else:
      buildMacBundle(app, binary, buildDir, library)
  elif defined(linux) or defined(bsd) or defined(windows):
    when defined(linux) or defined(bsd):
      copyFile(app.icon, buildDir / app.icon.extractFilename)
    if app.command == "kosmo":
      let docs =
        if forRelease:
          buildDir
        else:
          buildDir / "notices"
      createDir(docs / "text-library-licenses")
      copyFile("data/FONT-LICENSES.md", docs / "FONT-LICENSES.md")
      copyDir("data/font-licenses", docs / "font-licenses")
      copyFile("deps/harfnim/LICENSE", docs / "text-library-licenses" / "harfnim.txt")
    let builtBinary = buildDir / binary.extractFilename
    moveFile(binary, builtBinary)
    if library.len > 0 and not forRelease:
      writeFile(buildDir / "nimkit-library.txt", library.extractFilename & "\n")
    echo "Built ", builtBinary
  else:
    raise newException(IOError, "unsupported OS: " & hostOS)

proc install(app: InstallApp, buildDir: string) =
  let buildFirst = "run nim build_apps " & app.command & " first"
  when defined(macosx):
    let builtBundle = buildDir / (app.name & ".app")
    if not dirExists(builtBundle):
      raise newException(IOError, "missing " & builtBundle & "; " & buildFirst)
    if app.command == "kosmo":
      run("bash", ["packaging/macos/install-local.sh", "install"])
    else:
      installMacBundle(app, builtBundle)
  elif defined(linux) or defined(bsd) or defined(windows):
    let binary = buildDir / addFileExt(app.command, ExeExt)
    if not fileExists(binary):
      raise newException(IOError, "missing " & binary & "; " & buildFirst)
    var library: string
    if app.sharedNimkit:
      let manifest = buildDir / "nimkit-library.txt"
      if not fileExists(manifest):
        raise newException(IOError, "missing " & manifest & "; " & buildFirst)
      let libraryName = readFile(manifest).strip()
      library = buildDir / libraryName
      if libraryName != libraryName.extractFilename or not fileExists(library):
        raise newException(
          IOError, "missing NimKit library in " & buildDir & "; " & buildFirst
        )
    when defined(windows):
      let defaultDir = getEnv("LOCALAPPDATA") / "Programs" / "Merenda" / "bin"
    else:
      let defaultDir = getHomeDir() / ".local" / "bin"
    let
      installDir =
        installDirectory(app.command.toUpperAscii() & "_INSTALL_DIR", defaultDir)
      installed = installDir / binary.extractFilename
    if app.command == "kosmo":
      let builtDocs = buildDir / "notices"
      let docs =
        installDirectory("KOSMO_DOC_DIR", installDataDirectory() / "doc" / app.command)
      replaceFile(builtDocs / "FONT-LICENSES.md", docs / "FONT-LICENSES.md")
      copyDir(builtDocs / "font-licenses", docs / "font-licenses")
      replaceFile(
        builtDocs / "text-library-licenses" / "harfnim.txt",
        docs / "text-library-licenses" / "harfnim.txt",
      )
    if library.len > 0:
      let installedLibrary = installDir / library.extractFilename
      if not fileExists(installedLibrary):
        replaceFile(library, installedLibrary)
    replaceFile(binary, installed)
    echo "Installed ", installed
    when defined(windows):
      installWindowsShortcut(app, installed)
    else:
      installDesktopEntry(app, installed, buildDir)
  else:
    raise newException(IOError, "unsupported OS: " & hostOS)

proc installDependencies(selected: openArray[InstallApp], sharedNimkit: bool) =
  if sharedNimkit:
    requireNewerTool("atlas", "version: ", [0, 16, 0])
  var features: seq[string]
  for app in selected:
    for feature in app.features.split(','):
      if feature notin features:
        features.add feature
  if sharedNimkit and "chronos" notin features:
    features.add "chronos"

  let featureArg = "--features:" & features.join(",")
  try:
    run("atlas", ["install", "-tk", featureArg])
  except IOError:
    stderr.writeLine "Atlas install failed, retrying with dependency updates"
    run("atlas", ["install", "-tuk", featureArg])

proc needsNimkitBuild*(buildRoot: string, needsTerminal: bool): bool =
  let
    library = buildRoot / nimkitLibraryName
    bindings = buildRoot / "libmerenda_nimkit_bindings"
  if not fileExists(library) or not fileExists(bindings / "merenda_nimkit_abi.nim"):
    return true
  if needsTerminal:
    # Builds without the terminal feature still export file link helpers.
    let terminal = bindings / "merenda_nimkit_terminal.nim"
    if not fileExists(terminal) or "TerminalView" notin readFile(terminal):
      return true

  # A checkout can change the exported API without removing the old bindings.
  # Only changes to the producer should invalidate an otherwise usable library.
  let src = buildRoot.parentDir / "src" / "merenda"
  for path in [src / "nimkit.nim", src / "build" / "dynlib.nim"]:
    if fileNewer(path, library):
      return true
  for path in walkDirRec(src / "nimkit"):
    if path.splitFile.ext in [".nim", ".css", ".json"] and fileNewer(path, library):
      return true

proc buildApps(selected: openArray[InstallApp], buildRoot: string, skipAtlas: bool) =
  let sharedNimkit = selected.anyIt(it.sharedNimkit)
  if sharedNimkit:
    requireNewerTool("nim", "Nim Compiler Version ", [2, 4, 2])
  if not skipAtlas:
    installDependencies(selected, sharedNimkit)

  if sharedNimkit and buildRoot.needsNimkitBuild(selected.anyIt(it.command == "kosmo")):
    echo "Building the NimKit shared library"
    run("nim", ["buildDynlib"])
  for app in selected:
    build(app, buildRoot / app.command)

proc runApps(
    action: string,
    selected: openArray[InstallApp],
    buildRoot: string,
    skipAtlas, skipBuild: bool,
) =
  # Hold the workspace lock while publishing or reading app artifacts.
  createDir(buildRoot)
  let lockPath = buildRoot / ".local-apps.lock"
  when defined(windows):
    var handle: Handle
    while true:
      handle = createFileW(
        newWideCString(lockPath),
        GENERIC_WRITE,
        0,
        nil,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        Handle(0),
      )
      if handle != INVALID_HANDLE_VALUE:
        break
      let error = osLastError()
      if error != OSErrorCode(32): # ERROR_SHARING_VIOLATION
        raiseOSError(error, lockPath)
      sleep(100)
    defer:
      discard closeHandle(handle)
  else:
    let lock = open(lockPath, fmAppend)
    defer:
      lock.close()
    const lockExclusive = 2.cint # LOCK_EX
    if lockFile(lock.getFileHandle(), lockExclusive) != 0:
      raiseOSError(osLastError(), lockPath)

  # Finish every selected build before replacing any installed app.
  if not skipBuild:
    buildApps(selected, buildRoot, skipAtlas)
  if action == "install":
    for app in selected:
      install(app, buildRoot / app.command)

when isMainModule:
  if paramCount() == 2 and paramStr(1) == "release":
    for app in apps:
      if app.command == paramStr(2):
        build(app, absolutePath("build/release"), forRelease = true)
        quit(QuitSuccess)
    quit("Unknown release app: " & paramStr(2), QuitFailure)
  const usage =
    "Usage: install_local build|install fixpoint|yoggy|kosmo [...] [--skip-atlas]" &
    " [--skip-build (install only)]"
  if paramCount() < 2 or paramStr(1) notin ["build", "install"]:
    quit(usage, QuitFailure)
  let action = paramStr(1)
  var skipAtlas = false
  var skipBuild = false
  var selected: seq[InstallApp]
  var names: seq[string]
  for index in 2 .. paramCount():
    let name = paramStr(index)
    if name in ["--skip-atlas", "-d:skipAtlas"]:
      skipAtlas = true
      continue
    if name in ["--skip-build", "-d:skipBuild"]:
      if action != "install":
        quit("--skip-build is only valid for install_apps", QuitFailure)
      skipBuild = true
      continue
    if name notin names:
      for app in apps:
        if app.command == name:
          selected.add app
          names.add name
          break
      if name notin names:
        quit(
          "Unknown app: " & name & ". Choose fixpoint, yoggy, or kosmo.", QuitFailure
        )
  if selected.len == 0:
    quit(usage, QuitFailure)
  try:
    runApps(action, selected, absolutePath("build"), skipAtlas, skipBuild)
  except CatchableError as error:
    quit(action & "_apps: " & error.msg, QuitFailure)
