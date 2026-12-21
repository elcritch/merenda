## Drive one bidirectional chat. Its chat worker owns the process and services
## its pipes in bounded passes, so several chats can run side by side.
import std/[json, monotimes, os, osproc, sets, strutils, sysrand, tables, times]
when defined(posix):
  import std/posix
else:
  import std/streams
import ../../packageversion
import ../backgroundprocesses
import ./[types, claudecode, clients, codexproxy, commands, ratelimits]

const AcpSupported = defined(linux) or defined(macosx) or defined(windows)

when AcpSupported:
  import std/[options, sequtils]
  import acport
  import ./[acpchat, patches]

type
  ChatAction* = enum
    chatPoll
    chatStart
    chatSteer
    chatStop
    chatClose
    chatApprove ## Answer the pending request `approval` with `decision`.

  ChatRequest* = object
    action*: ChatAction
    settings*: TurnSettings
    external*: bool
    turnId*: string
    provider*: AgentProvider
    project*, directory*, program*, sessionId*, prompt*: string
    approval*: string
    decision*: AgentApprovalDecision

  LiveChange = object
    # Preserve text and command order when several events share a pipe read.
    position, offset, priorPrompts: int
    prompt: string
    precedingText: string
    command: ChatCommand

  ChatUpdate* = object
    sessionId*, activity*, error*: string
    turnId*: string
    settings*: TurnSettings ## The model and effort the client reports using.
    outputTokens*: int ## Tokens the client generated in this turn so far.
    approvals*: seq[AgentApproval] ## Requests waiting for an answer, in order.
    approvalsChanged*: bool
    diff*: TurnDiff
    diffChanged*, toolFinished*: bool
    replyOffset*: int ## Keep this many UTF-8 bytes of the previous live reply.
    replyDelta*: string ## Replace the rest with this text, if nonempty.
    changes: seq[LiveChange]
    done*, stopped*, steered*: bool
    controlError*: string
    background*: bool
      ## The turn ended, but the client still runs subagents, background
      ## commands or tasks for this chat. Keep polling until an update clears it.
    backgroundWork*: string ## What still runs, such as "2 subagents working".
    runner*: int ## The chat runner that produced this update.
    rateLimits*: AgentRateLimits
      ## Account capacity the client reported during this turn, if any.

  ChatChild = object
    process: Process

  PendingApproval = object
    approval: AgentApproval
    requestId: JsonNode ## The JSON-RPC ID of a Codex request.
    input, suggestions: JsonNode ## Claude's tool input and session rules.

  LiveTurn* = object
    child: ChatChild
    when AcpSupported:
      acp: AcpTurn
      acpApprovals: seq[AcpApproval]
      acpDiffs: OrderedTable[string, FileDiff]
      acpDiffBytes: int
      acpCompletion: Option[PromptResponse]
      idleAcp: bool
    provider: AgentProvider
    input, line, diagnostic: string
    pending: string ## Reply text accumulated during one pass through the pipes.
    committed: int ## Byte length of completed paragraphs, excluding Claude deltas.
    written: int
    update: ChatUpdate
    sharedServer, hasReply, retry, stopping, controlSent: bool
    proxy: CodexProxy
    turnId, steer, steerId, lastClaudeId: string
    interruptId: string
    interruptConfirmed, interruptedResult, idleClaude, claudeBackgroundTasks: bool
    deadline: MonoTime
    promptNumber, steerRequest: int
    changes: seq[LiveChange]
    running: Table[string, tuple[owner, position: int]]
    nextItem: int
    request: ChatRequest
    approvals: seq[PendingApproval]
    finishedTokens, messageTokens: int ## Claude's earlier and current messages.
    tokenBase: int ## Codex's thread total before this turn.
    countingTokens: bool
    background: bool ## The turn ended while work below keeps the client busy.
    helpers: HashSet[string] ## Other active Codex threads, such as subagents.
    commands: HashSet[string] ## This chat's Codex commands that still run.
    adoptedTurn: string ## A turn the client started by itself, in the background.
    claudeTurnOpen: bool ## Claude continued after the turn's result.
    controlId: int ## An unanswered steer or interrupt sent in the background.
    controlAction: ChatAction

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
    result = @["app-server"]
    if sharedServer:
      result.add "proxy"
  of apClaude:
    result = @[
      "-p", "--verbose", "--input-format", "stream-json", "--output-format",
      "stream-json", "--include-partial-messages", "--replay-user-messages",
      "--permission-prompt-tool", "stdio",
    ]
    if request.settings.access.len > 0:
      result.add ["--permission-mode", request.settings.access]
    if request.settings.model.len > 0:
      result.add ["--model", request.settings.model]
    if request.settings.effort.len > 0:
      result.add ["--effort", request.settings.effort]
    if request.sessionId.len > 0:
      result.add ["--resume", request.sessionId]

const
  Initialize = 1
  OpenThread = 2
  StartTurn = 3
  InterruptTurn = 4
  ControlTimeout = initDuration(seconds = 12)

proc send(turn: var LiveTurn, message: JsonNode) =
  let line = $message
  if turn.sharedServer:
    turn.input.add frame(line)
  else:
    turn.input.add line & "\n"

proc initializeCodex(turn: var LiveTurn) =
  turn.send %*{
    "method": "initialize",
    "id": Initialize,
    "params":
      {"clientInfo": {"name": "kosmo", "title": "Kosmo", "version": MerendaVersion}},
  }

