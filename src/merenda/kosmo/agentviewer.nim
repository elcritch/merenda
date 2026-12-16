## Kosmo chat presentation and interaction for the agent session service.

import std/[monotimes, options, os, sequtils, sets, strutils, tables, times]
import sigils/[core, threadProxies, threads]
import merenda/nimkit/core as nimkitCore
import merenda/nimkit/tables as nimkitTables
import merenda/nimkit/[containers, drawing, themes]
import
  merenda/nimkit/
    [accessibility, app, controls, mainthread, responder, text, view, viewgeometry]
import ../services/agentsessions
import ./readerpresentation
import ./themetargets
import ./scrolling
import ./panehost
import ../foundation/backrefs

import ./[chatdocument, chatlist, github, viewerbuttons, viewersearch]
from ./gitdiff import parseGitDiff

export agentsessions, chatdocument, chatlist

const
  KosmoAgentTabIdentifier* = "kosmo.agent"
  KosmoAgentDiffTabIdentifier* = "kosmo.agentDiff"
  AgentPollInterval = initDuration(seconds = 1)
  AgentRefreshDebounceInterval = initDuration(milliseconds = 150)
  ChatSplitMinimumWidth = 740.0'f32
  ChatToolbarHeight = 44.0'f32
  ComposerDividerThickness = 6.0'f32
  MinimumComposerHeight = 32.0'f32
  MinimumTranscriptHeight = 100.0'f32
  ComposerFooterHeight = 44.0'f32
  ComposerExtraRowHeight = 34.0'f32

type
  ChatScroll = enum
    csKeep
    csEnd
    csArrival

  ChatPane = ref object of View
    panel: BackRef[KosmoAgentPanel]

  AgentLinkDelegate = ref object of DynamicAgent
    panel: BackRef[KosmoAgentPanel]

  AgentDiffHandler* = proc(title, rootPath, patch: string): bool {.closure.}
    ## Show a unified diff produced by agent edits.

  AgentOpenFileHandler* = proc(path: string): bool {.closure.}

  AgentKeyEquivalentHandler* = proc(event: KeyEvent): bool {.closure.}

  Draft = object
    text: string
    settings: TurnSettings

  PromptQueue = object
    prompts: seq[Draft]
    selected: int
    paused, editing: bool
    savedDraft: Draft

  KosmoAgentPanel* = ref object of View
    markdownView*: MarkdownView
    transcriptTheme: ThemeGeneration
    composer*: TextEditor
    newChatButton*: PopupMenuButton
    sendButton*: Button
    steerButton*, modelButton*, effortButton*: PopupMenuButton
    models: seq[AgentModel]
    settings, activeSettings: TurnSettings
    pendingAction: ChatAction
    steerDraft: Draft
    externalTurn: string
    livePrompts: int
    composerLabel: Label
    client: AgentSessionClient
    sending*, stopping, pumping, composingNew, awaitingTranscript: bool
    liveStatus*: string
    drafts: Table[AgentKey, tuple[draft: Draft, queue: PromptQueue]]
    pending: PromptQueue
    pendingButton*: PopupMenuButton
    queueButton*, editButton*, removeButton*, resumeButton*: Button
    sessionButton*: PopupMenuButton
    chatSplit*, composerSplit*: SplitView
    initialComposerDividerSet: bool
    historyPane: ChatPane
    initialDividerSet: bool
    chatList*: ChatList
    chatFilter*: TextField
    latestButton*: Button
    olderButton*: Button
    hasOlder: bool
    menuDirty: bool
    menuSelection: AgentKey
    menuComposingNew: bool
    positions: seq[ChatPosition]
    sendFailed: bool
    expanded: OpenCommands
    groups: HashSet[string]
    revealLink: string
    pendingScroll: ChatScroll
    expectedY: float32
    previousLength: int
    arrival: Animation
    arrivalStart: float32
    arrivalRange: TextRange
    scrollVersion: uint64
    refreshButton*: Button
    workingIndicator*: ProgressIndicator
    spinnerAnimation: Animation
    search: KosmoViewerSearch
    projectPath*: string
    query: SessionQuery
    filterButton*: PopupMenuButton
    sessions*: seq[AgentSessionSummary]
    session*: AgentSession
    statuses: Table[AgentKey, AgentSessionStatus]
    loading*: bool
    switchingChat: bool
    closed*: bool
    hasSnapshot: bool
    refreshPending: bool
    checking: bool ## A worker is comparing transcript stamps.
    listingGeneration: uint64
    refreshDeadline, nextPoll: MonoTime
    diffHandler: AgentDiffHandler
    openFileHandler: AgentOpenFileHandler
    keyEquivalentHandler: AgentKeyEquivalentHandler
    pendingSearchRange: Option[TextRange]

proc refresh*(panel: KosmoAgentPanel)
proc sendNext(panel: KosmoAgentPanel)
proc syncPending(panel: KosmoAgentPanel)
proc syncActivity(panel: KosmoAgentPanel)

func sessionStatus(panel: KosmoAgentPanel): AgentSessionStatus =
  result = panel.statuses.getOrDefault(panel.session.key)
  if (panel.sending and result.activity != caWaiting) or
      (result.activity == caUnknown and panel.session.activeTurn.isSome):
    result.activity = caWorking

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
  if activity in {caWorking, caWaiting}:
    result.add " · " & activity.activityTitle()

proc updateHistory(panel: KosmoAgentPanel) =
  panel.chatList.updateChats(
    panel.sessions, panel.chatFilter.stringValue, panel.session.key
  )

proc chooseChat(panel: KosmoAgentPanel, selected: AgentSessionSummary) =
  if panel.closed or panel.sending:
    return
  panel.composingNew = false
  panel.liveStatus = ""
  panel.sendFailed = false
  panel.awaitingTranscript = false
  panel.query.selected = selected
  panel.switchingChat = panel.client.isOpen()
  panel.refresh()

proc filterChanged(panel: KosmoAgentPanel, sender: DynamicAgent) {.slot.} =
  if not panel.closed:
    panel.updateHistory()
    panel.syncActivity()

proc chatSelected(panel: KosmoAgentPanel, sender: DynamicAgent) {.slot.} =
  let list = panel.chatList
  let index = TableView(list).selectedIndex
  if not list.updating and index in 0 ..< list.entries.len:
    panel.chooseChat(list.entries[index])

const SendShortcut = (when defined(macosx): "⌘Return" else: "Ctrl+Enter")

const QueueShortcut = (when defined(macosx): "⌘⇧Return" else: "Ctrl+Shift+Enter")

proc currentSummary(panel: KosmoAgentPanel): AgentSessionSummary =
  AgentSessionSummary(
    provider: panel.session.provider,
    id: panel.session.id,
    path: panel.session.path,
    title: panel.session.title,
  )

func busy(panel: KosmoAgentPanel): bool =
  panel.sending or panel.sessionStatus().activity in {caWorking, caWaiting}

proc acceptsPrompt(panel: KosmoAgentPanel): bool =
  panel.client.isOpen() and not panel.closed and not panel.stopping and
    not panel.switchingChat and panel.session.errorMessage.len == 0 and
    (panel.session.path.len == 0 or panel.session.id.len > 0)

proc canSend(panel: KosmoAgentPanel): bool =
  panel.acceptsPrompt() and panel.composer.stringValue().strip().len > 0

func externalTurnId(panel: KosmoAgentPanel): string =
  if panel.session.provider == apCodex and panel.session.id.len > 0:
    result = panel.session.activeTurn.get("")
    if result.len == 0:
      result = panel.sessionStatus().turnId

