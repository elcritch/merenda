## Run one non-interactive turn at a time. The shared agent worker owns the
## process and services its pipes in bounded passes between other requests.
import std/[json, os, osproc, streams, strtabs, strutils, tables]
when defined(posix):
  import std/posix
import ../backgroundprocesses
import ./[types, claudecode, codex, commands]

type
  ChatRequest* = object
    provider*: AgentProvider
    project*, directory*, program*, sessionId*, prompt*: string

  LiveCommand = object
    # Preserve text and command order when several events share a pipe read.
    position, offset: int
    precedingText: string
    command: ChatCommand

  ChatUpdate* = object
    sessionId*, activity*, error*: string
    replyOffset*: int ## Keep this many UTF-8 bytes of the previous live reply.
    replyDelta*: string ## Replace the rest with this text, if nonempty.
    commands: seq[LiveCommand]
    done*, stopped*: bool

  ChatChild = object
    process: Process

  LiveTurn* = object
    child: ChatChild
    provider: AgentProvider
    input, line, diagnostic, lastError: string
    pending: string ## Reply text accumulated during one pass through the pipes.
    committed: int ## Byte length of completed paragraphs, excluding Claude deltas.
    written: int
    update: ChatUpdate
    completed, started, sharedServer, hasReply: bool
    commands: seq[LiveCommand]
    running: Table[string, int]
    nextItem: int
    resume: ChatRequest

proc `=destroy`(child: ChatChild) {.raises: [].} =
  # Also reap if a remote actor is released with a turn in flight.
  if not child.process.isNil:
    var process = child.process
    try:
      releaseProcess(process)
    except Exception:
      discard
    `=destroy`(child.process)

proc `=wasMoved`(child: var ChatChild) =
  wasMoved(child.process)

proc `=copy`(dest: var ChatChild, source: ChatChild) {.error.}
proc `=dup`(source: ChatChild): ChatChild {.error.}

proc arguments(request: ChatRequest, sharedServer: bool): seq[string] =
  if request.sessionId.startsWith("-") or '\0' in request.sessionId:
    raise newException(ValueError, "Invalid chat ID")
  case request.provider
  of apCodex:
    result = @["exec"]
    if request.sessionId.len > 0:
      result.add "resume"
      if sharedServer:
        result.add ["--remote", "unix://"]
    result.add "--json"
    if request.sessionId.len > 0:
      result.add request.sessionId
    result.add "-"
  of apClaude:
    result = @[
      "-p", "--verbose", "--output-format", "stream-json", "--include-partial-messages"
    ]
    if request.sessionId.len > 0:
      result.add ["--resume", request.sessionId]

proc start(turn: var LiveTurn, request: ChatRequest, sharedServer = false) =
  turn = LiveTurn(provider: request.provider, input: request.prompt)
  turn.sharedServer = sharedServer
  if request.provider == apCodex and request.sessionId.len > 0 and not sharedServer:
    turn.resume = request
  turn.update = ChatUpdate(sessionId: request.sessionId, activity: "Working")
  let name = (if request.provider == apCodex: "codex" else: "claude")
  var program = request.program
  var extraPath: string
  if program.len == 0:
    program = findExe(name, followSymlinks = false)
    when defined(posix):
      if program.len == 0:
        for directory in [
          getHomeDir() / ".local/bin", "/opt/homebrew/bin", "/usr/local/bin"
        ]:
          if fileExists(directory / name):
            program = directory / name
            extraPath = directory
            break
  if program.len == 0:
    raise newException(IOError, "Could not find " & name & " on PATH")
  let defaultDirectory =
    (if request.provider == apCodex: codexHome()
    else: claudeConfigDirectory())
  var environment: StringTableRef
  if extraPath.len > 0 or
      (request.directory.len > 0 and request.directory != defaultDirectory):
    environment = newStringTable(modeCaseSensitive)
    for key, value in envPairs():
      environment[key] = value
    if extraPath.len > 0:
      # GUI launches may also need the adjacent Node executable.
      environment["PATH"] = extraPath & PathSep & getEnv("PATH")
    if request.directory.len > 0 and request.directory != defaultDirectory:
      let key = (
        if request.provider == apCodex: CodexHomeEnvironment
        else: ClaudeConfigDirectoryEnvironment
      )
      environment[key] = request.directory
  turn.child.process = startBackgroundProcess(
    program, request.arguments(sharedServer), request.project, environment
  )
  when defined(posix):
    let handle = turn.child.process.inputHandle()
    let flags = fcntl(handle, F_GETFL)
    if flags < 0 or fcntl(handle, F_SETFL, flags or O_NONBLOCK) < 0:
      raiseOSError(osLastError())

