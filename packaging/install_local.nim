## Build and install a Merenda desktop app for the current user.

import std/[os, osproc, strutils, tempfiles]

type InstallApp = object
  command, name, source, icon, features, categories: string

const apps = [
  InstallApp(
    command: "fixpoint",
    name: "Fixpoint",
    source: "apps/fixpoint/fixpoint.nim",
    icon: "apps/fixpoint/fixpoint-icon.png",
    features: "chronos",
    categories: "Network;News;",
  ),
  InstallApp(
    command: "yoggy",
    name: "Yoggy",
    source: "apps/yoggy/yoggy.nim",
    icon: "apps/yoggy/yoggy-icon.png",
    features: "yoggy",
    categories: "Development;Documentation;",
  ),
  InstallApp(
    command: "kosmo",
    name: "Kosmo",
    source: "src/merenda/kosmo/kosmo.nim",
    icon: "data/kosmo-icon.png",
    features: "kosmo,chronos",
    categories: "Development;TextEditor;",
  ),
]

proc run(tool: string, args: openArray[string], workingDir = "") =
  let process = startProcess(
    tool, workingDir = workingDir, args = args, options = {poParentStreams, poUsePath}
  )
  defer:
    process.close()
  let code = process.waitForExit()
  if code != 0:
    raise newException(IOError, tool & " exited with status " & $code)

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
  proc installMacBundle(app: InstallApp, binary, buildDir: string) =
    let
      prefix = app.command.toUpperAscii()
      appDir = installDirectory(prefix & "_INSTALL_DIR", getHomeDir() / "Applications")
      binDir = installDirectory(prefix & "_BIN_DIR", getHomeDir() / ".local" / "bin")
      bundleName = app.name & ".app"
      installedBundle = appDir / bundleName
      installedCommand = binDir / app.command
      iconbundler = buildDir / "iconbundler"
      icon = buildDir / app.icon.extractFilename

    run(
      "nim",
      [
        "c",
        "--skipParentCfg",
        "--hints:off",
        "--out:" & iconbundler,
        "deps/iconbundler/src/iconbundler.nim",
      ],
    )
    copyFile(app.icon, icon)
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
    createDir(bundle)
    run(
      iconbundler,
      [
        app.command,
        binary,
        icon,
        "--name",
        app.name,
        "--bundle-id",
        "io.github.elcritch." & app.command,
        "--out",
        bundle,
      ],
    )
    run("codesign", ["--force", "--sign", "-", bundle])
    run("codesign", ["--verify", "--strict", bundle])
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
      entry = buildDir / filename
    writeFile(
      entry,
      "[Desktop Entry]\nType=Application\nName=" & app.name & "\nExec=" &
        desktopExec(binary) & "\nIcon=" & iconName & "\nTerminal=false\nStartupWMClass=" &
        app.name & "\nCategories=" & app.categories & "\n",
    )
    replaceFile(app.icon, icon)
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

proc install(app: InstallApp) =
  when defined(macosx):
    if app.command == "kosmo":
      run("bash", ["packaging/macos/install-local.sh"])
      return

  echo "Resolving ", app.name, " dependencies with Atlas"
  run("atlas", ["install", "-tuk", "--features:" & app.features])
  createDir("build")
  let
    buildDir = createTempDir(app.command & "-", ".install", absolutePath("build"))
    binary = buildDir / addFileExt(app.command, ExeExt)
  defer:
    removeDir(buildDir)
  var flags = @[
    "c",
    "--hints:off",
    "--nimcache:deps/.nimcache/" & app.command & "-local-install",
    "--out:" & binary,
  ]
  when defined(windows):
    flags.add ["--cc:gcc", "--passL:" & compileIcon(app, buildDir)]
    if app.command != "yoggy":
      flags.add "--app:gui"
  when defined(freebsd):
    flags.add "--passL:-L/usr/local/lib -Wl,-rpath,/usr/local/lib"
  flags.add app.source
  echo "Building ", app.name
  run("nim", flags)

  when defined(macosx):
    installMacBundle(app, binary, buildDir)
  elif defined(linux) or defined(bsd) or defined(windows):
    when defined(windows):
      let defaultDir = getEnv("LOCALAPPDATA") / "Programs" / "Merenda" / "bin"
    else:
      let defaultDir = getHomeDir() / ".local" / "bin"
    let
      installDir =
        installDirectory(app.command.toUpperAscii() & "_INSTALL_DIR", defaultDir)
      installed = installDir / binary.extractFilename
    if app.command == "kosmo":
      let docs =
        installDirectory("KOSMO_DOC_DIR", installDataDirectory() / "doc" / app.command)
      replaceFile("data/FONT-LICENSES.md", docs / "FONT-LICENSES.md")
      copyDir("data/font-licenses", docs / "font-licenses")
      replaceFile(
        "deps/harfnim/LICENSE", docs / "text-library-licenses" / "harfnim.txt"
      )
    replaceFile(binary, installed)
    echo "Installed ", installed
    when defined(windows):
      installWindowsShortcut(app, installed)
    else:
      installDesktopEntry(app, installed, buildDir)
  else:
    raise newException(IOError, "unsupported OS: " & hostOS)

when isMainModule:
  if paramCount() == 1:
    for app in apps:
      if app.command == paramStr(1):
        try:
          install(app)
          quit(QuitSuccess)
        except CatchableError as error:
          quit("install_" & app.command & ": " & error.msg, QuitFailure)
  quit("Usage: install_local fixpoint|yoggy|kosmo", QuitFailure)
