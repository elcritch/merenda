## A frontend-oriented facade for the Moe editor engine.
##
## Kosmo owns a Moe editor and projects it into a cell grid. GUI frontends
## translate their input and paint the returned cells; Moe implementation types
## remain private to this module.

import std/[algorithm, hashes, json, monotimes, options, os, strutils, tables, unicode]
import ./panekeys
import ./lsptcp
export panekeys.KosmoPaneCommand
from std/times import initDuration

import matter/grammarpackages as matterPackages
from ../nimkit/text/matterhighlighting import nil
import moepkg/celina_backend as celina
import pkg/results as pkgResults
import pkg/chronos as moeAsync

import
  moepkg/[
    editor, editor_buffers, editor_display, editor_file, editor_frame,
    editor_render_views, frontend_input, handler, completion, command_line, config,
    config_loader, editor_window, encoding, key_router, motion, viewer_mode,
    window_manager,
  ]
import moepkg/buffer/edit as moeEdit
from moepkg/buffer/undo import beginTransaction, commitTransaction, rollbackTransaction
import moepkg/[editor_window_layout, visible_rows]
import moepkg/buffer/highlight as moeBufferHighlight
import moepkg/command_completion as moeCommandCompletion
import moepkg/command_handlers/config_ops as moeConfigOps
import moepkg/command_handlers/handler_result as moeHandlerResult
from moepkg/command_handlers/mode_dispatchers import handleVisualMode
import moepkg/command_handlers/result_processor as moeResults
import moepkg/command_handlers/recovery_ops as moeRecoveryOps
import moepkg/editor_reload as moeReload
import moepkg/editor_hooks as moeHooks
import moepkg/lsp_integration as moeLspIntegration
import moepkg/lsp_service as moeLspService
import moepkg/lsp/protocol/enums as moeLspEnums
import moepkg/editor_lsp as moeLsp
import moepkg/editor_file_jobs as moeJobs
import moepkg/editor_mode as moeMode
import moepkg/recovery_index as moeRecovery
import moepkg/recovery_manager as moeRecoveryManager
import moepkg/emergency as moeEmergency
import moepkg/registers as moeRegisters
import moepkg/buffer/file_io as moeFileIo
import moepkg/config_mode as moeConfigMode
import moepkg/help_viewer as moeHelpViewer
import moepkg/highlight as moeHighlight
from moepkg/buffer/file_io import loadFileWithContent
from moepkg/buffer/core import
  BufferId, getLine, getTextString, len, setContentReplacedHook, setFileReadHook,
  setRowsMovedHook
from moepkg/command_handlers/visual_commands import visualDelete, operandArea
from moepkg/registers import storeYanked
from moepkg/color import EditorColorPairIndex
from moepkg/render_utils import
  bottomAreaHeight, overlayInput, searchHighlightStyle, screenXToCharIndex,
  displayWidthSubstrWithTabs
from moepkg/search_utils import shouldIgnoreCase
from moepkg/unicode_utils import byteToCharPos
from moepkg/uri_utils import findAllUris
import moepkg/key_bindings/registry as moeKeys
import moepkg/modes as moeModes
from moepkg/pending_input import cancelAll
import moepkg/visual_selection as moeVisualSelection
import moepkg/syntax/matter_backend as moeMatter
import moepkg/types as moeTypes
import sigils/threads
import sigils/weakrefs

import ../nimkit/text/mattergrammarassets
import ../services/textsearch
import ./matterworkers
import ./moelogging
import ./cli
import ../nimkit/themes/contentthemepalettes
from ../nimkit/text/markdownviews import applyContentTheme, `contentTheme=`
from ../nimkit/text/syneditviews import toSynEditTheme, `contentTheme=`
from ../nimkit/terminal/terminalpalettes import toTerminalPalette
when defined(features.merenda.terminal) or defined(features.merenda.kosmo):
  from ../nimkit/terminal/terminalviews import `contentTheme=`
from ../services/assetcache import assetCacheDirectory
export
  contentthemepalettes, applyContentTheme, toSynEditTheme, toTerminalPalette,
  `contentTheme=`
import ./vscodegrammars

when not defined(moe.embedded):
  when hasAsyncSupport:
    {.error: "Merenda's Moe facade requires Celina's synchronous backend".}

type
  KosmoClipboardSelection* {.pure.} = enum
    Clipboard
    Primary

  KosmoClipboardReader* = proc(selection: KosmoClipboardSelection): string {.closure.}
  KosmoClipboardWriter* =
    proc(selection: KosmoClipboardSelection, text: string): bool {.closure.}

  KosmoTextMateGrammarOrigin* {.pure.} = enum
    BuiltIn
    Added

  KosmoTextMateGrammar* = object
    ## A TextMate grammar available to Kosmo without exposing Matter types.
    name*: string
    scopeName*: string
    origin*: KosmoTextMateGrammarOrigin
    identifier*: string
    languageId*: string
    rootPath*: string
    extensions*: seq[string]
    fileNames*: seq[string]

  MatterSyntaxFallbackState = ref object
    highlightVersions: Table[BufferId, int]
    snapshots: Table[BufferId, tuple[version: int, text: string]]

  MatterRemapKind = enum
    rrekClear
    rrekSingleLine
    rrekMultiLine

  MatterRemapEvent = object
    kind: MatterRemapKind
    row, colDelta, lineCharLenAfter, editCol: int
    firstAffectedRow, lastAffectedRowBefore, lastAffectedRowAfter: int
    preservesFirstRow: bool

  SearchLocation = object
    bufferId: BufferId
    contentVersion: int
    match, cursor: moeTypes.BufferPosition

  KosmoSearchState* = object
    ## Saved search projection for one frontend pane. Default means no search.
    pattern: Option[TextSearchPattern]
    location: Option[SearchLocation]
    query, error: string
    regularExpression, ignoreCase: bool
    nativeSearch: moeTypes.SearchSpec
    nativeHighlightsDisabled: bool

  KosmoEditor* = ref object
    editor: Editor
    nimLspCommand: string
    nimLspRequested: bool
    hostMessage: string
    hostMessageDeadline: Option[MonoTime]
    temporaryBufferIds: Table[string, BufferId]
    workingDirectory: string
    textMateGrammars: seq[KosmoTextMateGrammar]
    matterSources: seq[moeMatter.MatterGrammarSource]
    matterFileTypes: seq[MatterGrammarFileType]
    viewerSources: seq[matterhighlighting.MatterGrammarSource]
    viewerGrammarRevision: uint64
    matterHighlighting: MatterHighlighting
    matterRequests: Table[BufferId, tuple[contentVersion: int, requestId: uint64]]
    matterSyntaxFallback: MatterSyntaxFallbackState
    matterLineStateVersions: Table[BufferId, int]
    configViewerState: moeTypes.ConfigModeState
    keyMappingDeadline: Option[MonoTime]
    hostCommands: seq[KosmoHostCommand]
    hostReplayBarrier: bool
    clipboardRead: KosmoClipboardReader
    clipboardWrite: KosmoClipboardWriter
    clipboardValues: array[KosmoClipboardSelection, Option[string]]
    pollingWork: bool
    frontendBufferChange: Option[KosmoEditorViewState]
    frontendFingerprint: Hash
    xFrontendRevision: uint64
    recoveryDirectory: string
    recoveryCheckpoint: Option[MonoTime]
    recoveryFingerprint: Hash
    recoverySessions: seq[string]
    searchState: KosmoSearchState

  KosmoBufferId* = distinct int
    ## Stable identity for a Moe buffer without exposing Moe's buffer types.

  KosmoHoverTarget* = object
    bufferId*: KosmoBufferId
    version*: int
    line*, column*: int

  KosmoTab* = object
    ## Frontend-neutral information for one tab in the active editor window.
    id*: KosmoBufferId
    title*: string
    filePath*: Option[string]
    modified*: bool
    readOnly*: bool
    active*: bool
    temporary*: bool

  KosmoStatus* = object
    ## A consistent snapshot of the status information Kosmo displays.
    modeLabel*: string
    message*: string
    gitBranch*: string
    gitAdded*: int
    gitModified*: int
    gitDeleted*: int

  KosmoCommandLine* = object
    ## The command input currently owned by Moe's command overlay.
    visible*: bool
    text*: string
    cursor*: int

  KosmoPopupMenuKind* {.pure.} = enum
    Completion
    CommandCompletion

  KosmoPopupMenuItem* = object
    title*: string
    detail*: string

  KosmoPopupMenu* = object
    kind*: KosmoPopupMenuKind
    items*: seq[KosmoPopupMenuItem]
    selectedIndex*: int
    firstIndex*: int
    maxVisibleItems*: int
    anchorRow*: int
    anchorColumn*: int

  KosmoCursor* = object ## Moe's cursor position in the rendered cell grid.
    row*: int
    column*: int
    visible*: bool

  KosmoBufferCursor* = object ## Zero-based cursor position in the active text buffer.
    line*: int
    column*: int

  KosmoSearchDirection* {.pure.} = enum
    Forward
    Backward

  KosmoSelectionKind* {.pure.} = enum
    Character
    Block
    Line

  KosmoSelection* = object
    ## Value snapshot of Moe's active selection using zero-based rune positions.
    ## Endpoints are inclusive; block selections describe a rectangle.
    bufferId*: KosmoBufferId
    kind*: KosmoSelectionKind
    anchor*: KosmoBufferCursor
    focus*: KosmoBufferCursor
    first*: KosmoBufferCursor
    last*: KosmoBufferCursor

  KosmoEditorMode* {.pure.} = enum
    Normal
    Insert
    Replace
    Visual
    Command
    Other

  KosmoKeyOutcome* = object ## The semantic outcome of sending a physical key to Moe.
    valid*: bool
    continueRunning*: bool
    closeTabRequested*: bool

  KosmoHostCommandKind* {.pure.} = enum
    Help
    Config
    SplitBelow
    SplitRight
    NewBelow
    NewRight
    CloseTab
    SaveAndCloseTab
    DeleteBuffer
    Recovery
    Output
    Jobs
    Terminal
    Pane

  KosmoHostCommand* = object
    ## A parsed Moe command whose tab or pane placement belongs to the frontend.
    kind*: KosmoHostCommandKind
    filename*: Option[string]
    paneCommand*: KosmoPaneCommand
    forceClose*: bool
    bufferId*: Option[KosmoBufferId]
    text*: string
    keepFocus*: bool

  KosmoRecoveryEntry* = object
    ## One preserved copy; `copyPath` is its stable key for restore or discard.
    copyPath*, originalPath*, savedAt*, note*: string
    reviewed*, restored*, changedSince*: bool

  KosmoEditorViewState* = object
    ## Cursor, selection, and viewport for one buffer projection in a frontend.
    bufferId: Option[KosmoBufferId]
    cursorLine: int
    cursorColumn: int
    preferredColumn: int
    viewportTopLine: int
    viewportTopWrapOffset: int
    viewportLeftColumn: int
    viewportDetachedFromCursor: bool
    scrollAnimation: moeTypes.ScrollAnimation
    visualSelection: moeTypes.VisualSelection
    pointerSelection: moeTypes.PointerSelectionGesture
    selectionMode: moeModes.EditorMode
    previousMode: moeModes.EditorMode

  KosmoTabCloseResult* = object
    closed*: bool
    message*: string

  KosmoSaveResult* = object
    saved*: bool
    message*: string

  KosmoMoeThemeApplyResult* = object
    applied*: bool
    message*: string

  RenderBuffer* = object
    buffer: Buffer

  RenderCell* = Cell

  KeyModifier* = enum
    kmControl
    kmAlt
    kmShift
    kmMeta

  GridRegion* = object ## A rectangle in the rendered cell grid.
    row*, column*, rows*, columns*: int

  PointerButton* = enum
    pbPrimary
    pbMiddle
    pbSecondary
    pbOther

  PointerAction* = enum
    paPress
    paRelease
    paMove
    paDrag

  PointerInput* = object ## A pointer event in rendered cell-grid coordinates.
    row*, column*: int
    button*: PointerButton
    action*: PointerAction
    clickCount*: Natural
    modifiers*: set[KeyModifier]

  ScrollInput* = object
    ## A physical-line scroll event in rendered cell-grid coordinates.
    row*, column*: int
    deltaPhysicalRows*: int
    modifiers*: set[KeyModifier]

  ScrollOutcome* = object
    ## Moe's requested and applied scroll movement, plus repaint bounds.
    handled*: bool
    region*: GridRegion
    requestedRows*: int
    appliedRows*: int
    viewportPhysicalRowsMoved*: int

  FileOpenResult* = object ## The outcome of loading a file into the active Moe buffer.
    loaded*: bool
    message*: string

proc pollFrontendWork*(editor: KosmoEditor): bool
proc installFrontendHooks(editor: KosmoEditor)
proc clearFrontendHooks(editor: KosmoEditor)
proc readHostClipboard(editor: KosmoEditor)
proc writeHostClipboard(editor: KosmoEditor)
proc nonblockingAsyncStep()
proc stopFrontendWork(editor: KosmoEditor)

func initGridRegion*(row, column, rows, columns: int): GridRegion =
  GridRegion(row: row, column: column, rows: max(rows, 0), columns: max(columns, 0))

func initPointerInput*(
    row, column: int,
    button: PointerButton = pbPrimary,
    action: PointerAction = paPress,
    clickCount: Natural = 1,
    modifiers: set[KeyModifier] = {},
): PointerInput =
  PointerInput(
    row: row,
    column: column,
    button: button,
    action: action,
    clickCount: clickCount,
    modifiers: modifiers,
  )

func initScrollInput*(
    row, column, deltaPhysicalRows: int, modifiers: set[KeyModifier] = {}
): ScrollInput =
  ScrollInput(
    row: row, column: column, deltaPhysicalRows: deltaPhysicalRows, modifiers: modifiers
  )

const KosmoMoeDefaultThemeIdentifier* = "default"

proc moeThemesDirectory*(): string =
  ## Return Moe's standard directory for user-installed TOML themes.
  getHomeDir() / ".config" / "moe" / "themes"

proc bundledMoeThemesDirectory*(): string =
  ## Install embedded Moe themes and return their directory in Kosmo's asset cache.
  installBundledContentThemes(assetCacheDirectory("kosmo") / "moe")

proc activeMoeThemeIdentifier*(editor: KosmoEditor): string =
  ## Return the stable identifier for the theme currently configured in Moe.
  if editor.isNil or editor.editor.isNil:
    return
  case editor.editor.config.theme.kind
  of tkDefault:
    KosmoMoeDefaultThemeIdentifier
  of tkConfig:
    editor.editor.config.theme.path.contentThemeIdentifier()
  of tkVscode:
    "vscode"

proc availableMoeThemes*(editor: KosmoEditor): seq[ContentTheme] =
  ## Return bundled and installed themes, retaining a custom active path.
  result = discoverContentThemes(bundledMoeThemesDirectory())
  result.mergeContentThemes(discoverContentThemes(moeThemesDirectory()))
  if editor.isNil or editor.editor.isNil or editor.editor.config.theme.kind != tkConfig:
    result.sortContentThemes()
    return
  let currentPath = editor.editor.config.theme.path.normalizedThemePath()
  if not fileExists(currentPath):
    result.sortContentThemes()
    return
  let current =
    try:
      currentPath.loadContentTheme()
    except CatchableError:
      return
  for theme in result:
    if theme.identifier == current.identifier:
      result.sortContentThemes()
      return
  result.mergeContentThemes([current])
  result.sortContentThemes()

proc standaloneMoeThemes*(): seq[ContentTheme] =
  ## Discover bundled and user-installed themes without an editor instance.
  result = discoverContentThemes(bundledMoeThemesDirectory())
  result.mergeContentThemes(discoverContentThemes(moeThemesDirectory()))

proc moeThemePalette*(identifier: string): ContentThemePalette =
  ## The shared palette for a Moe theme identifier; the default when unresolved.
  if identifier.len > 0:
    for theme in standaloneMoeThemes():
      if theme.identifier == identifier:
        return theme.palette
  initContentPalette()

