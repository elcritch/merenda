## Kosmo chat presentation and interaction for the agent session service.

import
  std/[algorithm, monotimes, options, os, sequtils, sets, strutils, tables, times, uri]
import sigils/[core, threadProxies, threads]
import merenda/nimkit/core as nimkitCore
import merenda/nimkit/tables as nimkitTables
import merenda/nimkit/[containers, drawing, themes]
import
  merenda/nimkit/
    [accessibility, app, controls, mainthread, responder, text, view, viewgeometry]
from merenda/nimkit/terminal import resolveTerminalFileLocation
import ../services/agentsessions
import ./readerpresentation
import ./themetargets
import ./scrolling
import ./panehost
import ../foundation/backrefs
import ../foundation/urls as urls

import ./[chatdocument, chatlist, github, ratemeters, viewerbuttons, viewersearch]
from ./gitdiff import parseGitDiff

export agentsessions, chatdocument, chatlist

const
  KosmoAgentTabIdentifier* = "kosmo.agent"
  KosmoAgentDiffTabIdentifier* = "kosmo.agentDiff"
  AgentPollInterval = initDuration(seconds = 1)
  AgentRefreshDebounceInterval = initDuration(milliseconds = 150)
  ChatSplitMinimumWidth = 740.0'f32
  ChatHistoryAnimationDuration = initDuration(milliseconds = 200)
  ChatToolbarHeight = 44.0'f32
  ComposerDividerThickness = 6.0'f32
  ComposerVerticalGap = 6.0'f32
  MinimumComposerHeight = 32.0'f32
  MinimumTranscriptHeight = 100.0'f32
  ComposerFooterHeight = 44.0'f32
  ComposerExtraRowHeight = 34.0'f32
  PendingRowHeight = 26.0'f32
  MaxVisiblePrompts = 3
  MaxIdleChats = 3 ## Finished chats that keep their client for a quick follow-up.
  BackgroundPollInterval = initDuration(milliseconds = 250)
  RateReadInterval = initDuration(seconds = 30)
    ## How often a listing rereads Codex's recorded capacity.

type
  ChatScroll = enum
    csKeep
    csEnd
    csArrival

  ChatHistoryVisibility = enum
    chAutomatic
    chShown
    chHidden

  ChatPane = ref object of View
    panel: BackRef[KosmoAgentPanel]

  AgentPanelDelegate = ref object of DynamicAgent
    panel: BackRef[KosmoAgentPanel]

  AgentDiffHandler* = proc(title, rootPath, patch: string): bool {.closure.}
    ## Show a unified diff produced by agent edits.

  AgentOpenFileHandler* = proc(path: string): bool {.closure.}

  AgentWebLinkHandler* = proc(link: string): bool {.closure.}

  AgentTerminalHandler* = proc(directory, command: string): bool {.closure.}
    ## Run a command in a new terminal tab.

  AgentDestinations* = object
    hosts*: seq[string]
    recent*, connected*: seq[RemoteProject]

  AgentRemotePicker* = object
    destinations*: proc(): AgentDestinations {.closure.}
    select*: proc(project: RemoteProject) {.closure.}
    clearHistory*: proc() {.closure.}

  AgentProfileHandler* = proc(provider: AgentProvider, directory: string) {.closure.}
    ## Remember the account folder the person chose for a client.

  AgentKeyEquivalentHandler* = proc(event: KeyEvent): bool {.closure.}

  Draft = object
    text: string
    settings: TurnSettings

  ChatSetting = enum
    csModel
    csEffort
    csAccess
    csPriority

  PromptQueue = object
    prompts: seq[Draft]
    selected: int
    paused, editing: bool
    savedDraft: Draft

  LiveChat = ref object
    ## A conversation with its own runner. Several chats can run at once.
    runner: AgentChatRunner
    session: AgentSession
    prompt: string ## The prompt that started the current turn.
    started: times.Time
    lastUsed, nextBackgroundPoll: MonoTime
    directory: string ## The account folder the chat's client runs with.
    settings: TurnSettings
    pendingAction: ChatAction
    steerDraft: Draft
    externalTurn: string
    promptCount: int
    visible, running, stopping, pumping, awaitingTranscript, failed: bool
    background: bool ## The client still works for this chat after its turn.
    backgroundWork: string
    status: string
    outputTokens: int ## Reported by the client during this turn.
    approvals: seq[AgentApproval] ## Requests the turn waits on.
    answers: seq[tuple[id: string, decision: AgentApprovalDecision]] ## Unsent.

  KosmoAgentPanel* = ref object of View
    markdownView*: MarkdownView
    transcriptTheme: ThemeGeneration
    composer*: TextEditor
    newChatButton*: Button
    newChatProvider: AgentProvider
    profileButton*: PopupMenuButton
    fiveHourMeter*, weeklyMeter*: RateMeter
    rateLimits: Table[(AgentProvider, string), AgentRateLimits]
    nextRateRead: MonoTime
    sendButton*: Button
    steerButton*, modelButton*, effortButton*, accessButton*, priorityButton*:
      PopupMenuButton
    catalogs: array[AgentProvider, AgentCatalog]
    catalogsRequested, catalogsLoaded: set[AgentProvider]
    settings: TurnSettings
    chats: seq[LiveChat] ## Chats with a runner, running or kept for reuse.
    composerLabel: Label
    client: AgentSessionClient
    remoteProfiles: seq[AgentProfile]
    remotePicker: AgentRemotePicker
    onRemoteReady*: proc() {.closure.}
    connectionStatus: string
    composingNew: bool
    liveStatus*: string
    drafts: Table[AgentKey, tuple[draft: Draft, queue: PromptQueue]]
    pending: PromptQueue
    pendingTable*: TableView
    pendingLabel: Label
    pendingHeight: float32
    queueButton*, editButton*, removeButton*, resumeButton*: Button
    sessionButton*: PopupMenuButton
    chatSplit*, composerSplit*: SplitView
    initialComposerDividerSet: bool
    historyPane: ChatPane
    historyButton*: Button
    historyVisibility: ChatHistoryVisibility
    historyWidth, historyStartWidth, historyAnimatedWidth: float32
    historyAnimation: Animation
    restoreHistoryDivider: bool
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
    turnIdle: bool ## The displayed Claude turn's transcript stopped changing.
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
    webLinkHandler: AgentWebLinkHandler
    terminalHandler: AgentTerminalHandler
    profileHandler: AgentProfileHandler
    keyEquivalentHandler: AgentKeyEquivalentHandler
    pendingSearchRange: Option[TextRange]

proc refresh*(panel: KosmoAgentPanel)
proc sendNext(panel: KosmoAgentPanel)
proc syncPending(panel: KosmoAgentPanel)
proc syncActivity(panel: KosmoAgentPanel)
proc syncSettings(panel: KosmoAgentPanel)
proc syncProfiles(panel: KosmoAgentPanel, destinations = AgentDestinations())
proc pollRemote(panel: KosmoAgentPanel)
proc reconnect*(panel: KosmoAgentPanel)

func remoteConnection*(panel: KosmoAgentPanel): ProjectConnection =
  panel.client.remote

func live(panel: KosmoAgentPanel): LiveChat =
  ## The displayed chat's runner state, or nil.
  for chat in panel.chats:
    if chat.visible:
      return chat

func chatFor(panel: KosmoAgentPanel, key: AgentKey): LiveChat =
  ## The chat with a runner for `key`, or nil. New chats have no ID yet.
  if key.id.len > 0:
    for chat in panel.chats:
      if chat.session.key == key:
        return chat

func profileDirectory*(panel: KosmoAgentPanel, provider: AgentProvider): string =
  ## The account folder that the tab lists chats from and starts new ones with.
  case provider
  of apClaude: panel.query.claudeDirectory
  of apCodex: panel.query.codexDirectory

func chatQuery(panel: KosmoAgentPanel, chat: LiveChat): SessionQuery =
  ## The tab's query with the account folder the chat started with.
  result = panel.query
  if chat.directory.len > 0:
    case chat.session.provider
    of apClaude:
      result.claudeDirectory = chat.directory
    of apCodex:
      result.codexDirectory = chat.directory

proc syncRateMeters(panel: KosmoAgentPanel) =
  ## Show the displayed client's remaining five-hour and weekly capacity.
  let
    provider = panel.session.provider
    chat = panel.live
    directory = (if chat.isNil: panel.profileDirectory(provider)
    else: chat.directory)
    limits = panel.rateLimits.getOrDefault((provider, directory))
    now = getTime().toUnix()
    before = (panel.fiveHourMeter.isHidden, panel.weeklyMeter.isHidden)
  panel.fiveHourMeter.showWindow("5h", "Five-hour limit", limits.fiveHour, now)
  panel.weeklyMeter.showWindow("wk", "Weekly limit", limits.weekly, now)
  if before != (panel.fiveHourMeter.isHidden, panel.weeklyMeter.isHidden) and
      not panel.fiveHourMeter.superview().isNil:
    panel.fiveHourMeter.superview().needsLayout = true

proc closeChat(panel: KosmoAgentPanel, chat: LiveChat) =
  ## End the chat's client process, including any background work.
  if chat.runner.isOpen():
    if chat.runner.remote.isNil:
      chat.runner.events.disconnect(chatProgress, panel)
    if not panel.closed or chat.runner.remote.isNil:
      chat.runner.close()
  let index = panel.chats.find(chat)
  if index >= 0:
    panel.chats.delete(index)

proc trimIdleChats(panel: KosmoAgentPanel) =
  ## Release the least recently used kept clients beyond a few. Running
  ## chats, background work and the displayed chat stay.
  var idle: seq[LiveChat]
  for chat in panel.chats:
    if not chat.running and not chat.background and not chat.visible and
        not chat.awaitingTranscript:
      idle.add chat
  if idle.len > MaxIdleChats:
    idle.sort(
      proc(a, b: LiveChat): int =
        cmp(a.lastUsed, b.lastUsed)
    )
    for chat in idle[0 ..< idle.len - MaxIdleChats]:
      panel.closeChat(chat)

func sending*(panel: KosmoAgentPanel): bool =
  ## Whether the currently displayed chat has a turn running in this tab.
  let live = panel.live
  not live.isNil and live.running

func runningChats*(panel: KosmoAgentPanel): int =
  ## Turns running in this tab, in any chat.
  for chat in panel.chats:
    if chat.running:
      inc result

func backgroundWork*(panel: KosmoAgentPanel): string =
  ## What the displayed chat's client still does after its turn, such as
  ## "1 subagent working", or empty.
  let live = panel.live
  if not live.isNil and live.background:
    result = live.backgroundWork

func chatChoices(panel: KosmoAgentPanel): seq[AgentSessionSummary] =
  result = panel.sessions
  for chat in panel.chats:
    let session {.cursor.} = chat.session
    if session.id.len > 0 and panel.query.filter.includes(session.provider) and
        not result.anyIt(it.key == session.key):
      result.insert(
        AgentSessionSummary(
          provider: session.provider,
          id: session.id,
          title: session.title,
          modified: chat.started,
        ),
        0,
      )

func sessionStatus(panel: KosmoAgentPanel): AgentSessionStatus =
  if not panel.client.remote.isNil and not panel.client.isOpen():
    return
  result = panel.statuses.getOrDefault(panel.session.key)
  if panel.sending and panel.live.approvals.len > 0:
    result.activity = caWaiting
    result.detail = "Waiting for approval"
  elif (panel.sending and result.activity != caWaiting) or (
    result.activity == caUnknown and panel.session.activeTurn.isSome and
    not panel.turnIdle
  ):
    result.activity = caWorking

