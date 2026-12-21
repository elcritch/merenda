import
  std/[
    importutils, json, monotimes, os, sequtils, strutils, tables, tempfiles, times,
    unittest,
  ]
when defined(posix):
  from std/posix import kill, Pid, errno, ESRCH
import sigils/threads
import merenda/foundation/mainthreadwork
import merenda/nimkit
import merenda/kosmo/kosmo
import merenda/services/git/processes

proc waitForReply(panel: KosmoAgentPanel, text = "First paragraph"): bool =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while getMonoTime() < deadline:
    panel.pollTranscripts()
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    if not panel.sending:
      return
    if text in panel.markdownView.markdown():
      return true
    sleep(5)

proc waitUntil(panel: KosmoAgentPanel, condition: proc(): bool): bool =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while getMonoTime() < deadline:
    if condition():
      return true
    panel.pollTranscripts()
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    sleep(5)
  condition()

proc menuTitles(button: PopupMenuButton): seq[string] =
  for item in button.menu().items():
    result.add item.title

privateAccess(KosmoAgentPanel)

template withLocalClients(body: untyped) =
  block:
    let project {.inject.} = createTempDir("kosmo live chat ", "")
    defer:
      removeDir(project)
    writeFile(project / "agent-test-project", project)
    let panel {.inject.} = newKosmoAgentPanel(
      project,
      configDirectory = project / "claude",
      codexDirectory = project / "codex",
      programs = [getAppFilename(), getAppFilename()],
    )
    defer:
      panel.close()
    require panel.waitForAgentSessions()
    body

