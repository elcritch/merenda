## Synthetic rollouts keep the viewer independent of installed agents and user history.
import std/[json, os, strutils, tempfiles, times, unittest]
from std/unicode import runeLen
import merenda/kosmo/kosmo
import merenda/services/agentsessions/commands
import merenda/nimkit

proc header(project: string, source = %"cli"): string =
  $(
    %*{
      "type": "session_meta",
      "payload": {"id": "same", "cwd": project, "source": source},
    }
  ) & "\n"

proc item(turn: string, value: JsonNode): string =
  $(
    %*{
      "type": "event_msg",
      "timestamp": "2026-01-02T03:04:05Z",
      "payload": {"type": "item_completed", "turn_id": turn, "item": value},
    }
  ) & "\n"

proc message(turn, text: string): string =
  item(turn, %*{"type": "UserMessage", "content": [{"type": "text", "text": text}]})

proc changes(turn, status: string): string =
  item(
    turn,
    %*{
      "type": "FileChange",
      "id": "one",
      "status": status,
      "changes": {
        "a.nim": {"type": "update", "unified_diff": "@@ -2,1 +2,1 @@\n-old\n+new\n"},
        "b.nim": {"type": "add", "content": "new file\n"},
        "c.nim": {"type": "delete", "content": "gone\n"},
      },
    },
  )

