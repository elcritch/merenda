## Claude Code transcript parsing, the Claude sessions tab, and hook relay.

import std/[json, monotimes, options, os, strutils, tempfiles, times, unittest]

import sigils/[core, threads]
import merenda/nimkit
import merenda/kosmo/kosmo
import merenda/nimkit/mainthread
when defined(posix):
  from std/posix import mkfifo

const SessionId = "5f0c2a8e-0000-4000-8000-000000000001"

proc userRecord(uuid, cwd: string, content: JsonNode, extra = newJObject()): JsonNode =
  result = %*{
    "type": "user",
    "uuid": uuid,
    "sessionId": SessionId,
    "cwd": cwd,
    "gitBranch": "feature/claude",
    "timestamp": "2026-12-03T11:02:39.465Z",
    "message": {"role": "user", "content": content},
  }
  for key, value in extra:
    result[key] = value

proc toolUse(id, name: string, input: JsonNode, sidechain = false): JsonNode =
  %*{
    "type": "assistant",
    "isSidechain": sidechain,
    "timestamp": "2026-12-03T11:03:00.000Z",
    "message": {
      "role": "assistant",
      "content": [
        {"type": "text", "text": "Editing."},
        {"type": "tool_use", "id": id, "name": name, "input": input},
      ],
    },
  }

proc toolResult(id: string, output: JsonNode, isError = false): JsonNode =
  result = %*{
    "type": "user",
    "message": {
      "role": "user",
      "content": [{"type": "tool_result", "tool_use_id": id, "is_error": isError}],
    },
  }
  if not output.isNil:
    result["toolUseResult"] = output

proc transcript(cwd: string): string =
  let file = cwd / "src" / "app.nim"
  var records = @[
    userRecord("prompt-1", cwd, %"Rename `value` to *total*\n\nThen update callers."),
    toolUse(
      "edit-1",
      "Edit",
      %*{
        "file_path": file, "old_string": "let value = 1", "new_string": "let total = 1"
      },
    ),
    toolResult(
      "edit-1",
      %*{
        "filePath": file,
        "structuredPatch": [
          {
            "oldStart": 3,
            "oldLines": 3,
            "newStart": 3,
            "newLines": 3,
            "lines": [" import std/os", "-let value = 1", "+let total = 1", " echo 1"],
          }
        ],
      },
    ),
    toolUse(
      "edit-2", "Edit", %*{"file_path": file, "old_string": "a", "new_string": "b"}
    ),
    toolResult(
      "edit-2",
      %*{
        "structuredPatch": [
          {
            "oldStart": 9,
            "oldLines": 1,
            "newStart": 9,
            "newLines": 1,
            "lines": ["-echo value", "+echo total"],
          }
        ]
      },
    ),
    toolUse(
      "rejected", "Edit", %*{"file_path": file, "old_string": "x", "new_string": "y"}
    ),
    toolResult("rejected", nil, isError = true),
    toolUse(
      "sidechain",
      "Write",
      %*{"file_path": file, "content": "ignored"},
      sidechain = true,
    ),
    userRecord(
      "meta",
      cwd,
      %*[{"type": "text", "text": "Skill instructions"}],
      %*{"isMeta": true},
    ),
    userRecord("interrupt", cwd, %*[{"type": "text", "text": "[Request interrupted"}]),
    userRecord(
      "prompt-2",
      cwd,
      %"<command-name>/review</command-name>\n<command-message>review</command-message>\n<command-args>src/app.nim</command-args>",
    ),
    toolUse(
      "write-1",
      "Write",
      %*{"file_path": cwd / "notes.md", "content": "# Notes\nfirst\n"},
    ),
    toolResult("write-1", %*{"type": "create", "structuredPatch": []}),
    toolUse(
      "multi-1",
      "MultiEdit",
      %*{
        "file_path": file, "edits": [{"old_string": "one\ntwo", "new_string": "three"}]
      },
    ),
    toolResult("multi-1", %*{}),
    toolUse(
      "pending", "Edit", %*{"file_path": file, "old_string": "p", "new_string": "q"}
    ),
    %*{"type": "ai-title", "aiTitle": "Rename value", "sessionId": SessionId},
  ]
  for record in records:
    result.add $record & "\n"
  result.add "not json\n"