func canControl(panel: KosmoAgentPanel): bool =
  panel.client.isOpen() and not panel.closed and not panel.switchingChat and
    not panel.stopping and (panel.sending or panel.externalTurnId.len > 0)

proc pinChat(panel: KosmoAgentPanel) =
  if panel.query.selected.id.len == 0:
    if panel.session.id.len == 0:
      panel.composingNew = true
    else:
      panel.query.selected = panel.currentSummary()
      if panel.loading:
        # A follow-latest read may already be returning a different session.
        panel.refresh()

func effortTitle(level: string): string =
  case level
  of "":
    "Effort"
  of "xhigh":
    "Extra high"
  else:
    level.capitalizeAscii()

proc syncSettings(panel: KosmoAgentPanel) =
  # Rebuild these menus only on a selection, catalog, or conversation change.
  let claude = panel.session.provider == apClaude
  let models = (if claude: claudeModels() else: panel.models)
  var efforts = (if claude: ClaudeEfforts else: CommonEfforts)
  let modelMenu = panel.modelButton.menu()
  modelMenu.clear()
  panel.modelButton.title =
    (if panel.settings.model.len > 0: panel.settings.model else: "Model")
  for model in @[AgentModel(title: "Provider default")] & models:
    let action = actionSelector(sig"kosmo.chatModel")
    let item = newMenuItem(model.title, action)
    item.validates = false
    if panel.settings.model == model.id:
      item.state = bsOn
      if model.id.len > 0:
        panel.modelButton.title = model.title
        efforts = model.efforts
    item.target = newActionTarget(action, panel, model.id) do(
      panel: KosmoAgentPanel, id: string, sender: DynamicAgent
    ):
      panel.settings.model = id
      panel.pinChat()
      panel.syncSettings()
    modelMenu.add(item)
  if panel.settings.effort notin efforts:
    panel.settings.effort = ""
  let effortMenu = panel.effortButton.menu()
  effortMenu.clear()
  panel.effortButton.title = panel.settings.effort.effortTitle()
  for level in @[""] & efforts:
    let action = actionSelector(sig"kosmo.chatEffort")
    let title = (if level.len == 0: "Provider default"
    else: level.effortTitle())
    let item = newMenuItem(title, action)
    item.validates = false
    item.state = (if level == panel.settings.effort: bsOn else: bsOff)
    item.target = newActionTarget(action, panel, level) do(
      panel: KosmoAgentPanel, effort: string, sender: DynamicAgent
    ):
      panel.settings.effort = effort
      panel.pinChat()
      panel.syncSettings()
    effortMenu.add(item)
  panel.modelButton.toolTip =
    "Model for the next turn · " &
    (if panel.settings.model.len == 0: "Provider default" else: panel.settings.model)
  panel.effortButton.toolTip =
    "Reasoning effort for the next turn · " & (
      if panel.settings.effort.len == 0: "Provider default"
      else: panel.settings.effort.effortTitle()
    )
  panel.effortButton.enabled =
    efforts.len > 0 and not panel.switchingChat and not panel.closed

proc modelsChanged(panel: KosmoAgentPanel, catalog: seq[AgentModel]) {.slot.} =
  if not panel.closed:
    panel.models = catalog
    if panel.session.provider == apCodex:
      panel.syncSettings()

proc syncSubmission(panel: KosmoAgentPanel) =
  let
    editing = panel.pending.editing
    busy = panel.busy()
    enabled = panel.canSend()
    available = panel.canControl()
    guidance =
      "Use the " & $panel.session.provider &
      " client running this chat to steer or stop it."
  let canSteer = busy and not editing and available and panel.steerDraft.text.len == 0
  # A turn can finish while the menu is open. Don't let a stale Steer
  # selection start a new turn.
  if (not canSteer or not enabled) and panel.steerButton.popupOpen():
    panel.steerButton.closePopup()
  panel.steerButton.hidden = not canSteer
  panel.steerButton.enabled = enabled
  panel.steerButton.toolTip =
    "Steer · " & SendShortcut & "   Queue · " & QueueShortcut
  panel.queueButton.hidden =
    canSteer or (not busy and (editing or panel.pending.prompts.len == 0))
  panel.queueButton.title = (if editing: "Save" else: "Queue")
  panel.queueButton.enabled = enabled
  panel.queueButton.toolTip = (
    if editing: "Save pending prompt · " & SendShortcut
    else: "Queue for the next turn · " & QueueShortcut
  )
  panel.sendButton.title = (if busy: "Stop" elif editing: "Save" else: "Send")
  panel.sendButton.enabled = (if busy: available else: enabled)
  panel.sendButton.toolTip = (
    if not busy: panel.sendButton.title & " · " & SendShortcut
    elif available or panel.stopping: "Interrupt the current turn"
    else: guidance
  )
  if busy:
    let detail = panel.sessionStatus().detail
    if detail.len > 0:
      panel.sendButton.toolTip = panel.sendButton.toolTip & " · " & detail

proc composerChanged(panel: KosmoAgentPanel, sender: DynamicAgent) {.slot.} =
  if panel.closed:
    return
  panel.syncSubmission()
  if panel.sending:
    return
  # A newer transcript must not redirect a draft to a different conversation.
  if panel.composer.stringValue().len > 0 and not panel.switchingChat:
    panel.pinChat()

proc needsSpinner(panel: KosmoAgentPanel): bool =
  not panel.closed and (
    panel.workingIndicator.animating or
    (not panel.historyPane.isHidden and panel.chatList.hasWorkingRows())
  )

proc advanceSpinners(panel: KosmoAgentPanel, phase: float32) {.slot.} =
  if panel.workingIndicator.animating:
    panel.workingIndicator.animationPhase = phase
  if not panel.historyPane.isHidden:
    panel.chatList.advanceSpinners(phase)

proc moveSpinner(panel: KosmoAgentPanel, owner: Responder) {.slot.} =
  # A tab can be detached or moved to another window during a turn.
  let previous = panel.window()
  if panel.spinnerAnimation.isRunning() and previous of Window:
    discard Window(previous).stopAnimation(panel.spinnerAnimation)
  if panel.needsSpinner() and owner of Window:
    discard Window(owner).startAnimation(panel.spinnerAnimation)

proc syncActivity(panel: KosmoAgentPanel) =
  let
    status = panel.sessionStatus()
    working = not panel.closed and status.activity == caWorking
    indicator = panel.workingIndicator
  if indicator.animating != working:
    panel.composer.superview().needsLayout = true
  indicator.showWorking(working)
  var rows: seq[int]
  if not panel.closed:
    for row, entry in panel.chatList.entries:
      let activity = panel.statuses.getOrDefault(entry.key).activity
      let active = (
        if entry.key == panel.session.key: working
        elif activity == caUnknown: entry.working
        else: activity == caWorking
      )
      if active:
        rows.add row
  panel.chatList.updateWorkingRows(move rows)
  if panel.needsSpinner() != panel.spinnerAnimation.isRunning():
    panel.moveSpinner(panel.window())

