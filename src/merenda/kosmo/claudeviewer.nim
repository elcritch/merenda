## A Kosmo document listing a Claude Code session's prompts and file edits.
##
## Transcripts are read on a background worker. The panel polls file metadata
## while it is open, and Claude Code hook events delivered through `kosmo
## --claude-hook` refresh it immediately and report the session's activity.

import std/[atomics, monotimes, options, os, strutils, tables, times]
import sigils/[core, threadProxies, threads]
import threading/smartptrs
import ../nimkit as nimkit
import ../foundation/[backgroundworkers, mainthreadwork]
import ../services/claudecode
import ../nimkit/core/selectors as nimkitSelectors
from ../nimkit/view/viewgeometry import setFrameFromLayout
import ./readerpresentation
import ./themetargets
import ./scrolling

import ./[github, githubviewer, searchbar, viewerbuttons, viewersearch, vscodegrammars]

export claudecode

const
  KosmoClaudeTabIdentifier* = "kosmo.claude"
  KosmoClaudeDiffTabIdentifier* = "kosmo.claudeDiff"
  ClaudeLinkPrefix* = "kosmo-claude:"
  ClaudeEditLinkPrefix* = ClaudeLinkPrefix & "edit/"
  ClaudePromptLinkPrefix* = ClaudeLinkPrefix & "prompt/"
  ClaudeOpenLinkPrefix* = ClaudeLinkPrefix & "open/"
  ClaudeSessionLinkPrefix* = ClaudeLinkPrefix & "session"
  ClaudePollInterval = initDuration(seconds = 1)
  ClaudeRefreshDebounceInterval = initDuration(milliseconds = 150)
  ClaudeExpandedPromptCount = 8

type
  ClaudeRequestControl = object
    cancelled: Atomic[bool]

  ClaudeWorker = ref object of AgentActor

  ClaudeLinkDelegate = ref object of nimkit.DynamicAgent
    panel: WeakRef[KosmoClaudePanel]

  ClaudeDiffHandler* = proc(title, rootPath, patch: string): bool {.closure.}
    ## Show a unified diff produced by Claude Code edits.

  ClaudeOpenFileHandler* = proc(path: string): bool {.closure.}

  ClaudeKeyEquivalentHandler* = proc(event: nimkit.KeyEvent): bool {.closure.}

  KosmoClaudePanel* = ref object of nimkit.View
    markdownView*: nimkit.MarkdownView
    sessionButton*: nimkit.PopupMenuButton
    refreshButton*: nimkit.Button
    statusLabel: nimkit.Label
    search: KosmoViewerSearch
    worker: AgentProxy[ClaudeWorker]
    control: SharedPtr[ClaudeRequestControl]
    projectPath*: string
    configDirectory: string
    sessions*: seq[ClaudeSessionSummary]
    session*: ClaudeSession
    selectedPath: string ## Empty while following the latest session.
    statuses: Table[string, ClaudeSessionStatus]
    generation: uint64
    loading*: bool
    closed*: bool
    hasSnapshot: bool
    refreshPending: bool
    checking: bool ## A worker is comparing transcript stamps.
    refreshDeadline, nextPoll: MonoTime
    transcriptStamps: seq[ClaudeFileStamp]
    diffHandler: ClaudeDiffHandler
    openFileHandler: ClaudeOpenFileHandler
    keyEquivalentHandler: ClaudeKeyEquivalentHandler
    pendingSearchRange: Option[nimkit.TextRange]

proc refresh*(panel: KosmoClaudePanel)

proc readSessions(
  worker: AgentProxy[ClaudeWorker],
  projectPath, configDirectory, selectedPath: string,
  generation: uint64,
  control: SharedPtr[ClaudeRequestControl],
) {.signal.}

proc sessionsFinished(
  worker: ClaudeWorker,
  sessions: seq[ClaudeSessionSummary],
  session: ClaudeSession,
  stamps: seq[ClaudeFileStamp],
  generation: uint64,
) {.signal.}

proc checkTranscripts(
  worker: AgentProxy[ClaudeWorker],
  projectPath, configDirectory, selectedPath: string,
  stamps: seq[ClaudeFileStamp],
  generation: uint64,
  control: SharedPtr[ClaudeRequestControl],
) {.signal.}

proc transcriptsChecked(
  worker: ClaudeWorker, changed: bool, generation: uint64
) {.signal.}

