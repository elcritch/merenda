## Shared session viewer. Its actor owns all transcript I/O and mutable caches.

import std/[atomics, monotimes, options, os, sets, strutils, tables, times]
import sigils/[core, threadProxies, threads]
import threading/smartptrs
import merenda/nimkit/core as nimkitCore
import merenda/nimkit/tables as nimkitTables
import merenda/nimkit/[containers, drawing, themes]
import
  merenda/nimkit/
    [accessibility, app, controls, mainthread, responder, text, view, viewgeometry]
import ../foundation/backgroundworkers
import ../services/agentsessions/[sessions, livechat]
import ./readerpresentation
import ./themetargets
import ./scrolling
import ./panehost
import ../foundation/backrefs

import
  ./[
    chatdocument, chatlist, github, githubviewer, viewerbuttons, viewersearch,
    vscodegrammars,
  ]

export sessions, chatdocument, chatlist

const
  KosmoAgentTabIdentifier* = "kosmo.agent"
  KosmoAgentDiffTabIdentifier* = "kosmo.agentDiff"
  AgentPollInterval = initDuration(seconds = 1)
  AgentRefreshDebounceInterval = initDuration(milliseconds = 150)
  ChatSidebarMinimumWidth = 740.0'f32

type
  ChatScroll = enum
    csKeep
    csStart
    csEnd

  AgentRequestControl = object
    cancelled: Atomic[bool]

  AgentWorker = ref object of AgentActor
    store: SessionStore
    turn: LiveTurn
    loadedGrammars: bool

  AgentLinkDelegate = ref object of DynamicAgent
    panel: BackRef[KosmoAgentPanel]

  AgentDiffHandler* = proc(title, rootPath, patch: string): bool {.closure.}
    ## Show a unified diff produced by agent edits.

  AgentOpenFileHandler* = proc(path: string): bool {.closure.}

  AgentKeyEquivalentHandler* = proc(event: KeyEvent): bool {.closure.}

  KosmoAgentPanel* = ref object of View
    markdownView*: MarkdownView
    composer*: TextEditor
    newChatButton*: PopupMenuButton
    sendButton*: Button
    composerLabel: Label
    programs: array[AgentProvider, string]
    sending*, stopping, pumping, composingNew, awaitingTranscript: bool
    liveStatus*: string
    drafts: Table[AgentKey, string]
    sessionButton*: PopupMenuButton
    chatList*: ChatList
    chatFilter*: TextField
    latestButton*: Button
    olderButton: Button
    hasOlder: bool
    pages: seq[ChatPage]
    page: int
    expanded: OpenCommands
    groups: HashSet[string]
    revealLink: string
    nextRequest: uint64
    pendingScroll: ChatScroll
    savedOffset: Point
    scrollVersion: uint64
    refreshButton*: Button
    statusLabel: Label
    search: KosmoViewerSearch
    worker: AgentProxy[AgentWorker]
    control: SharedPtr[AgentRequestControl]
    projectPath*: string
    query: SessionQuery
    filterButton*: PopupMenuButton
    sessions*: seq[AgentSessionSummary]
    session*: AgentSession
    statuses: Table[AgentKey, AgentSessionStatus]
    generation: uint64
    loading*: bool
    closed*: bool
    hasSnapshot: bool
    refreshPending: bool
    checking: bool ## A worker is comparing transcript stamps.
    refreshDeadline, nextPoll: MonoTime
    transcriptStamps: seq[AgentFileStamp]
    diffHandler: AgentDiffHandler
    openFileHandler: AgentOpenFileHandler
    keyEquivalentHandler: AgentKeyEquivalentHandler
    pendingSearchRange: Option[TextRange]

proc refresh*(panel: KosmoAgentPanel)

proc driveChat(
  worker: AgentProxy[AgentWorker], request: ChatRequest, stop: bool
) {.signal.}

proc chatProgress(worker: AgentWorker, update: ChatUpdate) {.signal.}

proc driveChat(worker: AgentWorker, request: ChatRequest, stop: bool) {.slot.} =
  let update = worker.turn.advance(request, stop)
  emit worker.chatProgress(update)

proc readSessions(
  worker: AgentProxy[AgentWorker],
  query: SessionQuery,
  generation: uint64,
  control: SharedPtr[AgentRequestControl],
) {.signal.}

proc grammarsLoaded(worker: AgentWorker, sources: seq[MatterGrammarSource]) {.signal.}

proc grammarsLoaded(
    panel: KosmoAgentPanel, sources: seq[MatterGrammarSource]
) {.slot.} =
  if not panel.closed:
    panel.markdownView.matterGrammarSources = sources

proc sessionsFinished(
  worker: AgentWorker,
  project: string,
  sessions: seq[AgentSessionSummary],
  session: AgentSession,
  stamps: seq[AgentFileStamp],
  generation: uint64,
) {.signal.}

proc checkTranscripts(
  worker: AgentProxy[AgentWorker],
  query: SessionQuery,
  stamps: seq[AgentFileStamp],
  generation: uint64,
  control: SharedPtr[AgentRequestControl],
) {.signal.}

proc transcriptsChecked(
  worker: AgentWorker, changed: bool, generation: uint64
) {.signal.}

proc checkTranscripts(
    worker: AgentWorker,
    query: SessionQuery,
    stamps: seq[AgentFileStamp],
    generation: uint64,
    control: SharedPtr[AgentRequestControl],
) {.slot.} =
  ## Compare file metadata off the UI thread; a project can hold many sessions.
  if control[].cancelled.load(moAcquire):
    return
  var changed: bool
  try:
    changed = worker.store.stamps(query) != stamps
  except CatchableError:
    changed = true
  if not control[].cancelled.load(moAcquire):
    emit worker.transcriptsChecked(changed, generation)

proc readSessions(
    worker: AgentWorker,
    query: SessionQuery,
    generation: uint64,
    control: SharedPtr[AgentRequestControl],
) {.slot.} =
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
  if not worker.loadedGrammars:
    worker.loadedGrammars = true
    try:
      emit worker.grammarsLoaded(installedVscodeGrammars().viewerGrammarSources())
    except CatchableError:
      discard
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
  except CatchableError as error:
    session.path = query.selected.path
    session.errorMessage = error.msg
  if not control[].cancelled.load(moAcquire):
    emit worker.sessionsFinished(query.project, sessions, session, stamps, generation)

func sessionStatus(panel: KosmoAgentPanel): AgentSessionStatus =
  panel.statuses.getOrDefault(panel.session.key)