proc writePrompt(turn: var LiveTurn) =
  if turn.input.len == 0:
    return
  let child = turn.child.process
  when defined(posix):
    let count = posix.write(
      child.inputHandle(), addr turn.input[turn.written], turn.input.len - turn.written
    )
    if count < 0:
      if errno in [EINTR, EAGAIN]:
        return
      raiseOSError(osLastError())
    turn.written += count
    if turn.written < turn.input.len:
      return
  else:
    child.inputStream().write(turn.input)
  child.inputStream().close()
  turn.input = ""

func replyLen(turn: LiveTurn): int =
  turn.update.replyOffset + turn.pending.len

proc addReply(turn: var LiveTurn, text: string, partial = false) =
  if text.len == 0:
    return
  if not partial and turn.replyLen > turn.committed:
    # A complete Claude block supersedes its deltas. Some may already be
    # displayed and some may still be pending in this pass.
    turn.update.replyOffset = min(turn.update.replyOffset, turn.committed)
    turn.pending.setLen(turn.committed - turn.update.replyOffset)
  if turn.committed > 0 and turn.replyLen == turn.committed:
    turn.pending.add "\n\n"
  turn.pending.add text
  if not partial:
    turn.committed = turn.replyLen
  turn.hasReply = true
  turn.update.activity = "Responding"

proc addCommand(turn: var LiveTurn, command: sink ChatCommand) =
  if command.id in turn.running:
    let position = turn.running[command.id]
    if command.status != "Running":
      turn.running.del(command.id)
    turn.commands.add LiveCommand(position: position, command: command)
    return
  if command.summary.len == 0:
    return # Unmatched Claude result.
  if turn.replyLen > 0:
    inc turn.nextItem
  if command.id.len > 0 and command.status == "Running":
    turn.running[command.id] = turn.nextItem
  inc turn.nextItem
  turn.commands.add LiveCommand(
    position: -1,
    offset: turn.update.replyOffset,
    precedingText: move turn.pending,
    command: command,
  )
  turn.committed = 0
  turn.update.replyOffset = 0

func hasChanges*(update: ChatUpdate): bool =
  update.commands.len > 0 or update.replyDelta.len > 0

proc applyChatUpdate*(history: var AgentHistory, update: ChatUpdate) =
  ## Apply one worker batch to the provisional turn. A result can arrive
  ## after another tool or reply, so match by ID rather than by proximity.
  for change in update.commands:
    if change.precedingText.len > 0:
      history.updateLiveReply(change.offset, change.precedingText)
    if change.position >= 0:
      history.finishCommand(history.high, change.position, change.command)
    else:
      history.addCommand(history.high, change.command)
  if update.replyDelta.len > 0:
    history.updateLiveReply(update.replyOffset, update.replyDelta)

proc codexEvent(turn: var LiveTurn, event: JsonNode) =
  case event{"type"}.getStr()
  of "thread.started", "turn.started":
    turn.started = true
    turn.resume = ChatRequest()
    turn.update.sessionId = event{"thread_id"}.getStr(turn.update.sessionId)
  of "item.started", "item.updated", "item.completed":
    let
      item = event{"item"}
      kind = item{"type"}.getStr()
      finished = event{"type"}.getStr() == "item.completed"
    turn.update.activity = "Working"
    case kind
    of "command_execution", "mcp_tool_call":
      var command = item.codexCommand()
      if not finished:
        command.status = "Running"
        turn.update.activity = "Running command"
      if command.id.len > 0 or command.input.len > 0:
        turn.addCommand(command)
    of "file_change":
      if not finished:
        turn.update.activity = "Editing files"
    of "agent_message":
      if finished:
        turn.addReply(item{"text"}.getStr())
    of "error":
      if finished and item{"severity"}.getStr() != "warning":
        turn.lastError = item{"message"}.getStr()
    else:
      discard
  of "turn.completed":
    turn.completed = true
  of "error":
    # Reconnect notices can be followed by a successful turn.
    turn.lastError = event{"message"}.getStr()
  of "turn.failed":
    turn.update.error = event{"error", "message"}.getStr("Codex failed to reply")
  else:
    discard