proc checkTranscripts(
    worker: ClaudeWorker,
    projectPath, configDirectory, selectedPath: string,
    stamps: seq[ClaudeFileStamp],
    generation: uint64,
    control: SharedPtr[ClaudeRequestControl],
) {.slot.} =
  ## Compare file metadata off the UI thread; a project can hold many sessions.
  let changed =
    claudeTranscriptStamps(projectPath, selectedPath, configDirectory) != stamps
  if not control[].cancelled.load(moAcquire):
    emit worker.transcriptsChecked(changed, generation)

proc readSessions(
    worker: ClaudeWorker,
    projectPath, configDirectory, selectedPath: string,
    generation: uint64,
    control: SharedPtr[ClaudeRequestControl],
) {.slot.} =
  # Stamp before reading: a write during the read then triggers another read.
  let stamps = claudeTranscriptStamps(projectPath, selectedPath, configDirectory)
  var
    sessions: seq[ClaudeSessionSummary]
    session: ClaudeSession
  try:
    sessions = listClaudeSessions(projectPath, configDirectory)
    if control[].cancelled.load(moAcquire):
      return
    var path = selectedPath
    if path.len == 0 and sessions.len > 0:
      path = sessions[0].path
    if path.len > 0:
      session = readClaudeSession(path)
  except CatchableError as error:
    session.path = selectedPath
    session.errorMessage = error.msg
  if not control[].cancelled.load(moAcquire):
    emit worker.sessionsFinished(sessions, session, stamps, generation)

func projectDirectory(panel: KosmoClaudePanel): string =
  claudeProjectDirectory(panel.projectPath, panel.configDirectory)

func sessionStatus(panel: KosmoClaudePanel): ClaudeSessionStatus =
  panel.statuses.getOrDefault(panel.session.id)

func tabTitle*(panel: KosmoClaudePanel): string =
  ## The document title, including the displayed session's live activity.
  result = "Claude · " & panel.projectPath.lastPathPart()
  let activity = panel.sessionStatus().activity
  if activity in {caWorking, caWaiting}:
    result.add " · " & activity.activityTitle()

func quoted(text: string): string =
  for line in text.splitLines():
    let content =
      if line.strip().startsWith('#'):
        "\\" & line.strip()
      else:
        line
    result.add "> " & content & "  \n"

func editLabel(edit: ClaudeEdit): string =
  case edit.status
  of cesPending:
    edit.tool & " · pending"
  of cesFailed:
    edit.tool & " · not applied"
  of cesApplied:
    if edit.patch.len == 0:
      edit.tool & " · diff unavailable"
    elif edit.created:
      "Created · +" & $edit.additions
    else:
      edit.tool & " · +" & $edit.additions & " −" & $edit.deletions

proc displayPath(panel: KosmoClaudePanel, path: string): string =
  let root = if panel.session.cwd.len > 0: panel.session.cwd else: panel.projectPath
  result = path
  if root.len > 0 and path.isAbsolute():
    try:
      let relative = relativePath(path, root)
      if not relative.startsWith(".."):
        result = relative
    except ValueError:
      discard

func headingIdentifier(prompt: ClaudePrompt, index: int): string =
  "claude-prompt-" & (if prompt.id.len > 0: prompt.id else: $index)

const ClaudeSessionHeadingIdentifier = "claude-session"

func promptHeadingIdentifiers(session: ClaudeSession): seq[string] =
  ## Prompt section identities, newest first, in document order.
  for index in countdown(session.prompts.high, 0):
    result.add session.prompts[index].headingIdentifier(index)