proc writeSession(configDirectory, projectPath: string): string =
  let directory = claudeProjectDirectory(projectPath, configDirectory)
  createDir(directory)
  result = directory / SessionId & ".jsonl"
  writeFile(result, transcript(projectPath))

proc hookEvent(name, cwd: string, extra = newJObject()): ClaudeHookEvent =
  var node = %*{"hook_event_name": name, "session_id": SessionId, "cwd": cwd}
  for key, value in extra:
    node[key] = value
  parseClaudeHookEvent($node)

proc tabTitle(tabs: DocumentTabs, prefix: string): string =
  for item in tabs.items:
    if item.identifier.startsWith(prefix):
      return item.title

proc waitFor(condition: proc(): bool): bool =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while getMonoTime() < deadline:
    if condition():
      return true
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    sleep(5)
  condition()

suite "Claude Code transcripts":
  test "prompts own their edits, with Git patches built from recorded hunks":
    let session = parseClaudeSession(transcript("/work/project"), "/x/session.jsonl")
    check session.id == "session"
    check session.title == "Rename value"
    check session.cwd == "/work/project"
    check session.gitBranch == "feature/claude"
    require session.prompts.len == 2
    check session.prompts[0].text.startsWith("Rename `value`")
    check session.prompts[1].text == "/review src/app.nim"

    let first = session.prompts[0].edits
    require first.len == 3
    check first[0].status == cesApplied
    check first[0].patch ==
      "diff --git a/src/app.nim b/src/app.nim\n--- a/src/app.nim\n+++ b/src/app.nim\n" &
      "@@ -3,3 +3,3 @@\n import std/os\n-let value = 1\n+let total = 1\n echo 1\n"
    check first[0].additions == 1 and first[0].deletions == 1
    check first[2].status == cesFailed
    check first[2].patch.len == 0

    let second = session.prompts[1].edits
    require second.len == 3
    check second[0].created
    check "new file mode" in second[0].patch
    check "@@ -0,0 +1,2 @@\n+# Notes\n+first\n" in second[0].patch
    check second[1].tool == "MultiEdit"
    check "@@ -1,2 +1,1 @@\n-one\n-two\n+three\n" in second[1].patch
    check second[2].status == cesPending

  test "a chat's recorded model maps onto the client's catalog and defaults":
    var content: string
    for record in [
      userRecord("u1", "/work/project", %"Plan it"),
      %*{
        "type": "assistant",
        "effort": "low",
        "message": {
          "id": "m1",
          "model": "claude-sonnet-9",
          "usage": {"output_tokens": 10},
          "content": [{"type": "text", "text": "Done"}],
        },
      },
      # Each content block repeats its message's usage.
      %*{
        "type": "assistant",
        "message": {"id": "m1", "usage": {"output_tokens": 25}, "content": []},
      },
      %*{
        "type": "assistant",
        "message":
          {"model": "<synthetic>", "content": [{"type": "text", "text": "Retry"}]},
      },
    ]:
      content.add $record & "\n"
    let parsed = parseClaudeSession(content)
    let recorded = parsed.settings
    check recorded == TurnSettings(model: "claude-sonnet-9", effort: "low")
    check parsed.prompts[0].outputTokens == 25
    check (apClaude, "a b").AgentKey.resumeCommand() == "claude --resume 'a b'"
    check (apCodex, "").AgentKey.resumeCommand() == ""

    # The shape of Claude Code's `initialize` control response.
    let response = %*{
      "models": [
        {"value": "default", "resolvedModel": "claude-opus-9", "displayName": "Default"},
        {
          "value": "opus",
          "resolvedModel": "claude-opus-9",
          "displayName": "Opus 9",
          "supportsEffort": true,
          "supportedEffortLevels": ["low", "max"],
        },
        {
          "value": "sonnet",
          "resolvedModel": "claude-sonnet-9",
          "displayName": "Sonnet 9",
        },
        {
          "value": "claude-opus-8-20250101",
          "resolvedModel": "claude-opus-8-20250101",
          "displayName": "Opus 8",
          "overflow": true,
        },
      ]
    }
    var catalog = AgentCatalog(models: parseClaudeModels(response))
    require catalog.models.len == 3
    check catalog.models[0].efforts == @["low", "max"]
    check catalog.models[1].efforts.len == 0
    check catalog.models[2].more
    check claudeModelTitle("claude-haiku-4-5-20251001") == "Haiku 4.5"
    check claudeModelTitle("gpt-6") == "gpt-6"

    # An alias's full name selects the alias. Values matching the client's
    # defaults stay with the client, and permissions are never inherited.
    catalog.defaults = TurnSettings(model: "opus", effort: "high", access: "plan")
    check catalog.chatSettings(recorded) == TurnSettings(model: "sonnet", effort: "low")
    check catalog.chatSettings(TurnSettings(model: "claude-opus-9", effort: "high")) ==
      TurnSettings()
    check catalog.chatSettings(TurnSettings(model: "claude-gone-1")).model ==
      "claude-gone-1"

  test "malformed tool results and edits outside the project still produce diffs":
    let cwd = "/work/project"
    var content: string
    for record in [
      userRecord("prompt", cwd, %"Edit things"),
      toolUse("bad-hunk", "Edit", %*{"file_path": cwd / "a.nim", "old_string": "x"}),
      toolResult("bad-hunk", %*{"structuredPatch": [{"oldStart": 1, "lines": 42}]}),
      toolUse("bad-multi", "MultiEdit", %*{"file_path": cwd / "b.nim", "edits": "x"}),
      toolResult("bad-multi", %*{}),
      toolUse(
        "outside", "Edit", %*{"file_path": "/work/shared/c.nim", "new_string": "z"}
      ),
      toolResult("outside", %*{}),
    ]:
      content.add $record & "\n"
    let edits = parseClaudeSession(content).prompts[0].edits
    require edits.len == 3
    for edit in edits:
      check edit.status == cesApplied
    # An unusable hunk falls back to the tool input.
    check edits[0].patch.endsWith("@@ -1,1 +1,0 @@\n-x\n")
    # Neither the result nor the input describes a change.
    check edits[1].patch.len == 0
    let snapshot = parseGitDiff(edits[2].patch, cwd)
    require snapshot.files.len == 1
    check snapshot.files[0].path == "../shared/c.nim"

  test "following the latest session notices an older session being resumed":
    let
      config = createTempDir("kosmo-claude-stamps-", "")
      project = "/work/project"
      latest = writeSession(config, project)
      older = latest.parentDir() / "older.jsonl"
    defer:
      removeDir(config)
    writeFile(older, $userRecord("p", project, %"Old prompt") & "\n")
    let
      following = claudeTranscriptStamps(project, "", config)
      pinned = claudeTranscriptStamps(project, latest, config)
    let file = open(older, fmAppend)
    file.write $userRecord("q", project, %"Resumed") & "\n"
    file.close()
    check claudeTranscriptStamps(project, "", config) != following
    check claudeTranscriptStamps(project, latest, config) == pinned

  when defined(posix):
    test "named pipes are not read as sessions":
      let
        config = createTempDir("kosmo-claude-fifo-", "")
        project = "/work/project"
        latest = writeSession(config, project)
        fifo = latest.parentDir() / "pipe.jsonl"
      defer:
        removeDir(config)
      require mkfifo(fifo.cstring, 0o600) == 0
      let sessions = listClaudeSessions(project, config)
      require sessions.len == 1
      check sessions[0].path == latest
      check readClaudeSession(fifo).errorMessage.len > 0

  test "combined prompt patches keep one Git Diff section per file":
    let session = parseClaudeSession(transcript("/work/project"))
    let snapshot =
      parseGitDiff(session.prompts[0].edits.combinedPatch(), "/work/project")
    require snapshot.files.len == 1
    check snapshot.files[0].path == "src/app.nim"
    check snapshot.files[0].additions == 2
    check snapshot.files[0].deletions == 2

  test "sessions list newest first under Claude Code's project slug":
    let
      config = createTempDir("kosmo-claude-config-", "")
      project = "/work/my.project"
    defer:
      removeDir(config)
    check claudeProjectSlug(project) == "-work-my-project"
    let latest = writeSession(config, project)
    let older = latest.parentDir() / "older.jsonl"
    writeFile(older, $userRecord("p", project, %"First prompt\nmore") & "\n")
    setLastModificationTime(older, getTime() - initDuration(hours = 1))
    let sessions = listClaudeSessions(project, config)
    require sessions.len == 2
    check sessions[0].path == latest
    check sessions[0].title == "Rename value"
    check sessions[1].title == "First prompt"

  test "SDK chats are retagged in place for Claude Code's resume picker":
    let config = createTempDir("kosmo-claude-config-", "")
    defer:
      removeDir(config)
    let path = config / "sdk.jsonl"
    # A nested key and quoted text must not be mistaken for the record's tag.
    let first = userRecord(
      "p",
      "/p",
      %*[
        {
          "type": "tool_result",
          "content": "\"entrypoint\":\"sdk-cli\"",
          "input": {"entrypoint": "sdk-cli"},
        }
      ],
    )
    first["entrypoint"] = %"sdk-cli"
    let later = userRecord("q", "/p", %"Next", %*{"entrypoint": "sdk-cli"})
    let original =
      $(%*{"type": "queue-operation"}) & "\n" & $first & "\n" & $later & "\n"
    writeFile(path, original)

    check showInResumePicker(path)
    let content = readFile(path)
    check content.len == original.len
    let lines = content.splitLines()
    check lines[0] == ($(%*{"type": "queue-operation"}))
    let tagged = parseJson(lines[1])
    check tagged{"entrypoint"}.getStr() == "cli"
    check tagged{"message", "content"}[0]{"input", "entrypoint"}.getStr() == "sdk-cli"
    check lines[2] == $later
    check not showInResumePicker(path)
    check not showInResumePicker(config / "missing.jsonl")

  test "transcripts show whether another client's turn is still running":
    let config = createTempDir("kosmo-claude-turn-", "")
    defer:
      removeDir(config)
    let path = config / SessionId & ".jsonl"
    var records: seq[JsonNode]
    proc state(records: seq[JsonNode]): tuple[parsed: Option[string], scanned: bool] =
      var content: string
      for record in records:
        content.add $record & "\n"
      writeFile(path, content)
      (parseClaudeSession(content).activeTurn, scanClaudeSummary(path).working)

    proc reply(stop: string): JsonNode =
      %*{
        "type": "assistant",
        "message": {
          "role": "assistant",
          "stop_reason": stop,
          "content": [{"type": "text", "text": "Done."}],
        },
      }

    check records.state() == (none(string), false)
    records.add userRecord("p1", "/p", %"Build it")
    check records.state() == (some("p1"), true)
    records.add toolUse("t1", "Bash", %*{"command": "make"})
    records.add toolResult("t1", nil)
    # An automatic compaction during the turn does not end it.
    records.add userRecord("summary", "/p", %"Continued", %*{"isCompactSummary": true})
    let compacted = records.state()
    check compacted.parsed.isSome and compacted.scanned
    records.add reply("end_turn")
    records.add userRecord("side", "/p", %"Subagent prompt", %*{"isSidechain": true})
    check records.state() == (none(string), false)
    records.add userRecord("p2", "/p", %"Again")
    records.add reply("tool_use")
    check records.state() == (some("p2"), true)
    records.add userRecord(
      "stop", "/p", %*[{"type": "text", "text": "[Request interrupted by user]"}]
    )
    check records.state() == (none(string), false)
    records.add userRecord("p3", "/p", %"Once more")
    records.add %*{"type": "system", "subtype": "turn_duration"}
    check records.state() == (none(string), false)
    records.add userRecord("p4", "/p", %"<command-name>/effort</command-name>")
    records.add userRecord(
      "out", "/p", %"<local-command-stdout>high</local-command-stdout>"
    )
    check records.state() == (none(string), false)

    records.add userRecord("p5", "/p", %"Left running")
    discard records.state()
    check readClaudeSession(path).activeTurn == some("p5")
    setLastModificationTime(
      path, getTime() - ClaudeTurnIdleLimit - initDuration(minutes = 1)
    )
    let quiet = readClaudeSession(path)
    check quiet.activeTurn.isNone
    check quiet.modified.claudeTurnIdle(getTime())

  test "hook events update a session's activity":
    var status: ClaudeSessionStatus
    status.applyHookEvent(
      hookEvent("UserPromptSubmit", "/p", %*{"prompt": "Do it\nnow"})
    )
    check status.activity == caWorking
    check status.detail == "Do it"
    let edit = hookEvent(
      "PostToolUse",
      "/p",
      %*{"tool_name": "Edit", "tool_input": {"file_path": "/p/a.nim"}},
    )
    check edit.changesFiles()
    check parseClaudeHookEvent(edit.toJson()) == edit
    status.applyHookEvent(
      hookEvent(
        "Notification",
        "/p",
        %*{"message": "Signed in", "notification_type": "auth_success"},
      )
    )
    check status.activity == caWorking
    let permission = hookEvent(
      "Notification",
      "/p",
      %*{"message": "Approve Bash", "notification_type": "permission_prompt"},
    )
    check parseClaudeHookEvent(permission.toJson()) == permission
    status.applyHookEvent(permission)
    check status.activity == caWaiting
    check status.detail == "Approve Bash"
    status.applyHookEvent(hookEvent("Stop", "/p"))
    check status.activity == caIdle
    status.applyHookEvent(
      hookEvent("Notification", "/p", %*{"notification_type": "idle_prompt"})
    )
    check status.activity == caIdle
    expect ValueError:
      discard parseClaudeHookEvent("{}")

  test "Claude tool results remain available across user turns without the source file":
    let dir = createTempDir("claude-tool-", "")
    defer:
      removeDir(dir)
    let path = dir / "session.jsonl"
    var response = toolResult("cmd", nil, isError = true)
    response["message"]["content"][0]["content"] =
      %*[{"type": "text", "text": "build failed"}]
    writeFile(
      path,
      $userRecord("p", dir, %"Build") & "\n" &
        $toolUse("cmd", "Bash", %*{"command": "/bin/bash -c 'nim c app.nim'"}) & "\n" &
        $userRecord("q", dir, %"And test") & "\n" & $response & "\n",
    )
    let session = readClaudeSession(path)
    require session.prompts.len == 2
    let items = session.prompts[0].items
    require items.len == 2
    check items[0].markdown == "Editing."
    require items[1].kind == ciCommand
    let command = items[1].command
    check command.status == "Failed"
    removeFile(path)
    check command.input == "nim c app.nim"
    check command.summary == "nim c app.nim"
    check command.output == "build failed"