proc syncControls(panel: KosmoAgentPanel) =
  let available = not panel.closed and not panel.sending
  panel.chatList.enabled = available
  panel.newChatButton.enabled =
    available and not panel.switchingChat and panel.client.isOpen()
  panel.resumeButton.enabled = not panel.pending.editing and panel.acceptsPrompt()
  panel.composer.editable =
    not panel.closed and panel.client.isOpen() and
    (not panel.switchingChat or panel.hasSnapshot)
  panel.syncSubmission()
  panel.modelButton.enabled = not panel.closed and not panel.switchingChat
  panel.effortButton.enabled =
    panel.modelButton.enabled and panel.effortButton.menu().len > 1
  panel.composerLabel.text = (
    if panel.pending.editing: "Editing pending prompt"
    elif panel.sendFailed: "Message failed"
    elif panel.stopping: "Stopping…"
    elif panel.steerDraft.text.len > 0: "Sending follow-up…"
    elif panel.sessionStatus().activity == caWaiting: caWaiting.activityTitle()
    elif not panel.busy(): panel.liveStatus
    else: ""
  )
  panel.composerLabel.toolTip = panel.liveStatus
  panel.olderButton.enabled = available and not panel.switchingChat
  panel.latestButton.enabled = not panel.closed and panel.positions.len > 0
  panel.refreshButton.enabled = available and not panel.switchingChat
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
  panel.syncActivity()

proc revealAction(view: MarkdownView, link: string) =
  # Keep the header and the first few lines of its details together.
  for run in view.textStorage().runs:
    if run.attributes.link == link:
      let scroll = view.scrollView()
      let anchor = view.textView().characterRect(int(run.range.location))
      let height = min(scroll.viewportSize().height, anchor.size.height * 10)
      discard scroll.scrollRectToVisible(rect(anchor.minX, anchor.minY, 1, height))
      break

proc cancelArrival(panel: KosmoAgentPanel) =
  if panel.arrival.isRunning():
    panel.arrival.stop()
    panel.markdownView.textView().clearTextTint()

proc followsLatest(panel: KosmoAgentPanel): bool =
  let scroll = panel.markdownView.scrollView()
  let y = scroll.contentOffset().y
  not panel.search.searchVisible() and (
    scroll.maximumContentOffset().y - y < 6 or (
      (panel.arrival.isRunning() or panel.pendingScroll != csKeep) and
      abs(y - panel.expectedY) < 1
    )
  )

proc advanceArrival(panel: KosmoAgentPanel, progress: float32) {.slot.} =
  let scroll = panel.markdownView.scrollView()
  if panel.closed or abs(scroll.contentOffset().y - panel.expectedY) >= 1:
    panel.cancelArrival()
    return
  let target = scroll.maximumContentOffset().y
  let y =
    panel.arrivalStart +
    (target - panel.arrivalStart) * easeOutTiming().easedProgress(progress)
  scroll.scrollTo(initPoint(0, y))
  # The next chunk may already be parsing while this one is moving.
  panel.expectedY = scroll.contentOffset().y
  let text = panel.markdownView.textView()
  if progress >= 1:
    text.clearTextTint()
  else:
    text.setTextTint(panel.arrivalRange, color(1, 1, 1, progress))

proc showLatest(panel: KosmoAgentPanel) =
  let view = panel.markdownView
  let scroll = view.scrollView()
  let added = view.textStorage().len - panel.previousLength
  let owner = panel.window()
  if panel.pendingScroll == csArrival and added > 0 and owner of Window:
    panel.arrivalRange = initTextRange(panel.previousLength, added)
    panel.arrivalStart = scroll.contentOffset().y
    panel.expectedY = panel.arrivalStart
    if Window(owner).startAnimation(panel.arrival):
      view.textView().setTextTint(panel.arrivalRange, color(1, 1, 1, 0))
      return
  scroll.scrollTo(initPoint(0, scroll.maximumContentOffset().y))

proc positionTranscript(panel: KosmoAgentPanel): bool =
  let view = panel.markdownView
  view.layoutSubtreeIfNeeded()
  if view.textView().layoutManager().isBackgroundLayoutPending():
    return true
  let scroll = view.scrollView()
  panel.cancelArrival()
  # A reader may have scrolled during the asynchronous parse. Never undo that.
  if abs(scroll.contentOffset().y - panel.expectedY) < 1:
    case panel.pendingScroll
    of csKeep:
      if panel.revealLink.len > 0:
        view.revealAction(panel.revealLink)
    of csEnd, csArrival:
      panel.showLatest()
  panel.pendingScroll = csKeep
  panel.revealLink.setLen(0)

proc documentReady(panel: KosmoAgentPanel) {.slot.} =
  # Apply the offset before the first frame of the new document is drawn.
  if panel.closed or not panel.positionTranscript():
    return
  let weak = panel.unsafeWeakRef()
  let version = panel.scrollVersion
  scheduleMainThreadWork(
    proc(): bool =
      if not weak.isNil and not weak[].closed and weak[].scrollVersion == version:
        return weak[].positionTranscript()
  )

proc render(panel: KosmoAgentPanel, scroll: ChatScroll = csKeep, reveal = "") =
  var source =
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
        root, panel.positions, panel.expanded, panel.groups, active = panel.busy()
      )
  if panel.sendFailed:
    source.add "\n\n**" & $panel.session.provider &
      " could not finish this message**\n\n"
    for line in panel.liveStatus.splitLines():
      source.add "> " & line.markdownText() & "  \n"
  panel.syncControls()
  if panel.markdownView.markdown() == source:
    return
  inc panel.scrollVersion
  if scroll != csArrival:
    panel.cancelArrival()
  panel.previousLength = panel.markdownView.textStorage().len
  panel.pendingScroll = scroll
  panel.revealLink = reveal
  panel.expectedY = panel.markdownView.scrollView().contentOffset().y
  panel.markdownView.updateMarkdown(source, preserveVisibleLayout = true)

proc jumpToLatest(panel: KosmoAgentPanel) =
  panel.cancelArrival()
  let scroll = panel.markdownView.scrollView()
  scroll.scrollTo(initPoint(0, scroll.maximumContentOffset().y))
  panel.expectedY = scroll.contentOffset().y

proc toggleGroup(panel: KosmoAgentPanel, key: string): bool =
  if panel.positions.len == 0:
    return
  for index, pos in panel.positions:
    if pos.groupSize > 0 and pos.commandKey() == key:
      if key in panel.groups:
        panel.groups.excl key
        for child in index ..< index + pos.groupSize:
          panel.expanded.del(panel.positions[child].commandKey())
        panel.render()
      else:
        panel.groups.incl key
        panel.render(reveal = AgentGroupLinkPrefix & key)
      return true

proc toggleCommand(panel: KosmoAgentPanel, key: string): bool =
  if panel.positions.len == 0:
    return
  if key in panel.expanded:
    panel.expanded.del(key)
    panel.render()
    return true
  for pos in panel.positions:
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
    panel.expanded[key] = item.command.id
    panel.render(reveal = AgentCommandLinkPrefix & key)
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
  if not panel.menuDirty and panel.menuSelection == panel.query.selected.key and
      panel.menuComposingNew == panel.composingNew:
    return
  panel.menuSelection = panel.query.selected.key
  panel.menuComposingNew = panel.composingNew
  panel.menuDirty = false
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

proc updateListing(panel: KosmoAgentPanel, sessions: seq[AgentSessionSummary]) =
  let hasOlder = sessions.len > panel.query.limit
  if panel.hasOlder != hasOlder:
    panel.hasOlder = hasOlder
    panel.olderButton.hidden = not hasOlder
    panel.historyPane.needsLayout = true
    panel.menuDirty = true
  if panel.sessions.len != min(sessions.len, panel.query.limit):
    panel.menuDirty = true
  elif not panel.menuDirty:
    for i, previous in panel.sessions:
      if not previous.sameChatRow(sessions[i]):
        panel.menuDirty = true
        break
  panel.sessions = sessions
  if panel.hasOlder:
    panel.sessions.setLen(panel.query.limit)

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

