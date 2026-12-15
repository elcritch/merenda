# Kosmo's shared application and workspace types.

type
  KosmoMarkdownMode* = enum
    kmmPreview
    kmmSyntax

  KosmoMarkdownColorMode* = enum
    kmcmLight
    kmcmDark

  KosmoReaderColorPreference = enum
    krcFollowTheme
    krcLight
    krcDark

  KosmoEditorContentKind = enum
    keckStale
    keckOther
    keckSyntax
    keckMarkdownPreview

  KosmoCommandBar* = ref object of nimkit.MonoTextView

  KosmoPaneIndicator = ref object of nimkit.View

  KosmoMarkdownView* = ref object of nimkit.MarkdownView
    search: KosmoViewerSearch
    pendingSearchRange: Option[nimkit.TextRange]
    pendingFileSearchMatch: Option[filesearch.FileSearchMatch]
    editorView: BackRef[KosmoEditorView]
    previewWatch: KosmoMarkdownCacheWatch
    previewGrammarRevision: uint64

  KosmoMarkdownLinkHandler = ref object of nimkit.Responder
    pane: BackRef[KosmoEditorPane]

  KosmoMarkdownCacheWatch = ref object of nimkit.DynamicAgent
    controller: backrefs.BackRef[KosmoDockController]

  KosmoMarkdownPreviewState = object
    bufferId: KosmoBufferId
    contentVersion: Option[int]
    state: nimkit.MarkdownViewState

  KosmoMarkdownOwner = object
    bufferId: KosmoBufferId
    contentVersion: int
    grammarRevision: uint64
    owner: nimkit.MarkdownDocumentOwner
    watch: KosmoMarkdownCacheWatch

  KosmoMarkdownRetirement = object
    receipt: nimkit.MarkdownRetirement
    watch: KosmoMarkdownCacheWatch

  KosmoMarkdownPreview = object
    bufferId: KosmoBufferId
    view: KosmoMarkdownView
    contentVersion: Option[int]
    grammarRevision: uint64
    ownerId: uint64
    retainedCost: nimkit.MarkdownRetainedCost
    lastUsed: uint64

  KosmoMarkdownControls* = ref object of nimkit.Box
    modeButton*: nimkit.Button
    colorModeButton*: nimkit.Button
    decreaseFontButton*: nimkit.Button
    increaseFontButton*: nimkit.Button
    editorView: BackRef[KosmoEditorView]
    xColorPreferences: array[KosmoThemeTarget, KosmoReaderColorPreference]
    xFontSize: float32

  KosmoEditorView* = ref object of nimkit.MonoTextView
    editor*: KosmoEditor
    documentTabs*: nimkit.DocumentTabs
    searchBar: KosmoSearchBar
    searchOrigin: KosmoBufferCursor
    searchState: KosmoSearchState
    searchBufferId: Option[KosmoBufferId]
    renderBuffer: RenderBuffer
    statusLabel: nimkit.Label
    commandBar: KosmoCommandBar
    scrollOffsetRows: float32
    lastTabs: seq[KosmoTab]
    syncingTabs: bool
    tabsDelegate: KosmoEditorTabsHandler
    usesBufferSubset: bool
    bufferIds: seq[KosmoBufferId]
    selectedBufferId: Option[KosmoBufferId]
    markdownSyntaxBufferIds: seq[KosmoBufferId]
    viewStates: seq[KosmoEditorViewState]
    dockGroup: WeakRef[KosmoEditorGroup]
    pendingPanePrefix: bool
    matterRefreshPending: bool
    matterRefreshActive: bool
    inactiveRefreshDeferred: bool
    hoverPoint: nimkit.Point
    hoverTarget: Option[KosmoHoverTarget]
    hoverDeadline: Option[MonoTime]
    hoverRequestId: int
    hoverText: string

  KosmoDocumentTabs = ref object of nimkit.DocumentTabs
    editorView: BackRef[KosmoEditorView]

  KosmoEditorTabsHandler = ref object of nimkit.Responder
    editorView: BackRef[KosmoEditorView]
    dockController: WeakRef[KosmoDockController]
    appearanceWindow: WeakRef[nimkit.Window]
    keyboardTabbing: bool

  KosmoEditorPane* = ref object of nimkit.View
    documentTabs*: nimkit.DocumentTabs
    editorView*: KosmoEditorView
    commandBar*: KosmoCommandBar
    markdownView*: KosmoMarkdownView
    popupList: nimkit.PopupListView
    popupMenuState: Option[KosmoPopupMenu]
    popupHighlightedIndex: int
    markdownPreviews: seq[KosmoMarkdownPreview]
    markdownRetiringViews: seq[KosmoMarkdownView]
    markdownSyncGeneration: uint64
    markdownPreviewStates: seq[KosmoMarkdownPreviewState]
    markdownControls*: KosmoMarkdownControls
    contentView*: nimkit.View
    activeIndicator: KosmoPaneIndicator
    dockGroup: WeakRef[KosmoEditorGroup]

  KosmoSidebarBrowserArea = ref object of nimkit.View
    tabs: nimkit.CompactTabView
    activeIndicator: KosmoPaneIndicator

  KosmoSidebarPane* = ref object of nimkit.View
    contextPanel*: KosmoContextPanel
    splitView*: nimkit.SplitView
    setInitialDivider: bool
    tabs*: nimkit.CompactTabView
    fileTree: FileTree
    searchPanel: KosmoFileSearchPanel
    activeIndicator: KosmoPaneIndicator
    dockController: WeakRef[KosmoDockController]
    observedWindow: WeakRef[nimkit.Window]
    pendingPanePrefix: bool

  KosmoEditorGroup* = ref object
    identifier*: string
    panel*: nimkit.DockPanel
    pane*: KosmoEditorPane
    editorView*: KosmoEditorView
    workspace*: nimkit.DockView
    window*: nimkit.Window
    documents: seq[KosmoPaneDocument]
    tabOrder: seq[string]
    selectedTabIdentifier: string

  KosmoDockHost = ref object
    workspace: nimkit.DockView
    window: nimkit.Window
    contentView: nimkit.View
    statusLabel: nimkit.Label
    primary: bool
    activeGroup: KosmoEditorGroup

  KosmoDockController = ref object
    frontend: WeakRef[KosmoApplication]
    editor: KosmoEditor
    groups: seq[KosmoEditorGroup]
    hosts: seq[KosmoDockHost]
    xActiveGroup: KosmoEditorGroup
    projectedEditorView: BackRef[KosmoEditorView]
    nextGroupIdentifier: int
    nextDocumentIdentifier: int
    markdownPreviewByteBudget: Natural
    markdownPreviewAccessClock: uint64
    markdownOwners: seq[KosmoMarkdownOwner]
    markdownRetirements: seq[KosmoMarkdownRetirement]
    backRefs: backrefs.BackRefSet[KosmoDockController]
    markdownReconcileScheduled: bool
    markdownCacheClosed: bool
    shortcutBindings: nimkit.KeyBindingTable
    shortcutProfile: KosmoShortcutProfile
    editorInputPolicy: KosmoEditorInputPolicy
    xSidebarFocused: bool

  KosmoStatusIconButton = ref object of nimkit.Button
    icon: nimkit.SvgMtsdfResource
    selected: bool

  KosmoStatusBar = ref object of nimkit.View
    dockController: backrefs.BackRef[KosmoDockController]
    label: nimkit.Label
    fileButton: KosmoStatusIconButton
    findButton: KosmoStatusIconButton
    nimdexButton: KosmoStatusIconButton
    nimdexSection: nimkit.Box
    nimdexPlayIcon, nimdexStopIcon: nimkit.SvgMtsdfResource
    keyModeChoice: nimkit.PopupMenuButton
    indexProgress: nimkit.ProgressIndicator
    indexSpinner: nimkit.ProgressIndicator
    indexSpinnerAnimation: nimkit.Animation
    indexProgressLabel: nimkit.Label
    indexEntryLabel: nimkit.Label
    observedWindow: WeakRef[nimkit.Window]

  KosmoKeyMode = object
    identifier: string
    title: string
    inputPolicy: KosmoEditorInputPolicy
    forceInput: bool

  KosmoContentView = ref object of nimkit.View
    splitView: nimkit.SplitView
    statusBar: KosmoStatusBar
    statusLabel: nimkit.Label
    setInitialDivider: bool
    lastSplitWidth: float32
    fileTreeWidth: float32
    onShowFileExplorer: proc() {.closure.}
    onRevealActiveFile: proc() {.closure.}
    onFindInFiles: proc(replacing: bool) {.closure.}
    onQuickOpen: proc() {.closure.}
    onNewTerminal: proc() {.closure.}
    onShowTerminal: proc() {.closure.}
    onFocusPanel: proc(panelNumber: int) {.closure.}
    onFocusToolbar: proc(): bool {.closure.}
    quickOpenPanel: QuickOpenPanel
    stickyBoard: KosmoStickyBoard

  KosmoDetachedContentView = ref object of nimkit.View
    workspace: nimkit.DockView
    statusBar: KosmoStatusBar
    statusLabel: nimkit.Label

  KosmoWindowManager* = ref object of nimkit.Responder
    application*: nimkit.Application
    keyBindingsPath: string
    configPath: string
    config: KosmoConfig
    interfaceStyle: KosmoInterfaceStyle
    textThemeAppearance: nimkit.SettingsTheme
    appearanceObserver: nimkit.NotificationObserverToken
    frontends: seq[KosmoApplication]
    aboutWindow: nimkit.Window
    cliServer: KosmoCliOpenServer

  KosmoWindowLifecycle = ref object of nimkit.Responder
    monitorsGitStatus: bool
    frontend: backrefs.BackRef[KosmoApplication]

  KosmoDetachedWindowLifecycle = ref object of nimkit.Responder
    controller: WeakRef[KosmoDockController]

  KosmoNimdexSettingsTarget = ref object of nimkit.Responder
    controller: backrefs.BackRef[KosmoDockController]
    manager: backrefs.BackRef[KosmoWindowManager]

  KosmoTmuxPane = object
    pane: TmuxPane
    document: KosmoPaneDocument
    ready: bool
    requestedColumns, requestedRows: int

  KosmoTmuxAttachment = ref object
    backRefs: backrefs.BackRefSet[KosmoTmuxAttachment]
    client: TmuxClient
    host, socketPath, identifier: string
    panes: Table[string, KosmoTmuxPane]
    attachGroup: KosmoEditorGroup
    newWindowGroups: Table[string, KosmoEditorGroup]
    cancelPoll: proc() {.closure.}

  KosmoApplication* = ref object
    backRefs: backrefs.BackRefSet[KosmoApplication]
    tmuxAttachments: seq[KosmoTmuxAttachment]
    application*: nimkit.Application
    window*: nimkit.Window
    editorView*: KosmoEditorView
    editorPane*: KosmoEditorPane
    documentTabs*: nimkit.DocumentTabs
    statusLabel*: nimkit.Label
    fileTree*: FileTree
    fileBrowserPanel*: FileBrowserPanel
    gitDiffPanel*: KosmoGitDiffPanel
    gitHubPanel*: KosmoGitHubPanel
      ## The most recently shown of the window's per-project GitHub tabs.
    sidebarPane*: KosmoSidebarPane
    sidebarTabs*: nimkit.CompactTabView
    searchPanel*: KosmoFileSearchPanel
    quickOpenPanel*: QuickOpenPanel
    splitView*: nimkit.SplitView
    dockView*: nimkit.DockView
    contentView*: nimkit.MenuRootView
    documentView: KosmoContentView
    dockController: KosmoDockController
    xSettingsWindow: KosmoSettingsWindow
    xNimdexSettingsTarget: KosmoNimdexSettingsTarget
    xPreferEditorPanes: bool
    xTerminalOptionAsMeta: bool
    xTerminalLinksEnabled: bool
    xJustifyMarkdown: bool
    xTerminalInputPolicy: KosmoTerminalInputPolicy
    xTerminalPalette: nimkit.TerminalPalette
    xTerminalTheme: string
    xRichTextThemes: array[KosmoThemeTarget, ContentTheme]
    xWindowManager: backrefs.BackRef[KosmoWindowManager]
    xWindowLifecycle: KosmoWindowLifecycle
    xCliWindowId: string
    xHasFileBrowser: bool
    xClosed: bool