proc applyMoeTheme*(
    editor: KosmoEditor, theme: ContentTheme
): KosmoMoeThemeApplyResult =
  ## Apply a discovered theme to Moe's live configuration.
  if editor.isNil or editor.editor.isNil:
    return KosmoMoeThemeApplyResult(message: "The editor is closed.")
  if theme.kind == ctkFile and not fileExists(theme.path):
    return KosmoMoeThemeApplyResult(message: "Theme not found: " & theme.name)

  let previousTheme = editor.editor.config.theme
  case theme.kind
  of ctkPalette:
    return
      KosmoMoeThemeApplyResult(message: "The Moe engine requires a file-backed theme.")
  of ctkDefault:
    editor.editor.config.theme.kind = tkDefault
    editor.editor.config.theme.path = ""
  of ctkFile:
    editor.editor.config.theme.kind = tkConfig
    editor.editor.config.theme.path = theme.path

  var validation = newValidationResult()
  initTheme(editor.editor.config, validation)
  if validation.hasErrors:
    editor.editor.config.theme = previousTheme
    initTheme(editor.editor.config)
    result.message = "Failed to load theme: " & validation.toErrorMessages().join("; ")
    editor.editor.state.statusMessage = result.message
    return

  result.applied = true
  result.message = "Theme changed to: " & theme.name
  editor.editor.state.statusMessage = result.message

proc `workingDirectory=`*(editor: KosmoEditor, path: string) =
  ## Set the directory used to resolve Moe's relative file commands.
  if not editor.isNil:
    editor.workingDirectory =
      if path.len > 0 and dirExists(path):
        absolutePath(path)
      else:
        ""

func workingDirectory*(editor: KosmoEditor): string =
  ## Return the directory used to resolve Moe's relative file commands.
  if not editor.isNil:
    result = editor.workingDirectory

template inWorkingDirectory(editor: KosmoEditor, body: untyped): untyped =
  if editor.workingDirectory.len == 0 or not dirExists(editor.workingDirectory):
    body
  else:
    let previousDirectory = getCurrentDir()
    try:
      setCurrentDir(editor.workingDirectory)
      body
    finally:
      setCurrentDir(previousDirectory)

proc newKosmoMatterGrammarSources(): seq[moeMatter.MatterGrammarSource] =
  var sources =
    newSeqOfCap[moeMatter.MatterGrammarSource](matterPackages.knownGrammars.len)
  for contribution in matterPackages.knownGrammars:
    var source = moeMatter.MatterGrammarSource(
      content: contribution.bundledMatterGrammarContents(),
      path: contribution.archiveMember,
    )
    when compiles(source.fileTypes = @[]):
      source.fileTypes =
        if contribution.scopeName == matterPackages.terraformGrammar.scopeName:
          @["hcl", "tf", "tfvars"]
        else:
          @[]
    sources.add move source
  sources

proc builtInTextMateGrammars(): seq[KosmoTextMateGrammar] =
  for contribution in matterPackages.knownGrammars:
    result.add KosmoTextMateGrammar(
      name: contribution.displayName,
      scopeName: contribution.scopeName,
      origin: KosmoTextMateGrammarOrigin.BuiltIn,
    )
  result.sort do(left, right: KosmoTextMateGrammar) -> int:
    result = cmpIgnoreCase(left.name, right.name)
    if result == 0:
      result = cmp(left.scopeName, right.scopeName)

proc installedGrammarState(): tuple[
  grammars: seq[KosmoTextMateGrammar],
  sources: seq[moeMatter.MatterGrammarSource],
  fileTypes: seq[MatterGrammarFileType],
  viewerSources: seq[matterhighlighting.MatterGrammarSource],
] =
  let installations = installedVscodeGrammars()
  result.viewerSources = installations.viewerGrammarSources()
  for installed in installations:
    let candidate = installed.candidate
    result.grammars.add KosmoTextMateGrammar(
      name: candidate.name,
      scopeName: candidate.scopeName,
      origin: KosmoTextMateGrammarOrigin.Added,
      identifier: candidate.id,
      languageId: candidate.languageId,
      rootPath: installed.directory / candidate.rootPath,
      extensions: candidate.extensions,
      fileNames: candidate.fileNames,
    )
    for source in installed.sources:
      result.sources.add moeMatter.MatterGrammarSource(
        content: source.content, path: source.path
      )
    result.fileTypes.add MatterGrammarFileType(
      identifier: candidate.id,
      languageId: candidate.languageId,
      rootPath: installed.directory / candidate.rootPath,
      extensions: candidate.extensions,
      fileNames: candidate.fileNames,
    )
  result.grammars.sort do(left, right: KosmoTextMateGrammar) -> int:
    result = cmpIgnoreCase(left.name, right.name)
    if result == 0:
      result = cmp(left.identifier, right.identifier)

proc kosmoMatterGrammarState(): tuple[
  grammars: seq[KosmoTextMateGrammar],
  sources: seq[moeMatter.MatterGrammarSource],
  fileTypes: seq[MatterGrammarFileType],
  viewerSources: seq[matterhighlighting.MatterGrammarSource],
] =
  result.grammars = builtInTextMateGrammars()
  result.sources = newKosmoMatterGrammarSources()
  let installed = installedGrammarState()
  result.grammars.add installed.grammars
  result.sources.add installed.sources
  result.fileTypes = installed.fileTypes
  result.viewerSources = installed.viewerSources
  result.fileTypes.add MatterGrammarFileType(
    identifier: matterPackages.nifGrammar.packageKey,
    languageId: matterPackages.nifGrammar.languageId,
    rootPath: matterPackages.nifGrammar.archiveMember,
    extensions: @[".nif"],
  )

func title*(origin: KosmoTextMateGrammarOrigin): string =
  case origin
  of KosmoTextMateGrammarOrigin.BuiltIn: "Built-in"
  of KosmoTextMateGrammarOrigin.Added: "Added"

proc availableTextMateGrammars*(editor: KosmoEditor): seq[KosmoTextMateGrammar] =
  ## Return the TextMate grammars currently installed for Moe highlighting.
  if not editor.isNil and not editor.editor.isNil:
    result = editor.textMateGrammars

proc viewerGrammarSources*(
    editor: KosmoEditor
): seq[matterhighlighting.MatterGrammarSource] =
  ## Return installed TextMate grammar snapshots for native document viewers.
  if not editor.isNil:
    result = editor.viewerSources

func viewerGrammarRevision*(editor: KosmoEditor): uint64 =
  ## Identify the currently loaded native-viewer grammar set for this editor.
  if not editor.isNil:
    result = editor.viewerGrammarRevision

func hostCommand(r: moeHandlerResult.HandlerResult): Option[KosmoHostCommand] =
  var command: KosmoHostCommand
  case r.kind
  of moeHandlerResult.hrEnterHelpViewer:
    command.kind = KosmoHostCommandKind.Help
  of moeHandlerResult.hrConfig:
    command.kind = KosmoHostCommandKind.Config
  of moeHandlerResult.hrSaveAndQuit:
    command = KosmoHostCommand(
      kind: KosmoHostCommandKind.SaveAndCloseTab,
      filename: r.saveAndQuitFilename,
      forceClose: r.forceQuitAfterSave,
    )
  of moeHandlerResult.hrBufferDelete:
    command = KosmoHostCommand(
      kind: KosmoHostCommandKind.DeleteBuffer,
      filename:
        (if r.deleteBufferArg.len > 0: some(r.deleteBufferArg)
        else: none(string)),
      forceClose: r.forceBufferDelete,
    )
  of moeHandlerResult.hrEnterRecoveryManager:
    command.kind = KosmoHostCommandKind.Recovery
  of moeHandlerResult.hrJobs:
    command =
      KosmoHostCommand(kind: KosmoHostCommandKind.Jobs, forceClose: r.hrStopJobs)
  of moeHandlerResult.hrEnterTerminal:
    command = KosmoHostCommand(
      kind: KosmoHostCommandKind.Terminal, filename: some(r.enterTerminalCommand)
    )
  of moeHandlerResult.hrHSplit:
    command = KosmoHostCommand(
      kind: KosmoHostCommandKind.SplitBelow, filename: r.hsplitFilename
    )
  of moeHandlerResult.hrVSplit:
    command = KosmoHostCommand(
      kind: KosmoHostCommandKind.SplitRight, filename: r.vsplitFilename
    )
  of moeHandlerResult.hrFilerOpenFileHSplit:
    command = KosmoHostCommand(
      kind: KosmoHostCommandKind.SplitBelow, filename: some(r.filerFilePath)
    )
  of moeHandlerResult.hrFilerOpenFileVSplit:
    command = KosmoHostCommand(
      kind: KosmoHostCommandKind.SplitRight, filename: some(r.filerFilePath)
    )
  of moeHandlerResult.hrNew:
    command.kind = KosmoHostCommandKind.NewBelow
  of moeHandlerResult.hrVnew:
    command.kind = KosmoHostCommandKind.NewRight
  else:
    command.kind = KosmoHostCommandKind.Pane
    command.paneCommand =
      case r.kind
      of moeHandlerResult.hrNextWindow: kpcFocusNext
      of moeHandlerResult.hrPrevWindow: kpcFocusPrevious
      of moeHandlerResult.hrMoveWindowLeft: kpcFocusLeft
      of moeHandlerResult.hrMoveWindowDown: kpcFocusBelow
      of moeHandlerResult.hrMoveWindowUp: kpcFocusAbove
      of moeHandlerResult.hrMoveWindowRight: kpcFocusRight
      of moeHandlerResult.hrCloseWindow: kpcClose
      of moeHandlerResult.hrIncreaseWindowHeight: kpcGrowHeight
      of moeHandlerResult.hrDecreaseWindowHeight: kpcShrinkHeight
      of moeHandlerResult.hrIncreaseWindowWidth: kpcGrowWidth
      of moeHandlerResult.hrDecreaseWindowWidth: kpcShrinkWidth
      of moeHandlerResult.hrEqualizeWindows: kpcEqualize
      else: kpcNone
    if command.paneCommand == kpcNone:
      return
    if r.kind == moeHandlerResult.hrCloseWindow:
      command.forceClose = r.forceClose
  some(command)

proc configureNimdexService(editor: Editor, command: string) =
  let service = editor.lsp.service
  var config = service.getConfig("nim").get(
      moeLspService.LanguageServerConfig(extensions: @["nim", "nims"])
    )
  let args = parseCmdLine(command)
  config.enabled = true
  if kosmoLspLauncherExecutable.len > 0 and
      (command.startsWith("tcp://") or defined(posix)):
    config.command = kosmoLspLauncherExecutable
    config.args = @[KosmoLspExecFlag] & args
  elif args.len > 0:
    config.command = args[0]
    config.args = args[1 .. ^1]
  service.setConfig("nim", config)

proc setHostMessage*(editor: KosmoEditor, message: string, warning = false) =
  ## Show `message` in the editor's status bar, taking precedence over Moe's
  ## own status until the deadline. Embedders report user-facing feedback —
  ## search outcomes, declined requests — through this channel so ordinary
  ## refreshes keep displaying it.
  if editor.isNil or message.len == 0:
    return
  editor.hostMessage = strutils.splitWhitespace(message).join(" ")
  editor.hostMessageDeadline =
    some(getMonoTime() + initDuration(seconds = (if warning: 15 else: 6)))

proc revealLocation*(
  editor: KosmoEditor, line, column: int, centered = false
): bool {.discardable.}

proc routeMoeMessages(editor: KosmoEditor): bool =
  if editor.isNil or editor.editor.isNil:
    return
  let state = editor.editor.state
  let message = state.statusMessage
  if message.len > 0:
    # Moe reports a successful definition jump after setting the target cursor.
    # Center before the pane captures its new buffer and viewport state.
    if message.startsWith("Definition at line ") or message.startsWith("Definition in "):
      let cursor = editor.editor.activeWindow().cursor
      discard editor.revealLocation(cursor.line, cursor.column, centered = true)
    let normalized = message.toLowerAscii()
    editor.setHostMessage(
      message,
      warning =
        "error" in normalized or "failed" in normalized or "warning" in normalized,
    )
    editor.editor.state.setStatusQuiet("")
    result = true
  if not state.notificationPopup.isNil and state.notificationPopup.queue.len > 0:
    for notification in state.notificationPopup.queue:
      editor.setHostMessage(
        notification.message,
        warning = notification.level in {moeTypes.nlError, moeTypes.nlWarning},
      )
    state.notificationPopup.queue.setLen(0)
    result = true

proc newKosmoEditor*(
    text = "", workingDirectory = "", nimLspCommand = ""
): KosmoEditor =
  ## Create an editor with Moe's default configuration and optional initial text.
  startMoeMessageForwarding()
  var config = newEditorConfig()
  config.standard.mouse = true
  config.standard.statusLine = false
  config.standard.colorMode = cm24bit
  config.tabLine.enable = false
  config.autocomplete.lspOnlyAfterDot = true
  # Auto-indented empty lines otherwise appear as bright trailing whitespace.
  config.highlight.trailingSpaces = false
  # Kosmo presents editor notifications in its own status bar.
  config.notification.popupNotifications = false
  config.notification.lspForcePopup = false
  config.notification.lspScreenNotify = false
  if nimLspCommand.len > 0:
    config.lsp.enable = true
    if nimLspCommand.startsWith("tcp://"):
      if kosmoLspLauncherExecutable.len == 0:
        raise
          newException(ValueError, "TCP LSP requires a Kosmo LSP launcher executable")
      config.lsp.servers["nim"] = LspServerConfig(
        command:
          kosmoLspLauncherExecutable & " " &
          kosmoLspChildArguments(nimLspCommand).join(" ")
      )
    else:
      when defined(posix):
        if kosmoLspLauncherExecutable.len > 0:
          config.lsp.servers["nim"] = LspServerConfig(
            command:
              kosmoLspLauncherExecutable & " " &
              kosmoLspChildArguments(nimLspCommand).join(" ")
          )
        else:
          config.lsp.servers["nim"] = LspServerConfig(command: nimLspCommand)
      else:
        config.lsp.servers["nim"] = LspServerConfig(command: nimLspCommand)
  # Matter parsing is owned by Kosmo's asynchronous adapter. Keep Moe on its
  # built-in backend so opening, editing, and rendering never parse a live
  # buffer through Matter on the UI thread.
  config.highlight.backend = hbBuiltin
  let grammarState = kosmoMatterGrammarState()
  result = KosmoEditor(
    temporaryBufferIds: initTable[string, BufferId](),
    nimLspCommand: nimLspCommand,
    nimLspRequested: nimLspCommand.len > 0,
    textMateGrammars: grammarState.grammars,
    matterSources: grammarState.sources,
    matterFileTypes: grammarState.fileTypes,
    viewerSources: grammarState.viewerSources,
    matterRequests: initTable[BufferId, tuple[contentVersion: int, requestId: uint64]](),
    matterSyntaxFallback: MatterSyntaxFallbackState(
      highlightVersions: initTable[BufferId, int](),
      snapshots: initTable[BufferId, tuple[version: int, text: string]](),
    ),
    matterLineStateVersions: initTable[BufferId, int](),
  )
  result.`workingDirectory=`(workingDirectory)
  # Moe captures the LSP workspace root during construction.
  result.inWorkingDirectory:
    result.editor = newEditor(config)
  if nimLspCommand.len > 0:
    result.editor.configureNimdexService(nimLspCommand)
  result.editor.hostPopupMenus = true
  let host = result.unsafeWeakRef()
  let service = result.editor.lsp.service
  let originalLogMessage = service.onLogMessage
  service.onLogMessage = proc(
      langId: string, msgType: moeLspEnums.MessageType, message: string
  ) {.gcsafe.} =
    originalLogMessage(langId, msgType, message)
    if msgType != moeLspEnums.mtLog:
      {.cast(gcsafe).}:
        let level =
          case msgType
          of moeLspEnums.mtError: "error"
          of moeLspEnums.mtWarning: "warning"
          else: "info"
        host[].setHostMessage(
          "LSP " & langId & " " & level & ": " & message,
          msgType in {moeLspEnums.mtError, moeLspEnums.mtWarning},
        )
  let originalRestart = service.onServerRestart
  service.onServerRestart = proc(langId: string) {.gcsafe.} =
    originalRestart(langId)
    {.cast(gcsafe).}:
      discard host[].routeMoeMessages()
  result.editor.hostCommandFilter = proc(e: Editor, command: ParsedCommand): bool =
    # Kosmo owns buffer visibility across panes, so it must perform :q's
    # safe-close check before Moe validates against its internal windows.
    if command.action == claQuit and command.args.len == 0 and
        e.currentMode() != moeModes.EditorMode.Config:
      host[].hostCommands.add KosmoHostCommand(
        kind: KosmoHostCommandKind.CloseTab,
        forceClose: "force" in command.flags,
        bufferId: some(KosmoBufferId(int(e.activeBuffer.id))),
      )
      # Intercept the handled result after command dispatch so Moe's replay
      # loop observes the host request and stops the remaining mapping keys.
      host[].hostReplayBarrier = true
      return true
  result.editor.hostResultFilter = proc(
      e: Editor, r: moeHandlerResult.HandlerResult
  ): bool =
    if host[].hostReplayBarrier:
      host[].hostReplayBarrier = false
      if r.kind == moeHandlerResult.hrHandled:
        return true
    let request = r.hostCommand()
    if request.isSome:
      var command = request.get
      command.bufferId = some(KosmoBufferId(int(e.activeBuffer.id)))
      if command.kind == KosmoHostCommandKind.DeleteBuffer and command.filename.isSome:
        let resolved = e.resolveBufferArg(command.filename.get)
        if resolved.isErr:
          e.state.statusMessage = resolved.error
          return true
        command.bufferId = some(KosmoBufferId(int(resolved.get)))
      host[].hostCommands.add command
      return true
  discard result.editor.addCommandAlias("x", claSaveAndQuit)
  result.installFrontendHooks()
  result.editor.setFrontendGitStatusEnabled(true)
  if text.len > 0:
    discard result.editor.handleKeyCombo(moeKeys.toKeyCombo('i'))
    discard result.editor.handleTextInput(text)
    discard result.editor.handleKeyCombo(moeKeys.toSpecialKeyCombo(moeKeys.skEscape))
  discard forwardMoeMessages()

