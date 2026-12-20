## Run the same session workers as a local tab, independent of the lifetime
## of its SSH channel. Only the attached controller receives live deltas.
import std/[json, jsonutils, strutils, tables, times, monotimes]
import sigils/[core, threadProxies, threads]
import merenda/services/agentsessions

type
  Control = object
    action: ChatAction
    prompt, approval: string
    decision: AgentApprovalDecision

  HostedChat = object
    state: RemoteChat
    runner: AgentChatRunner
    controls: seq[Control]
    pumping: bool
    nextPoll: MonoTime

  AgentHost* = ref object of AgentActor
    client: AgentSessionClient
    welcome: RemoteWelcome
    chats: Table[int, HostedChat]
    selected: AgentSession
    generation, listing: uint64
    attached*: bool
    stream*: MessageStream

proc send(host: AgentHost, message: JsonNode) =
  if host.attached:
    try:
      host.stream.queue(message)
    except IOError:
      host.attached = false

proc listed(
    host: AgentHost,
    project: string,
    sessions: seq[AgentSessionSummary],
    session: AgentSession,
    generation: uint64,
) {.slot.} =
  if host.client.isCurrent(generation):
    host.listing = generation
    host.selected = session
    host.send(
      %*{
        "method": "agents.list",
        "generation": host.generation,
        "project": project,
        "sessions": toJson(sessions),
        "session": toJson(session),
      }
    )

proc checked(host: AgentHost, changed: bool, generation: uint64) {.slot.} =
  if host.client.isCurrent(generation):
    host.send(
      %*{"method": "agents.check", "generation": host.generation, "changed": changed}
    )

proc catalog(host: AgentHost, provider: AgentProvider, catalog: AgentCatalog) {.slot.} =
  host.send(
    %*{
      "method": "agents.catalog", "provider": ord(provider), "catalog": toJson(catalog)
    }
  )

proc limits(host: AgentHost, directory: string, limits: AgentRateLimits) {.slot.} =
  host.send(
    %*{"method": "agents.limits", "directory": directory, "limits": toJson(limits)}
  )

proc progress(host: AgentHost, update: ChatUpdate) {.slot.} =
  if update.runner notin host.chats:
    return
  var event = update
  template chat(): untyped =
    host.chats[update.runner]

  template state(): untyped =
    chat.state

  event.runner = state.id
  chat.pumping = false
  let wasBackground = state.background
  let metadataChanged =
    (update.sessionId.len > 0 and update.sessionId != state.session.id) or
    (update.outputTokens > 0 and update.outputTokens != state.outputTokens) or
    (update.settings.model.len > 0 and update.settings != state.session.settings)
  if update.settings.model.len > 0:
    state.session.settings = update.settings
  if update.sessionId.len > 0:
    state.session.id = update.sessionId
  if update.approvalsChanged:
    state.approvals = update.approvals
  if update.steered:
    inc state.promptCount
  if update.outputTokens > 0:
    state.outputTokens = update.outputTokens
  if update.hasChanges() and state.session.prompts.len > 0:
    state.session.prompts.applyChatUpdate(update)
    if update.diffChanged and update.turnId.len > 0:
      state.session.turnDiffs[update.turnId] = update.diff
  if update.done:
    if state.running and state.externalTurn.len == 0:
      host.client.recordTurn(
        state.session.key,
        update.turnId,
        update.diff,
        state.prompt,
        state.started,
        getTime(),
      )
    state.running = false
  state.background = update.background
  let changed =
    update.done or update.hasChanges() or update.approvalsChanged or update.steered or
    update.controlError.len > 0 or not update.rateLimits.isEmpty or
    update.activity != state.activity or update.backgroundWork != state.backgroundWork or
    wasBackground != state.background or metadataChanged
  state.activity = update.activity
  state.backgroundWork = update.backgroundWork
  if changed and host.attached:
    host.send(%*{"method": "agents.update", "update": toJson(event)})

proc initHost*(
    project: string,
    persistent: bool,
    reason = "",
    programs: array[AgentProvider, string] = default(array[AgentProvider, string]),
): AgentHost =
  result = AgentHost(
    client: initAgentSessionClient(programs),
    welcome: RemoteWelcome(project: project, persistent: persistent, reason: reason),
  )
  for provider in AgentProvider:
    result.welcome.directories[provider] = defaultDirectory(provider)
  let client = result.client
  connectThreaded(client.events, sessionsFinished, result, AgentHost.listed())
  connectThreaded(client.events, transcriptsChecked, result, AgentHost.checked())
  connectThreaded(client.catalogs, catalogChanged, result, AgentHost.catalog())
  connectThreaded(client.catalogs, rateLimitsRead, result, AgentHost.limits())

proc active*(host: AgentHost): bool =
  for chat in host.chats.values:
    if chat.state.running or chat.state.background:
      return true

proc closeRunner(host: AgentHost, key: int)

