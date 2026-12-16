## Kosmo's file and command picker.

import std/[algorithm, math, monotimes, os, strutils, tables, times]

import sigils/[core, threads]
from figdraw/figbasics import ZLevel

import ../foundation/backrefs
import merenda/nimkit
import merenda/nimkit/viewgeometry
import ./scrolling
import ../services/filesystem/workspacefiles
import ./shortcutpresentation
import ./shortcuts
import ../services/[fuzzymatch, textsearch]

const
  QuickOpenRowHeight = 24.0'f32
  QuickOpenFieldHeight = 30.0'f32
  QuickOpenSpacing = 8.0'f32
  QuickOpenMaximumVisibleItems = 12
  QuickOpenPresentationDurationMilliseconds = 100
  QuickOpenOuterBlurRadius = 20.0'f32
  QuickOpenInnerBlurRadius = 14.0'f32
  QuickOpenOuterTintOpacity = 0.18'f32
  QuickOpenInnerTintOpacity = 0.58'f32
  QuickOpenControlFillOpacity = 0.10'f32
  QuickOpenRowFillOpacity = 0.10'f32
  QuickOpenHighlightedRowFillOpacity = 0.38'f32
  QuickOpenPanelStyleId = "kosmo.quick-open.panel"
  QuickOpenFieldStyleId = "kosmo.quick-open.field"
  QuickOpenResultsStyleId = "kosmo.quick-open.results"
  NoMatchingFilesTitle = "No matching files"
  NoMatchingCommandsTitle = "No matching commands"
  LoadingFilesTitle = "Loading files…"

type
  QuickOpenHandler* = proc(path: string) {.closure.}

  QuickOpenProgressIndicator = ref object of nimkit.ProgressIndicator

  RankedCommand = object
    action: KosmoAction
    score: int
    keys: string

  QuickOpenPanel* = ref object of nimkit.Box
    queryField*: nimkit.TextField
    resultsView*: nimkit.PopupListView
    progressIndicator*: nimkit.ProgressIndicator
    xCommandTarget: backrefs.BackRef[nimkit.Responder]
    xRootPath: string
    xRootPaths: seq[string]
    xFilePaths: Table[string, string]
    xProjectFiles: seq[string]
    xFilteredFiles: seq[string]
    xCommandMode: bool
    xCommands: seq[RankedCommand]
    xHighlightedIndex: int
    xFirstIndex: int
    xOnOpen: QuickOpenHandler
    xObservedWindow: WeakRef[nimkit.Window]
    xPresentationOffset: float32
    xPresentationAnimation: nimkit.Animation
    xWorkspaceFiles: WorkspaceFiles
    xLoading: bool
    expressionButton: nimkit.Button
    xRegularExpression: bool
    xSearchError: string

  QuickOpenFieldEditor = ref object of nimkit.FieldEditor
    panel: BackRef[QuickOpenPanel]

  QuickOpenFieldCell = ref object of nimkit.TextFieldCell
    editor: QuickOpenFieldEditor

  RankedFile = object
    path: string
    score: int

protocol QuickOpenFileProtocol:
  method openQuickFile*(path: string)

protocol QuickOpenPresentationProtocol {.selectorScope: protocol, setterStyle: nim.}:
  property presentationOffset -> float32

protocol DefaultQuickOpenPresentation of QuickOpenPresentationProtocol:
  method presentationOffset(panel: QuickOpenPanel): float32 =
    panel.xPresentationOffset

  method `presentationOffset=`(panel: QuickOpenPanel, offset: float32) =
    if panel.xPresentationOffset == offset:
      return
    panel.xPresentationOffset = offset
    let parent = panel.superview()
    if not parent.isNil:
      parent.needsLayout = true
    panel.needsDisplay = true

protocol QuickOpenProgressDrawing of nimkit.ViewDrawingProtocol:
  method drawLevel(indicator: QuickOpenProgressIndicator): ZLevel =
    nimkit.PopupDrawLevel

proc moveHighlight(panel: QuickOpenPanel, delta: int)
proc activateHighlighted(panel: QuickOpenPanel)
proc filterResults(panel: QuickOpenPanel)
proc clampFirstIndex(panel: QuickOpenPanel)

func compareFilePaths(first, second: string): int =
  result = cmpIgnoreCase(first, second)
  if result == 0:
    result = cmp(first, second)

proc fuzzyFilterFiles*(files: openArray[string], query: string): seq[string] =
  ## Rank fuzzy matches by score, then alphabetically by displayed path.
  let normalizedQuery = query.strip()
  if normalizedQuery.len == 0:
    return files.sorted(compareFilePaths)

  var ranked: seq[RankedFile]
  for path in files:
    let score = path.fuzzyMatchScore(normalizedQuery)
    if score != low(int):
      ranked.add RankedFile(path: path, score: score)
  ranked.sort do(first, second: RankedFile) -> int:
    result = cmp(second.score, first.score)
    if result == 0:
      result = compareFilePaths(first.path, second.path)
  for match in ranked:
    result.add match.path