proc nimdexRequested*(editor: KosmoEditor): bool =
  ## Return whether a Nimdex connection has been requested.
  not editor.isNil and editor.nimLspRequested

proc nimdexConnectionStatus*(editor: KosmoEditor): string =
  ## Describe the actual Nim language server connection state.
  if editor.isNil or editor.editor.isNil or not editor.nimLspRequested:
    return "Disconnected"
  let worker = editor.editor.lsp.service.getWorker("nim")
  if worker.isNone:
    return "Disconnected or connection failed"
  if worker.get.isRunning: "Connected" else: "Connecting…"

proc disconnectNimdex*(editor: KosmoEditor) =
  ## Stop the Nim LSP worker and prevent automatic restart.
  if editor.isNil or editor.editor.isNil:
    return
  editor.nimLspRequested = false
  let service = editor.editor.lsp.service
  var config = service.getConfig("nim")
  if config.isSome:
    var disabled = config.get
    disabled.enabled = false
    service.setConfig("nim", disabled)
  discard service.stopWorker("nim")
  editor.editor.lsp.clearProgressForLanguage("nim")

proc connectNimdex*(editor: KosmoEditor, command: string): string =
  ## Start a Nim LSP worker and resynchronize open buffers.
  if editor.isNil or editor.editor.isNil or command.len == 0:
    return "Enter a Nimdex command or daemon address."
  if command.startsWith("tcp://"):
    try:
      discard parseLspTcpEndpoint(command)
    except ValueError as error:
      return error.msg
    if kosmoLspLauncherExecutable.len == 0:
      return "TCP connections require the Kosmo LSP launcher."
  editor.disconnectNimdex()
  let service = editor.editor.lsp.service
  editor.editor.configureNimdexService(command)
  editor.editor.config.lsp.enable = true
  editor.editor.lsp.setEnabled(true)
  let started = service.startWorker("nim")
  if started.isErr:
    return started.error
  editor.nimLspRequested = true
  editor.nimLspCommand = command
  editor.editor.onLspServerRestart("nim")

proc nimdexProgress*(
    editor: KosmoEditor
): tuple[active: bool, percentage: int, hundredths: int, entryPoint: string] =
  ## Return the current Nimdex indexing progress, if any.
  if editor.isNil or editor.editor.isNil or editor.editor.lsp.isNil:
    return
  for progress in editor.editor.lsp.getActiveProgressList():
    if progress.langId == "nim" and progress.title == "Nimdex indexing":
      result.active = true
      result.percentage = progress.percentage.get(0).clamp(0, 100)
      result.hundredths = result.percentage * 100
      if progress.message.isSome:
        let message = progress.message.get()
        let endPercent = message.find('%')
        if endPercent > 0 and endPercent <= 6:
          try:
            let value = parseFloat(message[0 ..< endPercent])
            if value >= 0.0 and value <= 100.0:
              result.hundredths = int(value * 100.0 + 0.5).clamp(0, 10000)
          except ValueError:
            discard
          let startName = endPercent + 1
          let endName = message.find(": ", startName)
          if endName > startName:
            result.entryPoint = message[startName ..< endName].strip()
      return

proc nimLspConfiguration*(editor: KosmoEditor): tuple[enabled: bool, command: string] =
  ## Return the Nim language server command selected for this editor.
  if editor.isNil or editor.editor.isNil:
    return
  result.enabled = editor.editor.lsp.enabled
  result.command = editor.nimLspCommand

proc reloadInstalledVscodeGrammars*(editor: KosmoEditor) =
  ## Refresh the on-disk user grammar set and restart async highlighting.
  if editor.isNil or editor.editor.isNil:
    return
  let grammarState = kosmoMatterGrammarState()
  editor.textMateGrammars = grammarState.grammars
  editor.matterSources = grammarState.sources
  editor.matterFileTypes = grammarState.fileTypes
  editor.viewerSources = grammarState.viewerSources
  inc editor.viewerGrammarRevision
  editor.matterHighlighting.close()
  editor.matterHighlighting = nil
  editor.matterRequests.clear()
  editor.matterLineStateVersions.clear()
  if not editor.matterSyntaxFallback.isNil:
    editor.matterSyntaxFallback.highlightVersions.clear()
    editor.matterSyntaxFallback.snapshots.clear()
  for buffer in editor.editor.buffers:
    buffer.highlightNeedsUpdate = true

proc close*(editor: KosmoEditor) =
  ## Release Moe-owned processes and language-server resources.
  if editor.isNil:
    return
  editor.matterHighlighting.close()
  editor.matterHighlighting = nil
  if not editor.matterSyntaxFallback.isNil:
    editor.matterSyntaxFallback.highlightVersions.clear()
    editor.matterSyntaxFallback.snapshots.clear()
  if not editor.editor.isNil:
    editor.editor.hostCommandFilter = nil
    editor.editor.hostResultFilter = nil
    editor.stopFrontendWork()
    editor.clearFrontendHooks()
    # Moe's installed buffer hooks capture the engine that owns those buffers.
    for buffer in editor.editor.buffers:
      buffer.setRowsMovedHook(nil, nil)
      buffer.setContentReplacedHook(nil)
      buffer.setFileReadHook(nil)
    editor.editor = nil

proc useEventDrivenGit*(editor: KosmoEditor) =
  ## Enable after the frontend installs workspace notifications and idle ticks.
  if not editor.isNil and not editor.editor.isNil:
    when compiles(editor.editor.setFrontendGitRefreshMode(grmEventDriven)):
      editor.editor.setFrontendGitRefreshMode(grmEventDriven)

proc `gitStatusEnabled=`*(editor: KosmoEditor, enabled: bool) =
  ## Enable Git work only when the host presents repository decorations.
  if not editor.isNil and not editor.editor.isNil:
    editor.editor.setFrontendGitStatusEnabled(enabled)

proc notifyGitRepositoryChanged*(editor: KosmoEditor, rootPath = "") =
  ## Invalidate Moe's Git cache on the editor's owning thread.
  if not editor.isNil and not editor.editor.isNil:
    when compiles(editor.editor.notifyGitRepositoryChanged(rootPath)):
      editor.editor.notifyGitRepositoryChanged(rootPath)

proc armKeyMappingTimeout(editor: KosmoEditor) =
  let timeoutMs = editor.editor.keyRouter.nextTimeoutMs()
  editor.keyMappingDeadline =
    if timeoutMs > 0:
      some(getMonoTime() + initDuration(milliseconds = timeoutMs))
    else:
      none(MonoTime)

proc pollKeyMappingTimeout(editor: KosmoEditor): bool =
  if editor.keyMappingDeadline.isNone or getMonoTime() < editor.keyMappingDeadline.get:
    return
  editor.keyMappingDeadline = none(MonoTime)
  if editor.editor.keyRouter.nextTimeoutMs() == 0:
    return
  discard editor.inWorkingDirectory:
    editor.readHostClipboard()
    editor.editor.handleKeyMappingTimeout()
  editor.writeHostClipboard()
  editor.armKeyMappingTimeout()
  true

proc pollGitStatus*(editor: KosmoEditor): bool =
  ## Advance frontend work and report any visible change, including Git status.
  editor.pollFrontendWork()

proc readEncodingSample(path: string): string =
  let sampleLength = min(getFileSize(path), (EncodingDetectionSampleSize + 4).int64).int
  if sampleLength == 0:
    return
  var file: File
  if not open(file, path, fmRead):
    raise newException(IOError, "Cannot open file: " & path)
  defer:
    file.close()
  result = newString(sampleLength)
  result.setLen(file.readBuffer(addr result[0], sampleLength))

proc isTextEncodingSample(sample: string): bool =
  var
    encoding = detectCharacterEncoding(sample)
    bomLength = 0
  case encoding
  of CharacterEncoding.utf8:
    if sample.startsWith("\xEF\xBB\xBF"):
      bomLength = 3
  of CharacterEncoding.utf16:
    bomLength = 2
    encoding =
      if sample.startsWith("\xFF\xFE"):
        CharacterEncoding.utf16Le
      else:
        CharacterEncoding.utf16Be
  of CharacterEncoding.utf32:
    bomLength = 4
    encoding =
      if sample.startsWith("\xFF\xFE"):
        CharacterEncoding.utf32Le
      else:
        CharacterEncoding.utf32Be
  of CharacterEncoding.unknown:
    return
  else:
    discard
  let
    content =
      if bomLength < sample.len:
        sample[bomLength ..^ 1]
      else:
        ""
    decoded = decodeToUtf8(content, encoding)
  if pkgResults.isErr(decoded):
    return
  result = '\0' notin decoded.get

proc validateFileOpen(editor: KosmoEditor, path: string): FileOpenResult =
  if editor.isNil or editor.editor.isNil:
    return FileOpenResult(message: "The editor is closed.")
  if fileExists(path):
    try:
      if not path.readEncodingSample().isTextEncodingSample():
        return FileOpenResult(
          message: "Kosmo cannot open a binary file or unsupported text encoding."
        )
    except CatchableError as error:
      return FileOpenResult(message: error.msg)
  FileOpenResult(loaded: true)

proc openFileBuffer(
    editor: KosmoEditor, path: string, reusePristineBuffer: bool
): FileOpenResult =
  let pathExists = fileExists(path)
  let buffers = editor.editor.activeWindowBuffers()
  let pristineInitialBuffer =
    reusePristineBuffer and buffers.len == 1 and buffers[0].title == "No Name" and
    buffers[0].filePath.isNone and not buffers[0].modified
  let outcome =
    if pristineInitialBuffer and pathExists:
      editor.editor.loadFile(path)
    else:
      editor.editor.editFile(path)
  if pkgResults.isErr(outcome):
    logMoeFailure("open file", path, outcome.error)
    return FileOpenResult(message: outcome.error)
  if pristineInitialBuffer and not pathExists:
    discard editor.editor.closeBuffer(buffers[0].id)
  FileOpenResult(loaded: true)

proc normalizedFilePath(path: string): string =
  normalizedPath(absolutePath(path))

proc bufferIdForPath(editor: KosmoEditor, path: string): Option[BufferId] =
  let normalized = path.normalizedFilePath
  for buffer in editor.editor.buffers:
    if buffer.filePath.isSome and buffer.filePath.get.normalizedFilePath == normalized:
      return some(buffer.id)

proc activeBufferId(editor: KosmoEditor): Option[BufferId] =
  for buffer in editor.editor.activeWindowBuffers():
    if buffer.active:
      return some(buffer.id)

proc resetBufferSelection(editor: KosmoEditor) =
  editor.editor.state.pointerSelection = default(moeTypes.PointerSelectionGesture)
  if editor.editor.state.mode in {
    moeModes.EditorMode.Visual, moeModes.EditorMode.VisualBlock,
    moeModes.EditorMode.VisualLine,
  }:
    editor.editor.setMode(moeModes.EditorMode.Normal)
    editor.editor.enforceModePolicy()

proc activateTextBuffer(editor: KosmoEditor, id: BufferId): bool =
  let previousBuffer = editor.activeBufferId()
  let activated = editor.editor.tryActivateBuffer(id)
  result = activated.isOk
  if activated.isErr:
    editor.editor.state.statusMessage = activated.error
  if result and editor.activeBufferId() != previousBuffer:
    editor.resetBufferSelection()

proc forgetTemporaryBuffer(editor: KosmoEditor, id: BufferId) =
  var scopes: seq[string]
  for scope, temporaryId in editor.temporaryBufferIds:
    if temporaryId == id:
      scopes.add scope
  for scope in scopes:
    editor.temporaryBufferIds.del(scope)

proc normalizeTemporaryBuffers(editor: KosmoEditor) =
  var scopes: seq[string]
  for scope, id in editor.temporaryBufferIds:
    let buffer = editor.editor.bufferById(id)
    if buffer.isNone or buffer.get.isModified:
      scopes.add scope
  for scope in scopes:
    editor.temporaryBufferIds.del(scope)

proc temporaryBufferId(editor: KosmoEditor, scope: string): Option[BufferId] =
  if editor.temporaryBufferIds.hasKey(scope):
    some(editor.temporaryBufferIds[scope])
  else:
    none(BufferId)

proc isTemporaryBuffer(editor: KosmoEditor, id: BufferId): bool =
  for temporaryId in editor.temporaryBufferIds.values:
    if temporaryId == id:
      return true

proc discardTemporaryBuffer(
    editor: KosmoEditor, exceptId: Option[BufferId], scope: string
) =
  editor.normalizeTemporaryBuffers()
  let previous = editor.temporaryBufferId(scope)
  if previous.isNone or previous == exceptId:
    return
  editor.temporaryBufferIds.del(scope)
  discard editor.editor.closeBuffer(previous.get)

proc openFile*(
    editor: KosmoEditor, path: string, scope = "", reusePristineBuffer = true
): FileOpenResult =
  ## Permanently open `path`, promoting it when it is the temporary buffer.
  result = editor.validateFileOpen(path)
  if not result.loaded:
    if not editor.isNil and not editor.editor.isNil:
      editor.editor.state.statusMessage = result.message
    return
  editor.normalizeTemporaryBuffers()
  let existing = editor.bufferIdForPath(path)
  if existing.isSome:
    result.loaded = editor.activateTextBuffer(existing.get)
    editor.forgetTemporaryBuffer(existing.get)
    return
  result = editor.openFileBuffer(path, reusePristineBuffer)
  if not result.loaded:
    if not editor.isNil and not editor.editor.isNil:
      editor.editor.state.statusMessage = result.message
    return
  let opened = editor.activeBufferId()
  editor.discardTemporaryBuffer(opened, scope)
  editor.resetBufferSelection()

proc previewFile*(
    editor: KosmoEditor, path: string, scope = "", reusePristineBuffer = true
): FileOpenResult =
  ## Temporarily open `path`, replacing the previous unmodified preview.
  result = editor.validateFileOpen(path)
  if not result.loaded:
    return
  editor.normalizeTemporaryBuffers()
  let existing = editor.bufferIdForPath(path)
  if existing.isSome:
    result.loaded = editor.activateTextBuffer(existing.get)
    return
  let previous = editor.temporaryBufferId(scope)
  result = editor.openFileBuffer(path, reusePristineBuffer)
  if not result.loaded:
    return
  let opened = editor.activeBufferId()
  if opened.isNone:
    return FileOpenResult(message: "Moe opened the file without an active buffer.")
  editor.temporaryBufferIds.del(scope)
  if previous.isSome and previous != opened:
    discard editor.editor.closeBuffer(previous.get)
  editor.temporaryBufferIds[scope] = opened.get
  editor.resetBufferSelection()

func `$`*(id: KosmoBufferId): string {.inline.} =
  $int(id)

func `==`*(left, right: KosmoBufferId): bool {.borrow.}

func toKosmoBufferId(id: BufferId): KosmoBufferId {.inline.} =
  KosmoBufferId(int(id))