proc refreshTurnIdle(panel: KosmoAgentPanel): bool =
  ## Stop showing an open Claude turn from another client once its transcript
  ## goes quiet. Returns whether that changed.
  let idle =
    panel.session.provider == apClaude and panel.session.activeTurn.isSome and
    panel.session.modified.claudeTurnIdle(getTime())
  result = idle != panel.turnIdle
  panel.turnIdle = idle

func tabTitle*(panel: KosmoAgentPanel): string =
  ## The document title, including the displayed session's live activity.
  let name = (
    if panel.session.id.len == 0 and not panel.composingNew and not panel.sending:
    "Agents"
    elif panel.session.provider == apClaude: "Claude"
    else: "Codex"
  )
  result = name & " · " & panel.projectPath.lastPathPart()
  if not panel.client.remote.isNil:
    result.add " · " & panel.client.remote.project.host
  let activity = panel.sessionStatus().activity
  if activity in {caWorking, caWaiting}:
    result.add " · " & activity.activityTitle()

proc updateHistory(panel: KosmoAgentPanel) =
  panel.chatList.updateChats(
    panel.chatChoices(), panel.chatFilter.stringValue, panel.session.key
  )

proc chooseChat(panel: KosmoAgentPanel, selected: AgentSessionSummary) =
  if panel.closed:
    return
  panel.composingNew = false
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

const SendShortcut = (when defined(macosx): "Return" else: "Enter")

const QueueShortcut = (when defined(macosx): "⇧Return" else: "Shift+Enter")

const NewlineShortcut = (when defined(macosx): "⌃Return" else: "Ctrl+Enter")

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
  let live = panel.live
  panel.client.isOpen() and not panel.closed and not (not live.isNil and live.stopping) and
    not panel.switchingChat and panel.session.errorMessage.len == 0 and
    (panel.session.path.len == 0 or panel.session.id.len > 0)

func canStartChat(panel: KosmoAgentPanel): bool =
  ## Running turns continue in their own chats, but a new chat without a
  ## session ID yet can't be told apart from another new chat.
  not panel.closed and not panel.switchingChat and panel.client.isOpen() and
    not panel.chats.anyIt(it.running and it.session.id.len == 0)

proc canSend(panel: KosmoAgentPanel, queue = false): bool =
  panel.acceptsPrompt() and panel.composer.stringValue().strip().len > 0

func externalTurnId(panel: KosmoAgentPanel): string =
  if panel.session.provider == apCodex and panel.session.id.len > 0:
    result = panel.session.activeTurn.get("")
    if result.len == 0:
      result = panel.sessionStatus().turnId

func canControl(panel: KosmoAgentPanel): bool =
  let live = panel.live
  panel.client.isOpen() and not panel.closed and not panel.switchingChat and
    not (not live.isNil and live.stopping) and
    (panel.sending or panel.externalTurnId.len > 0)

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

func defaultTitle(title: string): string =
  (if title.len > 0: "Provider default · " & title else: "Provider default")

func serviceTierTitle(tier: string): string =
  case tier
  of "default":
    "Standard"
  of "fast", "priority":
    "Priority"
  else:
    tier.capitalizeAscii()

proc chatSettings(panel: KosmoAgentPanel): TurnSettings =
  ## The menu choices that continue the displayed chat's model and effort.
  panel.catalogs[panel.session.provider].chatSettings(panel.session.settings)

proc addSettingsItem(
    panel: KosmoAgentPanel,
    menu: Menu,
    title: string,
    selected: bool,
    setting: tuple[field: ChatSetting, value: string],
) =
  let action = actionSelector(sig"kosmo.chatSetting")
  let item = newMenuItem(title, action)
  item.validates = false
  item.state = (if selected: bsOn else: bsOff)
  item.target = newActionTarget(action, panel, setting) do(
    panel: KosmoAgentPanel,
    setting: tuple[field: ChatSetting, value: string],
    sender: DynamicAgent
  ):
    case setting.field
    of csModel:
      panel.settings.model = setting.value
    of csEffort:
      panel.settings.effort = setting.value
    of csAccess:
      panel.settings.access = setting.value
    of csPriority:
      panel.settings.serviceTier = setting.value
    panel.pinChat()
    panel.syncSettings()
  menu.add(item)

proc syncSettings(panel: KosmoAgentPanel) =
  # Rebuild these menus only on a selection, catalog, or conversation change.
  let
    provider = panel.session.provider
    catalog = panel.catalogs[provider]
    defaults = catalog.defaults
    defaultModel =
      (if defaults.model.len > 0: catalog.modelTitle(defaults.model)
      else: "")
  let modelMenu = panel.modelButton.menu()
  modelMenu.clear()
  panel.addSettingsItem(
    modelMenu, defaultModel.defaultTitle(), panel.settings.model.len == 0, (csModel, "")
  )
  var more: Menu
  for model in catalog.models:
    let menu = (
      if not model.more: modelMenu
      elif more.isNil:
        more = newMenu("More models")
        more
      else: more
    )
    panel.addSettingsItem(
      menu, model.title, panel.settings.model == model.id, (csModel, model.id)
    )
  let model = panel.settings.model
  if model.len > 0 and catalog.findModel(model) < 0:
    # The client no longer lists a model that this chat or an earlier pick used.
    panel.addSettingsItem(modelMenu, catalog.modelTitle(model), true, (csModel, model))
  if not more.isNil:
    let item = newMenuItem("More models")
    item.submenu = more
    modelMenu.add(item)
  panel.modelButton.title = (
    if model.len > 0: catalog.modelTitle(model)
    elif defaultModel.len > 0: defaultModel
    else: "Model"
  )
  panel.modelButton.toolTip =
    "Model for the next turn · " &
    (if model.len > 0: catalog.modelTitle(model)
    else: defaultModel.defaultTitle())

  let
    index = catalog.findModel((if model.len > 0: model else: defaults.model))
    efforts = (
      if index >= 0: catalog.models[index].efforts
      elif provider == apClaude: ClaudeEfforts
      else: CommonEfforts
    )
    defaultEffort = (
      if defaults.effort.len > 0: defaults.effort
      elif index >= 0: catalog.models[index].defaultEffort
      else: ""
    )
  if panel.settings.effort notin efforts:
    panel.settings.effort = ""
  let effortMenu = panel.effortButton.menu()
  effortMenu.clear()
  let effortDefault = (if defaultEffort.len > 0: defaultEffort.effortTitle()
  else: "")
  panel.addSettingsItem(
    effortMenu,
    effortDefault.defaultTitle(),
    panel.settings.effort.len == 0,
    (csEffort, ""),
  )
  for level in efforts:
    panel.addSettingsItem(
      effortMenu, level.effortTitle(), level == panel.settings.effort, (csEffort, level)
    )
  panel.effortButton.title = (
    if panel.settings.effort.len > 0: panel.settings.effort.effortTitle()
    elif effortDefault.len > 0: effortDefault
    else: "Effort"
  )
  panel.effortButton.toolTip =
    "Reasoning effort for the next turn · " & (
      if panel.settings.effort.len > 0: panel.settings.effort.effortTitle()
      else: effortDefault.defaultTitle()
    )
  panel.effortButton.enabled =
    efforts.len > 0 and not panel.switchingChat and not panel.closed

  let
    access = panel.settings.access
    accessDefault =
      (if defaults.access.len > 0: provider.accessTitle(defaults.access)
      else: "")
    accessMenu = panel.accessButton.menu()
  accessMenu.clear()
  panel.addSettingsItem(
    accessMenu, accessDefault.defaultTitle(), access.len == 0, (csAccess, "")
  )
  for choice in provider.accessChoices():
    panel.addSettingsItem(
      accessMenu, choice.title, access == choice.id, (csAccess, choice.id)
    )
  panel.accessButton.title = (
    if access.len > 0: provider.accessTitle(access)
    elif accessDefault.len > 0: accessDefault
    else: "Permissions"
  )
  var detail = accessDefault.defaultTitle()
  for choice in provider.accessChoices():
    if choice.id == access:
      detail = choice.title & " · " & choice.detail
  panel.accessButton.toolTip = "Permissions for the next turn · " & detail

  panel.priorityButton.hidden = provider != apCodex
  if provider == apCodex:
    let
      menu = panel.priorityButton.menu()
      tier = panel.settings.serviceTier
      defaultTier = defaults.serviceTier.serviceTierTitle()
    menu.clear()
    panel.addSettingsItem(
      menu, defaultTier.defaultTitle(), tier.len == 0, (csPriority, "")
    )
    for choice in ["default", "fast"]:
      panel.addSettingsItem(
        menu, choice.serviceTierTitle(), tier == choice, (csPriority, choice)
      )
    panel.priorityButton.title = (
      if tier.len > 0: tier.serviceTierTitle()
      elif defaultTier.len > 0: defaultTier
      else: "Priority"
    )
    panel.priorityButton.toolTip =
      "Priority for the next turn · " &
      (if tier.len > 0: tier.serviceTierTitle()
      else: defaultTier.defaultTitle())
  if not panel.priorityButton.superview().isNil:
    panel.priorityButton.superview().needsLayout = true

proc followChatSettings(panel: KosmoAgentPanel, before: TurnSettings) =
  ## Keep the menus on the chat's model and effort until the person picks
  ## others. `before` is `chatSettings()` prior to the change.
  let current = panel.chatSettings()
  if current == before:
    return
  if panel.settings.model == before.model and panel.settings.effort == before.effort and
      not panel.pending.editing:
    panel.settings.model = current.model
    panel.settings.effort = current.effort
  panel.syncSettings()

proc requestCatalog(panel: KosmoAgentPanel) =
  ## Ask the displayed chat's client for its models once per panel.
  let provider = panel.session.provider
  if provider notin panel.catalogsRequested and panel.client.isOpen() and
      (not panel.client.remote.isNil or dirExists(panel.query.project)):
    panel.catalogsRequested.incl provider
    panel.client.requestCatalog(panel.query, provider)

proc reloadCatalogs*(panel: KosmoAgentPanel) =
  ## Ask the clients for their models again, such as after an upgrade.
  panel.catalogsRequested = {}
  panel.catalogsLoaded = {}
  panel.requestCatalog()

func catalogLoaded*(panel: KosmoAgentPanel, provider: AgentProvider): bool =
  ## Whether the client answered, or its fallback replaced the built-in list.
  provider in panel.catalogsLoaded

proc catalogChanged(
    panel: KosmoAgentPanel, provider: AgentProvider, catalog: AgentCatalog
) {.slot.} =
  if panel.closed:
    return
  let before = panel.chatSettings()
  panel.catalogs[provider] = catalog
  panel.catalogsLoaded.incl provider
  if provider == panel.session.provider:
    panel.followChatSettings(before)
    panel.syncSettings()

proc rateLimitsRead(
    panel: KosmoAgentPanel, directory: string, limits: AgentRateLimits
) {.slot.} =
  if not panel.closed and directory == panel.query.codexDirectory and
      panel.rateLimits.mgetOrPut((apCodex, directory), AgentRateLimits()).merge(limits):
    panel.syncRateMeters()

