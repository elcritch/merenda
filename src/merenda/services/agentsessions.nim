## Claude Code and Codex sessions, independent of Kosmo and NimKit.
## Local clients deliver worker signals. Remote clients send requests to
## the same workers on an SSH host and consume responses via agentEvents.
import std/[atomics, json, jsonutils, os, times]
import ./remote/projects
import ./agentsessions/remoteprotocol
export projects, remoteprotocol
import sigils/[core, threadProxies, threads]
import threading/smartptrs
import ../foundation/backgroundworkers
import
  ./agentsessions/[sessions, livechat, models, turns, catalogs, profiles, ratelimits]
export
  sessions, models, profiles, ratelimits, ChatAction, ChatUpdate, hasChanges,
  applyChatUpdate

type
  AgentRequestControl = object
    cancelled: Atomic[bool]

  SessionWorker* = ref object of AgentActor
    store: SessionStore
    stamps: seq[AgentFileStamp]
    stampGeneration: uint64
    tracker: TurnTracker

  CatalogWorker* = ref object of AgentActor
    ## Probes run separately so that a slow client start never delays a chat.

  ChatWorker* = ref object of AgentActor
    ## Owns one conversation's client process. Chats run in parallel on
    ## separate workers.
    id: int
    turn: LiveTurn
    local: LocalTurn

  AgentSessionClient* = object
    remote*: ProjectConnection
    events*: AgentProxy[SessionWorker]
    catalogs*: AgentProxy[CatalogWorker]
    control: SharedPtr[AgentRequestControl]
    generation: uint64
    programs: array[AgentProvider, string]

  AgentChatRunner* = object
    ## Run turns of one conversation. Open one per chat that sends prompts.
    remote*: ProjectConnection
    events*: AgentProxy[ChatWorker]
    id*: int ## Copied to `ChatUpdate.runner` so one receiver can serve many.
    programs: array[AgentProvider, string]

proc driveChat(worker: AgentProxy[ChatWorker], request: ChatRequest) {.signal.}

proc chatProgress*(worker: ChatWorker, update: ChatUpdate) {.signal.}

proc driveChat(worker: ChatWorker, request: ChatRequest) {.slot.} =
  if request.action == chatStart:
    worker.local.beginTurn(request)
  var update = worker.turn.advance(request)
  if request.action != chatClose:
    worker.local.progress(update)
  update.runner = worker.id
  emit worker.chatProgress(update)

proc recordTurn(
  worker: AgentProxy[SessionWorker],
  chat: AgentKey,
  turnId: string,
  diff: TurnDiff,
  prompt: string,
  started, finished: Time,
) {.signal.}

proc recordTurn(
    worker: SessionWorker,
    chat: AgentKey,
    turnId: string,
    diff: TurnDiff,
    prompt: string,
    started, finished: Time,
) {.slot.} =
  worker.tracker.recordTurn(chat, turnId, diff, prompt, started, finished)

proc readSessions(
  worker: AgentProxy[SessionWorker],
  query: SessionQuery,
  generation: uint64,
  control: SharedPtr[AgentRequestControl],
) {.signal.}

proc catalogChanged*(
  worker: CatalogWorker, provider: AgentProvider, catalog: AgentCatalog
) {.signal.}

proc loadCatalog(
  worker: AgentProxy[CatalogWorker],
  provider: AgentProvider,
  program, project, directory: string,
) {.signal.}

proc loadCatalog(
    worker: CatalogWorker, provider: AgentProvider, program, project, directory: string
) {.slot.} =
  let catalog =
    case provider
    of apClaude:
      probeClaudeCatalog(program, project, directory)
    of apCodex:
      probeCodexCatalog(program, project, directory)
  emit worker.catalogChanged(provider, catalog)

# Codex's most recently recorded capacity for the home in `directory`.
proc rateLimitsRead*(
  worker: CatalogWorker, directory: string, limits: AgentRateLimits
) {.signal.}

proc readRateLimits(worker: AgentProxy[CatalogWorker], directory: string) {.signal.}

proc readRateLimits(worker: CatalogWorker, directory: string) {.slot.} =
  emit worker.rateLimitsRead(directory, readCodexRateLimits(directory))

proc sessionsFinished*(
  worker: SessionWorker,
  project: string,
  sessions: seq[AgentSessionSummary],
  session: AgentSession,
  generation: uint64,
) {.signal.}

proc checkTranscripts(
  worker: AgentProxy[SessionWorker],
  query: SessionQuery,
  listingGeneration: uint64,
  generation: uint64,
  control: SharedPtr[AgentRequestControl],
) {.signal.}

proc transcriptsChecked*(
  worker: SessionWorker, changed: bool, generation: uint64
) {.signal.}