func toMoeBufferId(id: KosmoBufferId): BufferId {.inline.} =
  BufferId(int(id))

func toKosmoBufferCursor(position: moeTypes.BufferPosition): KosmoBufferCursor =
  KosmoBufferCursor(line: position.line, column: position.column)

func toKosmoSelectionKind(kind: EditorSelectionKind): KosmoSelectionKind =
  case kind
  of EditorSelectionKind.Character: KosmoSelectionKind.Character
  of EditorSelectionKind.Block: KosmoSelectionKind.Block
  of EditorSelectionKind.Line: KosmoSelectionKind.Line

proc tabs*(editor: KosmoEditor): seq[KosmoTab] =
  ## Return the ordered tabs belonging to Moe's active window.
  if editor.isNil or editor.editor.isNil:
    return
  editor.normalizeTemporaryBuffers()
  for buffer in editor.editor.activeWindowBuffers():
    if editor.editor.bufferById(buffer.id).isSome:
      result.add KosmoTab(
        id: buffer.id.toKosmoBufferId,
        title: buffer.title,
        filePath: buffer.filePath,
        modified: buffer.modified,
        readOnly: buffer.readOnly,
        active: buffer.id == editor.editor.activeWindow.tabBufferId,
        temporary: editor.isTemporaryBuffer(buffer.id),
      )

proc gitWatchRoots*(editor: KosmoEditor): seq[string] =
  ## Parent directories of open files, resolving relative paths in editor context.
  if editor.isNil or editor.editor.isNil:
    return
  let base =
    if editor.workingDirectory.len > 0:
      editor.workingDirectory
    else:
      getCurrentDir()
  for tab in editor.tabs():
    if tab.filePath.isSome:
      let root = absolutePath(tab.filePath.get, base).parentDir()
      if root notin result:
        result.add root
  result.sort()

proc bufferContentVersion*(editor: KosmoEditor, id: KosmoBufferId): Option[int] =
  ## Return the buffer's monotonic content generation, or none if it is closed.
  if editor.isNil or editor.editor.isNil:
    return
  let buffer = editor.editor.bufferById(id.toMoeBufferId)
  if buffer.isSome:
    result = some(buffer.get.contentVersion)

proc bufferText*(editor: KosmoEditor, id: KosmoBufferId): Option[string] =
  ## Return the current in-memory text for a buffer, including unsaved edits.
  if editor.isNil or editor.editor.isNil:
    return
  let buffer = editor.editor.bufferById(id.toMoeBufferId)
  if buffer.isSome:
    result = some(buffer.get.getTextString())

proc selectTab*(editor: KosmoEditor, id: KosmoBufferId): bool {.discardable.} =
  ## Activate the tab identified by `id`.
  if editor.isNil or editor.editor.isNil:
    return
  editor.activateTextBuffer(id.toMoeBufferId)

proc closeTab*(
    editor: KosmoEditor, id: KosmoBufferId, discardChanges = false
): KosmoTabCloseResult =
  ## Close a tab, optionally discarding its unsaved changes.
  if editor.isNil or editor.editor.isNil:
    return KosmoTabCloseResult(message: "The editor is closed.")
  let previousBuffer = editor.activeBufferId()
  if discardChanges:
    let buffer = editor.editor.bufferById(id.toMoeBufferId)
    if buffer.isSome:
      if previousBuffer == some(id.toMoeBufferId):
        # Moe keeps edits in an open transaction until Insert exits. Commit it
        # before marking the buffer saved, or closeBuffer still sees it as dirty.
        editor.editor.finalizeInsertSessionForBufferSwitch(buffer.get)
      buffer.get.markSaved()
  let outcome = editor.editor.closeBuffer(id.toMoeBufferId)
  if pkgResults.isErr(outcome):
    logMoeFailure("close buffer", $id, outcome.error)
    return KosmoTabCloseResult(message: outcome.error)
  if editor.activeBufferId() != previousBuffer:
    editor.resetBufferSelection()
  editor.forgetTemporaryBuffer(id.toMoeBufferId)
  editor.matterHighlighting.cancelMatterHighlight(int(id.toMoeBufferId))
  editor.matterRequests.del(id.toMoeBufferId)
  editor.matterLineStateVersions.del(id.toMoeBufferId)
  editor.matterSyntaxFallback.highlightVersions.del(id.toMoeBufferId)
  editor.matterSyntaxFallback.snapshots.del(id.toMoeBufferId)
  KosmoTabCloseResult(closed: true)

proc markBufferSaved*(editor: KosmoEditor, id: KosmoBufferId) =
  ## Clear a buffer's unsaved marker without closing it or writing its file.
  if editor.isNil or editor.editor.isNil:
    return
  let buffer = editor.editor.bufferById(id.toMoeBufferId)
  if buffer.isNone:
    return
  if editor.activeBufferId() == some(id.toMoeBufferId):
    # Moe keeps edits in an open transaction until Insert exits. Commit it
    # before marking the buffer saved, or it still reports modified.
    editor.editor.finalizeInsertSessionForBufferSwitch(buffer.get)
  buffer.get.markSaved()

proc save*(editor: KosmoEditor): KosmoSaveResult =
  ## Save the active buffer to its current path.
  if editor.isNil or editor.editor.isNil:
    return KosmoSaveResult(message: "The editor is closed.")
  let outcome = editor.editor.saveFile(editor.editor.activeBuffer)
  if pkgResults.isErr(outcome):
    logMoeFailure("save file", "", outcome.error)
    return KosmoSaveResult(message: outcome.error)
  let activeId = editor.activeBufferId()
  if activeId.isSome:
    editor.forgetTemporaryBuffer(activeId.get)
  KosmoSaveResult(saved: true)

proc saveAs*(editor: KosmoEditor, path: string): KosmoSaveResult =
  ## Save the active buffer to `path` and make it the buffer's current path.
  if editor.isNil or editor.editor.isNil:
    return KosmoSaveResult(message: "The editor is closed.")
  if path.len == 0:
    return KosmoSaveResult(message: "No save path specified.")
  let savePath =
    if path.isAbsolute:
      path
    elif editor.workingDirectory.len > 0:
      absolutePath(path, editor.workingDirectory)
    else:
      absolutePath(path)
  let outcome = editor.editor.saveFile(editor.editor.activeBuffer, some(savePath))
  if pkgResults.isErr(outcome):
    logMoeFailure("save file", savePath, outcome.error)
    return KosmoSaveResult(message: outcome.error)
  let activeId = editor.activeBufferId()
  if activeId.isSome:
    editor.forgetTemporaryBuffer(activeId.get)
  KosmoSaveResult(saved: true)

proc moveTab*(
    editor: KosmoEditor, id: KosmoBufferId, destination: Natural
): bool {.discardable.} =
  ## Move a tab to a zero-based position in the active window.
  if editor.isNil or editor.editor.isNil:
    return
  result = editor.editor.moveBuffer(id.toMoeBufferId, destination)
  if result:
    editor.forgetTemporaryBuffer(id.toMoeBufferId)

proc status*(editor: KosmoEditor): KosmoStatus =
  ## Return the status values maintained by Moe for an embedding frontend.
  if editor.isNil or editor.editor.isNil:
    return
  let snapshot = editor.editor.frontendStatus()
  KosmoStatus(
    modeLabel: snapshot.modeLabel,
    message: (
      if editor.hostMessageDeadline.isSome and
          getMonoTime() < editor.hostMessageDeadline.get:
        editor.hostMessage
      else:
        snapshot.message
    ),
    gitBranch: snapshot.git.branch,
    gitAdded: snapshot.git.added,
    gitModified: snapshot.git.modified,
    gitDeleted: snapshot.git.deleted,
  )

proc cursor*(editor: KosmoEditor): KosmoCursor =
  ## Return the cursor state computed during Moe's most recent frame.
  if editor.isNil or editor.editor.isNil:
    return
  let position = editor.editor.state.screenCursor
  KosmoCursor(
    row: position.y, column: position.x, visible: editor.editor.state.cursorVisible
  )

proc fitCursorToVisibleRows*(editor: KosmoEditor, visibleRows: int): bool =
  ## Keep a following cursor inside the host's fully visible rows, excluding overscan.
  if editor.isNil or editor.editor.isNil:
    return
  let
    engine = editor.editor
    window = engine.activeWindow()
    viewport = window.viewport
  if viewport.detachedFromCursor or
      window.modeState.kind != moeTypes.ModeStateKind.mskNone:
    return
  let
    previousLine = viewport.topLine
    previousWrapOffset = viewport.topWrapOffset
    tabOffset = if engine.showTabLine: 1 else: 0
    rows = max(visibleRows - viewport.y - tabOffset, 1)
    layout = engine.rowLayoutFor(
      window.buffer,
      viewport.width,
      engine.viewportOffsetFor(window),
      window.wrapCountCache,
    )
  layout.scrollViewportToCursor(
    viewport, window.cursor.line, window.cursor.column, rows
  )
  result =
    viewport.topLine != previousLine or viewport.topWrapOffset != previousWrapOffset

proc gridTextArea*(editor: KosmoEditor): tuple[firstRow, lastRow, firstColumn: int] =
  ## Return the rendered grid rows (half-open) and first text column holding
  ## buffer text, skipping Moe's tab line, status area, and line-number
  ## gutters. Hint mode restricts its grid scan to this area.
  if editor.isNil or editor.editor.isNil:
    return
  let
    engine = editor.editor
    window = engine.activeWindow
  if window.isNil:
    return
  let
    viewport = window.viewport
    tabOffset = if engine.showTabLine: 1 else: 0
  (
    firstRow: viewport.y + tabOffset,
    lastRow:
      viewport.y + max(viewport.height - engine.calculateReservedLines() - tabOffset, 0),
    firstColumn: viewport.x + engine.gutterWidth(window),
  )

proc bufferCursor*(editor: KosmoEditor): KosmoBufferCursor =
  ## Return the logical cursor position in the active text buffer.
  if editor.isNil or editor.editor.isNil:
    return
  let position = editor.editor.activeWindow().cursor
  position.toKosmoBufferCursor

proc currentSelection*(editor: KosmoEditor): Option[KosmoSelection] =
  ## Return a value snapshot of the active selection, or none for a lone caret.
  if editor.isNil or editor.editor.isNil:
    return
  let selection = editor.editor.currentSelection()
  if selection.isSome:
    let value = selection.get
    result = some(
      KosmoSelection(
        bufferId: value.bufferId.toKosmoBufferId,
        kind: value.kind.toKosmoSelectionKind,
        anchor: value.anchor.toKosmoBufferCursor,
        focus: value.focus.toKosmoBufferCursor,
        first: value.first.toKosmoBufferCursor,
        last: value.last.toKosmoBufferCursor,
      )
    )

proc selectedText*(editor: KosmoEditor): string =
  ## Return the text selected by Moe's character, block, or line semantics.
  if not editor.isNil and not editor.editor.isNil:
    result = editor.editor.selectedText()

proc mode*(editor: KosmoEditor): KosmoEditorMode =
  ## Return the active Moe mode reduced to the modes relevant to GUI routing.
  if editor.isNil or editor.editor.isNil:
    return KosmoEditorMode.Other
  if moeTypes.isCommandOverlay(editor.editor.state):
    return KosmoEditorMode.Command
  case editor.editor.currentMode()
  of moeModes.EditorMode.Normal:
    KosmoEditorMode.Normal
  of moeModes.EditorMode.Insert:
    KosmoEditorMode.Insert
  of moeModes.EditorMode.Replace:
    KosmoEditorMode.Replace
  of moeModes.EditorMode.Visual, moeModes.EditorMode.VisualBlock,
      moeModes.EditorMode.VisualLine:
    KosmoEditorMode.Visual
  of moeModes.EditorMode.Command:
    KosmoEditorMode.Command
  else:
    KosmoEditorMode.Other

proc forceInputMode*(editor: KosmoEditor): bool =
  ## Return whether Moe keeps editable buffers in Input mode.
  not editor.isNil and not editor.editor.isNil and
    editor.editor.config.standard.forceInsertMode

proc `forceInputMode=`*(editor: KosmoEditor, enabled: bool) =
  ## Keep editable buffers in Input mode when enabled.
  if editor.isNil or editor.editor.isNil:
    return
  editor.editor.config.standard.forceInsertMode = enabled
  editor.editor.enforceModePolicy()

proc copySelection*(editor: KosmoEditor): string =
  ## Copy the active selection into Moe's yank and unnamed registers.
  if editor.isNil or editor.editor.isNil or editor.currentSelection().isNone:
    return
  result = editor.selectedText()
  let isLine = editor.currentSelection().get.kind == KosmoSelectionKind.Line
  editor.editor.state.registers.storeYanked(none(char), result, isLine)

proc cutSelection*(editor: KosmoEditor): string =
  ## Delete the active selection as one Moe undo transaction.
  if editor.isNil or editor.editor.isNil or editor.currentSelection().isNone:
    return
  result = editor.selectedText()
  let (selection, area) = editor.editor.activeBuffer.operandArea(editor.editor.state)
  discard visualDelete(editor.editor.activeBuffer, editor.editor.state, selection, area)
  editor.editor.syncActiveWindow()
  editor.editor.setActiveWindowScreenCursor(editor.editor.activeWindow)

proc selectAll*(editor: KosmoEditor): bool {.discardable.} =
  ## Select the entire active buffer using Moe's character selection state.
  if editor.isNil or editor.editor.isNil or editor.editor.activeBuffer.len == 0:
    return
  let
    buffer = editor.editor.activeBuffer
    lastLine = buffer.len - 1
    lastColumn = max(buffer.getLine(lastLine).runeLen - 1, 0)
    currentMode = editor.editor.currentMode()
  if currentMode notin {
    moeModes.EditorMode.Visual, moeModes.EditorMode.VisualBlock,
    moeModes.EditorMode.VisualLine,
  }:
    editor.editor.state.previousMode = currentMode
  editor.editor.setMode(moeModes.EditorMode.Visual)
  editor.editor.state.selectVisualRange(
    moeTypes.BufferPosition(line: 0, column: 0),
    moeTypes.BufferPosition(line: lastLine, column: lastColumn),
  )
  editor.editor.syncActiveWindow()
  editor.editor.setActiveWindowScreenCursor(editor.editor.activeWindow)
  true

proc undo*(editor: KosmoEditor): bool {.discardable.} =
  ## Undo through Moe's committed Insert boundary and resume its input session.
  if editor.isNil or editor.editor.isNil:
    return
  let previous = editor.editor.activeBuffer.changeSeq
  discard moeResults.processResult(
    editor.editor,
    moeHandlerResult.HandlerResult(kind: moeHandlerResult.hrUndo),
    editor.editor.activeBuffer,
  )
  editor.editor.syncActiveWindow()
  editor.editor.setActiveWindowScreenCursor(editor.editor.activeWindow)
  editor.editor.activeBuffer.changeSeq != previous

proc redo*(editor: KosmoEditor): bool {.discardable.} =
  ## Redo through Moe's committed Insert boundary and resume its input session.
  if editor.isNil or editor.editor.isNil:
    return
  let previous = editor.editor.activeBuffer.changeSeq
  discard moeResults.processResult(
    editor.editor,
    moeHandlerResult.HandlerResult(kind: moeHandlerResult.hrRedo),
    editor.editor.activeBuffer,
  )
  editor.editor.syncActiveWindow()
  editor.editor.setActiveWindowScreenCursor(editor.editor.activeWindow)
  editor.editor.activeBuffer.changeSeq != previous

proc newEmptyBuffer*(editor: KosmoEditor): Option[KosmoBufferId] =
  ## Create and activate an empty Moe buffer without creating a Moe split.
  if editor.isNil or editor.editor.isNil:
    return
  let outcome = editor.editor.enew()
  if outcome.isErr:
    editor.editor.state.statusMessage = outcome.error
    return
  editor.resetBufferSelection()
  some(editor.editor.activeBuffer.id.toKosmoBufferId)

proc newStdinBuffer*(
    editor: KosmoEditor, name, content, directory: string
): Option[KosmoBufferId] =
  ## Create a separate modified buffer; stdin never reads or writes the named file.
  result = editor.newEmptyBuffer()
  if result.isNone:
    return
  let buffer = editor.editor.activeBuffer
  let loaded = buffer.loadFileWithContent(absolutePath(name, directory), content)
  if loaded.isErr:
    editor.editor.state.statusMessage = loaded.error
    return none(KosmoBufferId)
  buffer.savedChangeId = -1
  buffer.highlightNeedsUpdate = true