proc messageId(): string =
  var bytes = urandom(16)
  bytes[6] = (bytes[6] and 15) or 64
  bytes[8] = (bytes[8] and 63) or 128
  for i, b in bytes:
    if i in [4, 6, 8, 10]:
      result.add '-'
    result.add b.toHex(2).toLowerAscii()

proc sendClaude(turn: var LiveTurn, prompt, uuid: string) =
  turn.send %*{
    "type": "user",
    "uuid": uuid,
    "session_id": turn.update.sessionId,
    "message": {"role": "user", "content": prompt},
    "parent_tool_use_id": nil,
  }

func codexAccess(access: string): tuple[sandbox, approvals: string] =
  ## Match the Codex CLI's permission presets.
  case access
  of "read-only":
    ("read-only", "on-request")
  of "workspace-write":
    ("workspace-write", "on-request")
  of "danger-full-access":
    ("danger-full-access", "never")
  else:
    ("", "")

proc openThreadParams(request: ChatRequest): JsonNode =
  result = (
    if request.sessionId.len > 0:
      %*{"threadId": request.sessionId, "excludeTurns": true}
    else:
      %*{"cwd": request.project}
  )
  let (sandbox, approvals) = codexAccess(request.settings.access)
  if sandbox.len > 0:
    result["sandbox"] = %sandbox
    result["approvalPolicy"] = %approvals

proc startCodexTurn(turn: var LiveTurn, thread: string) =
  let params =
    %*{"threadId": thread, "input": [{"type": "text", "text": turn.request.prompt}]}
  if turn.request.settings.model.len > 0:
    params["model"] = %turn.request.settings.model
  if turn.request.settings.effort.len > 0:
    params["effort"] = %turn.request.settings.effort
  case turn.request.settings.serviceTier
  of "":
    discard
  of "default":
    params["serviceTier"] = newJNull()
  else:
    params["serviceTier"] = %turn.request.settings.serviceTier
  turn.send %*{"id": StartTurn, "method": "turn/start", "params": params}
  turn.request.prompt = ""

func continues(turn: LiveTurn, request: ChatRequest): bool =
  ## Whether `request` can reuse the process kept for the same chat. The
  ## process keeps the chat's working directory.
  request.provider == turn.provider and request.sessionId.len > 0 and
    request.sessionId == turn.update.sessionId and
    request.directory == turn.request.directory and
    request.program == turn.request.program

func backgroundWork(turn: LiveTurn): string =
  ## What the kept client still does for this chat after its turn, if anything.
  if turn.sharedServer or turn.request.external or turn.child.process.isNil:
    return
  case turn.provider
  of apCodex:
    if turn.adoptedTurn.len > 0 or turn.controlId != 0:
      "Working"
    elif turn.helpers.len > 0:
      $turn.helpers.len & (if turn.helpers.len == 1: " subagent" else: " subagents") &
        " working"
    elif turn.commands.len > 0:
      (
        if turn.commands.len == 1: "1 background command"
        else: $turn.commands.len & " background commands"
      ) & " running"
    else:
      ""
  of apClaude:
    if turn.claudeTurnOpen:
      "Working"
    elif turn.claudeBackgroundTasks:
      "Background tasks running"
    else:
      ""

proc start(turn: var LiveTurn, request: ChatRequest, sharedServer = false) =
  var
    child: ChatChild
    helpers, commands: HashSet[string]
    approvals: seq[PendingApproval]
  # Claude's model, effort, and permissions are set by its launch arguments.
  # A Codex turn sets its own model; the thread keeps its sandbox.
  let reuse =
    not sharedServer and not request.external and turn.continues(request) and
    not turn.child.process.isNil and turn.child.process.running() and (
      (turn.idleClaude or turn.background) and request.provider == apClaude and
      request.settings == turn.request.settings or
      turn.background and request.provider == apCodex and turn.controlId == 0 and
      request.settings.access == turn.request.settings.access
    )
  if reuse:
    child = move turn.child
    helpers = move turn.helpers
    commands = move turn.commands
    approvals = move turn.approvals # Background requests, such as a subagent's.
  turn = LiveTurn(
    child: move child,
    provider: request.provider,
    request: request,
    sharedServer: sharedServer,
    helpers: move helpers,
    commands: move commands,
    approvals: move approvals,
  )
  if request.external:
    if request.provider != apCodex or request.sessionId.len == 0 or
        request.turnId.len == 0:
      raise
        newException(IOError, "Use the client running this chat to steer or stop it.")
    turn.stopping = request.action == chatStop
    turn.steer = request.prompt
    turn.turnId = request.turnId
    turn.deadline = getMonoTime() + ControlTimeout
  turn.update = ChatUpdate(sessionId: request.sessionId, activity: "Working")
  turn.update.approvalsChanged = turn.approvals.len > 0
  if turn.child.process.isNil:
    turn.child.process = startAgentProcess(
      request.provider,
      request.program,
      request.project,
      request.directory,
      request.arguments(sharedServer),
    )

  if sharedServer:
    turn.input = turn.proxy.connect()
  elif turn.provider == apCodex:
    if reuse:
      # The process already initialized and opened this thread.
      turn.startCodexTurn(request.sessionId)
    else:
      turn.initializeCodex()
  else:
    turn.turnId = messageId()
    turn.sendClaude(request.prompt, turn.turnId)