proc sessionMarkdown(panel: KosmoClaudePanel): string =
  let session = panel.session
  if session.path.len == 0:
    result = "No Claude Code sessions for this project yet.\n\n"
    result.add "Kosmo reads transcripts from " & panel.projectDirectory().markdownCode() &
      ". Start `claude` in " & panel.projectPath.markdownCode() &
      " and its prompts appear here.\n\n"
    return
  if session.errorMessage.len > 0:
    return "Unable to read the session: " & session.errorMessage.markdownText() & "\n\n"
  var
    editCount: int
    details: seq[string]
  for prompt in session.prompts:
    editCount += prompt.edits.len
  let status = panel.sessionStatus()
  if status.activity != caUnknown:
    var activity = "**" & status.activity.activityTitle() & "**"
    if status.detail.len > 0:
      activity.add " " & status.detail.markdownText()
    details.add activity
  if session.gitBranch.len > 0:
    details.add session.gitBranch.markdownCode()
  details.add $session.prompts.len & " prompts"
  details.add $editCount & " edits"
  result.add details.join(" · ") & "\n\n"
  if editCount > 0:
    result.add "[Show all session edits](" & ClaudeSessionLinkPrefix & ")\n\n"
  if session.prompts.len == 0:
    result.add "This session has no prompts yet.\n\n"
  for index in countdown(session.prompts.high, 0):
    let prompt = session.prompts[index]
    var heading = prompt.text.splitLines()[0].strip()
    if heading.len > 100:
      heading = heading[0 ..< 100] & "…"
    result.add "## " & prompt.timestamp.displayTime().markdownText() & " · " &
      heading.markdownText() & "\n\n"
    result.add prompt.text.quoted() & "\n"
    if prompt.edits.len == 0:
      result.add "No file edits.\n\n"
      continue
    for edit in prompt.edits:
      let path = panel.displayPath(edit.filePath).markdownText()
      if edit.status == cesApplied and edit.patch.len > 0:
        result.add "- [" & path & "](" & ClaudeEditLinkPrefix & edit.toolUseId & ") " &
          edit.editLabel().markdownText() & " · [open](" & ClaudeOpenLinkPrefix &
          edit.toolUseId & ")\n"
      else:
        result.add "- " & path & " " & edit.editLabel().markdownText() & "\n"
    result.add "\n"
    if prompt.edits.len > 1 and prompt.id.len > 0:
      result.add "[Show this prompt's edits](" & ClaudePromptLinkPrefix & prompt.id &
        ")\n\n"

proc syncControls(panel: KosmoClaudePanel) =
  panel.refreshButton.title = if panel.loading: "Loading…" else: "Refresh"
  panel.refreshButton.enabled = not panel.loading and not panel.closed
  panel.sessionButton.enabled = not panel.closed and panel.sessions.len > 0
  panel.sessionButton.title =
    if panel.session.path.len == 0:
      "No sessions"
    elif panel.session.title.len > 0:
      panel.session.title
    else:
      panel.session.id
  let status = panel.sessionStatus()
  panel.statusLabel.text = status.activity.activityTitle()
  panel.statusLabel.toolTip = status.detail
  panel.needsLayout = true

proc render(panel: KosmoClaudePanel, preserveHeadingState: bool) =
  # Identifiers must cover every heading in order, starting with the title.
  let prompts = panel.session.promptHeadingIdentifiers()
  var
    identifiers = @[ClaudeSessionHeadingIdentifier]
    collapsed: seq[string]
  identifiers.add prompts
  for index, identifier in prompts:
    if index >= ClaudeExpandedPromptCount:
      collapsed.add identifier
  panel.markdownView.updateMarkdown(
    "# " &
      (
        if panel.session.title.len > 0: panel.session.title
        else: "Claude · " & panel.projectPath.lastPathPart()
      ).markdownText() & "\n\n" & panel.sessionMarkdown(),
    identifiers,
    preserveHeadingState = preserveHeadingState,
    initiallyCollapsedHeadings = collapsed,
  )
  panel.syncControls()

proc newSessionItem(
    panel: WeakRef[KosmoClaudePanel], title, path: string
): nimkit.MenuItem =
  # A separate call owns each captured path; loop closures share locals.
  let action = nimkit.actionSelector(sig"kosmo.selectClaudeSession")
  result = nimkit.newMenuItem(title, action)
  result.validates = false
  result.target = nimkit.newActionTarget(action) do(sender: nimkit.DynamicAgent):
    if not panel.isNil and not panel[].closed:
      panel[].selectedPath = path
      panel[].refresh()

proc rebuildSessionMenu(panel: KosmoClaudePanel) =
  let menu = panel.sessionButton.menu()
  menu.clear()
  let weakPanel = panel.unsafeWeakRef()
  discard menu.add(newSessionItem(weakPanel, "Latest session", ""))
  for summary in panel.sessions:
    let title =
      (if summary.title.len > 0: summary.title else: summary.id) & " — " &
      summary.modified.local().format("MMM d, HH:mm")
    discard menu.add(newSessionItem(weakPanel, title, summary.path))

