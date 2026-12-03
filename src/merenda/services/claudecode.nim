## Read Claude Code session transcripts and hook events.
##
## Claude Code stores each session as JSON Lines under
## `~/.claude/projects/<project-slug>/<session-id>.jsonl`. The format is not a
## published API, so parsing skips records it does not recognize instead of
## failing. Hook events use Claude Code's documented hook input fields.

import std/[algorithm, json, os, strutils, tables, times]
when defined(posix):
  from std/posix import Stat, S_ISREG, stat

const
  ClaudeConfigDirectoryEnvironment* = "CLAUDE_CONFIG_DIR"
  ClaudeSessionListLimit* = 30
  ClaudePromptPreviewLimit* = 4_000
  ClaudeHookTextLimit* = 2_000

type
  ClaudeEditStatus* = enum
    cesPending ## The tool call has no result yet.
    cesApplied
    cesFailed ## The tool reported an error or the user rejected it.

  ClaudeEdit* = object
    toolUseId*: string
    tool*: string ## `Edit`, `MultiEdit`, or `Write`.
    filePath*: string ## Absolute path written by the tool.
    timestamp*: string
    status*: ClaudeEditStatus
    created*: bool
    patch*: string ## A unified Git diff for `filePath`; empty while pending.
    additions*, deletions*: int

  ClaudePrompt* = object
    id*: string
    text*: string
    timestamp*: string
    edits*: seq[ClaudeEdit]

  ClaudeSession* = object
    id*: string
    path*: string
    title*: string
    cwd*: string
    gitBranch*: string
    prompts*: seq[ClaudePrompt]
    errorMessage*: string

  ClaudeSessionSummary* = object
    id*: string
    path*: string
    title*: string
    modified*: Time
    size*: int64

  ClaudeFileStamp* = object
    path*: string
    modified*: Time
    size*: int64

  ClaudeActivity* = enum
    caUnknown
    caIdle
    caWorking
    caWaiting
    caEnded

  ClaudeHookEvent* = object
    ## The fields Kosmo uses from one Claude Code hook invocation.
    name*: string ## `hook_event_name`, such as `PostToolUse`.
    sessionId*: string
    transcriptPath*: string
    cwd*: string
    toolName*: string
    filePath*: string ## The target of an editing tool, when present.
    message*: string ## A notification message or a submitted prompt.
    notificationType*: string ## Such as `permission_prompt` or `auth_success`.

  ClaudeSessionStatus* = object
    activity*: ClaudeActivity
    detail*: string
    transcriptPath*: string
    cwd*: string

func claudeProjectSlug*(path: string): string =
  ## Return Claude Code's directory name for a project path.
  for ch in path:
    result.add(if ch in {'a' .. 'z', 'A' .. 'Z', '0' .. '9'}: ch else: '-')

proc claudeConfigDirectory*(): string =
  ## Return Claude Code's configuration directory.
  result = getEnv(ClaudeConfigDirectoryEnvironment)
  if result.len == 0:
    result = getHomeDir() / ".claude"

proc claudeProjectDirectory*(
    projectPath: string, configDirectory = claudeConfigDirectory()
): string =
  ## Return the directory holding the transcripts for `projectPath`.
  configDirectory / "projects" / claudeProjectSlug(projectPath)

func firstLine(text: string): string =
  for line in text.splitLines():
    let stripped = line.strip()
    if stripped.len > 0:
      return stripped

func truncated(text: string, limit: int): string =
  if text.len <= limit:
    return text
  var cut = limit
  while cut > 0 and (text[cut].ord and 0xC0) == 0x80:
    dec cut
  text[0 ..< cut] & "…"

func taggedValue(text, tag: string): string =
  let
    opening = "<" & tag & ">"
    closing = "</" & tag & ">"
    first = text.find(opening)
  if first < 0:
    return
  let last = text.find(closing, first + opening.len)
  if last > first:
    result = text[first + opening.len ..< last].strip()

func promptText(text: string): string =
  ## Return the text a person typed, or an empty string for generated messages.
  let stripped = text.strip()
  if stripped.len == 0 or stripped.startsWith("<local-command-") or
      stripped.startsWith("[Request interrupted") or
      stripped.startsWith("<system-reminder>") or
      stripped.startsWith("<task-notification>"):
    return
  let command = stripped.taggedValue("command-name")
  if command.len > 0:
    let arguments = stripped.taggedValue("command-args")
    return
      if arguments.len > 0:
        command & " " & arguments
      else:
        command
  stripped

func userPrompt(record: JsonNode): string =
  if record{"isMeta"}.getBool() or record{"isSidechain"}.getBool():
    return
  let content = record{"message", "content"}
  if content.isNil:
    return
  if content.kind == JString:
    return content.getStr().promptText()
  if content.kind != JArray:
    return
  var parts: seq[string]
  for part in content:
    case part{"type"}.getStr()
    of "text":
      let text = part{"text"}.getStr().promptText()
      if text.len > 0:
        parts.add text
    of "tool_result":
      return
    else:
      discard
  parts.join("\n\n")

