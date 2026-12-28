import std/[os, osproc, strutils, tempfiles, times, unittest]
import ../../packaging/install_local

suite "Source app builds":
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
    createDir(src / "nimkit" / "controls")
    createDir(bindings)
    writeFile(src / "nimkit.nim", "")
    writeFile(src / "build" / "dynlib.nim", "")
    writeFile(library, "")
    writeFile(bindings / "merenda_nimkit_abi.nim", "")
    writeFile(terminal, "export terminalfilelinks")
    let built = getTime() + initDuration(seconds = 10)
    setLastModificationTime(library, built)
    check not build.needsNimkitBuild(false)
    check build.needsNimkitBuild(true)
    writeFile(terminal, "export views.TerminalView")
    let app = src / "editor.nim"
    writeFile(app, "")
    setLastModificationTime(app, built + initDuration(seconds = 10))
    check not build.needsNimkitBuild(true)
    let menu = src / "nimkit" / "controls" / "menus.nim"
    writeFile(menu, "")
    setLastModificationTime(menu, built + initDuration(seconds = 10))
    check build.needsNimkitBuild(true)

  when defined(linux) or defined(bsd):
    test "executable paths preserve spaces, percent signs, quotes and backslashes":
      check desktopExec("/home/A B/100%/fixpoint") == "\"/home/A B/100%%/fixpoint\""
      check desktopExec("/home/\"A\"\\B/$docs/yoggy") ==
        "\"/home/\\\\\"A\\\\\"\\\\\\\\B/\\\\$docs/yoggy\""