suite "Agent sessions":
  test "one applied file links the entire steered turn and rejected edits have no link":
    let dir = createTempDir("codex-edits-", "")
    defer:
      removeDir(dir)
    let path = dir / "session.jsonl"
    let single = item(
      "turn",
      %*{
        "type": "FileChange",
        "status": "completed",
        "changes":
          {"a.nim": {"type": "update", "unified_diff": "@@ -1 +1 @@\n-old\n+new\n"}},
      },
    )
    writeFile(
      path,
      header(dir) & message("turn", "first") & single & message("turn", "steer") &
        message("other", "second") & changes("other", "declined"),
    )
    var reader: CodexReader
    let panel = newKosmoAgentPanel(dir, reads = false)
    defer:
      panel.close()
    panel.applySessions(@[], reader.readCodexSession(path))
    let source = panel.markdownView.markdown()
    check source.count("View changes this turn") == 1
    check source.find("steer") < source.find("View changes this turn")
    check source.find("View changes this turn") < source.find("second")
    var shown: string
    panel.diffHandler = proc(title, root, patch: string): bool =
      shown = patch
      true
    check panel.openLink(AgentPromptLinkPrefix & "0")
    check "+new" in shown
    check not panel.openLink(AgentPromptLinkPrefix & "2")

  test "New chat stays in the toolbar when the history is hidden":
    let panel = newKosmoAgentPanel("/work", reads = false)
    defer:
      panel.close()
    let button = panel.newChatButton
    for (width, title) in [(1000.0'f32, "New"), (340.0'f32, "+"), (1000.0'f32, "New")]:
      panel.frame = rect(0, 0, width, 560)
      panel.layoutSubtreeIfNeeded()
      let frame = button.frame()
      check button.title == title
      check button.accessibilityLabel() == "New chat"
      check button.toolTip == "New chat"
      check button.superview() == panel
      check panel.sessionButton.frame().maxX < panel.profileButton.frame().minX
      check panel.profileButton.frame().maxX < frame.minX
      check panel.profileButton.frame().size.width > 0
      check frame.maxX < panel.refreshButton.frame().minX
      check frame.maxY < panel.chatSplit.frame().minY
      if not panel.latestButton.isHidden:
        check frame.maxX < panel.latestButton.frame().minX
    panel.selectProvider(afCodex)
    var agents: set[AgentProvider]
    for item in panel.profileButton.menu().items():
      for provider in AgentProvider:
        if item.title().startsWith($provider & " · "):
          agents.incl provider
    check agents == {apClaude, apCodex}

  test "the agent menu refreshes SSH destinations without selecting a host":
    let project = RemoteProject(host: "work", path: "~/My Project", direct: true)
    var
      choices = AgentDestinations(
        hosts: @["work", "other"], recent: @[project], connected: @[project]
      )
      requests: seq[RemoteProject]
      picker: AgentRemotePicker
    picker.destinations = proc(): AgentDestinations =
      choices
    picker.select = proc(project: RemoteProject) =
      requests.add project
    picker.clearHistory = proc() =
      choices.recent.setLen(0)
    let panel = newKosmoAgentPanel("/work", reads = false, remotePicker = picker)
    defer:
      panel.close()
    let menu = panel.profileButton.menu()
    proc find(title: string): MenuItem =
      for item in menu.items():
        if item.title() == title:
          return item

    menu.open()
    menu.update()
    menu.close()
    check requests.len == 0
    require not find("SSH Hosts").isNil
    require not find("Recent Remote Projects").isNil
    let hosts = find("SSH Hosts").submenu()
    let recent = find("Recent Remote Projects").submenu()
    require hosts.len == 2 and recent.len == 3
    check hosts[0].title() == "● work…"
    check hosts[1].title() == "○ other…"
    check recent[0].title() == "● work · ~/My Project"
    require hosts[1].perform(panel)
    require recent[0].perform(panel)
    require find("Connect via SSH…").perform(panel)
    check requests == @[RemoteProject(host: "other"), project, RemoteProject()]
    require recent[2].perform(panel)
    choices.hosts = @["new"]
    menu.open()
    menu.close()
    check find("Recent Remote Projects").isNil
    check find("SSH Hosts").submenu()[0].title() == "○ new…"
    check requests.len == 3

  test "dragging the history split resizes the transcript and composer together":
    let
      window = newWindow("Chat split", frame = rect(0, 0, 1000, 600))
      panel = newKosmoAgentPanel("/work", reads = false)
      split = panel.chatSplit
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    let
      original = panel.frame()
      historyWidth = panel.chatList.frame().size.width
      chatWidth = panel.markdownView.frame().size.width
      inputWidth = panel.composer.frame().size.width
      divider = split.dividerRect(0)
      start = split.pointToWindow(initPoint(divider.minX + divider.size.width / 2, 100))
      finish = initPoint(start.x + 80, start.y)
    require historyWidth > 0
    require window.mouseDownAt(start)
    require window.mouseDraggedAt(finish)
    require window.mouseUpAt(finish)
    panel.layoutSubtreeIfNeeded()
    check abs(panel.chatList.frame().size.width - historyWidth - 80) < 1
    check abs(panel.markdownView.frame().size.width - chatWidth + 80) < 1
    check abs(panel.composer.frame().size.width - inputWidth + 80) < 1
    panel.frame = rect(0, 0, 620, original.size.height)
    panel.layoutSubtreeIfNeeded()
    check panel.chatList.isHiddenOrHasHiddenAncestor()
    check abs(panel.markdownView.frame().size.width - 620) < 1
    panel.frame = original
    panel.layoutSubtreeIfNeeded()
    check abs(panel.chatList.frame().size.width - historyWidth - 80) < 1

  test "the history button animates the split and restores its previous width":
    let
      window = newWindow("Chat history", frame = rect(0, 0, 1000, 600))
      panel = newKosmoAgentPanel("/work", reads = false)
      split = panel.chatSplit
      clock = window.animationScheduler()
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    split.setPositionOfDivider(0, 330)
    panel.layoutSubtreeIfNeeded()
    let start = panel.chatList.frame().size.width
    check abs(start - 330) < 1
    check panel.historyButton.toolTip == "Hide chat history"

    require panel.historyButton.sendAction()
    clock.tick(initDuration(milliseconds = 90))
    panel.layoutSubtreeIfNeeded()
    let during = split.positionOfDivider(0)
    check during > 0 and during < start
    check panel.chatList.frame().size.width == start
    check panel.historyButton.accessibilityLabel() == "Show chat history"

    require panel.historyButton.sendAction()
    panel.layoutSubtreeIfNeeded()
    check abs(split.positionOfDivider(0) - during) < 1
    clock.tick(initDuration(milliseconds = 250))
    panel.layoutSubtreeIfNeeded()
    check abs(split.positionOfDivider(0) - start) < 1

    require panel.historyButton.sendAction()
    clock.tick(initDuration(milliseconds = 250))
    panel.layoutSubtreeIfNeeded()
    check panel.chatList.isHiddenOrHasHiddenAncestor()
    check panel.markdownView.frame().size.width == panel.frame().size.width

    panel.frame = rect(0, 0, 620, 560)
    panel.layoutSubtreeIfNeeded()
    require panel.historyButton.sendAction()
    clock.tick(initDuration(milliseconds = 250))
    panel.layoutSubtreeIfNeeded()
    check not panel.chatList.isHiddenOrHasHiddenAncestor()
    check panel.markdownView.frame().size.width >= 360
    check panel.historyButton.toolTip == "Hide chat history"

  test "shrinking the chat collapses manually reopened history even during a slide":
    let
      window = newWindow("Resize chat history", frame = rect(0, 0, 1000, 600))
      panel = newKosmoAgentPanel("/work", reads = false)
      clock = window.animationScheduler()
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    panel.chatSplit.setPositionOfDivider(0, 300)
    panel.layoutSubtreeIfNeeded()

    for elapsed in [250, 90]:
      require panel.historyButton.sendAction()
      clock.tick(initDuration(milliseconds = 250))
      panel.layoutSubtreeIfNeeded()
      require panel.chatList.isHiddenOrHasHiddenAncestor()
      require panel.historyButton.sendAction()
      clock.tick(initDuration(milliseconds = elapsed))
      panel.frame = rect(0, 0, 740, 600)
      panel.layoutSubtreeIfNeeded()
      require not panel.chatList.isHiddenOrHasHiddenAncestor()

      panel.frame = rect(0, 0, 739, 600)
      panel.layoutSubtreeIfNeeded()
      check panel.chatList.isHiddenOrHasHiddenAncestor()
      check panel.historyButton.toolTip == "Show chat history"
      check panel.markdownView.frame().size.width == 739
      check clock.animationCount() == 0

      panel.frame = rect(0, 0, 1000, 600)
      panel.layoutSubtreeIfNeeded()
      check not panel.chatList.isHiddenOrHasHiddenAncestor()
      check abs(panel.chatSplit.positionOfDivider(0) - 300) < 1

  test "dragging the composer divider resizes the input and keeps its draft":
    let
      window = newWindow("Chat composer split", frame = rect(0, 0, 620, 560))
      panel = newKosmoAgentPanel("/work", reads = false)
      split = panel.composerSplit
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    panel.composer.stringValue = "An unfinished message"
    let
      initialHeight = panel.composer.frame().size.height
      transcriptHeight = panel.markdownView.frame().size.height
      sendOrigin = panel.sendButton.pointToWindow(initPoint(0, 0))

    proc dragDivider(delta: float32) =
      let
        divider = split.dividerRect(0)
        start = split.pointToWindow(
          initPoint(divider.size.width / 2, divider.minY + divider.size.height / 2)
        )
        finish = initPoint(start.x, start.y + delta)
      require window.mouseDownAt(start)
      require window.mouseDraggedAt(finish)
      require window.mouseUpAt(finish)
      panel.layoutSubtreeIfNeeded()

    dragDivider(-95)
    check abs(panel.composer.frame().size.height - initialHeight - 95) < 1
    check abs(panel.markdownView.frame().size.height - transcriptHeight + 95) < 1
    check panel.sendButton.pointToWindow(initPoint(0, 0)) == sendOrigin
    dragDivider(160)
    check panel.composer.frame().size.height < initialHeight
    check panel.composer.frame().size.height >= 31
    # The scroll view draws its focus ring two points outside the editor.
    check panel.composer.frame().minY >= 2
    check panel.composer.stringValue() == "An unfinished message"

  test "an open transcript follows interface changes independently of the preview palette":
    var preview = initMarkdownStyle()
    preview.bodyFontSize = 17
    preview.backgroundColor = color(0, 1, 0, 1)
    let panel = newKosmoAgentPanel("/work", preview, reads = false)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 900, 600)
    for theme in [initPeachyTheme(), initAquaTheme(), initPeachyTheme()]:
      panel.appearance = initAppearance(theme)
      panel.layoutSubtreeIfNeeded()
      var expected = preview
      expected.applyAppearanceColors(panel.effectiveAppearance())
      let chat = panel.markdownView.markdownStyle()
      check chat.backgroundColor == expected.backgroundColor
      check chat.textColor == expected.textColor
      if theme.generation() == initPeachyTheme().generation():
        check chat.backgroundColor == color(0x33 / 255, 0x36 / 255, 0x45 / 255, 1)
        check chat.linkColor == theme.colorToken("reader.link.color", color(0, 0, 0, 0))
        check chat.codeColor == theme.colorToken("reader.code.color", color(0, 0, 0, 0))
      check chat.bodyFontSize == 17
      check chat.quoteColor == chat.textColor
      check chat.quoteBackgroundColor.r == expected.linkColor.r
      check chat.quoteBackgroundColor.a > 0
      check chat.mutedColor == expected.mutedColor
      check chat.syntaxTokenColors == expected.syntaxTokenColors
      panel.markdownStyle = preview
      check panel.markdownView.markdownStyle() == chat

  test "typed prompts and the caret use the current Kosmo field colors":
    let dir = createTempDir("chat-composer-", "")
    defer:
      removeDir(dir)
    let panel = newKosmoAgentPanel(dir, configDirectory = dir, codexDirectory = dir)
    defer:
      panel.close()
    require panel.waitForAgentSessions()
    panel.frame = rect(0, 0, 820, 560)
    let input = panel.composer.textView()
    for theme in [initDarkBSDTheme(), initAquaTheme()]:
      panel.appearance = initAppearance(theme)
      panel.layoutSubtreeIfNeeded()
      let field =
        panel.effectiveAppearance().resolveTextFieldStyle(controlStyle(srTextField))
      input.insertTextValue("A")
      require input.textStorage().len > 0
      check input.insertionPointColor() == field.text.color
      check input.typingAttributes().foregroundColor == field.text.color
      check input.textStorage().attributesAt(0).foregroundColor == field.text.color

  test "Codex appends complete partial records and associate each file with the right prompt":
    let dir = createTempDir("codex-parser-", "")
    defer:
      removeDir(dir)
    let path = dir / "session.jsonl"
    let edit = changes("a", "completed")
    writeFile(
      path,
      header(dir) & "bad json\n" & message("a", "first") & message("a", "follow-up") &
        message("b", "other") & changes("b", "declined") & edit[0 .. 12],
    )
    var reader: CodexReader
    let before = reader.readCodexSession(path)
    require before.prompts.len == 3
    check before.prompts[1].edits.len == 0
    let file = open(path, fmAppend)
    file.write(edit[13 ..^ 1])
    file.close()
    let after = reader.readCodexSession(path)
    require after.prompts.len == 3
    check before.prompts[1].edits.len == 0
    check after.prompts[0].edits.len == 0
    let edits = after.prompts[1].edits
    require edits.len == 3
    check edits[0].editId != edits[1].editId
    check edits[0].additions == 1 and edits[0].deletions == 1
    check edits[1].created and edits[2].deleted
    check parseGitDiff(edits.combinedPatch(), dir).files.len == 3
    require after.prompts[2].edits.len == 3
    check after.prompts[2].edits[0].status == cesFailed
    check after.prompts[2].edits.combinedPatch().len == 0
    check reader.readCodexSession(path).prompts[1].edits.len == 3

  test "Codex records each turn's model and reads the app server's catalog":
    let dir = createTempDir("codex-models-", "")
    defer:
      removeDir(dir)
    let path = dir / "session.jsonl"
    let context =
      %*{"type": "turn_context", "payload": {"model": "gpt-9", "effort": "max"}}
    writeFile(path, header(dir) & $context & "\n" & message("a", "first"))
    var reader: CodexReader
    check reader.readCodexSession(path).settings ==
      TurnSettings(model: "gpt-9", effort: "max")

    # The shapes of `model/list` and `config/read` results.
    let models = parseCodexModels(
      %*{
        "data": [
          {
            "model": "gpt-9",
            "displayName": "GPT-9",
            "supportedReasoningEfforts":
              [{"reasoningEffort": "low"}, {"reasoningEffort": "max"}],
            "defaultReasoningEffort": "low",
          },
          {"model": "internal", "hidden": true},
        ],
        "nextCursor": nil,
      }
    )
    require models.len == 1
    check models[0].title == "GPT-9" and models[0].efforts == @["low", "max"]
    check models[0].defaultEffort == "low"
    let defaults = parseCodexDefaults(
      %*{
        "config":
          {"model": "gpt-9", "model_reasoning_effort": "max", "sandbox_mode": nil}
      }
    )
    check defaults == TurnSettings(model: "gpt-9", effort: "max")
    check AgentCatalog(models: models, defaults: defaults).chatSettings(
      reader.readCodexSession(path).settings
    ) == TurnSettings()

  test "one worker lists both providers and isolates matching IDs, projects and subagents":
    let dir = createTempDir("agents-viewer-", "")
    defer:
      removeDir(dir)
    let project = dir / "project"
    let claude = claudeProjectDirectory(project, dir)
    let codex = dir / "sessions" / "2026" / "01" / "02"
    createDir(claude)
    createDir(codex)
    writeFile(
      claude / "same.jsonl",
      $(
        %*{
          "type": "user",
          "uuid": "p",
          "cwd": project,
          "message": {"content": "Claude prompt"},
        }
      ) & "\n",
    )
    setLastModificationTime(claude / "same.jsonl", getTime() - initDuration(hours = 1))
    writeFile(
      codex / "rollout.jsonl",
      header(project) & message("t", "Codex prompt") & changes("t", "completed"),
    )
    writeFile(
      codex / "child.jsonl", header(project, %*{"subagent": {"thread_spawn": {}}})
    )
    writeFile(codex / "other.jsonl", header(project & "-other"))
    let panel = newKosmoAgentPanel(project, configDirectory = dir, codexDirectory = dir)
    defer:
      panel.close()
    require panel.waitForAgentSessions()
    require panel.sessions.len == 2
    check panel.session.provider == apCodex
    check panel.session.title == "Codex prompt"
    var shown: string
    panel.diffHandler = proc(title, root, patch: string): bool =
      shown = patch
      true
    require panel.session.prompts.len == 1
    require panel.session.prompts[0].edits.len == 3
    check panel.openLink(AgentEditLinkPrefix & panel.session.prompts[0].edits[1].editId)
    check "b.nim" in shown and "a.nim" notin shown
    let hook = $(
      %*{"hook_event_name": "PermissionRequest", "session_id": "same", "cwd": project}
    )
    check panel.handleHookEvent(parseAgentHookEvent(hook, apClaude))
    check "Needs input" notin panel.tabTitle()
    check panel.handleHookEvent(parseAgentHookEvent(hook, apCodex))
    check "Needs input" in panel.tabTitle()
    panel.composer.stringValue = "Codex draft"
    # Pin the older Claude session even while Codex is newer. Both IDs are "same".
    TableView(panel.chatList).selectedIndex = 1
    require panel.waitForAgentSessions()
    check panel.session.provider == apClaude
    check panel.composer.stringValue == ""
    panel.composer.stringValue = "Claude draft"
    panel.refresh()
    require panel.waitForAgentSessions()
    check panel.session.provider == apClaude
    require panel.sessionButton.menu()[0].perform(panel)
    require panel.waitForAgentSessions()
    check panel.session.provider == apCodex
    check panel.composer.stringValue == "Codex draft"
    require panel.filterButton.menu()[1].perform(panel)
    require panel.waitForAgentSessions()
    check panel.sessions.len == 1 and panel.session.title == "Claude prompt"
    check panel.composer.stringValue == "Claude draft"
    check not panel.handleHookEvent(parseAgentHookEvent(hook, apCodex))
    panel.selectProvider(afCodex)
    require panel.waitForAgentSessions()
    check panel.sessions.len == 1 and panel.session.provider == apCodex

  test "only complete shell wrappers are stripped from chat commands":
    let script = "printf '%s' \"$HOME\" | head -1"
    for command in [
      %["/bin/zsh", "-lc", script],
      %["/usr/bin/env", "bash", "--noprofile", "-c", script],
      %("/bin/bash -c " & quoteShellPosix(script)),
      %"""zsh -l -c "printf '%s' \"$HOME\" | head -1" """,
    ]:
      let item = %*{"type": "command_execution", "command": command}
      let run = item.codexCommand()
      check run.input == script
      check run.summary == script
    for script in [
      "bash -c 'date' && pwd", "sh -c 'echo $1' _ data", "bash -c 'incomplete"
    ]:
      check codexCommand(%*{"command": script}).input == script
    let python = %*{"command": ["python", "-c", "cd /unrelated"]}
    check python.codexCommand().input == "python -c cd /unrelated"
    check python.leadingDirectoryChange().len == 0
    check leadingDirectoryChange(%*{"command": "/bin/zsh -lc 'cd /work && ls'"}) ==
      "/work"

  test "an appended shell cd makes a Codex chat visible in both projects":
    let dir = createTempDir("codex-projects-", "")
    defer:
      removeDir(dir)
    let
      origin = dir / "chronos"
      project = dir / "sigils work"
      sessions = dir / "sessions"
      path = sessions / "chat.jsonl"
    for folder in [origin, project, sessions]:
      createDir(folder)
    let alias = (when defined(posix): dir / "project link" else: project)
    when defined(posix):
      createSymlink(project, alias)
    proc command(script: string): string =
      item(
        "t",
        %*{
          "type": "CommandExecution",
          "cwd": "file://" & origin,
          "command": ["/bin/zsh", "-lc", script],
          "aggregated_output": "cd " & project,
        },
      )

    let switch = command("cd '" & alias & "' || exit; git status")
    writeFile(
      path,
      header(origin) & message("t", "Work in " & project) &
        command("echo cd '" & project & "'") & command("cd '" & project & "-other'"),
    )
    writeFile(sessions / "child.jsonl", header(origin, %*{"subagent": {}}) & switch)
    let panel = newKosmoAgentPanel(project, codexDirectory = dir, filter = afCodex)
    defer:
      panel.close()
    require panel.waitForAgentSessions()
    check panel.sessions.len == 0
    let file = open(path, fmAppend)
    file.write(switch)
    file.close()
    panel.refresh()
    require panel.waitForAgentSessions()
    require panel.sessions.len == 1
    check panel.session.path == path
    check panel.session.cwd == origin
    check panel.handleHookEvent(
      AgentHookEvent(
        provider: apCodex, name: "PreToolUse", sessionId: panel.session.id, cwd: origin
      )
    )
    panel.startNewChat(apCodex)
    check panel.chatList.hasWorkingRows()
    check panel.handleHookEvent(
      AgentHookEvent(
        provider: apCodex, name: "Stop", sessionId: panel.sessions[0].id, cwd: origin
      )
    )
    check not panel.chatList.hasWorkingRows()
    var index: CodexIndex
    check index.codexStamps(dir, origin).len == 1
    check index.codexStamps(dir, alias).len == 1

  test "Codex workspace roots and command directories are project evidence":
    let dir = createTempDir("codex-roots-", "")
    defer:
      removeDir(dir)
    let
      sessions = dir / "sessions"
      project = dir / "other"
    createDir(sessions)
    createDir(project)
    writeFile(
      sessions / "multi.jsonl",
      $(
        %*{
          "type": "session_meta",
          "payload":
            {"id": "multi", "cwd": dir, "runtime_workspace_roots": [dir, project]},
        }
      ) & "\n",
    )
    writeFile(
      sessions / "workdir.jsonl",
      header(dir) &
        item(
          "t",
          %*{
            "type": "CommandExecution",
            "cwd": "file:///" & project.strip(chars = {'/'}).replace('\\', '/'),
            "command": "pwd",
          },
        ),
    )
    var index: CodexIndex
    check index.codexStamps(dir, project).len == 2

  test "chat rows share one animation and follow activity across providers and filtering":
    let
      window = newWindow("Chat list", frame = rect(0, 0, 980, 600))
      clock = window.animationScheduler()
      panel = newKosmoAgentPanel("/work", reads = false)
      table = TableView(panel.chatList)
      claude = AgentSessionSummary(
        provider: apClaude, id: "same", title: "First", path: "/work/a"
      )
      codex = AgentSessionSummary(
        provider: apCodex,
        id: "same",
        title: "Second",
        path: "/work/b",
        modified: dateTime(2026, mDec, 16, 15, 10, zone = local()).toTime(),
      )
      selected = AgentSession(provider: apClaude, id: claude.id, path: claude.path)
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.applySessions(@[claude, codex], selected)
    require panel.waitForAgentSessions()
    panel.layoutSubtreeIfNeeded()
    let codexRow = table.visibleCellView(1, table.columnAt(0))
    require not codexRow.isNil
    let detail = Label(codexRow.subviews()[1])
    check detail.text == "Dec 16 · 15:10"
    # A drawn mark stands in for the name; assistive text and search keep it.
    let badge = ProviderBadge(codexRow.subviews()[2])
    check badge.provider == apCodex
    check badge.accessibilityLabel == "Codex"
    check badge.frame().maxX <= detail.frame().minX
    check badge.frame().size.width > 0

    proc spinner(row: int): ProgressIndicator =
      let cell = table.visibleCellView(row, table.columnAt(0))
      if not cell.isNil:
        for view in cell.subviews():
          if view of ProgressIndicator and not view.isHidden:
            return ProgressIndicator(view)

    proc hook(provider: AgentProvider, name: string) =
      require panel.handleHookEvent(
        AgentHookEvent(provider: provider, name: name, sessionId: "same", cwd: "/work")
      )
      panel.layoutSubtreeIfNeeded()

    hook(apCodex, "UserPromptSubmit")
    check not panel.workingIndicator.animating
    check spinner(0).isNil
    let background = spinner(1)
    require not background.isNil
    check background.animating and background.progressIndicatorStyle == pisSpinning
    check background.frame().size.width > 0
    check clock.animationCount() == 1
    clock.tick(initDuration(milliseconds = 250))
    check background.animationPhase > 0
    hook(apClaude, "PreToolUse")
    require not spinner(0).isNil
    check clock.animationCount() == 1
    clock.tick(initDuration(milliseconds = 200))
    check spinner(0).animationPhase == background.animationPhase
    check background.animationPhase == panel.workingIndicator.animationPhase
    hook(apClaude, "PermissionRequest")
    check spinner(0).isNil
    check spinner(1) == background
    panel.chatFilter.stringValue = "First"
    panel.layoutSubtreeIfNeeded()
    check table.rowCount == 1
    check spinner(0).isNil
    check clock.animationCount() == 0
    panel.chatFilter.stringValue = "Second"
    panel.layoutSubtreeIfNeeded()
    require not spinner(0).isNil
    check clock.animationCount() == 1
    hook(apCodex, "Stop")
    check spinner(0).isNil
    check clock.animationCount() == 0
    # Rows no longer print the provider name, but search still matches it.
    panel.chatFilter.stringValue = "codex"
    panel.layoutSubtreeIfNeeded()
    check table.rowCount == 1

  test "an external Codex turn drives the spinner without hooks":
    let dir = createTempDir("codex-activity-", "")
    defer:
      removeDir(dir)
    let path = dir / "sessions" / "active.jsonl"
    createDir(path.parentDir())
    proc boundary(event, turn: string): string =
      $(%*{"type": "event_msg", "payload": {"type": event, "turn_id": turn}}) & "\n"

    let output =
      $(%*{"type": "response_item", "payload": {"output": repeat("x", 80_000)}}) & "\n"
    writeFile(
      path, header(dir) & boundary("task_started", "a") & message("a", "Test") & output
    )
    let panel = newKosmoAgentPanel(dir, codexDirectory = dir, filter = afCodex)
    defer:
      panel.close()
    require panel.waitForAgentSessions()
    let spinner = panel.workingIndicator
    require panel.sessions.len == 1
    check panel.sessions[0].working
    check spinner.animating and not spinner.isHidden
    check "Working" in panel.tabTitle()
    check not panel.sending
    let original = panel.markdownView.markdown()

    template appendEvents(records: string) =
      block:
        let file = open(path, fmAppend)
        file.write(records)
        file.close()
        panel.refresh()
        require panel.waitForAgentSessions()

    appendEvents(boundary("task_complete", "a"))
    check not spinner.animating and spinner.isHidden
    check "Working" notin panel.tabTitle()
    appendEvents(boundary("task_started", "b") & boundary("task_complete", "a"))
    check spinner.animating
    appendEvents(boundary("turn_aborted", "b"))
    check not spinner.animating
    check panel.markdownView.markdown() == original

    panel.startNewChat(apCodex)
    appendEvents(boundary("task_started", "c") & boundary("task_complete", "b"))
    check not spinner.animating
    check panel.chatList.hasWorkingRows()
    let finish = boundary("task_complete", "c")
    appendEvents(finish[0 ..< finish.len - 3])
    check panel.chatList.hasWorkingRows()
    appendEvents(finish[^3 .. ^1])
    check not panel.chatList.hasWorkingRows()

  test "external command starts and completions share a row even for an untagged prompt":
    let dir = createTempDir("codex-live-group-", "")
    defer:
      removeDir(dir)
    let path = dir / "sessions" / "active.jsonl"
    createDir(path.parentDir())
    var records =
      header(dir) &
      """{"type":"event_msg","payload":{"type":"task_started","turn_id":"t"}}""" & "\n" &
      """{"type":"event_msg","payload":{"type":"user_message","message":"Run tests"}}""" &
      "\n"
    for i in 1 .. 2:
      records.add item(
        "t", %*{"type": "CommandExecution", "id": $i, "command": "build"}
      )
    records.add """{"type":"event_msg","payload":{"type":"item_started","turn_id":"t","item":{"type":"CommandExecution","id":"3","command":"nim check"}}}""" &
      "\n"
    writeFile(path, records)
    let panel = newKosmoAgentPanel(
      dir,
      codexDirectory = dir,
      filter = afCodex,
      programs = [dir / "missing", dir / "missing"],
    )
    defer:
      panel.close()
    require panel.waitForAgentSessions()
    check "1 running" in panel.markdownView.markdown()
    check "nim check" in panel.markdownView.markdown()
    panel.composer.stringValue = "follow up"
    require panel.sendMessage(queue = true)
    check not panel.sending
    let output = open(path, fmAppend)
    output.write item(
      "t",
      %*{
        "type": "CommandExecution",
        "id": "3",
        "aggregated_output": "done",
        "exit_code": 0,
      },
    )
    output.write """{"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"t"}}""" &
      "\n"
    output.close()
    panel.refresh()
    require panel.waitForAgentSessions()
    check not panel.resumeButton.isHidden
    require panel.session.prompts.len == 1
    require panel.session.prompts[0].items.len == 3
    check panel.session.prompts[0].items[2].command.output == "done"
    check panel.session.prompts[0].items[2].command.input == "nim check"
    check panel.pendingButton.menu().items().len == 1

  test "Codex chat renders visible messages and expands recorded commands inline":
    let dir = createTempDir("chat-reader-", "")
    defer:
      removeDir(dir)
    let folder = dir / "sessions" / "2026" / "01" / "02"
    createDir(folder)
    let path = folder / "test.jsonl"
    let output = "# test output\n```\n" & repeat("a", 30_000) & "hidden tail"
    writeFile(
      path,
      header(dir) & message("t", "Run tests") &
        item("t", %*{"type": "Reasoning", "text": "hidden reasoning"}) &
        item(
          "t",
          %*{
            "type": "AgentMessage",
            "content": [{"type": "Text", "text": "Checking **now**"}],
          },
        ) &
        item(
          "t",
          %*{
            "type": "CommandExecution",
            "id": "test",
            "command": ["/bin/zsh", "-lc", "nim c -r tests.nim # build tests"],
            "exit_code": 1,
            "aggregated_output": output,
          },
        ) &
        item(
          "t",
          %*{
            "type": "AgentMessage",
            "content": [{"type": "Text", "text": "One test failed."}],
          },
        ),
    )
    let panel = newKosmoAgentPanel(dir, configDirectory = dir, codexDirectory = dir)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 960, 540)
    require panel.waitForAgentSessions()
    let text = panel.markdownView.textStorage().stringValue()
    check "hidden reasoning" notin text
    check "Checking now" in text
    check text.find("nim c -r tests.nim") > text.find("Checking now")
    check text.find("One test failed.") > text.find("nim c -r tests.nim")
    check "Exit 1" in text
    check "test output" notin panel.markdownView.markdown()
    check not panel.openLink(AgentCommandLinkPrefix & "0-0")
    check panel.session.prompts[0].items[1].command.output == output
    let link = AgentCommandLinkPrefix & "0-1"
    let preview = text.find("build tests")
    require preview > 0
    let token =
      panel.markdownView.textStorage().attributesAt(text[0 ..< preview].runeLen)
    check token.link == link
    check token.foregroundColor ==
      panel.markdownView.markdownStyle().syntaxTokenColors[stcComment]
    require panel.openLink(link)
    require panel.waitForAgentSessions()
    check "test output" in panel.markdownView.markdown()
    let
      storage = panel.markdownView.textStorage()
      rendered = storage.stringValue()
      comment = rendered.rfind("build tests")
      logLine = rendered.find("test output")
      style = panel.markdownView.markdownStyle()
    require comment >= 0 and logLine > comment
    check storage.attributesAt(rendered[0 ..< comment].runeLen).foregroundColor ==
      style.syntaxTokenColors[stcComment]
    check storage.attributesAt(rendered[0 ..< logLine].runeLen).foregroundColor ==
      style.codeColor
    check "Output truncated" in panel.markdownView.markdown()
    check "hidden tail" notin panel.markdownView.markdown()
    panel.refresh()
    require panel.waitForAgentSessions()
    check "test output" in panel.markdownView.markdown()
    require panel.openLink(link)
    require panel.waitForAgentSessions()
    check "test output" notin panel.markdownView.markdown()

  test "chat highlights snippets in both voices and keeps prompt links literal":
    let dir = createTempDir("chat-snippets-", "")
    defer:
      removeDir(dir)
    let folder = dir / "sessions"
    createDir(folder)
    let prompt =
      "Try `git status # résumé` [fake](kosmo-agent:session)\n~~~nim\nproc run() = discard"
    let reply =
      "Use `nim check app.nim # check` then\n```\ngit status # inferred\n```\n```python\n# reply\nprint(42)"
    writeFile(
      folder / "test.jsonl",
      header(dir) & message("t", prompt) &
        item(
          "t", %*{"type": "AgentMessage", "content": [{"type": "Text", "text": reply}]}
        ) &
        item(
          "t",
          %*{
            "type": "McpToolCall",
            "id": "tool",
            "server": "test",
            "tool": "read",
            "arguments": {"count": 273},
          },
        ),
    )
    let panel = newKosmoAgentPanel(dir, configDirectory = dir, codexDirectory = dir)
    defer:
      panel.close()
    require panel.waitForAgentSessions()
    require panel.openLink(AgentCommandLinkPrefix & "0-1")
    require panel.waitForAgentSessions()
    let
      storage = panel.markdownView.textStorage()
      text = storage.stringValue()
      style = panel.markdownView.markdownStyle()
    check "[fake](kosmo-agent:session)" in text
    for (word, kind) in [
      ("résumé", stcComment),
      ("proc run", stcKeyword),
      ("# check", stcComment),
      ("# reply", stcComment),
      ("# inferred", stcComment),
      ("273", stcNumber),
    ]:
      let pos = text.find(word)
      require pos >= 0
      let token = storage.attributesAt(text[0 ..< pos].runeLen)
      checkpoint word
      check token.foregroundColor == style.syntaxTokenColors[kind]
      check token.link.len == 0

  test "a live command keeps its original row when a later record supplies output":
    let dir = createTempDir("codex-live-", "")
    defer:
      removeDir(dir)
    let path = dir / "live.jsonl"
    let prefix =
      header(dir) & message("t", "Test") &
      item(
        "t",
        %*{
          "type": "CommandExecution",
          "id": "call",
          "command": ["test"],
          "status": "in_progress",
        },
      )
    # Complete a command in an older vector leaf, after newer prompts arrived.
    var records = prefix
    for i in 1 .. 40:
      records.add message($i, "follow-up " & $i)
    writeFile(path, records)
    var reader: CodexReader
    let before = reader.readCodexSession(path)
    let running = before.prompts[0].items[0].command
    check running.status == "Running"
    let file = open(path, fmAppend)
    file.write item(
      "t",
      %*{
        "type": "CommandExecution",
        "id": "call",
        "status": "completed",
        "aggregated_output": "all passed",
      },
    )
    file.close()
    let after = reader.readCodexSession(path)
    require after.prompts[0].items.len == 1
    let done = after.prompts[0].items[0].command
    check done.summary == "test"
    check done.input == "test"
    check done.output == "all passed"
    check before.prompts[0].items[0].command.output.len == 0
    check before.prompts[0].items[0].command.status == "Running"
    check done.status == "Done"
    check after.prompts[^1].text == "follow-up 40"
    check addr(before.prompts[^1]) == addr(after.prompts[^1])

  test "a command group reports failures and expands from memory after the file goes away":
    let dir = createTempDir("chat-group-", "")
    defer:
      removeDir(dir)
    let folder = dir / "sessions"
    createDir(folder)
    var records = header(dir) & message("t", "Build the project")
    for index in 0 .. 2:
      records.add item(
        "t",
        %*{
          "type": "CommandExecution",
          "id": $index,
          "command": ["build", $index],
          "exit_code": index div 2,
          "aggregated_output": "command output",
        },
      )
    writeFile(folder / "tools.jsonl", records)
    let panel = newKosmoAgentPanel(dir, configDirectory = dir, codexDirectory = dir)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 800, 540)
    require panel.waitForAgentSessions()
    template visible(): string =
      panel.markdownView.textStorage().stringValue()

    check "Ran 3 commands" in visible()
    check "1 failed" in visible()
    check "build 2" notin visible()
    let group = AgentGroupLinkPrefix & "0-0"
    require panel.openLink(group)
    require panel.waitForAgentSessions()
    check "Ran build 2" in visible()
    removeFile(folder / "tools.jsonl")
    require panel.openLink(AgentCommandLinkPrefix & "0-2")
    check "command output" in panel.markdownView.markdown()
    require panel.openLink(group)
    require panel.waitForAgentSessions()
    require panel.openLink(group)
    require panel.waitForAgentSessions()
    check "Ran build 2" in visible()
    check "command output" notin panel.markdownView.markdown()

  test "the chat picker loads older sessions without changing the displayed chat":
    let dir = createTempDir("chat-history-", "")
    defer:
      removeDir(dir)
    let folder = claudeProjectDirectory(dir, dir)
    createDir(folder)
    let now = getTime()
    for i in 0 .. AgentSessionListLimit:
      let path = folder / ($i & ".jsonl")
      writeFile(
        path, $(%*{"type": "user", "message": {"content": "Chat " & $i}}) & "\n"
      )
      setLastModificationTime(path, now - initDuration(minutes = i))
    let panel = newKosmoAgentPanel(dir, configDirectory = dir, codexDirectory = dir)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 1000, 600)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForAgentSessions()
    panel.layoutSubtreeIfNeeded()
    check panel.sessions.len == AgentSessionListLimit
    check panel.session.title == "Chat 0"
    let
      older = panel.sessionButton.menu()[1]
      table = TableView(panel.chatList)
      scroll = table.scrollView()
      path = folder / "0.jsonl"
    scroll.scrollTo(initPoint(0, 110))
    require scroll.contentOffset().y == 110
    let size = panel.chatList.entries[0].size
    let file = open(path, fmAppend)
    file.write $(%*{"type": "assistant", "message": {"content": "New reply"}}) & "\n"
    file.close()
    setLastModificationTime(path, now)
    panel.refresh()
    require panel.loading
    check panel.olderButton.enabled and not panel.olderButton.isHidden
    check panel.newChatButton.enabled
    require panel.waitForAgentSessions()
    check "New reply" in panel.markdownView.markdown()
    check panel.chatList.entries[0].size > size
    check scroll.contentOffset().y == 110
    check table.selectedIndex == 0
    check panel.sessionButton.menu()[1] == older
    require older.perform(panel)
    require panel.waitForAgentSessions()
    require panel.chatList.entries.len == AgentSessionListLimit + 1
    check panel.chatList.entries[^1].title == "Chat " & $AgentSessionListLimit
    check panel.session.title == "Chat 0"
    check panel.olderButton.isHidden
    panel.refresh()
    let selectedId = panel.session.id
    for item in panel.profileButton.menu().items():
      if item.title() == "Claude Code · " & dir.lastPathPart():
        require item.perform(panel)
        break
    check panel.profileButton.title.startsWith("Claude Code · ")
    check panel.session.id == selectedId
    require panel.newChatButton.sendAction()
    require panel.waitForAgentSessions()
    check panel.session.id.len == 0
    check panel.session.provider == apClaude

  test "legacy shortcut overrides still replace the default binding":
    let loaded = applyKosmoShortcutConfiguration(%*{"kosmo.showClaude": nil})
    check loaded.errors.len == 0
    check loaded.applied == 1