proc filterCommands(panel: QuickOpenPanel, query: string) =
  let
    owner = panel.window()
    searchIdentifiers = query.toLowerAscii().startsWith("kosmo.")
  var bindings: nimkit.KeyBindingTable
  if owner of nimkit.Window:
    bindings = nimkit.Window(owner).keyBindings()
  for action in kosmoActions():
    let score =
      if searchIdentifiers:
        action.identifier.fuzzyMatchScore(query)
      else:
        action.title.fuzzyMatchScore(query, {' '})
    if score != low(int):
      panel.xCommands.add RankedCommand(
        action: action,
        score: score,
        keys: bindings.kosmoShortcutKeys(action.identifier),
      )
  panel.xCommands.sort do(first, second: RankedCommand) -> int:
    result = cmp(second.score, first.score)
    if result == 0:
      result = cmpIgnoreCase(first.action.title, second.action.title)

func matchCount(panel: QuickOpenPanel): int =
  if panel.xCommandMode: panel.xCommands.len else: panel.xFilteredFiles.len

proc highlightedFile*(panel: QuickOpenPanel): string =
  if not panel.isNil and panel.xHighlightedIndex in 0 ..< panel.xFilteredFiles.len:
    result = panel.xFilteredFiles[panel.xHighlightedIndex]

proc applyProjectFiles(panel: QuickOpenPanel) {.slot.} =
  template files(): untyped =
    panel.xWorkspaceFiles.snapshot()

  # Wheel scrolling can leave the highlighted file outside the visible rows.
  let firstIndex = panel.xFirstIndex
  var firstFile, highlighted: string
  if panel.xRootPaths == files.roots:
    highlighted = panel.highlightedFile()
    if firstIndex in 1 ..< panel.xFilteredFiles.len:
      firstFile = panel.xFilteredFiles[firstIndex]
  panel.xRootPaths = files.roots
  panel.xRootPath =
    if files.roots.len > 0:
      files.roots[0]
    else:
      ""
  panel.xProjectFiles = files.labels.sorted(compareFilePaths)
  panel.xFilePaths.clear()
  for index, label in files.labels:
    panel.xFilePaths[label] = files.paths[index]
  panel.xLoading = false
  panel.progressIndicator.stopAnimation()
  # A completed scan updates the file index without moving a command selection.
  if panel.xCommandMode:
    return
  panel.filterResults()
  if highlighted.len > 0:
    let selected = panel.xFilteredFiles.find(highlighted)
    if selected >= 0:
      panel.xHighlightedIndex = selected
  if firstFile.len > 0:
    let first = panel.xFilteredFiles.find(firstFile)
    panel.xFirstIndex = (if first >= 0: first else: firstIndex)
    panel.clampFirstIndex()

proc workspaceFiles*(panel: QuickOpenPanel): WorkspaceFiles =
  panel.xWorkspaceFiles

proc `workspaceFiles=`*(panel: QuickOpenPanel, files: WorkspaceFiles) =
  ## Borrow the browser's controller, rather than maintaining a second index.
  if files.isNil or panel.xWorkspaceFiles == files:
    return
  if not panel.xWorkspaceFiles.isNil:
    panel.xWorkspaceFiles.disconnect(workspaceFilesDidChange, panel, applyProjectFiles)
  panel.xWorkspaceFiles = files
  files.connect(workspaceFilesDidChange, panel, applyProjectFiles)
  panel.applyProjectFiles()

proc beginProjectFileLoad(panel: QuickOpenPanel, rootPaths: openArray[string]) =
  panel.xWorkspaceFiles.setRoots(rootPaths)
  panel.applyProjectFiles()
  panel.xLoading = panel.xWorkspaceFiles.isLoading()
  if panel.xLoading and not panel.xCommandMode:
    panel.progressIndicator.startAnimation()
  panel.resultsView.needsDisplay = true

proc visibleItemCount(panel: QuickOpenPanel): int =
  let availableRows =
    max(int(floor(panel.resultsView.bounds().size.height / QuickOpenRowHeight)), 1)
  min(availableRows, QuickOpenMaximumVisibleItems)

proc itemCount(panel: QuickOpenPanel): int =
  max(panel.matchCount(), 1)

proc clampFirstIndex(panel: QuickOpenPanel) =
  panel.xFirstIndex = max(
    0, min(panel.xFirstIndex, max(panel.matchCount() - panel.visibleItemCount(), 0))
  )