proc writePending(turn: var LiveTurn) =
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
  turn.written = 0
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
  if command.status != "Running":
    turn.update.toolFinished = true
  if command.id in turn.running:
    let (owner, position) = turn.running[command.id]
    if command.status != "Running":
      turn.running.del(command.id)
    turn.changes.add LiveChange(
      position: position, priorPrompts: turn.promptNumber - owner, command: command
    )
    return
  if command.summary.len == 0:
    return # Unmatched Claude result.
  if turn.replyLen > 0:
    inc turn.nextItem
  if command.id.len > 0 and command.status == "Running":
    turn.running[command.id] = (turn.promptNumber, turn.nextItem)
  inc turn.nextItem
  turn.changes.add LiveChange(
    position: -1,
    offset: turn.update.replyOffset,
    precedingText: move turn.pending,
    command: command,
  )
  turn.committed = 0
  turn.update.replyOffset = 0

func hasChanges*(update: ChatUpdate): bool =
  update.diffChanged or update.changes.len > 0 or update.replyDelta.len > 0

proc applyChatUpdate*(history: var AgentHistory, update: ChatUpdate) =
  ## Apply one worker batch to the provisional turn. A result can arrive
  ## after another tool or reply, so match by ID rather than by proximity.
  history.markTurn(history.high, update.turnId)
  for change in update.changes:
    if change.precedingText.len > 0:
      history.updateLiveReply(change.offset, change.precedingText)
    if change.prompt.len > 0:
      history.add AgentPrompt(
        text: change.prompt,
        turnId: update.turnId,
        timestamp: now().utc().format("yyyy-MM-dd'T'HH:mm:ss'Z'"),
      )
    elif change.position >= 0:
      history.finishCommand(
        history.high - change.priorPrompts, change.position, change.command
      )
    else:
      history.addCommand(history.high, change.command)
  if update.replyDelta.len > 0:
    history.updateLiveReply(update.replyOffset, update.replyDelta)

proc acceptSteer(turn: var LiveTurn) =
  turn.update.steered = true
  if turn.request.external:
    turn.update.done = true
  else:
    # Preserve the order of text, prompts and late tool results in one read.
    turn.changes.add LiveChange(
      prompt: move turn.steer,
      offset: turn.update.replyOffset,
      precedingText: move turn.pending,
    )
    inc turn.promptNumber
    turn.nextItem = 0
    turn.committed = 0
    turn.update.replyOffset = 0
    turn.hasReply = false
  turn.steer = ""
  turn.lastClaudeId = move turn.steerId
  if not turn.stopping:
    turn.controlSent = false

