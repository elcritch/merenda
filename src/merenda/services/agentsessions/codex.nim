## Read user-visible Codex events. Raw model input also contains injected context.
import std/[algorithm, json, options, os, strutils, tables, times]
import ./[types, patches, commands]

const CodexHomeEnvironment* = "CODEX_HOME"

type
  CodexReader* = object
    session: AgentSession
    prompts: Table[string, int]
    commands: Table[string, (int, int)]
    offset: int64
    stamp: AgentFileStamp

  CodexIndex* = object
    root, project: string
    directories: seq[AgentFileStamp]
    matching: Table[string, string]
    headers: Table[string, tuple[id, cwd: string]]
    titles: Table[string, string]

proc codexHome*(): string =
  result = getEnv(CodexHomeEnvironment)
  if result.len == 0:
    result = getHomeDir() / ".codex"

proc payload(line: string, kind: string): JsonNode =
  if kind notin line:
    return
  try:
    let record = parseJson(line)
    if record{"type"}.getStr() == kind:
      result = record{"payload"}
  except CatchableError:
    discard

proc metadata(line: string): tuple[id, cwd: string] =
  let data = line.payload("session_meta")
  if data.isNil or data{"source", "subagent"} != nil or
      data{"thread_source"}.getStr() == "subagent":
    return
  result = (data{"id"}.getStr(), data{"cwd"}.getStr())

proc scan(index: var CodexIndex, dir: string, depth: int) =
  index.directories.add fileStamp(dir)
  for kind, path in walkDir(dir):
    if kind == pcDir and depth < 3:
      index.scan(path, depth + 1)
    elif kind == pcFile and path.endsWith(".jsonl") and path.fileExists():
      if path notin index.headers:
        let stamp = fileStamp(path)
        try:
          let file = open(path)
          defer:
            file.close()
          var line: string
          if not file.readLine(line):
            index.directories.add stamp
            continue
          let header = line.metadata()
          if header.id.len == 0:
            # Retry a newly created file once the header has been written.
            if not line.strip().endsWith("}"):
              index.directories.add stamp
            continue
          index.headers[path] = header
        except CatchableError:
          continue
      let header = index.headers[path]
      if header.cwd.len > 0 and normalizedPath(header.cwd) == index.project:
        index.matching[path] = header.id

proc codexStamps*(index: var CodexIndex, home, project: string): seq[AgentFileStamp] =
  ## Watch date directories for arrivals and every matching file for resumes.
  let root = home / "sessions"
  if index.root != root or index.project != project:
    index = CodexIndex(root: root, project: project)
  var changed = index.directories.len == 0
  for stamp in index.directories:
    if fileStamp(stamp.path) != stamp:
      changed = true
      break
  if changed:
    index.directories.setLen(0)
    index.matching.clear()
    index.scan(root, 0)
  for path in index.matching.keys:
    result.add fileStamp(path)
  result.sort(
    proc(a, b: AgentFileStamp): int =
      cmp(a.path, b.path)
  )

proc userText(item: JsonNode): string =
  for part in item{"content"}.arrayItems():
    if part{"type"}.getStr() == "text":
      let text = part{"text"}.getStr().strip()
      if text.len > 0:
        if result.len > 0:
          result.add "\n\n"
        result.add text
  if result.len == 0:
    result = "[Attachment]"

proc title(path: string): string =
  try:
    if not path.fileExists():
      return
    for line in lines(path):
      if "UserMessage" in line or "user_message" in line:
        let data = line.payload("event_msg")
        if data{"item", "type"}.getStr() == "UserMessage":
          return data{"item"}.userText().firstLine().truncated(80)
        if data{"type"}.getStr() == "user_message":
          return data{"message"}.getStr().firstLine().truncated(80)
  except CatchableError:
    discard