func tabTitle*(panel: KosmoAgentPanel): string =
  ## The document title, including the displayed session's live activity.
  let name = (
    if panel.session.id.len == 0 and not panel.composingNew and not panel.sending:
    "Agents"
    elif panel.session.provider == apClaude: "Claude"
    else: "Codex"
  )
  result = name & " · " & panel.projectPath.lastPathPart()
  let activity = panel.sessionStatus().activity
  if panel.sending:
    result.add " · Working"
  elif activity in {caWorking, caWaiting}:
    result.add " · " & activity.activityTitle()

proc readCommand(
  worker: AgentProxy[AgentWorker],
  provider: AgentProvider,
  path, key: string,
  command: ChatCommand,
  request: uint64,
) {.signal.}

proc commandFinished(
  worker: AgentWorker, key: string, request: uint64, details: CommandDetails
) {.signal.}

proc readCommand(
    worker: AgentWorker,
    provider: AgentProvider,
    path, key: string,
    command: ChatCommand,
    request: uint64,
) {.slot.} =
  let details = readCommandDetails(provider, path, command)
  emit worker.commandFinished(key, request, details)

proc currentPage(panel: KosmoAgentPanel): int =
  if panel.page < 0:
    panel.pages.high
  else:
    min(panel.page, panel.pages.high)

proc updateHistory(panel: KosmoAgentPanel) =
  panel.chatList.updateChats(
    panel.sessions, panel.chatFilter.stringValue, panel.session.key
  )

proc chooseChat(panel: KosmoAgentPanel, selected: AgentSessionSummary) =
  if panel.closed or panel.sending:
    return
  panel.composingNew = false
  panel.liveStatus = ""
  panel.awaitingTranscript = false
  panel.query.selected = selected
  panel.refresh()

proc filterChanged(panel: KosmoAgentPanel, sender: DynamicAgent) {.slot.} =
  if not panel.closed:
    panel.updateHistory()

proc chatSelected(panel: KosmoAgentPanel, sender: DynamicAgent) {.slot.} =
  let list = panel.chatList
  let index = TableView(list).selectedIndex
  if not list.updating and index in 0 ..< list.entries.len:
    panel.chooseChat(list.entries[index])

const SendShortcut = (when defined(macosx): "⌘Return" else: "Ctrl+Enter")

proc currentSummary(panel: KosmoAgentPanel): AgentSessionSummary =
  AgentSessionSummary(
    provider: panel.session.provider,
    id: panel.session.id,
    path: panel.session.path,
    title: panel.session.title,
  )

proc canSend(panel: KosmoAgentPanel): bool =
  not panel.worker.isNil and not panel.closed and not panel.sending and not panel.loading and
    panel.session.errorMessage.len == 0 and
    (panel.session.path.len == 0 or panel.session.id.len > 0) and
    panel.composer.stringValue().strip().len > 0

proc composerChanged(panel: KosmoAgentPanel, sender: DynamicAgent) {.slot.} =
  if panel.closed or panel.sending:
    return
  panel.sendButton.enabled = panel.canSend()
  # A newer transcript must not redirect a draft to a different conversation.
  if panel.composer.stringValue().len > 0 and not panel.loading and
      panel.query.selected.id.len == 0:
    if panel.session.id.len > 0:
      panel.query.selected = panel.currentSummary()
    else:
      panel.composingNew = true

proc syncControls(panel: KosmoAgentPanel) =
  let available = not panel.closed and not panel.sending
  panel.chatList.enabled = available
  panel.newChatButton.enabled =
    available and not panel.loading and not panel.worker.isNil
  panel.composer.editable =
    available and not panel.worker.isNil and (not panel.loading or panel.hasSnapshot)
  panel.sendButton.title = (if panel.sending: "Stop" else: "Send")
  panel.sendButton.enabled =
    (if panel.sending: not panel.stopping and not panel.closed
    else: panel.canSend())
  panel.composerLabel.text = (
    if panel.liveStatus.len > 0: panel.liveStatus
    else: "Message " & $panel.session.provider & "  ·  " & SendShortcut & " to send"
  )
  panel.composerLabel.toolTip = panel.composerLabel.text
  panel.olderButton.enabled = available and not panel.loading
  panel.latestButton.enabled = not panel.closed and panel.pages.len > 0
  panel.refreshButton.enabled = available and not panel.loading
  panel.filterButton.enabled = available
  for index, item in panel.filterButton.menu().items():
    item.state = (if index == ord(panel.query.filter): bsOn else: bsOff)
  panel.sessionButton.enabled =
    available and (panel.sessions.len > 0 or panel.query.selected.id.len > 0)
  panel.sessionButton.title =
    if panel.session.id.len == 0:
      (
        if panel.composingNew or panel.sending:
        "New " & $panel.session.provider & " chat"
        else: "No chats"
      )
    elif panel.session.title.len > 0:
      $panel.session.provider & " · " & panel.session.title
    else:
      $panel.session.provider & " · " & panel.session.id
  let status = panel.sessionStatus()
  panel.statusLabel.text =
    (if panel.sending: "Working" else: status.activity.activityTitle())
  panel.statusLabel.toolTip = status.detail
  panel.needsLayout = true

proc revealAction(view: MarkdownView, link: string) =
  # Keep the header and the first few lines of its details together.
  for run in view.textStorage().runs:
    if run.attributes.link == link:
      let scroll = view.scrollView()
      let anchor = view.textView().characterRect(int(run.range.location))
      let height = min(scroll.viewportSize().height, anchor.size.height * 10)
      discard scroll.scrollRectToVisible(rect(anchor.minX, anchor.minY, 1, height))
      break

proc documentReady(panel: KosmoAgentPanel) {.slot.} =
  # Wait for the text view to resize to the final attributed layout.
  let weak = panel.unsafeWeakRef()
  let version = panel.scrollVersion
  scheduleMainThreadWork(
    proc(): bool =
      if weak.isNil or weak[].closed or weak[].scrollVersion != version:
        return
      let view = weak[].markdownView
      view.layoutSubtreeIfNeeded()
      if view.isMarkdownLayoutPending():
        return true
      let scroll = view.scrollView()
      case weak[].pendingScroll
      of csKeep:
        scroll.scrollTo(weak[].savedOffset)
        if weak[].revealLink.len > 0:
          view.revealAction(weak[].revealLink)
      of csStart:
        scroll.scrollTo(initPoint(0, 0))
      of csEnd:
        scroll.scrollTo(initPoint(0, scroll.maximumContentOffset().y))
      weak[].pendingScroll = csKeep
      weak[].savedOffset = scroll.contentOffset()
  )