proc scrollHighlightedToVisible(panel: QuickOpenPanel) =
  if panel.xHighlightedIndex < panel.xFirstIndex:
    panel.xFirstIndex = panel.xHighlightedIndex
  elif panel.xHighlightedIndex >= panel.xFirstIndex + panel.visibleItemCount():
    panel.xFirstIndex = panel.xHighlightedIndex - panel.visibleItemCount() + 1
  panel.clampFirstIndex()

proc setHighlightedIndex(panel: QuickOpenPanel, index: int) =
  let boundedIndex =
    if panel.matchCount() == 0:
      -1
    else:
      max(0, min(index, panel.matchCount() - 1))
  if panel.xHighlightedIndex == boundedIndex:
    return
  panel.xHighlightedIndex = boundedIndex
  panel.scrollHighlightedToVisible()
  panel.resultsView.needsDisplay = true

proc moveHighlight(panel: QuickOpenPanel, delta: int) =
  if panel.isNil or panel.matchCount() == 0:
    return
  let current = max(panel.xHighlightedIndex, 0)
  panel.setHighlightedIndex(current + delta)

proc stopPresentationAnimation(panel: QuickOpenPanel, finished = true) =
  if panel.isNil or panel.xPresentationAnimation.isNil:
    return
  let owner = panel.window()
  if owner of nimkit.Window:
    discard nimkit.Window(owner).stopAnimation(
        panel.xPresentationAnimation, finished = finished
      )
  else:
    panel.xPresentationAnimation.stop(finished)
  panel.xPresentationAnimation = nil

proc finishDismiss(panel: QuickOpenPanel) =
  if panel.isNil:
    return
  panel.xOnOpen = nil
  panel.stopPresentationAnimation()
  panel.presentationOffset = 0.0'f32
  panel.hidden = true
  panel.needsDisplay = true
  let parent = panel.superview()
  if not parent.isNil:
    parent.needsDisplay = true

proc dismiss*(panel: QuickOpenPanel, reason = nimkit.tdrProgrammatic) =
  ## Dismiss the picker and restore the responder active before it opened.
  if panel.isNil:
    return
  let owner = panel.window()
  if owner of nimkit.Window and nimkit.Window(owner).hasActiveTransientSession():
    discard nimkit.Window(owner).endTransientSession(reason)
  panel.finishDismiss()

proc commandTarget*(panel: QuickOpenPanel): nimkit.Responder =
  ## Fallback for commands and, when no file handler was supplied, QuickOpenFileProtocol.
  panel.xCommandTarget{}

proc `commandTarget=`*(panel: QuickOpenPanel, target: nimkit.Responder) =
  ## The panel holds a weak reference to the target.
  panel.xCommandTarget{} = target

proc activateIndex(panel: QuickOpenPanel, index: int) =
  if panel.isNil or index notin 0 ..< panel.matchCount():
    return
  if panel.xCommandMode:
    let
      owner = panel.window()
      selector = nimkit.actionSelector(panel.xCommands[index].action.identifier)
    # Restore focus before routing editing commands to the original responder.
    panel.dismiss()
    if owner of nimkit.Window and not nimkit.Window(owner).sendAction(selector, panel):
      let target = panel.commandTarget()
      if not target.isNil:
        discard target.tryToPerform(selector, panel)
    return
  if panel.xLoading:
    return
  let
    path = panel.xFilePaths[panel.xFilteredFiles[index]]
    handler = panel.xOnOpen
  panel.dismiss()
  if not handler.isNil:
    handler(path)
  else:
    let target = panel.commandTarget()
    if not target.isNil and target.respondsTo(openQuickFile()):
      target.openQuickFile(path)

proc activateHighlighted(panel: QuickOpenPanel) =
  if not panel.isNil:
    panel.activateIndex(panel.xHighlightedIndex)

proc filterResults(panel: QuickOpenPanel) =
  let query = panel.queryField.text()
  let commands = query.startsWith('>')
  if commands != panel.xCommandMode:
    panel.xCommandMode = commands
    panel.boxTitle = (if commands: "Run Command" else: "Open File")
    panel.expressionButton.hidden = commands
    if commands:
      panel.progressIndicator.stopAnimation()
    elif panel.xLoading:
      panel.progressIndicator.startAnimation()
    panel.needsLayout = true
  panel.xSearchError = ""
  panel.xCommands.setLen(0)
  if commands:
    panel.xFilteredFiles.setLen(0)
    panel.filterCommands(query[1 .. ^1].strip())
  elif query.len == 0:
    panel.xFilteredFiles = panel.xProjectFiles
  elif panel.xRegularExpression:
    panel.xFilteredFiles.setLen(0)
    try:
      let pattern =
        initTextSearchPattern(query, regularExpression = true, caseSensitive = false)
      for path in panel.xProjectFiles:
        if pattern.contains(path):
          panel.xFilteredFiles.add path
    except TextSearchError as error:
      panel.xFilteredFiles.setLen(0)
      panel.xSearchError = "Search error: " & error.msg
  else:
    panel.xFilteredFiles = panel.xProjectFiles.fuzzyFilterFiles(query)
  panel.xFirstIndex = 0
  panel.xHighlightedIndex = (if panel.matchCount() > 0: 0 else: -1)
  panel.resultsView.needsDisplay = true

