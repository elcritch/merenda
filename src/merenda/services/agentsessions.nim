## Local Claude Code and Codex sessions, independent of Kosmo and NimKit.
## Use the synchronous readers for offline parsing. Interactive clients connect
## to the signals on `events` and leave file and process I/O to the pool.
import std/[atomics, os]
import sigils/[core, threadProxies, threads]
import threading/smartptrs
import ../foundation/backgroundworkers
import ./agentsessions/[sessions, livechat, models, turns, catalogs]
export sessions, models, ChatAction, ChatUpdate, hasChanges, applyChatUpdate

type
  AgentRequestControl = object
    cancelled: Atomic[bool]

  SessionWorker* = ref object of AgentActor
    store: SessionStore
    stamps: seq[AgentFileStamp]
    stampGeneration: uint64
    turn: LiveTurn
    tracker: TurnTracker

  CatalogWorker* = ref object of AgentActor
    ## Probes run separately so that a slow client start never delays a chat.

  AgentSessionClient* = object
    events*: AgentProxy[SessionWorker]
    catalogs*: AgentProxy[CatalogWorker]
    control: SharedPtr[AgentRequestControl]
    generation: uint64
    programs: array[AgentProvider, string]

proc driveChat(worker: AgentProxy[SessionWorker], request: ChatRequest) {.signal.}

proc chatProgress*(worker: SessionWorker, update: ChatUpdate) {.signal.}

proc driveChat(worker: SessionWorker, request: ChatRequest) {.slot.} =
  if request.action == chatStart:
    worker.tracker.beginTurn(request)
  var update = worker.turn.advance(request)
  if request.action != chatClose:
    worker.tracker.progress(update)
  emit worker.chatProgress(update)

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
      worker.tracker.observe(query.project, session, query.workingClaude)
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
  ## Own one serialized session store and live turn on the shared worker pool.
  startLocalThreadDefault()
  var worker = SessionWorker()
  var catalogs = CatalogWorker()
  result.programs = programs
  result.events = worker.moveToThread(backgroundWorkerPool())
  result.catalogs = catalogs.moveToThread(backgroundWorkerPool())
  connectThreaded(result.events, driveChat, result.events, driveChat)
  connectThreaded(result.events, readSessions, result.events, readSessions)
  connectThreaded(result.events, checkTranscripts, result.events, checkTranscripts)
  connectThreaded(result.catalogs, loadCatalog, result.catalogs, loadCatalog)

func isOpen*(client: AgentSessionClient): bool =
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
  let control = client.requestControl()
  emit client.events.readSessions(query, client.generation, control)

proc checkForChanges*(
    client: var AgentSessionClient, query: SessionQuery, listingGeneration: uint64
) =
  ## Compare against the last accepted sessionsFinished listing. Cancelling
  ## outstanding requests can advance the client generation independently.
  let control = client.requestControl()
  emit client.events.checkTranscripts(
    query, listingGeneration, client.generation, control
  )

proc sendPrompt*(
    client: var AgentSessionClient,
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
  client.cancelReads()
  let request = ChatRequest(
    action: action,
    external: action != chatStart,
    turnId: turnId,
    settings: settings,
    provider: session.provider,
    sessionId: session.id,
    prompt: prompt,
    program: client.programs[session.provider],
    project: (if session.id.len > 0 and dirExists(cwd): cwd else: query.project),
    directory: (
      if session.provider == apClaude: query.claudeDirectory else: query.codexDirectory
    ),
  )
  emit client.events.driveChat(request)

proc pollChat*(
    client: AgentSessionClient,
    action = chatPoll,
    prompt = "",
    approval = "",
    decision = adDeny,
) =
  ## Request the next bounded pass after receiving chatProgress. Use
  ## `chatApprove` to answer `approval`, an ID from `ChatUpdate.approvals`.
  emit client.events.driveChat(
    ChatRequest(action: action, prompt: prompt, approval: approval, decision: decision)
  )

proc requestCatalog*(
    client: AgentSessionClient, query: SessionQuery, provider: AgentProvider
) =
  ## Ask the installed client for its models and defaults. The result arrives
  ## through `catalogChanged` on `client.catalogs`.
  emit client.catalogs.loadCatalog(
    provider,
    client.programs[provider],
    query.project,
    (if provider == apClaude: query.claudeDirectory else: query.codexDirectory),
  )

proc close*(client: var AgentSessionClient) =
  if not client.isOpen():
    return
  client.pollChat(chatClose)
  client.cancelReads()
  client.events.disconnect(driveChat, client.events)
  client.events.disconnect(readSessions, client.events)
  client.events.disconnect(checkTranscripts, client.events)
  client.catalogs.disconnect(loadCatalog, client.catalogs)
  client.events = nil
  client.catalogs = nil
