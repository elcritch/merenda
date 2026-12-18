## Connect ACPort's peer callbacks to the serialized Kosmo session worker.
import std/[atomics, json, options, os, strtabs, strutils]
import acport
import threading/smartptrs
import ../../packageversion
import ./[types, patches]

const AcpSetupTimeout = 10_000

type
  AcpProgram* = object
    command*: string
    requested*: bool
    args: seq[string]

  ApprovalAnswer = object
    decision: Atomic[int] ## Zero while waiting, negative after cancellation.

  AcpApproval* = object
    approval*: AgentApproval
    answer: SharedPtr[ApprovalAnswer]

  AcpEvent* = object
    update*: string
    approval*: AcpApproval

  AcpInbox = object
    events: Channel[AcpEvent]
    receiving, closing: Atomic[bool]

  AcpTurn* = object
    client: AcpClient
    inbox: ptr AcpInbox
    session*: AcpSession
    primary, steering: PromptHandle
    primaryPending*, steeringPending*: bool
    provider: AgentProvider
    project, directory: string
    hasDefaultPriority, defaultPriority: bool

proc acpProgram*(provider: AgentProvider, nativeProgram = ""): AcpProgram =
  ## Resolve an installed adapter without automatically downloading executable code.
  let
    name = (if provider == apClaude: "claude-agent-acp" else: "codex-acp")
    variable = (if provider == apClaude: "KOSMO_CLAUDE_ACP" else: "KOSMO_CODEX_ACP")
    configured = getEnv(variable)
  if configured.len == 0 and nativeProgram.len > 0:
    return
  result.requested = configured.len > 0
  result.command =
    findExe((if configured.len > 0: configured else: name), followSymlinks = false)
  when defined(windows):
    # A globally installed npm package supplies a batch shim and a JS entry point.
    if result.command.splitFile().ext.toLowerAscii() == ".cmd" or
        (result.command.len == 0 and configured.len == 0):
      let npmHome = (
        if result.command.len > 0: result.command.parentDir()
        else: getEnv("APPDATA") / "npm"
      )
      let entry =
        npmHome / "node_modules" / "@agentclientprotocol" / name / "dist" / "index.js"
      let node = findExe("node")
      if node.len > 0 and fileExists(entry):
        result.command = node
        result.args = @[entry]
  else:
    if result.command.len == 0 and configured.len == 0:
      for directory in [
        getHomeDir() / ".local/bin", "/opt/homebrew/bin", "/usr/local/bin"
      ]:
        let candidate = directory / name
        if fileExists(candidate):
          result.command = candidate
          break

proc receiveUpdate(update: SessionUpdate, data: pointer) {.gcsafe.} =
  let inbox = cast[ptr AcpInbox](data)
  if inbox.receiving.load(moAcquire):
    inbox.events.send(AcpEvent(update: $update.toJsonNode()))

func optionFor(request: PermissionRequest, decision: AgentApprovalDecision): string =
  let kind = (
    case decision
    of adAllow: "allow_once"
    of adAllowSession: "allow_always"
    of adDeny: "reject_once"
  )
  for option in request.options:
    if option.kind == kind:
      return option.optionId

proc permission(
    context: RequestContext, request: PermissionRequest, data: pointer
): PermissionOutcome {.gcsafe.} =
  let inbox = cast[ptr AcpInbox](data)
  result.outcome = "cancelled"
  if not inbox.receiving.load(moAcquire):
    return
  let answer = newSharedPtr(ApprovalAnswer)
  answer[].decision.store(0, moRelaxed)
  let tool = request.toolCall
  let id = getRequestId(context)
  inbox.events.send(
    AcpEvent(
      approval: AcpApproval(
        approval: AgentApproval(
          id: (if id.kind == JString: id.getStr() else: $id),
          title: (if tool.title.len > 0: tool.title else: tool.name),
          detail: (if tool.rawInput.isNil: "" else: $tool.rawInput),
          sessionScope: request.optionFor(adAllowSession).len > 0,
        ),
        answer: answer,
      )
    )
  )
  while not inbox.closing.load(moAcquire) and not context.isCancelled():
    let decision = answer[].decision.load(moAcquire)
    if decision > 0:
      let option = request.optionFor(AgentApprovalDecision(decision - 1))
      if option.len > 0:
        result = PermissionOutcome(outcome: "selected", optionId: option)
      return
    sleep(10)
  answer[].decision.store(-1, moRelease)

