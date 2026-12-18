## Read Claude Code session transcripts and hook events.
##
## Claude Code stores each session as JSON Lines under
## `~/.claude/projects/<project-slug>/<session-id>.jsonl`. The format is not a
## published API, so parsing skips records it does not recognize instead of
## failing. Hook events use Claude Code's documented hook input fields.

import std/[algorithm, json, options, os, strutils, tables, times]
import ./[types, patches, commands]
export types, patches

const ClaudeConfigDirectoryEnvironment* = "CLAUDE_CONFIG_DIR"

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

const
  SdkEntrypoint = "\"entrypoint\":\"sdk-cli\""
  CliEntrypoint = "\"entrypoint\":\"cli\"    "
  EntrypointSearchLimit = 64

static:
  doAssert SdkEntrypoint.len == CliEntrypoint.len

proc showInResumePicker*(transcript: string): bool =
  ## Claude Code's `--resume` picker lists a session only when its first
  ## record names an interactive entrypoint, so chats driven through
  ## `claude -p` stay hidden. Retag that record in place, padded with JSON
  ## whitespace to keep its length, so a client appending to the transcript
  ## is never disturbed. Returns whether the transcript changed.
  try:
    let file = open(transcript, fmReadWriteExisting)
    defer:
      file.close()
    var line: string
    for _ in 0 ..< EntrypointSearchLimit:
      let start = file.getFilePos()
      if not file.readLine(line):
        return
      if "\"entrypoint\"" notin line:
        continue
      if parseJson(line){"entrypoint"}.getStr() != "sdk-cli":
        return
      # Earlier matches can belong to nested objects, such as tool input.
      var at = line.find(SdkEntrypoint)
      while at >= 0:
        var tagged = line
        tagged[at ..< at + CliEntrypoint.len] = CliEntrypoint
        if parseJson(tagged){"entrypoint"}.getStr() == "cli":
          file.setFilePos(start + at)
          file.write(CliEntrypoint)
          return true
        at = line.find(SdkEntrypoint, at + 1)
      return
  except CatchableError:
    discard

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

const
  ClaudeTurnIdleLimit* = initDuration(minutes = 10)
    ## An open turn whose transcript has not changed for this long was most
    ## likely abandoned, for example when its client quit. Claude Code's Bash
    ## tool waits at most 10 minutes, and a turn otherwise writes records as
    ## it goes.
  TurnRecordWindow = 8

func claudeTurnIdle*(modified, now: Time): bool =
  ## Whether a transcript last written at `modified` has outlived an open
  ## turn. A zero time means the modification time is unknown.
  modified != Time() and now - modified > ClaudeTurnIdleLimit

func turnOpening(record: JsonNode): Option[bool] =
  ## Whether a record leaves a turn running, or none when it doesn't affect
  ## the turn: sidechains, compaction summaries, attachments and the like.
  if record{"isSidechain"}.getBool() or record{"isMeta"}.getBool() or
      record{"isCompactSummary"}.getBool():
    return
  case record{"type"}.getStr()
  of "user":
    let content = record{"message", "content"}
    for part in content.arrayItems():
      if part{"type"}.getStr() == "tool_result":
        return some(true)
    let text = (
      if content.isNil: ""
      elif content.kind == JString: content.getStr()
      else: (if content.len > 0: content[0]{"text"}.getStr() else: "")
    ).strip()
    if text.startsWith("[Request interrupted") or text.startsWith("<local-command-"):
      return some(false)
    if record.userPrompt().len > 0:
      return some(true)
  of "assistant":
    # Text-only replies end a turn; tool calls continue it. Claude Code keeps
    # going after a paused server tool.
    let stop = record{"message", "stop_reason"}
    return some(
      stop.isNil or stop.kind == JNull or stop.getStr() in ["tool_use", "pause_turn"]
    )
  of "system":
    if record{"subtype"}.getStr() == "turn_duration":
      return some(false)
  else:
    discard

proc applyToolResult(edit: var AgentEdit, input, output: JsonNode, root: string) =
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

type ClaudeReader = object
  session: AgentSession
  pending: Table[string, (int, int, JsonNode)]
  tools: Table[string, (int, int)]
  firstPrompt: string
  usage: tuple[message: string, tokens: int] ## Records repeat a message's usage.
  turnOpen: bool