proc applySessions*(
    panel: KosmoClaudePanel,
    sessions: seq[ClaudeSessionSummary],
    session: ClaudeSession,
    stamps: seq[ClaudeFileStamp] = @[],
) =
  ## Show a session listing and one parsed session, including test fixtures.
  ## `stamps` describe the files as they were before they were read.
  if panel.isNil or panel.closed:
    return
  let sameSession = panel.hasSnapshot and panel.session.path == session.path
  panel.sessions = sessions
  panel.session = session
  panel.hasSnapshot = true
  panel.transcriptStamps = stamps
  panel.rebuildSessionMenu()
  panel.render(preserveHeadingState = sameSession)

proc sessionsFinished(
    panel: KosmoClaudePanel,
    sessions: seq[ClaudeSessionSummary],
    session: ClaudeSession,
    stamps: seq[ClaudeFileStamp],
    generation: uint64,
) {.slot.} =
  if not panel.closed and generation == panel.generation:
    panel.loading = false
    panel.applySessions(sessions, session, stamps)
    if panel.refreshPending and getMonoTime() >= panel.refreshDeadline:
      panel.refresh()

proc refresh*(panel: KosmoClaudePanel) =
  ## Re-read the project's sessions and the displayed transcript.
  if panel.isNil or panel.closed or panel.worker.isNil:
    return
  if not panel.control.isNil:
    panel.control[].cancelled.store(true, moRelease)
  panel.control = newSharedPtr(ClaudeRequestControl)
  panel.control[].cancelled.store(false, moRelaxed)
  inc panel.generation
  panel.refreshPending = false
  panel.checking = false
  panel.loading = true
  panel.nextPoll = getMonoTime() + ClaudePollInterval
  panel.syncControls()
  emit panel.worker.readSessions(
    panel.projectPath, panel.configDirectory, panel.selectedPath, panel.generation,
    panel.control,
  )

proc scheduleRefresh*(panel: KosmoClaudePanel) =
  ## Coalesce transcript changes into one read.
  if panel.isNil or panel.closed:
    return
  panel.refreshPending = true
  panel.refreshDeadline = getMonoTime() + ClaudeRefreshDebounceInterval

proc transcriptsChecked(
    panel: KosmoClaudePanel, changed: bool, generation: uint64
) {.slot.} =
  if panel.closed or generation != panel.generation:
    return
  panel.checking = false
  panel.nextPoll = getMonoTime() + ClaudePollInterval
  if changed and not panel.refreshPending:
    panel.refreshPending = true
    panel.refreshDeadline = getMonoTime()

proc pollTranscripts*(panel: KosmoClaudePanel): bool {.discardable.} =
  ## Refresh after a pending change, and periodically ask the worker whether
  ## the transcripts changed on disk. At most one check is in flight.
  if panel.isNil or panel.closed or panel.worker.isNil or panel.loading:
    return
  let now = getMonoTime()
  if panel.refreshPending and now >= panel.refreshDeadline:
    panel.refresh()
    return true
  if not panel.refreshPending and not panel.checking and now >= panel.nextPoll:
    panel.checking = true
    emit panel.worker.checkTranscripts(
      panel.projectPath, panel.configDirectory, panel.selectedPath,
      panel.transcriptStamps, panel.generation, panel.control,
    )

func belongsToProject(panel: KosmoClaudePanel, event: ClaudeHookEvent): bool =
  if event.transcriptPath.len > 0:
    return event.transcriptPath.parentDir() == panel.projectDirectory()
  event.cwd.len > 0 and
    claudeProjectSlug(event.cwd) == claudeProjectSlug(panel.projectPath)

proc handleHookEvent*(panel: KosmoClaudePanel, event: ClaudeHookEvent): bool =
  ## Record a hook event for this project's sessions. Returns whether the
  ## event belongs to this panel's project.
  if panel.isNil or panel.closed or not panel.belongsToProject(event):
    return
  result = true
  if event.sessionId.len > 0:
    var status = panel.statuses.getOrDefault(event.sessionId)
    status.applyHookEvent(event)
    panel.statuses[event.sessionId] = status
  if event.name in ["UserPromptSubmit", "Stop", "SessionStart", "SessionEnd"] or
      event.changesFiles() or event.sessionId != panel.session.id:
    panel.scheduleRefresh()
  elif event.sessionId == panel.session.id:
    panel.render(preserveHeadingState = true)