proc syncPending(panel: KosmoAgentPanel) =
  # Rebuild only on queue changes. Streaming output must leave an open menu alone.
  let
    count = panel.pending.prompts.len
    editing = panel.pending.editing
    menu = panel.pendingButton.menu()
  menu.clear()
  if count == 0:
    panel.pending = PromptQueue()
  else:
    panel.pending.selected = min(panel.pending.selected, count - 1)
    let offset = panel.pending.selected
    let label = (if panel.pending.paused: "Paused " else: "Pending ")
    panel.pendingButton.title =
      label & $(offset + 1) & "/" & $count & " · " &
      panel.pending.prompts[offset].text.strip().firstLine().truncated(80)
    for i, prompt in panel.pending.prompts:
      let action = actionSelector(sig"kosmo.selectPendingPrompt")
      let item = newMenuItem(
        $(i + 1) & ". " & prompt.text.strip().firstLine().truncated(90), action
      )
      item.validates = false
      item.state = (if i == offset: bsOn else: bsOff)
      item.target = newActionTarget(action, panel, i) do(
        panel: KosmoAgentPanel, index: int, sender: DynamicAgent
      ):
        if not panel.closed and not panel.pending.editing and
            index < panel.pending.prompts.len:
          panel.pending.selected = index
          panel.syncPending()
      menu.add(item)
  panel.pendingButton.hidden = count == 0
  panel.pendingButton.enabled = not editing
  panel.editButton.hidden = count == 0
  panel.editButton.title = (if editing: "Cancel" else: "Edit")
  panel.removeButton.hidden = count == 0
  panel.resumeButton.hidden = not panel.pending.paused
  panel.composerSplit.superview().needsLayout = true
  panel.composer.superview().needsLayout = true
  panel.syncControls()

proc draft(panel: KosmoAgentPanel): Draft =
  Draft(text: panel.composer.stringValue(), settings: panel.settings)

proc restoreDraft(panel: KosmoAgentPanel, draft: Draft) =
  panel.settings = draft.settings
  panel.syncSettings()
  panel.composer.restoreDraft(draft.text)

proc finishEdit(panel: KosmoAgentPanel) =
  if panel.pending.editing:
    panel.pending.editing = false
    panel.restoreDraft(move panel.pending.savedDraft)

proc editPending(panel: KosmoAgentPanel) =
  if panel.closed or panel.pending.prompts.len == 0:
    return
  if panel.pending.editing:
    panel.finishEdit()
  else:
    panel.pending.savedDraft = panel.draft()
    panel.pending.editing = true
    panel.restoreDraft(panel.pending.prompts[panel.pending.selected])
  panel.syncPending()
  let owner = panel.window()
  if owner of Window:
    discard Window(owner).makeFirstResponder(panel.composer.textView())
  panel.sendNext()

proc removePending(panel: KosmoAgentPanel) =
  if panel.closed or panel.pending.prompts.len == 0:
    return
  panel.finishEdit()
  panel.pending.prompts.delete(panel.pending.selected)
  panel.syncPending()
  panel.sendNext()

proc displayChat(panel: KosmoAgentPanel, session: AgentSession) =
  let sameSession = panel.hasSnapshot and panel.session.key == session.key
  let follow = panel.followsLatest()
  if not sameSession:
    panel.groups.clear()
    panel.expanded.clear()
    panel.sendFailed = false
    let draft = panel.draft()
    if draft.text.len > 0 or draft.settings != TurnSettings() or
        panel.pending.prompts.len > 0:
      # Returning to another chat never starts a turn on its own.
      panel.pending.paused = panel.pending.prompts.len > 0
      panel.drafts[panel.session.key] = (draft, move panel.pending)
  panel.session = session
  if not sameSession:
    var saved: tuple[draft: Draft, queue: PromptQueue]
    discard panel.drafts.pop(panel.session.key, saved)
    panel.pending = move saved.queue
    panel.restoreDraft(saved.draft)
    panel.syncPending()
  panel.hasSnapshot = true
  panel.rebuildSessionMenu()
  panel.updateHistory()
  panel.positions = session.chatPositions()
  if panel.expanded.len > 0:
    var retained: OpenCommands
    for pos in panel.positions:
      if pos.item < 0:
        continue
      let key = pos.commandKey()
      if key in panel.expanded:
        let item {.cursor.} = session.prompts[pos.prompt].items[pos.item]
        if item.kind == ciCommand and item.command.id == panel.expanded[key]:
          retained[key] = item.command.id
    panel.expanded = move retained
  let mode = (if not sameSession: csEnd
  elif follow: csArrival
  else: csKeep)
  panel.render(mode)

proc applySessions*(
    panel: KosmoAgentPanel, sessions: seq[AgentSessionSummary], session: AgentSession
) =
  ## Show a session listing and one parsed session, including test fixtures.
  if panel.isNil or panel.closed:
    return
  panel.updateListing(sessions)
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
    generation: uint64,
) {.slot.} =
  if not panel.closed and panel.client.isCurrent(generation):
    panel.loading = false
    panel.switchingChat = false
    panel.listingGeneration = generation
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
      panel.updateListing(sessions)
      panel.rebuildSessionMenu()
      panel.updateHistory()
      panel.syncControls()
    else:
      panel.awaitingTranscript = false
      if panel.query.selected.id.len > 0 and session.key == panel.query.selected.key:
        panel.query.selected.path = session.path
      panel.applySessions(sessions, session)
    if panel.pending.prompts.len > 0 and not panel.pending.paused and
        session.key == panel.session.key and session.turnAborted:
      panel.pending.paused = true
      panel.syncPending()
    panel.sendNext()
    if panel.refreshPending and getMonoTime() >= panel.refreshDeadline:
      panel.refresh()

proc refresh*(panel: KosmoAgentPanel) =
  ## Re-read the project's sessions and the displayed transcript.
  if panel.isNil or panel.closed or not panel.client.isOpen() or panel.sending:
    return
  panel.refreshPending = false
  panel.checking = false
  panel.loading = true
  panel.nextPoll = getMonoTime() + AgentPollInterval
  # Passive reads leave the displayed chat and its controls interactive.
  if panel.switchingChat:
    panel.syncControls()
  var query = panel.query
  if panel.session.provider == apClaude and panel.busy():
    query.workingClaude = panel.session.id
  panel.client.requestSessions(query)

proc scheduleRefresh*(panel: KosmoAgentPanel) =
  ## Coalesce transcript changes into one read.
  if panel.isNil or panel.closed or panel.sending:
    return
  panel.refreshPending = true
  panel.refreshDeadline = getMonoTime() + AgentRefreshDebounceInterval

proc transcriptsChecked(
    panel: KosmoAgentPanel, changed: bool, generation: uint64
) {.slot.} =
  if panel.closed or not panel.client.isCurrent(generation):
    return
  panel.checking = false
  panel.nextPoll = getMonoTime() + AgentPollInterval
  if changed and not panel.refreshPending:
    panel.refreshPending = true
    panel.refreshDeadline = getMonoTime()