proc revealLocation*(
    editor: KosmoEditor, line, column: int, centered = false
): bool {.discardable.} =
  ## Move the active buffer cursor to a zero-based location. The next render
  ## follows the cursor if the location lies outside the current viewport, or
  ## places it in the center when `centered` is true.
  if editor.isNil or editor.editor.isNil:
    return
  let
    window = editor.editor.activeWindow()
    cursor = editor.editor.motionController.cursorManager.clampPosition(
      moeTypes.CursorPosition(x: max(column, 0), y: max(line, 0)), window.buffer
    )
  window.cursor.line = cursor.y
  window.cursor.column = cursor.x
  window.preferredColumn = cursor.x
  if centered:
    let bottomRows = editor.editor.state.bottomAreaHeight(window.viewport.width)
    let visibleHeight = max(window.viewport.height - bottomRows, 1)
    window.viewport.resetViewportTop(max(cursor.y - visibleHeight div 2, 0))
  else:
    window.viewport.detachedFromCursor = false
  editor.editor.syncActiveWindow()
  editor.editor.setActiveWindowScreenCursor(window)
  result = true

proc prepareSearch(
    editor: KosmoEditor,
    query: string,
    regularExpression: bool,
    caseSensitive: Option[bool] = none(bool),
): bool =
  let state = editor.editor.state
  let ignoreCase =
    if caseSensitive.isSome:
      not caseSensitive.get
    else:
      shouldIgnoreCase(
        query, state.input.search.ignorecase, state.input.search.smartcase
      )
  editor.searchState.error = ""
  state.input.search.last.pattern = ""
  state.input.search.hlsearchTempDisabled = true
  if editor.searchState.pattern.isSome and editor.searchState.query == query and
      editor.searchState.regularExpression == regularExpression and
      editor.searchState.ignoreCase == ignoreCase:
    return true
  editor.searchState.pattern = none(TextSearchPattern)
  editor.searchState.location = none(SearchLocation)
  editor.searchState.query = ""
  # Kosmo paints its own results so Reni-only syntax never reaches Moe's matcher.
  try:
    editor.searchState.pattern = some(
      initTextSearchPattern(query, regularExpression, caseSensitive = not ignoreCase)
    )
    editor.searchState.query = query
    editor.searchState.regularExpression = regularExpression
    editor.searchState.ignoreCase = ignoreCase
    result = true
  except TextSearchError as error:
    editor.searchState.error = error.msg
    state.statusMessage = "Search error: " & error.msg

func searchError*(editor: KosmoEditor): string =
  editor.searchState.error

proc searchStart(
    editor: KosmoEditor, cursor: moeTypes.BufferPosition
): moeTypes.BufferPosition =
  ## A normal-mode cursor is clamped before an end-of-line zero-width match.
  result = cursor
  if editor.searchState.location.isSome:
    let location = editor.searchState.location.get
    let buffer = editor.editor.activeBuffer
    if location.bufferId == buffer.id and
        location.contentVersion == buffer.contentVersion and location.cursor == cursor:
      result = location.match

proc revealSearchMatch(editor: KosmoEditor, match: moeTypes.BufferPosition) =
  discard editor.revealLocation(match.line, match.column, centered = true)
  let buffer = editor.editor.activeBuffer
  editor.searchState.location = some(
    SearchLocation(
      bufferId: buffer.id,
      contentVersion: buffer.contentVersion,
      match: match,
      cursor: editor.editor.cursor,
    )
  )

proc searchPosition(
    editor: KosmoEditor,
    start: moeTypes.BufferPosition,
    direction: KosmoSearchDirection,
    inclusive = false,
): Option[moeTypes.BufferPosition] =
  let buffer = editor.editor.activeBuffer
  let pattern = editor.searchState.pattern.get
  let origin = clamp(start.line, 0, buffer.len - 1)
  for step in 0 .. buffer.len:
    let lineIndex =
      if direction == KosmoSearchDirection.Forward:
        (origin + step) mod buffer.len
      else:
        (origin - step + buffer.len) mod buffer.len
    let line = buffer.getLine(lineIndex)
    var previous = none(moeTypes.BufferPosition)
    for match in pattern.findMatches(line):
      let column = line.byteToCharPos(match.first)
      let eligible =
        if step != 0 and step != buffer.len:
          true
        elif direction == KosmoSearchDirection.Forward:
          if step == 0:
            column > start.column or (inclusive and column == start.column)
          else:
            column <= start.column
        else:
          if step == 0:
            column < start.column or (inclusive and column == start.column)
          else:
            column >= start.column
      if eligible:
        let position = some(moeTypes.BufferPosition(line: lineIndex, column: column))
        if direction == KosmoSearchDirection.Forward:
          return position
        previous = position
    if previous.isSome:
      return previous

proc searchFrom*(
    editor: KosmoEditor,
    query: string,
    start: KosmoBufferCursor,
    direction = KosmoSearchDirection.Forward,
    regularExpression = false,
    caseSensitive: Option[bool] = none(bool),
): bool {.discardable.} =
  ## Search with literal text or opt-in Reni expressions, centering the result.
  if editor.isNil or editor.editor.isNil or query.len == 0:
    return
  editor.resetBufferSelection()
  if not editor.revealLocation(start.line, start.column) or
      not editor.prepareSearch(query, regularExpression, caseSensitive):
    return
  try:
    let match =
      editor.searchPosition(editor.searchStart(editor.editor.cursor), direction)
    if match.isNone:
      editor.searchState.location = none(SearchLocation)
      editor.editor.state.statusMessage = "Pattern not found: " & query
      return
    editor.revealSearchMatch(match.get)
    editor.editor.state.statusMessage = "Found: " & query
    result = true
  except TextSearchError as error:
    editor.searchState.error = error.msg
    editor.searchState.pattern = none(TextSearchPattern)
    editor.searchState.location = none(SearchLocation)
    editor.editor.state.statusMessage = "Search error: " & error.msg

proc captureSearchState*(editor: KosmoEditor): KosmoSearchState =
  ## Retain the compiled pattern, highlights, errors, and match continuation.
  if editor.isNil or editor.editor.isNil:
    return
  result = editor.searchState
  result.nativeSearch = editor.editor.state.input.search.last
  result.nativeHighlightsDisabled =
    editor.editor.state.input.search.hlsearchTempDisabled

proc restoreSearchState*(editor: KosmoEditor, state: KosmoSearchState) =
  ## Restore a pane's search without moving its cursor or executing a search.
  if editor.isNil or editor.editor.isNil:
    return
  editor.searchState = state
  editor.editor.state.input.search.last = state.nativeSearch
  editor.editor.state.input.search.hlsearchTempDisabled = state.nativeHighlightsDisabled

proc clearSearch*(editor: KosmoEditor) =
  ## Clear both GUI and native search highlights.
  if not editor.isNil and not editor.editor.isNil:
    editor.searchState.pattern = none(TextSearchPattern)
    editor.searchState.location = none(SearchLocation)
    editor.searchState.query = ""
    editor.searchState.error = ""
    editor.editor.state.input.search.last.pattern = ""
    editor.editor.state.input.search.hlsearchTempDisabled = true

func searchQuery*(editor: KosmoEditor): string =
  if not editor.isNil and not editor.editor.isNil:
    result = editor.searchState.query

proc replaceSearch*(
    editor: KosmoEditor,
    query, replacement: string,
    all = false,
    regularExpression = false,
    caseSensitive: Option[bool] = none(bool),
): int =
  ## Replace original matches as one undo transaction. Validate before editing.
  if editor.isNil or editor.editor.isNil or query.len == 0:
    return
  let buffer = editor.editor.activeBuffer
  let state = editor.editor.state
  let cursor = editor.editor.cursor
  if buffer.readOnly or not editor.prepareSearch(
    query, regularExpression, caseSensitive
  ):
    return
  let matchCursor = editor.searchStart(cursor)
  type Replacement = object
    line: int
    text: string

  var changes: seq[Replacement]
  var resume = matchCursor
  try:
    let pattern = editor.searchState.pattern.get
    let templateText = pattern.initTextSearchReplacement(replacement)
    for lineIndex in 0 ..< buffer.len:
      if all or lineIndex == matchCursor.line:
        let line = buffer.getLine(lineIndex)
        var text = ""
        var last = 0
        var count = 0
        for match in pattern.findMatches(line):
          let column = line.byteToCharPos(match.first)
          if all or column == matchCursor.column:
            let expanded = templateText.expand(match, line)
            if match.first != match.last or expanded.len > 0:
              text.add line[last ..< max(last, match.first)]
              text.add expanded
              last = max(last, match.last)
              inc count
              if not all:
                let parts = expanded.split('\n')
                resume.line = lineIndex + parts.len - 1
                resume.column = (if parts.len == 1: column else: 0) + parts[^1].runeLen
                if match.first == match.last:
                  inc resume.column
                break
        if count > 0:
          text.add line[last ..< line.len]
          changes.add Replacement(line: lineIndex, text: text)
          result += count
  except TextSearchError as error:
    editor.searchState.error = error.msg
    state.statusMessage = "Replacement error: " & error.msg
    return 0
  if changes.len == 0:
    return
  if buffer.inTransaction:
    discard buffer.commitTransaction()
  let started = buffer.beginTransaction("Replace search matches", some(cursor))
  if started.isErr:
    state.statusMessage = started.error
    return 0
  for index in countdown(changes.high, 0):
    let change = changes[index]
    let outcome = buffer.replaceLines(change.line, 1, change.text.split('\n'))
    if outcome.isErr:
      discard buffer.rollbackTransaction()
      state.statusMessage = outcome.error
      return 0
  discard buffer.commitTransaction()
  editor.resetBufferSelection()
  state.statusMessage = "Replaced " & $result & " matches"
  try:
    let next =
      editor.searchPosition(resume, KosmoSearchDirection.Forward, inclusive = true)
    if next.isSome:
      editor.revealSearchMatch(next.get)
    else:
      editor.searchState.location = none(SearchLocation)
      discard editor.revealLocation(cursor.line, cursor.column, centered = true)
  except TextSearchError as error:
    editor.searchState.error = error.msg
    state.statusMessage = state.statusMessage & "; search error: " & error.msg

proc hasSearchMatches*(
    editor: KosmoEditor,
    query: string,
    regularExpression = false,
    caseSensitive: Option[bool] = none(bool),
): bool =
  if editor.isNil or editor.editor.isNil or query.len == 0:
    return
  if not editor.prepareSearch(query, regularExpression, caseSensitive):
    return
  try:
    for line in 0 ..< editor.editor.activeBuffer.len:
      for match in editor.searchState.pattern.get.findMatches(
        editor.editor.activeBuffer.getLine(line)
      ):
        return true
  except TextSearchError as error:
    editor.searchState.error = error.msg
    editor.editor.state.statusMessage = "Search error: " & error.msg

proc tabMatchesPath(editor: KosmoEditor, tab: KosmoTab, path: string): bool =
  if tab.filePath.isSome:
    let openPath = absolutePath(tab.filePath.get, editor.workingDirectory)
    result =
      normalizedPath(openPath) == normalizedPath(path) or
      (fileExists(openPath) and fileExists(path) and sameFile(openPath, path))

proc hasUnsavedFileChanges*(editor: KosmoEditor, path: string): bool =
  ## Include aliases of an open file when checking workspace replacement safety.
  for tab in editor.tabs():
    if tab.modified and editor.tabMatchesPath(tab, path):
      return true

proc reloadUnmodifiedFile*(editor: KosmoEditor, path: string) =
  ## Refresh clean open buffers after a workspace replacement; preserve dirty buffers.
  for tab in editor.tabs():
    if not tab.modified and editor.tabMatchesPath(tab, path):
      let buffer = editor.editor.bufferById(tab.id.toMoeBufferId)
      if buffer.isSome and not editor.editor.isBeingEdited(buffer.get):
        let loaded = buffer.get.reloadFileIfContentChanged()
        if loaded.isErr:
          editor.editor.state.statusMessage = loaded.error
        elif loaded.get:
          editor.editor.finishReload(buffer.get, path, announce = false)
          editor.editor.noteBufferRead(buffer.get, moeHooks.roExternal)

proc commandLine*(editor: KosmoEditor): KosmoCommandLine =
  ## Return command input for a frontend-owned command bar.
  if editor.isNil or editor.editor.isNil or
      not moeTypes.isCommandOverlay(editor.editor.state):
    return
  # The prompt line excludes its `:`; Moe's overlay input adds it back.
  let (text, cursor) = editor.editor.state.overlayInput()
  KosmoCommandLine(visible: true, text: text, cursor: cursor)

proc completionPopupVisible*(editor: KosmoEditor): bool =
  ## Return whether Moe currently has an active insert-completion popup.
  not editor.isNil and not editor.editor.isNil and
    editor.editor.handlerManager.insertHandler.completionManager.isActive()

proc handleKey*(editor: KosmoEditor, key: string): bool {.discardable.}

proc completionAnchor(editor: Editor, menu: CompletionMenu): tuple[row, column: int] =
  let
    cursor = editor.state.screenCursor
    window = editor.activeWindow()
    position = window.cursor
  result = (cursor.y, cursor.x)
  if menu.triggerLine != position.line or menu.triggerCol < 0 or
      menu.triggerCol > position.column or position.line notin 0 ..< window.buffer.len:
    return
  let line = window.buffer.getLine(position.line).toRunes()
  var anchorColumn = min(menu.triggerCol, line.len)
  if anchorColumn > 0 and line[anchorColumn - 1] == Rune('.'.ord):
    dec anchorColumn
  let
    viewport = window.viewport
    layout = editor.rowLayoutFor(
      window.buffer,
      viewport.width,
      editor.viewportOffsetFor(window),
      window.wrapCountCache,
    )
    anchor = layout.cursorCell(position.line, anchorColumn, viewport.leftCell)
    current = layout.cursorCell(
      position.line, position.column, viewport.leftCell, window.cursorOnTabEnd
    )
  result.row = max(0, cursor.y + anchor.wrapSeg - current.wrapSeg)
  result.column = max(0, cursor.x + anchor.cellX - current.cellX)

proc popupMenu*(editor: KosmoEditor): Option[KosmoPopupMenu] =
  ## Return the menu-like popup Moe currently asks its host to present.
  if editor.isNil or editor.editor.isNil:
    return
  let moeEditor = editor.editor
  let commandMenu = moeEditor.state.commandCompletionManager
  if moeTypes.isCommandOverlay(moeEditor.state) and
      moeCommandCompletion.isActive(commandMenu) and commandMenu.menu.entries.len > 0:
    var menu = KosmoPopupMenu(
      kind: KosmoPopupMenuKind.CommandCompletion,
      selectedIndex: commandMenu.menu.selectedIndex,
      firstIndex: commandMenu.menu.scrollOffset,
      maxVisibleItems: commandMenu.menu.maxVisible,
      anchorColumn: moeEditor.state.overlayInput().cursorChar,
    )
    for entry in commandMenu.menu.entries:
      menu.items.add KosmoPopupMenuItem(title: entry.command, detail: entry.description)
    return some(menu)

  let completionMenu = moeEditor.handlerManager.insertHandler.completionManager
  if completionMenu.isActive() and completionMenu.menu.entries.len > 0:
    let anchor = moeEditor.completionAnchor(completionMenu.menu)
    var menu = KosmoPopupMenu(
      kind: KosmoPopupMenuKind.Completion,
      selectedIndex:
        if completionMenu.menu.hasSelection: completionMenu.menu.selectedIndex else: -1,
      firstIndex: completionMenu.menu.scrollOffset,
      maxVisibleItems: completionMenu.menu.maxVisible,
      anchorRow: anchor.row,
      anchorColumn: anchor.column,
    )
    for entry in completionMenu.menu.entries:
      menu.items.add KosmoPopupMenuItem(
        title: entry.displayText,
        detail: if entry.detail.isSome: entry.detail.get else: "",
      )
    return some(menu)