when AcpSupported:
  proc readAcpTool(turn: var LiveTurn, tool: ToolCall) =
    var command = ChatCommand(
      id: tool.toolCallId,
      summary: (if tool.title.len > 0: tool.title else: tool.name),
      status: (
        case tool.status
        of "completed": "Completed"
        of "failed": "Failed"
        else: "Running"
      ),
      shell: tool.kind == "execute",
    )
    if not tool.rawInput.isNil:
      command.input = tool.rawInput.getStr($tool.rawInput)
    var output: string
    if not tool.rawOutput.isNil:
      output = tool.rawOutput.getStr($tool.rawOutput)
    if tool.content.isSome:
      for item in tool.content.get():
        case item.kind
        of blockToolContent:
          if item.content.kind == textContent and item.content.text.len > 0:
            if output.len > 0:
              output.add '\n'
            output.add item.content.text
        of diffToolContent:
          if tool.status != "failed" and item.diff.path.len > 0 and
              item.diff.oldText.get("").len + item.diff.newText.len <= 1024 * 1024:
            let previous = turn.acpDiffs.getOrDefault(item.diff.path)
            let diff = FileDiff(
              path: item.diff.path,
              oldText:
                (if previous.path.len > 0: previous.oldText else: item.diff.oldText),
              newText: item.diff.newText,
            )
            let bytes =
              turn.acpDiffBytes - previous.oldText.get("").len - previous.newText.len +
              diff.oldText.get("").len + diff.newText.len
            if bytes <= 16 * 1024 * 1024:
              turn.acpDiffs[diff.path] = diff
              turn.acpDiffBytes = bytes
        else:
          discard
      if turn.acpDiffs.len > 0:
        var edits: seq[AgentEdit]
        var bytes = 0
        for diff in turn.acpDiffs.values:
          if bytes < 32 * 1024 * 1024:
            let edit = diff.editFor(turn.request.project)
            bytes += edit.patch.len
            edits.add edit
        turn.update.diff = turnDiff(turn.request.project, edits.combinedPatch())
        turn.update.diffChanged = true
    command.output = move output
    turn.addCommand(move command)

  proc pumpAcp(turn: var LiveTurn) =
    # A completed handoff ends the earlier prompt before the new reply is applied.
    let primary = turn.acp.finishPrimary()
    var steering: Option[PromptResponse]
    try:
      steering = turn.acp.finishSteering()
    except CatchableError as error:
      turn.update.controlError = error.msg
      turn.steer = ""
    if primary.isSome and turn.acp.steeringPending and turn.steer.len > 0:
      turn.acceptSteer()
    if steering.isSome and turn.steer.len > 0:
      turn.acceptSteer()
    if steering.isSome:
      turn.acpCompletion = steering
    elif primary.isSome and turn.acpCompletion.isNone:
      turn.acpCompletion = primary
    var drained = false
    for _ in 0 ..< 128:
      let event = turn.acp.nextEvent()
      if not event.dataAvailable:
        drained = true
        break
      if event.msg.approval.isPending():
        turn.acpApprovals.add event.msg.approval
        turn.update.approvalsChanged = true
      elif event.msg.update.len > 0:
        let update = parseUpdate(parseJson(event.msg.update))
        if update.sessionId != turn.update.sessionId:
          continue
        case update.kind
        of agentMessageChunk:
          if update.content.kind == textContent:
            turn.addReply(update.content.text, partial = true)
        of toolCall, toolCallUpdate:
          turn.readAcpTool(update.tool)
        else:
          discard
    let approvalCount = turn.acpApprovals.len
    keepItIf(turn.acpApprovals, it.isPending())
    if turn.acpApprovals.len != approvalCount:
      turn.update.approvalsChanged = true
    if drained and not turn.acp.primaryPending and not turn.acp.steeringPending:
      let response = turn.acpCompletion
      if response.isSome:
        turn.update.stopped = turn.stopping or response.get().stopReason == cancelled
        turn.update.outputTokens =
          response.get().meta{"usage", "outputTokens"}.getInt(turn.update.outputTokens)
      turn.update.done = true
    elif turn.stopping and getMonoTime() >= turn.deadline:
      turn.update.stopped = true
      turn.update.done = true

  proc advanceAcp(turn: var LiveTurn, request: ChatRequest, program: AcpProgram) =
    case request.action
    of chatStart:
      var acp: AcpTurn
      if turn.acp.matches(
        request.provider, request.project, request.directory, request.sessionId
      ):
        acp = move turn.acp
      turn = LiveTurn(
        acp: move acp,
        request: request,
        provider: request.provider,
        turnId: "acp-" & messageId(),
        update: ChatUpdate(activity: "Connecting"),
      )
      turn.acp.start(
        program, request.provider, request.project, request.directory,
        request.sessionId, request.prompt, request.settings,
      )
      turn.update.sessionId = turn.acp.session.id
      turn.update.activity = "Working"
    of chatSteer:
      if not turn.acp.steeringPending and not turn.stopping:
        try:
          turn.acp.steer(request.prompt)
          turn.steer = request.prompt
        except CatchableError as error:
          turn.update.controlError = error.msg
    of chatStop, chatClose:
      if not turn.stopping:
        turn.acp.stop()
        turn.deadline = getMonoTime() + ControlTimeout
        turn.stopping = true
      if request.action == chatClose:
        turn.update.done = true
        turn.update.stopped = true
    of chatApprove:
      for pending in turn.acpApprovals:
        if pending.approval.id == request.approval:
          pending.answer(request.decision)
          break
    of chatPoll:
      discard
    if not turn.update.done:
      turn.pumpAcp()

proc sendControl(turn: var LiveTurn) =
  if turn.controlSent or (turn.steer.len == 0 and not turn.stopping):
    return
  let thread = turn.update.sessionId
  if turn.provider == apClaude:
    if turn.stopping:
      turn.interruptId = messageId()
      turn.send %*{
        "type": "control_request",
        "request_id": turn.interruptId,
        "request": {"subtype": "interrupt"},
      }
    else:
      turn.steerId = messageId()
      turn.sendClaude(turn.steer, turn.steerId)
  elif turn.turnId.len == 0:
    return # The first turn/start response is still in flight.
  elif turn.stopping:
    turn.send %*{
      "method": "turn/interrupt",
      "id": InterruptTurn,
      "params": {"threadId": thread, "turnId": turn.turnId},
    }
  else:
    # A late response after a timeout must not confirm a newer draft.
    turn.steerRequest = max(InterruptTurn, turn.steerRequest) + 1
    turn.send %*{
      "method": "turn/steer",
      "id": turn.steerRequest,
      "params": {
        "threadId": thread,
        "expectedTurnId": turn.turnId,
        "input": [{"type": "text", "text": turn.steer}],
      },
    }
  turn.controlSent = true

proc controlBackground(turn: var LiveTurn, request: ChatRequest) =
  ## Steer or stop a turn that the kept client started by itself, such as
  ## after a subagent reported back.
  if turn.controlId != 0:
    raise newException(IOError, "Wait for the previous request to finish.")
  turn.steerRequest = max(InterruptTurn, turn.steerRequest) + 1
  turn.controlId = turn.steerRequest
  turn.controlAction = request.action
  turn.deadline = getMonoTime() + ControlTimeout
  let thread = turn.update.sessionId
  if request.action == chatStop:
    turn.send %*{
      "method": "turn/interrupt",
      "id": turn.controlId,
      "params": {"threadId": thread, "turnId": request.turnId},
    }
  else:
    turn.send %*{
      "method": "turn/steer",
      "id": turn.controlId,
      "params": {
        "threadId": thread,
        "expectedTurnId": request.turnId,
        "input": [{"type": "text", "text": request.prompt}],
      },
    }

proc finishControl(turn: var LiveTurn, error = "") =
  turn.update.done = true
  if error.len > 0:
    turn.update.error = error
  elif turn.controlAction == chatStop:
    turn.update.stopped = true
  else:
    turn.update.steered = true
  turn.controlId = 0