proc pollTranscripts*(panel: KosmoAgentPanel): bool {.discardable.} =
  ## Refresh after a pending change, and periodically ask the worker whether
  ## the transcripts changed on disk. At most one check is in flight.
  if panel.isNil or panel.closed or not panel.client.isOpen() or panel.loading:
    return
  if panel.sending:
    if not panel.pumping:
      panel.pumping = true
      if panel.externalTurn.len > 0:
        panel.client.pollChat()
      else:
        let action = panel.pendingAction
        panel.pendingAction = chatPoll
        panel.client.pollChat(
          action, (if action == chatSteer: panel.steerDraft.text else: "")
        )
    return
  let now = getMonoTime()
  if panel.refreshPending and now >= panel.refreshDeadline:
    panel.refresh()
    return true
  if not panel.refreshPending and not panel.checking and now >= panel.nextPoll:
    panel.checking = true
    panel.client.checkForChanges(panel.query, panel.listingGeneration)

proc handleHookEvent*(panel: KosmoAgentPanel, event: AgentHookEvent): bool =
  ## Record a hook event for this project's sessions. Returns whether the
  ## event belongs to this panel's project.
  if panel.isNil or panel.closed:
    return
  let key: AgentKey = (event.provider, event.sessionId)
  # A Codex hook still reports the launch directory after a cross-project cd.
  # Use the worker's existing match, without resolving paths on the UI thread.
  if not panel.query.matches(event):
    if event.provider != apCodex or not panel.query.filter.includes(apCodex) or
        event.sessionId.len == 0:
      return
    if key != panel.session.key and not panel.sessions.anyIt(it.key == key):
      return
  result = true
  if event.sessionId.len > 0:
    var status = panel.statuses.getOrDefault(key)
    status.applyHookEvent(event)
    panel.statuses[key] = status
    if key != panel.session.key:
      panel.syncActivity()
    elif event.name in ["Interrupt", "SessionEnd"] and panel.pending.prompts.len > 0:
      panel.pending.paused = true
      panel.syncPending()
    else:
      panel.syncControls()
  if event.name in
      ["UserPromptSubmit", "Stop", "Interrupt", "SessionStart", "SessionEnd"] or
      event.changesFiles() or key != panel.session.key:
    panel.scheduleRefresh()

proc findEdit(panel: KosmoAgentPanel, editId: string): Option[AgentEdit] =
  for prompt in panel.session.prompts:
    for edit in prompt.edits:
      if edit.editId == editId:
        return some(edit)

proc showDiff(panel: KosmoAgentPanel, title, patch: string, directory = ""): bool =
  if patch.len == 0 or panel.diffHandler.isNil:
    return
  let root = (
    if directory.len > 0: directory
    elif panel.session.cwd.len > 0: panel.session.cwd
    else: panel.projectPath
  )
  panel.diffHandler(title, root, patch)

proc sessionPatch(panel: KosmoAgentPanel): string =
  ## Group a file's hunks across turns only when the user opens View all edits.
  let session {.cursor.} = panel.session
  let root = (if session.cwd.len > 0: session.cwd else: panel.projectPath)
  var edits: seq[AgentEdit]
  for span in session.changedTurns():
    let captured = session.turnDiffs.getOrDefault(session.prompts[span.a].turnId)
    if captured.patch.len == 0:
      for i in span:
        edits.add session.prompts[i].edits
      continue
    let directory = (if captured.root.len > 0: captured.root else: root)
    for file in parseGitDiff(captured.patch, directory).files:
      let path = absolutePath(file.path, directory)
      var patch = file.patch
      if directory != root:
        let relative = relativeDiffPath(path, root)
        let hunk = patch.find("\n@@ ")
        let boundary = (if hunk < 0: patch.len else: hunk)
        let header = patch[0 ..< boundary].replace("a/" & file.path, "a/" & relative)
        patch =
          header.replace("b/" & file.path, "b/" & relative) & patch[boundary .. ^1]
      if not patch.endsWith('\n'):
        patch.add '\n'
      edits.add AgentEdit(filePath: path, patch: patch, status: cesApplied)
  edits.combinedPatch()

proc openLink*(panel: KosmoAgentPanel, link: string): bool =
  ## Perform a `kosmo-agent:` link action.
  if panel.isNil or panel.closed:
    return
  if link.startsWith(AgentGroupLinkPrefix):
    return panel.toggleGroup(link[AgentGroupLinkPrefix.len .. ^1])
  elif link.startsWith(AgentCommandLinkPrefix):
    return panel.toggleCommand(link[AgentCommandLinkPrefix.len .. ^1])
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
    for span in panel.session.changedTurns():
      if $span.a == id or panel.session.prompts[span.a].id == id:
        let diff = panel.session.changesForTurn(span)
        let title =
          (if diff.workspace: "Workspace changes this turn" else: "Turn changes")
        return panel.showDiff(title, diff.patch, diff.root)
  elif link == AgentSessionLinkPrefix:
    return panel.showDiff("Session edits", panel.sessionPatch())

proc close*(panel: KosmoAgentPanel) {.slot.} =
  ## Cancel pending reads and stop delivering results to this panel.
  if panel.isNil or panel.closed:
    return
  if panel.sending:
    panel.client.pollChat(chatClose)
  panel.cancelArrival()
  panel.closed = true
  panel.drafts.clear()
  panel.pending = PromptQueue()
  panel.pendingButton.menu().clear()
  panel.sending = false
  panel.loading = false
  panel.refreshPending = false
  if panel.client.isOpen():
    panel.client.events.disconnect(modelsChanged, panel)
    panel.client.events.disconnect(chatProgress, panel)
    panel.client.events.disconnect(sessionsFinished, panel)
    panel.client.events.disconnect(transcriptsChecked, panel)
    panel.client.close()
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
    if not panel.sending and not panel.loading and not panel.refreshPending and
        not panel.markdownView.isMarkdownParsing() and
        not panel.markdownView.isMarkdownRendering() and
        not panel.markdownView.textView().layoutManager().isBackgroundLayoutPending():
      return true
    sleep(1)