proc render(panel: KosmoAgentPanel, scroll: ChatScroll = csKeep, reveal = "") =
  let source =
    if panel.session.prompts.len == 0 and panel.session.path.len == 0 and
        panel.session.errorMessage.len == 0:
      if panel.loading:
        "Loading chats…"
      else:
        "**New " & $panel.session.provider &
          " chat**\n\nSend a message below to work in " &
          panel.projectPath.markdownCode() & ". Choose **New chat** to switch agents."
    else:
      let root =
        (if panel.session.cwd.len > 0: panel.session.cwd else: panel.projectPath)
      panel.session.chatMarkdown(
        root, panel.pages, panel.currentPage(), panel.expanded, panel.groups
      )
  panel.syncControls()
  if panel.markdownView.markdown() == source:
    return
  inc panel.scrollVersion
  panel.pendingScroll = scroll
  panel.revealLink = reveal
  panel.savedOffset = panel.markdownView.scrollView().contentOffset()
  panel.markdownView.updateMarkdown(source)

proc showPage(panel: KosmoAgentPanel, page: int) =
  panel.page = (if page >= panel.pages.high: -1
  else: max(page, 0))
  panel.groups.clear()
  panel.expanded.clear()
  panel.render(csStart)

proc jumpToLatest(panel: KosmoAgentPanel) =
  if panel.page < 0:
    let scroll = panel.markdownView.scrollView()
    scroll.scrollTo(initPoint(0, scroll.maximumContentOffset().y))
  else:
    panel.page = -1
    panel.groups.clear()
    panel.expanded.clear()
    panel.render(csEnd)

proc commandFinished(
    panel: KosmoAgentPanel, key: string, request: uint64, details: CommandDetails
) {.slot.} =
  if panel.closed or key notin panel.expanded or panel.expanded[key].request != request:
    return
  panel.expanded[key].pending = false
  panel.expanded[key].details = details
  panel.render(reveal = AgentCommandLinkPrefix & key)

proc loadCommand(panel: KosmoAgentPanel, key: string, command: ChatCommand) =
  inc panel.nextRequest
  panel.expanded[key] =
    ExpandedCommand(request: panel.nextRequest, command: command, pending: true)
  emit panel.worker.readCommand(
    panel.session.provider, panel.session.path, key, command, panel.nextRequest
  )

proc toggleGroup(panel: KosmoAgentPanel, key: string): bool =
  if panel.pages.len == 0:
    return
  let page {.cursor.} = panel.pages[panel.currentPage()]
  for index, pos in page:
    if pos.groupSize > 0 and pos.commandKey() == key:
      if key in panel.groups:
        panel.groups.excl key
        for child in index ..< index + pos.groupSize:
          panel.expanded.del(page[child].commandKey())
        panel.render()
      else:
        panel.groups.incl key
        panel.render(reveal = AgentGroupLinkPrefix & key)
      return true

proc toggleCommand(panel: KosmoAgentPanel, key: string): bool =
  if panel.worker.isNil or panel.pages.len == 0:
    return
  if key in panel.expanded:
    panel.expanded.del(key)
    panel.render()
    return true
  for pos in panel.pages[panel.currentPage()]:
    if pos.item < 0 or pos.commandKey() != key:
      continue
    let item {.cursor.} = panel.session.prompts[pos.prompt].items[pos.item]
    if item.kind != ciCommand:
      return
    if panel.expanded.len >= MaxExpandedCommands:
      var first: string
      for id in panel.expanded.keys:
        first = id
        break
      panel.expanded.del(first)
    panel.loadCommand(key, item.command)
    panel.render()
    return true

proc newSessionItem(
    panel: KosmoAgentPanel, title: string, selected: AgentSessionSummary
): MenuItem =
  let action = actionSelector(sig"kosmo.selectAgentSession")
  result = newMenuItem(title, action)
  result.validates = false
  result.target = newActionTarget(action, panel, selected) do(
    panel: KosmoAgentPanel, selected: AgentSessionSummary, sender: DynamicAgent
  ):
    if not panel.closed:
      panel.chooseChat(selected)

proc rebuildSessionMenu(panel: KosmoAgentPanel) =
  let menu = panel.sessionButton.menu()
  menu.clear()
  let latest = newSessionItem(panel, "Follow latest chat", AgentSessionSummary())
  if panel.query.selected.id.len == 0 and not panel.composingNew:
    latest.state = bsOn
  discard menu.add(latest)
  if panel.hasOlder:
    let older = newMenuItem(panel.olderButton.title, panel.olderButton.action)
    older.validates = false
    older.target = panel.olderButton.target
    discard menu.add(older)
  for summary in panel.sessions:
    let title =
      (if summary.title.len > 0: summary.title else: summary.id) & " — " &
      summary.modified.local().format("MMM d, HH:mm")
    let item = newSessionItem(panel, ($summary.provider & " · " & title), summary)
    if panel.query.selected.key == summary.key:
      item.state = bsOn
    discard menu.add(item)

proc updateListing(
    panel: KosmoAgentPanel,
    sessions: seq[AgentSessionSummary],
    stamps: seq[AgentFileStamp],
) =
  panel.sessions = sessions
  panel.hasOlder = sessions.len > panel.query.limit
  if panel.hasOlder:
    panel.sessions.setLen(panel.query.limit)
  panel.transcriptStamps = stamps

proc syncComposerStyle(editor: TextEditor, restored = false) =
  # Use Kosmo's native input colors even if the Markdown reader has a different
  # theme. Assigning stringValue to restore a draft resets its storage attributes.
  let
    style =
      editor.effectiveAppearance().resolveTextFieldStyle(controlStyle(srTextField)).text
    current = editor.typingAttributes()
  if not restored and current.foregroundColor == style.color and
      current.fontSize == style.fontSize and current.fontName == style.fontName:
    return
  editor.textColor = style.color
  editor.textView().setTextStyleOverride(style)
  let length = editor.textStorage().len
  if length > 0:
    editor.setAttributes(initTextRange(0, length), editor.typingAttributes())

proc restoreDraft(editor: TextEditor, draft: string) =
  editor.stringValue = draft
  editor.syncComposerStyle(restored = true)