proc claudeEvent(turn: var LiveTurn, event: JsonNode) =
  turn.update.sessionId = event{"session_id"}.getStr(turn.update.sessionId)
  case event{"type"}.getStr()
  of "stream_event":
    let delta = event{"event", "delta"}
    if delta{"type"}.getStr() == "text_delta":
      turn.addReply(delta{"text"}.getStr(), partial = true)
  of "assistant":
    for item in event{"message", "content"}.arrayItems():
      case item{"type"}.getStr()
      of "text":
        turn.addReply(item{"text"}.getStr())
      of "tool_use":
        let name = item{"name"}.getStr("tool")
        turn.update.activity = "Using " & name.truncated(32)
        if item{"input"} != nil:
          turn.addCommand(claudeCommand(item{"id"}.getStr(), name, item{"input"}))
      else:
        discard
  of "user":
    for part in event{"message", "content"}.arrayItems():
      if part{"type"}.getStr() == "tool_result":
        turn.addCommand(part.claudeResult())
        turn.update.activity = "Working"
  of "result":
    turn.completed = true
    if event{"is_error"}.getBool() or event{"subtype"}.getStr("success") != "success":
      turn.update.error = event{"result"}.getStr("Claude Code failed to reply")
    elif not turn.hasReply:
      turn.addReply(event{"result"}.getStr())
  else:
    discard

proc consumeLine(turn: var LiveTurn) =
  try:
    let event = parseJson(turn.line)
    case turn.provider
    of apClaude:
      turn.claudeEvent(event)
    of apCodex:
      turn.codexEvent(event)
  except ValueError:
    if turn.line.strip().len > 0:
      turn.diagnostic = turn.line.truncated(1024)
  turn.line.setLen(0)

proc drain(turn: var LiveTurn): bool =
  let child = turn.child.process
  var buffer: array[16_384, char]
  for _ in 0 ..< 16:
    var received = false
    when defined(posix):
      let n = readAvailable(child.errorHandle(), buffer)
      if n > 0:
        received = true
        for i in 0 ..< n:
          turn.diagnostic.add buffer[i]
        if turn.diagnostic.len > 2048:
          turn.diagnostic = turn.diagnostic[^2048 .. ^1]
    let count = readAvailable(child.outputHandle(), buffer)
    if count == 0 and not received:
      return true
    for i in 0 ..< count:
      if buffer[i] == '\n':
        turn.consumeLine()
      else:
        if turn.line.len >= 16 * 1024 * 1024:
          raise newException(IOError, "Chat event exceeds 16 MiB")
        turn.line.add buffer[i]

proc advance*(turn: var LiveTurn, request: ChatRequest, stop: bool): ChatUpdate =
  ## A nonempty prompt starts a turn. Subsequent requests just pump the pipes.
  try:
    if stop:
      turn.update.stopped = true
      turn.update.done = true
    else:
      if request.prompt.len > 0:
        turn.start(request)
      if turn.child.process.isNil:
        raise newException(IOError, "No active chat")
      turn.writePrompt()
      let exited = not turn.child.process.running()
      if turn.drain() and exited:
        if turn.line.len > 0:
          turn.consumeLine()
        let code = turn.child.process.waitForExit()
        # A Codex TUI or IDE can hold the only writer on the local server.
        # Retry only an explicit pre-start refusal, never an ambiguous exit
        # after the server might already have accepted the prompt.
        when defined(posix):
          if code != 0 and turn.resume.sessionId.len > 0 and not turn.started and
              not turn.completed and not turn.hasReply and turn.nextItem == 0 and
              "thread/resume" in turn.diagnostic and
              "already has an active writer" in turn.diagnostic:
            let resume = move turn.resume
            releaseProcess(turn.child.process)
            turn.start(resume, sharedServer = true)
            turn.update.activity = "Connecting to local Codex server…"
            return turn.update
        if (code != 0 or not turn.completed) and turn.update.error.len == 0:
          turn.update.error = turn.lastError
          if turn.update.error.len == 0:
            turn.update.error = turn.diagnostic.strip()
          if turn.update.error.len == 0:
            turn.update.error =
              $turn.provider & " ended before completing the turn (exit " & $code & ")"
        if turn.sharedServer and not turn.started and turn.update.error.len > 0:
          if "already has an active turn" in turn.update.error:
            turn.update.error =
              "Codex is still working in this chat. Wait for the current turn to finish, then send again."
          else:
            turn.update.error =
              "This chat is open in another Codex client. " &
              "Kosmo couldn't resume it through the local server. Close the chat " &
              "in the other client and try again.\n" & turn.update.error
        turn.update.done = true
  except CatchableError as err:
    turn.update.error = err.msg
    turn.update.done = true
  result = turn.update
  result.commands = move turn.commands
  result.replyDelta = move turn.pending
  turn.update.replyOffset += result.replyDelta.len
  if result.done:
    result.error = result.error.strip().truncated(1024)
    turn = LiveTurn()