proc isPending*(approval: AcpApproval): bool =
  not approval.answer.isNil and approval.answer[].decision.load(moAcquire) == 0

proc answer*(approval: AcpApproval, decision: AgentApprovalDecision) =
  var pending = 0
  discard approval.answer[].decision.compareExchange(pending, ord(decision) + 1)

proc close(turn: AcpTurn) {.raises: [].} =
  if turn.inbox != nil:
    turn.inbox.closing.store(true, moRelease)
    if turn.client != nil:
      try:
        turn.client.close()
      except Exception:
        discard
    while turn.inbox.events.tryRecv().dataAvailable:
      discard
    turn.inbox.events.close()
    deallocShared(turn.inbox)

proc `=destroy`(turn: var AcpTurn) =
  turn.close()
  `=destroy`(turn.primary)
  `=destroy`(turn.steering)
  `=destroy`(turn.session)
  `=destroy`(turn.project)
  `=destroy`(turn.directory)

proc `=copy`(dest: var AcpTurn, source: AcpTurn) {.error.}
proc `=dup`(source: AcpTurn): AcpTurn {.error.}

proc isOpen*(turn: AcpTurn): bool =
  turn.client != nil

proc matches*(
    turn: AcpTurn, provider: AgentProvider, project, directory, sessionId: string
): bool =
  turn.isOpen() and sessionId.len > 0 and turn.session.id == sessionId and
    turn.provider == provider and turn.project == project and turn.directory == directory

proc open(
    turn: var AcpTurn,
    program: AcpProgram,
    provider: AgentProvider,
    project, directory, sessionId: string,
) =
  turn.inbox = cast[ptr AcpInbox](allocShared0(sizeof(AcpInbox)))
  turn.inbox.events.open()
  turn.client = newAcpClient(
    "Kosmo",
    MerendaVersion,
    ClientHandlers(
      onUpdate: receiveUpdate, onPermission: permission, userData: turn.inbox
    ),
    ClientOptions(maxMessageBytes: 16 * 1024 * 1024, maxQueuedBytes: 32 * 1024 * 1024),
  )
  turn.provider = provider
  turn.project = project
  turn.directory = directory
  let environment = newStringTable(modeCaseSensitive)
  when not defined(windows):
    environment["PATH"] = [
      program.command.parentDir(), getEnv("PATH"), "/opt/homebrew/bin", "/usr/local/bin"
    ].join($PathSep)
  if provider == apClaude:
    environment["CLAUDE_AGENT_ACP_PROTOCOL"] = "v1"
    if directory.len > 0:
      environment["CLAUDE_CONFIG_DIR"] = directory
  elif directory.len > 0:
    environment["CODEX_HOME"] = directory
  let cwd = absolutePath(project)
  turn.client.connect(program.command, program.args, cwd, environment)
  let info = turn.client.initialize(timeoutMs = AcpSetupTimeout)
  let resume = info.agentCapabilities{"sessionCapabilities", "resume"}
  turn.session = (
    if sessionId.len == 0:
      turn.client.newSession(cwd, timeoutMs = AcpSetupTimeout)
    elif not resume.isNil and resume.kind == JObject:
      turn.client.resumeSession(sessionId, cwd, timeoutMs = AcpSetupTimeout)
    else:
      turn.client.loadSession(sessionId, cwd, timeoutMs = AcpSetupTimeout)
  )

proc selectSetting(session: AcpSession, id, value: string) =
  if value.len == 0:
    return
  for option in session.getConfigOptions():
    if option.id != id:
      continue
    if option.currentValue.kind != stringConfigValue or
        option.currentValue.stringValue != value:
      discard session.setConfigOption(id, value, timeoutMs = AcpSetupTimeout)
    return
  if id == "mode" and session.getModes().isSome:
    if session.getModes().get().currentModeId != value:
      session.setMode(value, timeoutMs = AcpSetupTimeout)
    return
  raise newException(IOError, "The ACP adapter does not offer " & id)