proc codexResponse(turn: var LiveTurn, event: JsonNode) =
  let
    id = event{"id"}.getInt()
    response = event{"result"}
    thread = turn.update.sessionId
  if turn.background:
    if turn.controlId != 0 and id == turn.controlId:
      turn.finishControl(event{"error", "message"}.getStr())
    return
  if id > InterruptTurn and (id != turn.steerRequest or turn.steer.len == 0):
    return
  if event{"error"} != nil:
    let message = event{"error", "message"}.getStr("Codex refused the request")
    when defined(posix):
      if id == OpenThread and thread.len > 0 and not turn.sharedServer and
          "already has an active writer" in message:
        # Only retry a refused resume. No turn/start has been sent yet.
        turn.retry = true
        return
    if id > InterruptTurn and not turn.request.external:
      turn.steer = ""
      turn.controlSent = turn.stopping
      turn.update.controlError = message
    elif id == InterruptTurn and not turn.sharedServer:
      # Terminating our own private server is also a local cancellation.
      turn.update.stopped = true
      turn.update.done = true
    else:
      turn.update.error = (
        if "already has an active turn" in message:
          "Codex is still working in this chat. Try Steer or Queue."
        else: message
      )
      turn.update.done = true
    return
  case id
  of Initialize:
    turn.send %*{"method": "initialized"}
    if turn.request.external:
      turn.sendControl()
    else:
      turn.send %*{
        "id": OpenThread,
        "method": (if thread.len > 0: "thread/resume" else: "thread/start"),
        "params": turn.request.openThreadParams(),
      }
  of OpenThread:
    let opened = response{"thread", "id"}.getStr()
    if opened.len == 0 or (thread.len > 0 and thread != opened):
      raise newException(IOError, "Codex did not open the requested thread")
    turn.update.sessionId = opened
    turn.update.settings.model = response{"model"}.getStr()
    turn.update.settings.effort = response{"reasoningEffort"}.getStr()
    if turn.stopping:
      turn.update.stopped = true
      turn.update.done = true
      return
    turn.startCodexTurn(opened)
  of StartTurn:
    turn.turnId = response{"turn", "id"}.getStr()
    if turn.turnId.len == 0:
      raise newException(IOError, "Codex did not return a turn ID")
    turn.sendControl()
  of InterruptTurn + 1 .. high(int):
    if turn.steer.len > 0 and response{"turnId"}.getStr() == turn.turnId:
      turn.acceptSteer()
    else:
      raise newException(IOError, "Codex did not confirm the requested turn")
  of InterruptTurn:
    if turn.request.external:
      # The transcript remains authoritative until the interruption lands.
      turn.update.done = true
      turn.update.stopped = true
  else:
    discard

proc addApproval(turn: var LiveTurn, pending: sink PendingApproval) =
  turn.approvals.add pending
  turn.update.approvalsChanged = true
  turn.update.activity = "Waiting for approval"

proc codexRequest(turn: var LiveTurn, event: JsonNode) =
  let data = event{"params"}
  var approval =
    AgentApproval(id: $event["id"], reason: data{"reason"}.getStr(), sessionScope: true)
  case event{"method"}.getStr()
  of "item/commandExecution/requestApproval":
    approval.title = "Run a command"
    approval.detail = data{"command"}.getStr()
    approval.shell = approval.detail.len > 0
  of "item/fileChange/requestApproval":
    approval.title = "Apply file changes"
    let root = data{"grantRoot"}.getStr()
    if root.len > 0:
      approval.detail = "Allow writes under " & root
  else:
    turn.send %*{
      "id": event["id"],
      "error": {"code": -32601, "message": "Open Codex for this request"},
    }
    return
  turn.addApproval PendingApproval(approval: approval, requestId: event["id"])

proc trackCodexWork(turn: var LiveTurn, name: string, data: JsonNode) =
  ## Subagents run as other threads in this app server and report their
  ## status here. Commands can outlive the turn that started them. Ending
  ## the process would interrupt both.
  let thread = data{"threadId"}.getStr()
  if thread.len == 0 or turn.update.sessionId.len == 0:
    return
  if thread != turn.update.sessionId:
    case name
    of "thread/status/changed":
      if data{"status", "type"}.getStr() == "active":
        turn.helpers.incl thread
      else:
        turn.helpers.excl thread
    of "turn/started":
      turn.helpers.incl thread
    of "turn/completed":
      turn.helpers.excl thread
    else:
      discard
  elif name in ["item/started", "item/completed"] and
      data{"item", "type"}.getStr() == "commandExecution":
    let id = data{"item", "id"}.getStr()
    if id.len > 0:
      if name == "item/started":
        turn.commands.incl id
      else:
        turn.commands.excl id
  elif turn.background:
    # The client continues this chat by itself, such as for a subagent's report.
    case name
    of "turn/started":
      turn.adoptedTurn = data{"turn", "id"}.getStr()
    of "turn/completed":
      turn.adoptedTurn = ""
    else:
      discard