proc consume(reader: var ClaudeReader, line: string) =
  if line.len == 0 or line[0] != '{':
    return
  let record =
    try:
      parseJson(line)
    except CatchableError:
      return
  if record.kind != JObject:
    return
  let turn = record.turnOpening()
  if turn.isSome:
    reader.turnOpen = turn.get()
  template session(): untyped =
    reader.session

  if session.id.len == 0:
    session.id = record{"sessionId"}.getStr()
  if session.cwd.len == 0:
    session.cwd = record{"cwd"}.getStr()
  let branch = record{"gitBranch"}.getStr()
  if branch.len > 0:
    session.gitBranch = branch
  case record{"type"}.getStr()
  of "ai-title":
    session.title = record{"aiTitle"}.getStr()
  of "summary":
    if session.title.len == 0:
      session.title = record{"summary"}.getStr()
  of "user":
    let text = record.userPrompt()
    if text.len > 0:
      if reader.firstPrompt.len == 0:
        reader.firstPrompt = text.firstLine()
      session.prompts.add AgentPrompt(
        id: record{"uuid"}.getStr(),
        turnId: record{"uuid"}.getStr(),
        text: text,
        timestamp: record{"timestamp"}.getStr(),
      )
      return
    let content = record{"message", "content"}
    if content.isNil or content.kind != JArray:
      return
    for part in content:
      if part{"type"}.getStr() != "tool_result":
        continue
      let id = part{"tool_use_id"}.getStr()
      if id in reader.tools:
        let (promptIndex, itemIndex) = reader.tools[id]
        reader.tools.del(id)
        session.prompts.finishCommand(promptIndex, itemIndex, part.claudeResult())
        continue
      if id notin reader.pending:
        continue
      let (promptIndex, editIndex, input) = reader.pending[id]
      reader.pending.del(id)
      var edit = session.prompts[promptIndex].edits[editIndex]

      if part{"is_error"}.getBool():
        edit.status = cesFailed
      else:
        edit.status = cesApplied
        let output = record{"toolUseResult"}
        edit.applyToolResult(
          input,
          if output.isNil or output.kind != JObject: nil else: output,
          session.cwd,
        )
      session.prompts.replaceEdit(promptIndex, editIndex, edit)
  of "assistant":
    if record{"isSidechain"}.getBool() or record{"isMeta"}.getBool():
      return
    let model = record{"message", "model"}.getStr()
    if model.len > 0 and not model.startsWith("<"): # Skip `<synthetic>`.
      session.settings.model = model
      session.settings.effort = record{"effort"}.getStr()
    if session.prompts.len == 0:
      return
    let idx = session.prompts.high
    let
      message = record{"message", "id"}.getStr()
      tokens = record{"message", "usage", "output_tokens"}.getInt()
      counted = (
        if message.len > 0 and message == reader.usage.message: reader.usage.tokens
        else: 0
      )
    if tokens > counted:
      session.prompts.addOutputTokens(idx, tokens - counted)
      reader.usage = (message, tokens)
    let content = record{"message", "content"}
    if not content.isNil and content.kind == JString:
      session.prompts.addReply(idx, content.getStr())
    for part in content.arrayItems():
      if part{"type"}.getStr() == "text":
        session.prompts.addReply(idx, part{"text"}.getStr())
        continue
      let name = part{"name"}.getStr()
      if part{"type"}.getStr() != "tool_use" or name.len == 0:
        continue
      let input = part{"input"}
      if input.isNil or input.kind != JObject:
        continue
      let id = part{"id"}.getStr()
      if not name.isEditingTool():
        if id.len > 0:
          reader.tools[id] = (idx, session.prompts[idx].items.len)
          session.prompts.addCommand(idx, claudeCommand(id, name, input))
        continue
      session.prompts.addEdit(
        idx,
        AgentEdit(
          editId: id,
          tool: name,
          filePath: input{"file_path"}.getStr(),
          timestamp: record{"timestamp"}.getStr(),
        ),
      )
      if id.len > 0:
        reader.pending[id] = (idx, session.prompts[idx].edits.high, input)
  else:
    discard

