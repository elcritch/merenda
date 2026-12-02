## Exercise a real control client and the same terminal documents used by the UI.
when defined(posix):
  import std/[monotimes, os, strutils, tempfiles, times, unittest]
  import sigils/threads
  import merenda/foundation/mainthreadwork
  import merenda/kosmo/kosmo
  import merenda/nimkit
  import merenda/services/backgroundprocesses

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
              "printf '\\033[?1049l\\r\\nreply %s\\n' \"$answer\"; exec cat",
          ]
        )
        require started.exitCode == 0
        template awaitCondition(condition: untyped) =
          block:
            let deadline = getMonoTime() + initDuration(seconds = 15)
            while not (condition) and getMonoTime() < deadline:
              discard getCurrentSigilThread().pollAll(NonBlocking)
              discard drainMainThreadWork()
              sleep(2)
            require condition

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
        let splitTab = "kosmo.tmux." & split.output.strip()
        awaitCondition(not frontend.documentTabs[splitTab].isNil)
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
        require frontend.documentTabs.closeTab(original)
        check view.inputWriter.isNil
        check view.viewportResized.isNil
        awaitCondition(session.pendingCommands() == 0)
        check session.screenInfo().scrollbackCount == 0
        check tmux(["has-session", "-t", "work"]).exitCode == 0
        awaitCondition(
          tmux(["list-clients", "-F", "#{client_name}"]).output.strip().len == 0
        )