proc codexEvent(turn: var LiveTurn, event: JsonNode) =
  if event.hasKey("id"):
    if not event.hasKey("method"):
      turn.codexResponse(event)
    elif not turn.sharedServer and not turn.request.external:
      turn.codexRequest(event)
    return
  let
    data = event{"params"}
    name = event{"method"}.getStr()
  if name == "account/rateLimits/updated":
    # A sparse update: windows it lacks keep their earlier values.
    turn.update.rateLimits.merge(codexRateLimits(data, getTime().toUnix()))
    return
  if not turn.sharedServer and not turn.request.external:
    turn.trackCodexWork(name, data)
  if turn.background:
    return # The transcript shows what happens after the turn.
  if turn.request.external or data{"threadId"}.getStr() != turn.update.sessionId or
      turn.turnId.len == 0 or
      data{"turnId"}.getStr(data{"turn", "id"}.getStr()) != turn.turnId:
    return
  case name
  of "thread/tokenUsage/updated":
    let usage = data{"tokenUsage"}
    let total = usage{"total", "outputTokens"}.getInt()
    if not turn.countingTokens:
      turn.countingTokens = true
      turn.tokenBase = total - usage{"last", "outputTokens"}.getInt()
    turn.update.outputTokens = max(0, total - turn.tokenBase)
  of "turn/diff/updated":
    turn.update.diff = turnDiff(turn.request.project, data{"diff"}.getStr())
    turn.update.diffChanged = true
  of "item/started", "item/completed":
    let
      item = data{"item"}
      finished = name == "item/completed"
    turn.update.activity = "Working"
    case item{"type"}.getStr()
    of "commandExecution", "mcpToolCall":
      var command = item.codexCommand()
      if not finished:
        command.status = "Running"
        turn.update.activity = "Running command"
      turn.addCommand(command)
    of "fileChange":
      if finished:
        turn.update.toolFinished = true
      else:
        turn.update.activity = "Editing files"
    of "agentMessage":
      if finished:
        turn.addReply(item{"text"}.getStr())
    else:
      discard
  of "turn/completed":
    turn.update.done = true
    case data{"turn", "status"}.getStr()
    of "interrupted":
      turn.update.stopped = true
    of "completed":
      discard
    else:
      turn.update.error =
        data{"turn", "error", "message"}.getStr("Codex failed to reply")
  else:
    discard

proc answerClaude(turn: var LiveTurn, id: string, response: JsonNode) =
  turn.send %*{
    "type": "control_response",
    "response": {"subtype": "success", "request_id": id, "response": response},
  }

proc claudeRequest(turn: var LiveTurn, event: JsonNode) =
  let
    id = event{"request_id"}.getStr()
    request = event{"request"}
  if id.len == 0:
    return
  if request{"subtype"}.getStr() != "can_use_tool":
    turn.send %*{
      "type": "control_response",
      "response": {
        "subtype": "error",
        "request_id": id,
        "error": "Kosmo does not support this request",
      },
    }
    return
  let tool = request{"tool_name"}.getStr("tool")
  if turn.stopping or tool == "AskUserQuestion":
    turn.answerClaude(
      id,
      %*{
        "behavior": "deny",
        "message": (
          if turn.stopping: "The user stopped this turn."
          else: "Kosmo cannot show this question. Ask it in your reply instead."
        ),
      },
    )
    return
  let
    input = (if request{"input"}.isNil: newJObject()
    else: request{"input"})
    suggestions = request{"permission_suggestions"}
    command = claudeCommand(request{"tool_use_id"}.getStr(), tool, input)
  var title = request{"display_name"}.getStr(tool)
  let description = request{"description"}.getStr()
  if description.len > 0:
    title.add " · " & description.truncated(120)
  turn.addApproval PendingApproval(
    approval: AgentApproval(
      id: id,
      title: title,
      detail: command.input,
      reason: request{"decision_reason"}.getStr(),
      shell: command.shell,
      sessionScope:
        suggestions != nil and suggestions.kind == JArray and suggestions.len > 0,
    ),
    input: input,
    suggestions: suggestions,
  )

proc takeApproval(turn: var LiveTurn, id: string): PendingApproval =
  for i, pending in turn.approvals:
    if pending.approval.id == id:
      result = pending
      turn.approvals.delete(i)
      turn.update.approvalsChanged = true
      if turn.approvals.len == 0:
        turn.update.activity = "Working"
      return

proc answerApproval(turn: var LiveTurn, id: string, decision: AgentApprovalDecision) =
  let pending = turn.takeApproval(id)
  if pending.approval.id.len == 0:
    return # Answered already, or the turn ended.
  case turn.provider
  of apClaude:
    var response = %*{"behavior": "allow", "updatedInput": pending.input}
    if decision == adDeny:
      response = %*{"behavior": "deny", "message": "The person denied this in Kosmo."}
    elif decision == adAllowSession and not pending.suggestions.isNil:
      response["updatedPermissions"] = pending.suggestions
    turn.answerClaude(id, response)
  of apCodex:
    let answer = (
      case decision
      of adAllow: "accept"
      of adAllowSession: "acceptForSession"
      of adDeny: "decline"
    )
    turn.send %*{"id": pending.requestId, "result": {"decision": answer}}