iterator arrayItems(node: JsonNode): JsonNode =
  ## Yield array elements, ignoring missing or mistyped values.
  if not node.isNil and node.kind == JArray:
    for item in node:
      yield item

proc relativeDiffPath(filePath, root: string): string =
  ## A diff path relative to `root`, using `..` for files outside it, so the
  ## Git Diff view resolves each file against the session's working directory.
  result = filePath
  if root.len > 0 and filePath.isAbsolute():
    try:
      result = relativePath(filePath, root)
    except ValueError:
      discard
  result = result.replace('\\', '/')

proc addPatchLine(edit: var ClaudeEdit, line: string) =
  edit.patch.add line
  edit.patch.add '\n'
  if line.startsWith('+'):
    inc edit.additions
  elif line.startsWith('-'):
    inc edit.deletions

proc addHeader(edit: var ClaudeEdit, path: string, created: bool) =
  edit.patch = "diff --git a/" & path & " b/" & path & "\n"
  if created:
    edit.patch.add "new file mode 100644\n--- /dev/null\n"
  else:
    edit.patch.add "--- a/" & path & "\n"
  edit.patch.add "+++ b/" & path & "\n"

func contentLines(text: string): seq[string] =
  if text.len > 0:
    result = text.splitLines()
    if text.endsWith('\n'):
      result.setLen(result.len - 1)

proc addReplacementHunk(edit: var ClaudeEdit, oldText, newText: string) =
  ## Fallback when Claude Code did not record line numbers for an edit.
  let
    oldLines = oldText.contentLines()
    newLines = newText.contentLines()
  edit.patch.add "@@ -1," & $oldLines.len & " +1," & $newLines.len & " @@\n"
  for line in oldLines:
    edit.addPatchLine("-" & line)
  for line in newLines:
    edit.addPatchLine("+" & line)

proc applyToolResult(edit: var ClaudeEdit, input, output: JsonNode, root: string) =
  ## Build the edit's patch from the tool result, falling back to its input.
  let path = edit.filePath.relativeDiffPath(root)
  edit.created =
    edit.tool == "Write" and not output.isNil and output{"type"}.getStr() == "create"
  edit.addHeader(path, edit.created)
  let hunks =
    if output.isNil:
      nil
    else:
      output{"structuredPatch"}
  var recordedHunks: int
  for hunk in hunks.arrayItems():
    let lines = hunk{"lines"}
    if lines.isNil or lines.kind != JArray or lines.len == 0:
      continue
    inc recordedHunks
    edit.patch.add "@@ -" & $hunk{"oldStart"}.getInt() & "," & $hunk{"oldLines"}.getInt() &
      " +" & $hunk{"newStart"}.getInt() & "," & $hunk{"newLines"}.getInt() & " @@\n"
    for line in lines:
      edit.addPatchLine(line.getStr())
  if recordedHunks > 0:
    discard
  elif edit.tool == "Write":
    let lines = input{"content"}.getStr().contentLines()
    if edit.created:
      edit.patch.add "@@ -0,0 +1," & $lines.len & " @@\n"
      for line in lines:
        edit.addPatchLine("+" & line)
    else:
      edit.addReplacementHunk("", input{"content"}.getStr())
  elif edit.tool == "MultiEdit":
    for change in input{"edits"}.arrayItems():
      edit.addReplacementHunk(
        change{"old_string"}.getStr(), change{"new_string"}.getStr()
      )
  else:
    edit.addReplacementHunk(input{"old_string"}.getStr(), input{"new_string"}.getStr())
  if edit.additions + edit.deletions == 0 and not edit.created:
    # Neither the result nor the input describes a change to show.
    edit.patch.setLen(0)

func isEditingTool(name: string): bool =
  name in ["Edit", "MultiEdit", "Write"]