proc displayChat(panel: KosmoAgentPanel, session: AgentSession) =
  let sameSession = panel.hasSnapshot and panel.session.key == session.key
  let scroll = panel.markdownView.scrollView()
  let atEnd = scroll.maximumContentOffset().y - scroll.contentOffset().y < 6
  let oldPage = panel.currentPage()
  if not sameSession:
    panel.groups.clear()
    panel.expanded.clear()
    panel.page = -1
    let draft = panel.composer.stringValue()
    if draft.len > 0:
      panel.drafts[panel.session.key] = draft
    else:
      panel.drafts.del(panel.session.key)
  panel.session = session
  if not sameSession:
    panel.composer.restoreDraft(panel.drafts.getOrDefault(panel.session.key))
  panel.hasSnapshot = true
  panel.rebuildSessionMenu()
  panel.updateHistory()
  panel.pages = session.chatPages()
  if sameSession and panel.page < 0 and not atEnd and oldPage >= 0 and
      oldPage < panel.pages.high:
    panel.page = oldPage
  if panel.page >= panel.pages.high:
    panel.page = -1
  if panel.expanded.len > 0:
    var retained: OpenCommands
    if panel.pages.len > 0:
      for pos in panel.pages[panel.currentPage()]:
        if pos.item < 0:
          continue
        let key = pos.commandKey()
        if key notin panel.expanded:
          continue
        let item {.cursor.} = session.prompts[pos.prompt].items[pos.item]
        if item.kind == ciCommand and item.command.id == panel.expanded[key].command.id:
          if item.command != panel.expanded[key].command:
            panel.loadCommand(key, item.command)
          retained[key] = panel.expanded[key]
    panel.expanded = move retained
  let follow =
    not sameSession or (panel.page < 0 and atEnd and not panel.search.searchVisible())
  panel.render((if follow: csEnd else: csKeep))

proc applySessions*(
    panel: KosmoAgentPanel,
    sessions: seq[AgentSessionSummary],
    session: AgentSession,
    stamps: seq[AgentFileStamp] = @[],
) =
  ## Show a session listing and one parsed session, including test fixtures.
  ## `stamps` describe the files as they were before they were read.
  if panel.isNil or panel.closed:
    return
  panel.updateListing(sessions, stamps)
  if session.id.len == 0 and session.path.len == 0 and session.errorMessage.len == 0 and
      session.prompts.len == 0:
    let provider = (if panel.query.filter == afClaude: apClaude else: apCodex)
    panel.displayChat(AgentSession(provider: provider))
  else:
    panel.displayChat(session)

proc sessionsFinished(
    panel: KosmoAgentPanel,
    project: string,
    sessions: seq[AgentSessionSummary],
    session: AgentSession,
    stamps: seq[AgentFileStamp],
    generation: uint64,
) {.slot.} =
  if not panel.closed and generation == panel.generation:
    panel.loading = false
    panel.query.project = project
    panel.projectPath = project
    # Keep the live reply until the client's transcript catches up. A new
    # session may have a thread ID before it has a discoverable file.
    if panel.composingNew or (
      panel.awaitingTranscript and (
        session.key != panel.session.key or
        session.prompts.len < panel.session.prompts.len or
        (panel.session.prompts[^1].items.len > 0 and session.prompts[^1].items.len == 0)
      )
    ):
      panel.updateListing(sessions, stamps)
      panel.rebuildSessionMenu()
      panel.updateHistory()
      panel.syncControls()
    else:
      panel.awaitingTranscript = false
      if panel.query.selected.id.len > 0 and session.key == panel.query.selected.key:
        panel.query.selected.path = session.path
      panel.applySessions(sessions, session, stamps)
    if panel.refreshPending and getMonoTime() >= panel.refreshDeadline:
      panel.refresh()

proc refresh*(panel: KosmoAgentPanel) =
  ## Re-read the project's sessions and the displayed transcript.
  if panel.isNil or panel.closed or panel.worker.isNil or panel.sending:
    return
  if not panel.control.isNil:
    panel.control[].cancelled.store(true, moRelease)
  panel.control = newSharedPtr(AgentRequestControl)
  panel.control[].cancelled.store(false, moRelaxed)
  inc panel.generation
  panel.refreshPending = false
  panel.checking = false
  panel.loading = true
  panel.nextPoll = getMonoTime() + AgentPollInterval
  panel.syncControls()
  emit panel.worker.readSessions(panel.query, panel.generation, panel.control)

proc scheduleRefresh*(panel: KosmoAgentPanel) =
  ## Coalesce transcript changes into one read.
  if panel.isNil or panel.closed or panel.sending:
    return
  panel.refreshPending = true
  panel.refreshDeadline = getMonoTime() + AgentRefreshDebounceInterval

proc transcriptsChecked(
    panel: KosmoAgentPanel, changed: bool, generation: uint64
) {.slot.} =
  if panel.closed or generation != panel.generation:
    return
  panel.checking = false
  panel.nextPoll = getMonoTime() + AgentPollInterval
  if changed and not panel.refreshPending:
    panel.refreshPending = true
    panel.refreshDeadline = getMonoTime()

proc pollTranscripts*(panel: KosmoAgentPanel): bool {.discardable.} =
  ## Refresh after a pending change, and periodically ask the worker whether
  ## the transcripts changed on disk. At most one check is in flight.
  if panel.isNil or panel.closed or panel.worker.isNil or panel.loading:
    return
  if panel.sending:
    if not panel.pumping and not panel.stopping:
      panel.pumping = true
      emit panel.worker.driveChat(ChatRequest(), false)
    return
  let now = getMonoTime()
  if panel.refreshPending and now >= panel.refreshDeadline:
    panel.refresh()
    return true
  if not panel.refreshPending and not panel.checking and now >= panel.nextPoll:
    panel.checking = true
    emit panel.worker.checkTranscripts(
      panel.query, panel.transcriptStamps, panel.generation, panel.control
    )

proc handleHookEvent*(panel: KosmoAgentPanel, event: AgentHookEvent): bool =
  ## Record a hook event for this project's sessions. Returns whether the
  ## event belongs to this panel's project.
  if panel.isNil or panel.closed or not panel.query.matches(event):
    return
  result = true
  let key: AgentKey = (event.provider, event.sessionId)
  if event.sessionId.len > 0:
    var status = panel.statuses.getOrDefault(key)
    status.applyHookEvent(event)
    panel.statuses[key] = status
  if event.name in
      ["UserPromptSubmit", "Stop", "Interrupt", "SessionStart", "SessionEnd"] or
      event.changesFiles() or key != panel.session.key:
    panel.scheduleRefresh()
  elif key == panel.session.key:
    panel.syncControls()

proc findEdit(panel: KosmoAgentPanel, editId: string): Option[AgentEdit] =
  for prompt in panel.session.prompts:
    for edit in prompt.edits:
      if edit.editId == editId:
        return some(edit)

