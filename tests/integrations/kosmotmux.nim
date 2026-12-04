## Exercise a real control client and the same terminal documents used by the UI.
when defined(posix):
  import std/[monotimes, os, sequtils, strutils, tempfiles, times, unittest]
  import sigils/threads
  import merenda/foundation/[backrefs, mainthreadwork]
  import merenda/kosmo/[cliopen, kosmo]
  import merenda/nimkit
  import merenda/services/backgroundprocesses

  template awaitCondition(condition: untyped) =
    block:
      let deadline = getMonoTime() + initDuration(seconds = 15)
      while not (condition) and getMonoTime() < deadline:
        discard getCurrentSigilThread().pollAll(NonBlocking)
        discard drainMainThreadWork()
        sleep(2)
      if not (condition):
        raise newException(IOError, "Timed out waiting for " & astToStr(condition))

  proc openTabMenuItem(
      frontend: KosmoApplication, identifier, title: string
  ): tuple[item: MenuItem, popup: PopupMenuButton] =
    let
      tabs = frontend.documentTabs
      index = tabs.identifiers().find(identifier)
    if index < 0:
      raise newException(ValueError, "Missing tmux tab")
    frontend.contentView.layoutSubtreeIfNeeded()
    let
      tab = tabs.tabRect(index)
      center = initPoint(
        tab.origin.x + tab.size.width * 0.5'f32,
        tab.origin.y + tab.size.height * 0.5'f32,
      )
    if not frontend.window.rightMouseDownAt(tabs.pointToWindow(center)):
      raise newException(ValueError, "Right-click did not reach tmux tab " & identifier)
    for child in frontend.contentView.subviews():
      if child of PopupMenuButton:
        let popup = PopupMenuButton(child)
        for action in popup.menu().items():
          if action.title == title:
            return (action, popup)
    raise newException(ValueError, "Missing " & title & " for " & identifier)

  proc openTmuxTabMenu(
      frontend: KosmoApplication, identifier: string
  ): tuple[menu: Menu, popup: PopupMenuButton] =
    let (item, popup) = frontend.openTabMenuItem(identifier, "Open tmux tab")
    if item.submenu.isNil:
      raise newException(ValueError, "Open tmux tab has no submenu for " & identifier)
    (item.submenu, popup)

  suite "Kosmo tmux":
    test "attach restores native history and clipboard, tracks panes and detaches":
      if findExe("tmux").len == 0:
        skip()
      else:
        let
          dir = createTempDir("kosmo-tmux-", "")
          socket = dir / "socket"
        proc tmux(args: openArray[string]): BackgroundCommandResult =
          var arguments = @["-S", socket, "-f", "/dev/null"]
          arguments.add args
          runBackgroundCommand("tmux", arguments)

        defer:
          discard tmux(["kill-server"])
          removeDir(dir)
        let started = tmux(
          [
            "new-session",
            "-d",
            "-x",
            "80",
            "-y",
            "10",
            "-s",
            "work",
            "-n",
            "shell",
            "/bin/sh",
            "-c",
            "i=0; while [ $i -lt 40 ]; do echo history-$i; i=$((i+1)); done; " &
              "printf 'shell-screen\\033[?1049h\\033[HREADY'; IFS= read -r answer; " &
              "printf '\\033[?1049l\\r\\n\\033kprintf\\033\\\\reply %s\\n' \"$answer\"; exec cat",
          ]
        )
        require started.exitCode == 0
        awaitCondition("READY" in tmux(["capture-pane", "-p"]).output)
        let
          frontend =
            newKosmoApplication(newApplication("tmux test"), monitorsGitStatus = false)
          pasteboard = generalPasteboard()
          previousClipboard = pasteboard.plainText()
        defer:
          discard pasteboard.replaceWithPlainText(previousClipboard)
          frontend.close()
        frontend.attachTmux("work", socketPath = socket)
        awaitCondition(frontend.editorPane.contentView of KosmoTerminalView)
        let
          view = KosmoTerminalView(frontend.editorPane.contentView)
          session = view.session()
          original = frontend.documentTabs.selectedItem().identifier
        proc text(): string =
          discard view.poll()
          session.screen().plainText()

        awaitCondition("READY" in text() and session.screenInfo().alternateScreen)
        let payload = "café \\ %window-add @99"
        require pasteboard.replaceWithPlainText(payload)
        require view.performTerminalKeyEquivalent(
          KeyEvent(key: keyV, modifiers: terminalShortcutModifiers())
        )
        require view.sendInput("\r")
        awaitCondition("reply " & payload in text())
        check "reply " & payload in text().splitLines()
        check session.screenInfo().title == "printf"
        check not session.screenInfo().alternateScreen
        check "shell-screen" in text()
        let historyRow = text().splitLines().find("history-0")
        require historyRow in 0 ..< session.screenInfo().scrollbackCount
        view.selectTerminalRange(
          TerminalSelection(
            anchor: initTerminalPosition(historyRow, 0),
            extent: initTerminalPosition(historyRow, "history-0".len),
          )
        )
        check view.scrollPosition() > 0.0'f32
        require view.performTerminalKeyEquivalent(
          KeyEvent(key: keyC, modifiers: terminalShortcutModifiers())
        )
        check pasteboard.plainText() == "history-0"
        require frontend.newTerminal()
        awaitCondition(frontend.documentTabs.selectedItem().identifier != original)
        let
          second = frontend.documentTabs.selectedItem().identifier
          secondPane = second.split('.')[^1]
          windowId = tmux(["display-message", "-p", "-t", secondPane, "#{window_id}"])
          secondWindow = windowId.output.strip()
        require windowId.exitCode == 0
        require secondWindow.startsWith("@")
        require view.sendInput("first-pane-only\r")
        awaitCondition("first-pane-only" in text())
        check "first-pane-only" notin
          tmux(["capture-pane", "-p", "-t", secondPane]).output
        require tmux(["rename-window", "-t", secondWindow, "renamed"]).exitCode == 0
        awaitCondition(frontend.documentTabs[second].title.endsWith("renamed"))
        require tmux(["kill-window", "-t", secondWindow]).exitCode == 0
        awaitCondition(frontend.documentTabs[second].isNil)

        let
          originalPane = tmux(["display-message", "-p", "#{pane_id}"]).output.strip()
          split = tmux(["split-window", "-P", "-F", "#{pane_id}", "exec cat"])
        require split.exitCode == 0
        awaitCondition(
          frontend.documentTabs.selectedItem().identifier.endsWith(
            "." & split.output.strip()
          )
        )
        let splitTab = frontend.documentTabs.selectedItem().identifier
        let size = tmux(["display-message", "-p", "-t", originalPane, "#{pane_height}"])
        require size.exitCode == 0
        let paneRows = parseInt(size.output.strip())
        proc matchesPaneRows(): bool =
          discard view.poll()
          session.screenInfo().rows == paneRows

        awaitCondition(matchesPaneRows())
        require frontend.documentTabs.closeTab(splitTab)
        check split.output.strip() in
          tmux(["list-panes", "-F", "#{pane_id}"]).output.splitLines()
        frontend.attachTmux("work", socketPath = socket)
        awaitCondition(not frontend.documentTabs[splitTab].isNil)
        require frontend.documentTabs.closeTab(splitTab)
        require frontend.documentTabs.closeTab(original)
        check view.inputWriter.isNil
        check view.viewportResized.isNil
        awaitCondition(session.pendingCommands() == 0)
        check session.screenInfo().scrollbackCount == 0
        check tmux(["has-session", "-t", "work"]).exitCode == 0
        awaitCondition(
          tmux(["list-clients", "-F", "#{client_name}"]).output.strip().len == 0
        )

    test "reconnecting restores the existing tab and captures output from the disconnect":
      if findExe("tmux").len == 0:
        skip()
      else:
        let
          dir = createTempDir("kosmo-tmux-reconnect-", "")
          socket = dir / "socket"
          frontend = newKosmoApplication(
            newApplication("tmux reconnect"), monitorsGitStatus = false
          )
        proc tmux(args: openArray[string]): BackgroundCommandResult =
          runBackgroundCommand("tmux", @["-S", socket, "-f", "/dev/null"] & @args)

        defer:
          frontend.close()
          discard tmux(["kill-server"])
          removeDir(dir)
        require tmux(
          [
            "new-session", "-d", "-s", "work",
            "stty -echo; echo before-detach; exec cat",
          ]
        ).exitCode == 0
        frontend.attachTmux("work", socketPath = socket)
        awaitCondition(frontend.editorPane.contentView of KosmoTerminalView)
        let
          view = KosmoTerminalView(frontend.editorPane.contentView)
          tab = frontend.documentTabs.selectedItem().identifier
          count = frontend.documentTabs.len
        proc lines(): seq[string] =
          discard view.poll()
          view.session().screen().plainText().splitLines()

        awaitCondition("before-detach" in lines())
        require tmux(["detach-client", "-s", "=work"]).exitCode == 0
        awaitCondition(frontend.statusLabel.text.contains("tmux work:"))
        check not view.sendInput("offline")
        require tmux(["send-keys", "-t", "work:", "while-detached", "Enter"]).exitCode ==
          0
        awaitCondition(
          "while-detached" in tmux(["capture-pane", "-p", "-t", "work:"]).output
        )
        frontend.window.setContentView(frontend.contentView)
        frontend.contentView.frame = rect(0, 0, 640, 480)
        block:
          let reconnect = frontend.openTabMenuItem(tab, "Reconnect tmux session")
          check reconnect.item.perform(frontend.window, reconnect.popup)
        awaitCondition("while-detached" in lines())
        check lines().count("before-detach") == 1
        check frontend.documentTabs.len == count
        check frontend.documentTabs.selectedItem().identifier == tab
        check frontend.editorPane.contentView == View(view)
        require view.sendInput("after-reconnect\r")
        awaitCondition("after-reconnect" in lines())

        # Attaching by name creates a missing session; reconnecting never does.
        frontend.attachTmux("fresh", socketPath = socket)
        awaitCondition(
          frontend.documentTabs.selectedItem().title.startsWith("tmux fresh · ")
        )
        check tmux(["has-session", "-t", "=fresh"]).exitCode == 0
        frontend.documentTabs.selectedIdentifier = tab
        require tmux(["kill-session", "-t", "=work"]).exitCode == 0
        awaitCondition(frontend.statusLabel.text.startsWith("tmux work:"))
        block:
          let reconnect = frontend.openTabMenuItem(tab, "Reconnect tmux session")
          check reconnect.item.perform(frontend.window, reconnect.popup)
        awaitCondition(frontend.statusLabel.text.startsWith("tmux work:"))
        check tmux(["has-session", "-t", "=work"]).exitCode != 0
        check not frontend.documentTabs[tab].isNil

    test "SSH attach routes tabs and context actions to the correct session":
      let tmuxExe = findExe("tmux")
      if tmuxExe.len == 0:
        skip()
      else:
        let
          dir = createTempDir("kosmo-tmux-cli-", "")
          remoteBin = dir / "remote-bin"
          remoteSocket = dir / "remote"
          localSocket = dir / "local"
          previousPath = getEnv("PATH")
          zsh = findExe("zsh")
          remoteShell =
            if zsh.len > 0:
              quoteShell(zsh) & " -f"
            else:
              "/bin/sh"
          manager = newKosmoWindowManager(newApplication("tmux CLI"))
          origin = newKosmoApplication(manager, monitorsGitStatus = false)
          active = newKosmoApplication(manager, monitorsGitStatus = false)
        proc tmux(socket: string, args: openArray[string]): BackgroundCommandResult =
          runBackgroundCommand(tmuxExe, @["-S", socket, "-f", "/dev/null"] & @args)

        defer:
          manager.close()
          putEnv("PATH", previousPath)
          discard tmux(remoteSocket, ["kill-server"])
          discard tmux(localSocket, ["kill-server"])
          removeDir(dir)
        for socket in [remoteSocket, localSocket]:
          require tmux(
            socket, ["new-session", "-d", "-s", "figdraw", "-n", "draw", "exec cat"]
          ).exitCode == 0
          require tmux(socket, ["set-option", "-g", "default-command", "exec cat"]).exitCode ==
            0

        # Run the SSH command on a second private tmux server. Both have pane %0.
        createDir(remoteBin)
        writeFile(
          remoteBin / "tmux",
          "#!/bin/sh\nexec " & quoteShellCommand([tmuxExe, "-S", remoteSocket]) &
            " \"$@\"\n",
        )
        writeFile(
          dir / "ssh",
          "#!/bin/sh\n" & "[ \"$5\" = dev@buildbox ] || exit 1\n" & "export PATH=" &
            quoteShell(remoteBin & $PathSep & previousPath) & "\n" & "exec " &
            remoteShell & " -c \"$6\"\n",
        )
        for executable in [dir / "ssh", remoteBin / "tmux"]:
          setFilePermissions(executable, {fpUserRead, fpUserWrite, fpUserExec})
        putEnv("PATH", dir & $PathSep & previousPath)

        origin.show()
        origin.contentView.frame = rect(0, 0, 900, 600)
        origin.contentView.layoutSubtreeIfNeeded()
        require origin.newEditorTab()
        let editorTab = origin.documentTabs.selectedItem().identifier
        active.show()
        var request = KosmoCliOpenRequest(
          kind: kcrAttachTmux,
          originWindow: origin.cliWindowId(),
          tmuxSession: "figdraw",
          sshHost: "dev@buildbox",
        )
        let routed = manager.openCliRequestForTesting(request)
        require routed.delivered and routed.errors.len == 0
        check manager.managedWindows().len == 2
        awaitCondition(origin.editorPane.contentView of KosmoTerminalView)
        let remoteTab = origin.documentTabs.selectedItem()
        check remoteTab.title == "tmux figdraw · 0.0 draw"
        check "dev@buildbox" in remoteTab.toolTip
        check not origin.documentTabs[editorTab].isNil
        check not (active.editorPane.contentView of KosmoTerminalView)

        origin.attachTmux("figdraw", socketPath = localSocket)
        awaitCondition(
          origin.documentTabs.selectedItem().identifier != remoteTab.identifier
        )
        let localTab = origin.documentTabs.selectedItem()
        check localTab.title == remoteTab.title
        check "dev@buildbox" notin localTab.toolTip
        let tabCount = origin.documentTabs.len
        origin.documentTabs.selectedIdentifier = editorTab
        require origin.window.makeFirstResponder(origin.documentTabs)
        let editorFocus = origin.window.firstResponder()
        let background = tmux(
          remoteSocket, ["new-window", "-d", "-P", "-F", "#{window_id}", "exec cat"]
        )
        require background.exitCode == 0
        awaitCondition(origin.documentTabs.len == tabCount + 1)
        check origin.documentTabs.selectedIdentifier == editorTab
        check origin.window.firstResponder() == editorFocus
        require tmux(remoteSocket, ["kill-window", "-t", background.output.strip()]).exitCode ==
          0
        awaitCondition(origin.documentTabs.len == tabCount)
        check origin.window.firstResponder() == editorFocus
        request.originWindow = ""
        let repeated = manager.openCliRequestForTesting(request)
        require repeated.delivered and repeated.errors.len == 0
        awaitCondition(
          origin.documentTabs.selectedItem().identifier == remoteTab.identifier
        )
        check origin.documentTabs.len == tabCount
        check manager.managedWindows().len == 2
        check tmux(remoteSocket, ["list-clients", "-F", "#{session_name}"]).output.strip() ==
          "figdraw"
        origin.documentTabs.selectedIdentifier = localTab.identifier
        var submenu: BackRef[Menu]
        block:
          let openMenu = origin.openTmuxTabMenu(remoteTab.identifier)
          submenu.target = openMenu.menu
          check origin.documentTabs.selectedIdentifier == localTab.identifier
          check openMenu.menu[0].title == "New tmux window"
          check openMenu.menu[0].perform(origin.window, openMenu.popup)
        check submenu.isNil
        awaitCondition(
          tmux(remoteSocket, ["list-windows"]).output.strip().splitLines().len == 2
        )
        check tmux(localSocket, ["list-windows"]).output.strip().splitLines().len == 1
        awaitCondition(origin.documentTabs.len == tabCount + 1)
        let newTab = origin.documentTabs.selectedItem()
        check "dev@buildbox" in newTab.toolTip
        check origin.documentTabs.closeTab(newTab.identifier)
        let reopenMenu = origin.openTmuxTabMenu(remoteTab.identifier)
        check reopenMenu.menu.len == 3
        check reopenMenu.menu[2].perform(origin.window, reopenMenu.popup)
        check origin.documentTabs.selectedIdentifier == newTab.identifier
        require origin.documentTabs.closeTab(localTab.identifier)
        awaitCondition(tmux(localSocket, ["list-clients"]).output.strip().len == 0)
        check tmux(remoteSocket, ["list-clients"]).output.strip().len > 0

        # Two unnamed requests issued together must create separate remote sessions.
        request.tmuxSession = ""
        for i in 0 ..< 2:
          let created = manager.openCliRequestForTesting(request)
          require created.delivered and created.errors.len == 0
        proc sessionNames(): seq[string] =
          tmux(remoteSocket, ["list-sessions", "-F", "#{session_name}"]).output
            .strip()
            .splitLines()

        awaitCondition(sessionNames().len == 3)
        proc tabForSession(name: string): string =
          for tab in origin.documentTabs.items:
            if tab.title.startsWith("tmux " & name & " · "):
              return tab.identifier

        let names = sessionNames()
        for name in names:
          awaitCondition(tabForSession(name).len > 0)
        for name in names:
          if name == "figdraw":
            continue
          let id = tabForSession(name)
          check "dev@buildbox" in origin.documentTabs[id].toolTip
          let count = origin.documentTabs.len
          request.tmuxSession = name
          require manager.openCliRequestForTesting(request).errors.len == 0
          awaitCondition(origin.documentTabs.selectedItem().identifier == id)
          check origin.documentTabs.len == count
          require origin.documentTabs.closeTab(id)
          check tmux(remoteSocket, ["has-session", "-t", "=" & name]).exitCode == 0