proc listCodexSessions*(
    index: var CodexIndex, limit = AgentSessionListLimit
): seq[AgentSessionSummary] =
  for path, id in index.matching:
    if not path.fileExists():
      continue
    let stamp = fileStamp(path)
    result.add AgentSessionSummary(
      provider: apCodex, path: path, id: id, modified: stamp.modified, size: stamp.size
    )
  result.sort(
    proc(a, b: AgentSessionSummary): int =
      cmp(b.modified, a.modified)
  )
  if result.len > limit:
    result.setLen(limit)
  for summary in result.mitems:
    if summary.path notin index.titles:
      let text = title(summary.path)
      if text.len > 0:
        index.titles[summary.path] = text
    summary.title = index.titles.getOrDefault(summary.path)

proc changeEdit(
    change: JsonNode, path, root, id, timestamp, status: string
): AgentEdit =
  let
    kind = change{"type"}.getStr()
    file = normalizedPath(absolutePath(path, root))
    dest = change{"move_path"}.getStr()
  result = AgentEdit(
    editId: id,
    filePath: file,
    timestamp: timestamp,
    tool: "apply_patch",
    created: kind == "add",
    deleted: kind == "delete",
  )
  if dest.len > 0:
    result.previousPath = file
    result.filePath = normalizedPath(absolutePath(dest, root))
    result.tool = "Moved"
  case status
  of "completed", "success":
    result.status = cesApplied
  of "failed", "declined", "rejected", "cancelled":
    result.status = cesFailed
  else:
    discard
  if result.status != cesApplied:
    return
  let oldPath = relativeDiffPath(file, root)
  let newPath = relativeDiffPath(result.filePath, root)
  if result.created or result.deleted:
    let content = change{"content"}
    if content.isNil or content.kind != JString:
      return
    let lines = content.getStr().contentLines()
    if result.created:
      result.addHeader(newPath, true)
      result.patch.add "@@ -0,0 +1," & $lines.len & " @@\n"
      for line in lines:
        result.addPatchLine("+" & line)
    else:
      result.tool = "Deleted"
      result.patch =
        "diff --git a/" & oldPath & " b/" & oldPath &
        "\ndeleted file mode 100644\n--- a/" & oldPath & "\n+++ /dev/null\n@@ -1," &
        $lines.len & " +0,0 @@\n"
      for line in lines:
        result.addPatchLine("-" & line)
  elif kind == "update":
    let diff = change{"unified_diff"}.getStr()
    if dest.len > 0:
      result.patch =
        "diff --git a/" & oldPath & " b/" & newPath & "\nrename from " & oldPath &
        "\nrename to " & newPath & "\n"
    if not diff.startsWith("@@ "):
      return
    if dest.len == 0:
      result.addHeader(newPath, false)
    else:
      result.patch.add "--- a/" & oldPath & "\n+++ b/" & newPath & "\n"
    for line in diff.contentLines():
      result.addPatchLine(line)

