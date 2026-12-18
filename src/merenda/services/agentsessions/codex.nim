## Read user-visible Codex events. Raw model input also contains injected context.
import std/[algorithm, json, options, os, strutils, tables, times]
import ./[types, patches, commands]
import ../../foundation/urls

const CodexHomeEnvironment* = "CODEX_HOME"

type
  CodexReader* = object
    session: AgentSession
    prompts: Table[string, int]
    commands: Table[string, (int, int)]
    offset: int64
    stamp: AgentFileStamp

  CodexRollout = object
    id, cwd: string
    matches: bool
    stamp: AgentFileStamp
    title: string
    activeTurn: Option[string]
    offset: int64

  CodexIndex* = object
    root, project: string
    directories: seq[AgentFileStamp]
    files: Table[string, CodexRollout]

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

proc localDirectory(value: string): string =
  if value.len == 0 or '\0' in value:
    return
  var path = value
  if path.startsWith("file:"):
    let url = initUrl(path)
    if url.host() notin ["", "localhost"]:
      return
    path = url.localFilePath()
  elif path.startsWith("~/"):
    path = expandTilde(path)
  if not path.isAbsolute() or '\0' in path:
    return
  try:
    result = expandFilename(path)
  except OSError:
    result = normalizedPath(path)

proc metadata(line, project: string): CodexRollout =
  let data = line.payload("session_meta")
  if data.isNil or data{"source", "subagent"} != nil or
      data{"thread_source"}.getStr() == "subagent":
    return
  result.id = data{"id"}.getStr()
  result.cwd = localDirectory(data{"cwd"}.getStr())
  result.matches = project.len > 0 and result.cwd == project
  for root in data{"runtime_workspace_roots"}.arrayItems():
    if project.len > 0 and localDirectory(root.getStr()) == project:
      result.matches = true

proc worksIn(line, project, origin: string): bool =
  if "CommandExecution" notin line and "command_execution" notin line and
      "exec_command_" notin line:
    return
  let
    data = line.payload("event_msg")
    item = (
      if data{"type"}.getStr() in ["item_started", "item_completed"]: data{"item"}
      else: data
    )
  if item{"type"}.getStr() notin [
    "CommandExecution", "command_execution", "exec_command_begin", "exec_command_end"
  ]:
    return
  let cwd = localDirectory(item{"cwd"}.getStr())
  if cwd == project:
    return true
  let dest = item.leadingDirectoryChange()
  if dest.len == 0:
    return
  if dest.isAbsolute() or dest.startsWith("~/"):
    return localDirectory(dest) == project
  let base = (if cwd.len > 0: cwd else: origin)
  base.len > 0 and localDirectory(base / dest) == project

proc recentWork(stamp: AgentFileStamp, project, origin: string): bool =
  # The session header never changes when a shell enters another checkout.
  # Bound discovery even for multi-megabyte rollouts and ignore partial records.
  const TailBytes = 64 * 1024
  if project.len == 0 or stamp.size <= 0 or not stamp.path.fileExists():
    return
  try:
    let file = open(stamp.path)
    defer:
      file.close()
    var line: string
    if stamp.size > TailBytes:
      file.setFilePos(stamp.size - TailBytes - 1)
      discard file.readLine(line)
    while file.getFilePos() < stamp.size and file.readLine(line):
      if line.worksIn(project, origin):
        return true
  except CatchableError:
    discard

proc scan(
    index: var CodexIndex,
    dir: string,
    depth: int,
    previous: var Table[string, CodexRollout],
) =
  index.directories.add fileStamp(dir)
  for kind, path in walkDir(dir):
    if kind == pcDir and depth < 3:
      index.scan(path, depth + 1, previous)
    elif kind == pcFile and path.endsWith(".jsonl") and path.fileExists():
      if path in previous:
        index.files[path] = previous[path]
        continue
      let stamp = fileStamp(path)
      try:
        let file = open(path)
        defer:
          file.close()
        var line: string
        if not file.readLine(line):
          index.directories.add stamp
          continue
        let header = line.metadata(index.project)
        if header.id.len > 0:
          index.files[path] = header
        elif not line.strip().endsWith("}"):
          # Retry a newly created file once the header has been written.
          index.directories.add stamp
      except CatchableError:
        discard

proc codexStamps*(index: var CodexIndex, home, project: string): seq[AgentFileStamp] =
  ## Watch date directories for arrivals and existing files for cross-project work.
  let root = home / "sessions"
  let resolved = localDirectory(project)
  if index.root != root or index.project != resolved:
    index = CodexIndex(root: root, project: resolved)
  var changed = index.directories.len == 0
  for stamp in index.directories:
    if fileStamp(stamp.path) != stamp:
      changed = true
      break
  if changed:
    index.directories.setLen(0)
    var previous = move index.files
    index.scan(root, 0, previous)
  for path, rollout in index.files.mpairs:
    let stamp = fileStamp(path)
    if not rollout.matches and stamp != rollout.stamp:
      rollout.matches = stamp.recentWork(index.project, rollout.cwd)
    if stamp != rollout.stamp and stamp.size <= rollout.stamp.size:
      rollout.offset = 0
      rollout.activeTurn = none(string)
      rollout.title.setLen(0)
    rollout.stamp = stamp
    if rollout.matches:
      result.add stamp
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