proc start*(
    turn: var AcpTurn,
    program: AcpProgram,
    provider: AgentProvider,
    project, directory, sessionId, prompt: string,
    settings: TurnSettings,
) =
  if not turn.isOpen():
    if program.command.len == 0:
      raise newException(IOError, "Could not find the configured ACP adapter")
    turn.open(program, provider, project, directory, sessionId)
  turn.session.selectSetting("model", settings.model)
  turn.session.selectSetting(
    (if provider == apClaude: "effort" else: "reasoning_effort"), settings.effort
  )
  let mode = (
    if provider == apCodex and settings.access == "danger-full-access":
      "agent-full-access"
    else: settings.access
  )
  turn.session.selectSetting("mode", mode)
  if provider == apCodex and (settings.serviceTier.len > 0 or turn.hasDefaultPriority):
    let fast = (
      if settings.serviceTier.len == 0: turn.defaultPriority
      else: settings.serviceTier in ["fast", "priority"]
    )
    var supported = false
    for option in turn.session.getConfigOptions():
      if option.id == "fast-mode":
        if not turn.hasDefaultPriority:
          turn.defaultPriority = (
            if option.currentValue.kind == booleanConfigValue:
              option.currentValue.boolValue
            else: option.currentValue.stringValue == "on"
          )
          turn.hasDefaultPriority = true
        let value = (
          if option.kind == booleanConfigOption: configValue(fast)
          else: configValue((if fast: "on" else: "off"))
        )
        let unchanged = (
          if option.kind == booleanConfigOption:
            option.currentValue.kind == booleanConfigValue and
              option.currentValue.boolValue == value.boolValue
          else:
            option.currentValue.kind == stringConfigValue and
              option.currentValue.stringValue == value.stringValue
        )
        if not unchanged:
          discard
            turn.session.setConfigOption(option.id, value, timeoutMs = AcpSetupTimeout)
        supported = true
        break
    if fast and not supported:
      raise
        newException(IOError, "The ACP adapter does not offer Priority for this model")
  turn.inbox.receiving.store(true, moRelease)
  turn.primary = turn.session.startPrompt(@[textBlock(prompt)])
  turn.primaryPending = true

proc steer*(turn: var AcpTurn, prompt: string) =
  turn.steering = turn.session.startSteerPrompt(@[textBlock(prompt)])
  turn.steeringPending = true

proc stop*(turn: AcpTurn) =
  turn.session.cancel()

proc finishPrimary*(turn: var AcpTurn): Option[PromptResponse] =
  if turn.primaryPending:
    try:
      result = turn.primary.tryFinishPrompt()
      turn.primaryPending = result.isNone
    except CatchableError:
      turn.primaryPending = false
      raise

proc finishSteering*(turn: var AcpTurn): Option[PromptResponse] =
  if turn.steeringPending:
    try:
      result = turn.steering.tryFinishPrompt()
      turn.steeringPending = result.isNone
    except CatchableError:
      turn.steeringPending = false
      raise

proc nextEvent*(turn: AcpTurn): tuple[dataAvailable: bool, msg: AcpEvent] =
  turn.inbox.events.tryRecv()

proc editFor*(diff: FileDiff, root: string): AgentEdit =
  let oldText = diff.oldText.get("")
  if diff.path.len == 0 or oldText == diff.newText or
      oldText.len + diff.newText.len > 1024 * 1024 or '\0' in oldText or
      '\0' in diff.newText or '\n' in diff.path or '\r' in diff.path:
    return
  let path = (if diff.path.isAbsolute(): diff.path
  else: root / diff.path)
  result = AgentEdit(
    filePath: path, tool: "ACP", status: cesApplied, created: diff.oldText.isNone
  )
  result.addHeader(path.relativeDiffPath(root), result.created)
  result.addReplacementHunk(oldText, diff.newText)