proc checkTranscripts(
    worker: SessionWorker,
    query: SessionQuery,
    listingGeneration: uint64,
    generation: uint64,
    control: SharedPtr[AgentRequestControl],
) {.slot.} =
  ## Compare file metadata off the UI thread for all sessions in a project.
  if control[].cancelled.load(moAcquire):
    return
  var changed: bool
  try:
    changed =
      listingGeneration != worker.stampGeneration or
      worker.store.stamps(query) != worker.stamps
  except CatchableError:
    changed = true
  if not control[].cancelled.load(moAcquire):
    emit worker.transcriptsChecked(changed, generation)

proc readSessions(
    worker: SessionWorker,
    query: SessionQuery,
    generation: uint64,
    control: SharedPtr[AgentRequestControl],
) {.slot.} =
  if control[].cancelled.load(moAcquire):
    return
  # File arguments need a filesystem check, so resolve them here.
  var query = query
  if fileExists(query.project):
    query.project = query.project.parentDir()
    for parent in parentDirs(query.project):
      if dirExists(parent / ".git") or fileExists(parent / ".git"):
        query.project = parent
        break
  if control[].cancelled.load(moAcquire):
    return
  var
    stamps: seq[AgentFileStamp]
    sessions: seq[AgentSessionSummary]
    session: AgentSession
  try:
    # Stamp before reading so appends during a read trigger another refresh.
    stamps = worker.store.stamps(query)
    # Read one extra summary so the chooser knows whether more are available.
    inc query.limit
    sessions = worker.store.summaries(query)
    if control[].cancelled.load(moAcquire):
      return
    var selected = query.selected
    if selected.path.len == 0:
      if selected.id.len > 0:
        for summary in sessions:
          if summary.key == selected.key:
            selected = summary
            break
      elif sessions.len > 0:
        selected = sessions[0]
    if selected.path.len > 0:
      session = worker.store.readSession(selected)
    if not control[].cancelled.load(moAcquire):
      worker.tracker.observe(
        query.project, session, query.workingClaude, query.liveChats
      )
  except CatchableError as error:
    session.path = query.selected.path
    session.errorMessage = error.msg
  if not control[].cancelled.load(moAcquire):
    worker.stamps = move stamps
    worker.stampGeneration = generation
    emit worker.sessionsFinished(query.project, sessions, session, generation)

proc initAgentSessionClient*(
    programs: array[AgentProvider, string] = default(array[AgentProvider, string])
): AgentSessionClient =
  ## Own one serialized session store on the shared worker pool. Chats run on
  ## runners from `openChatRunner`.
  startLocalThreadDefault()
  var worker = SessionWorker()
  var catalogs = CatalogWorker()
  result.programs = programs
  result.events = worker.moveToThread(backgroundWorkerPool())
  result.catalogs = catalogs.moveToThread(backgroundWorkerPool())
  connectThreaded(result.events, recordTurn, result.events, recordTurn)
  connectThreaded(result.events, readSessions, result.events, readSessions)
  connectThreaded(result.events, checkTranscripts, result.events, checkTranscripts)
  connectThreaded(result.catalogs, loadCatalog, result.catalogs, loadCatalog)
  connectThreaded(result.catalogs, readRateLimits, result.catalogs, readRateLimits)

func isOpen*(client: AgentSessionClient): bool =
  if not client.remote.isNil:
    return client.remote.mode in {persistent, direct}
  not client.events.isNil

proc isCurrent*(client: AgentSessionClient, generation: uint64): bool =
  ## Ignore results that were queued before a refresh or a change of session.
  client.isOpen() and generation == client.generation

proc cancelReads*(client: var AgentSessionClient) =
  inc client.generation
  if not client.control.isNil:
    client.control[].cancelled.store(true, moRelease)
    client.control = default(SharedPtr[AgentRequestControl])

proc requestControl(client: var AgentSessionClient): SharedPtr[AgentRequestControl] =
  if client.control.isNil:
    client.control = newSharedPtr(AgentRequestControl)
    client.control[].cancelled.store(false, moRelaxed)
  client.control

proc requestSessions*(client: var AgentSessionClient, query: SessionQuery) =
  ## Supersede any pending read and return the selected chat via sessionsFinished.
  client.cancelReads()
  if not client.remote.isNil:
    client.remote.send(
      %*{
        "method": "agents.list", "query": toJson(query), "generation": client.generation
      }
    )
    return
  let control = client.requestControl()
  emit client.events.readSessions(query, client.generation, control)

proc checkForChanges*(
    client: var AgentSessionClient, query: SessionQuery, listingGeneration: uint64
) =
  ## Compare against the last accepted sessionsFinished listing. Cancelling
  ## outstanding requests can advance the client generation independently.
  if not client.remote.isNil:
    client.remote.send(
      %*{
        "method": "agents.check",
        "query": toJson(query),
        "generation": client.generation,
      }
    )
    return
  let control = client.requestControl()
  emit client.events.checkTranscripts(
    query, listingGeneration, client.generation, control
  )

proc recordTurn*(
    client: AgentSessionClient,
    chat: AgentKey,
    turnId: string,
    diff: TurnDiff,
    prompt: string,
    started, finished: Time,
) =
  ## Keep a finished runner turn's diff, the final `ChatUpdate.diff`, so
  ## that later transcript reads still show it. `prompt` and the times
  ## identify ACP turns in the transcript.
  if client.remote.isNil and client.isOpen() and chat.id.len > 0 and turnId.len > 0:
    emit client.events.recordTurn(chat, turnId, diff, prompt, started, finished)