func regularExpression*(panel: QuickOpenPanel): bool =
  panel.xRegularExpression

func searchError*(panel: QuickOpenPanel): string =
  panel.xSearchError

proc `regularExpression=`*(panel: QuickOpenPanel, enabled: bool) =
  ## Switch between fuzzy filename ranking and Reni expressions.
  panel.xRegularExpression = enabled
  panel.expressionButton.state = if enabled: nimkit.bsOn else: nimkit.bsOff
  panel.filterResults()

proc quickOpenQueryDidChange(
    panel: QuickOpenPanel, sender: nimkit.DynamicAgent
) {.slot.} =
  discard sender
  panel.filterResults()

protocol QuickOpenFieldCellEditing of nimkit.CellEditingProtocol:
  method fieldEditorForView(
      cell: QuickOpenFieldCell, controlView: nimkit.View
  ): nimkit.FieldEditor =
    discard controlView
    cell.editor

protocol QuickOpenEditorMovement of nimkit.TextEditingCommandProtocol:
  method moveUp(editor: QuickOpenFieldEditor, args: nimkit.ActionArgs) =
    discard args
    if not editor.panel.isNil:
      editor.panel{}.moveHighlight(-1)

  method moveDown(editor: QuickOpenFieldEditor, args: nimkit.ActionArgs) =
    discard args
    if not editor.panel.isNil:
      editor.panel{}.moveHighlight(1)

protocol QuickOpenEditorActivation of nimkit.KeyViewCommandProtocol:
  method insertNewline(editor: QuickOpenFieldEditor, args: nimkit.ActionArgs) =
    discard args
    if not editor.panel.isNil:
      editor.panel{}.activateHighlighted()

protocol QuickOpenEditorCancellation of nimkit.MenuCommandProtocol:
  method cancelOperation(editor: QuickOpenFieldEditor, args: nimkit.ActionArgs) =
    discard args
    if not editor.panel.isNil:
      editor.panel{}.dismiss(nimkit.tdrEscape)