proc syncSubmission(panel: KosmoAgentPanel) =
  let
    editing = panel.pending.editing
    busy = panel.busy()
    enabled = panel.canSend()
    available = panel.canControl()
    guidance =
      "Use the " & $panel.session.provider &
      " client running this chat to steer or stop it."
  let canSteer =
    busy and not editing and available and
    (not panel.sending or panel.live.steerDraft.text.len == 0)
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
  panel.queueButton.enabled = panel.canSend(queue = not editing)
  panel.queueButton.toolTip = (
    if editing: "Save pending prompt · " & SendShortcut
    else: "Queue for the next turn · " & QueueShortcut
  )
  panel.sendButton.title = (if busy: "Stop" elif editing: "Save" else: "Send")
  panel.sendButton.enabled = (if busy: available else: enabled)
  panel.sendButton.toolTip = (
    if not busy:
      panel.sendButton.title & " · " & SendShortcut & "   New line · " &
        NewlineShortcut
    elif available or (panel.sending and panel.live.stopping):
    "Interrupt the current turn"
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

func durationText(elapsed: Duration): string =
  let seconds = max(0'i64, elapsed.inSeconds)
  result = (
    if seconds < 60: $seconds & "s"
    elif seconds < 3600: $(seconds div 60) & "m " & $(seconds mod 60) & "s"
    else: $(seconds div 3600) & "h " & $(seconds mod 3600 div 60) & "m"
  )

func tokenText(count: int): string =
  result = (
    if count < 1000: $count
    elif count < 1_000_000: formatFloat(count / 1000, ffDecimal, 1) & "k"
    else: formatFloat(count / 1_000_000, ffDecimal, 1) & "M"
  )

proc promptTime(timestamp: string): times.Time =
  if timestamp.len >= 19:
    try:
      result = parse(timestamp[0 .. 18], "yyyy-MM-dd'T'HH:mm:ss", utc()).toTime()
    except CatchableError:
      discard

proc progressText(panel: KosmoAgentPanel): string =
  ## Like Claude Code's status line: "Using Bash… (4m 6s · ↓ 38.1k tokens)".
  var
    activity = "Working"
    started: times.Time
    tokens: int
  if panel.sending:
    let parts = panel.live.status.split(" · ", 1)
    if parts.len == 2 and parts[1].len > 0:
      activity = parts[1]
    started = panel.live.started
    tokens = panel.live.outputTokens
  elif panel.sessionStatus().activity == caWorking and panel.session.prompts.len > 0:
    # A turn running in another client, timed from its latest prompt.
    let prompt = panel.session.prompts[^1]
    started = prompt.timestamp.promptTime()
    tokens = prompt.outputTokens
  else:
    return
  result = activity & "…"
  var details: seq[string]
  if started != times.Time():
    details.add durationText(getTime() - started)
  if tokens > 0:
    details.add "↓ " & tokenText(tokens) & " tokens"
  if details.len > 0:
    result.add " (" & details.join(" · ") & ")"

proc composerStatus(panel: KosmoAgentPanel): string =
  result = (
    if panel.pending.editing: "Editing pending prompt"
    elif panel.sendFailed: "Message failed"
    elif panel.sending and panel.live.stopping: "Stopping…"
    elif panel.sending and panel.live.steerDraft.text.len > 0: "Sending follow-up…"
    elif panel.sending and panel.live.approvals.len > 0: "Waiting for approval"
    elif panel.sessionStatus().activity == caWaiting: caWaiting.activityTitle()
    elif not panel.busy() and panel.liveStatus.len == 0 and not panel.live.isNil and
      panel.live.background:
      panel.live.backgroundWork & "…"
    elif not panel.busy(): panel.liveStatus
    else: panel.progressText()
  )

  if panel.connectionStatus.len > 0:
    result = panel.connectionStatus & (if result.len > 0: " · " & result
    else: "")

proc syncActivity(panel: KosmoAgentPanel) =
  discard panel.refreshTurnIdle()
  let
    now = getTime()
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
      let chat = panel.chatFor(entry.key)
      let active = (
        if entry.key == panel.session.key:
          working or (not chat.isNil and chat.background)
        elif not chat.isNil and (chat.running or chat.background):
          activity != caWaiting
        elif activity == caUnknown:
          entry.working and
            not (entry.provider == apClaude and entry.modified.claudeTurnIdle(now))
        else: activity == caWorking
      )
      if active:
        rows.add row
  panel.chatList.updateWorkingRows(move rows)
  if panel.needsSpinner() != panel.spinnerAnimation.isRunning():
    panel.moveSpinner(panel.window())

proc wantsHistory(panel: KosmoAgentPanel): bool =
  case panel.historyVisibility
  of chAutomatic:
    panel.bounds().size.width >= ChatSplitMinimumWidth
  of chShown:
    true
  of chHidden:
    false

proc syncHistoryButton(panel: KosmoAgentPanel) =
  let title = (if panel.wantsHistory(): "Hide chat history" else: "Show chat history")
  if panel.historyButton.title != title:
    panel.historyButton.title = title
    panel.historyButton.accessibilityLabel = title
    panel.historyButton.toolTip = title

proc stopHistoryAnimation(panel: KosmoAgentPanel) =
  if panel.historyAnimation.isRunning():
    let owner = panel.window()
    if owner of Window:
      discard Window(owner).stopAnimation(panel.historyAnimation)
    else:
      panel.historyAnimation.stop()
    panel.restoreHistoryDivider = true
    panel.needsLayout = true

proc historyWindowChanging(panel: KosmoAgentPanel, owner: Responder) {.slot.} =
  panel.stopHistoryAnimation()

proc historyWidths(
    panel: KosmoAgentPanel
): tuple[minimum, preferred, maximum, chat: float32] =
  let
    width = max(
      0.0'f32,
      panel.chatSplit.bounds().size.width - panel.chatSplit.dividerRect(0).size.width,
    )
    chat = min(360.0'f32, width * 0.60'f32)
    minimum = min(170.0'f32, width * 0.34'f32)
    preferred = (
      if panel.historyWidth > 0: panel.historyWidth
      else: min(292.0'f32, width * 0.31'f32)
    )
  let maximum = width - chat
  (minimum, clamp(preferred, minimum, maximum), maximum, chat)

proc animateHistory(panel: KosmoAgentPanel, progress: float32) {.slot.} =
  let
    target = (if panel.wantsHistory(): panel.historyWidths().preferred
    else: 0.0'f32)
    fraction = easeInOutTiming().easedProgress(progress)
  panel.historyAnimatedWidth =
    panel.historyStartWidth + (target - panel.historyStartWidth) * fraction
  panel.needsLayout = true

proc finishHistoryAnimation(panel: KosmoAgentPanel) {.slot.} =
  panel.needsLayout = true

proc toggleChatHistory(panel: KosmoAgentPanel) =
  if panel.closed:
    return
  panel.layoutSubtreeIfNeeded()
  let
    showing = panel.wantsHistory()
    currentWidth = (
      if panel.historyPane.isHidden: 0.0'f32
      else: panel.chatSplit.positionOfDivider(0)
    )
  if showing and not panel.historyAnimation.isRunning():
    panel.historyWidth = currentWidth
  panel.stopHistoryAnimation()
  panel.historyVisibility = (if showing: chHidden else: chShown)
  panel.historyStartWidth = currentWidth
  panel.historyAnimatedWidth = currentWidth
  panel.restoreHistoryDivider = true
  panel.syncHistoryButton()
  let owner = panel.window()
  if owner of Window:
    discard Window(owner).startAnimation(panel.historyAnimation)
  panel.needsLayout = true

proc layoutHistory(panel: KosmoAgentPanel, frame: Rect) =
  let split = panel.chatSplit
  # Only collapse on crossing the threshold. The button can still open history
  # while narrow, and an explicitly hidden sidebar stays hidden when widened.
  if split.frame().size.width >= ChatSplitMinimumWidth and
      frame.size.width < ChatSplitMinimumWidth:
    if panel.historyVisibility == chShown:
      panel.historyVisibility = chAutomatic
    panel.stopHistoryAnimation()
  let
    wantsOpen = panel.wantsHistory()
    animating = panel.historyAnimation.isRunning()
    hide = not wantsOpen and not animating
    wasHidden = panel.historyPane.isHidden
  if hide and not wasHidden and not panel.restoreHistoryDivider:
    panel.historyWidth = split.positionOfDivider(0)
  if wasHidden != hide:
    panel.historyPane.hidden = hide
    panel.syncActivity()
  split.setFrameFromLayout(frame)
  let widths = panel.historyWidths()
  split.setPaneSizeLimits(1, widths.chat)
  if animating:
    let width = min(panel.historyAnimatedWidth, widths.maximum)
    split.setPaneSizeLimits(0, width, width)
  else:
    split.setPaneSizeLimits(0, widths.minimum)
    if wantsOpen and (wasHidden or panel.restoreHistoryDivider):
      split.setPositionOfDivider(0, widths.preferred)
    panel.restoreHistoryDivider = false
  panel.syncHistoryButton()

proc syncControls(panel: KosmoAgentPanel) =
  discard panel.refreshTurnIdle()
  panel.syncRateMeters()
  let available = not panel.closed
  panel.chatList.enabled = available
  panel.historyButton.enabled = available
  panel.newChatButton.enabled = available and panel.canStartChat()
  panel.resumeButton.enabled = not panel.pending.editing and panel.acceptsPrompt()
  panel.composer.editable =
    not panel.closed and panel.client.isOpen() and
    (not panel.switchingChat or panel.hasSnapshot)
  panel.syncSubmission()
  panel.modelButton.enabled = not panel.closed and not panel.switchingChat
  panel.effortButton.enabled =
    panel.modelButton.enabled and panel.effortButton.menu().len > 1
  panel.accessButton.enabled = panel.modelButton.enabled
  panel.priorityButton.enabled = panel.modelButton.enabled
  panel.composerLabel.text = panel.composerStatus()
  panel.composerLabel.toolTip = panel.liveStatus
  if not panel.client.remote.isNil:
    panel.composerLabel.toolTip =
      panel.connectionStatus & " · " & panel.projectPath & "\n" &
      panel.client.remote.diagnostic & "\n" & panel.liveStatus
  panel.olderButton.enabled = available and not panel.switchingChat
  panel.latestButton.enabled = not panel.closed and panel.positions.len > 0
  panel.refreshButton.enabled = available and not panel.switchingChat
  if not panel.client.remote.isNil:
    panel.refreshButton.toolTip = (
      if panel.client.remote.mode == disconnected: "Reconnect via SSH"
      else: "Refresh chats"
    )
  panel.filterButton.enabled = available
  for index, item in panel.filterButton.menu().items():
    item.state = (if index == ord(panel.query.filter): bsOn else: bsOff)
  panel.sessionButton.enabled =
    available and (
      panel.sessions.len > 0 or panel.chats.anyIt(it.session.id.len > 0) or
      panel.query.selected.id.len > 0
    )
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
    if not panel.client.remote.isNil and not panel.client.isOpen():
      if panel.client.remote.mode == connecting:
        "Connecting to " & panel.client.remote.project.host.markdownCode() & "…"
      else:
        "**SSH disconnected**\n\n" &
          panel.client.remote.diagnostic.strip().markdownCode() &
          "\n\nClick Refresh to reconnect."
    elif panel.session.prompts.len == 0 and panel.session.path.len == 0 and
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
  let live = panel.live
  if not live.isNil and (live.running or live.background) and live.approvals.len > 0:
    source.add approvalMarkdown(panel.session.provider, live.approvals)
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

func resumeCommand*(session: AgentKey): string =
  ## The command that continues a chat in its client's terminal interface.
  ## Resuming by ID works even before a Kosmo chat's first turn finishes and
  ## `showInResumePicker` lists it in Claude Code's `--resume` picker.
  if session.id.len > 0:
    result =
      (
        case session.provider
        of apClaude: "claude --resume "
        of apCodex: "codex resume "
      ) & quoteShell(session.id)

proc resumeCommand(panel: KosmoAgentPanel, session: AgentKey): string =
  result = session.resumeCommand()
  if result.len == 0:
    return
  let
    chat = panel.chatFor(session)
    provider = session.provider
    directory = (if chat.isNil: panel.profileDirectory(provider)
    else: chat.directory)
  if directory.len > 0 and
      (not panel.client.remote.isNil or directory != defaultDirectory(provider)):
    let key = (if provider == apClaude: "CLAUDE_CONFIG_DIR" else: "CODEX_HOME")
    result = "env " & key & "=" & quoteShell(directory) & " " & result

  if not panel.client.remote.isNil:
    let cwd = (
      if not chat.isNil and chat.session.cwd.len > 0: chat.session.cwd
      elif panel.session.key == session and panel.session.cwd.len > 0: panel.session.cwd
      else: panel.projectPath
    )
    result = panel.client.remote.project.sshCommand(
      "cd " & quoteShell(cwd) & " && exec " & result
    )

proc continueInTerminal(
    panel: KosmoAgentPanel, session: AgentKey, cwd: string
): bool {.discardable.} =
  let command = panel.resumeCommand(session)
  if panel.closed or panel.terminalHandler.isNil or command.len == 0:
    return
  let directory = (
    if not panel.client.remote.isNil: getHomeDir()
    elif dirExists(cwd): cwd
    else: panel.projectPath
  )
  let chat = panel.chatFor(session)
  if not chat.isNil and not chat.running and not chat.background and
      session.provider == apClaude:
    # Release a kept Claude process so the terminal can resume the chat.
    panel.closeChat(chat)
  panel.terminalHandler(directory, command)

proc continueInTerminal*(panel: KosmoAgentPanel): bool {.discardable.} =
  ## Open the displayed chat in its client's terminal interface, in the
  ## directory the chat started in.
  panel.continueInTerminal(panel.session.key, panel.session.cwd)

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
  let command = panel.session.key.resumeCommand()
  if command.len > 0 and not panel.terminalHandler.isNil:
    let action = actionSelector(sig"kosmo.continueAgentChat")
    let item = newMenuItem("Continue in Terminal", action)
    item.validates = false
    item.target = newActionTarget(action, panel) do(
      panel: KosmoAgentPanel, sender: DynamicAgent
    ):
      panel.continueInTerminal()
    discard menu.add(item)
  if panel.hasOlder:
    let older = newMenuItem(panel.olderButton.title, panel.olderButton.action)
    older.validates = false
    older.target = panel.olderButton.target
    discard menu.add(older)
  for summary in panel.chatChoices():
    let title =
      (if summary.title.len > 0: summary.title else: summary.id) & " — " &
      summary.modified.displayTime()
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

protocol PendingPromptSource of TableViewDataSource:
  method numberOfRows(delegate: AgentPanelDelegate, tableView: TableView): int =
    if not delegate.panel.isNil:
      result = delegate.panel{}.pending.prompts.len

  method textForCell(
      delegate: AgentPanelDelegate, tableView: TableView, row: int, column: TableColumn
  ): string =
    if not delegate.panel.isNil:
      let panel = delegate.panel{}
      if row in 0 ..< panel.pending.prompts.len:
        let preview = panel.pending.prompts[row].text.strip().firstLine()
        result = $(row + 1) & ".  " & preview.truncated(160)

protocol PendingPromptDelegate of TableViewDelegate:
  method didSelectTableRow(
      delegate: AgentPanelDelegate, tableView: TableView, row: int
  ) =
    if not delegate.panel.isNil:
      let panel = delegate.panel{}
      if not panel.pending.editing and row in 0 ..< panel.pending.prompts.len:
        panel.pending.selected = row

  method shouldEditCell(
      delegate: AgentPanelDelegate, tableView: TableView, row: int, column: TableColumn
  ): bool =
    discard # Editing uses the composer and its model and effort controls.

  method performRowReorder(
      delegate: AgentPanelDelegate,
      tableView: TableView,
      rows: seq[int],
      target: DraggingDropTarget,
  ): bool =
    if delegate.panel.isNil or rows.len != 1:
      return
    let panel = delegate.panel{}
    if panel.closed or panel.pending.editing:
      return
    let destination =
      adjustedReorderInsertionIndex(rows, tableView.insertionIndexForDropTarget(target))
    let prompt = move panel.pending.prompts[rows[0]]
    panel.pending.prompts.delete(rows[0])
    panel.pending.prompts.insert(prompt, destination)
    panel.pending.selected = destination
    tableView.reloadData()
    tableView.selectedIndex = destination
    true

proc newPendingTable(delegate: AgentPanelDelegate): TableView =
  result = newTableView()
  discard delegate.withProtocol(PendingPromptSource)
  discard delegate.withProtocol(PendingPromptDelegate)
  result.addColumn(newTableColumn("prompt", "Message", sizingPolicy = tcspFlexible))
  result.columnSizing = tvcsFill
  result.showsHeader = false
  result.rowHeight = PendingRowHeight
  result.selectionMode = tsmSingle
  result.accessibilityIdentifier = "kosmo.agent.pending"
  result.accessibilityLabel = "Queued messages"
  result.toolTip = "Drag a message to change the send order"
  result.scrollView.controlScrollMultiplier = KosmoControlScrollMultiplier
  result.dataSource = delegate
  result.delegate = delegate
  result.hidden = true

proc syncPending(panel: KosmoAgentPanel) =
  let
    count = panel.pending.prompts.len
    table = panel.pendingTable
  # A turn can finish, or the chat can change, while a row is being dragged.
  if not table.draggingSession().isNil:
    table.draggingSession().cancelDraggingSession()
  if count == 0:
    panel.pending = PromptQueue()
  else:
    panel.pending.selected = min(panel.pending.selected, count - 1)
    panel.pendingLabel.text =
      (if panel.pending.paused: "Paused" else: "Queued") & " (" & $count & ")"
  let editing = panel.pending.editing
  panel.pendingLabel.hidden = count == 0
  table.hidden = count == 0
  table.enabled = not editing
  table.allowsRowReordering = count > 1 and not editing
  table.reloadData()
  if count > 0:
    table.selectedIndex = panel.pending.selected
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
  for chat in panel.chats:
    chat.visible = (
      (chat.visible and sameSession) or (
        not panel.composingNew and session.id.len > 0 and session.key == chat.session.key
      )
    )
  if not sameSession:
    panel.groups.clear()
    panel.expanded.clear()
    panel.sendFailed = false
    panel.liveStatus = ""
    let draft = panel.draft()
    if draft.text.len > 0 or draft.settings != panel.chatSettings() or
        panel.pending.prompts.len > 0:
      # Returning to another chat never starts a turn on its own.
      panel.pending.paused = panel.pending.prompts.len > 0
      panel.drafts[panel.session.key] = (draft, move panel.pending)
  let before = panel.chatSettings()
  panel.session = session
  let live = panel.live
  if not live.isNil:
    panel.sendFailed = live.failed
    panel.liveStatus = live.status
  if not sameSession:
    var saved: tuple[draft: Draft, queue: PromptQueue]
    if not panel.drafts.pop(panel.session.key, saved):
      saved.draft.settings = panel.chatSettings()
    panel.pending = move saved.queue
    panel.restoreDraft(saved.draft)
    panel.syncPending()
    panel.requestCatalog()
  else:
    panel.followChatSettings(before)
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

proc showRecordedChat(panel: KosmoAgentPanel, session: AgentSession) =
  if session.id.len == 0 and session.path.len == 0 and session.errorMessage.len == 0 and
      session.prompts.len == 0:
    let provider = (if panel.query.filter == afClaude: apClaude else: apCodex)
    panel.displayChat(AgentSession(provider: provider))
  else:
    panel.displayChat(session)

proc applySessions*(
    panel: KosmoAgentPanel, sessions: seq[AgentSessionSummary], session: AgentSession
) =
  ## Show a session listing and one parsed session, including test fixtures.
  if panel.isNil or panel.closed:
    return
  panel.updateListing(sessions)
  panel.showRecordedChat(session)

func transcriptCaughtUp(recorded, live: AgentSession): bool =
  recorded.key == live.key and recorded.prompts.len >= live.prompts.len and (
    live.prompts.len == 0 or live.prompts[^1].items.len == 0 or
    recorded.prompts[^1].items.len > 0
  )

proc sessionsFinished(
    panel: KosmoAgentPanel,
    project: string,
    sessions: seq[AgentSessionSummary],
    session: AgentSession,
    generation: uint64,
) {.slot.} =
  if not panel.closed and panel.client.isCurrent(generation):
    panel.loading = false
    panel.listingGeneration = generation
    if panel.query.filter.includes(apCodex) and getMonoTime() >= panel.nextRateRead:
      panel.nextRateRead = getMonoTime() + RateReadInterval
      panel.client.requestRateLimits(panel.query.codexDirectory)
    panel.query.project = project
    panel.projectPath = project
    panel.updateListing(sessions)
    let selected = panel.query.selected
    let chat: LiveChat = (
      if panel.composingNew: nil
      elif not panel.live.isNil and panel.live.running and selected.id.len == 0:
      panel.live
      elif selected.id.len > 0: panel.chatFor(selected.key)
      else: panel.chatFor(session.key)
    )
    let live = panel.live
    if panel.composingNew or
        (not live.isNil and live.running and not panel.switchingChat):
      panel.rebuildSessionMenu()
      panel.updateHistory()
      panel.syncControls()
    elif not chat.isNil and (
      chat.running or session.key != chat.session.key or
      (chat.awaitingTranscript and not transcriptCaughtUp(session, chat.session))
    ):
      # The selected chat may be running before a transcript is discoverable.
      panel.displayChat(chat.session)
    else:
      if not chat.isNil:
        if chat.awaitingTranscript:
          panel.menuDirty = true
        chat.awaitingTranscript = false
      if selected.id.len > 0 and session.key == selected.key:
        panel.query.selected.path = session.path
      panel.showRecordedChat(session)
    panel.switchingChat = false
    panel.syncControls()
    if panel.pending.prompts.len > 0 and not panel.pending.paused and
        session.key == panel.session.key and session.turnAborted:
      panel.pending.paused = true
      panel.syncPending()
    panel.sendNext()
    if panel.refreshPending and getMonoTime() >= panel.refreshDeadline:
      panel.refresh()

proc refresh*(panel: KosmoAgentPanel) =
  ## Re-read the project's sessions and the displayed transcript.
  if panel.isNil or panel.closed:
    return
  if not panel.client.isOpen():
    if not panel.client.remote.isNil and panel.client.remote.mode == disconnected:
      panel.reconnect()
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
  for chat in panel.chats:
    if chat.running and chat.externalTurn.len == 0 and chat.session.id.len > 0:
      query.liveChats.add chat.session.key
  panel.client.requestSessions(query)

proc scheduleRefresh*(panel: KosmoAgentPanel) =
  ## Coalesce transcript changes into one read.
  if panel.isNil or panel.closed:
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
  if panel.isNil or panel.closed:
    return
  if not panel.client.remote.isNil:
    panel.pollRemote()
  if panel.refreshTurnIdle():
    panel.syncControls()
  if not panel.client.isOpen():
    return
  if panel.busy():
    let status = panel.composerStatus()
    if panel.composerLabel.text != status:
      panel.composerLabel.text = status
  let now = getMonoTime()
  for chat in panel.chats:
    if (chat.running or (chat.background and now >= chat.nextBackgroundPoll)) and
        not chat.pumping:
      if not chat.runner.remote.isNil:
        # The host polls even while detached. Only send explicit controls.
        if chat.pendingAction == chatPoll and chat.answers.len == 0:
          continue
      chat.pumping = chat.runner.remote.isNil
      # Background work, such as a subagent, reports through the transcript.
      chat.nextBackgroundPoll = now + BackgroundPollInterval
      if chat.externalTurn.len > 0:
        chat.runner.pollChat()
      elif chat.pendingAction == chatPoll and chat.answers.len > 0:
        let answer = chat.answers[0]
        chat.answers.delete(0)
        chat.runner.pollChat(
          chatApprove, approval = answer.id, decision = answer.decision
        )
      else:
        let action = chat.pendingAction
        chat.pendingAction = chatPoll
        chat.runner.pollChat(
          action, (if action == chatSteer: chat.steerDraft.text else: "")
        )
  if panel.loading or panel.sending:
    return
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
  if not panel.client.remote.isNil:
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
      if event.name in ["Interrupt", "SessionEnd"] and key in panel.drafts:
        let queue = addr panel.drafts[key].queue
        queue[].paused = queue[].prompts.len > 0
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

proc answerApproval*(
    panel: KosmoAgentPanel, id: string, decision: AgentApprovalDecision
): bool {.discardable.} =
  ## Answer a request that the displayed chat's client waits on, during its
  ## turn or from background work such as a subagent.
  if panel.isNil or panel.closed:
    return
  let live = panel.live
  if live.isNil or not (live.running or live.background):
    return
  for i, approval in live.approvals:
    if approval.id == id:
      live.approvals.delete(i)
      live.answers.add (id, decision)
      panel.render()
      panel.pollTranscripts()
      return true

func approvals*(panel: KosmoAgentPanel): seq[AgentApproval] =
  ## Requests the displayed chat's client waits on.
  let live = panel.live
  if not live.isNil and (live.running or live.background):
    result = live.approvals

proc openChatReference(panel: KosmoAgentPanel, link: string): bool =
  let url = urls.initUrl(link)
  if url.isHttpUrl():
    return not panel.webLinkHandler.isNil and panel.webLinkHandler(link)
  if panel.openFileHandler.isNil:
    return
  let
    base = (if dirExists(panel.session.cwd): panel.session.cwd else: panel.projectPath)
    reference = link.split({'?', '#'}, maxsplit = 1)[0]
    fileUrl = urls.initUrl(reference)
  var path: string
  if fileUrl.scheme() == "file":
    path = fileUrl.localFilePath(base)
  elif not fileUrl.hasScheme() and fileUrl.host().len == 0:
    path = fileUrl.decodedPath().expandTilde()
  else:
    # A bare filename followed by a line can look like a URL scheme.
    let suffix = parseUri(reference).path
    if fileUrl.host().len == 0 and suffix.len > 0 and
        suffix.allCharsInSet(Digits + {':'}):
      path = decodeUrl(reference, decodePlus = false)
  if path.len == 0 or '\0' in path:
    return
  if not path.isAbsolute():
    if base.len == 0:
      return
    path = base / path

  let anchor = parseUri(link).anchor
  if anchor.len > 1 and anchor[0] == 'L' and anchor[1 .. ^1].allCharsInSet(Digits) and
      fileExists(path):
    let location = path & ":" & anchor[1 .. ^1]
    if resolveTerminalFileLocation(location, base).isSome:
      return panel.openFileHandler(location)
  if dirExists(path) or resolveTerminalFileLocation(path, base).isSome:
    return panel.openFileHandler(path)

proc openLink*(panel: KosmoAgentPanel, link: string): bool =
  ## Perform a chat action or open a file or web reference from the transcript.
  if panel.isNil or panel.closed:
    return
  if link.startsWith(AgentApprovalLinkPrefix):
    let (valid, decision, id) = link.parseApprovalLink()
    return valid and panel.answerApproval(id, decision)
  elif link.startsWith(AgentGroupLinkPrefix):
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
  elif not link.startsWith(AgentLinkPrefix):
    return panel.openChatReference(link)

proc close*(panel: KosmoAgentPanel) {.slot.} =
  ## Cancel pending reads and stop delivering results to this panel.
  if panel.isNil or panel.closed:
    return
  panel.cancelArrival()
  panel.stopHistoryAnimation()
  panel.closed = true
  panel.drafts.clear()
  panel.pending = PromptQueue()
  panel.pendingTable.dataSource = DynamicAgent(nil)
  panel.pendingTable.delegate = DynamicAgent(nil)
  while panel.chats.len > 0:
    panel.closeChat(panel.chats[^1])
  panel.loading = false
  panel.refreshPending = false
  if not panel.client.remote.isNil:
    panel.client.close()
  elif panel.client.isOpen():
    panel.client.catalogs.disconnect(catalogChanged, panel)
    panel.client.catalogs.disconnect(rateLimitsRead, panel)
    panel.client.events.disconnect(sessionsFinished, panel)
    panel.client.events.disconnect(transcriptsChecked, panel)
    panel.client.close()
  panel.expanded.clear()
  panel.remotePicker = AgentRemotePicker()
  panel.onRemoteReady = nil
  panel.diffHandler = nil
  panel.openFileHandler = nil
  panel.webLinkHandler = nil
  panel.terminalHandler = nil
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

proc `webLinkHandler=`*(panel: KosmoAgentPanel, handler: AgentWebLinkHandler) =
  panel.webLinkHandler = handler

proc `terminalHandler=`*(panel: KosmoAgentPanel, handler: AgentTerminalHandler) =
  panel.terminalHandler = handler

proc `profileHandler=`*(panel: KosmoAgentPanel, handler: AgentProfileHandler) =
  panel.profileHandler = handler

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
    Control(panel.historyButton), panel.filterButton, panel.sessionButton,
    panel.profileButton, panel.newChatButton, panel.latestButton, panel.refreshButton,
    panel.chatFilter, panel.chatList, panel.olderButton, panel.pendingTable,
    panel.editButton, panel.removeButton, panel.resumeButton, panel.modelButton,
    panel.effortButton, panel.accessButton, panel.priorityButton, panel.queueButton,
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
      delegate: AgentPanelDelegate, textView: TextView, link: string, range: TextRange
  ): bool =
    if not delegate.panel.isNil:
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
      historyButtonWidth = min(36.0'f32, availableWidth * 0.12'f32)
      filterX = inset + historyButtonWidth + gap
      filterWidth = min(125.0'f32, availableWidth * 0.24'f32)
      sessionX = filterX + filterWidth + gap
      chatWidth = max(actionsX - 3 * gap - sessionX, 0)
      compactNewChat = chatWidth < 240
      newChatWidth =
        (if compactNewChat: min(32.0'f32, chatWidth * 0.24'f32)
        else: 60.0'f32)
      profileWidth = min(190.0'f32, (chatWidth - newChatWidth) * 0.55'f32)
      sessionWidth = chatWidth - newChatWidth - profileWidth
      profileX = sessionX + sessionWidth + gap
      newChatX = profileX + profileWidth + gap
    panel.latestButton.hidden = latestWidth == 0
    panel.newChatButton.title = (if compactNewChat: "+" else: "New")
    panel.historyButton.setFrameFromLayout(rect(inset, 8, historyButtonWidth, 28))
    panel.filterButton.setFrameFromLayout(rect(filterX, 8, filterWidth, 28))
    panel.sessionButton.setFrameFromLayout(rect(sessionX, 8, sessionWidth, 28))
    panel.newChatButton.setFrameFromLayout(rect(newChatX, 8, newChatWidth, 28))
    panel.profileButton.setFrameFromLayout(rect(profileX, 8, profileWidth, 28))
    panel.latestButton.setFrameFromLayout(rect(latestX, 8, latestWidth, 28))
    panel.refreshButton.setFrameFromLayout(rect(refreshX, 8, refreshWidth, 28))
    panel.layoutHistory(
      rect(
        0,
        ChatToolbarHeight,
        bounds.size.width,
        max(0, bounds.size.height - ChatToolbarHeight),
      )
    )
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
      # Slide the list behind its clip during the transition. Reflow it only
      # when the user resizes the open split.
      width = (
        if panel.historyAnimation.isRunning(): panel.historyWidths().preferred
        else: size.width
      )
      fieldWidth = max(0.0'f32, width - 24)
      footer = (if panel.hasOlder: 44.0'f32 else: 0.0'f32)
    panel.chatFilter.setFrameFromLayout(rect(12, 6, fieldWidth, 28))
    if panel.hasOlder:
      panel.olderButton.setFrameFromLayout(rect(12, size.height - 36, fieldWidth, 28))
    panel.chatList.setFrameFromLayout(
      rect(0, 42, width, max(0.0'f32, size.height - 42 - footer))
    )

func queueHeight(panel: KosmoAgentPanel, available: float32): float32 =
  if panel.pending.prompts.len == 0:
    return
  let
    chrome = ComposerExtraRowHeight + ComposerVerticalGap + 2
      # Actions, gap and table border.
    space =
      available - MinimumTranscriptHeight - MinimumComposerHeight - ComposerVerticalGap -
      ComposerFooterHeight - ComposerExtraRowHeight - chrome
    rows = min(
      panel.pending.prompts.len,
      clamp(int(space / PendingRowHeight), 1, MaxVisiblePrompts),
    )
  chrome + float32(rows) * PendingRowHeight

protocol ChatConversationLayout of ViewLayoutProtocol:
  method layoutSubviews(pane: ChatPane) =
    if pane.panel.isNil:
      return
    let
      panel = pane.panel{}
      split = panel.composerSplit
      bounds = pane.bounds()
      available = max(0.0'f32, bounds.size.height - ComposerDividerThickness)
      pendingHeight = panel.queueHeight(available)
      reservedHeight =
        ComposerVerticalGap + ComposerFooterHeight + pendingHeight +
        ComposerExtraRowHeight
      minComposer = reservedHeight + MinimumComposerHeight
      change = pendingHeight - panel.pendingHeight
      divider = (if change != 0: split.positionOfDivider(0) else: 0.0'f32)
    panel.pendingHeight = pendingHeight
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
      split.setPositionOfDivider(0, available - reservedHeight - initialHeight)
      panel.initialComposerDividerSet = true
    elif change != 0 and panel.initialComposerDividerSet:
      # Take the queue's space from the transcript, keeping the editor height.
      split.setPositionOfDivider(0, divider - change)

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
      settingsY = rowY - ComposerExtraRowHeight
      pendingHeight = panel.pendingHeight
      # Leave room for the focus ring below the clipped pane's divider.
      editorY = ComposerVerticalGap + pendingHeight
      height = max(0.0'f32, settingsY - ComposerVerticalGap - editorY)
    panel.queueButton.setFrameFromLayout(rect(actionX, rowY, followWidth, 28))
    panel.steerButton.setFrameFromLayout(rect(actionX, rowY, followWidth, 28))
    let
      settings = [
        panel.modelButton, panel.effortButton, panel.accessButton, panel.priorityButton
      ]
      preferredWidths = [178.0'f32, 112.0'f32, 148.0'f32, 104.0'f32]
      lastSetting = (if panel.priorityButton.isHidden: 2 else: 3)
    var preferred = 0.0'f32
    for index in 0 .. lastSetting:
      preferred += preferredWidths[index]
    let scale =
      clamp((composerWidth - float32(lastSetting) * gap) / preferred, 0.0'f32, 1.0'f32)
    var settingX = inset
    for index in 0 .. lastSetting:
      let width = preferredWidths[index] * scale
      settings[index].setFrameFromLayout(rect(settingX, settingsY, width, 28))
      settingX += width + gap
    if pendingHeight > 0:
      var x = right
      for button in [panel.removeButton, panel.editButton, panel.resumeButton]:
        if not button.isHidden:
          let width = min(74.0'f32, composerWidth * 0.20'f32)
          x -= width
          button.setFrameFromLayout(rect(x, ComposerVerticalGap, width, 28))
          x -= gap
      panel.pendingLabel.setFrameFromLayout(
        rect(inset, ComposerVerticalGap, max(0.0'f32, x - inset), 28)
      )
      let tableY = ComposerVerticalGap + ComposerExtraRowHeight
      panel.pendingTable.setFrameFromLayout(
        rect(inset, tableY, composerWidth, pendingHeight - tableY)
      )
    panel.composer.setFrameFromLayout(rect(inset, editorY, composerWidth, height))
    # Fit meters beside the actions while keeping the status readable.
    const minLabelWidth = 64.0'f32
    var labelWidth = max(0.0'f32, actionX - gap - inset)
    for meter in [panel.weeklyMeter, panel.fiveHourMeter]:
      var width = 0.0'f32
      if not meter.isHidden and labelWidth >= minLabelWidth + gap + RateMeterWidth:
        width = RateMeterWidth
        labelWidth -= width + gap
      meter.setFrameFromLayout(rect(inset + labelWidth + gap, rowY, width, 28))
    panel.composerLabel.hidden = labelWidth < minLabelWidth
    panel.composerLabel.setFrameFromLayout(rect(inset, rowY, labelWidth, 28))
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
  if panel.closed or panel.query.filter == filter:
    return
  panel.liveStatus = ""
  panel.sendFailed = false
  panel.composingNew = false
  panel.query.filter = filter
  panel.query.limit = AgentSessionListLimit
  panel.query.selected = AgentSessionSummary()
  panel.filterButton.title = $filter
  if filter != afAll:
    panel.newChatProvider = (if filter == afClaude: apClaude else: apCodex)
    panel.syncProfiles()
  panel.switchingChat = panel.client.isOpen()
  if not panel.client.isOpen():
    panel.applySessions(@[], AgentSession())
  panel.refresh()

proc displayedPath(directory: string): string =
  let home = getHomeDir().normalizedPath()
  result = directory
  if directory.startsWith(home & "/"):
    result = "~" & directory[home.len .. ^1]

proc selectProfile*(panel: KosmoAgentPanel, provider: AgentProvider, directory: string)

proc addDestination(
    menu: Menu, panel: KosmoAgentPanel, label: string, project: RemoteProject
) =
  let item = newMenuItem(label, actionSelector(sig"kosmo.connectAgentHost"))
  item.validates = false
  item.target = newActionTarget(item.action, panel, project) do(
    panel: KosmoAgentPanel, destination: RemoteProject, sender: DynamicAgent
  ):
    if not panel.remotePicker.select.isNil:
      panel.remotePicker.select(destination)
  discard menu.add(item)

proc addRemoteProjects(
    menu: Menu, panel: KosmoAgentPanel, destinations: AgentDestinations
) =
  if menu.len > 0:
    menu.addSeparator()
  if destinations.recent.len > 0:
    let item = newMenuItem("Recent Remote Projects")
    let recent = newMenu(item.title())
    for project in destinations.recent:
      let connected = destinations.connected.anyIt(
        it.host == project.host and it.path == project.path
      )
      let label =
        (if connected: "● " else: "○ ") & project.host & " · " & project.path
      recent.addDestination(panel, label, project)
    if not panel.remotePicker.clearHistory.isNil:
      recent.addSeparator()
      let clear = newMenuItem(
        "Clear Recent Projects", actionSelector(sig"kosmo.clearRemoteProjects")
      )
      clear.validates = false
      clear.target = newActionTarget(clear.action, panel) do(
        panel: KosmoAgentPanel, sender: DynamicAgent
      ):
        if not panel.remotePicker.clearHistory.isNil:
          panel.remotePicker.clearHistory()
      discard recent.add(clear)
    item.submenu = recent
    discard menu.add(item)
  if destinations.hosts.len > 0:
    let item = newMenuItem("SSH Hosts")
    let hosts = newMenu(item.title())
    for host in destinations.hosts:
      let connected = destinations.connected.anyIt(it.host == host)
      let label = (if connected: "● " else: "○ ") & host & "…"
      hosts.addDestination(panel, label, RemoteProject(host: host))
    item.submenu = hosts
    discard menu.add(item)
  menu.addDestination(panel, "Connect via SSH…", RemoteProject())

protocol AgentProfileMenu of MenuDelegateProtocol:
  method menuWillOpen(delegate: AgentPanelDelegate, menu: DynamicAgent) =
    if not delegate.panel.isNil:
      let panel = delegate.panel{}
      if not panel.remotePicker.destinations.isNil:
        panel.syncProfiles(panel.remotePicker.destinations())

proc syncProfiles(panel: KosmoAgentPanel, destinations: AgentDestinations) =
  ## History filters never restrict which client can start a new chat.
  let button = panel.profileButton
  let menu = button.menu()
  menu.clear()
  for provider in AgentProvider:
    let current = panel.profileDirectory(provider)
    if menu.len > 0:
      menu.addSeparator()
    let profiles = (
      if panel.client.remote.isNil: agentProfiles(provider, current = current)
      else: panel.remoteProfiles.filterIt(it.provider == provider)
    )
    for profile in profiles:
      let
        action = actionSelector(sig"kosmo.chooseAgentProfile")
        title = $provider & " · " & profile.name
        item = newMenuItem(title, action)
      item.validates = false
      if provider == panel.newChatProvider and
          profile.directory.normalizedPath() == current.normalizedPath():
        item.state = bsOn
        button.title = title
        button.toolTip =
          "New chat with " & title & "\n" & (
            if panel.client.remote.isNil: current.displayedPath()
            else: panel.client.remote.project.host & ":" & current
          )
        button.accessibilityLabel = "Agent and profile for new chats: " & title
      item.target = newActionTarget(action, panel, (provider, profile.directory)) do(
        panel: KosmoAgentPanel,
        context: tuple[provider: AgentProvider, directory: string],
        sender: DynamicAgent
      ):
        panel.selectProfile(context.provider, context.directory)
      discard menu.add(item)
  if not panel.remotePicker.select.isNil:
    menu.addRemoteProjects(panel, destinations)

proc selectProfile*(
    panel: KosmoAgentPanel, provider: AgentProvider, directory: string
) =
  ## List the chats of another account folder for `provider` and start new
  ## chats with it. Running chats keep the account they started with.
  if panel.closed or directory.len == 0:
    return
  panel.newChatProvider = provider
  if panel.profileDirectory(provider) == directory:
    panel.syncProfiles()
    return
  case provider
  of apClaude:
    panel.query.claudeDirectory = directory
  of apCodex:
    panel.query.codexDirectory = directory
  panel.nextRateRead = MonoTime()
  # Kept idle clients are signed in to the other account.
  for chat in panel.chats.toSeq():
    if chat.session.provider == provider and chat.directory != directory and
        not chat.running and not chat.background and not chat.visible:
      panel.closeChat(chat)
  panel.catalogsRequested.excl provider
  panel.catalogsLoaded.excl provider
  if not panel.profileHandler.isNil:
    panel.profileHandler(provider, directory)
  panel.syncProfiles()
  panel.syncRateMeters()
  if panel.session.provider == provider and panel.live.isNil:
    panel.liveStatus = ""
    panel.sendFailed = false
    panel.query.selected = AgentSessionSummary()
    panel.switchingChat = panel.client.isOpen()
  panel.refresh()

proc composerFocused(panel: KosmoAgentPanel): bool =
  let owner = panel.window()
  if owner of Window:
    let focused = Window(owner).firstResponder()
    return
      focused == Responder(panel.composer) or
      focused == Responder(panel.composer.textView())

proc startNewChat*(panel: KosmoAgentPanel, provider: AgentProvider) =
  ## Start composing a new chat. A running turn in another chat continues,
  ## and prompts queued here start after it finishes.
  if not panel.canStartChat():
    return
  if panel.newChatProvider != provider:
    panel.newChatProvider = provider
    panel.syncProfiles()
  panel.composingNew = true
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

proc recoverPrompt(panel: KosmoAgentPanel, chat: LiveChat, draft: Draft) =
  if chat.visible:
    if panel.pending.prompts.len == 0 and panel.composer.stringValue().len == 0:
      panel.restoreDraft(draft)
    else:
      panel.pending.prompts.insert(draft, 0)
      if panel.pending.editing:
        inc panel.pending.selected
      panel.pending.paused = true
      panel.syncPending()
  else:
    let saved = addr panel.drafts.mgetOrPut(
      chat.session.key, default(tuple[draft: Draft, queue: PromptQueue])
    )
    if saved[].draft.text.len == 0 and saved[].queue.prompts.len == 0:
      saved[].draft = draft
    else:
      saved[].queue.prompts.insert(draft, 0)
      if saved[].queue.editing:
        inc saved[].queue.selected
      saved[].queue.paused = true

proc finishLiveChat(panel: KosmoAgentPanel, chat: LiveChat, refreshTranscript = true) =
  chat.running = false
  chat.stopping = false
  if not chat.background:
    chat.approvals.setLen(0)
    chat.answers.setLen(0)
  chat.pendingAction = chatPoll
  chat.lastUsed = getMonoTime()
  panel.menuDirty = true
  panel.rebuildSessionMenu()
  panel.updateHistory()
  if chat.visible:
    panel.liveStatus = chat.status
    panel.sendFailed = chat.failed
    panel.render((if refreshTranscript: csKeep else: csEnd))
  else:
    panel.syncControls()
  if refreshTranscript:
    # A selection read may already be in flight.
    if panel.loading:
      panel.scheduleRefresh()
    else:
      panel.refresh()
  panel.trimIdleChats()

proc backgroundProgress(panel: KosmoAgentPanel, chat: LiveChat, update: ChatUpdate) =
  ## Report work that outlived the chat's turn, such as Codex subagents.
  let work = (if update.background: update.backgroundWork else: "")
  var changed =
    update.approvalsChanged or work != chat.backgroundWork or
    chat.background != update.background
  if update.approvalsChanged:
    chat.approvals.setLen(0)
    for approval in update.approvals:
      if not chat.answers.anyIt(it.id == approval.id):
        chat.approvals.add approval
  chat.background = update.background
  chat.backgroundWork = work
  if not chat.background:
    changed = changed or chat.approvals.len > 0
    chat.approvals.setLen(0)
    chat.answers.setLen(0)
    chat.lastUsed = getMonoTime()
    # The client may have continued the chat by itself. Show what it recorded.
    panel.scheduleRefresh()
    panel.trimIdleChats()
  if changed:
    if chat.visible:
      panel.render()
    else:
      panel.syncActivity()

proc chatProgress(panel: KosmoAgentPanel, update: ChatUpdate) {.slot.} =
  if panel.closed:
    return
  var live: LiveChat
  for chat in panel.chats:
    if chat.runner.id == update.runner:
      live = chat
      break
  if live.isNil:
    return
  live.pumping = false
  let provider = live.session.provider
  if not update.rateLimits.isEmpty and
      panel.rateLimits.mgetOrPut((provider, live.directory), AgentRateLimits()).merge(
        update.rateLimits
      ):
    panel.syncRateMeters()
  if not live.running:
    panel.backgroundProgress(live, update)
    return
  if update.steered:
    live.steerDraft = Draft()
    inc live.promptCount
  elif live.steerDraft.text.len > 0 and (update.done or update.controlError.len > 0):
    panel.recoverPrompt(live, move live.steerDraft)
    if not update.stopped:
      live.failed = true
      live.status = (
        if update.controlError.len > 0: update.controlError
        elif update.error.len > 0: update.error
        else:
        "The turn ended before the follow-up was confirmed. Check the chat before retrying."
      )
      if live.visible:
        panel.sendFailed = true
        panel.liveStatus = live.status
        panel.render()
  if live.externalTurn.len > 0:
    if update.done:
      if live.pendingAction == chatStop:
        live.pendingAction = chatPoll
        live.pumping = live.runner.remote.isNil
        live.runner.sendPrompt(
          panel.chatQuery(live),
          live.session.key,
          "",
          chatStop,
          live.externalTurn,
          cwd = live.session.cwd,
        )
        return
      live.externalTurn = ""
      live.failed = update.error.len > 0
      live.status = update.error
      live.background = update.background
      live.backgroundWork = update.backgroundWork
      panel.finishLiveChat(live)
    return
  if update.sessionId.len > 0 and live.session.id != update.sessionId:
    let previousKey = live.session.key
    live.session.id = update.sessionId
    live.session.path = ""
    if live.visible:
      panel.session = live.session
      if not panel.switchingChat:
        panel.query.selected = panel.currentSummary()
    else:
      var saved: tuple[draft: Draft, queue: PromptQueue]
      if panel.drafts.pop(previousKey, saved):
        panel.drafts[live.session.key] = move saved
    panel.menuDirty = true
    panel.rebuildSessionMenu()
    panel.updateHistory()
    panel.syncControls()
  if update.outputTokens > 0:
    live.outputTokens = update.outputTokens
  let reported = update.settings
  if reported.model.len > 0 and (
    reported.model != live.session.settings.model or
    (reported.effort.len > 0 and reported.effort != live.session.settings.effort)
  ):
    # Show the model the client actually runs, such as the one a default selects.
    let before = panel.chatSettings()
    live.session.settings.model = reported.model
    if reported.effort.len > 0:
      live.session.settings.effort = reported.effort
    if live.visible:
      panel.session.settings = live.session.settings
      panel.followChatSettings(before)
  if update.approvalsChanged:
    live.approvals.setLen(0)
    for approval in update.approvals:
      if not live.answers.anyIt(it.id == approval.id):
        live.approvals.add approval
    if update.done:
      live.answers.setLen(0)
    if live.visible:
      panel.render()
  let status = $live.session.provider & " · " & update.activity
  if not update.done and not update.hasChanges() and not update.steered and
      not update.approvalsChanged and (live.status == status or live.failed):
    return
  if not live.failed:
    live.status = status
  if update.hasChanges():
    live.session.prompts.applyChatUpdate(update)
    if update.diffChanged and update.turnId.len > 0:
      live.session.turnDiffs[update.turnId] = update.diff
    if live.visible:
      let follow = panel.followsLatest()
      panel.session = live.session
      panel.liveStatus = live.status
      panel.positions = panel.session.chatPositions()
      panel.render((if follow: csArrival else: csKeep))
  if update.done:
    live.background = update.background
    live.backgroundWork = update.backgroundWork
    if update.turnId.len > 0 and live.session.id.len > 0:
      # Later transcript reads still show this turn's diff.
      panel.client.recordTurn(
        live.session.key,
        update.turnId,
        update.diff,
        live.prompt,
        live.started,
        getTime(),
      )
    # Cancellation and process errors may arrive without a final Stop hook.
    if panel.statuses.getOrDefault(live.session.key).activity in {caWorking, caWaiting}:
      panel.statuses.del(live.session.key)
    if not live.failed:
      live.status = ""
    if update.stopped or update.error.len > 0 or live.session.id.len == 0:
      live.session.prompts.interruptCommands(update.stopped, live.promptCount)
      live.status = (
        if update.stopped: "Stopped"
        elif update.error.len > 0: update.error
        else: "The agent did not return a session ID"
      )
      if live.session.prompts[^1].items.len == 0 and update.diff.patch.len == 0:
        let draft = live.session.prompts.pop().text
        panel.recoverPrompt(live, Draft(text: draft, settings: live.settings))
      if live.visible:
        if panel.pending.prompts.len > 0:
          panel.pending.paused = true
          panel.syncPending()
        panel.composingNew = live.session.id.len == 0 and not panel.switchingChat
      if live.session.id.len == 0:
        live.session.title = ""
      live.failed = not update.stopped
    else:
      live.awaitingTranscript = true
    if live.visible:
      panel.session = live.session
      panel.positions = panel.session.chatPositions()
    panel.finishLiveChat(live, refreshTranscript = live.awaitingTranscript)
  elif live.visible:
    panel.liveStatus = live.status
    panel.syncControls()

proc connectionLost(panel: KosmoAgentPanel) =
  let remote = panel.client.remote
  remote.close()
  panel.connectionStatus = remote.project.host & " · Disconnected"
  panel.refreshButton.accessibilityLabel = "Reconnect via SSH"
  panel.loading = false
  panel.checking = false
  panel.switchingChat = false
  panel.refreshPending = false
  panel.liveStatus = ""
  panel.sendFailed = false
  for chat in panel.chats:
    if chat.steerDraft.text.len > 0:
      panel.recoverPrompt(chat, move chat.steerDraft)
  panel.pending.paused = panel.pending.prompts.len > 0
  panel.syncPending()
  for saved in panel.drafts.mvalues:
    if saved.queue.prompts.len > 0:
      saved.queue.paused = true
  panel.chats.setLen(0)
  panel.render()

proc reconnect*(panel: KosmoAgentPanel) =
  let remote = panel.client.remote
  if panel.closed or remote.isNil or remote.mode != disconnected:
    return
  if panel.chats.len > 0:
    panel.connectionLost()
  remote.connect()
  if remote.mode == disconnected:
    panel.connectionLost()
    return
  panel.connectionStatus = remote.project.host & " · Connecting…"
  panel.refreshButton.accessibilityLabel = "Refresh chats"
  panel.loading = true
  panel.switchingChat = true
  panel.render()

proc welcome(panel: KosmoAgentPanel, hello: RemoteWelcome) =
  let remote = panel.client.remote
  panel.connectionStatus =
    remote.project.host & (if hello.persistent: " · Persistent" else: " · Direct")
  panel.projectPath = hello.project
  panel.query.project = hello.project
  panel.query.codexDirectory = hello.directories[apCodex]
  panel.query.claudeDirectory = hello.directories[apClaude]
  panel.remoteProfiles = hello.profiles
  if not panel.onRemoteReady.isNil:
    let ready = move panel.onRemoteReady
    ready()
  panel.syncProfiles()
  panel.chats.setLen(0)
  for state in hello.chats:
    let chat = LiveChat(
      runner: AgentChatRunner(id: state.id, remote: remote),
      session: state.session,
      directory: state.directory,
      prompt: state.prompt,
      started: state.started,
      settings: state.settings,
      running: state.running,
      background: state.background,
      backgroundWork: state.backgroundWork,
      approvals: state.approvals,
      status: state.activity,
      outputTokens: state.outputTokens,
      promptCount: state.promptCount,
      externalTurn: state.externalTurn,
    )
    panel.chats.add chat
    if panel.query.selected.id.len == 0 and not panel.composingNew and panel.live.isNil and
        panel.query.filter.includes(state.session.provider):
      if state.session.id.len == 0:
        panel.displayChat(state.session)
        chat.visible = true
      panel.query.selected = AgentSessionSummary(
        provider: state.session.provider,
        id: state.session.id,
        title: state.session.title,
      )
  panel.catalogsRequested = {}
  panel.catalogsLoaded = {}
  panel.nextRateRead = MonoTime()
  panel.menuDirty = true
  if panel.composingNew:
    panel.render()
  panel.refresh()

proc pollRemote(panel: KosmoAgentPanel) =
  let remote = panel.client.remote
  if remote.mode == disconnected:
    if panel.loading or panel.checking or panel.chats.len > 0:
      panel.connectionLost()
    return
  for event in remote.agentEvents():
    case event.kind
    of remoteHello:
      panel.welcome(event.welcome)
    of remoteListing:
      panel.sessionsFinished(
        event.project, event.sessions, event.session, event.generation
      )
      panel.requestCatalog()
    of remoteCheck:
      panel.transcriptsChecked(event.changed, event.generation)
    of remoteLimits:
      panel.rateLimitsRead(event.directory, event.limits)
    of remoteCatalog:
      panel.catalogChanged(event.provider, event.catalog)
    of remoteUpdate:
      panel.chatProgress(event.update)
  if remote.mode == disconnected:
    panel.connectionLost()

proc openChat(panel: KosmoAgentPanel): LiveChat =
  ## Prepare the displayed chat's runner, kept from an earlier turn or new.
  ## Other chats keep running.
  result = panel.chatFor(panel.session.key)
  if result.isNil:
    result = LiveChat(
      runner: panel.client.openChatRunner(),
      directory: panel.profileDirectory(panel.session.provider),
    )
    if result.runner.remote.isNil:
      connectThreaded(
        result.runner.events, chatProgress, panel, KosmoAgentPanel.chatProgress()
      )
    panel.chats.add result
  for chat in panel.chats:
    chat.visible = chat == result
  result.session = panel.session
  result.started = getTime()
  result.lastUsed = getMonoTime()
  result.running = true
  result.pumping = result.runner.remote.isNil
  result.stopping = false
  result.failed = false
  result.awaitingTranscript = false
  result.pendingAction = chatPoll
  result.steerDraft = Draft()
  result.externalTurn = ""
  result.promptCount = 0
  result.outputTokens = 0
  result.status = ""

proc beginPrompt(panel: KosmoAgentPanel, draft: Draft) =
  let prompt = draft.text
  panel.refreshPending = false
  panel.sendFailed = false
  panel.composingNew = false
  panel.composer.superview().needsLayout = true
  if panel.session.title.len == 0:
    panel.session.title = prompt.firstLine().truncated(80)
  panel.query.selected = panel.currentSummary()
  panel.session.prompts.add AgentPrompt(
    text: prompt, timestamp: now().utc().format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  )
  let chat = panel.openChat()
  chat.prompt = prompt
  chat.settings = draft.settings
  chat.promptCount = 1
  # A new turn reuses the client, and with it any background work.
  chat.background = false
  chat.status = $panel.session.provider & " · Starting…"
  panel.liveStatus = chat.status
  panel.menuDirty = true
  panel.rebuildSessionMenu()
  panel.updateHistory()
  panel.positions = panel.session.chatPositions()
  panel.render(csArrival)
  chat.runner.sendPrompt(
    panel.chatQuery(chat),
    panel.session.key,
    prompt,
    settings = draft.settings,
    cwd = panel.session.cwd,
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

proc dispatchControl(panel: KosmoAgentPanel, action: ChatAction, draft = Draft()) =
  panel.sendFailed = false
  if panel.sending:
    # Let any outstanding read finish before writing to this turn.
    let live = panel.live
    live.failed = false
    if action == chatSteer:
      live.steerDraft = draft
    live.pendingAction = action
    panel.pollTranscripts()
  else:
    # A turn running in another client, or one the kept client started by itself.
    let externalTurn = panel.externalTurnId()
    let chat = panel.openChat()
    chat.externalTurn = externalTurn
    chat.steerDraft = draft
    chat.stopping = action == chatStop
    panel.query.selected = panel.currentSummary()
    panel.refreshPending = false
    chat.runner.sendPrompt(
      panel.chatQuery(chat),
      panel.session.key,
      draft.text,
      action,
      chat.externalTurn,
      cwd = panel.session.cwd,
    )
  panel.syncControls()

proc sendMessage*(panel: KosmoAgentPanel, queue = false): bool =
  ## Immediate submissions never silently become pending prompts.
  if not panel.canSend(queue):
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
    if not panel.canControl() or (panel.sending and panel.live.steerDraft.text.len > 0):
      return
    panel.composer.stringValue = ""
    panel.dispatchControl(chatSteer, prompt)
  else:
    panel.composer.stringValue = ""
    panel.beginPrompt(prompt)
  true

proc stopChat*(panel: KosmoAgentPanel) =
  if not panel.busy() or not panel.canControl():
    return
  if panel.sending:
    panel.live.stopping = true
  if panel.pending.prompts.len > 0:
    panel.pending.paused = true
    panel.syncPending()
  panel.dispatchControl(chatStop)

type ChatMenuAction* = enum
  cmaOpen
  cmaContinueInTerminal
  cmaStop
  cmaEndBackgroundWork
  cmaCopyId
  cmaCopyResumeCommand
  cmaCopyTranscriptPath
  cmaRevealTranscript

func title(action: ChatMenuAction): string =
  case action
  of cmaOpen:
    "Open"
  of cmaContinueInTerminal:
    "Continue in Terminal"
  of cmaStop:
    "Stop"
  of cmaEndBackgroundWork:
    "End Background Work"
  of cmaCopyId:
    "Copy Chat ID"
  of cmaCopyResumeCommand:
    "Copy Resume Command"
  of cmaCopyTranscriptPath:
    "Copy Transcript Path"
  of cmaRevealTranscript:
    (when defined(macosx): "Show Transcript in Finder" else: "Show Transcript")

proc stopChat(panel: KosmoAgentPanel, chat: LiveChat) =
  ## Stop a chat's running turn, whether or not it is displayed.
  if chat.visible:
    panel.stopChat()
  elif chat.running and not chat.stopping and chat.externalTurn.len == 0:
    chat.stopping = true
    chat.pendingAction = chatStop
    let key = chat.session.key
    if key in panel.drafts:
      let queue = addr panel.drafts[key].queue
      queue[].paused = queue[].prompts.len > 0
    panel.pollTranscripts()

proc endBackgroundWork(panel: KosmoAgentPanel, chat: LiveChat) =
  ## End a finished chat's client, and with it the subagents or background
  ## commands it still runs.
  if chat.running or not chat.background:
    return
  let visible = chat.visible
  panel.closeChat(chat)
  panel.syncActivity()
  if visible:
    panel.syncControls()
    panel.scheduleRefresh()

proc chatMenuActions(
    panel: KosmoAgentPanel, entry: AgentSessionSummary
): seq[tuple[action: ChatMenuAction, enabled: bool]] =
  let
    chat = panel.chatFor(entry.key)
    known = entry.id.len > 0
    workspace = sharedApplication().workspace()
  result.add (cmaOpen, entry.key != panel.session.key)
  result.add (cmaContinueInTerminal, known and not panel.terminalHandler.isNil)
  if not chat.isNil and chat.running:
    result.add (
      cmaStop,
      not chat.stopping and
        (if chat.visible: panel.canControl() else: chat.externalTurn.len == 0),
    )
  if not chat.isNil and chat.background:
    result.add (cmaEndBackgroundWork, true)
  result.add (cmaCopyId, known)
  result.add (cmaCopyResumeCommand, known)
  result.add (cmaCopyTranscriptPath, entry.path.len > 0)
  result.add (
    cmaRevealTranscript,
    panel.client.remote.isNil and fileExists(entry.path) and
      workspace.supports(wfRevealFiles),
  )

proc performChatMenuAction*(
    panel: KosmoAgentPanel, entry: AgentSessionSummary, action: ChatMenuAction
): bool {.discardable.} =
  ## Run a chat history menu action. Return whether it was available.
  if panel.closed:
    return
  for (offered, enabled) in panel.chatMenuActions(entry):
    if offered == action:
      result = enabled
  if not result:
    return
  let chat = panel.chatFor(entry.key)
  case action
  of cmaOpen:
    panel.chooseChat(entry)
  of cmaContinueInTerminal:
    let cwd = (
      if entry.key == panel.session.key: panel.session.cwd
      elif not chat.isNil: chat.session.cwd
      else: ""
    )
    result = panel.continueInTerminal(entry.key, cwd)
  of cmaStop:
    panel.stopChat(chat)
  of cmaEndBackgroundWork:
    panel.endBackgroundWork(chat)
  of cmaCopyId:
    result = generalPasteboard().replaceWithPlainText(entry.id)
  of cmaCopyResumeCommand:
    result = generalPasteboard().replaceWithPlainText(panel.resumeCommand(entry.key))
  of cmaCopyTranscriptPath:
    result = generalPasteboard().replaceWithPlainText(entry.path)
  of cmaRevealTranscript:
    result = sharedApplication().workspace().revealFile(entry.path).succeeded

proc chatContextMenu*(panel: KosmoAgentPanel, entry: AgentSessionSummary): Menu =
  ## Offer actions for a chat in the history, whether or not it is displayed.
  if panel.closed:
    return
  result = newMenu("Chat")
  for (action, enabled) in panel.chatMenuActions(entry):
    if action in {cmaStop, cmaCopyId}:
      result.addSeparator()
    let selector = actionSelector("kosmo.agentChat." & $action)
    let item = newMenuItem(action.title, selector)
    item.validates = false
    item.enabled = enabled
    item.target = newActionTarget(selector, panel, (entry, action)) do(
      panel: KosmoAgentPanel,
      context: tuple[entry: AgentSessionSummary, action: ChatMenuAction],
      sender: DynamicAgent
    ):
      panel.performChatMenuAction(context.entry, context.action)
    discard result.add(item)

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
    remote = RemoteProject(),
    remotePicker = AgentRemotePicker(),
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
    newChatButton: newButton("New"),
    newChatProvider: (if filter == afClaude: apClaude else: apCodex),
    profileButton: newPopupMenuButton("Agent", newMenu("Agent and profile")),
    fiveHourMeter: newRateMeter("kosmo.agent.limit.fiveHour"),
    weeklyMeter: newRateMeter("kosmo.agent.limit.weekly"),
    sendButton: newButton("Send"),
    steerButton: newPopupMenuButton("Steer", newMenu("Send follow-up")),
    modelButton: newPopupMenuButton("Model", newMenu("Model")),
    effortButton: newPopupMenuButton("Effort", newMenu("Reasoning effort")),
    accessButton: newPopupMenuButton("Permissions", newMenu("Permissions")),
    priorityButton: newPopupMenuButton("Priority", newMenu("Codex priority")),
    catalogs: [fallbackCatalog(apClaude), fallbackCatalog(apCodex)],
    composerLabel: newLabel(),
    pendingLabel: newLabel(),
    queueButton: newButton("Queue"),
    editButton: newButton("Edit"),
    removeButton: newButton("Remove"),
    resumeButton: newButton("Resume"),
    chatSplit: newHorizontalSplitView(),
    historyButton: newViewerSidebarButton("Show chat history"),
    composerSplit: newVerticalSplitView(),
    chatList: newChatList(),
    chatFilter: newTextField(),
    latestButton: newButton("Latest"),
    olderButton: newButton("Show older chats"),
    sessionButton: newPopupMenuButton("Latest session", newMenu("Agent Sessions")),
    refreshButton: newViewerRefreshButton("Refresh chats"),
    workingIndicator: newChatSpinner("kosmo.agent.working"),
    projectPath: projectPath,
    remotePicker: remotePicker,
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
  result.profileButton.accessibilityIdentifier = "kosmo.agent.account"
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
  result.accessButton.accessibilityIdentifier = "kosmo.agent.permissions"
  result.priorityButton.accessibilityIdentifier = "kosmo.agent.priority"
  result.spinnerAnimation = newAnimation(initDuration(seconds = 1), loopCount = -1)
  result.spinnerAnimation.cadence = spinnerCadence()
  result.spinnerAnimation.connect(progressChanged, result, advanceSpinners)
  result.connect(viewWillMoveToWindow, result, moveSpinner)
  result.historyButton.accessibilityIdentifier = "kosmo.agent.history"
  result.historyAnimation = newAnimation(ChatHistoryAnimationDuration)
  result.historyAnimation.connect(progressChanged, result, animateHistory)
  result.historyAnimation.connect(finished, result, finishHistoryAnimation)
  result.connect(viewWillMoveToWindow, result, historyWindowChanging)
  result.historyButton.action = actionSelector(sig"kosmo.toggleChatHistory")
  result.historyButton.target = newActionTarget(result.historyButton.action, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    panel.toggleChatHistory()
  var weakPanel: BackRef[KosmoAgentPanel]
  weakPanel.target = result
  result.chatList.contextMenu = proc(entry: AgentSessionSummary): Menu =
    if not weakPanel.isNil:
      result = weakPanel{}.chatContextMenu(entry)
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
  result.historyPane.hidden = true
  result.chatSplit.addPane(result.historyPane, minSize = 170)
  result.chatSplit.addPane(conversation, minSize = 360)
  for view in [View(result.chatFilter), result.chatList, result.olderButton]:
    result.historyPane.addSubview(view)
  let delegate = AgentPanelDelegate(panel: weakPanel)
  result.pendingTable = newPendingTable(delegate)
  for view in [
    View(result.composer), result.composerLabel, result.sendButton, result.pendingLabel,
    result.pendingTable, result.queueButton, result.steerButton, result.editButton,
    result.removeButton, result.resumeButton, result.modelButton, result.effortButton,
    result.accessButton, result.priorityButton, result.fiveHourMeter, result.weeklyMeter,
  ]:
    composerPane.addSubview(view)
  for view in [
    View(result.historyButton), result.filterButton, result.sessionButton,
    result.profileButton, result.newChatButton, result.latestButton,
    result.refreshButton, result.chatSplit,
  ]:
    result.addSubview(view)
  discard result.workingIndicator.withProtocol(StopIndicatorHitTesting)
  result.workingIndicator.addStyleClass("button-spinner")
  result.sendButton.addSubview(result.workingIndicator)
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
    # Labels only: the composer's key handler sends with these keys.
    item.setKeyEquivalent(keyEnter, (if queue: {kmShift} else: {}))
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
  result.newChatButton.action = actionSelector(sig"kosmo.newAgentChat")
  result.newChatButton.target = newActionTarget(result.newChatButton.action, result) do(
    panel: KosmoAgentPanel, sender: DynamicAgent
  ):
    panel.startNewChat(panel.newChatProvider)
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
  discard delegate.withProtocol(AgentLinks)
  discard delegate.withProtocol(AgentProfileMenu)
  result.profileButton.menu().delegate = delegate
  result.markdownView.textView().delegate = delegate
  result.search = newKosmoViewerSearch(result, "Agent session")
  result.markdownView.connect(markdownDidFinishParsing, result, parsingFinished)
  result.markdownView.textView().layoutManager().connect(
    layoutDidComplete, result, searchLayoutFinished
  )
  let keyHandler: DynamicMethod = proc(self: DynamicAgent, invocation: var Invocation) =
    let event = invocation.argsAs(KeyEvent)
    let panel = weakPanel{}
    if not panel.isNil and not panel.closed:
      if event.key == keyEnter and panel.composerFocused() and
          not panel.composer.textView().hasMarkedText():
        let held = event.modifiers - {kmShift}
        if held == {} or held == (when defined(macosx): {kmCommand}
        else: {}):
          # Return sends, steering a running turn; Shift queues behind it.
          discard panel.sendMessage(queue = kmShift in event.modifiers)
          invocation.setResult(true)
        elif held in [{kmControl}, {kmOption}]:
          panel.composer.textView().insertTextValue("\n")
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
    panel.reloadCatalogs()
    panel.nextRateRead = MonoTime()
    panel.refresh()
  if remote.host.len > 0:
    result.client.remote = ProjectConnection(project: remote)
    result.syncProfiles()
    result.reconnect()
    return
  result.syncProfiles()
  result.applySessions(@[], AgentSession())
  if reads:
    result.client = initAgentSessionClient(programs)
    let events = result.client.events
    connectThreaded(
      result.client.catalogs, catalogChanged, result, KosmoAgentPanel.catalogChanged()
    )
    connectThreaded(
      result.client.catalogs, rateLimitsRead, result, KosmoAgentPanel.rateLimitsRead()
    )
    connectThreaded(
      events, transcriptsChecked, result, KosmoAgentPanel.transcriptsChecked()
    )
    connectThreaded(
      events, sessionsFinished, result, KosmoAgentPanel.sessionsFinished()
    )
    result.refresh()
