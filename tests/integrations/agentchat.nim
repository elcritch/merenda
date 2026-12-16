import std/[json, monotimes, os, strutils, tempfiles, times, unittest]
when defined(posix):
  from std/posix import kill, Pid, errno, ESRCH
import sigils/threads
import merenda/foundation/mainthreadwork
import merenda/nimkit
import merenda/kosmo/kosmo

proc waitForReply(panel: KosmoAgentPanel): bool =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while getMonoTime() < deadline:
    panel.pollTranscripts()
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    if not panel.sending:
      return
    if "First paragraph" in panel.markdownView.markdown():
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
      require panel.waitForReply()
      check panel.session.id == "codex-123"
      check panel.session.prompts[^1].text == message
      let request = parseFile(project / "request.json")
      check request["args"] == %["exec", "--json", "-"]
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
      check parseFile(project / "request.json")["args"] ==
        %["exec", "resume", "--json", "codex-123", "-"]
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
          "-p", "--verbose", "--output-format", "stream-json",
          "--include-partial-messages",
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
      panel.stopChat()
      require panel.waitForAgentSessions()
      check panel.liveStatus == "Stopped"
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
        panel.composer.stringValue = "shared"
        require panel.sendButton.sendAction()
        require panel.waitForAgentSessions()
        let request = parseFile(project / "request.json")
        check request["args"] ==
          %["exec", "resume", "--remote", "unix://", "--json", "codex-123", "-"]
        check request["prompt"].getStr() == "shared"
        check panel.session.prompts.len == 2
        check panel.composer.stringValue.len == 0
        panel.composer.stringValue = "busy"
        require panel.sendMessage()
        require panel.waitForAgentSessions()
        check panel.composer.stringValue == "busy"
        check "Codex is still working" in panel.markdownView.markdown()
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