var nextChatRunner: int

proc openChatRunner*(client: AgentSessionClient): AgentChatRunner =
  ## Start a runner for one conversation on the shared worker pool. Connect
  ## to `chatProgress` on `events` before sending requests.
  if not client.remote.isNil:
    inc client.remote.lastHandle
    return AgentChatRunner(id: client.remote.lastHandle, remote: client.remote)
  inc nextChatRunner
  var worker = ChatWorker(id: nextChatRunner)
  result.id = nextChatRunner
  result.programs = client.programs
  result.events = worker.moveToThread(backgroundWorkerPool())
  connectThreaded(result.events, driveChat, result.events, driveChat)

func isOpen*(runner: AgentChatRunner): bool =
  not runner.remote.isNil or not runner.events.isNil

proc sendPrompt*(
    runner: AgentChatRunner,
    query: SessionQuery,
    session: AgentKey,
    prompt: string,
    action = chatStart,
    turnId = "",
    settings = TurnSettings(),
    cwd = "",
) =
  ## An empty session ID starts a new conversation with the selected provider
  ## in the query's project. A continued chat runs in `cwd`, the directory it
  ## was started in, while that still exists.
  if not runner.remote.isNil:
    runner.remote.send(
      %*{
        "method": "agents.send",
        "id": runner.id,
        "query": toJson(query),
        "session": toJson(session),
        "prompt": prompt,
        "action": ord(action),
        "turn": turnId,
        "settings": toJson(settings),
        "cwd": cwd,
      }
    )
    return
  let request = ChatRequest(
    action: action,
    external: action != chatStart,
    turnId: turnId,
    settings: settings,
    provider: session.provider,
    sessionId: session.id,
    prompt: prompt,
    program: runner.programs[session.provider],
    project: (if session.id.len > 0 and dirExists(cwd): cwd else: query.project),
    directory: (
      if session.provider == apClaude: query.claudeDirectory else: query.codexDirectory
    ),
  )
  emit runner.events.driveChat(request)

proc pollChat*(
    runner: AgentChatRunner,
    action = chatPoll,
    prompt = "",
    approval = "",
    decision = adDeny,
) =
  ## Request the next bounded pass after receiving chatProgress. Use
  ## `chatApprove` to answer `approval`, an ID from `ChatUpdate.approvals`.
  ## Keep polling while `ChatUpdate.background` is set.
  if not runner.remote.isNil:
    if action != chatPoll:
      runner.remote.send(
        %*{
          "method": "agents.control",
          "id": runner.id,
          "action": ord(action),
          "prompt": prompt,
          "approval": approval,
          "decision": ord(decision),
        }
      )
    return
  emit runner.events.driveChat(
    ChatRequest(action: action, prompt: prompt, approval: approval, decision: decision)
  )

proc close*(runner: var AgentChatRunner) =
  ## End the conversation's client process, including background work.
  ## Disconnect your `chatProgress` receiver first.
  if not runner.isOpen():
    return
  runner.pollChat(chatClose)
  if not runner.remote.isNil:
    runner.remote = nil
    return
  runner.events.disconnect(driveChat, runner.events)
  runner.events = nil

proc requestCatalog*(
    client: AgentSessionClient, query: SessionQuery, provider: AgentProvider
) =
  ## Ask the installed client for its models and defaults. The result arrives
  ## through `catalogChanged` on `client.catalogs`.
  if not client.remote.isNil:
    client.remote.send(
      %*{"method": "agents.catalog", "provider": ord(provider), "query": toJson(query)}
    )
    return
  emit client.catalogs.loadCatalog(
    provider,
    client.programs[provider],
    query.project,
    (if provider == apClaude: query.claudeDirectory else: query.codexDirectory),
  )

proc requestRateLimits*(client: AgentSessionClient, codexDirectory: string) =
  ## Read the capacity Codex last recorded in its rollouts. The result arrives
  ## through `rateLimitsRead` on `client.catalogs`. Claude Code reports its
  ## capacity only during a turn, through `ChatUpdate.rateLimits`.
  if not client.remote.isNil:
    client.remote.send(%*{"method": "agents.limits", "directory": codexDirectory})
    return
  emit client.catalogs.readRateLimits(codexDirectory)

proc close*(client: var AgentSessionClient) =
  if not client.remote.isNil:
    client.remote.close()
    return
  if not client.isOpen():
    return
  client.cancelReads()
  client.events.disconnect(recordTurn, client.events)
  client.events.disconnect(readSessions, client.events)
  client.events.disconnect(checkTranscripts, client.events)
  client.catalogs.disconnect(loadCatalog, client.catalogs)
  client.catalogs.disconnect(readRateLimits, client.catalogs)
  client.events = nil
  client.catalogs = nil