proc parseClaudeSession*(content: string, path = ""): ClaudeSession =
  ## Parse a transcript's prompts and the file edits each prompt caused.
  ## Unknown or malformed records are skipped.
  result.path = path
  result.id = path.splitFile().name
  var
    pending: Table[string, (int, int, JsonNode)]
    firstPrompt: string
  for line in content.splitLines():
    if line.len == 0 or line[0] != '{':
      continue
    var record: JsonNode
    try:
      record = parseJson(line)
    except CatchableError:
      continue
    if record.kind != JObject:
      continue
    if result.id.len == 0:
      result.id = record{"sessionId"}.getStr()
    if result.cwd.len == 0:
      result.cwd = record{"cwd"}.getStr()
    let branch = record{"gitBranch"}.getStr()
    if branch.len > 0:
      result.gitBranch = branch
    case record{"type"}.getStr()
    of "ai-title":
      result.title = record{"aiTitle"}.getStr()
    of "summary":
      if result.title.len == 0:
        result.title = record{"summary"}.getStr()
    of "user":
      let text = record.userPrompt()
      if text.len > 0:
        if firstPrompt.len == 0:
          firstPrompt = text.firstLine()
        result.prompts.add ClaudePrompt(
          id: record{"uuid"}.getStr(),
          text: text.truncated(ClaudePromptPreviewLimit),
          timestamp: record{"timestamp"}.getStr(),
        )
        continue
      let content = record{"message", "content"}
      if content.isNil or content.kind != JArray:
        continue
      for part in content:
        if part{"type"}.getStr() != "tool_result":
          continue
        let id = part{"tool_use_id"}.getStr()
        if id notin pending:
          continue
        let (promptIndex, editIndex, input) = pending[id]
        pending.del(id)
        template edit(): untyped =
          result.prompts[promptIndex].edits[editIndex]

        if part{"is_error"}.getBool():
          edit.status = cesFailed
        else:
          edit.status = cesApplied
          let output = record{"toolUseResult"}
          edit.applyToolResult(
            input,
            if output.isNil or output.kind != JObject: nil else: output,
            result.cwd,
          )
    of "assistant":
      if record{"isSidechain"}.getBool() or result.prompts.len == 0:
        continue
      let content = record{"message", "content"}
      if content.isNil or content.kind != JArray:
        continue
      for part in content:
        let name = part{"name"}.getStr()
        if part{"type"}.getStr() != "tool_use" or not name.isEditingTool():
          continue
        let input = part{"input"}
        if input.isNil or input.kind != JObject:
          continue
        let id = part{"id"}.getStr()
        result.prompts[^1].edits.add ClaudeEdit(
          toolUseId: id,
          tool: name,
          filePath: input{"file_path"}.getStr(),
          timestamp: record{"timestamp"}.getStr(),
        )
        if id.len > 0:
          pending[id] = (result.prompts.high, result.prompts[^1].edits.high, input)
    else:
      discard
  if result.title.len == 0:
    result.title = firstPrompt.truncated(80)

proc isRegularFile(path: string): bool =
  ## Whether `path` is, or links to, a regular file. Reading a named pipe or
  ## device would block the worker indefinitely. `getFileInfo` reports those
  ## as `pcFile`, so POSIX systems check the mode directly.
  when defined(posix):
    var status: Stat
    result = stat(path.cstring, status) == 0 and S_ISREG(status.st_mode)
  else:
    try:
      result = getFileInfo(path, followSymlink = true).kind == pcFile
    except OSError:
      discard

proc readClaudeSession*(path: string): ClaudeSession =
  ## Read and parse one transcript; I/O failures are reported in `errorMessage`.
  try:
    if not path.isRegularFile():
      raise newException(IOError, "Not a regular file: " & path)
    result = parseClaudeSession(readFile(path), path)
  except CatchableError as error:
    result.path = path
    result.id = path.splitFile().name
    result.errorMessage = error.msg

proc sessionTitle(path: string): string =
  ## Find a session title without parsing every record.
  var firstPrompt: string
  try:
    for line in lines(path):
      if "\"ai-title\"" in line:
        try:
          let title = parseJson(line){"aiTitle"}.getStr()
          if title.len > 0:
            result = title
        except CatchableError:
          discard
      elif firstPrompt.len == 0 and "\"type\":\"user\"" in line and
          "\"tool_result\"" notin line:
        try:
          firstPrompt = parseJson(line).userPrompt().firstLine()
        except CatchableError:
          discard
  except CatchableError:
    discard
  if result.len == 0:
    result = firstPrompt.truncated(80)

proc listClaudeSessions*(
    projectPath: string,
    configDirectory = claudeConfigDirectory(),
    limit = ClaudeSessionListLimit,
): seq[ClaudeSessionSummary] =
  ## List a project's sessions, most recently modified first.
  let directory = claudeProjectDirectory(projectPath, configDirectory)
  if not dirExists(directory):
    return
  for kind, path in walkDir(directory):
    if kind notin {pcFile, pcLinkToFile} or not path.endsWith(".jsonl"):
      continue
    try:
      if not path.isRegularFile():
        continue
      let info = getFileInfo(path, followSymlink = true)
      result.add ClaudeSessionSummary(
        id: path.splitFile().name,
        path: path,
        modified: info.lastWriteTime,
        size: info.size,
      )
    except OSError:
      discard
  result.sort(
    proc(left, right: ClaudeSessionSummary): int =
      cmp(right.modified, left.modified)
  )
  if result.len > limit:
    result.setLen(limit)
  for summary in result.mitems:
    summary.title = summary.path.sessionTitle()