suite "Kosmo live chat":
  when defined(linux) or defined(macosx) or defined(windows):
    test "ACP chat routes settings, approvals, file patches, steering and Stop":
      withLocalClients:
        let previousProgram = getEnv("KOSMO_CODEX_ACP")
        let hadProgram = existsEnv("KOSMO_CODEX_ACP")
        putEnv("KOSMO_CODEX_ACP", getAppFilename())
        defer:
          if hadProgram:
            putEnv("KOSMO_CODEX_ACP", previousProgram)
          else:
            delEnv("KOSMO_CODEX_ACP")
        writeFile(project / "agent-acp-project", "")
        panel.startNewChat(apCodex)
        require panel.priorityButton.menu()[2].perform(panel)
        panel.composer.stringValue = "write"
        require panel.sendMessage()
        require panel.waitUntil(
          proc(): bool =
            panel.approvals.len == 1
        )
        require panel.openLink(approvalLink(adAllow, panel.approvals[0].id))
        require panel.waitUntil(
          proc(): bool =
            not panel.sending
        )
        check panel.session.id == "codex-acp-123"
        check "ACP result" in panel.markdownView.markdown()
        check panel.session.turnDiffs.len == 1
        for diff in panel.session.turnDiffs.values:
          check "+after" in diff.patch
        require panel.waitUntil(
          proc(): bool =
            "recorded-acp-turn" in panel.session.turnDiffs
        )
        panel.composer.stringValue = "hold"
        require panel.sendMessage()
        require panel.waitForReply("Holding")
        panel.composer.stringValue = "redirect"
        require panel.sendMessage()
        require panel.waitForReply("Steered")
        require panel.sendButton.sendAction()
        require panel.waitUntil(
          proc(): bool =
            not panel.sending
        )
        check panel.liveStatus == "Stopped"

  test "a cumulative Codex diff replaces the earlier preview and survives a transcript refresh":
    withLocalClients:
      var shown: string
      panel.diffHandler = proc(title, root, patch: string): bool =
        shown = patch
        true
      panel.startNewChat(apCodex)
      panel.composer.stringValue = "live diff"
      require panel.sendMessage()
      require panel.waitForReply()
      check "View changes this turn" in panel.markdownView.markdown()
      require panel.openLink(AgentPromptLinkPrefix & "0")
      check "+replacement" in shown and "+first" notin shown
      writeFile(project / "agent-finish", "")
      require panel.waitForAgentSessions()
      require panel.openLink(AgentPromptLinkPrefix & "0")
      check "+replacement" in shown

  test "shell edits compare against dirty content and leave the real index alone":
    for provider in AgentProvider:
      withLocalClients:
        require runGitCommand(project, ["init", "-q"]).exitCode == 0
        writeFile(project / ".gitignore", "codex/\nclaude/\nrequest.json\nagent-*\n")
        writeFile(project / "source.txt", "staged\n")
        writeFile(project / "deleted.txt", "old file\n")
        require runGitCommand(project, ["add", "."]).exitCode == 0
        let index = runGitCommand(project, ["ls-files", "-s"]).output
        writeFile(project / "source.txt", "draft\n")
        writeFile(project / "unrelated.txt", "unrelated\n")
        writeFile(project / "agent-finish", "")
        panel.startNewChat(provider)
        panel.composer.stringValue = "shell edits"
        require panel.sendMessage()
        require panel.waitForAgentSessions()
        var shown: string
        panel.diffHandler = proc(title, root, patch: string): bool =
          shown = patch
          true
        check "View changes this turn" in panel.markdownView.markdown()
        require panel.openLink(AgentPromptLinkPrefix & "0")
        check "+new line" in shown and "-old file" in shown and "+new file" in shown
        check "+draft" notin shown and "staged" notin shown and "unrelated" notin shown
        check parseGitDiff(shown, project).files.len == 3
        check runGitCommand(project, ["ls-files", "-s"]).output == index

  test "external shell changes belong only to the observed Codex turn":
    withLocalClients:
      require runGitCommand(project, ["init", "-q"]).exitCode == 0
      writeFile(project / ".gitignore", "codex/\n")
      let folder = project / "codex" / "sessions"
      createDir(folder)
      let path = folder / "test.jsonl"
      writeFile(
        path,
        $(%*{"type": "session_meta", "payload": {"id": "codex-123", "cwd": project}}) &
          "\n" &
          """{"type":"event_msg","payload":{"type":"user_message","message":"old"}}""" &
          "\n" &
          """{"type":"event_msg","payload":{"type":"task_started","turn_id":"run"}}""" &
          "\n" &
          """{"type":"event_msg","payload":{"type":"user_message","message":"current"}}""" &
          "\n",
      )
      writeFile(project / "outside.txt", "already here\n")
      panel.refresh()
      require panel.waitForAgentSessions()
      writeFile(project / "script.txt", "during\n")
      let log = open(path, fmAppend)
      log.writeLine """{"type":"event_msg","payload":{"type":"task_complete","turn_id":"run"}}"""
      log.close()
      panel.refresh()
      require panel.waitForAgentSessions()
      writeFile(project / "script.txt", "later\n")
      panel.refresh()
      require panel.waitForAgentSessions()
      var shown: string
      panel.diffHandler = proc(title, root, patch: string): bool =
        shown = patch
        true
      check not panel.openLink(AgentPromptLinkPrefix & "0")
      require panel.openLink(AgentPromptLinkPrefix & "1")
      check "+during" in shown and "later" notin shown and "outside.txt" notin shown
      require panel.openLink(AgentSessionLinkPrefix)
      check shown.count("+during") == 1

  test "reordering keeps the chosen model and effort with each queued message":
    for provider in AgentProvider:
      withLocalClients:
        if provider == apCodex:
          createDir(project / "codex")
          # Without a `model/list` answer, Kosmo falls back to this cache.
          writeFile(
            project / "codex" / "models_cache.json",
            """
            {"models":[{"slug":"internal","visibility":"hide"},
              {"slug":"test-a","display_name":"Alpha","visibility":"list",
               "supported_reasoning_levels":[{"effort":"high"},{"effort":"max"}]},
              {"slug":"test-b","display_name":"Beta","visibility":"list",
               "supported_reasoning_levels":[{"effort":"low"}]}]}""",
          )
          panel.reloadCatalogs()
          require panel.waitUntil(
            proc(): bool =
              "Alpha" in panel.modelButton.menuTitles()
          )
        panel.startNewChat(provider)
        panel.composer.stringValue = "initial"
        require panel.sendMessage()
        require panel.waitForReply()
        panel.composer.stringValue = "remove after reordering"
        require panel.sendMessage(queue = true)
        require panel.modelButton.menu()[1].perform(panel)
        require panel.effortButton.menu()[1].perform(panel)
        if provider == apCodex:
          check panel.modelButton.menu().len == 3
          check panel.modelButton.title == "Alpha"
          check panel.effortButton.title == "High"
          require panel.priorityButton.menu()[2].perform(panel)
        else:
          check panel.priorityButton.isHidden
        panel.composer.stringValue = "next"
        require panel.steerButton.menu()[1].perform(panel)
        let queue = panel.pendingTable
        require queue.reorderRows([1], initRowInsertionDropTarget(0, ddpBefore))
        check queue.selectedIndex == 0
        check "next" in queue.rowTextForSummary(0)
        require panel.modelButton.menu()[2].perform(panel)
        if provider == apCodex:
          check panel.effortButton.menu()[0].state == bsOn
        require panel.editButton.sendAction()
        check panel.modelButton.menu()[1].state == bsOn
        check panel.effortButton.menu()[1].state == bsOn
        require panel.editButton.sendAction()
        check panel.modelButton.menu()[2].state == bsOn
        queue.selectedIndex = 1
        require panel.removeButton.sendAction()
        writeFile(project / "agent-finish", "")
        require panel.waitForAgentSessions()
        let request = parseFile(project / "request.json")
        check request["prompt"].getStr() == "next"
        if provider == apCodex:
          check request["turnParams"]["model"].getStr() == "test-a"
          check request["turnParams"]["effort"].getStr() == "high"
          check request["turnParams"]["serviceTier"].getStr() == "fast"
        else:
          let args = request["args"]
          check args[args.len - 6].getStr() == "--model"
          check args[args.len - 5].getStr() == "sonnet"
          check args[args.len - 4].getStr() == "--effort"
          check args[args.len - 3].getStr() == "low"

  test "menus list the client's models and continue a chat with its recorded model":
    withLocalClients:
      writeFile(
        project / "claude-models.json",
        $(
          %*[
            {
              "value": "default",
              "resolvedModel": "claude-opus-9",
              "displayName": "Default",
            },
            {
              "value": "opus",
              "resolvedModel": "claude-opus-9",
              "displayName": "Opus 9",
              "supportedEffortLevels": ["low", "high"],
            },
            {
              "value": "sonnet",
              "resolvedModel": "claude-sonnet-9",
              "displayName": "Sonnet 9",
              "supportedEffortLevels": ["low", "high"],
            },
            {
              "value": "claude-opus-8",
              "resolvedModel": "claude-opus-8",
              "displayName": "Opus 8",
              "overflow": true,
            },
          ]
        ),
      )
      createDir(project / "claude")
      writeFile(project / "claude" / ".claude.json", "{}")
      writeFile(
        project / "claude" / "settings.json",
        $(
          %*{
            "model": "opus",
            "effortLevel": "high",
            "permissions": {"defaultMode": "acceptEdits"},
          }
        ),
      )
      let folder = claudeProjectDirectory(project, project / "claude")
      createDir(folder)
      writeFile(
        folder / "claude-456.jsonl",
        $(
          %*{
            "type": "user",
            "uuid": "u1",
            "sessionId": "claude-456",
            "cwd": project,
            "timestamp": "2026-12-03T11:02:39.465Z",
            "message": {"role": "user", "content": "Earlier question"},
          }
        ) & "\n" &
          $(
            %*{
              "type": "assistant",
              "sessionId": "claude-456",
              "effort": "low",
              "message": {
                "model": "claude-sonnet-9",
                "stop_reason": "end_turn",
                "content": [{"type": "text", "text": "Earlier answer"}],
              },
            }
          ) & "\n",
      )
      panel.refresh()
      require panel.waitForAgentSessions()
      require panel.session.provider == apClaude
      require panel.waitUntil(
        proc(): bool =
          panel.catalogLoaded(apClaude)
      )
      check panel.modelButton.menuTitles() ==
        @["Provider default · Opus 9", "Opus 9", "Sonnet 9", "More models"]
      check panel.modelButton.menu()[3].submenu()[0].title == "Opus 8"
      check panel.modelButton.title == "Sonnet 9"
      check panel.effortButton.title == "Low"
      check panel.accessButton.title == "Accept edits"
      require panel.accessButton.menu()[3].perform(panel)
      check panel.accessButton.title == "Plan"
      panel.composer.stringValue = "Continue"
      writeFile(project / "agent-finish", "")
      require panel.sendMessage()
      require panel.waitForAgentSessions()
      let args = parseFile(project / "request.json")["args"].to(seq[string])
      check args[^8 .. ^1] ==
        @[
          "--permission-mode", "plan", "--model", "sonnet", "--effort", "low",
          "--resume", "claude-456",
        ]

  test "approval requests wait in the chat until the person answers them":
    for provider in AgentProvider:
      withLocalClients:
        if provider == apCodex:
          createDir(project / "codex")
          writeFile(project / "codex" / "config.toml", "")
          writeFile(
            project / "codex-model-list.json",
            $(
              %*{
                "data": [
                  {
                    "model": "gpt-9",
                    "displayName": "GPT-9",
                    "supportedReasoningEfforts": [{"reasoningEffort": "high"}],
                  }
                ]
              }
            ),
          )
          writeFile(
            project / "codex-config-read.json",
            $(
              %*{
                "config": {
                  "model": "gpt-9",
                  "model_reasoning_effort": "high",
                  "sandbox_mode": "workspace-write",
                }
              }
            ),
          )
          panel.reloadCatalogs()
          require panel.waitUntil(
            proc(): bool =
              panel.modelButton.title == "GPT-9"
          )
          check panel.effortButton.title == "High"
          check panel.accessButton.title == "Workspace write"
        panel.startNewChat(provider)
        if provider == apCodex:
          require panel.accessButton.menu()[1].perform(panel)
        panel.composer.stringValue = "needs approval"
        require panel.sendMessage()
        require panel.waitUntil(
          proc(): bool =
            panel.approvals.len == 1
        )
        let
          approval = panel.approvals[0]
          heading = $provider & " needs approval"
        check heading in panel.markdownView.markdown()
        check "touch approved.txt" in panel.markdownView.markdown()
        check "Needs input" in panel.tabTitle
        let decision = (if provider == apClaude: adAllowSession else: adDeny)
        require panel.openLink(approvalLink(decision, approval.id))
        check panel.approvals.len == 0
        check heading notin panel.markdownView.markdown()
        require panel.waitUntil(
          proc(): bool =
            fileExists(project / "approval.json")
        )
        # Both clients reported 1,200 tokens for this turn.
        require panel.waitUntil(
          proc(): bool =
            "s · ↓ 1.2k tokens)" in panel.composerLabel.text
        )
        check "… (" in panel.composerLabel.text
        let answer = parseFile(project / "approval.json")
        if provider == apClaude:
          check answer["response"]["request_id"].getStr() == "perm-1"
          let response = answer["response"]["response"]
          check response["behavior"].getStr() == "allow"
          check response["updatedInput"]["command"].getStr() == "touch approved.txt"
          check response["updatedPermissions"][0]["mode"].getStr() == "acceptEdits"
        else:
          check answer["id"].getInt() == 77
          check answer["result"]["decision"].getStr() == "decline"
          let thread = parseFile(project / "request.json")["threadParams"]
          check thread["sandbox"].getStr() == "read-only"
          check thread["approvalPolicy"].getStr() == "on-request"
        writeFile(project / "agent-finish", "")
        require panel.waitForAgentSessions()
        check not panel.sending

  test "Claude can withdraw an approval without ending its turn":
    withLocalClients:
      panel.startNewChat(apClaude)
      panel.composer.stringValue = "withdraw approval"
      require panel.sendMessage()
      require panel.waitUntil(
        proc(): bool =
          panel.approvals.len == 1
      )
      let approval = panel.approvals[0]
      writeFile(project / "withdraw-approval", "")
      require panel.waitUntil(
        proc(): bool =
          panel.sending and panel.approvals.len == 0
      )
      check not panel.openLink(approvalLink(adAllow, approval.id))
      check "Claude Code needs approval" notin panel.markdownView.markdown()
      writeFile(project / "agent-finish", "")
      require panel.waitForAgentSessions()

  test "a new chat runs alongside another chat's turn":
    withLocalClients:
      panel.startNewChat(apClaude)
      panel.composer.stringValue = "initial"
      require panel.sendMessage()
      require panel.waitForReply()
      require panel.session.id.len > 0
      check panel.newChatButton.enabled
      panel.startNewChat(apCodex)
      check panel.session.id.len == 0 and panel.session.provider == apCodex
      check not panel.sending
      check panel.chatList.hasWorkingRows()
      panel.composer.stringValue = "next chat"
      require panel.sendMessage()
      check panel.sending
      require panel.waitUntil(
        proc(): bool =
          panel.session.id == "codex-123"
      )
      check panel.runningChats == 2
      writeFile(project / "agent-finish", "")
      require panel.waitUntil(
        proc(): bool =
          panel.runningChats == 0
      )
      require panel.waitForAgentSessions()
      check panel.session.provider == apCodex
      check panel.session.prompts[^1].text == "next chat"

  test "Codex keeps its client for subagents and background commands and reuses it":
    withLocalClients:
      panel.startNewChat(apCodex)
      panel.composer.stringValue = "spawn helper"
      require panel.sendMessage()
      require panel.waitUntil(
        proc(): bool =
          not panel.sending
      )
      check "Spawned a helper" in panel.markdownView.markdown()
      check panel.backgroundWork == "1 subagent working"
      check "1 subagent working" in panel.composerLabel.text
      check panel.chatList.hasWorkingRows()
      let pid = parseFile(project / "request.json")["pid"].getInt()
      when defined(posix):
        check kill(Pid(pid), 0) == 0

      panel.composer.stringValue = "again"
      require panel.sendMessage()
      require panel.waitUntil(
        proc(): bool =
          not panel.sending and "Still here" in panel.markdownView.markdown()
      )
      let reused = parseFile(project / "reused-codex.json")
      check reused["method"].getStr() == "turn/start"
      check reused{"params", "threadId"}.getStr() == "codex-123"
      check reused{"params", "input"}[0]["text"].getStr() == "again"
      check panel.backgroundWork == "1 subagent working"

      writeFile(project / "helper-finish", "")
      require panel.waitUntil(
        proc(): bool =
          panel.backgroundWork == "1 background command running"
      )
      when defined(posix):
        check kill(Pid(pid), 0) == 0
      writeFile(project / "command-finish", "")
      require panel.waitUntil(
        proc(): bool =
          panel.backgroundWork.len == 0
      )
      when defined(posix):
        require panel.waitUntil(
          proc(): bool =
            kill(Pid(pid), 0) == -1 and errno == ESRCH
        )

  test "the history menu stops a chat or ends its background work from another chat":
    withLocalClients:
      proc enabledTitles(menu: Menu): seq[string] =
        for item in menu.items:
          if item.enabled and item.title.len > 0:
            result.add item.title

      let folder = project / "codex" / "sessions"
      createDir(folder)
      writeFile(
        folder / "other.jsonl",
        $(%*{"type": "session_meta", "payload": {"id": "other", "cwd": project}}) & "\n" &
          """{"type":"event_msg","payload":{"type":"user_message","message":"Another conversation"}}""" &
          "\n",
      )
      panel.refresh()
      require panel.waitForAgentSessions()
      var other: AgentSessionSummary
      for entry in panel.chatList.entries:
        if entry.id == "other":
          other = entry
      require other.path.len > 0
      check "Copy Transcript Path" in panel.chatContextMenu(other).enabledTitles()
      require panel.performChatMenuAction(other, cmaCopyTranscriptPath)
      check generalPasteboard().plainText() == other.path

      panel.startNewChat(apCodex)
      panel.composer.stringValue = "spawn helper"
      require panel.sendMessage()
      require panel.waitUntil(
        proc(): bool =
          not panel.sending and panel.backgroundWork.len > 0
      )
      let
        codexPid = parseFile(project / "request.json")["pid"].getInt()
        codex = AgentSessionSummary(provider: apCodex, id: "codex-123")

      panel.startNewChat(apClaude)
      panel.composer.stringValue = "interrupt Claude in place"
      require panel.sendMessage()
      require panel.waitForReply()
      let claude = AgentSessionSummary(provider: apClaude, id: panel.session.id)
      require claude.id.len > 0

      # The Claude chat is displayed; the Codex chat only has background work.
      let menu = panel.chatContextMenu(codex)
      check menu.enabledTitles() ==
        @["Open", "End Background Work", "Copy Chat ID", "Copy Resume Command"]
      require panel.performChatMenuAction(codex, cmaCopyResumeCommand)
      check generalPasteboard().plainText() ==
        "env CODEX_HOME=" & quoteShell(project / "codex") & " codex resume codex-123"
      check not panel.performChatMenuAction(codex, cmaStop)
      require panel.performChatMenuAction(codex, cmaEndBackgroundWork)
      when defined(posix):
        require panel.waitUntil(
          proc(): bool =
            kill(Pid(codexPid), 0) == -1 and errno == ESRCH
        )
      check "End Background Work" notin panel.chatContextMenu(codex).enabledTitles()

      # Stop the Claude turn while another chat is displayed.
      require panel.performChatMenuAction(other, cmaOpen)
      require panel.waitUntil(
        proc(): bool =
          panel.session.id == "other"
      )
      check panel.runningChats == 1
      check "Stop" in panel.chatContextMenu(claude).enabledTitles()
      require panel.performChatMenuAction(claude, cmaStop)
      require panel.waitUntil(
        proc(): bool =
          panel.runningChats == 0
      )
      check panel.session.id == "other"
      check "Another conversation" in panel.markdownView.markdown()

  test "ring meters show the capacity each client reports":
    withLocalClients:
      let window = newWindow("Chat", frame = rect(0, 0, 940, 530))
      defer:
        window.close()
      window.setContentView(panel)
      # Codex records its capacity in rollouts, which Kosmo reads on listing.
      let day = project / "codex" / "sessions" / "2026" / "12" / "20"
      createDir(day)
      writeFile(
        day / "rollout-recorded.jsonl",
        $(%*{"type": "session_meta", "payload": {"id": "recorded", "cwd": project}}) &
          "\n" &
          $(
            %*{
              "timestamp": "2026-12-20T10:00:00Z",
              "type": "event_msg",
              "payload": {
                "type": "token_count",
                "rate_limits": {
                  "primary": {
                    "used_percent": 30.0,
                    "window_minutes": 10080,
                    "resets_at": getTime().toUnix() + 86400,
                  }
                },
              },
            }
          ) & "\n",
      )
      panel.startNewChat(apCodex)
      require panel.refreshButton.sendAction()
      require panel.waitUntil(
        proc(): bool =
          not panel.weeklyMeter.isHidden
      )
      check panel.weeklyMeter.label.text == "wk 70%"
      check panel.fiveHourMeter.isHidden
      check "Weekly limit: 70% left" in panel.weeklyMeter.toolTip

      # A live turn reports newer values.
      panel.composer.stringValue = "report limits"
      require panel.sendMessage()
      require panel.waitUntil(
        proc(): bool =
          not panel.fiveHourMeter.isHidden
      )
      check panel.fiveHourMeter.label.text == "5h 82%"
      check panel.weeklyMeter.label.text == "wk 94%"
      panel.layoutSubtreeIfNeeded()
      check panel.fiveHourMeter.frame.size.width > 0
      check panel.composerLabel.frame.maxX <= panel.fiveHourMeter.frame.minX
      check panel.fiveHourMeter.frame.maxX <= panel.weeklyMeter.frame.minX
      check panel.fiveHourMeter.frame.minY == panel.sendButton.frame.minY
      check panel.weeklyMeter.frame.minY == panel.sendButton.frame.minY
      check panel.weeklyMeter.frame.maxX <= panel.steerButton.frame.minX
      # Switching profiles leaves the running chat on its original account.
      let personal = project / "codex-personal"
      createDir(personal)
      panel.selectProfile(apCodex, personal)
      check not panel.weeklyMeter.isHidden
      check panel.weeklyMeter.label.text == "wk 94%"
      writeFile(project / "agent-finish", "")
      require panel.waitUntil(
        proc(): bool =
          panel.runningChats == 0
      )
      removeFile(project / "agent-finish")

      panel.startNewChat(apCodex)
      check panel.fiveHourMeter.isHidden and panel.weeklyMeter.isHidden

      # Claude Code reports one window at a time.
      panel.startNewChat(apClaude)
      check panel.fiveHourMeter.isHidden and panel.weeklyMeter.isHidden
      panel.composer.stringValue = "report limits"
      require panel.sendMessage()
      require panel.waitUntil(
        proc(): bool =
          not panel.fiveHourMeter.isHidden
      )
      check panel.fiveHourMeter.label.text == "5h 60%"
      check panel.weeklyMeter.isHidden
      writeFile(project / "agent-finish", "")
      require panel.waitUntil(
        proc(): bool =
          panel.runningChats == 0
      )

  test "an account folder lists its own chats and starts new chats with it":
    for provider in AgentProvider:
      withLocalClients:
        let
          client = (if provider == apClaude: "claude" else: "codex")
          personal = project / (client & "-personal")
        for (home, id, text) in [
          (project / client, "work-chat", "Work conversation"),
          (personal, "personal-chat", "Personal conversation"),
        ]:
          if provider == apClaude:
            let folder = claudeProjectDirectory(project, home)
            createDir(folder)
            writeFile(
              folder / id & ".jsonl",
              $(
                %*{
                  "type": "user",
                  "uuid": "u1",
                  "sessionId": id,
                  "cwd": project,
                  "timestamp": "2026-12-03T11:02:39.465Z",
                  "message": {"role": "user", "content": text},
                }
              ) & "\n",
            )
          else:
            createDir(home / "sessions")
            writeFile(
              home / "sessions" / id & ".jsonl",
              $(%*{"type": "session_meta", "payload": {"id": id, "cwd": project}}) & "\n" &
                $(
                  %*{
                    "type": "event_msg",
                    "payload": {"type": "user_message", "message": text},
                  }
                ) & "\n",
            )
        panel.refresh()
        require panel.waitForAgentSessions()
        check panel.chatList.entries.anyIt(it.id == "work-chat")
        check not panel.chatList.entries.anyIt(it.id == "personal-chat")

        var chosen: seq[(AgentProvider, string)]
        panel.profileHandler = proc(provider: AgentProvider, directory: string) =
          chosen.add (provider, directory)
        panel.selectProfile(provider, personal)
        check chosen == @[(provider, personal)]
        check panel.profileDirectory(provider) == personal
        require panel.waitUntil(
          proc(): bool =
            panel.chatList.entries.anyIt(it.id == "personal-chat")
        )
        check not panel.chatList.entries.anyIt(it.id == "work-chat")

        writeFile(project / "agent-finish", "")
        panel.startNewChat(provider)
        panel.composer.stringValue = "initial"
        require panel.sendMessage()
        require panel.waitUntil(
          proc(): bool =
            panel.runningChats == 0
        )
        check parseFile(project / "request.json")["directory"].getStr() == personal
        var resumed: string
        panel.terminalHandler = proc(directory, command: string): bool =
          resumed = command
          true
        require panel.continueInTerminal()
        let variable = (if provider == apClaude: "CLAUDE_CONFIG_DIR" else: "CODEX_HOME")
        check resumed ==
          "env " & variable & "=" & quoteShell(personal) & " " &
          panel.session.key.resumeCommand()

  test "another chat can be read while a local turn keeps running":
    for provider in AgentProvider:
      withLocalClients:
        let folder = project / "codex" / "sessions"
        createDir(folder)
        writeFile(
          folder / "other.jsonl",
          $(%*{"type": "session_meta", "payload": {"id": "other", "cwd": project}}) &
            "\n" &
            """{"type":"event_msg","payload":{"type":"user_message","message":"Another conversation"}}""" &
            "\n",
        )
        panel.refresh()
        require panel.waitForAgentSessions()
        check panel.session.id == "other"

        proc selectRow(id: string) =
          for index, row in panel.chatList.entries:
            if row.id == id:
              TableView(panel.chatList).selectedIndex = index
              return
          check false

        panel.startNewChat(provider)
        panel.composer.stringValue = "initial"
        require panel.sendMessage()
        require panel.waitForReply()
        let liveId = panel.session.id
        require liveId.len > 0
        panel.composer.stringValue = "queued for the live chat"
        require panel.sendMessage(queue = true)
        panel.composer.stringValue = "draft for the live chat"

        check panel.chatList.enabled
        selectRow("other")
        require panel.waitForAgentSessions()
        check panel.session.id == "other"
        check "Another conversation" in panel.markdownView.markdown()
        check "First paragraph" notin panel.markdownView.markdown()
        check panel.chatList.hasWorkingRows()
        check not panel.sending
        check not panel.workingIndicator.animating
        panel.composer.stringValue = "draft for the other chat"
        # Another chat can start its own turn meanwhile.
        check panel.sendButton.enabled and panel.sendButton.title == "Send"

        selectRow(liveId)
        let returned = getMonoTime() + initDuration(seconds = 60)
        while panel.session.id != liveId and getMonoTime() < returned:
          discard panel.pollTranscripts()
          discard getCurrentSigilThread().pollAll(NonBlocking)
          discard drainMainThreadWork()
          sleep(1)
        require panel.session.id == liveId
        require panel.waitForReply()
        check panel.sending
        check panel.sendButton.title == "Stop"
        check panel.sendButton.enabled
        check panel.composer.stringValue() == "draft for the live chat"
        check "Paused" in panel.pendingLabel.text
        check "queued for the live chat" in panel.pendingTable.rowTextForSummary(0)

        selectRow("other")
        require panel.waitForAgentSessions()
        writeFile(project / "agent-finish", "")
        require panel.waitUntil(
          proc(): bool =
            panel.runningChats == 0
        )
        check panel.session.id == "other"
        check panel.composer.stringValue() == "draft for the other chat"
        check "First paragraph" notin panel.markdownView.markdown()

        selectRow(liveId)
        require panel.waitForAgentSessions()
        check panel.session.id == liveId
        check "First paragraph" in panel.markdownView.markdown()
        check panel.composer.stringValue() == "draft for the live chat"
        check "Paused" in panel.pendingLabel.text

  test "a live Codex turn becomes recorded history and resumes the same thread":
    withLocalClients:
      panel.startNewChat(apCodex)
      check not panel.sendMessage()
      let message = "One 'quoted' question\n--with a second line"
      panel.composer.stringValue = message
      require panel.sendMessage()
      check panel.sending
      check panel.workingIndicator.animating
      check not panel.sendMessage()
      check panel.sendButton.title == "Stop"
      for width in [340.0'f32, 960.0'f32, 1400.0'f32]:
        panel.frame = rect(0, 0, width, 560)
        panel.layoutSubtreeIfNeeded()
        let spinner = panel.workingIndicator.frame()
        check panel.queueButton.isHidden and not panel.steerButton.isHidden
        check spinner.size.width > 0
        check panel.workingIndicator.superview() == panel.sendButton
        check panel.sendButton.hitTest(spinner.origin) == panel.sendButton
        check spinner.maxX < panel.sendButton.bounds().size.width / 2
        check panel.modelButton.frame().maxX < panel.effortButton.frame().minX
        check panel.accessButton.frame().maxX < panel.priorityButton.frame().minX
        check not panel.priorityButton.isHidden
        check panel.priorityButton.frame().maxY < panel.steerButton.frame().minY
        check panel.steerButton.frame().maxX < panel.sendButton.frame().minX
      require panel.waitForReply()
      check panel.session.id == "codex-123"
      check panel.session.prompts[^1].text == message
      check "Running `pwd`" in panel.markdownView.markdown()
      check panel.openLink(AgentCommandLinkPrefix & "0-0")
      check "Waiting for a result" in panel.markdownView.markdown()
      let request = parseFile(project / "request.json")
      check request["args"] == %["app-server"]
      check not request["turnParams"].hasKey("model")
      check not request["turnParams"].hasKey("effort")
      check not request["turnParams"].hasKey("serviceTier")
      check request["prompt"].getStr() == message
      check request["directory"].getStr() == project / "codex"
      writeFile(project / "agent-finish", "")
      require panel.waitForAgentSessions()
      check not panel.workingIndicator.animating
      require panel.session.prompts.len == 1
      require panel.session.prompts[0].items.len == 2
      check panel.session.prompts[0].items[0].kind == ciCommand
      check panel.openLink(AgentCommandLinkPrefix & "0-0")
      require panel.waitForAgentSessions()
      check "folder" in panel.markdownView.markdown()
      panel.composer.stringValue = "Follow up"
      require panel.sendMessage()
      require panel.waitForAgentSessions()
      check parseFile(project / "request.json")["resume"].getStr() == "codex-123"
      check panel.session.prompts.len == 2

  test "Claude streams before exit and reconciles partial text without a duplicate":
    withLocalClients:
      for item in panel.profileButton.menu().items():
        if item.title() == "Claude Code · claude":
          require item.perform(panel)
          break
      check panel.profileButton.title == "Claude Code · claude"
      check panel.session.provider == apCodex
      require panel.newChatButton.sendAction()
      panel.composer.stringValue = "Hello"
      require panel.sendMessage()
      require panel.waitForReply()
      check panel.session.provider == apClaude
      let partial = panel.session.prompts
      let request = parseFile(project / "request.json")
      check request["directory"].getStr() == project / "claude"
      check request["args"] ==
        %[
          "-p", "--verbose", "--input-format", "stream-json", "--output-format",
          "stream-json", "--include-partial-messages", "--replay-user-messages",
          "--permission-prompt-tool", "stdio",
        ]
      writeFile(project / "agent-finish", "")
      require panel.waitForAgentSessions()
      check panel.markdownView.markdown().count("First paragraph") == 1
      check "First paragraph, complete." in panel.markdownView.markdown()
      check partial[^1].items[0].markdown == "Résumé ✓\n\nFirst paragraph"
      check panel.session.prompts[^1].items[0].markdown ==
        "Résumé ✓\n\nFirst paragraph, complete."
      panel.composer.stringValue = "Next"
      require panel.sendMessage()
      require panel.waitForAgentSessions()
      let args = parseFile(project / "request.json")["args"]
      check args[args.len - 2].getStr() == "--resume"
      check args[args.len - 1].getStr() == "claude-456"
      check panel.session.prompts.len == 2

  test "Claude shows a live tool and updates its expanded result in place":
    withLocalClients:
      panel.startNewChat(apClaude)
      panel.composer.stringValue = "use tool"
      require panel.sendMessage()
      require panel.waitForReply()
      require panel.openLink(AgentCommandLinkPrefix & "0-0")
      check "Running `pwd`" in panel.markdownView.markdown()
      writeFile(project / "agent-finish", "")
      require panel.waitForAgentSessions()
      let text = panel.markdownView.markdown()
      check "Ran `pwd`" in text
      check "folder" in text
      check "After the command" in text
      check text.count("First paragraph") == 1
      check "First paragraph, complete." in text
      check panel.session.prompts[^1].items.len == 2

  test "Claude Stop preserves the process for a follow-up or tab close":
    for followUp in [true, false]:
      withLocalClients:
        panel.startNewChat(apClaude)
        panel.composer.stringValue = "interrupt Claude in place"
        require panel.sendMessage()
        require panel.waitForReply()
        panel.stopChat()
        require panel.waitForAgentSessions()
        check panel.liveStatus == "Stopped"
        when defined(posix):
          let pid = Pid(parseFile(project / "request.json")["pid"].getInt())
          require kill(pid, 0) == 0
        if followUp:
          panel.composer.stringValue = "Next message"
          require panel.sendMessage()
          require panel.waitForAgentSessions()
          let message = parseFile(project / "reused-claude.json")
          check message{"session_id"}.getStr() == "claude-456"
          check message{"message", "content"}.getStr() == "Next message"
          check "Same process" in panel.markdownView.markdown()
        panel.close()
        when defined(posix):
          require panel.waitUntil(
            proc(): bool =
              kill(pid, 0) == -1 and errno == ESRCH
          )

  test "Return shortcuts steer the running client or keep a separate editable queue":
    for provider in AgentProvider:
      withLocalClients:
        let window = newWindow("Chat", frame = rect(0, 0, 940, 530))
        defer:
          window.close()
        window.setContentView(panel)
        panel.startNewChat(provider)
        panel.composer.stringValue = "steer this"
        require panel.sendMessage()
        require panel.waitForReply()
        require window.makeFirstResponder(panel.composer.textView())
        panel.composer.stringValue = ""
        for modifier in [nimkit.kmControl, nimkit.kmOption]:
          require window.dispatchKeyDown(
            KeyEvent(key: keyEnter, keyCode: keyEnter.ord, modifiers: {modifier})
          )
        check panel.composer.stringValue == "\n\n"
        check panel.session.prompts.len == 1
        panel.composer.stringValue = "later"
        require window.dispatchKeyDown(
          KeyEvent(key: keyEnter, keyCode: keyEnter.ord, modifiers: {nimkit.kmShift})
        )
        check "later" in panel.pendingTable.rowTextForSummary(0)
        let followUp = "change direction ✓\nsecond line"
        panel.composer.stringValue = followUp
        require window.dispatchKeyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
        require panel.waitForReply("Adjusted")
        check panel.session.prompts.len == 2
        check panel.session.prompts[^1].text == followUp
        check panel.session.prompts[^1].items[0].markdown == "Adjusted"
        check "later" in panel.pendingTable.rowTextForSummary(0)
        let control = parseFile(project / "control.json")
        if provider == apCodex:
          check control["method"].getStr() == "turn/steer"
          check control["params"]["expectedTurnId"].getStr() == "begin"
          check control["params"]["input"][0]["text"].getStr() == followUp
          check panel.session.prompts[0].items[0].command.output == "folder"
        else:
          check control["message"]["content"].getStr() == followUp
        require panel.editButton.sendAction()
        check panel.sendButton.title == "Stop"
        require panel.sendButton.sendAction()
        require panel.waitForAgentSessions()
        check panel.liveStatus == "Stopped"
        check not panel.resumeButton.isHidden
        if provider == apCodex:
          let stop = parseFile(project / "interrupt.json")
          check stop["method"].getStr() == "turn/interrupt"
          check stop["params"]["turnId"].getStr() == "begin"

  test "a refused steer preserves a newer draft and still allows Stop":
    withLocalClients:
      panel.startNewChat(apCodex)
      panel.composer.stringValue = "reject steer"
      require panel.sendMessage()
      require panel.waitForReply()
      panel.composer.stringValue = "follow-up"
      require panel.steerButton.sendAction()
      panel.composer.stringValue = "newer draft"
      require panel.waitForReply("turn changed")
      check panel.composer.stringValue == "newer draft"
      check "follow-up" in panel.pendingTable.rowTextForSummary(0)
      check not panel.resumeButton.isHidden
      require panel.sendButton.sendAction()
      require panel.waitForAgentSessions()
      check panel.liveStatus == "Stopped"

  test "dragging queued prompts changes send order and keeps the moved message selected for editing":
    for provider in AgentProvider:
      withLocalClients:
        let window = newWindow("Queued messages", frame = rect(0, 0, 620, 560))
        defer:
          window.close()
        window.setContentView(panel)
        panel.startNewChat(provider)
        panel.layoutSubtreeIfNeeded()
        let editorHeight = panel.composer.frame().size.height
        panel.composer.stringValue = "initial"
        require panel.sendMessage()
        check panel.composer.editable
        panel.composer.stringValue = "original"
        require panel.steerButton.menu()[1].perform(panel)
        require panel.waitForReply()
        panel.composer.stringValue = "remove me"
        require panel.sendMessage(queue = true)
        panel.composer.stringValue = "last"
        require panel.sendMessage(queue = true)
        let table = panel.pendingTable
        require table.rowCount == 3
        table.selectedIndex = 1
        require panel.removeButton.sendAction()
        panel.layoutSubtreeIfNeeded()
        require table.rowCount == 2
        check abs(panel.composer.frame().size.height - editorHeight) < 1
        check table.frame().maxY < panel.composer.frame().minY
        let first = table.rowItemRect(0)
        let second = table.rowItemRect(1)
        let start = table.pointToWindow(initPoint(first.minX + 14, first.minY + 10))
        let drop = table.pointToWindow(initPoint(second.minX + 14, second.maxY - 2))
        require window.mouseDownAt(start)
        require window.mouseDraggedAt(drop)
        require not table.draggingSession().isNil
        require window.mouseUpAt(drop)
        check table.selectedIndex == 1
        check "last" in table.rowTextForSummary(0)
        check "original" in table.rowTextForSummary(1)
        panel.composer.stringValue = "unfinished draft"
        require panel.editButton.sendAction()
        check panel.composer.stringValue == "original"
        check not table.reorderRows([1], initRowInsertionDropTarget(0, ddpBefore))
        panel.composer.stringValue = "edited ✓\nsecond line"
        writeFile(project / "agent-finish", "")
        require panel.waitForAgentSessions()
        check panel.session.prompts.len == 1
        check panel.sendButton.title == "Save"
        require panel.sendMessage()
        require panel.waitForAgentSessions()
        check panel.composer.stringValue == "unfinished draft"
        require panel.session.prompts.len == 3
        check panel.session.prompts[1].text == "last"
        check panel.session.prompts[2].text == "edited ✓\nsecond line"
        check panel.pendingTable.isHidden
        panel.layoutSubtreeIfNeeded()
        check abs(panel.composer.frame().size.height - editorHeight) < 1
        let args = parseFile(project / "request.json")["args"]
        if provider == apClaude:
          check args[args.len - 1].getStr() == "claude-456"
        else:
          check parseFile(project / "request.json")["resume"].getStr() == "codex-123"
          check panel.session.prompts[0].items[0].command.output == "folder"

  test "external Codex activity delays submission until that turn completes":
    withLocalClients:
      let folder = project / "codex" / "sessions"
      createDir(folder)
      let path = folder / "test.jsonl"
      writeFile(
        path,
        $(%*{"type": "session_meta", "payload": {"id": "codex-123", "cwd": project}}) &
          "\n" &
          """{"type":"event_msg","payload":{"type":"task_started","turn_id":"begin"}}""" &
          "\n" &
          """{"type":"event_msg","payload":{"type":"user_message","message":"external"}}""" &
          "\n",
      )
      panel.refresh()
      require panel.waitForAgentSessions()
      require panel.workingIndicator.animating
      check panel.sendButton.title == "Stop"
      panel.composer.stringValue = "while external"
      require panel.steerButton.sendAction()
      require panel.waitForAgentSessions()
      let steer = parseFile(project / "control.json")
      check steer["method"].getStr() == "turn/steer"
      check steer["params"]["expectedTurnId"].getStr() == "begin"
      require panel.sendButton.sendAction()
      require panel.waitForAgentSessions()
      let stop = parseFile(project / "control.json")
      check stop["method"].getStr() == "turn/interrupt"
      check stop["params"]["turnId"].getStr() == "begin"
      check panel.sendButton.title == "Stop"
      panel.composer.stringValue = "after external"
      require panel.sendMessage(queue = true)
      check not panel.sending
      check not fileExists(project / "request.json")
      writeFile(project / "agent-finish", "")
      let file = open(path, fmAppend)
      file.writeLine """{"type":"event_msg","payload":{"type":"task_complete","turn_id":"begin"}}"""
      file.close()
      panel.refresh()
      require panel.waitForAgentSessions()
      let request = parseFile(project / "request.json")
      check request["resume"].getStr() == "codex-123"
      check request["prompt"].getStr() == "after external"
      check panel.pendingTable.isHidden

  test "a failed turn pauses pending prompts without overwriting a newer draft":
    withLocalClients:
      panel.startNewChat(apClaude)
      panel.composer.stringValue = "fail"
      require panel.sendMessage()
      panel.composer.stringValue = "later"
      require panel.sendMessage(queue = true)
      panel.composer.stringValue = "unsent"
      require panel.waitForAgentSessions()
      check panel.composer.stringValue == "unsent"
      check not panel.resumeButton.isHidden
      require panel.removeButton.sendAction()
      writeFile(project / "agent-finish", "")
      require panel.resumeButton.sendAction()
      require panel.waitForAgentSessions()
      check panel.composer.stringValue == "unsent"
      require panel.session.prompts.len == 1
      check panel.session.prompts[0].text == "later"

  test "a failed start restores the draft and Stop releases a running client":
    withLocalClients:
      panel.startNewChat(apClaude)
      panel.composer.stringValue = "fail"
      require panel.sendMessage()
      require panel.waitForAgentSessions()
      check panel.composer.stringValue == "fail"
      check "Please sign in first" in panel.liveStatus
      check "Please sign in first" in panel.markdownView.markdown()
      check panel.session.prompts.len == 0
      panel.composer.stringValue = "retry"
      require panel.sendMessage()
      require panel.waitForReply()
      panel.composer.stringValue = "wait until resumed"
      require panel.sendMessage(queue = true)
      panel.stopChat()
      require panel.waitForAgentSessions()
      check panel.liveStatus == "Stopped"
      check not panel.resumeButton.isHidden
      require panel.editButton.sendAction()
      check panel.composer.stringValue == "wait until resumed"
      panel.composer.stringValue = "discard"
      require panel.editButton.sendAction()
      require panel.removeButton.sendAction()
      check not panel.workingIndicator.animating
      check not panel.sending
      check panel.sendButton.title == "Send"

  when defined(posix):
    test "Send retries a refused Codex resume through the local server only before startup":
      withLocalClients:
        writeFile(project / "agent-finish", "")
        panel.startNewChat(apCodex)
        panel.composer.stringValue = "initial"
        require panel.sendMessage()
        require panel.waitForAgentSessions()
        writeFile(project / "refuse-resume", "")
        panel.composer.stringValue = "shared"
        require panel.sendButton.sendAction()
        require panel.waitForAgentSessions()
        let request = parseFile(project / "request.json")
        check request["args"] == %["app-server", "proxy"]
        check request["prompt"].getStr() == "shared"
        check panel.session.prompts.len == 2
        check panel.composer.stringValue.len == 0
        panel.composer.stringValue = "busy"
        require panel.sendMessage()
        require panel.waitForAgentSessions()
        check panel.composer.stringValue == "busy"
        check "Codex is still working" in panel.markdownView.markdown()
        removeFile(project / "refuse-resume")
        panel.composer.stringValue = "already started"
        require panel.sendMessage()
        require panel.waitForAgentSessions()
        check panel.composer.stringValue == "already started"
        check "active writer" in panel.markdownView.markdown()
        check panel.session.prompts.len == 2

    test "closing a tab reaps its child even without another workspace pulse":
      withLocalClients:
        panel.startNewChat(apCodex)
        panel.composer.stringValue = "long running"
        require panel.sendMessage()
        require panel.waitForReply()
        let pid = Pid(parseFile(project / "request.json")["pid"].getInt())
        require kill(pid, 0) == 0
        panel.close()
        let deadline = getMonoTime() + initDuration(seconds = 60)
        while getMonoTime() < deadline and kill(pid, 0) == 0:
          discard getCurrentSigilThread().pollAll(NonBlocking)
          discard drainMainThreadWork()
          sleep(5)
        check kill(pid, 0) == -1 and errno == ESRCH

when defined(posix):
  import merenda/services/backgroundprocesses
  from std/osproc import terminate
  privateAccess(ProjectConnection)

  template withSshProject(body: untyped) =
    block:
      let project {.inject.} = createTempDir("k' ", "", "/tmp")
      defer:
        removeDir(project)
      writeFile(project / "agent-test-project", project)
      let ssh = project / "ssh"
      let helper = project / ".local/bin/kosmo-remote"
      createDir(helper.parentDir())
      writeFile(
        helper,
        "#!/bin/sh\nexec " & quoteShell(getAppFilename()) &
          " --test-kosmo-remote \"$@\"\n",
      )
      setFilePermissions(helper, {fpUserRead, fpUserWrite, fpUserExec})
      writeFile(
        ssh,
        "#!/bin/sh\nfor command do :; done\nexec env HOME=" & quoteShell(project) &
          " /bin/sh -c \"$command\"\n",
      )
      setFilePermissions(ssh, {fpUserRead, fpUserWrite, fpUserExec})
      let oldPath = getEnv("PATH")
      putEnv("PATH", project & ":" & oldPath)
      defer:
        putEnv("PATH", oldPath)
      let destination {.inject.} = RemoteProject(host: "test@fixture", path: project)
      body

  suite "Kosmo agent sessions over SSH":
    test "reattach to a pending Codex approval and finish the original turn":
      withSshProject:
        var service = startBackgroundProcess(
          getAppFilename(), ["--test-agent-service", project], ""
        )
        defer:
          releaseProcess(service)
        let deadline = getMonoTime() + initDuration(seconds = 60)
        while not fileExists(project / "listening") and getMonoTime() < deadline:
          sleep(5)
        require fileExists(project / "listening")
        let panel = newKosmoAgentPanel(project, remote = destination)
        defer:
          panel.close()
        require panel.waitForAgentSessions()
        checkpoint panel.remoteConnection.diagnostic
        require panel.remoteConnection.mode == persistent
        panel.startNewChat(apCodex)
        panel.composer.stringValue = "needs approval"
        require panel.sendMessage()
        require panel.waitUntil(
          proc(): bool =
            panel.approvals.len > 0 or not panel.sending
        )
        checkpoint panel.remoteConnection.diagnostic & " " & panel.liveStatus
        require panel.approvals.len == 1
        panel.close()
        let resumed = newKosmoAgentPanel(project, remote = destination)
        defer:
          resumed.close()
        require resumed.waitUntil(
          proc(): bool =
            not resumed.loading
        )
        checkpoint resumed.remoteConnection.diagnostic
        require resumed.remoteConnection.mode == persistent
        require resumed.approvals.len == 1
        check resumed.session.id == "codex-123"
        check "First paragraph" in resumed.markdownView.markdown()
        # A dropped channel must leave the request pending and the local queue
        # paused. Refresh should attach without resubmitting either prompt.
        resumed.composer.stringValue = "queue after approval"
        require resumed.sendMessage(queue = true)
        resumed.remoteConnection.process.terminate()
        require resumed.waitUntil(
          proc(): bool =
            resumed.remoteConnection.mode == disconnected
        )
        check "SSH disconnected" in resumed.markdownView.markdown()
        require resumed.refreshButton.sendAction()
        require resumed.waitUntil(
          proc(): bool =
            not resumed.loading
        )
        require resumed.approvals.len == 1
        check "Paused" in resumed.pendingLabel.text
        require resumed.answerApproval(resumed.approvals[0].id, adAllow)
        writeFile(project / "agent-finish", "")
        require resumed.waitForAgentSessions()
        check resumed.remoteConnection.mode == persistent
        check fileExists(project / "approval.json")
        check "queue after approval" in resumed.pendingTable.rowTextForSummary(0)
        check resumed.session.prompts.len == 1
        check resumed.session.path.startsWith(project / ".codex")

    test "a non-private socket directory falls back to direct Claude on the remote profile":
      withSshProject:
        createDir(project / ".kosmo-agent")
        setFilePermissions(
          project / ".kosmo-agent", {fpUserRead, fpUserWrite, fpUserExec, fpGroupRead}
        )
        createDir(project / ".claude-work" / "projects")
        let panel = newKosmoAgentPanel(project, remote = destination)
        defer:
          panel.close()
        require panel.waitForAgentSessions()
        checkpoint panel.remoteConnection.diagnostic
        require panel.remoteConnection.mode == direct
        check "private" in panel.remoteConnection.diagnostic
        check "Claude Code · work" in menuTitles(panel.profileButton)
        panel.selectProfile(apClaude, project / ".claude-work")
        require panel.waitForAgentSessions()
        panel.startNewChat(apClaude)
        panel.composer.stringValue = "hello"
        require panel.sendMessage()
        require panel.waitForReply()
        writeFile(project / "agent-finish", "")
        require panel.waitForAgentSessions()
        check panel.session.id == "claude-456"
        check parseFile(project / "request.json")["directory"].getStr() ==
          project / ".claude-work"
        check panel.remoteConnection.mode == direct
