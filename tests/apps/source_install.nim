import std/[os, osproc, strutils, tempfiles, times, unittest]
import ../../packaging/install_local

suite "Source app builds":
  test "App symbols are opt-in and default to compact information":
    let compiler = findExe("nim")
    if compiler.len == 0:
      skip()
    else:
      let
        root = createTempDir("merenda-flags-", "")
        repo = currentSourcePath().parentDir.parentDir.parentDir
      defer:
        removeDir(root)

      # Generate compile and link commands without needing cross toolchains.
      proc plan(flags: varargs[string]): string =
        var args = @[
          compiler,
          "c",
          "--compileOnly",
          "--cpu:amd64",
          "--nimcache:" & root,
          "--out:" & root / "probe",
        ]
        args.add flags
        args.add "src/merenda/config.nim"
        let run = execCmdEx(quoteShellCommand(args), workingDir = repo)
        if run.exitCode != 0:
          raise newException(IOError, run.output)
        readFile(root / "probe.json")

      const
        symbols = "-d:debugSymbols"
        rich = "-d:fullDebugSymbols"
      let
        plain = plan("--os:macosx", "--cc:clang")
        detailOnly = plan("--os:macosx", "--cc:clang", rich)
        full = plan("--os:macosx", "--cc:clang", symbols, rich)
        fullGcc = plan("--os:linux", "--cc:gcc", symbols, rich)
        library = plan("--os:linux", "--cc:gcc", "--app:staticlib", symbols)
        linux = plan("--os:linux", "--cc:gcc", "--opt:size", "--debugger:native")
        mac = plan("--os:macosx", "--cc:clang", symbols)
        mingw = plan("--os:windows", "--cc:gcc", "-d:mingw", symbols)
      check " -g " notin plain
      check "-gline-tables-only" notin plain
      check " -g " notin detailOnly
      check " -g " in full
      check "-gline-tables-only" notin full
      check "-Wl,-dead_strip" notin full
      check " -g1 " notin fullGcc
      check "-Wl,--gc-sections" notin fullGcc
      check " -g1 " notin library
      check "-ffunction-sections" notin library
      check " -g1 " in linux
      check "-Wl,--gc-sections" in linux
      check "-Wl,--compress-debug-sections=zlib" in linux
      check "-gline-tables-only" in mac
      check "-Wl,-dead_strip" in mac
      check " -g1 " in mingw
      check "-DHAVE_DECL__PGMPTR=1" in mingw

  test "NimKit build forwards the default and explicitly selected backends":
    let
      root = createTempDir("merenda-backend-", "")
      dynlib =
        currentSourcePath().parentDir.parentDir.parentDir / "src" / "merenda" / "build" /
        "dynlib.nim"
    defer:
      removeDir(root)
    writeFile(
      root / "backend_helper.nim",
      "proc exec(command: string) = writeFile(\"backend-command.txt\", command)\n" &
        "include " & dynlib.escape() & "\n" & "proc testBuild*() = buildNimkitDynlib()\n",
    )
    writeFile(root / "probe.nims", "import backend_helper\ntestBuild()\n")
    let compiler = findExe("nim")
    # Windows CI runs tests that were built on another machine, without Nim.
    if compiler.len == 0:
      skip()
    else:
      for (flag, expected) in [
        ("", (when (NimMajor, NimMinor, NimPatch) >= (2, 4, 4): "ic" else: "c")),
        ("-d:merenda.nimkitBackend=c", "c"),
        ("-d:merenda.nimkitBackend=ic", "ic"),
      ]:
        let run = execCmdEx(
          compiler.quoteShell() & " e --skipParentCfg --skipProjCfg " & flag &
            " probe.nims",
          workingDir = root,
        )
        checkpoint(run.output)
        require run.exitCode == 0
        let command = readFile(root / "backend-command.txt")
        check ("-d:merenda.nimkitBackend=" & expected) in command

  test "A terminal app reuses a current NimKit build with terminal bindings":
    let
      root = createTempDir("merenda-build-", "")
      src = root / "src" / "merenda"
      build = root / "build"
      bindings = build / "libmerenda_nimkit_bindings"
      library = build / ("libmerenda_nimkit" & DynlibFormat.splitFile.ext)
      terminal = bindings / "merenda_nimkit_terminal.nim"
    defer:
      removeDir(root)
    createDir(src / "build")
    createDir(src / "services")
    createDir(src / "nimkit" / "controls")
    createDir(bindings)
    writeFile(src / "nimkit.nim", "")
    writeFile(src / "build" / "dynlib.nim", "")
    let downloads = src / "services" / "urlassetdownloads.nim"
    writeFile(downloads, "")
    writeFile(src / "services" / "urlassets.nim", "")
    writeFile(src / "services" / "urlassettypes.nim", "")
    writeFile(library, "")
    writeFile(bindings / "merenda_nimkit_abi.nim", "")
    writeFile(terminal, "export terminalfilelinks")
    let built = getTime() + initDuration(seconds = 10)
    setLastModificationTime(library, built)
    check build.needsNimkitBuild(false)
    writeFile(bindings / "merenda_nimkit_urlassets.nim", "")
    check not build.needsNimkitBuild(false)
    check build.needsNimkitBuild(true)
    writeFile(terminal, "export views.TerminalView")
    let app = src / "editor.nim"
    writeFile(app, "")
    setLastModificationTime(app, built + initDuration(seconds = 10))
    check not build.needsNimkitBuild(true)
    setLastModificationTime(downloads, built + initDuration(seconds = 10))
    check build.needsNimkitBuild(false)
    setLastModificationTime(downloads, built - initDuration(seconds = 1))
    check not build.needsNimkitBuild(false)
    let menu = src / "nimkit" / "controls" / "menus.nim"
    writeFile(menu, "")
    setLastModificationTime(menu, built + initDuration(seconds = 10))
    check build.needsNimkitBuild(true)

  when defined(linux) or defined(bsd):
    test "executable paths preserve spaces, percent signs, quotes and backslashes":
      check desktopExec("/home/A B/100%/fixpoint") == "\"/home/A B/100%%/fixpoint\""
      check desktopExec("/home/\"A\"\\B/$docs/yoggy") ==
        "\"/home/\\\\\"A\\\\\"\\\\\\\\B/\\\\$docs/yoggy\""