proc selectPopupMenuItem*(editor: KosmoEditor, index: int): bool =
  ## Highlight a host-presented popup item without accepting it.
  let popup = editor.popupMenu()
  if popup.isNone or index < 0 or index >= popup.get.items.len:
    return
  case popup.get.kind
  of KosmoPopupMenuKind.Completion:
    let manager = editor.editor.handlerManager.insertHandler.completionManager
    manager.menu.selectedIndex = index
    manager.menu.hasSelection = true
    manager.updateDocPanel()
  of KosmoPopupMenuKind.CommandCompletion:
    editor.editor.state.commandCompletionManager.menu.selectedIndex = index
  true

proc activatePopupMenuItem*(editor: KosmoEditor, index: int): bool =
  ## Accept a host-presented popup item using Moe's normal command semantics.
  let popup = editor.popupMenu()
  if popup.isNone or index < 0 or index >= popup.get.items.len:
    return
  case popup.get.kind
  of KosmoPopupMenuKind.Completion:
    let manager = editor.editor.handlerManager.insertHandler.completionManager
    manager.menu.selectedIndex = index
    manager.menu.hasSelection = true
    manager.updateDocPanel()
    discard editor.handleKey("Enter")
  of KosmoPopupMenuKind.CommandCompletion:
    let manager = editor.editor.state.commandCompletionManager
    manager.menu.selectedIndex =
      if index == 0:
        -1
      else:
        index - 1
    discard editor.handleKey("Tab")
    moeCommandCompletion.cancelCompletion(manager)
  true

proc scrollPopupMenu*(editor: KosmoEditor, delta: int) =
  let popup = editor.popupMenu()
  if popup.isNone or delta == 0:
    return
  case popup.get.kind
  of KosmoPopupMenuKind.Completion:
    let manager = editor.editor.handlerManager.insertHandler.completionManager
    manager.menu.scrollOffset = clamp(
      manager.menu.scrollOffset + delta,
      0,
      max(manager.menu.entries.len - manager.menu.maxVisible, 0),
    )
  of KosmoPopupMenuKind.CommandCompletion:
    let manager = editor.editor.state.commandCompletionManager
    manager.menu.scrollOffset = clamp(
      manager.menu.scrollOffset + delta,
      0,
      max(manager.menu.entries.len - manager.menu.maxVisible, 0),
    )

proc dismissPopupMenu*(editor: KosmoEditor) =
  if editor.isNil or editor.editor.isNil:
    return
  let commandMenu = editor.editor.state.commandCompletionManager
  if moeCommandCompletion.isActive(commandMenu):
    moeCommandCompletion.cancelCompletion(commandMenu)
  editor.editor.handlerManager.insertHandler.completionManager.cancelCompletion()

proc helpMarkdown(lines: openArray[moeHelpViewer.HelpLine]): string =
  ## Moe's help is a list of viewer rows; headings already carry `#` markers.
  ## Key entries become list items so their padded columns read as Markdown.
  for line in lines:
    case line.kind
    of moeHelpViewer.hlkEntry:
      let
        keys = line.text[line.keyFirst ..< line.keyEnd]
        rest = line.text[line.keyEnd .. ^1].strip(trailing = false)
        description =
          if rest.startsWith("- "):
            rest[2 .. ^1]
          else:
            rest
      result.add "- `" & keys & "` — " & description & "\n"
    else:
      result.add line.text & "\n"

proc helpText*(editor: KosmoEditor): string =
  ## Return Moe's help as Markdown for a host-owned Help view.
  helpMarkdown(moeHelpViewer.HelpLines)

proc takeHostCommandRequest*(editor: KosmoEditor): Option[KosmoHostCommand] =
  ## Consume a request whose presentation is owned by Kosmo.
  if editor.isNil or editor.editor.isNil:
    return
  while editor.editor.takeHostCommandRequest().isSome:
    discard
  while editor.editor.takeHostResultRequest().isSome:
    discard
  if editor.hostCommands.len > 0:
    result = some(editor.hostCommands[0])
    editor.hostCommands.delete(0)
    if result.get.kind in
        {KosmoHostCommandKind.SplitBelow, KosmoHostCommandKind.SplitRight} and
        editor.editor.currentMode() == moeModes.EditorMode.Filer:
      discard editor.editor.leaveViewerModeForJump(moeModes.EditorMode.Filer)

proc hasWindowKeyMapping*(editor: KosmoEditor, continuation = ""): bool =
  ## Whether a runtime mapping owns Ctrl-W alone or the supplied continuation.
  if editor.isNil or editor.editor.isNil:
    return
  let registry = editor.editor.keyBindingRegistry
  if not registry.runtimeMappings.hasKey(moeModes.EditorMode.Normal):
    return
  let prefix = moeKeys.parseKeyCombo("C-w").get
  let key = moeKeys.parseKeyCombo(continuation)
  for mapping in registry.runtimeMappings[moeModes.EditorMode.Normal]:
    if mapping.triggerKeys.len > 0 and mapping.triggerKeys[0] == prefix:
      if continuation.len == 0 and mapping.triggerKeys.len == 1:
        return true
      if key.isSome and mapping.triggerKeys.len > 1 and mapping.triggerKeys[1] == key.get:
        return true

proc configViewerOpen*(editor: KosmoEditor): bool =
  ## Return whether Moe has an interactive configuration viewer.
  if editor.isNil or editor.editor.isNil:
    return
  if not editor.configViewerState.isNil:
    return true
  for window in editor.editor.windowManager.windows:
    if window.mode == moeModes.EditorMode.Config:
      return true

proc configViewerFocused*(editor: KosmoEditor): bool =
  ## Return whether Moe is currently routing input to the configuration viewer.
  not editor.isNil and not editor.editor.isNil and
    editor.editor.currentMode() == moeModes.EditorMode.Config

proc focusConfigViewer*(editor: KosmoEditor): bool =
  ## Resume the configuration tab without creating an internal Moe split.
  if editor.isNil or editor.editor.isNil:
    return
  if editor.configViewerFocused():
    return true
  if editor.configViewerState.isNil:
    return editor.editor.focusExistingViewerWindow(moeModes.EditorMode.Config)
  let buffer = newTextBuffer("")
  buffer.readOnly = true
  let outcome = editor.editor.enterViewerMode(
    moeModes.EditorMode.Config,
    ModeState(kind: mskConfig, config: editor.configViewerState),
    buffer,
    vpInPlace,
  )
  if outcome.isErr:
    editor.editor.state.statusMessage = outcome.error
    return
  true

proc openConfigViewer*(editor: KosmoEditor): bool =
  ## Create or resume Moe's interactive state for a host-owned Config tab.
  if editor.isNil or editor.editor.isNil:
    return
  if editor.configViewerState.isNil:
    editor.configViewerState = moeConfigMode.newConfigModeState(editor.editor.config)
  editor.focusConfigViewer()

proc focusTextWindow*(editor: KosmoEditor): bool =
  ## Focus a text window while leaving an open configuration viewer intact.
  if editor.isNil or editor.editor.isNil:
    return
  if not editor.configViewerState.isNil and editor.configViewerFocused():
    discard moeConfigOps.processConfigResult(
      editor.editor, moeHandlerResult.HandlerResult(kind: moeHandlerResult.hrConfigQuit)
    )
    return true
  let moeEditor = editor.editor
  for index, window in moeEditor.windowManager.windows:
    if window.mode != moeModes.EditorMode.Config:
      moeEditor.windowManager.activateWindow(index)
      moeEditor.syncActiveWindow()
      return true

proc closeConfigViewer*(editor: KosmoEditor) =
  ## Close Moe's configuration viewer, applying any pending changes.
  if editor.focusConfigViewer():
    discard moeConfigOps.processConfigResult(
      editor.editor, moeHandlerResult.HandlerResult(kind: moeHandlerResult.hrConfigQuit)
    )
  editor.configViewerState = nil

proc moeWindowCount*(editor: KosmoEditor): int =
  ## Return the number of engine windows, including internal viewer splits.
  if not editor.isNil and not editor.editor.isNil:
    result = editor.editor.windowManager.windows.len

proc dismissCompletionPopup*(editor: KosmoEditor) =
  ## Dismiss Moe's active insert-completion popup, if any.
  if not editor.isNil and not editor.editor.isNil:
    editor.editor.handlerManager.insertHandler.completionManager.cancelCompletion()

proc captureViewState*(editor: KosmoEditor): KosmoEditorViewState =
  ## Capture the active buffer's cursor, selection, and viewport for a pane.
  if editor.isNil or editor.editor.isNil:
    return
  let window = editor.editor.activeWindow()
  result = KosmoEditorViewState(
    bufferId: some(window.buffer.id.toKosmoBufferId),
    cursorLine: window.cursor.line,
    cursorColumn: window.cursor.column,
    preferredColumn: window.preferredColumn,
    viewportTopLine: window.viewport.topLine,
    viewportTopWrapOffset: window.viewport.topWrapOffset,
    viewportLeftColumn: window.viewport.leftCell,
    viewportDetachedFromCursor: window.viewport.detachedFromCursor,
    scrollAnimation: editor.editor.state.windowDisplay.scrollAnimation,
    visualSelection:
      if window.mode in {
        moeModes.EditorMode.Visual, moeModes.EditorMode.VisualBlock,
        moeModes.EditorMode.VisualLine,
      }:
        window.visualSelection
      else:
        default(moeTypes.VisualSelection),
    pointerSelection: editor.editor.state.pointerSelection,
    selectionMode: window.mode,
    previousMode: window.previousMode,
  )

func bufferId*(state: KosmoEditorViewState): Option[KosmoBufferId] =
  ## Return the buffer projected by a captured frontend view state.
  state.bufferId

func filePosition*(
    state: KosmoEditorViewState
): tuple[line, column, topLine: int, detached: bool] =
  ## Keep a manually scrolled view independent of the cursor across sessions.
  (
    state.cursorLine, state.cursorColumn, state.viewportTopLine,
    state.viewportDetachedFromCursor,
  )

func initKosmoEditorViewState*(
    id: KosmoBufferId, line, column, topLine: int, detached: bool
): KosmoEditorViewState =
  ## Bind a saved file position to the buffer opened for it in this session.
  KosmoEditorViewState(
    bufferId: some(id),
    cursorLine: line,
    cursorColumn: column,
    preferredColumn: column,
    viewportTopLine: topLine,
    viewportDetachedFromCursor: detached,
  )

proc clampSelectionPosition(
    buffer: TextBuffer, position: moeTypes.BufferPosition, blockSelection: bool
): moeTypes.BufferPosition =
  result.line = position.line.clamp(0, max(buffer.len - 1, 0))
  result.column = max(position.column, 0)
  if not blockSelection:
    let lineLength =
      if buffer.len > 0:
        buffer.getLine(result.line).runeLen
      else:
        0
    result.column = min(result.column, lineLength)

proc applyViewState(editor: KosmoEditor, state: KosmoEditorViewState) =
  let window = editor.editor.activeWindow()
  editor.editor.state.pointerSelection = state.pointerSelection
  if state.visualSelection.active:
    editor.editor.setMode(state.selectionMode)
    window.previousMode = state.previousMode
    let blockSelection = state.visualSelection.kind == moeTypes.vskBlock
    editor.editor.state.selectVisualRange(
      window.buffer.clampSelectionPosition(state.visualSelection.start, blockSelection),
      window.buffer.clampSelectionPosition(
        state.visualSelection.current, blockSelection
      ),
    )
  elif window.mode in {
    moeModes.EditorMode.Visual, moeModes.EditorMode.VisualBlock,
    moeModes.EditorMode.VisualLine,
  }:
    editor.editor.setMode(moeModes.EditorMode.Normal)
    editor.editor.enforceModePolicy()
  if state.pointerSelection.active:
    let blockSelection = state.pointerSelection.granularity == moeTypes.psgBlock
    editor.editor.state.pointerSelection.anchorFirst = window.buffer.clampSelectionPosition(
      state.pointerSelection.anchorFirst, blockSelection
    )
    editor.editor.state.pointerSelection.anchorLast = window.buffer.clampSelectionPosition(
      state.pointerSelection.anchorLast, blockSelection
    )
  # The visual range already restored the cursor, including end-of-line and
  # virtual block columns that a normal-mode cursor clamp would discard.
  if not state.visualSelection.active:
    let cursor = editor.editor.motionController.cursorManager.clampPosition(
      moeTypes.CursorPosition(x: state.cursorColumn, y: state.cursorLine), window.buffer
    )
    window.cursor.line = cursor.y
    window.cursor.column = cursor.x
  window.preferredColumn = state.preferredColumn
  window.viewport.topLine =
    state.viewportTopLine.clamp(0, max(window.buffer.len - 1, 0))
  window.viewport.topWrapOffset = max(state.viewportTopWrapOffset, 0)
  window.viewport.leftCell = max(state.viewportLeftColumn, 0)
  window.viewport.detachedFromCursor = state.viewportDetachedFromCursor
  editor.editor.state.windowDisplay.scrollAnimation = state.scrollAnimation
  editor.editor.syncActiveWindow()
  editor.editor.setActiveWindowScreenCursor(window)

proc restoreViewState*(
    editor: KosmoEditor, state: KosmoEditorViewState
): bool {.discardable.} =
  ## Activate and restore a buffer projection previously captured by a frontend pane.
  if editor.isNil or editor.editor.isNil or state.bufferId.isNone:
    return
  if not editor.selectTab(state.bufferId.get):
    return
  editor.applyViewState(state)
  true

proc restoreViewState*(
    editor: KosmoEditor, state: KosmoEditorViewState, buffer: RenderBuffer
): bool {.discardable.} =
  ## Restore a pane's projection and grid dimensions before input or rendering.
  if not editor.restoreViewState(state):
    return
  let wasResized = editor.editor.updateViewportSize(buffer.buffer)
  if wasResized:
    editor.editor.advanceLayoutForFrame(buffer.buffer, true)
    editor.applyViewState(state)
  true

proc newRenderBuffer*(width, height: Natural): RenderBuffer =
  ## Create a cell grid that a Kosmo editor can render into.
  RenderBuffer(buffer: newBuffer(width, height))

func width*(buffer: RenderBuffer): int {.inline.} =
  buffer.buffer.area.width

func height*(buffer: RenderBuffer): int {.inline.} =
  buffer.buffer.area.height

proc resize*(buffer: var RenderBuffer, width, height: Natural) =
  ## Resize the cell grid, preserving cells until the next render.
  buffer.buffer.resize(rect(0, 0, width, height))

func cell*(buffer: RenderBuffer, column, row: int): RenderCell {.inline.} =
  ## Return a rendered Celina cell, including its symbol, style, and hyperlink.
  buffer.buffer.getCell(column, row)

proc matterBufferCandidate(editor: KosmoEditor, buffer: TextBuffer): bool =
  if not buffer.allowsTextTransforms:
    return false
  let extension =
    if buffer.filePath.isSome:
      buffer.filePath.get.splitFile.ext.toLowerAscii()
    else:
      ""
  extension in [".hcl", ".tf", ".tfvars"] or
    editor.matterFileTypes.matchesMatterFileType(
      if buffer.filePath.isSome: buffer.filePath.get else: ""
    ) or
    buffer.language notin {
      moeHighlight.SourceLanguage.langNone, moeHighlight.SourceLanguage.langDiff,
      moeHighlight.SourceLanguage.langLog,
    }

proc matterFallbackDefaultSegment(
    row, firstColumn, lastColumn: int
): moeHighlight.ColorSegment =
  moeHighlight.ColorSegment(
    firstRow: row,
    firstColumn: firstColumn,
    lastRow: row,
    lastColumn: lastColumn,
    color: moeHighlight.EditorColorPairIndex.default,
    style: moeHighlight.defaultStyle,
  )

proc matterFallbackDefaultSegment(
    buffer: TextBuffer, row: int
): moeHighlight.ColorSegment =
  matterFallbackDefaultSegment(row, 0, max(buffer.getLine(row).runeLen - 1, 0))

proc addMatterFallbackPiece(
    target: var seq[moeHighlight.ColorSegment],
    segment: moeHighlight.ColorSegment,
    firstColumn, lastColumn, columnOffset: int,
) =
  let
    first = max(segment.firstColumn, firstColumn)
    last = min(segment.lastColumn, lastColumn)
  if first > last:
    return
  var piece = segment
  piece.firstColumn = first + columnOffset
  piece.lastColumn = last + columnOffset
  target.add move piece

