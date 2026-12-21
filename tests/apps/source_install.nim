import std/[os, tempfiles, times, unittest]
import ../../packaging/install_local

suite "Source app builds":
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