proc findEdit(panel: KosmoClaudePanel, toolUseId: string): Option[ClaudeEdit] =
  for prompt in panel.session.prompts:
    for edit in prompt.edits:
      if edit.toolUseId == toolUseId:
        return some(edit)

proc combinedPatch*(edits: openArray[ClaudeEdit]): string =
  ## Join applied edits into one diff, with one section per file in first-edit
  ## order. Later hunks keep the line numbers recorded when they were made.
  var
    order: seq[string]
    sections: Table[string, string]
  for edit in edits:
    if edit.status != cesApplied or edit.patch.len == 0:
      continue
    if edit.filePath notin sections:
      order.add edit.filePath
      sections[edit.filePath] = edit.patch
    else:
      let hunk = edit.patch.find("\n@@ ")
      if hunk >= 0:
        sections[edit.filePath].add edit.patch[hunk + 1 .. ^1]
  for path in order:
    result.add sections[path]

proc showDiff(panel: KosmoClaudePanel, title, patch: string): bool =
  if patch.len == 0 or panel.diffHandler.isNil:
    return
  let root = if panel.session.cwd.len > 0: panel.session.cwd else: panel.projectPath
  panel.diffHandler(title, root, patch)

proc openLink*(panel: KosmoClaudePanel, link: string): bool =
  ## Perform a `kosmo-claude:` link action.
  if panel.isNil or panel.closed:
    return
  if link.startsWith(ClaudeEditLinkPrefix):
    let edit = panel.findEdit(link[ClaudeEditLinkPrefix.len .. ^1])
    if edit.isSome:
      return panel.showDiff(edit.get.filePath.lastPathPart(), edit.get.patch)
  elif link.startsWith(ClaudeOpenLinkPrefix):
    let edit = panel.findEdit(link[ClaudeOpenLinkPrefix.len .. ^1])
    if edit.isSome and not panel.openFileHandler.isNil:
      return panel.openFileHandler(edit.get.filePath)
  elif link.startsWith(ClaudePromptLinkPrefix):
    let id = link[ClaudePromptLinkPrefix.len .. ^1]
    for prompt in panel.session.prompts:
      if prompt.id == id:
        return panel.showDiff("Prompt edits", prompt.edits.combinedPatch())
  elif link == ClaudeSessionLinkPrefix:
    var edits: seq[ClaudeEdit]
    for prompt in panel.session.prompts:
      edits.add prompt.edits
    return panel.showDiff("Session edits", edits.combinedPatch())

proc close*(panel: KosmoClaudePanel) {.slot.} =
  ## Cancel pending reads and stop delivering results to this panel.
  if panel.isNil or panel.closed:
    return
  panel.closed = true
  panel.loading = false
  panel.refreshPending = false
  inc panel.generation
  if not panel.control.isNil:
    panel.control[].cancelled.store(true, moRelease)
  if not panel.worker.isNil:
    panel.worker.disconnect(sessionsFinished, panel)
    panel.worker.disconnect(readSessions, panel.worker)
    panel.worker.disconnect(transcriptsChecked, panel)
    panel.worker.disconnect(checkTranscripts, panel.worker)
  panel.diffHandler = nil
  panel.openFileHandler = nil
  panel.keyEquivalentHandler = nil
  panel.syncControls()

proc waitForClaudeSessions*(
    panel: KosmoClaudePanel, timeoutMilliseconds = 60_000
): bool =
  ## Pump worker results and Markdown work until ready, for hosts without a loop.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while getMonoTime() < deadline:
    discard panel.pollTranscripts()
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    if not panel.loading and not panel.refreshPending and
        not panel.markdownView.isMarkdownParsing() and
        not panel.markdownView.isMarkdownRendering() and
        not panel.markdownView.textView().layoutManager().isBackgroundLayoutPending():
      return true
    sleep(1)

proc `markdownStyle=`*(panel: KosmoClaudePanel, style: nimkit.MarkdownStyle) =
  panel.markdownView.markdownStyle = style.gitHubReaderStyle()

proc `diffHandler=`*(panel: KosmoClaudePanel, handler: ClaudeDiffHandler) =
  panel.diffHandler = handler