proc showDiff(panel: KosmoAgentPanel, title, patch: string): bool =
  if patch.len == 0 or panel.diffHandler.isNil:
    return
  let root = if panel.session.cwd.len > 0: panel.session.cwd else: panel.projectPath
  panel.diffHandler(title, root, patch)

proc openLink*(panel: KosmoAgentPanel, link: string): bool =
  ## Perform a `kosmo-agent:` link action.
  if panel.isNil or panel.closed:
    return
  if link.startsWith(AgentGroupLinkPrefix):
    return panel.toggleGroup(link[AgentGroupLinkPrefix.len .. ^1])
  elif link.startsWith(AgentCommandLinkPrefix):
    return panel.toggleCommand(link[AgentCommandLinkPrefix.len .. ^1])
  elif link == AgentEarlierLink and panel.currentPage() > 0:
    panel.showPage(panel.currentPage() - 1)
    return true
  elif link == AgentLaterLink and panel.currentPage() < panel.pages.high:
    panel.showPage(panel.currentPage() + 1)
    return true
  elif link == AgentLatestLink:
    panel.jumpToLatest()
    return true
  elif link.startsWith(AgentEditLinkPrefix):
    let edit = panel.findEdit(link[AgentEditLinkPrefix.len .. ^1])
    if edit.isSome:
      return panel.showDiff(edit.get.filePath.lastPathPart(), edit.get.patch)
  elif link.startsWith(AgentOpenLinkPrefix):
    let edit = panel.findEdit(link[AgentOpenLinkPrefix.len .. ^1])
    if edit.isSome and not panel.openFileHandler.isNil:
      return panel.openFileHandler(edit.get.filePath)
  elif link.startsWith(AgentPromptLinkPrefix):
    let id = link[AgentPromptLinkPrefix.len .. ^1]
    for prompt in panel.session.prompts:
      if prompt.id == id:
        return panel.showDiff("Prompt edits", prompt.edits.combinedPatch())
  elif link == AgentSessionLinkPrefix:
    var edits: seq[AgentEdit]
    for prompt in panel.session.prompts:
      edits.add prompt.edits
    return panel.showDiff("Session edits", edits.combinedPatch())

proc close*(panel: KosmoAgentPanel) {.slot.} =
  ## Cancel pending reads and stop delivering results to this panel.
  if panel.isNil or panel.closed:
    return
  if panel.sending and not panel.stopping:
    emit panel.worker.driveChat(ChatRequest(), true)
  panel.closed = true
  panel.sending = false
  panel.loading = false
  panel.refreshPending = false
  inc panel.generation
  if not panel.control.isNil:
    panel.control[].cancelled.store(true, moRelease)
  if not panel.worker.isNil:
    panel.worker.disconnect(chatProgress, panel)
    panel.worker.disconnect(driveChat, panel.worker)
    panel.worker.disconnect(commandFinished, panel)
    panel.worker.disconnect(readCommand, panel.worker)
    panel.worker.disconnect(grammarsLoaded, panel)
    panel.worker.disconnect(sessionsFinished, panel)
    panel.worker.disconnect(readSessions, panel.worker)
    panel.worker.disconnect(transcriptsChecked, panel)
    panel.worker.disconnect(checkTranscripts, panel.worker)
  panel.expanded.clear()
  panel.diffHandler = nil
  panel.openFileHandler = nil
  panel.keyEquivalentHandler = nil
  panel.syncControls()

proc waitForAgentSessions*(panel: KosmoAgentPanel, timeoutMilliseconds = 60_000): bool =
  ## Pump worker results and Markdown work until ready, for hosts without a loop.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while getMonoTime() < deadline:
    discard panel.pollTranscripts()
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    var commandsPending: bool
    for cmd in panel.expanded.values:
      commandsPending = commandsPending or cmd.pending
    if not commandsPending and not panel.sending and not panel.loading and
        not panel.refreshPending and not panel.markdownView.isMarkdownParsing() and
        not panel.markdownView.isMarkdownRendering() and
        not panel.markdownView.textView().layoutManager().isBackgroundLayoutPending():
      return true
    sleep(1)

proc `markdownStyle=`*(panel: KosmoAgentPanel, style: MarkdownStyle) =
  var chat = style.gitHubReaderStyle()
  # A reply heading must never fold the following turns or tool rows.
  chat.staticHeadings = true
  chat.headingColor = style.strongColor
  chat.mutedLinkPrefix = AgentLinkPrefix
  chat.mutedColor = style.textColor
  chat.mutedColor.a *= 0.78'f32
  chat.justifiesParagraphs = false
  chat.quoteColor = style.textColor
  chat.quoteBackgroundColor = style.linkColor
  chat.quoteBackgroundColor.a *= 0.11'f32
  chat.ruleColor = style.linkColor
  chat.ruleColor.a *= 0.6'f32
  chat.codeBlockStyle.outlineColor = style.textColor
  chat.codeBlockStyle.outlineColor.a *= 0.15'f32
  chat.codeBlockStyle.outlineWidth = 1
  chat.codeBlockStyle.cornerRadius = 8
  panel.markdownView.markdownStyle = chat

proc `diffHandler=`*(panel: KosmoAgentPanel, handler: AgentDiffHandler) =
  panel.diffHandler = handler

proc `openFileHandler=`*(panel: KosmoAgentPanel, handler: AgentOpenFileHandler) =
  panel.openFileHandler = handler

proc `keyEquivalentHandler=`*(
    panel: KosmoAgentPanel, handler: AgentKeyEquivalentHandler
) =
  panel.keyEquivalentHandler = handler

proc showSearch*(panel: KosmoAgentPanel): bool {.discardable.} =
  panel.search.showSearch()

proc searchMatchCount*(panel: KosmoAgentPanel): int =
  panel.search.searchMatchCount()

proc toggleToolbarFocus*(panel: KosmoAgentPanel, focused: Responder): bool =
  ## Toggle keyboard focus between the session content and the panel toolbar.
  if panel.isNil or panel.markdownView.isNil:
    return false
  let owner = panel.window()
  if not (owner of Window):
    return false
  let window = Window(owner)
  var first: Control
  for control in [
    Control(panel.filterButton), panel.chatFilter, panel.chatList, panel.olderButton,
    panel.sessionButton, panel.latestButton, panel.refreshButton, panel.newChatButton,
    panel.sendButton,
  ]:
    if not control.isNil and not control.hidden():
      if focused == Responder(control):
        return window.makeFirstResponder(panel.composer.textView())
      if control.enabled and first.isNil:
        first = control
  if not first.isNil:
    result = window.makeFirstResponder(first)