proc consume(reader: var CodexReader, line: string) =
  if "session_meta" notin line and "UserMessage" notin line and "FileChange" notin line and
      "user_message" notin line and "patch_apply_end" notin line and
      "AgentMessage" notin line and "agent_message" notin line and
      "CommandExecution" notin line and "command_execution" notin line and
      "exec_command_" notin line and "mcp_tool_call" notin line and
      "McpToolCall" notin line and "task_started" notin line and
      "task_complete" notin line and "turn_aborted" notin line:
    return
  let record = parseJson(line)
  let data = record{"payload"}
  template session(): untyped =
    reader.session

  if record{"type"}.getStr() == "session_meta":
    if session.id.len == 0:
      session.id = data{"id"}.getStr()
      session.cwd = data{"cwd"}.getStr()
      session.gitBranch = data{"git", "branch"}.getStr()
    return
  if record{"type"}.getStr() != "event_msg":
    return
  let
    event = data{"type"}.getStr()
    turn = data{"turn_id"}.getStr()
    timestamp = record{"timestamp"}.getStr()
    item = (if event in ["item_started", "item_completed"]: data{"item"}
    else: data)
    kind = item{"type"}.getStr()
  if event == "item_started" and
      kind notin
      ["CommandExecution", "McpToolCall", "command_execution", "mcp_tool_call"]:
    return
  # Task boundaries are independent of messages. A start can precede the
  # first prompt, and a turn can contain several user messages.
  case event
  of "task_started":
    session.turnAborted = false
    session.activeTurn = some(turn)
    return
  of "task_complete", "turn_aborted":
    let active = session.activeTurn.get("")
    if turn.len == 0 or active.len == 0 or active == turn:
      session.turnAborted = event == "turn_aborted"
      session.activeTurn = none(string)
    return
  else:
    discard
  if kind in ["UserMessage", "user_message"]:
    let text =
      (if kind == "UserMessage": item.userText()
      else: item{"message"}.getStr().strip())
    if text.len == 0:
      return
    if session.prompts.len == 0:
      session.title = text.firstLine().truncated(80)
    reader.prompts[turn] = session.prompts.len
    if turn.len == 0 and session.activeTurn.isSome:
      reader.prompts[session.activeTurn.get()] = session.prompts.len
    session.prompts.add AgentPrompt(
      id: "p" & $session.prompts.len, text: text, timestamp: timestamp
    )
    return
  let idx =
    reader.prompts.getOrDefault(turn, (if turn.len == 0: session.prompts.high else: -1))
  if idx < 0:
    return

  case kind
  of "AgentMessage":
    var markdown: string
    for part in item{"content"}.arrayItems():
      if part{"type"}.getStr() in ["Text", "text", "output_text"]:
        markdown.add part{"text"}.getStr()
    session.prompts.addReply(idx, markdown)
  of "agent_message":
    session.prompts.addReply(idx, item{"message"}.getStr())
  of "CommandExecution", "McpToolCall", "command_execution", "mcp_tool_call",
      "exec_command_begin", "exec_command_end":
    var command = item.codexCommand()
    if event == "item_started":
      command.status = "Running"
    if command.id.len > 0 and command.id in reader.commands:
      let (owner, position) = reader.commands[command.id]
      session.prompts.finishCommand(owner, position, command)
      if command.status != "Running":
        reader.commands.del(command.id)
    else:
      if command.status == "Running" and command.id.len > 0:
        reader.commands[command.id] = (idx, session.prompts[idx].items.len)
      session.prompts.addCommand(idx, command)
  of "FileChange", "patch_apply_end":
    if not session.cwd.isAbsolute():
      return
    let changes = item{"changes"}
    if changes.isNil or changes.kind != JObject:
      return
    var status = item{"status"}.getStr()
    if status.len == 0 and item{"success"} != nil:
      status = (if item{"success"}.getBool(): "completed" else: "failed")
    for path, change in changes:
      if path.len == 0:
        continue
      let id = $idx & "-" & $session.prompts[idx].edits.len
      session.prompts.addEdit(
        idx, change.changeEdit(path, session.cwd, id, timestamp, status)
      )
  else:
    discard

proc readCodexSession*(reader: var CodexReader, path: string): AgentSession =
  ## Retain only complete records across appends. Retry a partial last line.
  try:
    if not path.fileExists():
      raise newException(IOError, "Not a regular file: " & path)
    let stamp = fileStamp(path)
    if reader.session.path != path or
        (stamp != reader.stamp and stamp.size <= reader.stamp.size):
      reader = CodexReader(session: AgentSession(provider: apCodex, path: path))
    let file = open(path)
    defer:
      file.close()
    file.setFilePos(reader.offset)
    var line: string
    while file.readLine(line):
      let next = file.getFilePos()
      if next - reader.offset == line.len:
        # Without a newline even the record type can still be incomplete.
        try:
          discard parseJson(line)
        except CatchableError:
          break
      try:
        reader.consume(line)
      except CatchableError:
        discard
      reader.offset = next
    reader.stamp = stamp
    result = reader.session
  except CatchableError as error:
    result = AgentSession(provider: apCodex, path: path, errorMessage: error.msg)