proc `openFileHandler=`*(panel: KosmoClaudePanel, handler: ClaudeOpenFileHandler) =
  panel.openFileHandler = handler

proc `keyEquivalentHandler=`*(
    panel: KosmoClaudePanel, handler: ClaudeKeyEquivalentHandler
) =
  panel.keyEquivalentHandler = handler

proc showSearch*(panel: KosmoClaudePanel): bool {.discardable.} =
  panel.search.showSearch()

proc searchMatchCount*(panel: KosmoClaudePanel): int =
  panel.search.searchMatchCount()

proc toggleToolbarFocus*(panel: KosmoClaudePanel, focused: nimkit.Responder): bool =
  ## Toggle keyboard focus between the session content and the panel toolbar.
  if panel.isNil or panel.markdownView.isNil:
    return false
  let owner = panel.window()
  if not (owner of nimkit.Window):
    return false
  let window = nimkit.Window(owner)
  for control in [nimkit.Control(panel.sessionButton), panel.refreshButton]:
    if not control.isNil and not control.hidden():
      if focused == nimkit.Responder(control):
        return window.makeFirstResponder(panel.markdownView.textView())
      if control.enabled:
        return window.makeFirstResponder(control)
  false

protocol ClaudeToolbarFocus of nimkit.ToolbarFocusProtocol:
  method requestToolbarFocus(
      panel: KosmoClaudePanel, focused: nimkit.Responder
  ): Option[bool] =
    some(panel.toggleToolbarFocus(focused))

protocol ClaudeLinks of nimkit.TextViewDelegateProtocol:
  method tvClickedLink(
      delegate: ClaudeLinkDelegate,
      textView: nimkit.TextView,
      link: string,
      range: nimkit.TextRange,
  ): bool =
    if not delegate.panel.isNil and link.startsWith(ClaudeLinkPrefix):
      return delegate.panel[].openLink(link)

proc parsingFinished(panel: KosmoClaudePanel, workerThreadId: int) {.slot.} =
  discard workerThreadId
  if not panel.closed:
    panel.search.refreshSearch()