protocol AgentToolbarFocus of ToolbarFocusProtocol:
  method requestToolbarFocus(panel: KosmoAgentPanel, focused: Responder): Option[bool] =
    some(panel.toggleToolbarFocus(focused))

protocol AgentLinks of TextViewDelegateProtocol:
  method tvClickedLink(
      delegate: AgentLinkDelegate, textView: TextView, link: string, range: TextRange
  ): bool =
    if not delegate.panel.isNil and link.startsWith(AgentLinkPrefix):
      return delegate.panel{}.openLink(link)

proc parsingFinished(panel: KosmoAgentPanel, workerThreadId: int) {.slot.} =
  discard workerThreadId
  if not panel.closed:
    panel.search.refreshSearch()

proc searchLayoutFinished(
    panel: KosmoAgentPanel, snapshot: TextLayoutSnapshot
) {.slot.} =
  discard snapshot
  if panel.closed:
    return
  if panel.pendingSearchRange.isSome and panel.search.searchVisible():
    let range = panel.pendingSearchRange.get()
    if revealTextMatch(
      panel.markdownView.textView(), panel.markdownView.scrollView(), range
    ):
      panel.markdownView.selectMarkdownRange(range)
      panel.pendingSearchRange = none(TextRange)

protocol AgentLayout of ViewLayoutProtocol:
  method layoutSubviews(panel: KosmoAgentPanel) =
    let
      bounds = panel.bounds()
      inset = min(12.0'f32, bounds.size.width * 0.05'f32)
      gap = min(8.0'f32, bounds.size.width * 0.03'f32)
      availableWidth = max(bounds.size.width - inset * 2, 0)
      sidebarWidth = (
        if bounds.size.width >= ChatSidebarMinimumWidth:
        min(292.0'f32, bounds.size.width * 0.31'f32)
        else: 0.0'f32
      )
      statusWidth = min(panel.statusLabel.sizeThatFits().width, availableWidth * 0.19)
      refreshWidth = min(36.0'f32, availableWidth * 0.1)
      refreshX = bounds.size.width - inset - refreshWidth
      latestWidth = (if bounds.size.width >= 460: 72.0'f32 else: 0.0'f32)
      latestX = refreshX - gap - latestWidth
      statusX = latestX - gap - statusWidth
      filterWidth = min(125.0'f32, availableWidth * 0.26)
      sessionX = inset + filterWidth + gap
      sessionWidth = max(statusX - gap - sessionX, 0)
    panel.chatList.hidden = sidebarWidth == 0
    panel.chatFilter.hidden = sidebarWidth == 0
    panel.olderButton.hidden = sidebarWidth == 0 or not panel.hasOlder
    panel.latestButton.hidden = latestWidth == 0
    panel.filterButton.setFrameFromLayout(rect(inset, 8, filterWidth, 28))
    panel.sessionButton.setFrameFromLayout(rect(sessionX, 8, sessionWidth, 28))
    panel.statusLabel.setFrameFromLayout(rect(statusX, 8, statusWidth, 28))
    panel.latestButton.setFrameFromLayout(rect(latestX, 8, latestWidth, 28))
    panel.refreshButton.setFrameFromLayout(rect(refreshX, 8, refreshWidth, 28))
    if sidebarWidth > 0:
      panel.chatFilter.setFrameFromLayout(rect(inset, 50, sidebarWidth - 2 * inset, 28))
      let footer = (if panel.hasOlder: 44.0'f32 else: 0.0'f32)
      if panel.hasOlder:
        panel.olderButton.setFrameFromLayout(
          rect(inset, bounds.size.height - 36, sidebarWidth - inset * 2, 28)
        )
      panel.chatList.setFrameFromLayout(
        rect(0, 86, sidebarWidth, max(0.0'f32, bounds.size.height - 86 - footer))
      )
    let
      composerX = sidebarWidth + inset
      composerWidth = max(0.0'f32, availableWidth - sidebarWidth)
      sendWidth = min(74.0'f32, composerWidth * 0.25'f32)
      newWidth = min(114.0'f32, composerWidth * 0.42'f32)
      rowY = bounds.size.height - 38
      height = min(74.0'f32, max(32.0'f32, bounds.size.height * 0.12'f32))
      composerY = rowY - 6 - height
      labelWidth = max(0.0'f32, composerWidth - sendWidth - newWidth - 3 * gap)
    panel.composer.syncComposerStyle()
    panel.composer.setFrameFromLayout(rect(composerX, composerY, composerWidth, height))
    panel.newChatButton.setFrameFromLayout(rect(composerX, rowY, newWidth, 28))
    panel.composerLabel.hidden = labelWidth < 64
    panel.composerLabel.setFrameFromLayout(
      rect(composerX + newWidth + 2 * gap, rowY, labelWidth, 28)
    )
    panel.sendButton.setFrameFromLayout(
      rect(bounds.size.width - inset - sendWidth, rowY, sendWidth, 28)
    )
    panel.markdownView.setFrameFromLayout(
      rect(sidebarWidth, 44, bounds.size.width - sidebarWidth, max(composerY - 50, 0))
    )

protocol AgentReaderPresentation of KosmoReaderPresentationProtocol:
  method readerThemeTarget(panel: KosmoAgentPanel): Option[KosmoThemeTarget] =
    some(KosmoThemeTarget.Markdown)

  method applyReaderStyle(panel: KosmoAgentPanel, style: MarkdownStyle) =
    panel.markdownStyle = style

protocol AgentSearchHost of TextSearchHostProtocol:
  method textSearchSources(panel: KosmoAgentPanel): seq[string] =
    @[panel.markdownView.textStorage().stringValue()]

  method revealTextSearchMatch(panel: KosmoAgentPanel, match: KosmoViewerMatch) =
    panel.pendingSearchRange = some(match.range)
    if revealTextMatch(
      panel.markdownView.textView(), panel.markdownView.scrollView(), match.range
    ):
      panel.markdownView.selectMarkdownRange(match.range)
      panel.pendingSearchRange = none(TextRange)

  method clearTextSearchMatch(panel: KosmoAgentPanel) =
    panel.pendingSearchRange = none(TextRange)
    panel.markdownView.selectMarkdownRange(initTextRange(0, 0))

func providerFilter*(panel: KosmoAgentPanel): AgentFilter =
  panel.query.filter

proc selectProvider*(panel: KosmoAgentPanel, filter: AgentFilter) =
  if panel.closed or panel.sending or panel.query.filter == filter:
    return
  panel.liveStatus = ""
  panel.composingNew = false
  panel.awaitingTranscript = false
  panel.query.filter = filter
  panel.query.limit = AgentSessionListLimit
  panel.query.selected = AgentSessionSummary()
  panel.filterButton.title = $filter
  panel.applySessions(@[], AgentSession())
  panel.refresh()

proc composerFocused(panel: KosmoAgentPanel): bool =
  let owner = panel.window()
  if owner of Window:
    let focused = Window(owner).firstResponder()
    return
      focused == Responder(panel.composer) or
      focused == Responder(panel.composer.textView())

proc startNewChat*(panel: KosmoAgentPanel, provider: AgentProvider) =
  if panel.closed or panel.sending or panel.loading or panel.worker.isNil:
    return
  panel.composingNew = true
  panel.awaitingTranscript = false
  panel.liveStatus = ""
  panel.refreshPending = false
  panel.checking = false
  inc panel.generation
  panel.query.selected = AgentSessionSummary()
  if not panel.query.filter.includes(provider):
    panel.query.filter = afAll
    panel.filterButton.title = $afAll
  panel.displayChat(AgentSession(provider: provider))
  let owner = panel.window()
  if owner of Window:
    discard Window(owner).makeFirstResponder(panel.composer.textView())

proc newChatItem(panel: BackRef[KosmoAgentPanel], provider: AgentProvider): MenuItem =
  let action = actionSelector(sig"kosmo.newAgentChat")
  result = newMenuItem($provider, action)
  result.validates = false
  result.target = newActionTarget(action) do(sender: DynamicAgent):
    if not panel.isNil:
      panel{}.startNewChat(provider)

proc sendMessage*(panel: KosmoAgentPanel): bool =
  ## Send to the displayed conversation, including in Follow latest mode.
  if not panel.canSend():
    return
  let
    prompt = panel.composer.stringValue()
    provider = panel.session.provider
    request = ChatRequest(
      provider: provider,
      prompt: prompt,
      sessionId: panel.session.id,
      program: panel.programs[provider],
      project: panel.projectPath,
      directory: (
        if provider == apClaude: panel.query.claudeDirectory
        else: panel.query.codexDirectory
      ),
    )
  inc panel.generation
  panel.checking = false
  panel.refreshPending = false
  panel.sending = true
  panel.pumping = true
  panel.composingNew = false
  panel.liveStatus = $provider & " · Starting…"
  panel.drafts.del(panel.session.key)
  panel.composer.stringValue = ""
  if panel.session.title.len == 0:
    panel.session.title = prompt.firstLine().truncated(80)
  panel.query.selected = panel.currentSummary()
  panel.rebuildSessionMenu()
  panel.session.prompts.add AgentPrompt(
    text: prompt, timestamp: now().utc().format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  )
  panel.pages = panel.session.chatPages()
  panel.page = -1
  panel.render(csEnd)
  emit panel.worker.driveChat(request, false)
  true

proc stopChat*(panel: KosmoAgentPanel) =
  if panel.closed or not panel.sending or panel.stopping:
    return
  panel.stopping = true
  panel.liveStatus = "Stopping…"
  panel.syncControls()
  emit panel.worker.driveChat(ChatRequest(), true)

proc chatProgress(panel: KosmoAgentPanel, update: ChatUpdate) {.slot.} =
  if panel.closed or not panel.sending or (panel.stopping and not update.stopped):
    return
  panel.pumping = false
  if update.sessionId.len > 0 and panel.session.id != update.sessionId:
    panel.session.id = update.sessionId
    panel.session.path = ""
    panel.query.selected = panel.currentSummary()
  let status = $panel.session.provider & " · " & update.activity
  if not update.done and not update.changed and panel.liveStatus == status:
    return
  panel.liveStatus = status
  if update.changed:
    let scroll = panel.markdownView.scrollView()
    let follow =
      panel.page < 0 and not panel.search.searchVisible() and (
        panel.pendingScroll == csEnd or
        scroll.maximumContentOffset().y - scroll.contentOffset().y < 6
      )
    panel.session.prompts[^1].items.setLen(0)
    panel.session.prompts[^1].addReply(update.reply)
    panel.pages = panel.session.chatPages()
    panel.render((if follow: csEnd else: csKeep))
  if update.done:
    panel.sending = false
    panel.stopping = false
    panel.liveStatus = ""
    if update.stopped or update.error.len > 0 or panel.session.id.len == 0:
      panel.liveStatus = (
        if update.stopped: "Stopped"
        elif update.error.len > 0: update.error
        else: "The agent did not return a session ID"
      )
      if panel.session.prompts[^1].items.len == 0:
        let draft = panel.session.prompts.pop().text
        panel.pages = panel.session.chatPages()
        panel.composer.restoreDraft(draft)
      panel.composingNew = panel.session.id.len == 0
      if panel.composingNew:
        panel.session.title = ""
      panel.render()
    else:
      panel.awaitingTranscript = true
      panel.refresh()
  panel.syncControls()

proc newFilterItem(panel: BackRef[KosmoAgentPanel], choice: AgentFilter): MenuItem =
  let action = actionSelector(sig"kosmo.filterAgentSessions")
  result = newMenuItem($choice, action)
  result.validates = false
  result.target = newActionTarget(action) do(sender: DynamicAgent):
    if not panel.isNil:
      panel{}.selectProvider(choice)

proc newKosmoAgentPanel*(
    projectPath: string,
    markdownStyle = initMarkdownStyle(),
    configDirectory = claudeConfigDirectory(),
    reads = true,
    codexDirectory = codexHome(),
    filter = afAll,
    programs: array[AgentProvider, string] = default(array[AgentProvider, string]),
): KosmoAgentPanel =
  ## Show the agent sessions recorded for `projectPath`. With `reads`
  ## disabled, the panel only displays sessions passed to `applySessions`.
  startLocalThreadDefault()
  result = KosmoAgentPanel(
    markdownView: newMarkdownView(
      imageLoader = proc(url: string): ImageResource =
        nil
    ),
    composer: newTextEditor(richText = false),
    newChatButton: newPopupMenuButton("New chat", newMenu("New chat")),
    sendButton: newButton("Send"),
    composerLabel: newLabel(),
    programs: programs,
    chatList: newChatList(),
    chatFilter: newTextField(),
    latestButton: newButton("Latest"),
    olderButton: newButton("Show older chats"),
    sessionButton: newPopupMenuButton("Latest session", newMenu("Agent Sessions")),
    refreshButton: newViewerRefreshButton("Refresh chats"),
    statusLabel: newLabel(),
    projectPath: projectPath,
    loading: reads,
    query: SessionQuery(
      project: projectPath,
      limit: AgentSessionListLimit,
      claudeDirectory: configDirectory,
      codexDirectory: codexDirectory,
      filter: filter,
    ),
    filterButton: newPopupMenuButton($filter, newMenu("Agent provider")),
  )
  result.initViewFields()
  # The transcript is selectable, but it is not the chat's text input.
  result.markdownView.textView().focusRingType = frtNone
  result.markdownView.scrollView().reservesVerticalScrollerSpace = true
  result.markdownView.scrollView().controlScrollMultiplier =
    KosmoControlScrollMultiplier
  discard result.withProtocol(AgentReaderPresentation)
  discard result.withProtocol(AgentToolbarFocus)
  discard result.withProtocol(AgentSearchHost)
  discard result.withProtocol(AgentLayout)
  result.clipsToBounds = true
  result.focusable = true
  result.markdownStyle = markdownStyle
  result.composer.minimumDocumentSize = initSize(0, 0)
  result.composer.textInsets = insets(10, 12)
  result.composer.scrollView().reservesVerticalScrollerSpace = true
  result.composer.textView().accessibilityIdentifier = "kosmo.agent.message"
  result.composerLabel.accessibilityIdentifier = "kosmo.agent.progress"
  result.newChatButton.accessibilityIdentifier = "kosmo.agent.new"
  result.sendButton.accessibilityIdentifier = "kosmo.agent.send"
  result.composer.connect(textDidChange, result, composerChanged)
  result.chatFilter.placeholder = "Search chats"
  result.chatFilter.accessibilityIdentifier = "kosmo.agent.chatSearch"
  result.latestButton.accessibilityIdentifier = "kosmo.agent.latest"
  result.latestButton.toolTip = "Jump to the latest message in this chat"
  result.chatFilter.connect(textDidChange, result, filterChanged)
  result.chatList.connect(nimkitTables.selectionDidChange, result, chatSelected)
  result.markdownView.connect(markdownDidLayoutDocument, result, documentReady)
  result.sessionButton.accessibilityIdentifier = "kosmo.agent.session"
  result.statusLabel.accessibilityIdentifier = "kosmo.agent.status"
  for view in [
    View(result.filterButton), result.sessionButton, result.statusLabel,
    result.refreshButton, result.latestButton, result.olderButton, result.chatFilter,
    result.chatList, result.markdownView, result.composer, result.composerLabel,
    result.sendButton, result.newChatButton,
  ]:
    result.addSubview(view)
  var weakPanel: BackRef[KosmoAgentPanel]
  weakPanel.target = result
  for provider in AgentProvider:
    discard result.newChatButton.menu().add(newChatItem(weakPanel, provider))
  result.sendButton.action = actionSelector(sig"kosmo.sendAgentMessage")
  result.sendButton.target = newActionTarget(result.sendButton.action) do(
    sender: DynamicAgent
  ):
    if not weakPanel.isNil:
      if weakPanel{}.sending:
        weakPanel{}.stopChat()
      else:
        discard weakPanel{}.sendMessage()
  result.olderButton.action = actionSelector(sig"kosmo.olderChats")
  result.olderButton.target = newActionTarget(result.olderButton.action) do(
    sender: DynamicAgent
  ):
    if not weakPanel.isNil and not weakPanel{}.closed and weakPanel{}.hasOlder:
      weakPanel{}.query.limit += AgentSessionListLimit
      weakPanel{}.refresh()
  result.latestButton.action = actionSelector(sig"kosmo.latestMessage")
  result.latestButton.target = newActionTarget(result.latestButton.action) do(
    sender: DynamicAgent
  ):
    if not weakPanel.isNil:
      weakPanel{}.jumpToLatest()
  result.filterButton.accessibilityIdentifier = "kosmo.agent.filter"
  for choice in AgentFilter:
    discard result.filterButton.menu().add(newFilterItem(weakPanel, choice))
  let linkDelegate = AgentLinkDelegate(panel: weakPanel)
  discard linkDelegate.withProtocol(AgentLinks)
  result.markdownView.textView().delegate = linkDelegate
  result.search = newKosmoViewerSearch(result, "Agent session")
  result.markdownView.connect(markdownDidFinishParsing, result, parsingFinished)
  result.markdownView.textView().layoutManager().connect(
    layoutDidComplete, result, searchLayoutFinished
  )
  let keyHandler: DynamicMethod = proc(self: DynamicAgent, invocation: var Invocation) =
    let event = invocation.argsAs(KeyEvent)
    let panel = weakPanel{}
    if not panel.isNil and not panel.closed:
      if event.key == keyEnter and
          event.modifiers == (when defined(macosx): {kmCommand}
          else: {kmControl}) and panel.composerFocused():
        discard panel.sendMessage()
        invocation.setResult(true)
      elif panel.search.handleSearchKey(event) or
          panel.routeReaderPaneKey(event, panel.keyEquivalentHandler):
        invocation.setResult(true)
      elif self == panel.markdownView:
        invocation.setResult(panel.markdownView.handleMarkdownNavigationKey(event))
  discard
    result.markdownView.replaceMethod(nimkitCore.performKeyEquivalent(), keyHandler)
  discard result.replaceMethod(nimkitCore.performKeyEquivalent(), keyHandler)
  let refreshAction = actionSelector(sig"kosmo.refreshAgentSessions")
  result.refreshButton.action = refreshAction
  result.refreshButton.target = newActionTarget(refreshAction, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    panel.refresh()
  result.applySessions(@[], AgentSession())
  if reads:
    var worker = AgentWorker()
    result.worker = worker.moveToThread(backgroundWorkerPool())
    connectThreaded(
      result.worker, grammarsLoaded, result, KosmoAgentPanel.grammarsLoaded()
    )
    connectThreaded(result.worker, driveChat, result.worker, driveChat)
    connectThreaded(result.worker, chatProgress, result, KosmoAgentPanel.chatProgress())
    connectThreaded(result.worker, readCommand, result.worker, readCommand)
    connectThreaded(
      result.worker, commandFinished, result, KosmoAgentPanel.commandFinished()
    )
    connectThreaded(result.worker, readSessions, result.worker, readSessions)
    connectThreaded(result.worker, checkTranscripts, result.worker, checkTranscripts)
    connectThreaded(
      result.worker, transcriptsChecked, result, KosmoAgentPanel.transcriptsChecked()
    )
    connectThreaded(
      result.worker, sessionsFinished, result, KosmoAgentPanel.sessionsFinished()
    )
    result.refresh()