proc initClaudeReader(path: string): ClaudeReader =
  result.session = AgentSession(path: path, id: path.splitFile().name)

proc finish(reader: sink ClaudeReader): AgentSession =
  if reader.session.title.len == 0:
    reader.session.title = reader.firstPrompt.truncated(80)
  if reader.turnOpen:
    let prompts {.cursor.} = reader.session.prompts
    reader.session.activeTurn = some(
      if prompts.len > 0:
        prompts[^1].turnId
      else:
        ""
    )
  result = reader.session

proc parseClaudeSession*(content: string, path = ""): AgentSession =
  ## Parse a transcript without retaining the source in the session.
  var reader = initClaudeReader(path)
  for line in content.splitLines():
    reader.consume(line)
  reader.finish()

proc readClaudeSession*(path: string): AgentSession =
  ## Keep visible content and tool details, discarding the raw JSON records.
  try:
    if not path.fileExists():
      raise newException(IOError, "Not a regular file: " & path)
    var reader = initClaudeReader(path)
    let file = open(path)
    defer:
      file.close()
    var line: string
    while file.readLine(line):
      reader.consume(line)
    result = reader.finish()
    result.modified = getLastModificationTime(path)
    if result.modified.claudeTurnIdle(getTime()):
      result.activeTurn = none(string)
  except CatchableError as error:
    result.path = path
    result.id = path.splitFile().name
    result.errorMessage = error.msg

proc scanClaudeSummary*(path: string): tuple[title: string, working: bool] =
  ## Find a session's title and whether its latest turn is still open,
  ## parsing only titles, the first prompt and the last few turn records.
  var
    firstPrompt: string
    recent: seq[string] # The last turn-related lines, oldest first.
  try:
    for line in lines(path):
      if "\"ai-title\"" in line:
        try:
          let title = parseJson(line){"aiTitle"}.getStr()
          if title.len > 0:
            result.title = title
        except CatchableError:
          discard
        continue
      if firstPrompt.len == 0 and "\"user\"" in line and "\"tool_result\"" notin line:
        try:
          firstPrompt = parseJson(line).userPrompt().firstLine()
        except CatchableError:
          discard
      if "\"type\":\"user\"" in line or "\"type\":\"assistant\"" in line or
          "\"turn_duration\"" in line:
        if recent.len == TurnRecordWindow:
          recent.delete(0)
        recent.add line
  except CatchableError:
    discard
  if result.title.len == 0:
    result.title = firstPrompt.truncated(80)
  for index in countdown(recent.high, 0):
    try:
      let turn = parseJson(recent[index]).turnOpening()
      if turn.isSome:
        result.working = turn.get()
        break
    except CatchableError:
      discard

proc claudeSessionTitle*(path: string): string =
  ## Find a session title without parsing every record.
  path.scanClaudeSummary().title

proc listClaudeSessions*(
    projectPath: string,
    configDirectory = claudeConfigDirectory(),
    limit = AgentSessionListLimit,
    readTitles = true,
): seq[AgentSessionSummary] =
  ## List a project's sessions, most recently modified first.
  let directory = claudeProjectDirectory(projectPath, configDirectory)
  if not dirExists(directory):
    return
  for kind, path in walkDir(directory):
    if kind notin {pcFile, pcLinkToFile} or not path.endsWith(".jsonl"):
      continue
    try:
      let info = getFileInfo(path, followSymlink = true)
      if info.kind != pcFile or info.isSpecial:
        continue
      result.add AgentSessionSummary(
        id: path.splitFile().name,
        path: path,
        modified: info.lastWriteTime,
        size: info.size,
      )
    except OSError:
      discard
  result.sort(
    proc(left, right: AgentSessionSummary): int =
      cmp(right.modified, left.modified)
  )
  if result.len > limit:
    result.setLen(limit)
  if readTitles:
    for summary in result.mitems:
      (summary.title, summary.working) = summary.path.scanClaudeSummary()

proc claudeTranscriptStamps*(
    projectPath, selectedPath: string, configDirectory = claudeConfigDirectory()
): seq[AgentFileStamp] =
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