proc attach*(host: AgentHost) =
  host.client.cancelReads()
  host.stream = MessageStream()
  host.attached = true
  var welcome = host.welcome
  for provider in AgentProvider:
    welcome.profiles.add agentProfiles(
      provider, current = welcome.directories[provider]
    )
  var idle: seq[int]
  for key, chat in host.chats:
    if chat.state.running or chat.state.background:
      welcome.chats.add chat.state
    else:
      idle.add key
  for key in idle:
    host.closeRunner(key)
  host.send(
    %*{"method": "hello", "version": ProtocolVersion, "welcome": toJson(welcome)}
  )

proc closeRunner(host: AgentHost, key: int) =
  if key in host.chats:
    host.chats[key].runner.events.disconnect(chatProgress, host)
    host.chats[key].runner.close()
    host.chats.del(key)

proc close*(host: AgentHost) =
  var keys: seq[int]
  for key in host.chats.keys:
    keys.add key
  for key in keys:
    host.closeRunner(key)
  host.client.events.disconnect(sessionsFinished, host)
  host.client.events.disconnect(transcriptsChecked, host)
  host.client.catalogs.disconnect(catalogChanged, host)
  host.client.catalogs.disconnect(rateLimitsRead, host)
  host.client.close()

proc runnerKey(host: AgentHost, id: int): int =
  for key, chat in host.chats:
    if chat.state.id == id:
      return key

proc start(host: AgentHost, message: JsonNode, query: SessionQuery) =
  let
    id = message["id"].getInt()
    session = message["session"].jsonTo(AgentKey)
    prompt = message["prompt"].getStr()
    action = message["action"].jsonTo(ChatAction)
    settings = message["settings"].jsonTo(TurnSettings)
    directory = (
      if session.provider == apClaude: query.claudeDirectory else: query.codexDirectory
    )
  var key = host.runnerKey(id)
  if key == 0:
    var runner = host.client.openChatRunner()
    key = runner.id
    connectThreaded(runner.events, chatProgress, host, AgentHost.progress())
    host.chats[key] = HostedChat(runner: runner)
  template chat(): untyped =
    host.chats[key]

  if chat.state.running:
    raise newException(IOError, "Chat already running")
  var current = chat.state.session
  if session.id.len == 0 or current.key != session:
    current = AgentSession(
      provider: session.provider,
      id: session.id,
      cwd: query.project,
      title: prompt.splitLines()[0].substr(0, 79),
    )
  if session.id.len > 0 and host.selected.key == session and
      host.selected.prompts.len >= current.prompts.len:
    current = host.selected
  if action == chatStart:
    current.prompts.add AgentPrompt(
      text: prompt, timestamp: now().utc().format("yyyy-MM-dd'T'HH:mm:ss'Z'")
    )
  host.welcome.lastRunner = max(host.welcome.lastRunner, id)
  chat.state = RemoteChat(
    id: id,
    session: current,
    prompt: prompt,
    started: getTime(),
    directory: directory,
    settings: settings,
    running: true,
    promptCount: 1,
    externalTurn: message["turn"].getStr(),
  )
  chat.pumping = true
  chat.controls.setLen(0)
  chat.runner.sendPrompt(
    query,
    session,
    prompt,
    action,
    message["turn"].getStr(),
    settings,
    message["cwd"].getStr(),
  )

proc dispatch*(host: AgentHost, message: JsonNode) =
  let operation = message["method"].getStr()
  var query: SessionQuery
  if message.hasKey("query"):
    query = message["query"].jsonTo(SessionQuery)
    query.project = host.welcome.project
  case operation
  of "agents.list":
    host.welcome.directories =
      [apClaude: query.claudeDirectory, apCodex: query.codexDirectory]
    host.generation = message["generation"].getBiggestInt().uint64
    host.client.requestSessions(query)
  of "agents.check":
    host.generation = message["generation"].getBiggestInt().uint64
    host.client.checkForChanges(query, host.listing)
  of "agents.catalog":
    host.client.requestCatalog(query, message["provider"].jsonTo(AgentProvider))
  of "agents.limits":
    host.client.requestRateLimits(message["directory"].getStr())
  of "agents.send":
    host.start(message, query)
  of "agents.control":
    let
      key = host.runnerKey(message["id"].getInt())
      action = message["action"].jsonTo(ChatAction)
    if action == chatClose:
      host.closeRunner(key)
    elif key in host.chats and action in {chatApprove, chatStop, chatSteer}:
      host.chats[key].controls.add Control(
        action: action,
        prompt: message["prompt"].getStr(),
        approval: message["approval"].getStr(),
        decision: message["decision"].jsonTo(AgentApprovalDecision),
      )
  else:
    raise newException(IOError, "Unknown remote project request")

proc tick*(host: AgentHost) =
  discard getCurrentSigilThread().pollAll(NonBlocking)
  let now = getMonoTime()
  for chat in host.chats.mvalues:
    if chat.pumping or not (chat.state.running or chat.state.background):
      continue
    var control: Control
    if chat.controls.len > 0:
      control = chat.controls[0]
      chat.controls.delete(0)
    elif now < chat.nextPoll:
      continue
    chat.pumping = true
    chat.nextPoll =
      now + (
        if chat.state.running: initDuration(milliseconds = 20)
        else: initDuration(milliseconds = 250)
      )
    chat.runner.pollChat(
      control.action, control.prompt, control.approval, control.decision
    )