proc claudeEvent(turn: var LiveTurn, event: JsonNode) =
  let kind = event{"type"}.getStr()
  if kind == "rate_limit_event":
    discard turn.update.rateLimits.applyClaudeRateLimitEvent(event, getTime().toUnix())
    return
  case kind
  of "control_request":
    turn.claudeRequest(event)
    return
  of "control_cancel_request":
    discard turn.takeApproval(event{"request_id"}.getStr())
    return
  of "control_response":
    let response = event{"response"}
    if turn.interruptId.len > 0 and response{"request_id"}.getStr() == turn.interruptId:
      turn.interruptConfirmed =
        response{"subtype"}.getStr() == "success" and
        response{"response", "still_queued"}.getElems().len == 0
      # A refusal or a still-queued prompt needs process termination.
      if not turn.interruptConfirmed or turn.interruptedResult:
        turn.update.stopped = true
        turn.update.done = true
    return
  else:
    discard
  if turn.background:
    # The transcript shows anything Claude does after the turn's result.
    case kind
    of "system":
      if event{"subtype"}.getStr() == "background_tasks_changed":
        turn.claudeBackgroundTasks = event{"tasks"}.getElems().len > 0
    of "assistant", "stream_event":
      turn.claudeTurnOpen = true
    of "result":
      turn.claudeTurnOpen = false
    else:
      discard
    return
  turn.update.sessionId = event{"session_id"}.getStr(turn.update.sessionId)
  # The CLI can acknowledge input in system/init before replaying the
  # user message. Some versions report the IDs only on a result.
  let ids = event{"user_message_uuids"}
  if turn.steerId.len > 0 and (
    (ids != nil and ids.kind == JArray and ids.contains(%turn.steerId)) or
    (kind == "user" and event{"uuid"}.getStr() == turn.steerId)
  ):
    turn.acceptSteer()
  case kind
  of "system":
    case event{"subtype"}.getStr()
    of "init":
      turn.update.settings.model = event{"model"}.getStr()
      turn.update.settings.effort = turn.request.settings.effort
    of "background_tasks_changed":
      turn.claudeBackgroundTasks = event{"tasks"}.getElems().len > 0
    else:
      discard
  of "stream_event":
    let inner = event{"event"}
    case inner{"type"}.getStr()
    of "message_start":
      turn.finishedTokens += turn.messageTokens
      turn.messageTokens = inner{"message", "usage", "output_tokens"}.getInt()
    of "message_delta":
      # The count covers the whole message so far.
      turn.messageTokens = inner{"usage", "output_tokens"}.getInt(turn.messageTokens)
    else:
      discard
    turn.update.outputTokens = turn.finishedTokens + turn.messageTokens
    let delta = inner{"delta"}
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
    if turn.stopping:
      turn.interruptedResult = true
      if turn.interruptConfirmed:
        turn.update.stopped = true
        turn.update.done = true
      return
    if not event{"is_error"}.getBool() and
        event{"subtype"}.getStr("success") == "success":
      # A follow-up can cross the result of the preceding Claude message.
      if turn.steer.len > 0:
        return
      if turn.lastClaudeId.len > 0 and ids != nil and ids.kind == JArray and ids.len > 0 and
          not ids.contains(%turn.lastClaudeId):
        return
    turn.update.done = true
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
    if turn.sharedServer and count > 0:
      for message in turn.proxy.receive(buffer.toOpenArray(0, count - 1), turn.input):
        if message.len == 0:
          turn.initializeCodex()
        else:
          turn.codexEvent(parseJson(message))
        if turn.update.done or turn.retry:
          return true
      continue
    for i in 0 ..< count:
      if buffer[i] == '\n':
        turn.consumeLine()
        if turn.update.done or turn.retry:
          return true
      else:
        if turn.line.len >= MaxChatEvent:
          raise newException(IOError, "Chat event exceeds 16 MiB")
        turn.line.add buffer[i]

proc pump(turn: var LiveTurn) =
  if turn.child.process.isNil:
    raise newException(IOError, "No active chat")
  let exited = not turn.child.process.running()
  if not exited:
    turn.writePending()
  let drained = turn.drain()
  if turn.retry:
    let
      request = move turn.request
      steer = move turn.steer
      deadline = turn.deadline
    releaseProcess(turn.child.process)
    turn.start(request, sharedServer = true)
    turn.steer = steer
    turn.deadline = deadline
    turn.update.activity = "Connecting to local Codex server…"
    return
  if drained and exited and turn.line.len > 0:
    turn.consumeLine()
  if turn.update.done:
    return
  if turn.background:
    if drained and exited:
      # The client finished its remaining work and exited by itself.
      turn.helpers.clear()
      turn.commands.clear()
      turn.adoptedTurn = ""
      turn.claudeBackgroundTasks = false
      turn.claudeTurnOpen = false
      if turn.controlId != 0:
        turn.finishControl("The client exited before confirming the request.")
    elif turn.controlId != 0 and getMonoTime() >= turn.deadline:
      turn.finishControl("The client did not confirm the request in time.")
    return
  if drained and exited:
    if turn.provider == apClaude and turn.stopping:
      turn.update.stopped = true
      turn.update.done = true
      return
    let code = turn.child.process.waitForExit()
    turn.update.error = turn.diagnostic.strip()
    if turn.update.error.len == 0:
      turn.update.error =
        $turn.provider & " ended before completing the turn (exit " & $code & ")"
    turn.update.done = true
  elif (turn.stopping or turn.steer.len > 0) and getMonoTime() >= turn.deadline:
    if turn.stopping and not turn.sharedServer:
      turn.update.stopped = true
      turn.update.done = true
    elif turn.request.external or turn.stopping:
      raise newException(IOError, "The client did not confirm the request in time.")
    elif turn.provider == apCodex:
      turn.update.controlError =
        "Steering was not confirmed. Check the chat before retrying."
      turn.steer = ""
      turn.controlSent = false