proc replaceMatterFallbackRows(
    buffer: TextBuffer,
    segments: sink seq[moeHighlight.ColorSegment],
    firstRow, lastRow: int,
): seq[moeHighlight.ColorSegment] =
  ## Replace changed rows with plain spans while retaining unaffected Matter spans.
  let
    first = max(firstRow, 0)
    last = min(lastRow, buffer.len - 1)
  if first > last:
    return move segments
  result = newSeqOfCap[moeHighlight.ColorSegment](segments.len + last - first + 1)
  var nextDefaultRow = first
  for segment in segments:
    while nextDefaultRow <= last and nextDefaultRow <= segment.firstRow:
      result.add buffer.matterFallbackDefaultSegment(nextDefaultRow)
      inc nextDefaultRow
    if segment.firstRow < first or segment.firstRow > last:
      result.add segment
  while nextDefaultRow <= last:
    result.add buffer.matterFallbackDefaultSegment(nextDefaultRow)
    inc nextDefaultRow

proc remapMatterFallbackSingleLine(
    buffer: TextBuffer,
    segments: sink seq[moeHighlight.ColorSegment],
    event: MatterRemapEvent,
): seq[moeHighlight.ColorSegment] =
  ## Preserve Matter colours on the unchanged side of a same-line edit.
  ##
  ## Matter emits a complete, single-row projection, so its segments can be
  ## split at the edit point and shifted without asking the worker to run on
  ## the UI thread. New text is deliberately plain until the replacement
  ## snapshot arrives.
  if event.colDelta == 0:
    return buffer.replaceMatterFallbackRows(move segments, event.row, event.row)
  let
    oldLineLength = event.lineCharLenAfter - event.colDelta
    editColumn = event.editCol.clamp(0, max(oldLineLength, 0))
  if oldLineLength <= 0 or event.lineCharLenAfter <= 0:
    return buffer.replaceMatterFallbackRows(move segments, event.row, event.row)

  result = newSeqOfCap[moeHighlight.ColorSegment](segments.len + 2)
  var inserted = false
  for segment in segments:
    if segment.firstRow < event.row:
      result.add segment
      continue
    if segment.firstRow > event.row:
      if event.colDelta > 0 and not inserted:
        result.add matterFallbackDefaultSegment(
          event.row, editColumn, editColumn + event.colDelta - 1
        )
        inserted = true
      result.add segment
      continue

    if event.colDelta > 0:
      result.addMatterFallbackPiece(segment, 0, editColumn - 1, 0)
      if not inserted and segment.lastColumn >= editColumn:
        result.add matterFallbackDefaultSegment(
          event.row, editColumn, editColumn + event.colDelta - 1
        )
        inserted = true
      result.addMatterFallbackPiece(
        segment, editColumn, oldLineLength - 1, event.colDelta
      )
    else:
      result.addMatterFallbackPiece(segment, 0, editColumn - 1, 0)
      result.addMatterFallbackPiece(
        segment, editColumn - event.colDelta, oldLineLength - 1, event.colDelta
      )

  if event.colDelta > 0 and not inserted:
    result.add matterFallbackDefaultSegment(
      event.row, editColumn, editColumn + event.colDelta - 1
    )

proc remapMatterMarkdownFallback(buffer: TextBuffer, event: MatterRemapEvent) =
  ## Retain fenced backgrounds alongside the remapped token colours. These
  ## states are a presentation fallback until the new Matter batches arrive.
  let cache = buffer.incrementalHighlight
  if buffer.language != moeHighlight.SourceLanguage.langMarkdown or cache.isNil:
    return
  case event.kind
  of rrekClear:
    buffer.incrementalHighlight = nil
  of rrekSingleLine:
    cache.parsedUpTo = min(cache.parsedUpTo, event.row - 1)
  of rrekMultiLine:
    let
      delta = event.lastAffectedRowAfter - event.lastAffectedRowBefore
      row = event.firstAffectedRow + ord(event.preservesFirstRow)
      oldLength = cache.lineStates.len
    cache.parsedUpTo = min(cache.parsedUpTo, event.firstAffectedRow - 1)
    if row < 0 or row > oldLength:
      return
    if delta > 0:
      var insertedState = buffer.newBufferTokenizerState()
      if row > 0:
        insertedState.lang.markdown.inCodeBlock =
          cache.lineStates[row - 1].lang.markdown.inCodeBlock
      cache.lineStates.setLen(oldLength + delta)
      for index in countdown(oldLength - 1, row):
        cache.lineStates[index + delta] = cache.lineStates[index]
      for index in row ..< row + delta:
        cache.lineStates[index] = insertedState
    elif delta < 0:
      let removed = min(-delta, oldLength - row)
      for index in row ..< oldLength - removed:
        cache.lineStates[index] = cache.lineStates[index + removed]
      cache.lineStates.setLen(oldLength - removed)

proc remapMatterSyntaxFallback(
    state: MatterSyntaxFallbackState, buffer: TextBuffer, event: MatterRemapEvent
) =
  ## Keep the previous Matter projection aligned with edits until its replacement arrives.
  if state.isNil or not state.highlightVersions.hasKey(buffer.id) or
      buffer.highlight.isNil:
    return
  buffer.remapMatterMarkdownFallback(event)
  case event.kind
  of rrekClear:
    state.highlightVersions.del(buffer.id)
  of rrekSingleLine:
    var segments = move buffer.highlight.colorSegments
    buffer.highlight.colorSegments =
      buffer.remapMatterFallbackSingleLine(move segments, event)
  of rrekMultiLine:
    let
      delta = event.lastAffectedRowAfter - event.lastAffectedRowBefore
      firstRow = event.firstAffectedRow
      lastRowBefore = event.lastAffectedRowBefore
      lastRowAfter = event.lastAffectedRowAfter
      segments = move buffer.highlight.colorSegments
    var
      shifted = newSeqOfCap[moeHighlight.ColorSegment](segments.len)
      replacementFirst = 0
      replacementLast = -1
    for segment in segments:
      var
        remapped = segment
        keep = false
      if delta > 0:
        if event.preservesFirstRow:
          keep = remapped.firstRow < firstRow or remapped.firstRow > lastRowBefore
          if keep and remapped.firstRow > lastRowBefore:
            remapped.firstRow += delta
            remapped.lastRow += delta
          replacementFirst = firstRow
          replacementLast = lastRowAfter
        else:
          keep = true
          if remapped.firstRow >= firstRow:
            remapped.firstRow += delta
            remapped.lastRow += delta
          replacementFirst = firstRow
          replacementLast = firstRow + delta - 1
      elif delta < 0:
        keep = remapped.firstRow < firstRow or remapped.firstRow > lastRowBefore
        if keep and remapped.firstRow > lastRowBefore:
          remapped.firstRow += delta
          remapped.lastRow += delta
        if event.preservesFirstRow:
          replacementFirst = firstRow
          replacementLast = lastRowAfter
      else:
        keep = remapped.firstRow < firstRow or remapped.firstRow > lastRowBefore
        replacementFirst = firstRow
        replacementLast = lastRowAfter
      if keep:
        shifted.add move remapped
    buffer.highlight.colorSegments =
      buffer.replaceMatterFallbackRows(move shifted, replacementFirst, replacementLast)

proc refreshMatterFallbackSnapshot(
    state: MatterSyntaxFallbackState, buffer: TextBuffer, text: string
) =
  ## Align retained colors with edits since the last requested snapshot.
  if state.isNil:
    return
  if state.snapshots.hasKey(buffer.id):
    let previous = state.snapshots[buffer.id]
    if previous.version != buffer.contentVersion and previous.text != text and
        state.highlightVersions.hasKey(buffer.id):
      let
        oldLines = previous.text.split('\n')
        newLines = text.split('\n')
      var first = 0
      while first < oldLines.len and first < newLines.len and
          oldLines[first] == newLines[first]:
        inc first
      var suffix = 0
      while suffix < oldLines.len - first and suffix < newLines.len - first and
          oldLines[oldLines.high - suffix] == newLines[newLines.high - suffix]:
        inc suffix
      let
        oldCount = oldLines.len - first - suffix
        newCount = newLines.len - first - suffix
      if oldCount == 1 and newCount == 1:
        let
          oldRunes = oldLines[first].toRunes()
          newRunes = newLines[first].toRunes()
        var column = 0
        while column < oldRunes.len and column < newRunes.len and
            oldRunes[column] == newRunes[column]:
          inc column
        var trailing = 0
        while trailing < oldRunes.len - column and trailing < newRunes.len - column and
            oldRunes[oldRunes.high - trailing] == newRunes[newRunes.high - trailing]:
          inc trailing
        # A replacement or several edits cannot be represented as a single
        # insertion/deletion; clear the row until its new colors arrive.
        let replaced =
          oldRunes.len - column - trailing > 0 and newRunes.len - column - trailing > 0
        state.remapMatterSyntaxFallback(
          buffer,
          MatterRemapEvent(
            kind: rrekSingleLine,
            row: first,
            editCol: column,
            colDelta:
              if replaced:
                0
              else:
                newRunes.len - oldRunes.len,
            lineCharLenAfter: newRunes.len,
          ),
        )
      else:
        state.remapMatterSyntaxFallback(
          buffer,
          MatterRemapEvent(
            kind: rrekMultiLine,
            firstAffectedRow: first,
            lastAffectedRowBefore: first + oldCount - 1,
            lastAffectedRowAfter: first + newCount - 1,
            preservesFirstRow: oldCount > 0 and newCount > 0,
          ),
        )
  state.snapshots[buffer.id] = (version: buffer.contentVersion, text: text)

proc replaceMatterBatch(
    segments: var seq[moeHighlight.ColorSegment],
    firstRow, endRow: int,
    replacement: sink seq[moeHighlight.ColorSegment],
) =
  # Matter projections contain ordered, single-row segments. Reuse the flat
  # Moe array: an initial pass appends rather than copying its growing prefix.
  let
    first = moeHighlight.segmentCutIndex(segments, firstRow)
    last = moeHighlight.segmentCutIndex(segments, endRow)
    oldLength = segments.len
    delta = replacement.len - (last - first)
  if delta > 0:
    segments.setLen(oldLength + delta)
    for index in countdown(oldLength - 1, last):
      segments[index + delta] = move segments[index]
  elif delta < 0:
    for index in last ..< oldLength:
      segments[index + delta] = move segments[index]
    segments.setLen(oldLength + delta)
  for index in 0 ..< replacement.len:
    segments[first + index] = move replacement[index]

proc applyMatterHighlightResult(
    editor: KosmoEditor, completed: var MatterHighlightResult
): bool =
  let buffer = editor.editor.bufferById(BufferId(completed.bufferId))
  if buffer.isNone:
    return
  let current = buffer.get
  if not editor.matterRequests.hasKey(current.id):
    return
  let request = editor.matterRequests[current.id]
  if request.requestId != completed.requestId or
      request.contentVersion != completed.contentVersion or
      current.contentVersion != completed.contentVersion:
    return
  if completed.errorMessage.len > 0:
    # Keep any valid prefix (or remapped previous projection). Dropping its
    # ownership flag would let the built-in parser resume synthetic line states.
    # An initial failure still leaves Moe's own fallback untouched.
    return

  if current.highlight.isNil:
    current.highlight = moeHighlight.Highlight(colorSegments: @[])
  let retainingProjection =
    editor.matterSyntaxFallback.highlightVersions.hasKey(current.id)
  if not retainingProjection:
    # Built-in segments may cross row boundaries. Start an external projection
    # with a plain suffix; subsequent versions retain their remapped colours.
    current.highlight.colorSegments.setLen(0)
  if current.allowsTextTransforms:
    # Decorate only the incoming rows: Moe's underline helper rebuilds its
    # argument, which would otherwise copy the completed prefix every batch.
    var ranges: seq[tuple[row, firstCol, lastCol: int]]
    for row in completed.firstRow ..< completed.endRow:
      for uri in findAllUris(current.getLine(row), current.maxHighlightLineLength):
        ranges.add((row: row, firstCol: uri.start, lastCol: uri.finish))
    completed.segments.addUnderlineRanges(ranges)
  current.highlight.colorSegments.replaceMatterBatch(
    completed.firstRow, completed.endRow, move completed.segments
  )
  editor.matterSyntaxFallback.highlightVersions[current.id] = completed.contentVersion
  if current.language == moeHighlight.SourceLanguage.langMarkdown:
    if not retainingProjection or current.incrementalHighlight.isNil:
      current.incrementalHighlight = moeHighlight.IncrementalHighlight(
        backend: hbBuiltin,
        initialState: current.newBufferTokenizerState(),
        parsedUpTo: -1,
      )
    let cache = current.incrementalHighlight
    # An edited snapshot replaces its prefix in batches. Keep the remapped
    # suffix visible instead of dropping all later fenced backgrounds.
    cache.lineStates.setLen(
      if completed.finished:
        completed.endRow
      else:
        max(cache.lineStates.len, completed.endRow)
    )
    for index, inCodeBlock in completed.markdownCodeBlockStates:
      let row = completed.firstRow + index
      var state = cache.lineStates[row]
      state.backend = hbBuiltin
      state.lang.markdown.inCodeBlock = inCodeBlock
      cache.lineStates[row] = state
    cache.parsedUpTo = completed.endRow - 1
    editor.matterLineStateVersions[current.id] = current.contentVersion
  else:
    current.incrementalHighlight = nil
    editor.matterLineStateVersions.del(current.id)
  current.highlightNeedsUpdate = false
  current.uriScanParsedUpTo = completed.endRow - 1
  true

proc applyPendingMatterHighlighting(editor: KosmoEditor): bool =
  if editor.isNil or editor.editor.isNil or editor.matterHighlighting.isNil:
    return
  var completed = editor.matterHighlighting.takeMatterHighlightResults()
  for index in 0 ..< completed.len:
    if editor.applyMatterHighlightResult(completed[index]):
      result = true

proc pollMatterHighlighting(editor: KosmoEditor): bool =
  if editor.isNil or editor.editor.isNil or editor.matterHighlighting.isNil:
    return
  discard getCurrentSigilThread().pollAll(NonBlocking)
  editor.applyPendingMatterHighlighting()

proc matterHighlightingReady*(editor: KosmoEditor): bool =
  ## Return whether every open buffer eligible for asynchronous Matter
  ## highlighting has received its current snapshot result.
  if editor.isNil or editor.editor.isNil:
    return true
  discard editor.pollMatterHighlighting()
  for buffer in editor.editor.buffers:
    if not editor.matterBufferCandidate(buffer):
      continue
    if editor.matterHighlighting.isNil:
      return false
    if not editor.matterRequests.hasKey(buffer.id):
      return false
    let request = editor.matterRequests[buffer.id]
    if request.contentVersion != buffer.contentVersion:
      return false
    if not editor.matterHighlighting.matterHighlightingReady(
      int(buffer.id), request.requestId
    ):
      return false
  true

proc matterHighlightingController*(editor: KosmoEditor): MatterHighlighting =
  ## Return the shared asynchronous highlighter, creating it before a frontend
  ## subscribes so completion can invalidate the retained cell grid.
  if not editor.isNil and not editor.editor.isNil and editor.matterHighlighting.isNil:
    let fallbackState = editor.matterSyntaxFallback
    editor.matterHighlighting = newMatterHighlighting(
      editor.matterSources,
      editor.matterFileTypes,
      sourceProvider = proc(bufferId, contentVersion: int): Option[string] =
        let id = BufferId(bufferId)
        if not fallbackState.isNil and fallbackState.snapshots.hasKey(id) and
            fallbackState.snapshots[id].version == contentVersion:
          some(fallbackState.snapshots[id].text)
        else:
          none(string),
    )
  if not editor.isNil and not editor.editor.isNil:
    result = editor.matterHighlighting