protocol QuickOpenLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(panel: QuickOpenPanel) =
    let contentFrame = panel.contentRect()
    panel.contentView().setFrameFromLayout(contentFrame)
    let bounds = panel.contentView().bounds()
    let expressionWidth = min(QuickOpenFieldHeight, bounds.size.width)
    let reserved =
      (if panel.xCommandMode: 0.0'f32
      else: expressionWidth + QuickOpenSpacing)
    panel.queryField.setFrameFromLayout(
      nimkit.rect(
        0,
        0,
        max(bounds.size.width - reserved, 0),
        min(QuickOpenFieldHeight, bounds.size.height),
      )
    )
    panel.expressionButton.setFrameFromLayout(
      nimkit.rect(
        bounds.size.width - expressionWidth,
        0,
        expressionWidth,
        min(QuickOpenFieldHeight, bounds.size.height),
      )
    )
    let resultsY = min(QuickOpenFieldHeight + QuickOpenSpacing, bounds.size.height)
    panel.resultsView.setFrameFromLayout(
      nimkit.rect(
        0, resultsY, bounds.size.width, max(bounds.size.height - resultsY, 0.0'f32)
      )
    )
    panel.progressIndicator.setFrameFromLayout(
      nimkit.rect(
        max(bounds.size.width - 28, 0),
        resultsY + 2,
        20,
        min(20, max(bounds.size.height - resultsY - 4, 0)),
      )
    )
    panel.clampFirstIndex()

func tint(fill: nimkit.Fill, opacity: float32): nimkit.Fill =
  let base = fill.centerColor()
  nimkit.fill(nimkit.color(base.r, base.g, base.b, opacity))

proc frameInPanel(panel: QuickOpenPanel, view: nimkit.View): nimkit.Rect =
  let
    contentFrame = panel.contentRect()
    childFrame = view.frame()
  nimkit.rect(
    contentFrame.origin.x + childFrame.origin.x,
    contentFrame.origin.y + childFrame.origin.y,
    childFrame.size.width,
    childFrame.size.height,
  )

protocol QuickOpenPanelDrawing of nimkit.ViewDrawingProtocol:
  method draw(panel: QuickOpenPanel, context: nimkit.DrawContext) =
    let bounds = panel.bounds()
    if bounds.isEmpty:
      return

    let
      appearance = context.appearance()
      panelStyle = appearance.resolveBoxStyle(
        nimkit.controlStyle(nimkit.srBox, id = QuickOpenPanelStyleId)
      )
      basePanelStyle = appearance.resolveBoxStyle(nimkit.controlStyle(nimkit.srBox))
      fieldStyle = appearance.resolveTextFieldStyle(
        nimkit.controlStyle(nimkit.srTextField, id = QuickOpenFieldStyleId)
      )
      baseFieldStyle =
        appearance.resolveTextFieldStyle(nimkit.controlStyle(nimkit.srTextField))
      popupStates = {nimkit.ssFocused, nimkit.ssOpen}
      popupStyle = appearance.resolveComboBoxStyle(
        nimkit.controlStyle(
          nimkit.srComboBox, popupStates, id = QuickOpenResultsStyleId
        )
      )
      basePopupStyle = appearance.resolveComboBoxStyle(
        nimkit.controlStyle(nimkit.srComboBox, popupStates)
      )
      contentFrame = panel.contentRect()
      panelFrame = context.renderRectFor(bounds)
      queryFrame = context.renderRectFor(panel.frameInPanel(panel.queryField))
      resultsFrame = context.renderRectFor(panel.frameInPanel(panel.resultsView))

    discard context.addRenderBackdropBlur(
      context.renderLayer(),
      context.renderParent(),
      panelFrame,
      basePanelStyle.box.fill.tint(QuickOpenOuterTintOpacity),
      QuickOpenOuterBlurRadius,
      panelStyle.box.cornerRadius,
      panelStyle.box.cornerRadii,
    )
    discard context.addRenderRectangle(
      panelFrame,
      nimkit.fill(nimkit.color(0.0, 0.0, 0.0, 0.0)),
      panelStyle.box.borderColor,
      panelStyle.box.borderWidth,
      panelStyle.box.cornerRadius,
      panelStyle.box.shadows,
      cornerRadii = panelStyle.box.cornerRadii,
    )
    discard context.addRenderBackdropBlur(
      context.renderLayer(),
      context.renderParent(),
      queryFrame,
      baseFieldStyle.box.fill.tint(QuickOpenInnerTintOpacity),
      QuickOpenInnerBlurRadius,
      fieldStyle.box.cornerRadius,
      fieldStyle.box.cornerRadii,
    )
    discard context.addRenderBackdropBlur(
      nimkit.PopupDrawLevel,
      resultsFrame,
      basePopupStyle.box.fill.tint(QuickOpenInnerTintOpacity),
      QuickOpenInnerBlurRadius,
      popupStyle.box.cornerRadius,
      popupStyle.box.cornerRadii,
    )

    let title = panel.boxTitle()
    if title.len > 0:
      let
        titleHeight = title.textNaturalSize(panelStyle.text).height
        textRect = nimkit.rect(
          bounds.origin.x + panelStyle.contentInsets.left + panelStyle.text.insets.left,
          bounds.origin.y,
          max(
            bounds.size.width - panelStyle.contentInsets.horizontal -
              panelStyle.text.insets.horizontal,
            0.0'f32,
          ),
          max(contentFrame.origin.y - bounds.origin.y, titleHeight),
        )
        titleText = title.clippedText(textRect.size.width, panelStyle.text)
      if titleText.len > 0 and not textRect.isEmpty:
        context.addText(
          textRect, titleText, panelStyle.text, alignment = nimkit.taCenter
        )

proc applyQuickOpenAppearance(panel: QuickOpenPanel, base: nimkit.Appearance) =
  var builder = nimkit.initThemeBuilder(base.theme)
  let
    panelSelector = nimkit.initStyleSelector(nimkit.srBox, id = QuickOpenPanelStyleId)
    fieldSelector =
      nimkit.initStyleSelector(nimkit.srTextField, id = QuickOpenFieldStyleId)
    resultsSelector =
      nimkit.initStyleSelector(nimkit.srComboBox, id = QuickOpenResultsStyleId)
    rowSelector =
      nimkit.initStyleSelector(nimkit.srComboBoxItem, id = QuickOpenResultsStyleId)
    highlightedRowSelector = nimkit.initStyleSelector(
      nimkit.srComboBoxItem, {nimkit.ssHovered}, id = QuickOpenResultsStyleId
    )
    fieldFill =
      base.resolveTextFieldStyle(nimkit.controlStyle(nimkit.srTextField)).box.fill
    resultsFill = base.resolveComboBoxStyle(
      nimkit.controlStyle(nimkit.srComboBox, {nimkit.ssFocused, nimkit.ssOpen})
    ).box.fill
    rowFill =
      base.resolveRowItemStyle(nimkit.controlStyle(nimkit.srComboBoxItem)).box.fill
    highlightedRowFill = base.resolveRowItemStyle(
      nimkit.controlStyle(nimkit.srComboBoxItem, {nimkit.ssHovered})
    ).box.fill
    titleText = base.resolveTextFieldStyle(
      nimkit.controlStyle(
        nimkit.srTextField,
        classes = @[nimkit.LabelStyleClass, nimkit.LabelTitleStyleClass],
      )
    ).text

  builder.setStyle(
    panelSelector,
    nimkit.StyleFill,
    base.resolveBoxStyle(nimkit.controlStyle(nimkit.srBox)).box.fill.tint(
      QuickOpenOuterTintOpacity
    ),
  )
  builder.setStyle(panelSelector, nimkit.StyleTextColor, titleText.color)
  builder.setStyle(panelSelector, nimkit.StyleFontSize, titleText.fontSize)
  builder.setStyle(
    fieldSelector, nimkit.StyleFill, fieldFill.tint(QuickOpenControlFillOpacity)
  )
  builder.setStyle(
    fieldSelector, nimkit.StyleChrome, nimkit.styleKeyword(nimkit.DefaultChromeName)
  )
  builder.setStyle(fieldSelector, nimkit.StyleBoxShadows, newSeq[nimkit.BoxShadow]())
  builder.setStyle(
    resultsSelector, nimkit.StyleFill, resultsFill.tint(QuickOpenControlFillOpacity)
  )
  builder.setStyle(
    resultsSelector, nimkit.StyleChrome, nimkit.styleKeyword(nimkit.DefaultChromeName)
  )
  builder.setStyle(resultsSelector, nimkit.StyleBoxShadows, newSeq[nimkit.BoxShadow]())
  builder.setStyle(rowSelector, nimkit.StyleFill, rowFill.tint(QuickOpenRowFillOpacity))
  builder.setStyle(
    highlightedRowSelector,
    nimkit.StyleFill,
    highlightedRowFill.tint(QuickOpenHighlightedRowFillOpacity),
  )
  panel.appearance = nimkit.Appearance(theme: builder.finish())

protocol QuickOpenAppearanceObserver of nimkit.WindowAppearanceEvents:
  proc didChangeEffectiveAppearance(
      panel: QuickOpenPanel, appearance: nimkit.Appearance
  ) {.slot.} =
    panel.applyQuickOpenAppearance(appearance)

proc stopObservingWindow*(panel: QuickOpenPanel) =
  ## Stop mirroring appearance changes from the popup's host window.
  if panel.isNil or panel.xObservedWindow.isNil:
    return
  panel.unobserveProtocol(panel.xObservedWindow[], nimkit.WindowAppearanceEvents)
  panel.xObservedWindow = default(WeakRef[nimkit.Window])

proc observeWindow*(panel: QuickOpenPanel, window: nimkit.Window) =
  ## Keep the popup's translucent styling synchronized with its host window.
  if panel.isNil:
    return
  panel.stopObservingWindow()
  if window.isNil:
    return
  panel.xObservedWindow = window.unsafeWeakRef()
  panel.observeProtocol(window, nimkit.WindowAppearanceEvents)
  panel.applyQuickOpenAppearance(window.effectiveAppearance())

protocol QuickOpenPopupDataSource of nimkit.PopupListDataSource:
  method totalCount(panel: QuickOpenPanel, popupList: nimkit.PopupListView): int =
    panel.itemCount()

  method visibleCount(panel: QuickOpenPanel, popupList: nimkit.PopupListView): int =
    panel.visibleItemCount()

  method topIndex(panel: QuickOpenPanel, popupList: nimkit.PopupListView): int =
    panel.xFirstIndex

  method highlightIndex(panel: QuickOpenPanel, popupList: nimkit.PopupListView): int =
    panel.xHighlightedIndex

  method heightOfRow(panel: QuickOpenPanel, popupList: nimkit.PopupListView): float32 =
    QuickOpenRowHeight

  method rowAtIndex(
      panel: QuickOpenPanel, popupList: nimkit.PopupListView, index: int
  ): nimkit.PopupListItem =
    result.disabled = index notin 0 ..< panel.matchCount()
    if panel.xCommandMode:
      if result.disabled:
        result.text = NoMatchingCommandsTitle
      else:
        result.text = panel.xCommands[index].action.title
        result.keyEquivalentText = panel.xCommands[index].keys
    elif panel.xSearchError.len > 0:
      result.text = panel.xSearchError
    elif panel.xLoading:
      result.disabled = true
      result.text = LoadingFilesTitle
    elif panel.xFilteredFiles.len == 0:
      result.text = NoMatchingFilesTitle
    elif not result.disabled:
      result.text = panel.xFilteredFiles[index]

  method hasFocus(panel: QuickOpenPanel, popupList: nimkit.PopupListView): bool =
    let owner = panel.window()
    owner of nimkit.Window and
      nimkit.Window(owner).fieldEditorClient() == panel.queryField

  method isShowing(panel: QuickOpenPanel, popupList: nimkit.PopupListView): bool =
    not panel.hidden()

  method contentStyleId(
      panel: QuickOpenPanel, popupList: nimkit.PopupListView
  ): string =
    QuickOpenResultsStyleId

protocol QuickOpenPopupDelegate of nimkit.PopupListDelegate:
  method highlightRow(
      panel: QuickOpenPanel, popupList: nimkit.PopupListView, index: int
  ) =
    panel.setHighlightedIndex(index)

  method activateRow(
      panel: QuickOpenPanel, popupList: nimkit.PopupListView, index: int
  ) =
    panel.activateIndex(index)

  method dismissAfterActivation(
      panel: QuickOpenPanel, popupList: nimkit.PopupListView
  ): bool =
    # activateIndex already dismissed the picker. A command may have opened another.
    false

  method dismissList(panel: QuickOpenPanel, popupList: nimkit.PopupListView) =
    panel.dismiss()

  method scrollByRows(
      panel: QuickOpenPanel, popupList: nimkit.PopupListView, delta: int
  ) =
    panel.xFirstIndex += delta
    panel.clampFirstIndex()
    popupList.needsDisplay = true

proc newQuickOpenPanel*(rootPath = "", files: WorkspaceFiles = nil): QuickOpenPanel =
  result = QuickOpenPanel(xRootPath: rootPath)
  result.initBoxFields("Open File")
  result.styleId = QuickOpenPanelStyleId
  discard result.withProtocol(DefaultQuickOpenPresentation)
  discard result.withProtocol(QuickOpenPanelDrawing)
  let editor = QuickOpenFieldEditor()
  editor.panel.target = result
  editor.initFieldEditorFields()
  discard editor.withProtocol(QuickOpenEditorMovement)
  discard editor.withProtocol(QuickOpenEditorActivation)
  discard editor.withProtocol(QuickOpenEditorCancellation)
  editor.installKosmoFieldEditorCommands()

  let cell = QuickOpenFieldCell(editor: editor)
  cell.initTextFieldCellFields()
  discard cell.withProtocol(QuickOpenFieldCellEditing)
  result.queryField = nimkit.newTextField()
  result.queryField.setCell(cell)
  # Preserve the panel-assigned frame when descendant constraints are solved.
  result.queryField.autoresizingMaskConstraints = true
  result.queryField.styleId = QuickOpenFieldStyleId
  result.queryField.placeholder = "Search files or type > for commands"
  result.queryField.accessibilityLabel = result.queryField.placeholder
  result.expressionButton = newExpressionButton()
  result.expressionButton.action =
    nimkit.actionSelector(sig"kosmo.quickOpenExpressions")
  result.expressionButton.target = nimkit.newActionTarget(
    result.expressionButton.action, result
  ) do(panel: QuickOpenPanel, sender: nimkit.DynamicAgent):
    panel.regularExpression = panel.expressionButton.state == nimkit.bsOn
    let owner = panel.window()
    if owner of nimkit.Window:
      discard nimkit.Window(owner).makeFirstResponder(panel.queryField)

  discard result.withProtocol(QuickOpenPopupDataSource)
  discard result.withProtocol(QuickOpenPopupDelegate)
  result.resultsView = nimkit.newPopupListView(dataSource = result, delegate = result)
  result.resultsView.controlScrollRows = int(KosmoControlScrollMultiplier)
  let progressIndicator = QuickOpenProgressIndicator()
  progressIndicator.initProgressIndicatorFields()
  discard progressIndicator.withProtocol(QuickOpenProgressDrawing)
  result.progressIndicator = progressIndicator
  result.progressIndicator.indeterminate = true
  result.progressIndicator.displayedWhenStopped = false
  result.progressIndicator.progressIndicatorStyle = nimkit.pisSpinning
  result.progressIndicator.accessibilityLabel = LoadingFilesTitle
  result.contentView().addSubview(result.queryField)
  result.contentView().addSubview(result.expressionButton)
  result.contentView().addSubview(result.resultsView)
  result.contentView().addSubview(result.progressIndicator)
  discard result.withProtocol(QuickOpenLayout)
  result.queryField.connect(nimkit.textDidChange, result, quickOpenQueryDidChange)
  result.applyQuickOpenAppearance(result.effectiveAppearance())
  result.hidden = true
  result.filterResults()

  result.workspaceFiles =
    if files.isNil:
      newWorkspaceFiles()
    else:
      files
  if files.isNil:
    # Standalone pickers retain their initial root until the first load.
    result.xRootPath = rootPath

proc rootPath*(panel: QuickOpenPanel): string =
  if panel.isNil: "" else: panel.xRootPath

proc rootPaths*(panel: QuickOpenPanel): seq[string] =
  ## Return the indexed folders in browser order.
  if not panel.isNil:
    result = panel.xRootPaths

proc projectFiles*(panel: QuickOpenPanel): seq[string] =
  if not panel.isNil:
    result = panel.xProjectFiles

proc filteredFiles*(panel: QuickOpenPanel): seq[string] =
  if not panel.isNil:
    result = panel.xFilteredFiles

proc highlightedIndex*(panel: QuickOpenPanel): int =
  if panel.isNil: -1 else: panel.xHighlightedIndex

proc isOpen*(panel: QuickOpenPanel): bool =
  not panel.isNil and not panel.hidden()

proc isLoading*(panel: QuickOpenPanel): bool =
  ## Return whether the picker is indexing its current project roots.
  not panel.isNil and panel.xLoading

proc waitForProjectFiles*(panel: QuickOpenPanel, timeoutMilliseconds = 10_000): bool =
  ## Deliver worker results until project indexing finishes in tests or tools.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while panel.isLoading() and getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    sleep(1)
  not panel.isLoading()

proc reloadProjectFiles*(panel: QuickOpenPanel, rootPaths: openArray[string]) =
  ## Index all roots, preserving distinct names and deduplicating overlapping files.
  if panel.isNil:
    return
  panel.xWorkspaceFiles.reload(rootPaths)

proc reloadProjectFiles*(panel: QuickOpenPanel, rootPath = "") =
  ## Refresh a single root, or the current roots when no argument is supplied.
  if not panel.isNil:
    if rootPath.len > 0:
      panel.reloadProjectFiles([rootPath])
    elif panel.xRootPaths.len > 0:
      panel.reloadProjectFiles(panel.xRootPaths)
    else:
      panel.reloadProjectFiles([panel.xRootPath])

proc startPresentationAnimation(panel: QuickOpenPanel, window: nimkit.Window) =
  if panel.isNil or window.isNil:
    return
  panel.stopPresentationAnimation()
  let parent = panel.superview()
  if parent.isNil:
    return

  parent.layoutSubtreeIfNeeded()
  let
    restingFrame = panel.frame()
    topEdge = parent.bounds().origin.y
    startOffset = topEdge - restingFrame.origin.y - restingFrame.size.height
  if restingFrame.size.height <= 0.0'f32 or abs(startOffset) <= 0.001'f32:
    return

  panel.presentationOffset = startOffset
  parent.layoutSubtreeIfNeeded()
  let animation = nimkit.newPropertyAnimation[float32](
    DynamicAgent(panel),
    `presentationOffset=`(),
    startOffset,
    0.0'f32,
    duration = nimkit.ms(QuickOpenPresentationDurationMilliseconds),
  )
  animation.timing = nimkit.easeOutTiming()
  panel.xPresentationAnimation = nimkit.Animation(animation)
  if not window.startAnimation(panel.xPresentationAnimation):
    panel.presentationOffset = 0.0'f32
    parent.layoutSubtreeIfNeeded()
    panel.xPresentationAnimation = nil

proc present*(
    panel: QuickOpenPanel,
    window: nimkit.Window,
    rootPaths: openArray[string],
    onOpen: QuickOpenHandler,
): bool {.discardable.} =
  ## Show the picker, focus its query, and preserve the previous responder.
  if panel.isNil or window.isNil:
    return
  panel.xOnOpen = onOpen
  if panel.isOpen():
    if @rootPaths != panel.xRootPaths:
      panel.beginProjectFileLoad(rootPaths)
    return window.makeFirstResponder(panel.queryField)

  panel.queryField.text = ""
  panel.hidden = false
  panel.beginProjectFileLoad(rootPaths)
  panel.needsDisplay = true
  # Focus creates the field editor immediately; lay out the newly shown panel
  # first so the editor and focus ring start at the query field's full width.
  let parent = panel.superview()
  if not parent.isNil:
    parent.layoutSubtreeIfNeeded()
  var weakPanel: BackRef[QuickOpenPanel]
  weakPanel.target = panel
  window.beginTransientSession(
    owner = nimkit.Responder(panel),
    onDismiss = proc(reason: nimkit.DismissReason) =
      discard reason
      if not weakPanel.isNil:
        weakPanel{}.finishDismiss()
    ,
  )
  result = window.makeFirstResponder(panel.queryField)
  if not result:
    discard window.endTransientSession()
    panel.finishDismiss()
  else:
    panel.startPresentationAnimation(window)

proc present*(
    panel: QuickOpenPanel,
    window: nimkit.Window,
    rootPath: string,
    onOpen: QuickOpenHandler,
): bool {.discardable.} =
  ## Show a picker for one folder.
  panel.present(window, [rootPath], onOpen)