proc `markdownStyle=`*(panel: KosmoAgentPanel, style: MarkdownStyle) =
  let appearance = panel.effectiveAppearance()
  panel.transcriptTheme = appearance.theme.generation()
  var chat = style.compactReaderStyle()
  chat.applyAppearanceColors(appearance)
  # A reply heading must never fold the following turns or tool rows.
  chat.staticHeadings = true
  chat.headingColor = chat.strongColor
  chat.mutedLinkPrefix = AgentLinkPrefix
  chat.justifiesParagraphs = false
  chat.quoteColor = chat.textColor
  chat.quoteBackgroundColor = chat.linkColor
  chat.quoteBackgroundColor.a *= 0.11'f32
  chat.ruleColor = chat.linkColor
  chat.ruleColor.a *= 0.6'f32
  chat.codeBlockStyle.outlineColor = chat.textColor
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
    Control(panel.filterButton), panel.sessionButton, panel.newChatButton,
    panel.latestButton, panel.refreshButton, panel.chatFilter, panel.chatList,
    panel.olderButton, panel.modelButton, panel.effortButton, panel.queueButton,
    panel.steerButton, panel.sendButton,
  ]:
    if not control.isNil and not control.isHiddenOrHasHiddenAncestor():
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
      refreshWidth = min(36.0'f32, availableWidth * 0.1)
      refreshX = bounds.size.width - inset - refreshWidth
      latestWidth = (if bounds.size.width >= 460: 72.0'f32 else: 0.0'f32)
      latestX = refreshX - gap - latestWidth
      actionsX = (if latestWidth > 0: latestX else: refreshX)
      filterWidth = min(125.0'f32, availableWidth * 0.26)
      sessionX = inset + filterWidth + gap
      spaceForChatControls = max(actionsX - 2 * gap - sessionX, 0)
      compactNewChat = spaceForChatControls < 300
      newChatWidth = (
        if compactNewChat: min(58.0'f32, spaceForChatControls * 0.45'f32)
        else: 124.0'f32
      )
      sessionWidth = spaceForChatControls - newChatWidth
      newChatX = sessionX + sessionWidth + gap
    panel.latestButton.hidden = latestWidth == 0
    panel.newChatButton.title = (if compactNewChat: "+" else: "+ New chat")
    panel.filterButton.setFrameFromLayout(rect(inset, 8, filterWidth, 28))
    panel.sessionButton.setFrameFromLayout(rect(sessionX, 8, sessionWidth, 28))
    panel.newChatButton.setFrameFromLayout(rect(newChatX, 8, newChatWidth, 28))
    panel.latestButton.setFrameFromLayout(rect(latestX, 8, latestWidth, 28))
    panel.refreshButton.setFrameFromLayout(rect(refreshX, 8, refreshWidth, 28))
    let hideHistory = bounds.size.width < ChatSplitMinimumWidth
    if panel.historyPane.isHidden != hideHistory:
      panel.historyPane.hidden = hideHistory
      panel.syncActivity()
    panel.chatSplit.setFrameFromLayout(
      rect(
        0,
        ChatToolbarHeight,
        bounds.size.width,
        max(0, bounds.size.height - ChatToolbarHeight),
      )
    )
    if not panel.historyPane.isHidden and not panel.initialDividerSet:
      panel.chatSplit.setPositionOfDivider(
        0, min(292.0'f32, bounds.size.width * 0.31'f32)
      )
      panel.initialDividerSet = true
    if panel.transcriptTheme != panel.effectiveAppearance().theme.generation():
      panel.markdownStyle = panel.markdownView.markdownStyle()
    panel.composer.syncComposerStyle()

protocol ChatHistoryLayout of ViewLayoutProtocol:
  method layoutSubviews(pane: ChatPane) =
    if pane.panel.isNil or pane.isHidden:
      return
    let
      panel = pane.panel{}
      size = pane.bounds().size
      fieldWidth = max(0.0'f32, size.width - 24)
      footer = (if panel.hasOlder: 44.0'f32 else: 0.0'f32)
    panel.chatFilter.setFrameFromLayout(rect(12, 6, fieldWidth, 28))
    if panel.hasOlder:
      panel.olderButton.setFrameFromLayout(rect(12, size.height - 36, fieldWidth, 28))
    panel.chatList.setFrameFromLayout(
      rect(0, 42, size.width, max(0.0'f32, size.height - 42 - footer))
    )

func compactComposer(width: float32): bool =
  width - 2 * min(12.0'f32, width * 0.05'f32) < 420

func pendingPromptRowHeight(panel: KosmoAgentPanel): float32 =
  (if panel.pending.prompts.len > 0: ComposerExtraRowHeight else: 0.0'f32)

protocol ChatConversationLayout of ViewLayoutProtocol:
  method layoutSubviews(pane: ChatPane) =
    if pane.panel.isNil:
      return
    let
      panel = pane.panel{}
      split = panel.composerSplit
      bounds = pane.bounds()
      available = max(0.0'f32, bounds.size.height - ComposerDividerThickness)
      footer =
        ComposerFooterHeight + panel.pendingPromptRowHeight() +
        (if bounds.size.width.compactComposer(): ComposerExtraRowHeight else: 0.0'f32)
      minComposer = footer + MinimumComposerHeight
    split.setPaneSizeLimits(
      0, min(MinimumTranscriptHeight, max(0.0'f32, available - minComposer))
    )
    split.setPaneSizeLimits(1, min(minComposer, available))
    split.setFrameFromLayout(bounds)
    if not panel.initialComposerDividerSet and available >= minComposer:
      let initialHeight = clamp(
        (bounds.size.height + ChatToolbarHeight) * 0.12'f32,
        MinimumComposerHeight,
        74.0'f32,
      )
      split.setPositionOfDivider(0, available - footer - initialHeight)
      panel.initialComposerDividerSet = true

protocol ChatComposerLayout of ViewLayoutProtocol:
  method layoutSubviews(pane: ChatPane) =
    if pane.panel.isNil:
      return
    let
      panel = pane.panel{}
      bounds = pane.bounds()
      inset = min(12.0'f32, bounds.size.width * 0.05'f32)
      gap = min(8.0'f32, bounds.size.width * 0.03'f32)
      composerWidth = max(0.0'f32, bounds.size.width - 2 * inset)
      right = bounds.size.width - inset
      rowY = bounds.size.height - 38
      sendWidth =
        min((if panel.busy(): 94.0'f32 else: 74.0'f32), composerWidth * 0.30'f32)
      followWidth = (
        if not panel.steerButton.isHidden: min(96.0'f32, composerWidth * 0.32'f32)
        elif not panel.queueButton.isHidden: sendWidth
        else: 0.0'f32
      )
      actionX = right - sendWidth - (if followWidth > 0: followWidth + gap
      else: 0)
      compact = bounds.size.width.compactComposer()
      settingsY = (if compact: rowY - ComposerExtraRowHeight else: rowY)
      settingsWidth = (if compact: composerWidth else: actionX - gap - inset)
      effortWidth = min(120.0'f32, settingsWidth * 0.43'f32)
      modelWidth = min(178.0'f32, max(0.0'f32, settingsWidth - effortWidth - gap))
      effortX = inset + modelWidth + gap
      labelX = (if compact: inset else: effortX + effortWidth + gap)
      labelWidth = max(0.0'f32, actionX - gap - labelX)
      pendingHeight = panel.pendingPromptRowHeight()
      height = max(0.0'f32, settingsY - 6 - pendingHeight)
    panel.queueButton.setFrameFromLayout(rect(actionX, rowY, followWidth, 28))
    panel.steerButton.setFrameFromLayout(rect(actionX, rowY, followWidth, 28))
    panel.modelButton.setFrameFromLayout(rect(inset, settingsY, modelWidth, 28))
    panel.effortButton.setFrameFromLayout(rect(effortX, settingsY, effortWidth, 28))
    if pendingHeight > 0:
      var x = right
      for button in [panel.removeButton, panel.editButton, panel.resumeButton]:
        if not button.isHidden:
          let width = min(74.0'f32, composerWidth * 0.20'f32)
          x -= width
          button.setFrameFromLayout(rect(x, 0, width, 28))
          x -= gap
      panel.pendingButton.setFrameFromLayout(
        rect(inset, 0, max(0.0'f32, x - inset), 28)
      )
    panel.composer.setFrameFromLayout(rect(inset, pendingHeight, composerWidth, height))
    panel.composerLabel.hidden = labelWidth < 64
    panel.composerLabel.setFrameFromLayout(rect(labelX, rowY, labelWidth, 28))
    panel.sendButton.setFrameFromLayout(rect(right - sendWidth, rowY, sendWidth, 28))
    panel.workingIndicator.setFrameFromLayout(rect(6, 6, 16, 16))

protocol StopIndicatorHitTesting of ViewProtocol:
  method pointInside(indicator: ProgressIndicator, point: Point): bool =
    # Let the entire Stop button receive clicks, including its spinner.
    false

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
  panel.sendFailed = false
  panel.composingNew = false
  panel.awaitingTranscript = false
  panel.query.filter = filter
  panel.query.limit = AgentSessionListLimit
  panel.query.selected = AgentSessionSummary()
  panel.filterButton.title = $filter
  panel.switchingChat = panel.client.isOpen()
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
  if panel.closed or panel.sending or panel.switchingChat or not panel.client.isOpen():
    return
  panel.composingNew = true
  panel.awaitingTranscript = false
  panel.liveStatus = ""
  panel.sendFailed = false
  panel.refreshPending = false
  panel.checking = false
  panel.client.cancelReads()
  panel.loading = false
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

proc beginPrompt(panel: KosmoAgentPanel, draft: Draft) =
  let prompt = draft.text
  panel.activeSettings = draft.settings
  let provider = panel.session.provider
  panel.checking = false
  panel.refreshPending = false
  panel.sendFailed = false
  panel.loading = false
  panel.sending = true
  panel.livePrompts = 1
  panel.pumping = true
  panel.composingNew = false
  panel.liveStatus = $provider & " · Starting…"
  panel.composer.superview().needsLayout = true
  if panel.session.title.len == 0:
    panel.session.title = prompt.firstLine().truncated(80)
  panel.query.selected = panel.currentSummary()
  panel.rebuildSessionMenu()
  panel.session.prompts.add AgentPrompt(
    text: prompt, timestamp: now().utc().format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  )
  panel.positions = panel.session.chatPositions()
  panel.render(csArrival)
  panel.client.sendPrompt(
    panel.query, panel.session.key, prompt, settings = draft.settings
  )

proc sendNext(panel: KosmoAgentPanel) =
  if panel.pending.prompts.len == 0 or panel.pending.paused or panel.pending.editing or
      panel.busy() or panel.loading or not panel.acceptsPrompt():
    return
  let prompt = panel.pending.prompts[0]
  panel.pending.prompts.delete(0)
  panel.pending.selected = max(0, panel.pending.selected - 1)
  panel.syncPending()
  panel.beginPrompt(prompt)

proc dispatchControl(panel: KosmoAgentPanel, action: ChatAction) =
  panel.sendFailed = false
  if panel.sending:
    # Let any outstanding read finish before writing to this turn.
    panel.pendingAction = action
    panel.pollTranscripts()
  else:
    panel.externalTurn = panel.externalTurnId()
    panel.query.selected = panel.currentSummary()
    panel.checking = false
    panel.loading = false
    panel.refreshPending = false
    panel.sending = true
    panel.pumping = true
    panel.client.sendPrompt(
      panel.query, panel.session.key, panel.steerDraft.text, action, panel.externalTurn
    )
  panel.syncControls()

proc sendMessage*(panel: KosmoAgentPanel, queue = false): bool =
  ## Immediate submissions never silently become pending prompts.
  if not panel.canSend():
    return
  let prompt = panel.draft()
  if panel.pending.editing:
    panel.pending.prompts[panel.pending.selected] = prompt
    panel.finishEdit()
    panel.syncPending()
    panel.sendNext()
  elif queue:
    if not panel.sending:
      panel.pinChat()
    panel.composer.stringValue = ""
    panel.pending.prompts.add prompt
    panel.syncPending()
    panel.sendNext()
  elif panel.busy():
    if not panel.canControl() or panel.steerDraft.text.len > 0:
      return
    panel.steerDraft = prompt
    panel.composer.stringValue = ""
    panel.dispatchControl(chatSteer)
  else:
    panel.composer.stringValue = ""
    panel.beginPrompt(prompt)
  true

proc stopChat*(panel: KosmoAgentPanel) =
  if not panel.busy() or not panel.canControl():
    return
  panel.stopping = true
  if panel.pending.prompts.len > 0:
    panel.pending.paused = true
    panel.syncPending()
  panel.dispatchControl(chatStop)

proc recoverPrompt(panel: KosmoAgentPanel, draft: Draft) =
  if panel.pending.prompts.len == 0 and panel.composer.stringValue().len == 0:
    panel.restoreDraft(draft)
  else:
    panel.pending.prompts.insert(draft, 0)
    if panel.pending.editing:
      inc panel.pending.selected
    panel.pending.paused = true
    panel.syncPending()

proc chatProgress(panel: KosmoAgentPanel, update: ChatUpdate) {.slot.} =
  if panel.closed or not panel.sending:
    return
  panel.pumping = false
  if update.steered:
    panel.steerDraft = Draft()
    inc panel.livePrompts
  elif panel.steerDraft.text.len > 0 and (update.done or update.controlError.len > 0):
    panel.recoverPrompt(move panel.steerDraft)
    if not update.stopped:
      panel.sendFailed = true
      panel.liveStatus = (
        if update.controlError.len > 0: update.controlError
        elif update.error.len > 0: update.error
        else:
        "The turn ended before the follow-up was confirmed. Check the chat before retrying."
      )
      panel.render()
  if panel.externalTurn.len > 0:
    if update.done:
      if panel.pendingAction == chatStop:
        panel.pendingAction = chatPoll
        panel.pumping = true
        panel.client.sendPrompt(
          panel.query, panel.session.key, "", chatStop, panel.externalTurn
        )
        return
      panel.sending = false
      panel.stopping = false
      panel.externalTurn = ""
      panel.sendFailed = update.error.len > 0
      panel.liveStatus = update.error
      panel.render()
      panel.refresh()
    return
  if update.sessionId.len > 0 and panel.session.id != update.sessionId:
    panel.session.id = update.sessionId
    panel.session.path = ""
    panel.query.selected = panel.currentSummary()
  let status = $panel.session.provider & " · " & update.activity
  if not update.done and not update.hasChanges() and
      (panel.liveStatus == status or panel.sendFailed):
    return
  if not panel.sendFailed:
    panel.liveStatus = status
  if update.hasChanges():
    let follow = panel.followsLatest()
    panel.session.prompts.applyChatUpdate(update)
    if update.diffChanged and update.turnId.len > 0:
      panel.session.turnDiffs[update.turnId] = update.diff
    panel.positions = panel.session.chatPositions()
    panel.render((if follow: csArrival else: csKeep))
  if update.done:
    panel.sending = false
    panel.pendingAction = chatPoll
    panel.composer.superview().needsLayout = true
    # Cancellation and process errors may arrive without a final Stop hook.
    if panel.sessionStatus().activity in {caWorking, caWaiting}:
      panel.statuses.del(panel.session.key)
    panel.stopping = false
    if not panel.sendFailed:
      panel.liveStatus = ""
    if update.stopped or update.error.len > 0 or panel.session.id.len == 0:
      panel.session.prompts.interruptCommands(update.stopped, panel.livePrompts)
      panel.liveStatus = (
        if update.stopped: "Stopped"
        elif update.error.len > 0: update.error
        else: "The agent did not return a session ID"
      )
      if panel.session.prompts[^1].items.len == 0 and update.diff.patch.len == 0:
        let draft = panel.session.prompts.pop().text
        panel.positions = panel.session.chatPositions()
        panel.recoverPrompt(Draft(text: draft, settings: panel.activeSettings))
      if panel.pending.prompts.len > 0:
        panel.pending.paused = true
        panel.syncPending()
      panel.composingNew = panel.session.id.len == 0
      if panel.composingNew:
        panel.session.title = ""
      panel.sendFailed = not update.stopped
      panel.render(csEnd)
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
      config = initMarkdownParserConfig(inlineCodeLanguage = chatSnippetLanguage),
      imageLoader = proc(url: string): ImageResource =
        nil,
    ),
    composer: newTextEditor(richText = false),
    newChatButton: newPopupMenuButton("+ New chat", newMenu("New chat")),
    sendButton: newButton("Send"),
    steerButton: newPopupMenuButton("Steer", newMenu("Send follow-up")),
    modelButton: newPopupMenuButton("Model", newMenu("Model")),
    effortButton: newPopupMenuButton("Effort", newMenu("Reasoning effort")),
    composerLabel: newLabel(),
    pendingButton: newPopupMenuButton("Pending", newMenu("Pending prompts")),
    queueButton: newButton("Queue"),
    editButton: newButton("Edit"),
    removeButton: newButton("Remove"),
    resumeButton: newButton("Resume"),
    chatSplit: newHorizontalSplitView(),
    composerSplit: newVerticalSplitView(),
    chatList: newChatList(),
    chatFilter: newTextField(),
    latestButton: newButton("Latest"),
    olderButton: newButton("Show older chats"),
    sessionButton: newPopupMenuButton("Latest session", newMenu("Agent Sessions")),
    refreshButton: newViewerRefreshButton("Refresh chats"),
    workingIndicator: newChatSpinner("kosmo.agent.working"),
    projectPath: projectPath,
    loading: reads,
    switchingChat: reads,
    menuDirty: true,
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
  result.newChatButton.accessibilityLabel = "New chat"
  result.newChatButton.toolTip = "New chat"
  result.sendButton.accessibilityIdentifier = "kosmo.agent.send"
  result.composer.connect(textDidChange, result, composerChanged)
  result.chatFilter.placeholder = "Search chats"
  result.chatFilter.accessibilityIdentifier = "kosmo.agent.chatSearch"
  result.olderButton.hidden = true
  result.olderButton.accessibilityIdentifier = "kosmo.agent.older"
  result.latestButton.accessibilityIdentifier = "kosmo.agent.latest"
  result.latestButton.toolTip = "Jump to the latest message in this chat"
  result.chatFilter.connect(textDidChange, result, filterChanged)
  result.chatList.connect(nimkitTables.selectionDidChange, result, chatSelected)
  result.arrival = newAnimation(initDuration(milliseconds = 200))
  result.arrival.connect(progressChanged, result, advanceArrival)
  result.markdownView.connect(markdownDidLayoutDocument, result, documentReady)
  result.sessionButton.accessibilityIdentifier = "kosmo.agent.session"
  result.modelButton.accessibilityIdentifier = "kosmo.agent.model"
  result.effortButton.accessibilityIdentifier = "kosmo.agent.effort"
  result.spinnerAnimation = newAnimation(initDuration(seconds = 1), loopCount = -1)
  result.spinnerAnimation.connect(progressChanged, result, advanceSpinners)
  result.connect(viewWillMoveToWindow, result, moveSpinner)
  var weakPanel: BackRef[KosmoAgentPanel]
  weakPanel.target = result
  result.historyPane = ChatPane(panel: weakPanel)
  let
    conversation = ChatPane(panel: weakPanel)
    composerPane = ChatPane(panel: weakPanel)
  for pane in [result.historyPane, conversation, composerPane]:
    pane.initViewFields()
    pane.clipsToBounds = true
  discard result.historyPane.withProtocol(ChatHistoryLayout)
  discard conversation.withProtocol(ChatConversationLayout)
  discard composerPane.withProtocol(ChatComposerLayout)
  result.composerSplit.accessibilityIdentifier = "kosmo.agent.composerSplit"
  result.composerSplit.dividerThickness = ComposerDividerThickness
  result.composerSplit.addPane(result.markdownView)
  result.composerSplit.addPane(composerPane)
  conversation.addSubview(result.composerSplit)
  result.chatSplit.accessibilityIdentifier = "kosmo.agent.split"
  result.chatSplit.addPane(result.historyPane, minSize = 170)
  result.chatSplit.addPane(conversation, minSize = 360)
  for view in [View(result.chatFilter), result.chatList, result.olderButton]:
    result.historyPane.addSubview(view)
  for view in [
    View(result.composer), result.composerLabel, result.sendButton,
    result.pendingButton, result.queueButton, result.steerButton, result.editButton,
    result.removeButton, result.resumeButton, result.modelButton, result.effortButton,
  ]:
    composerPane.addSubview(view)
  for view in [
    View(result.filterButton), result.sessionButton, result.newChatButton,
    result.latestButton, result.refreshButton, result.chatSplit,
  ]:
    result.addSubview(view)
  discard result.workingIndicator.withProtocol(StopIndicatorHitTesting)
  result.sendButton.addSubview(result.workingIndicator)
  result.pendingButton.accessibilityIdentifier = "kosmo.agent.pending"
  result.pendingButton.toolTip = "Select a pending prompt to edit or remove"
  result.queueButton.accessibilityIdentifier = "kosmo.agent.queue"
  result.queueButton.action = actionSelector(sig"kosmo.queuePrompt")
  result.queueButton.target = newActionTarget(result.queueButton.action, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    discard panel.sendMessage(queue = true)
  result.steerButton.accessibilityIdentifier = "kosmo.agent.steer"
  result.steerButton.action = actionSelector(sig"kosmo.steerPrompt")
  result.steerButton.target = newActionTarget(result.steerButton.action, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    discard panel.sendMessage()
  for queue in [false, true]:
    let action = actionSelector(sig"kosmo.sendFollowUp")
    let item = newMenuItem((if queue: "Queue" else: "Steer"), action)
    item.validates = false
    var modifiers = (when defined(macosx): {kmCommand} else: {kmControl})
    if queue:
      modifiers.incl kmShift
    item.setKeyEquivalent(keyEnter, modifiers)
    item.target = newActionTarget(action, result, queue) do(
      panel: KosmoAgentPanel, queue: bool, sender: DynamicAgent
    ):
      discard panel.sendMessage(queue = queue)
    result.steerButton.menu().add(item)
  result.editButton.action = actionSelector(sig"kosmo.editPrompt")
  result.editButton.target = newActionTarget(result.editButton.action, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    panel.editPending()
  result.removeButton.action = actionSelector(sig"kosmo.removePrompt")
  result.removeButton.target = newActionTarget(result.removeButton.action, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    panel.removePending()
  result.resumeButton.action = actionSelector(sig"kosmo.resumePrompts")
  result.resumeButton.target = newActionTarget(result.resumeButton.action, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    if panel.pending.paused and not panel.pending.editing and panel.acceptsPrompt():
      panel.pending.paused = false
      panel.syncPending()
      panel.sendNext()
  for provider in AgentProvider:
    discard result.newChatButton.menu().add(newChatItem(weakPanel, provider))
  result.sendButton.action = actionSelector(sig"kosmo.sendAgentMessage")
  result.sendButton.target = newActionTarget(result.sendButton.action) do(
    sender: DynamicAgent
  ):
    if not weakPanel.isNil:
      if weakPanel{}.busy():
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
          event.modifiers - {kmShift} ==
          (when defined(macosx): {kmCommand} else: {kmControl}) and
          panel.composerFocused():
        discard panel.sendMessage(queue = kmShift in event.modifiers)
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
    result.client = initAgentSessionClient(programs)
    let events = result.client.events
    connectThreaded(events, modelsChanged, result, KosmoAgentPanel.modelsChanged())
    connectThreaded(events, chatProgress, result, KosmoAgentPanel.chatProgress())
    connectThreaded(
      events, transcriptsChecked, result, KosmoAgentPanel.transcriptsChecked()
    )
    connectThreaded(
      events, sessionsFinished, result, KosmoAgentPanel.sessionsFinished()
    )
    result.refresh()