proc renderSearchHighlights(editor: KosmoEditor, target: var RenderBuffer) =
  ## Project Reni results using Moe's own wrap and display-column geometry.
  if editor.searchState.pattern.isNone or
      editor.editor.activeWindow.visualSelection.active or
      not editor.editor.state.input.search.hlsearchTempDisabled:
    return
  let e = editor.editor
  let window = e.activeWindow
  let viewport = window.viewport
  let tabOffset = if e.showTabLine: 1 else: 0
  let height = max(viewport.height - e.calculateReservedLines() - tabOffset, 0)
  let width = max(e.textAreaWidth(window), 0)
  let left = viewport.x + e.gutterWidth(window)
  let layout = initRowLayout(
    window.buffer, window.wrapCountCache, e.lineWrap, e.wrapWidth(window), e.tabStop
  )
  try:
    for visible in layout.visibleLines(viewport.topLine, viewport.topWrapOffset, height):
      if visible.fold.isNone:
        let line = window.buffer.getLine(visible.line)
        var ranges: seq[tuple[first, last: int]]
        for match in editor.searchState.pattern.get.findMatches(line):
          ranges.add (line.byteToCharPos(match.first), line.byteToCharPos(match.last))
        if ranges.len > 0:
          for row in 0 ..< min(visible.rows, height - visible.startRow):
            let y = viewport.y + tabOffset + visible.startRow + row
            let startColumn =
              if e.lineWrap:
                layout.segmentStartColumn(visible.line, visible.skipSegments + row)
              else:
                layout.cellToColumn(visible.line, 0, 0, viewport.leftCell)
            let (_, rowWidth) =
              displayWidthSubstrWithTabs(line, startColumn, width, e.tabStop)
            var x = 0
            while x < min(width, rowWidth):
              let cell = target.buffer.getCell(left + x, y)
              let column =
                if e.lineWrap:
                  startColumn + screenXToCharIndex(line, startColumn, x, e.tabStop)
                else:
                  layout.cellToColumn(visible.line, 0, x, viewport.leftCell)
              var highlighted = false
              for span in ranges:
                if column >= span.first and column < span.last:
                  highlighted = true
                  break
              if highlighted and cell.symbol.len > 0:
                target.buffer.setCell(
                  left + x,
                  y,
                  cell.symbol,
                  cell.width,
                  searchHighlightStyle(),
                  cell.hyperlink,
                )
              x += max(cell.width, 1)
  except TextSearchError as error:
    editor.searchState.pattern = none(TextSearchPattern)
    editor.searchState.error = error.msg
    e.state.statusMessage = "Search error: " & error.msg

proc renderMatterFrame(editor: KosmoEditor, buffer: var RenderBuffer) =
  # Moe normally continues its built-in tokenizer during render. Temporarily
  # suspend that continuation for external projections, including remapped
  # colours from the previous version. Restore the real parsed frontier after
  # drawing so an unfinished Matter pass is never recorded as complete.
  var suspended: seq[tuple[buffer: TextBuffer, parsedUpTo, uriParsedUpTo: int]]
  for current in editor.editor.buffers:
    if editor.matterSyntaxFallback.highlightVersions.hasKey(current.id):
      let parsed =
        if current.incrementalHighlight.isNil:
          -1
        else:
          current.incrementalHighlight.parsedUpTo
      suspended.add (current, parsed, current.uriScanParsedUpTo)
      current.highlightNeedsUpdate = false
      if not current.incrementalHighlight.isNil:
        current.incrementalHighlight.pendingReparse = nil
        current.incrementalHighlight.parsedUpTo = current.len - 1
      current.uriScanParsedUpTo = current.len - 1
  try:
    let previousBuffer = editor.activeBufferId()
    discard editor.routeMoeMessages()
    # Moe polls for messages inside render; redraw after moving new ones out.
    for _ in 0 .. 2:
      editor.editor.render(buffer.buffer)
      if not editor.routeMoeMessages():
        break
    if editor.activeBufferId() != previousBuffer:
      editor.frontendBufferChange = some(editor.captureViewState())
    editor.renderSearchHighlights(buffer)
  finally:
    for item in suspended:
      if not item.buffer.incrementalHighlight.isNil:
        item.buffer.incrementalHighlight.parsedUpTo = item.parsedUpTo
      item.buffer.uriScanParsedUpTo = item.uriParsedUpTo

proc scheduleMatterHighlighting(editor: KosmoEditor) =
  if editor.isNil or editor.editor.isNil:
    return
  var closedBuffers: seq[BufferId]
  for id in editor.matterRequests.keys:
    if editor.editor.bufferById(id).isNone:
      closedBuffers.add id
  for id in closedBuffers:
    editor.matterHighlighting.cancelMatterHighlight(int(id))
    editor.matterRequests.del(id)
    editor.matterLineStateVersions.del(id)
    editor.matterSyntaxFallback.highlightVersions.del(id)
    editor.matterSyntaxFallback.snapshots.del(id)
  for buffer in editor.editor.buffers:
    if editor.matterLineStateVersions.hasKey(buffer.id) and (
      editor.matterLineStateVersions[buffer.id] != buffer.contentVersion or
      buffer.highlightNeedsUpdate
    ):
      if buffer.language != moeHighlight.SourceLanguage.langMarkdown or
          not editor.matterSyntaxFallback.highlightVersions.hasKey(buffer.id):
        buffer.incrementalHighlight = nil
        editor.matterLineStateVersions.del(buffer.id)
    if not editor.matterBufferCandidate(buffer):
      editor.matterHighlighting.cancelMatterHighlight(int(buffer.id))
      editor.matterRequests.del(buffer.id)
      editor.matterSyntaxFallback.highlightVersions.del(buffer.id)
      editor.matterSyntaxFallback.snapshots.del(buffer.id)
      continue
    discard editor.matterHighlightingController()
    if buffer.highlightBackend != hbBuiltin:
      buffer.setHighlightBackend(hbBuiltin)
    if editor.matterRequests.hasKey(buffer.id) and
        editor.matterRequests[buffer.id].contentVersion == buffer.contentVersion and
        not buffer.highlightNeedsUpdate:
      continue
    block:
      let text = buffer.getTextString()
      editor.matterSyntaxFallback.refreshMatterFallbackSnapshot(buffer, text)
    let requestId = editor.matterHighlighting.requestMatterHighlightFromProvider(
      int(buffer.id),
      buffer.contentVersion,
      buffer.language,
      if buffer.filePath.isSome: buffer.filePath.get else: "",
    )
    editor.matterRequests[buffer.id] =
      (contentVersion: buffer.contentVersion, requestId: requestId)

proc render*(editor: KosmoEditor, buffer: var RenderBuffer) =
  ## Advance Moe and draw the editor into `buffer`.
  if editor.isNil or editor.editor.isNil:
    return
  discard editor.pollMatterHighlighting()
  editor.scheduleMatterHighlighting()
  editor.renderMatterFrame(buffer)
  discard forwardMoeMessages()

proc render*(
    editor: KosmoEditor, buffer: var RenderBuffer, state: KosmoEditorViewState
) =
  ## Draw a pane snapshot without losing detached scroll state when its grid resizes.
  ## The host event loop delivers queued work before projecting a pane.
  if editor.isNil or editor.editor.isNil or state.bufferId.isNone:
    editor.render(buffer)
    return
  if not editor.restoreViewState(state, buffer):
    editor.render(buffer)
    return
  # Dispatching Sigils here can reenter another pane's refresh and replace the
  # shared engine's buffer, viewport, and projection owner midway through this
  # frame. Only consume results already delivered by the host event loop.
  discard editor.applyPendingMatterHighlighting()
  editor.scheduleMatterHighlighting()
  editor.renderMatterFrame(buffer)
  discard forwardMoeMessages()

func toMoeModifiers(modifiers: set[KeyModifier]): set[frontend_input.KeyModifier] =
  if kmControl in modifiers:
    result.incl(frontend_input.kmCtrl)
  if kmAlt in modifiers:
    result.incl(frontend_input.kmAlt)
  if kmShift in modifiers:
    result.incl(frontend_input.kmShift)
  if kmMeta in modifiers:
    result.incl(frontend_input.kmMeta)

func toMoeButton(button: PointerButton): frontend_input.PointerButton =
  case button
  of pbPrimary: frontend_input.pbPrimary
  of pbMiddle: frontend_input.pbMiddle
  of pbSecondary: frontend_input.pbSecondary
  of pbOther: frontend_input.pbOther

func toMoeAction(action: PointerAction): frontend_input.PointerAction =
  case action
  of paPress: frontend_input.paPress
  of paRelease: frontend_input.paRelease
  of paMove: frontend_input.paMove
  of paDrag: frontend_input.paDrag

func fromMoeRegion(region: frontend_input.GridRegion): GridRegion =
  GridRegion(
    row: region.row, column: region.column, rows: region.rows, columns: region.columns
  )

proc handlePointerInput*(editor: KosmoEditor, input: PointerInput): bool =
  ## Send a frontend-neutral pointer event to Moe.
  if editor.isNil or editor.editor.isNil:
    return false
  editor.editor.handlePointerInput(
    frontend_input.initPointerInput(
      input.row, input.column, input.button.toMoeButton, input.action.toMoeAction,
      input.clickCount, input.modifiers.toMoeModifiers,
    )
  )

proc handleScrollInput*(editor: KosmoEditor, input: ScrollInput): ScrollOutcome =
  ## Send a frontend-neutral physical-line scroll event to Moe.
  if editor.isNil or editor.editor.isNil:
    return
  let outcome = editor.editor.handleScrollInput(
    frontend_input.initScrollInput(
      input.row, input.column, input.deltaPhysicalRows, input.modifiers.toMoeModifiers
    )
  )
  ScrollOutcome(
    handled: outcome.handled,
    region: outcome.region.fromMoeRegion,
    requestedRows: outcome.requestedRows,
    appliedRows: outcome.appliedRows,
    viewportPhysicalRowsMoved: outcome.viewportPhysicalRowsMoved,
  )

proc hoverTargetAt*(
    editor: KosmoEditor,
    state: KosmoEditorViewState,
    render: RenderBuffer,
    row, column: int,
): Option[KosmoHoverTarget] =
  ## Map a pane's grid cell through Moe's row layout without changing focus.
  if editor.isNil or editor.editor.isNil or state.bufferId.isNone:
    return
  let found = editor.editor.bufferById(state.bufferId.get.toMoeBufferId)
  if found.isNone:
    return
  let buffer = found.get
  let engine = editor.editor
  let viewport = moeTypes.ViewPort(
    width: render.buffer.area.width, height: render.buffer.area.height
  )
  let window = moeTypes.EditorWindow(
    viewBuffer: buffer, viewport: viewport, mode: state.selectionMode
  )
  let tabOffset = if engine.showTabLine: 1 else: 0
  let textRow = row - tabOffset
  let textColumn = column - engine.gutterWidth(window)
  let bottomRows = engine.state.bottomAreaHeight(viewport.width)
  if textRow < 0 or textRow >= viewport.height - bottomRows - tabOffset or textColumn < 0 or
      textColumn >= engine.textAreaWidth(window):
    return
  let tabStop =
    if buffer.editorConfig.isSome and buffer.editorConfig.get.tabStop.isSome:
      buffer.editorConfig.get.tabStop.get
    else:
      engine.config.standard.tabStop
  let layout =
    initRowLayout(buffer, nil, engine.lineWrap, engine.wrapWidth(window), tabStop)
  let hit = layout.rowAt(state.viewportTopLine, state.viewportTopWrapOffset, textRow)
  if hit.isNone or hit.get.fold.isSome:
    return
  let line = hit.get.line
  let targetColumn =
    layout.cellToColumn(line, hit.get.wrapSeg, textColumn, state.viewportLeftColumn)
  let text = buffer.getLine(line)
  if text.runeLen == 0:
    return
  let start = layout.cursorCell(line, targetColumn, state.viewportLeftColumn)
  let finish = layout.cursorCell(line, targetColumn + 1, state.viewportLeftColumn)
  let endCell = if finish.wrapSeg != start.wrapSeg: layout.maxWidth else: finish.cellX
  if start.wrapSeg != hit.get.wrapSeg or textColumn < start.cellX or
      textColumn >= endCell:
    return
  some(
    KosmoHoverTarget(
      bufferId: state.bufferId.get,
      version: buffer.contentVersion,
      line: line,
      column: targetColumn,
    )
  )

proc startPointerHover*(editor: KosmoEditor, target: KosmoHoverTarget): int =
  ## Start a tracked hover request without moving Moe's cursor.
  if editor.isNil or editor.editor.isNil or not editor.editor.lsp.enabled:
    return -1
  let found = editor.editor.bufferById(target.bufferId.toMoeBufferId)
  if found.isNone or found.get.contentVersion != target.version:
    return -1
  let buffer = found.get
  if not editor.editor.lsp.hasHoverSupport(buffer) or
      editor.editor.lsp.requestSyncGate(buffer, moeTypes.lrfHover).isSome:
    return -1
  let request = editor.editor.lsp.startHoverRequest(buffer, target.line, target.column)
  if request.isOk: request.get else: -1

proc cancelPointerHover*(editor: KosmoEditor, requestId: int) =
  if not editor.isNil and not editor.editor.isNil and requestId >= 0:
    editor.editor.lsp.cancelRequest(requestId)

proc pollPointerHover*(
    editor: KosmoEditor, target: KosmoHoverTarget, requestId: int
): tuple[done: bool, text: string, markdown: bool] =
  if editor.isNil or editor.editor.isNil or requestId < 0:
    return (true, "", false)
  let found = editor.editor.bufferById(target.bufferId.toMoeBufferId)
  if found.isNone or found.get.contentVersion != target.version:
    editor.cancelPointerHover(requestId)
    return (true, "", false)
  let response = editor.editor.lsp.checkResponse(requestId)
  if response.status == moeLspService.lrsPending:
    return
  result.done = true
  if response.status == moeLspService.lrsSuccess and response.result.isSome:
    let hover = moeLspService.parseHoverResponse(response.result.get)
    if hover.isSome:
      result.text = moeLspIntegration.getHoverText(hover.get)
      let contents = hover.get.contents
      result.markdown =
        contents.kind == JObject and contents.hasKey("kind") and
        contents["kind"].getStr() == "markdown"

func requestsTabClose(commandText: string): bool =
  let parts = strutils.splitWhitespace(commandText.strip().toLowerAscii())
  parts.len > 0 and parts[0] in [":q", ":quit", ":x", ":wq", ":saveandquit"]

proc handleKeyOutcome*(editor: KosmoEditor, key: string): KosmoKeyOutcome =
  ## Send a physical key and retain frontend-relevant exit intent.
  if editor.isNil or editor.editor.isNil:
    return
  let combo = moeKeys.parseKeyCombo(key)
  if combo.isNone:
    return
  let command = editor.commandLine()
  let wasConfig = editor.configViewerFocused()
  result.valid = true
  result.continueRunning = editor.inWorkingDirectory:
    editor.readHostClipboard()
    editor.editor.handleKeyCombo(combo.get)
  editor.writeHostClipboard()
  editor.armKeyMappingTimeout()
  result.closeTabRequested =
    not result.continueRunning and command.visible and command.text.requestsTabClose()
  if wasConfig and not editor.configViewerFocused():
    editor.configViewerState = nil

proc handleKey*(editor: KosmoEditor, key: string): bool =
  ## Send a physical key in Moe notation, for example `"j"` or `"C-s"`.
  ## Return false for invalid notation or when Moe requests a frontend close.
  let outcome = editor.handleKeyOutcome(key)
  outcome.valid and outcome.continueRunning

proc dismissCommandLine*(editor: KosmoEditor) =
  ## Cancel Moe's command overlay, if one is active.
  if editor.commandLine().visible:
    discard editor.handleKey("Esc")

proc handleCommittedTextInput(editor: KosmoEditor, text: string): bool =
  if text.len == 0:
    return true
  var byteOffset = 0
  for rune in text.runes:
    # Normal and Visual modes decode one physical character at a time. Once a
    # leading command enters a text mode, preserve the rest as one IME commit.
    if editor.mode() in
        {KosmoEditorMode.Insert, KosmoEditorMode.Replace, KosmoEditorMode.Command}:
      return editor.editor.handleTextInput(text[byteOffset .. ^1])
    let value = $rune
    if not editor.editor.handleTextInput(value):
      return false
    byteOffset += value.len
  true

proc handleTextInput*(editor: KosmoEditor, text: string): bool =
  ## Send committed text, including IME and composed Unicode input.
  if editor.isNil or editor.editor.isNil:
    return false
  let wasConfig = editor.configViewerFocused()
  result = editor.inWorkingDirectory:
    editor.readHostClipboard()
    editor.handleCommittedTextInput(text)
  editor.writeHostClipboard()
  editor.armKeyMappingTimeout()
  if wasConfig and not editor.configViewerFocused():
    editor.configViewerState = nil

proc handlePaste*(editor: KosmoEditor, text: string): bool =
  ## Insert pasted text without interpreting it as physical key input.
  if editor.isNil or editor.editor.isNil:
    return false
  editor.inWorkingDirectory:
    result = editor.editor.handlePaste(text)
  editor.writeHostClipboard()

include moe_frontend_work
