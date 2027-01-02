import std/unittest

when (defined(linux) or defined(bsd)) and not defined(android):
  import std/[monotimes, os, osproc, re, streams, strutils, times]

import merenda/nimkit/controls/globalmenu
import merenda/nimkit/controls/nativemenus as nativeMenus

suite "nimkit global menu":
  test "key equivalents become GDK key names":
    check dbusMenuKeyName("s") == "s"
    check dbusMenuKeyName("S") == "s"
    check dbusMenuKeyName("\r") == "Return"
    check dbusMenuKeyName(",") == "comma"
    check dbusMenuKeyName("\xEF\x9C\x80") == "Up" # U+F700
    check dbusMenuKeyName("\xEF\x9C\x87") == "F4" # U+F707
    check dbusMenuKeyName("\xEF\x9C\xA8") == "Delete" # U+F728
    check dbusMenuKeyName("").len == 0

  test "labels keep their underscores":
    check dbusMenuLabel("Save_As") == "Save__As"

  when (defined(linux) or defined(bsd)) and not defined(android):
    proc sampleMenu(runs: ptr int): NativeMenuDescription =
      let newAction = proc() =
        inc runs[]
      let file = NativeMenuDescription(
        title: "File",
        items: @[
          NativeMenuItemDescription(
            title: "New",
            enabled: true,
            keyEquivalent: "n",
            modifiers: {nmmControl},
            activate: newAction,
          ),
          NativeMenuItemDescription(separator: true, enabled: true),
          NativeMenuItemDescription(title: "Recent", enabled: true, state: nmisOn),
          NativeMenuItemDescription(
            title: "Hidden",
            enabled: true,
            hidden: true,
            activate: proc() =
              runs[] += 100,
          ),
        ],
      )
      NativeMenuDescription(
        items: @[NativeMenuItemDescription(title: "File", enabled: true, submenu: file)]
      )

    test "a description becomes dbusmenu nodes":
      var runs = 0
      let exported = globalMenuNodes(sampleMenu(addr runs))
      check exported.nodes.len == 6
      check exported.nodes[0].kids == @[1'i32]
      let file = exported.nodes[1]
      check file.label == "File" and file.submenu
      check file.kids == @[2'i32, 3, 4, 5]
      let newItem = exported.nodes[2]
      check newItem.shortcut == @["Control", "n"]
      check newItem.enabled
      check exported.nodes[3].separator
      check exported.nodes[4].toggleState == 1
      check not exported.nodes[4].enabled # No action to run.
      check not exported.nodes[5].visible
      exported.actions[2]()
      check runs == 1
      check exported.menus[1] != nil

    test "MERENDA_GLOBAL_MENU=0 keeps the menu in the window":
      let previous = getEnv(GlobalMenuEnv)
      putEnv(GlobalMenuEnv, "0")
      defer:
        putEnv(GlobalMenuEnv, previous)
      check not startGlobalMenu(@[globalMenuRoot()], nil)
      check not globalMenuRunning()

    test "a panel can choose visible items until the global menu stops":
      if findExe("dbus-daemon").len == 0 or findExe("gdbus").len == 0:
        skip()
      else:
        let daemon = startProcess(
          "dbus-daemon",
          args = ["--session", "--nofork", "--print-address=1"],
          options = {poUsePath},
        )
        defer:
          daemon.terminate()
          discard daemon.waitForExit()
          daemon.close()
        let address = daemon.outputStream.readLine().strip
        let previousBus = getEnv("DBUS_SESSION_BUS_ADDRESS")
        let previousMenu = getEnv(GlobalMenuEnv)
        putEnv("DBUS_SESSION_BUS_ADDRESS", address)
        putEnv(GlobalMenuEnv, "1")
        defer:
          nativeMenus.installNativeMenus(nil, nil, nil)
          putEnv("DBUS_SESSION_BUS_ADDRESS", previousBus)
          putEnv(GlobalMenuEnv, previousMenu)

        var runs = 0
        nativeMenus.installNativeMenus(sampleMenu(addr runs), nil, nil)
        check globalMenuRunning()
        let name = globalMenuBusName()
        check name.startsWith(":")

        proc menuCall(args: varargs[string]): string =
          var command = @[
            "gdbus", "call", "--address", address, "--dest", name, "--object-path",
            "/MenuBar", "--method",
          ]
          command.add args[0]
          command.add "--"
          command.add args[1 .. ^1]
          execProcess(quoteShellCommand(command))

        let layout = menuCall("com.canonical.dbusmenu.GetLayout", "0", "-1", "@as []")
        check "'File'" in layout
        check "'New'" in layout
        check "'separator'" in layout
        check "'Control', 'n'" in layout
        var found: array[1, string]
        require layout.find(re"\((\d+), \{'label': <'Hidden'>", found) >= 0
        discard
          menuCall("com.canonical.dbusmenu.Event", found[0], "clicked", "<0>", "0")
        require layout.find(re"\((\d+), \{'label': <'New'>", found) >= 0
        discard
          menuCall("com.canonical.dbusmenu.Event", found[0], "clicked", "<0>", "0")

        let deadline = getMonoTime() + initDuration(seconds = 60)
        while runs == 0 and getMonoTime() < deadline:
          discard nativeMenus.pollNativeMenus()
          sleep(10)
        check runs == 1
        # No registrar runs on this bus, so the menu stays in the window.
        check not nativeMenus.nativeMenusShown()
        nativeMenus.installNativeMenus(nil, nil, nil)
        check not globalMenuRunning()
        check globalMenuBusName().len == 0
        check takeGlobalMenuEvents().len == 0
  else:
    test "platforms without dbusmenu leave the event loop alone":
      proc unexpectedWake() {.nimcall, gcsafe, raises: [].} =
        doAssert false, "an inactive global menu woke the event loop"

      nativeMenus.installNativeMenuWaker(unexpectedWake)
      check not startGlobalMenu(@[globalMenuRoot()], unexpectedWake)
      check not globalMenuRunning()