proc fileStamp(path: string): ClaudeFileStamp =
  result.path = path
  try:
    let info = getFileInfo(path)
    result.modified = info.lastWriteTime
    result.size = info.size
  except OSError:
    discard

proc claudeTranscriptStamps*(
    projectPath, selectedPath: string, configDirectory = claudeConfigDirectory()
): seq[ClaudeFileStamp] =
  ## File metadata that changes when the displayed sessions change. With no
  ## `selectedPath`, every transcript is covered so that resuming an older
  ## session, which only appends to its file, is noticed.
  let directory = claudeProjectDirectory(projectPath, configDirectory)
  result.add fileStamp(directory)
  if selectedPath.len > 0:
    result.add fileStamp(selectedPath)
    return
  var paths: seq[string]
  try:
    for kind, path in walkDir(directory):
      if kind in {pcFile, pcLinkToFile} and path.endsWith(".jsonl"):
        paths.add path
  except OSError:
    discard
  paths.sort()
  for path in paths:
    result.add fileStamp(path)

proc displayTime*(timestamp: string): string =
  ## Format an ISO 8601 transcript timestamp in local time.
  if timestamp.len < 19:
    return timestamp
  try:
    let time = parse(timestamp[0 .. 18], "yyyy-MM-dd'T'HH:mm:ss", utc()).toTime()
    result = time.local().format("MMM d, HH:mm")
  except CatchableError:
    result = timestamp

func activityTitle*(activity: ClaudeActivity): string =
  case activity
  of caUnknown: ""
  of caIdle: "Idle"
  of caWorking: "Working"
  of caWaiting: "Needs input"
  of caEnded: "Ended"

proc parseClaudeHookEvent*(content: string): ClaudeHookEvent =
  ## Keep the small, display-relevant fields of a hook's JSON input.
  ## Raises `ValueError` for input that is not a hook event.
  let node =
    try:
      parseJson(content)
    except CatchableError as error:
      raise newException(ValueError, "Invalid Claude Code hook input: " & error.msg)
  if node.kind != JObject or node{"hook_event_name"}.getStr().len == 0:
    raise newException(ValueError, "Claude Code hook input has no event name")
  result.name = node{"hook_event_name"}.getStr()
  result.sessionId = node{"session_id"}.getStr()
  result.transcriptPath = node{"transcript_path"}.getStr()
  result.cwd = node{"cwd"}.getStr()
  result.toolName = node{"tool_name"}.getStr()
  result.filePath = node{"tool_input", "file_path"}.getStr()
  result.notificationType = node{"notification_type"}.getStr()
  result.message = (
    if node.hasKey("prompt"): node{"prompt"}.getStr()
    else: node{"message"}.getStr()
  ).truncated(ClaudeHookTextLimit)

func toJson*(event: ClaudeHookEvent): string =
  ## Serialize an event for transport to a running Kosmo process.
  $(
    %*{
      "hook_event_name": event.name,
      "session_id": event.sessionId,
      "transcript_path": event.transcriptPath,
      "cwd": event.cwd,
      "tool_name": event.toolName,
      "tool_input": {"file_path": event.filePath},
      "message": event.message,
      "notification_type": event.notificationType,
    }
  )

func changesFiles*(event: ClaudeHookEvent): bool =
  ## Whether the event follows a tool call that may have edited files.
  event.name == "PostToolUse" and event.toolName.isEditingTool()

func applyHookEvent*(status: var ClaudeSessionStatus, event: ClaudeHookEvent) =
  ## Update a session's live status from one hook event.
  if event.transcriptPath.len > 0:
    status.transcriptPath = event.transcriptPath
  if event.cwd.len > 0:
    status.cwd = event.cwd
  case event.name
  of "SessionStart":
    status.activity = caIdle
    status.detail = ""
  of "UserPromptSubmit":
    status.activity = caWorking
    status.detail = event.message.firstLine().truncated(120)
  of "PreToolUse":
    status.activity = caWorking
    status.detail =
      if event.filePath.len > 0:
        event.toolName & " " & event.filePath.extractFilename()
      else:
        event.toolName
  of "PostToolUse", "SubagentStop":
    status.activity = caWorking
  of "PermissionRequest":
    status.activity = caWaiting
    status.detail = event.message.firstLine().truncated(120)
  of "Notification":
    # Older Claude Code versions omit the type; their notifications all ask
    # for input. `idle_prompt` only reports that an idle session is still idle,
    # and informational types such as `auth_success` leave activity as is.
    if event.notificationType in
        ["", "permission_prompt", "elicitation_dialog", "elicitation_url_dialog"]:
      status.activity = caWaiting
      status.detail = event.message.firstLine().truncated(120)
  of "Stop":
    status.activity = caIdle
    status.detail = ""
  of "SessionEnd":
    status.activity = caEnded
    status.detail = ""
  else:
    discard