iterator records(file: File, offset: var int64): string =
  ## Retry an incomplete final record on the next append.
  file.setFilePos(offset)
  var line: string
  while file.readLine(line):
    let next = file.getFilePos()
    if next - offset == line.len:
      try:
        discard parseJson(line)
      except CatchableError:
        break
    yield line
    offset = next

func applyTurn(active: var Option[string], event, turn: string): bool =
  ## A late completion for an older turn must not stop the current one.
  case event
  of "task_started":
    active = some(turn)
    return true
  of "task_complete", "turn_aborted":
    if turn.len == 0 or active.get("").len == 0 or active.get() == turn:
      active = none(string)
      return true
  else:
    discard

proc scanTurns(rollout: var CodexRollout, file: File): bool =
  ## A start makes any earlier activity irrelevant.
  for line in file.records(rollout.offset):
    if "task_started" notin line and "task_complete" notin line and
        "turn_aborted" notin line:
      continue
    let data = line.payload("event_msg")
    let event = data{"type"}.getStr()
    if rollout.activeTurn.applyTurn(event, data{"turn_id"}.getStr()) and
        event == "task_started":
      result = true

proc updateSummary(rollout: var CodexRollout) =
  # Keep a lightweight cursor for each listed chat. Only the selected chat
  # retains messages and tool output.
  if rollout.offset >= rollout.stamp.size:
    return
  try:
    let file = open(rollout.stamp.path)
    defer:
      file.close()
    if rollout.title.len == 0:
      var offset = rollout.offset
      for line in file.records(offset):
        if "UserMessage" notin line and "user_message" notin line:
          continue
        let data = line.payload("event_msg")
        if data{"item", "type"}.getStr() == "UserMessage":
          rollout.title = data{"item"}.userText().firstLine().truncated(80)
        elif data{"type"}.getStr() == "user_message":
          rollout.title = data{"message"}.getStr().firstLine().truncated(80)
        if rollout.title.len > 0:
          break
    # On first open, look near EOF first. Widen the search for long turns
    # whose latest start precedes a large tool result.
    if rollout.offset == 0:
      var window = 64 * 1024'i64
      while window < rollout.stamp.size:
        file.setFilePos(rollout.stamp.size - window - 1)
        var partial: string
        discard file.readLine(partial)
        rollout.offset = file.getFilePos()
        if rollout.scanTurns(file):
          return
        rollout.offset = 0
        window *= 2
    discard rollout.scanTurns(file)
  except CatchableError:
    discard

proc listCodexSessions*(
    index: var CodexIndex, limit = AgentSessionListLimit
): seq[AgentSessionSummary] =
  for path, rollout in index.files:
    if not rollout.matches or not path.fileExists():
      continue
    let stamp = rollout.stamp
    result.add AgentSessionSummary(
      provider: apCodex,
      path: path,
      id: rollout.id,
      modified: stamp.modified,
      size: stamp.size,
    )
  result.sort(
    proc(a, b: AgentSessionSummary): int =
      cmp(b.modified, a.modified)
  )
  if result.len > limit:
    result.setLen(limit)
  for summary in result.mitems:
    index.files.withValue(summary.path, rollout):
      rollout[].updateSummary()
      summary.title = rollout.title
      summary.working = rollout.activeTurn.isSome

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
      "task_complete" notin line and "turn_aborted" notin line and "turn_diff" notin line and
      "turn_context" notin line:
    return
  let record = parseJson(line)
  let data = record{"payload"}
  template session(): untyped =
    reader.session

  if record{"type"}.getStr() == "turn_context":
    let model = data{"model"}.getStr()
    if model.len > 0:
      session.settings.model = model
      session.settings.effort = data{"effort"}.getStr()
    return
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
  if session.activeTurn.applyTurn(event, turn):
    session.turnAborted = event == "turn_aborted"
    return
  let turnId = (if turn.len > 0: turn else: session.activeTurn.get(""))
  if event == "turn_diff" and turnId.len > 0:
    let patch = data{"unified_diff"}.getStr(data{"diff"}.getStr())
    session.turnDiffs[turnId] = turnDiff(session.cwd, patch)
    return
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
      id: "p" & $session.prompts.len, turnId: turnId, text: text, timestamp: timestamp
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
    for line in file.records(reader.offset):
      try:
        reader.consume(line)
      except CatchableError:
        discard
    reader.stamp = stamp
    result = reader.session
  except CatchableError as error:
    result = AgentSession(provider: apCodex, path: path, errorMessage: error.msg)