proc searchLayoutFinished(
    panel: KosmoClaudePanel, snapshot: nimkit.TextLayoutSnapshot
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
      panel.pendingSearchRange = none(nimkit.TextRange)

protocol ClaudeLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(panel: KosmoClaudePanel) =
    let
      bounds = panel.bounds()
      inset = min(12.0'f32, bounds.size.width * 0.05'f32)
      gap = min(8.0'f32, bounds.size.width * 0.03'f32)
      availableWidth = max(bounds.size.width - inset * 2, 0)
      statusWidth = min(panel.statusLabel.sizeThatFits().width, availableWidth * 0.3)
      refreshWidth = min(44.0'f32, availableWidth * 0.2)
      refreshX = bounds.size.width - inset - refreshWidth
      statusX = refreshX - gap - statusWidth
      sessionWidth = max(min(statusX - gap - inset, 420), 0)
    panel.sessionButton.setFrameFromLayout(nimkit.rect(inset, 8, sessionWidth, 28))
    panel.statusLabel.setFrameFromLayout(nimkit.rect(statusX, 8, statusWidth, 28))
    panel.refreshButton.setFrameFromLayout(nimkit.rect(refreshX, 8, refreshWidth, 28))
    panel.markdownView.setFrameFromLayout(
      nimkit.rect(0, 44, bounds.size.width, max(bounds.size.height - 44, 0))
    )

protocol ClaudeReaderPresentation of KosmoReaderPresentationProtocol:
  method readerThemeTarget(panel: KosmoClaudePanel): Option[KosmoThemeTarget] =
    some(KosmoThemeTarget.Markdown)

  method applyReaderStyle(panel: KosmoClaudePanel, style: nimkit.MarkdownStyle) =
    panel.markdownStyle = style

protocol ClaudeSearchHost of TextSearchHostProtocol:
  method textSearchSources(panel: KosmoClaudePanel): seq[string] =
    @[panel.markdownView.textStorage().stringValue()]

  method revealTextSearchMatch(panel: KosmoClaudePanel, match: KosmoViewerMatch) =
    panel.pendingSearchRange = some(match.range)
    if revealTextMatch(
      panel.markdownView.textView(), panel.markdownView.scrollView(), match.range
    ):
      panel.markdownView.selectMarkdownRange(match.range)
      panel.pendingSearchRange = none(nimkit.TextRange)

  method clearTextSearchMatch(panel: KosmoClaudePanel) =
    panel.pendingSearchRange = none(nimkit.TextRange)
    panel.markdownView.selectMarkdownRange(nimkit.initTextRange(0, 0))

proc newKosmoClaudePanel*(
    projectPath: string,
    markdownStyle = nimkit.initMarkdownStyle(),
    configDirectory = claudeConfigDirectory(),
    reads = true,
): KosmoClaudePanel =
  ## Show the Claude Code sessions recorded for `projectPath`. With `reads`
  ## disabled, the panel only displays sessions passed to `applySessions`.
  startLocalThreadDefault()
  result = KosmoClaudePanel(
    markdownView: nimkit.newMarkdownView(),
    sessionButton:
      nimkit.newPopupMenuButton("Latest session", nimkit.newMenu("Claude Sessions")),
    refreshButton: newViewerRefreshButton("Refresh Claude sessions"),
    statusLabel: nimkit.newLabel(),
    projectPath: projectPath,
    configDirectory: configDirectory,
  )
  result.initViewFields()
  result.markdownView.scrollView().controlScrollMultiplier =
    KosmoControlScrollMultiplier
  discard result.withProtocol(ClaudeReaderPresentation)
  discard result.withProtocol(ClaudeToolbarFocus)
  discard result.withProtocol(ClaudeSearchHost)
  discard result.withProtocol(ClaudeLayout)
  result.markdownView.matterGrammarSources =
    installedVscodeGrammars().viewerGrammarSources()
  result.clipsToBounds = true
  result.focusable = true
  result.markdownStyle = markdownStyle
  result.markdownView.headingsToggleOnClick = true
  result.sessionButton.accessibilityIdentifier = "kosmo.claude.session"
  result.statusLabel.accessibilityIdentifier = "kosmo.claude.status"
  for view in [
    nimkit.View(result.sessionButton), result.statusLabel, result.refreshButton,
    result.markdownView,
  ]:
    result.addSubview(view)
  let weakPanel = result.unsafeWeakRef()
  let linkDelegate = ClaudeLinkDelegate(panel: weakPanel)
  discard linkDelegate.withProtocol(ClaudeLinks)
  result.markdownView.textView().delegate = linkDelegate
  result.search = newKosmoViewerSearch(result, "Claude session")
  result.markdownView.connect(nimkit.markdownDidFinishParsing, result, parsingFinished)
  result.markdownView.textView().layoutManager().connect(
    nimkit.layoutDidComplete, result, searchLayoutFinished
  )
  let keyHandler: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    let event = invocation.argsAs(nimkit.KeyEvent)
    if not weakPanel.isNil and not weakPanel[].closed:
      if weakPanel[].search.handleSearchKey(event):
        invocation.setResult(true)
      elif not weakPanel[].keyEquivalentHandler.isNil and
          weakPanel[].keyEquivalentHandler(event):
        invocation.setResult(true)
      elif self == weakPanel[].markdownView:
        invocation.setResult(
          weakPanel[].markdownView.handleMarkdownNavigationKey(event)
        )
  discard result.markdownView.replaceMethod(
    nimkitSelectors.performKeyEquivalent(), keyHandler
  )
  discard result.replaceMethod(nimkitSelectors.performKeyEquivalent(), keyHandler)
  let refreshAction = nimkit.actionSelector(sig"kosmo.refreshClaudeSessions")
  result.refreshButton.action = refreshAction
  result.refreshButton.target = nimkit.newActionTarget(refreshAction) do(
    sender: nimkit.DynamicAgent
  ):
    if not weakPanel.isNil:
      weakPanel[].refresh()
  result.applySessions(@[], ClaudeSession())
  if reads:
    var worker = ClaudeWorker()
    result.worker = worker.moveToThread(backgroundWorkerPool())
    connectThreaded(result.worker, readSessions, result.worker, readSessions)
    connectThreaded(result.worker, checkTranscripts, result.worker, checkTranscripts)
    connectThreaded(
      result.worker, transcriptsChecked, result, KosmoClaudePanel.transcriptsChecked()
    )
    connectThreaded(
      result.worker, sessionsFinished, result, KosmoClaudePanel.sessionsFinished()
    )
    result.refresh()
