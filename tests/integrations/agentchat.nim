import std/[json, monotimes, os, strutils, tempfiles, times, unittest]
when defined(posix):
  from std/posix import kill, Pid, errno, ESRCH
import sigils/threads
import merenda/foundation/mainthreadwork
import merenda/nimkit
import merenda/kosmo/kosmo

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
      for width in [340.0'f32, 960.0'f32]:
        panel.frame = rect(0, 0, width, 560)
        panel.layoutSubtreeIfNeeded()
        let spinner = panel.workingIndicator.frame()
        check not panel.queueButton.isHidden
        check spinner.size.width > 0
        check spinner.minX > panel.newChatButton.frame().maxX
        check spinner.maxX < panel.queueButton.frame().minX
        check panel.queueButton.frame().maxX < panel.steerButton.frame().minX
        check panel.steerButton.frame().maxX < panel.sendButton.frame().minX
      require panel.waitForReply()
      check panel.session.id == "codex-123"
      check panel.session.prompts[^1].text == message
      check "Running `pwd`" in panel.markdownView.markdown()
      check panel.openLink(AgentCommandLinkPrefix & "0-0")
      check "Waiting for a result" in panel.markdownView.markdown()
      let request = parseFile(project / "request.json")
      check request["args"] == %["app-server"]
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
      require panel.newChatButton.menu()[ord(apClaude)].perform(panel)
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
        const primary =
          (when defined(macosx): {nimkit.kmCommand}
          else: {nimkit.kmControl})
        panel.composer.stringValue = "later"
        require window.dispatchKeyDown(
          KeyEvent(
            key: keyEnter, keyCode: keyEnter.ord, modifiers: primary + {nimkit.kmShift}
          )
        )
        check "later" in panel.pendingButton.title
        let followUp = "change direction ✓\nsecond line"
        panel.composer.stringValue = followUp
        require window.dispatchKeyDown(
          KeyEvent(key: keyEnter, keyCode: keyEnter.ord, modifiers: primary)
        )
        require panel.waitForReply("Adjusted")
        check panel.session.prompts.len == 2
        check panel.session.prompts[^1].text == followUp
        check panel.session.prompts[^1].items[0].markdown == "Adjusted"
        check "later" in panel.pendingButton.title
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
      check "follow-up" in panel.pendingButton.title
      check not panel.resumeButton.isHidden
      require panel.sendButton.sendAction()
      require panel.waitForAgentSessions()
      check panel.liveStatus == "Stopped"

  test "pending prompts wait for edits and resume the same chat in order":
    for provider in AgentProvider:
      withLocalClients:
        panel.startNewChat(provider)
        panel.composer.stringValue = "initial"
        require panel.sendMessage()
        check panel.composer.editable
        panel.composer.stringValue = "original"
        require panel.queueButton.sendAction()
        require panel.waitForReply()
        panel.composer.stringValue = "remove me"
        require panel.sendMessage(queue = true)
        panel.composer.stringValue = "last"
        require panel.sendMessage(queue = true)
        require panel.pendingButton.menu()[1].perform(panel)
        require panel.removeButton.sendAction()
        require panel.pendingButton.menu()[0].perform(panel)
        panel.composer.stringValue = "unfinished draft"
        require panel.editButton.sendAction()
        check panel.composer.stringValue == "original"
        panel.composer.stringValue = "edited ✓\nsecond line"
        writeFile(project / "agent-finish", "")
        require panel.waitForAgentSessions()
        check panel.session.prompts.len == 1
        check panel.sendButton.title == "Save"
        require panel.sendMessage()
        require panel.waitForAgentSessions()
        check panel.composer.stringValue == "unfinished draft"
        require panel.session.prompts.len == 3
        check panel.session.prompts[1].text == "edited ✓\nsecond line"
        check panel.session.prompts[2].text == "last"
        check panel.pendingButton.isHidden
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
      check panel.pendingButton.isHidden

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