proc advance*(turn: var LiveTurn, request: ChatRequest): ChatUpdate =
  ## Only one pass is in flight. Control requests share the same ordered pipes.
  when AcpSupported:
    if turn.idleAcp and request.action notin {chatStart, chatClose}:
      return turn.update
    let program = (
      if request.action == chatStart and not request.external:
        acpProgram(request.provider, request.program)
      else: AcpProgram()
    )
    let usesAcp =
      program.requested or program.command.len > 0 or
      (turn.acp.isOpen() and request.action != chatStart and not request.external)
  else:
    const usesAcp = false
  if turn.idleClaude and request.action notin {chatStart, chatClose}:
    return turn.update
  try:
    if usesAcp:
      when AcpSupported:
        turn.advanceAcp(request, program)
    elif request.action == chatClose:
      if turn.sharedServer and not turn.request.external and turn.turnId.len > 0 and
          not turn.stopping and turn.child.process.running():
        # Closing the proxy alone would leave the shared turn running.
        turn.stopping = true
        turn.controlSent = false
        turn.sendControl()
        turn.writePending()
      turn.update.done = true
      turn.update.stopped = true
    elif turn.background and request.action != chatStart:
      case request.action
      of chatStop, chatSteer:
        if not request.external or request.turnId.len == 0 or
            request.sessionId != turn.update.sessionId:
          raise newException(IOError, "This chat has no running turn.")
        turn.controlBackground(request)
      of chatApprove:
        turn.answerApproval(request.approval, request.decision)
      else:
        discard
    elif request.external:
      turn.start(request, sharedServer = true)
    else:
      case request.action
      of chatStart:
        turn.start(request)
      of chatStop:
        if turn.turnId.len == 0 and not turn.sharedServer:
          turn.update.stopped = true
          turn.update.done = true
        else:
          turn.stopping = true
          turn.controlSent = false
          if turn.provider == apClaude and turn.approvals.len > 0:
            turn.approvals.setLen(0)
            turn.update.approvalsChanged = true
          turn.deadline = getMonoTime() + ControlTimeout
          turn.sendControl()
      of chatSteer:
        turn.steer = request.prompt
        turn.deadline = getMonoTime() + ControlTimeout
        turn.sendControl()
      of chatApprove:
        if turn.provider != apClaude or not turn.stopping:
          turn.answerApproval(request.approval, request.decision)
      else:
        discard
    if not usesAcp and not turn.update.done:
      turn.pump()
      if turn.background and turn.backgroundWork().len == 0:
        turn.update.done = true
  except CatchableError as err:
    turn.update.error = err.msg
    turn.update.done = true
  # Subagents and background commands die with the client, so keep it until
  # they finish. Stopping or closing the chat ends them.
  let work = (
    if turn.update.done and request.action != chatClose and not turn.child.process.isNil and
        turn.child.process.running() and
        (turn.background or (turn.update.error.len == 0 and not turn.update.stopped)):
      turn.backgroundWork()
    else: ""
  )
  if turn.update.done and work.len == 0 and turn.approvals.len > 0:
    turn.approvals.setLen(0)
    turn.update.approvalsChanged = true
  when AcpSupported:
    if turn.update.done and turn.acpApprovals.len > 0:
      turn.acpApprovals.setLen(0)
      turn.update.approvalsChanged = true
  result = turn.update
  # Only forward fresh windows. Replaying a previous poll can overwrite a
  # newer reading from another chat on the same account.
  turn.update.rateLimits = AgentRateLimits()
  result.turnId = turn.turnId
  if result.approvalsChanged:
    for pending in turn.approvals:
      result.approvals.add pending.approval
    when AcpSupported:
      for pending in turn.acpApprovals:
        result.approvals.add pending.approval
  turn.update.approvalsChanged = false
  turn.update.diffChanged = false
  turn.update.toolFinished = false
  turn.update.steered = false
  turn.update.controlError = ""
  result.changes = move turn.changes
  result.replyDelta = move turn.pending
  turn.update.replyOffset += result.replyDelta.len
  if result.done:
    if turn.provider == apClaude and result.sessionId.len > 0:
      let directory = (
        if turn.request.directory.len > 0: turn.request.directory
        else: claudeConfigDirectory()
      )
      discard showInResumePicker(
        claudeProjectDirectory(turn.request.project, directory) / result.sessionId &
          ".jsonl"
      )
    if turn.request.external and result.error.len > 0:
      result.error = "Use the Codex client running this turn. " & result.error
    result.error = result.error.strip().truncated(1024)
    when AcpSupported:
      if usesAcp and request.action != chatClose and result.error.len == 0 and
          not turn.acp.primaryPending and not turn.acp.steeringPending:
        turn.idleAcp = true
        return
    if work.len > 0:
      # Later polls report the work until it ends and releases the client.
      turn.background = true
      turn.update.done = false
      turn.update.stopped = false
      turn.update.error = ""
      turn.update.activity = work
      result.background = true
      result.backgroundWork = work
      return
    if request.action != chatClose and turn.interruptConfirmed and turn.interruptedResult and
        result.error.len == 0 and result.sessionId.len > 0 and turn.steer.len == 0 and
        not turn.claudeBackgroundTasks and turn.input.len == 0 and
        turn.child.process.running():
      turn.idleClaude = true
    else:
      turn = LiveTurn()
  elif turn.background:
    result.background = true
    result.backgroundWork = turn.backgroundWork()