suite "Kosmo Claude sessions tab":
  test "long chats keep early and recent messages together across refreshes":
    var session = ClaudeSession(id: "s", path: "/x/s.jsonl", title: "Many prompts")
    for index in 1 .. 55:
      var prompt = ClaudePrompt(id: "p" & $index, text: "Turn " & $index & " text")
      prompt.addReply("**Reply " & $index & "**")
      session.prompts.add prompt
    let panel = newKosmoClaudePanel("/work/project", reads = false)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 800, 540)
    panel.applySessions(@[], session)
    require panel.waitForClaudeSessions()
    template visible(): string =
      panel.markdownView.textStorage().stringValue()

    check "Reply 55" in visible()
    check "Turn 1 text" in visible()
    check visible().find("Reply 1") > visible().find("Turn 1 text")
    session.prompts.add ClaudePrompt(id: "p56", text: "Newest prompt")
    panel.applySessions(@[], session)
    require panel.waitForClaudeSessions()
    check "Turn 1 text" in visible()
    check "Newest prompt" in visible()

  test "the working spinner follows hook activity and the chat window":
    let
      window = newWindow("Chat activity", frame = rect(0, 0, 860, 560))
      panel = newKosmoClaudePanel("/work", reads = false)
      spinner = panel.workingIndicator
      clock = window.animationScheduler()
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.applySessions(@[], ClaudeSession(id: SessionId, path: "/work/s.jsonl"))
    require panel.waitForClaudeSessions()
    panel.layoutSubtreeIfNeeded()
    let picker = panel.sessionButton.frame()
    check spinner.isHidden
    require panel.handleHookEvent(hookEvent("UserPromptSubmit", "/work"))
    panel.layoutSubtreeIfNeeded()
    check spinner.progressIndicatorStyle == pisSpinning
    check spinner.animating and not spinner.isHidden
    check spinner.superview() == panel.sendButton
    check panel.sessionButton.frame() == picker
    clock.tick(initDuration(milliseconds = 250))
    let phase = spinner.animationPhase
    check phase > 0
    require panel.handleHookEvent(hookEvent("PreToolUse", "/work"))
    check spinner.animationPhase == phase
    clock.tick(initDuration(milliseconds = 900))
    check spinner.animationPhase < phase
    window.setContentView(nil)
    check clock.animationCount() == 0
    window.setContentView(panel)
    check clock.animationCount() == 1
    require panel.handleHookEvent(hookEvent("PermissionRequest", "/work"))
    check panel.sendButton.title == "Stop"
    check not panel.sendButton.enabled
    check "Claude" in panel.sendButton.toolTip
    check not panel.queueButton.isHidden
    check spinner.isHidden and not spinner.animating
    check clock.animationCount() == 0
    require panel.handleHookEvent(hookEvent("PostToolUse", "/work"))
    check spinner.animating
    require panel.handleHookEvent(hookEvent("Stop", "/work"))
    check spinner.isHidden and not spinner.animating
    check clock.animationCount() == 0

  test "another client's open turn runs the spinner until it ends or goes quiet":
    let
      window = newWindow("External activity", frame = rect(0, 0, 860, 560))
      panel = newKosmoClaudePanel("/work", reads = false)
      spinner = panel.workingIndicator
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    var session = ClaudeSession(
      id: SessionId, path: "/work/s.jsonl", activeTurn: some("p"), modified: getTime()
    )
    let other = AgentSessionSummary(
      provider: apClaude, id: "other", working: true, modified: getTime()
    )
    panel.applySessions(@[other], session)
    require panel.waitForClaudeSessions()
    check spinner.animating
    check panel.chatList.hasWorkingRows()

    # A client that quit mid-turn leaves the transcript open but unchanged.
    panel.session.modified = getTime() - ClaudeTurnIdleLimit - initDuration(seconds = 1)
    panel.pollTranscripts()
    check not spinner.animating

    session.activeTurn = none(string)
    var finished = other
    finished.working = false
    panel.applySessions(@[finished], session)
    check not spinner.animating
    check not panel.chatList.hasWorkingRows()

  test "incoming turns keep a drawable transcript and follow it over 200 ms":
    let
      window = newWindow("Chat arrivals", frame = rect(0, 0, 980, 590))
      panel = newKosmoClaudePanel("/work", reads = false)
      view = panel.markdownView
      scroll = view.scrollView()
      manager = view.textView().layoutManager()
      clock = window.animationScheduler()
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    var session = ClaudeSession(id: "s", path: "/x/s.jsonl", title: "Live")
    for index in 1 .. 18:
      session.prompts.add ClaudePrompt(id: $index, text: "Turn " & $index)
    panel.applySessions(@[], session)
    require panel.waitForClaudeSessions()
    panel.layoutSubtreeIfNeeded()
    let start = scroll.contentOffset().y
    require start > 0
    require start == scroll.maximumContentOffset().y

    session.prompts.add ClaudePrompt(id: "19", text: "A new turn")
    panel.applySessions(@[], session)
    var lostLayout = false
    require waitFor(
      proc(): bool =
        panel.layoutSubtreeIfNeeded()
        if not manager.hasLayoutForCurrentStorage():
          lostLayout = true
        not view.isMarkdownParsing() and not view.isMarkdownRendering() and
          not manager.isBackgroundLayoutPending() and
          "A new turn" in view.textStorage().stringValue()
    )
    check not lostLayout
    check manager.snapshotBuildThreadId() != getThreadId()
    check scroll.contentOffset().y == start
    let finish = scroll.maximumContentOffset().y
    require finish > start
    clock.tick(initDuration(milliseconds = 100))
    check scroll.contentOffset().y > start
    check scroll.contentOffset().y < finish
    clock.tick(initDuration(milliseconds = 100))
    check scroll.contentOffset().y == finish

    session.prompts.addReply(session.prompts.high, "Another reply")
    panel.applySessions(@[], session)
    require panel.waitForClaudeSessions()
    clock.tick(initDuration(milliseconds = 50))
    let halfway = scroll.contentOffset().y
    require halfway > finish
    session.prompts.add ClaudePrompt(id: "20", text: "Arriving during the animation")
    panel.applySessions(@[], session)
    require panel.waitForClaudeSessions()
    check scroll.contentOffset().y == halfway
    clock.tick(initDuration(milliseconds = 50))
    check scroll.contentOffset().y > halfway
    scroll.scrollTo(initPoint(0, 32))
    clock.tick(initDuration(milliseconds = 150))
    check scroll.contentOffset().y == 32
    session.prompts.add ClaudePrompt(id: "21", text: "Stay here")
    panel.applySessions(@[], session)
    require panel.waitForClaudeSessions()
    clock.tick(initDuration(milliseconds = 200))
    check scroll.contentOffset().y == 32

  test "the tab lists prompts, opens edit diffs, and follows hook events":
    let
      config = createTempDir("kosmo-claude-tab-", "")
      project = createTempDir("kosmo-claude-project-", "")
      previousConfig = getEnv(ClaudeConfigDirectoryEnvironment)
      manager = newKosmoWindowManager(newApplication("Kosmo Claude sessions"))
      frontend = newKosmoApplication(manager, project, monitorsGitStatus = false)
    defer:
      manager.close()
      putEnv(ClaudeConfigDirectoryEnvironment, previousConfig)
      removeDir(config)
      removeDir(project)
    putEnv(ClaudeConfigDirectoryEnvironment, config)
    discard writeSession(config, project)
    frontend.show()
    require frontend.showClaudeSessions(project)
    let tabs = frontend.editorPane.documentTabs
    check tabs.selectedIdentifier.startsWith(KosmoClaudeTabIdentifier)
    require frontend.editorPane.contentView of KosmoClaudePanel
    let panel = KosmoClaudePanel(frontend.editorPane.contentView)
    require panel.waitForClaudeSessions()
    check frontend.window.firstResponder() == Responder(panel.composer.textView())
    check panel.composer.textView().isFocusVisible()
    check panel.markdownView.textView().focusRingType == frtNone
    check panel.session.prompts.len == 2
    let text = panel.markdownView.textStorage().stringValue()
    check "Rename value" in panel.sessionButton.title
    check "Rename `value` to *total*" in text
    check "/review src/app.nim" in text
    check "src/app.nim" in text

    check panel.openLink(ClaudeEditLinkPrefix & "edit-1")
    require not frontend.gitDiffPanel.isNil
    check frontend.gitDiffPanel.snapshot.files.len == 1
    check frontend.gitDiffPanel.snapshot.files[0].path == "src/app.nim"
    check tabs.selectedIdentifier == KosmoClaudeDiffTabIdentifier

    let response = manager.openCliRequestForTesting(
      KosmoCliOpenRequest(
        requestId: "claude-hook",
        kind: kcrClaudeEvent,
        claudeEvent:
          hookEvent("UserPromptSubmit", project, %*{"prompt": "Next"}).toJson(),
      )
    )
    check response.delivered
    check response.errors.len == 0
    check tabs.tabTitle(KosmoClaudeTabIdentifier & ":") ==
      "Claude · " & project.lastPathPart() & " · Working"

    let path = claudeProjectDirectory(project, config) / SessionId & ".jsonl"
    let file = open(path, fmAppend)
    file.write $userRecord("prompt-3", project, %"A third prompt") & "\n"
    file.close()
    discard manager.openCliRequestForTesting(
      KosmoCliOpenRequest(
        requestId: "claude-stop",
        kind: kcrClaudeEvent,
        claudeEvent: hookEvent("Stop", project).toJson(),
      )
    )
    check waitFor(
      proc(): bool =
        panel.pollTranscripts()
        panel.session.prompts.len == 3
    )
    check panel.tabTitle() == "Claude · " & project.lastPathPart()

    # Resuming an older session only appends to its file.
    let older = path.parentDir() / "older.jsonl"
    writeFile(older, $userRecord("old", project, %"Older session") & "\n")
    setLastModificationTime(older, getTime() - initDuration(hours = 1))
    check waitFor(
      proc(): bool =
        panel.pollTranscripts()
        panel.sessions.len == 2
    )
    let resumed = open(older, fmAppend)
    resumed.write $userRecord("new", project, %"Resumed prompt") & "\n"
    resumed.close()
    check waitFor(
      proc(): bool =
        panel.pollTranscripts()
        panel.session.path == older
    )
    check panel.session.prompts.len == 2

  test "each project root has its own agent tab, chosen from the active file":
    let
      workspace = createTempDir("kosmo-agent-roots-", "")
      roots = @[workspace / "first", workspace / "second"]
      previousClaude = getEnv(ClaudeConfigDirectoryEnvironment)
      previousCodex = getEnv(CodexHomeEnvironment)
    for root in roots:
      createDir(root)
      writeFile(root / "notes.txt", "notes")
    # Configuration directories that were never written keep both clients idle.
    putEnv(ClaudeConfigDirectoryEnvironment, workspace / "claude")
    putEnv(CodexHomeEnvironment, workspace / "codex")
    let
      manager = newKosmoWindowManager(newApplication("Kosmo agent roots"))
      frontend = newKosmoApplication(manager, roots[0], monitorsGitStatus = false)
    defer:
      manager.close()
      putEnv(ClaudeConfigDirectoryEnvironment, previousClaude)
      putEnv(CodexHomeEnvironment, previousCodex)
      removeDir(workspace)
    frontend.show()
    require frontend.openPath(roots[1])
    require frontend.fileTree.rootPaths == roots
    require frontend.openPath(roots[1] / "notes.txt")
    require frontend.showAgentSessions()
    require frontend.editorPane.contentView of KosmoAgentPanel
    check KosmoAgentPanel(frontend.editorPane.contentView).projectPath == roots[1]

    var opener: MenuItem
    for item in frontend.fileTree.itemContextMenu(roots[0]).items():
      if item.title == "Agent Sessions":
        opener = item
    require not opener.isNil
    for item in frontend.fileTree.itemContextMenu(roots[0] / "notes.txt").items():
      check item.title != "Agent Sessions"
    require opener.perform(frontend.fileTree)
    require frontend.editorPane.contentView of KosmoAgentPanel
    let first = KosmoAgentPanel(frontend.editorPane.contentView)
    check first.projectPath == roots[0]
    check first.tabTitle().endsWith(" · first")
    # Showing agents from a root's tab keeps that root.
    require frontend.showAgentSessions()
    check frontend.editorPane.contentView == first
    let tabs = frontend.editorPane.documentTabs.identifiers()
    for root in roots:
      check KosmoAgentTabIdentifier & ":" & root in tabs
