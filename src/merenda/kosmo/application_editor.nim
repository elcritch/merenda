# Kosmo editor views, Markdown controls, and pane presentation.

import std/algorithm

import ./markdownpreviewbudget

const DefaultMarkdownPreviewByteBudget = 128 * 1024 * 1024

proc updateActivePaneIndicator(group: KosmoEditorGroup, active: bool) =
  if group.isNil or group.pane.isNil:
    return
  if active:
    group.pane.documentTabs.removeStyleClass(KosmoInactivePaneStyleClass)
  else:
    group.pane.documentTabs.addStyleClass(KosmoInactivePaneStyleClass)
  if not group.pane.activeIndicator.isNil:
    group.pane.activeIndicator.hidden = not active

func activeGroup(controller: KosmoDockController): KosmoEditorGroup =
  controller.xActiveGroup

proc `activeGroup=`(controller: KosmoDockController, group: KosmoEditorGroup) =
  if controller.xActiveGroup == group:
    return
  controller.xActiveGroup = group
  if not group.isNil:
    for host in controller.hosts:
      if host.workspace == group.workspace:
        host.activeGroup = group
  for candidate in controller.groups:
    candidate.updateActivePaneIndicator(
      candidate == group and not controller.xSidebarFocused
    )

proc `sidebarFocused=`(controller: KosmoDockController, focused: bool) =
  if controller.isNil or controller.xSidebarFocused == focused:
    return
  controller.xSidebarFocused = focused
  if not focused:
    return
  for group in controller.groups:
    group.updateActivePaneIndicator(false)

proc showFileExplorer*(frontend: KosmoApplication): bool {.discardable.}
proc revealActiveFile*(frontend: KosmoApplication): bool {.discardable.}
proc showFindInFiles*(
  frontend: KosmoApplication, replacing = false
): bool {.discardable.}

func hasFileBrowser*(frontend: KosmoApplication): bool
proc showQuickOpen*(frontend: KosmoApplication): bool {.discardable.}
proc showGitDiff*(frontend: KosmoApplication, path = ""): bool {.discardable.}
proc showGitHub*(frontend: KosmoApplication, path = ""): bool {.discardable.}
proc showAgentSessions*(frontend: KosmoApplication, path = ""): bool {.discardable.}
proc newEditorTab*(frontend: KosmoApplication): bool {.discardable.}
proc newTerminal*(frontend: KosmoApplication): bool {.discardable.}
proc openTerminalCommand*(
  frontend: KosmoApplication, directory, command: string
): bool {.discardable.}

proc showTerminal*(frontend: KosmoApplication): bool {.discardable.}
proc showSettings*(frontend: KosmoApplication): bool {.discardable.}
proc applyInterfaceAppearance(frontend: KosmoApplication, window: nimkit.Window)
proc openPath*(frontend: KosmoApplication, path: string): bool {.discardable.}
proc show*(frontend: KosmoApplication)
proc close*(frontend: KosmoApplication)
proc requestQuit*(frontend: KosmoApplication)
proc reviewWindowClose(
  controller: KosmoDockController,
  window: nimkit.Window,
  savePanel: nimkit.SavePanel = nil,
): bool

proc setEditorInputPolicy*(frontend: KosmoApplication, policy: KosmoEditorInputPolicy)
proc setForceInputMode*(frontend: KosmoApplication, enabled: bool)
proc syncKeyModeChoices(controller: KosmoDockController)
proc activateGroup(controller: KosmoDockController, view: KosmoEditorView)
proc focusPanel(controller: KosmoDockController, panelNumber: int): bool
proc focusToolToolbar(controller: KosmoDockController): bool
proc showHintMode(
  controller: KosmoDockController, kind: KosmoHintKind, action: KosmoHintAction
): bool

proc focusGroup(controller: KosmoDockController, group: KosmoEditorGroup): bool
proc focusFromSidebar(controller: KosmoDockController): bool
proc preferredPaneResponder(group: KosmoEditorGroup): nimkit.Responder
proc spatialNeighborGroup(
  controller: KosmoDockController, source: KosmoEditorGroup, direction: KosmoPaneCommand
): KosmoEditorGroup

proc focusPaneTabStrip(controller: KosmoDockController, group: KosmoEditorGroup): bool
proc openHelpDocument(view: KosmoEditorView): bool
proc openConfigDocument(view: KosmoEditorView): bool
proc openRecoveryDocument(view: KosmoEditorView): bool
proc showOutputDocument(view: KosmoEditorView, text: string, keepFocus: bool): bool
proc handleHostCommand(view: KosmoEditorView, command: KosmoHostCommand): bool
proc activatePaneTab(
  controller: KosmoDockController,
  group: KosmoEditorGroup,
  identifier: string,
  focus = true,
)

proc groupForView(
  controller: KosmoDockController, view: KosmoEditorView
): KosmoEditorGroup

proc chooseFile(frontend: KosmoApplication)
proc chooseFile(manager: KosmoWindowManager)
proc chooseProject(manager: KosmoWindowManager)
func isEditingAction(action: string): bool

proc splitCurrentPaneTab(
  controller: KosmoDockController,
  source: KosmoEditorGroup,
  position: nimkit.DockPosition,
): bool

proc duplicatePaneTab(
  controller: KosmoDockController,
  source: KosmoEditorGroup,
  identifier: string,
  position: nimkit.DockPosition,
): bool

proc performPaneCommand(
  controller: KosmoDockController, source: KosmoEditorGroup, command: KosmoPaneCommand
): bool

func tabIdentifier(id: KosmoBufferId): string =
  KosmoTabIdentifierPrefix & $id

proc parseTabIdentifier(identifier: string, id: var KosmoBufferId): bool =
  if not identifier.startsWith(KosmoTabIdentifierPrefix):
    return
  try:
    id = KosmoBufferId(parseInt(identifier[KosmoTabIdentifierPrefix.len .. ^1]))
    return true
  except ValueError:
    discard

func isMarkdownFilePath*(path: string): bool =
  ## Return whether `path` uses a conventional Markdown-family extension.
  splitFile(path).ext.toLowerAscii() in
    [".md", ".markdown", ".mdown", ".mkd", ".mkdn", ".mdwn", ".mdtxt", ".mdtext"]

func diagramPreviewLanguage(path: string): string =
  case path.splitFile.ext.toLowerAscii()
  of ".svg": "svg"
  of ".mmd", ".mermaid": "mermaid"
  else: ""

func isPreviewableTab(tab: KosmoTab): bool =
  tab.filePath.isSome and (
    tab.filePath.get.isMarkdownFilePath() or
    tab.filePath.get.diagramPreviewLanguage().len > 0
  )

func markdownPreviewSource(source: sink string, language: string): string =
  if language.len == 0:
    return source
  var longest, run = 0
  for character in source:
    if character == '`':
      inc run
      longest = max(longest, run)
    else:
      run = 0
  let fence = '`'.repeat(max(3, longest + 1))
  fence & language & "\n" & source & "\n" & fence & "\n"

func markdownMode*(view: KosmoEditorView, id: KosmoBufferId): KosmoMarkdownMode =
  ## Return the pane-local source or preview mode for a buffer.
  if not view.isNil and id in view.markdownSyntaxBufferIds: kmmSyntax else: kmmPreview

proc readerColorMode(
  controls: KosmoMarkdownControls, target: KosmoThemeTarget
): KosmoMarkdownColorMode

proc markdownColorMode*(controls: KosmoMarkdownControls): KosmoMarkdownColorMode =
  ## Return the pane-local Markdown preview color mode.
  controls.readerColorMode(KosmoThemeTarget.Markdown)

func markdownFontSize*(controls: KosmoMarkdownControls): float32 =
  ## Return the pane-local Markdown preview base font size.
  if controls.isNil: KosmoMarkdownDefaultFontSize else: controls.xFontSize

proc syncMarkdownColorButton(controls: KosmoMarkdownControls) =
  if controls.isNil or controls.colorModeButton.isNil:
    return
  controls.colorModeButton.title =
    if controls.markdownColorMode == kmcmLight: "Dark" else: "Light"
  controls.colorModeButton.accessibilityLabel =
    if controls.markdownColorMode == kmcmLight:
      "Use dark Markdown preview"
    else:
      "Use light Markdown preview"
  controls.colorModeButton.toolTip = controls.colorModeButton.accessibilityLabel()

func markdownColorMode(appearance: nimkit.Appearance): KosmoMarkdownColorMode =
  let
    context = nimkit.controlStyle(nimkit.srView)
    fallback = appearance.resolveColor(
      context, nimkit.StyleBackgroundColor, nimkit.color(1.0, 1.0, 1.0, 1.0)
    )
    background = appearance
      .resolveFill(context, nimkit.fill(fallback), nimkit.StyleBackgroundFill)
      .centerColor()
    luminance =
      0.2126'f32 * background.r + 0.7152'f32 * background.g + 0.0722'f32 * background.b
  if luminance < 0.5'f32: kmcmDark else: kmcmLight

proc configuredReaderTheme(
    controls: KosmoMarkdownControls, target: KosmoThemeTarget
): ContentTheme =
  if not controls.isNil and not controls.editorView.isNil:
    let view = controls.editorView.target
    if not view.tabsDelegate.isNil and not view.tabsDelegate.dockController.isNil:
      let controller = view.tabsDelegate.dockController[]
      if not controller.frontend.isNil:
        result = controller.frontend[].xRichTextThemes[target]

proc configuredJustifyMarkdown(controls: KosmoMarkdownControls): bool =
  if not controls.isNil and not controls.editorView.isNil:
    let view = controls.editorView.target
    if not view.tabsDelegate.isNil and not view.tabsDelegate.dockController.isNil:
      let controller = view.tabsDelegate.dockController[]
      if not controller.frontend.isNil:
        result = controller.frontend[].xJustifyMarkdown

func readerColorMode(background: nimkit.Color): KosmoMarkdownColorMode =
  let luminance =
    0.2126'f32 * background.r + 0.7152'f32 * background.g + 0.0722'f32 * background.b
  if luminance < 0.5'f32: kmcmDark else: kmcmLight

proc configuredReaderColorMode(
    controls: KosmoMarkdownControls, target: KosmoThemeTarget
): KosmoMarkdownColorMode =
  if controls.isNil:
    return kmcmLight
  let theme = controls.configuredReaderTheme(target)
  if theme.identifier.len > 0:
    return theme.palette.background.toColor().readerColorMode()
  controls.effectiveAppearance().markdownColorMode()

proc readerColorMode(
    controls: KosmoMarkdownControls, target: KosmoThemeTarget
): KosmoMarkdownColorMode =
  if controls.isNil:
    return kmcmLight
  case controls.xColorPreferences[target]
  of krcFollowTheme:
    controls.configuredReaderColorMode(target)
  of krcLight:
    kmcmLight
  of krcDark:
    kmcmDark

proc applyDarkMarkdownSyntaxColors(style: var nimkit.MarkdownStyle) =
  for tokenClass in nimkit.SyntaxTokenClass:
    style.syntaxTokenColors[tokenClass] = style.codeColor
  style.syntaxTokenColors[nimkit.stcKeyword] = nimkit.color(0.80, 0.65, 0.96, 1.0)
  style.syntaxTokenColors[nimkit.stcIdentifier] = nimkit.color(0.54, 0.71, 0.98, 1.0)
  style.syntaxTokenColors[nimkit.stcString] = nimkit.color(0.65, 0.89, 0.63, 1.0)
  style.syntaxTokenColors[nimkit.stcNumber] = nimkit.color(0.98, 0.70, 0.53, 1.0)
  style.syntaxTokenColors[nimkit.stcComment] = style.mutedColor
  style.syntaxTokenColors[nimkit.stcOperator] = nimkit.color(0.54, 0.71, 0.98, 1.0)
  style.syntaxTokenColors[nimkit.stcPunctuation] = nimkit.color(0.58, 0.60, 0.70, 1.0)
  style.syntaxTokenColors[nimkit.stcPreprocessor] = nimkit.color(0.80, 0.65, 0.96, 1.0)

proc markdownPresentationStyle*(
    controls: KosmoMarkdownControls, target = KosmoThemeTarget.Markdown
): nimkit.MarkdownStyle =
  result = nimkit.initMarkdownStyle()
  let colorMode = controls.readerColorMode(target)
  if colorMode == kmcmDark:
    result.backgroundColor = nimkit.color(0.055, 0.065, 0.085, 1.0)
    result.textColor = nimkit.color(0.84, 0.86, 0.90, 1.0)
    result.headingColor = nimkit.color(0.96, 0.97, 0.99, 1.0)
    result.strongColor = nimkit.color(0.96, 0.97, 0.99, 1.0)
    result.emphasisColor = nimkit.color(0.80, 0.65, 0.96, 1.0)
    result.linkColor = nimkit.color(0.40, 0.69, 0.98, 1.0)
    result.codeColor = nimkit.color(0.96, 0.53, 0.64, 1.0)
    result.quoteColor = nimkit.color(0.67, 0.72, 0.82, 1.0)
    result.mutedColor = nimkit.color(0.56, 0.61, 0.70, 1.0)
    result.ruleColor = nimkit.color(0.35, 0.40, 0.49, 1.0)
    result.codeBlockStyle.backgroundColor =
      nimkit.codeBlockShade(result.backgroundColor, result.textColor)
    result.codeBlockStyle.outlineColor = nimkit.color(0.28, 0.33, 0.42, 1.0)
    result.applyDarkMarkdownSyntaxColors()

  if not controls.isNil and controls.xColorPreferences[target] == krcFollowTheme:
    let theme = controls.configuredReaderTheme(target)
    if theme.identifier.len > 0:
      result.applyContentTheme(theme)

  let
    fontSize = if controls.isNil: KosmoMarkdownDefaultFontSize else: controls.xFontSize
    scale = fontSize / KosmoMarkdownDefaultFontSize
  result.bodyFontSize = fontSize
  result.justifiesParagraphs = controls.configuredJustifyMarkdown()
  if not controls.isNil:
    let
      appearance = controls.effectiveAppearance()
      interfaceFaces = appearance.fontFaces(nimkit.frUI)
      monospaceFaces = appearance.fontFaces(nimkit.frMonospace)
    result.bodyFontName = appearance.fontName(nimkit.frUI)
    result.bodyFontFace = interfaceFaces.regular
    result.emphasisFontName = result.bodyFontName
    result.emphasisFontFace = interfaceFaces.italic
    result.strongFontName = result.bodyFontName
    result.strongFontFace = interfaceFaces.bold
    result.codeFontName = appearance.fontName(nimkit.frMonospace)
    result.codeFontFace = monospaceFaces.regular
    result.emphasisCodeFontName = result.codeFontName
    result.emphasisCodeFontFace =
      if monospaceFaces.italic.file.path.len > 0:
        monospaceFaces.italic
      else:
        monospaceFaces.regular
    result.strongCodeFontName = result.codeFontName
    result.strongCodeFontFace =
      if monospaceFaces.bold.file.path.len > 0:
        monospaceFaces.bold
      else:
        monospaceFaces.regular
  for size in result.headingFontSizes.mitems:
    size *= scale

proc syncMarkdownControls(
    pane: KosmoEditorPane, visible: bool, mode = kmmPreview, sourceName = "Markdown"
) =
  if pane.isNil or pane.markdownControls.isNil:
    return
  let controls = pane.markdownControls
  controls.hidden = not visible
  if not visible:
    return
  controls.modeButton.title =
    if mode == kmmPreview:
      "</>"
    elif sourceName == "Markdown":
      "MD"
    else:
      "View"
  controls.modeButton.accessibilityLabel =
    if mode == kmmPreview:
      "Edit " & sourceName & " source"
    else:
      "Preview " & sourceName
  controls.modeButton.toolTip = controls.modeButton.accessibilityLabel()
  controls.syncMarkdownColorButton()
  controls.decreaseFontButton.enabled =
    controls.xFontSize > KosmoMarkdownMinimumFontSize
  controls.increaseFontButton.enabled =
    controls.xFontSize < KosmoMarkdownMaximumFontSize

proc forgetMarkdownMode(view: KosmoEditorView, id: KosmoBufferId) =
  let index = view.markdownSyntaxBufferIds.find(id)
  if index >= 0:
    view.markdownSyntaxBufferIds.delete(index)

proc documentIndex(group: KosmoEditorGroup, identifier: string): int =
  if group.isNil:
    return -1
  for index, document in group.documents:
    if document.identifier == identifier:
      return index
  -1

proc documentForIdentifier(
    group: KosmoEditorGroup, identifier: string
): KosmoPaneDocument =
  let index = group.documentIndex(identifier)
  if index >= 0:
    result = group.documents[index]

proc scheduleMarkdownPreviewReconcile(controller: KosmoDockController)
proc reconcileMarkdownPreviews(controller: KosmoDockController)

proc markdownCacheDidChange(watch: KosmoMarkdownCacheWatch) {.slot.} =
  let controller = watch.controller.target
  if not controller.isNil:
    controller.scheduleMarkdownPreviewReconcile()

proc newMarkdownCacheWatch(controller: KosmoDockController): KosmoMarkdownCacheWatch =
  result = KosmoMarkdownCacheWatch()
  result.controller.set(controller, controller.backRefs)

proc watchMarkdownPreview(controller: KosmoDockController, view: KosmoMarkdownView) =
  if controller.isNil or view.isNil or not view.previewWatch.isNil:
    return
  view.previewWatch = controller.newMarkdownCacheWatch()
  view.connect(
    nimkit.markdownRetainedCostDidChange, view.previewWatch, markdownCacheDidChange
  )

proc unwatchMarkdownPreview(view: KosmoMarkdownView) =
  if not view.isNil and not view.previewWatch.isNil:
    view.disconnect(
      nimkit.markdownRetainedCostDidChange, view.previewWatch, markdownCacheDidChange
    )
    view.previewWatch = nil

proc scheduleMarkdownPreviewReconcile(controller: KosmoDockController) =
  if controller.isNil or controller.markdownCacheClosed or
      controller.markdownReconcileScheduled:
    return
  controller.markdownReconcileScheduled = true
  var owner: BackRef[KosmoDockController]
  owner.set(controller, controller.backRefs)
  scheduleMainThreadWork do() -> bool:
    let controller = owner.target
    if not controller.isNil:
      controller.markdownReconcileScheduled = false
      if not controller.markdownCacheClosed:
        controller.reconcileMarkdownPreviews()
    false

proc markdownPreviewByteBudget*(frontend: KosmoApplication): Natural =
  ## Soft budget for known Markdown preview payloads across this controller.
  ## Visible previews are pinned; unmeasured native/font resources and pending
  ## work can make total process memory exceed this estimate.
  if frontend.isNil or frontend.dockController.isNil:
    DefaultMarkdownPreviewByteBudget
  else:
    frontend.dockController.markdownPreviewByteBudget

proc `markdownPreviewByteBudget=`*(frontend: KosmoApplication, bytes: Natural) =
  ## Update the soft retained-payload budget and schedule cache reconciliation.
  if frontend.isNil or frontend.dockController.isNil:
    return
  let controller = frontend.dockController
  if controller.markdownPreviewByteBudget != bytes:
    controller.markdownPreviewByteBudget = bytes
    controller.scheduleMarkdownPreviewReconcile()

proc isMarkdownPreviewWorkPending*(frontend: KosmoApplication): bool =
  ## Report tracked preview work in this live controller without starting work.
  ## This does not report process-wide workers or native resources. After close,
  ## the controller releases its tracking records, so it is not a shutdown query.
  if frontend.isNil or frontend.dockController.isNil:
    return
  let controller = frontend.dockController
  if controller.markdownCacheClosed:
    return
  if controller.markdownReconcileScheduled:
    return true
  for group in controller.groups:
    if not group.pane.isNil:
      for preview in group.pane.markdownPreviews:
        let view = preview.view
        if view.isMarkdownParsing() or view.isMarkdownRendering() or
            view.isMarkdownLayoutPending():
          return true
  for item in controller.markdownOwners:
    if item.owner.markdownOwnerRetention().pending:
      return true
  for retirement in controller.markdownRetirements:
    if retirement.receipt.isMarkdownRetirementPending():
      return true

when defined(markdownPreviewProbe):
  proc markdownPreviewCount*(pane: KosmoEditorPane): int =
    ## Report cached view count for the allocation benchmark.
    if not pane.isNil: pane.markdownPreviews.len else: 0

proc suspendMarkdownPreview(
    controller: KosmoDockController, view: KosmoMarkdownView
): nimkit.MarkdownViewState =
  var receipt: nimkit.MarkdownRetirement
  result = view.suspendMarkdown(receipt)
  if not controller.isNil and not controller.markdownCacheClosed and
      receipt.isMarkdownRetirementPending():
    let watch = controller.newMarkdownCacheWatch()
    receipt.connect(nimkit.markdownRetirementDidChange, watch, markdownCacheDidChange)
    controller.markdownRetirements.add KosmoMarkdownRetirement(
      receipt: receipt, watch: watch
    )

proc releaseCompletedMarkdownRetirements(controller: KosmoDockController) =
  var index = controller.markdownRetirements.high
  while index >= 0:
    let retirement = controller.markdownRetirements[index]
    if not retirement.receipt.isMarkdownRetirementPending():
      retirement.receipt.disconnect(
        nimkit.markdownRetirementDidChange, retirement.watch, markdownCacheDidChange
      )
      controller.markdownRetirements.delete(index)
    dec index

proc markdownViewForBuffer(pane: KosmoEditorPane, id: KosmoBufferId): KosmoMarkdownView

proc markdownStateIndex(pane: KosmoEditorPane, id: KosmoBufferId): int =
  for index in 0 ..< pane.markdownPreviewStates.len:
    if pane.markdownPreviewStates[index].bufferId == id:
      return index
  -1

proc forgetMarkdownPreviewState(pane: KosmoEditorPane, id: KosmoBufferId) =
  let index = pane.markdownStateIndex(id)
  if index >= 0:
    pane.markdownPreviewStates.delete(index)

proc retireMarkdownPreview(
    pane: KosmoEditorPane, controller: KosmoDockController, view: KosmoMarkdownView
): nimkit.MarkdownViewState =
  # Public suspension signals may synchronously select another tab. Keep the
  # retiring view out of reuse until suspension has completely returned.
  pane.markdownRetiringViews.add view
  view.unwatchMarkdownPreview()
  try:
    result = controller.suspendMarkdownPreview(view)
  finally:
    let index = pane.markdownRetiringViews.find(view)
    if index >= 0:
      pane.markdownRetiringViews.delete(index)

proc removeMarkdownPreview(pane: KosmoEditorPane, id: KosmoBufferId) =
  if pane.isNil:
    return
  pane.forgetMarkdownPreviewState(id)
  for index, preview in pane.markdownPreviews:
    if preview.bufferId == id:
      let retiringView = preview.view
      let controller =
        if retiringView.previewWatch.isNil:
          nil
        else:
          retiringView.previewWatch.controller.target
      pane.markdownPreviews.delete(index)
      discard pane.retireMarkdownPreview(controller, retiringView)
      if not controller.isNil:
        controller.scheduleMarkdownPreviewReconcile()
      return

proc evictMarkdownPreview(
    pane: KosmoEditorPane,
    id: KosmoBufferId,
    expectedView: KosmoMarkdownView,
    expectedVersion: Option[int],
    expectedGrammarRevision: uint64,
) =
  if pane.isNil:
    return
  for index, preview in pane.markdownPreviews:
    if preview.bufferId == id and preview.view == expectedView and
        preview.contentVersion == expectedVersion and
        preview.grammarRevision == expectedGrammarRevision and
        pane.contentView != nimkit.View(preview.view):
      let
        retiringView = preview.view
        contentVersion = preview.contentVersion
      let controller =
        if retiringView.previewWatch.isNil:
          nil
        else:
          retiringView.previewWatch.controller.target
      pane.markdownPreviews.delete(index)
      var saved = KosmoMarkdownPreviewState(
        bufferId: id,
        contentVersion: contentVersion,
        state: pane.retireMarkdownPreview(controller, retiringView),
      )
      # A synchronous signal handler may have closed the tab or opened a new
      # preview for it while the old view was being suspended.
      var replacement = false
      for current in pane.markdownPreviews:
        if current.bufferId == id:
          replacement = true
          break
      if not replacement and not controller.isNil and not controller.markdownCacheClosed and
          not pane.dockGroup.isNil and id.tabIdentifier in pane.dockGroup[].tabOrder:
        pane.forgetMarkdownPreviewState(id)
        pane.markdownPreviewStates.add move(saved)
      return

proc pruneMarkdownPreviews(pane: KosmoEditorPane, tabs: openArray[KosmoTab]) =
  if pane.isNil:
    return
  var index = pane.markdownPreviews.high
  while index >= 0:
    index = min(index, pane.markdownPreviews.high)
    if index < 0:
      break
    var retained = false
    for tab in tabs:
      if tab.id == pane.markdownPreviews[index].bufferId:
        retained = true
        break
    if not retained:
      pane.removeMarkdownPreview(pane.markdownPreviews[index].bufferId)
    dec index
  index = pane.markdownPreviewStates.high
  while index >= 0:
    var retained = false
    for tab in tabs:
      if tab.id == pane.markdownPreviewStates[index].bufferId:
        retained = true
        break
    if not retained:
      pane.markdownPreviewStates.delete(index)
    dec index

proc clearMarkdownPreviews(pane: KosmoEditorPane) =
  if pane.isNil:
    return
  let previews = move(pane.markdownPreviews)
  pane.markdownPreviewStates.setLen(0)
  for preview in previews:
    let controller =
      if preview.view.previewWatch.isNil:
        nil
      else:
        preview.view.previewWatch.controller.target
    discard pane.retireMarkdownPreview(controller, preview.view)
    if not controller.isNil:
      controller.scheduleMarkdownPreviewReconcile()

proc releaseUnusedMarkdownOwners(controller: KosmoDockController) =
  var index = controller.markdownOwners.high
  while index >= 0:
    let item = controller.markdownOwners[index]
    let retention = item.owner.markdownOwnerRetention()
    var used = false
    for group in controller.groups:
      if not group.pane.isNil:
        for preview in group.pane.markdownPreviews:
          if preview.ownerId == retention.ownerId:
            used = true
            break
      if used:
        break
    if not used and not retention.pending:
      item.owner.disconnect(
        nimkit.markdownOwnerRetentionDidChange, item.watch, markdownCacheDidChange
      )
      controller.markdownOwners.delete(index)
    dec index

proc reconcileMarkdownPreviews(controller: KosmoDockController) =
  if controller.isNil or controller.markdownCacheClosed:
    return
  for group in controller.groups:
    if not group.pane.isNil:
      for preview in group.pane.markdownPreviews.mitems:
        preview.retainedCost = preview.view.retainedMarkdownCost()
        preview.ownerId = preview.retainedCost.ownerId
  controller.releaseUnusedMarkdownOwners()
  controller.releaseCompletedMarkdownRetirements()
  var
    entries: seq[MarkdownPreviewBudgetEntry]
    previews: seq[
      tuple[
        pane: KosmoEditorPane,
        id: KosmoBufferId,
        view: KosmoMarkdownView,
        version: Option[int],
        grammarRevision: uint64,
      ]
    ]
  for paneIndex, group in controller.groups:
    let pane = group.pane
    if not pane.isNil:
      for preview in pane.markdownPreviews:
        let cost = preview.retainedCost
        entries.add MarkdownPreviewBudgetEntry(
          paneId: uint64(paneIndex),
          lastUsed: preview.lastUsed,
          pinned: pane.contentView == nimkit.View(preview.view),
          ownerId: cost.ownerId,
          ownerBytes: cost.ownerBytes,
          viewBytes: cost.viewBytes,
          ownerIncomplete: cost.ownerIncomplete,
          viewIncomplete: cost.viewIncomplete,
        )
        previews.add (
          pane, preview.bufferId, preview.view, preview.contentVersion,
          preview.grammarRevision,
        )
      for index in 0 ..< pane.markdownPreviewStates.len:
        let state {.cursor.} = pane.markdownPreviewStates[index]
        let cost = state.state.retainedMarkdownViewStateCost()
        entries.add MarkdownPreviewBudgetEntry(
          kind: mpbkSavedState, viewBytes: cost.bytes, viewIncomplete: cost.incomplete
        )
        previews.add (nil, default(KosmoBufferId), nil, none(int), 0'u64)
  for item in controller.markdownOwners:
    let retention = item.owner.markdownOwnerRetention()
    if retention.pending:
      entries.add MarkdownPreviewBudgetEntry(
        kind: mpbkPendingOwner,
        ownerId: retention.ownerId,
        ownerBytes: retention.bytes,
        ownerIncomplete: retention.incomplete,
      )
      previews.add (nil, default(KosmoBufferId), nil, none(int), 0'u64)
  for retirement in controller.markdownRetirements:
    let cost = retirement.receipt.retainedMarkdownRetirementCost()
    entries.add MarkdownPreviewBudgetEntry(
      kind: mpbkRetiredView, viewBytes: cost.bytes, viewIncomplete: cost.incomplete
    )
    previews.add (nil, default(KosmoBufferId), nil, none(int), 0'u64)
  let decision = markdownPreviewEvictions(
    entries,
    uint64(controller.markdownPreviewByteBudget),
    KosmoMarkdownPreviewCacheLimit,
  )
  for index in decision.victims:
    let victim = previews[index]
    if not victim.pane.isNil and victim.pane.contentView != nimkit.View(victim.view):
      victim.pane.evictMarkdownPreview(
        victim.id, victim.view, victim.version, victim.grammarRevision
      )
  controller.releaseUnusedMarkdownOwners()
  controller.releaseCompletedMarkdownRetirements()

proc closeMarkdownPreviewCache(controller: KosmoDockController) =
  if controller.isNil or controller.markdownCacheClosed:
    return
  controller.markdownCacheClosed = true
  for group in controller.groups:
    group.pane.clearMarkdownPreviews()
  for item in controller.markdownOwners:
    item.owner.disconnect(
      nimkit.markdownOwnerRetentionDidChange, item.watch, markdownCacheDidChange
    )
  controller.markdownOwners.setLen(0)
  for retirement in controller.markdownRetirements:
    retirement.receipt.disconnect(
      nimkit.markdownRetirementDidChange, retirement.watch, markdownCacheDidChange
    )
  controller.markdownRetirements.setLen(0)

proc sharedMarkdownOwner(
    controller: KosmoDockController,
    view: KosmoMarkdownView,
    id: KosmoBufferId,
    version: int,
    language: string,
): nimkit.MarkdownDocumentOwner =
  if controller.isNil or controller.markdownCacheClosed or
      view.syntaxHighlighter() !=
      nimkit.SyntaxHighlighter(nimkit.matterSyntaxHighlighter):
    return
  let revision = controller.editor.viewerGrammarRevision()
  for item in controller.markdownOwners:
    if item.bufferId == id and item.contentVersion == version and
        item.grammarRevision == revision and view.canAdoptMarkdownDocument(item.owner):
      return item.owner
  var source = controller.editor.bufferText(id)
  if source.isNone:
    return
  var grammars = controller.editor.viewerGrammarSources()
  try:
    result = nimkit.newMarkdownDocumentOwner(
      markdownPreviewSource(move(source.get()), language),
      view.markdownConfig(),
      move(grammars),
    )
    if not view.canAdoptMarkdownDocument(result):
      result = nil
      return
    let watch = controller.newMarkdownCacheWatch()
    result.connect(
      nimkit.markdownOwnerRetentionDidChange, watch, markdownCacheDidChange
    )
    controller.markdownOwners.add KosmoMarkdownOwner(
      bufferId: id,
      contentVersion: version,
      grammarRevision: revision,
      owner: result,
      watch: watch,
    )
  except ValueError:
    # Custom parser configurations keep their per-view behavior.
    result = nil

func documents*(group: KosmoEditorGroup): lent seq[KosmoPaneDocument] =
  ## Return the non-Moe documents currently owned by this pane group.
  group.documents

proc setContentView(pane: KosmoEditorPane, contentView: nimkit.View)

proc selectEditorContent(view: KosmoEditorView, id: KosmoBufferId) =
  if view.dockGroup.isNil:
    return
  let group = view.dockGroup[]
  group.selectedTabIdentifier = id.tabIdentifier
  group.pane.setContentView(view)

proc resolvedEditorFilePath(path, workingDirectory: string): string =
  let basePath =
    if workingDirectory.len > 0:
      absolutePath(workingDirectory)
    else:
      getCurrentDir()
  normalizedPath(absolutePath(path, basePath))

proc statusText(
    status: KosmoStatus, tabs: openArray[KosmoTab], workingDirectory: string
): string =
  var parts: seq[string]
  var activeFilePath: Option[string]
  if status.message.len > 0:
    parts.add status.message
  if status.modeLabel.len > 0:
    parts.add status.modeLabel
  for tab in tabs:
    if tab.active:
      parts.add tab.title
      activeFilePath = tab.filePath
      break
  if status.gitBranch.len > 0:
    var git = "Git: " & status.gitBranch
    if status.gitAdded != 0:
      git.add " +" & $status.gitAdded
    if status.gitModified != 0:
      git.add " ~" & $status.gitModified
    if status.gitDeleted != 0:
      git.add " -" & $status.gitDeleted
    parts.add git
  if activeFilePath.isSome:
    parts.add resolvedEditorFilePath(activeFilePath.get, workingDirectory)
  parts.join("  •  ")

proc visibleTabs(view: KosmoEditorView, tabs: openArray[KosmoTab]): seq[KosmoTab] =
  if not view.usesBufferSubset:
    return @tabs
  if view.editor.mode() in {KosmoEditorMode.Command, KosmoEditorMode.Other}:
    return view.lastTabs
  var visibleIds: seq[KosmoBufferId]
  for id in view.bufferIds:
    for tab in tabs:
      if tab.id == id:
        result.add tab
        visibleIds.add id
        break
  view.bufferIds = visibleIds

proc syncEditorTabOrder(view: KosmoEditorView) =
  let tabs = view.editor.tabs()
  if tabs.len != view.bufferIds.len:
    var
      desiredIds = newSeqOfCap[KosmoBufferId](tabs.len)
      groupIndex = 0
    for tab in tabs:
      if tab.id in view.bufferIds:
        desiredIds.add view.bufferIds[groupIndex]
        inc groupIndex
      else:
        desiredIds.add tab.id
    for index, id in desiredIds:
      discard view.editor.moveTab(id, index.Natural)
  else:
    for index, id in view.bufferIds:
      discard view.editor.moveTab(id, index.Natural)

proc viewStateIndex(view: KosmoEditorView, id: KosmoBufferId): int =
  for index, state in view.viewStates:
    if state.bufferId == some(id):
      return index
  -1

proc saveViewState(view: KosmoEditorView) =
  if not view.usesBufferSubset or view.selectedBufferId.isNone:
    return
  if not view.tabsDelegate.dockController.isNil:
    let owner = view.tabsDelegate.dockController[].projectedEditorView.target
    if owner != view:
      return
  let state = view.editor.captureViewState()
  if state.bufferId != view.selectedBufferId:
    return
  view.searchState = view.editor.captureSearchState()
  let index = view.viewStateIndex(view.selectedBufferId.get)
  if index >= 0:
    view.viewStates[index] = state
  else:
    view.viewStates.add state

proc removeViewState(view: KosmoEditorView, id: KosmoBufferId) =
  let index = view.viewStateIndex(id)
  if index >= 0:
    view.viewStates.delete(index)

proc closeTab(
    view: KosmoEditorView, id: KosmoBufferId, discardChanges = false
): KosmoTabCloseResult =
  result = view.editor.closeTab(id, discardChanges)
  if result.closed:
    view.forgetMarkdownMode(id)
  if result.closed and view.usesBufferSubset:
    let bufferIndex = view.bufferIds.find(id)
    if bufferIndex >= 0:
      view.bufferIds.delete(bufferIndex)
    view.removeViewState(id)
    view.selectedBufferId = none(KosmoBufferId)
  elif not result.closed and not view.statusLabel.isNil:
    view.statusLabel.text = result.message

proc bufferIsVisibleOutside(
    controller: KosmoDockController, source: KosmoEditorGroup, id: KosmoBufferId
): bool =
  for group in controller.groups:
    if group != source and id in group.editorView.bufferIds:
      return true

proc selectVisibleBuffer(view: KosmoEditorView, tabs: openArray[KosmoTab]) =
  if not view.usesBufferSubset or
      view.editor.mode() in {KosmoEditorMode.Command, KosmoEditorMode.Other}:
    return
  let controller = view.tabsDelegate.dockController
  var switchingProjection = false
  if not controller.isNil:
    let owner = controller[].projectedEditorView.target
    switchingProjection = owner != view
    if not owner.isNil and switchingProjection:
      owner.saveViewState()
  view.saveViewState()
  var selectedIsVisible = false
  if view.selectedBufferId.isSome:
    for tab in tabs:
      if tab.id == view.selectedBufferId.get:
        selectedIsVisible = true
        break
  if not selectedIsVisible:
    view.selectedBufferId =
      if tabs.len > 0:
        some(tabs[^1].id)
      else:
        none(KosmoBufferId)
  if view.selectedBufferId.isSome:
    let index = view.viewStateIndex(view.selectedBufferId.get)
    let restored =
      if index >= 0:
        view.editor.restoreViewState(view.viewStates[index], view.renderBuffer)
      else:
        view.editor.selectTab(view.selectedBufferId.get)
    if restored:
      if not controller.isNil:
        if switchingProjection:
          view.editor.restoreSearchState(view.searchState)
        controller[].projectedEditorView.target = view
      if view.searchBufferId != view.selectedBufferId:
        view.searchBufferId = view.selectedBufferId
        if not view.searchBar.isNil and not view.searchBar.hidden():
          view.searchOrigin = view.editor.bufferCursor()
          if view.searchBar.query().len == 0:
            view.editor.clearSearch()
            view.searchBar.hasMatches = false
          else:
            view.searchBar.hasMatches = view.editor.hasSearchMatches(
              view.searchBar.query(),
              regularExpression = view.searchBar.regularExpression,
              caseSensitive = some(view.searchBar.caseSensitive),
            )
          view.searchBar.errorMessage = view.editor.searchError()

proc rememberViewState(
    view: KosmoEditorView, id: KosmoBufferId, state: KosmoEditorViewState
) =
  let index = view.viewStateIndex(id)
  if index >= 0:
    view.viewStates[index] = state
  else:
    view.viewStates.add state

proc adoptActiveBuffer(
    view: KosmoEditorView, state = none(KosmoEditorViewState)
): bool =
  if not view.usesBufferSubset:
    return
  for tab in view.editor.tabs():
    if tab.active:
      if not view.tabsDelegate.dockController.isNil:
        let controller = view.tabsDelegate.dockController[]
        for group in controller.groups:
          if group.editorView != view and tab.id in group.editorView.bufferIds:
            if state.isSome and state.get.bufferId == some(tab.id):
              group.editorView.rememberViewState(tab.id, state.get)
            controller.activatePaneTab(group, tab.id.tabIdentifier)
            return true
      if tab.id notin view.bufferIds:
        view.bufferIds.add tab.id
      if state.isSome and state.get.bufferId == some(tab.id):
        view.rememberViewState(tab.id, state.get)
      view.selectedBufferId = some(tab.id)
      view.selectEditorContent(tab.id)
      view.lastTabs.setLen(0)
      return

proc syncTabs(view: KosmoEditorView, tabs: seq[KosmoTab]) =
  let visibleTabs = view.visibleTabs(tabs)
  if view.documentTabs.isNil:
    return
  var editorModels: seq[nimkit.DocumentTabModel]
  for tab in visibleTabs:
    let styleClasses =
      if tab.temporary:
        @[KosmoPreviewTabStyleClass]
      else:
        @[]
    editorModels.add nimkit.initDocumentTabModel(
      identifier = tab.id.tabIdentifier,
      title = tab.title,
      closeable = true,
      modified = tab.modified,
      styleClasses = styleClasses,
      tooltip = tab.filePath.get(tab.title),
    )
  var
    models = editorModels
    selectedIdentifier = ""
  if not view.dockGroup.isNil:
    let group = view.dockGroup[]
    var currentIdentifiers = newSeqOfCap[string](editorModels.len + group.documents.len)
    for model in editorModels:
      currentIdentifiers.add model.identifier
    for document in group.documents:
      currentIdentifiers.add document.identifier

    var reconciledOrder = newSeqOfCap[string](currentIdentifiers.len)
    for identifier in group.tabOrder:
      if identifier in currentIdentifiers and identifier notin reconciledOrder:
        reconciledOrder.add identifier
    for identifier in currentIdentifiers:
      if identifier notin reconciledOrder:
        reconciledOrder.add identifier
    group.tabOrder = reconciledOrder

    models.setLen(0)
    for identifier in group.tabOrder:
      var found = false
      for model in editorModels:
        if model.identifier == identifier:
          models.add model
          found = true
          break
      if not found:
        let document = group.documentForIdentifier(identifier)
        if not document.isNil:
          models.add document.documentTabModel()
    if group.selectedTabIdentifier in currentIdentifiers:
      selectedIdentifier = group.selectedTabIdentifier
    elif currentIdentifiers.len > 0:
      selectedIdentifier = currentIdentifiers[^1]
      group.selectedTabIdentifier = selectedIdentifier
  elif view.usesBufferSubset and view.selectedBufferId.isSome:
    selectedIdentifier = view.selectedBufferId.get.tabIdentifier
  else:
    for tab in visibleTabs:
      if tab.active:
        selectedIdentifier = tab.id.tabIdentifier
        break

  if visibleTabs == view.lastTabs and models == view.documentTabs.models() and
      selectedIdentifier == view.documentTabs.selectedIdentifier:
    return
  view.syncingTabs = true
  defer:
    view.syncingTabs = false
  view.documentTabs.models = models
  view.documentTabs.selectedIdentifier = selectedIdentifier
  view.lastTabs = visibleTabs

proc isActiveEditorGroup(view: KosmoEditorView): bool =
  if view.tabsDelegate.isNil or view.tabsDelegate.dockController.isNil:
    return true
  let controller = view.tabsDelegate.dockController[]
  controller.activeGroup.isNil or controller.activeGroup.editorView == view

proc clearPointerHover(view: KosmoEditorView) =
  if view.hoverRequestId >= 0:
    view.editor.cancelPointerHover(view.hoverRequestId)
    view.hoverRequestId = -1
  view.hoverDeadline = none(MonoTime)
  view.hoverTarget = none(KosmoHoverTarget)
  view.hoverText.setLen(0)
  let window = view.window()
  if window of nimkit.Window:
    nimkit.Window(window).hideToolTipForView(view)

proc pointerHoverTarget(
    view: KosmoEditorView, point: nimkit.Point
): Option[KosmoHoverTarget] =
  if view.selectedBufferId.isNone:
    return
  var state: KosmoEditorViewState
  let controller =
    if view.tabsDelegate.isNil:
      default(WeakRef[KosmoDockController])
    else:
      view.tabsDelegate.dockController
  if controller.isNil or controller[].projectedEditorView.target == view:
    state = view.editor.captureViewState()
  else:
    let index = view.viewStateIndex(view.selectedBufferId.get)
    if index < 0:
      return
    state = view.viewStates[index]
  if state.bufferId != view.selectedBufferId:
    return
  let position = view.rowColumnAtPoint(point)
  view.editor.hoverTargetAt(state, view.renderBuffer, position.row, position.column)

proc updatePointerHover(view: KosmoEditorView, point: nimkit.Point) =
  let target = view.pointerHoverTarget(point)
  if target != view.hoverTarget:
    view.clearPointerHover()
    view.hoverTarget = target
    if target.isSome:
      view.hoverDeadline = some(getMonoTime() + initDuration(milliseconds = 500))
  view.hoverPoint = point

proc pollPointerHover(view: KosmoEditorView) =
  if view.hoverTarget.isNone:
    return
  if view.pointerHoverTarget(view.hoverPoint) != view.hoverTarget:
    view.clearPointerHover()
    return
  if view.hoverDeadline.isSome and getMonoTime() >= view.hoverDeadline.get:
    view.hoverDeadline = none(MonoTime)
    view.hoverRequestId = view.editor.startPointerHover(view.hoverTarget.get)
  if view.hoverRequestId >= 0:
    let response =
      view.editor.pollPointerHover(view.hoverTarget.get, view.hoverRequestId)
    if response.done:
      view.hoverRequestId = -1
      view.hoverText = response.text
      let window = view.window()
      if view.hoverText.len > 0 and window of nimkit.Window:
        let tooltip = view.effectiveAppearance().resolveTooltipStyle()
        var richText: nimkit.TextStorage
        if response.markdown:
          var style = nimkit.initMarkdownStyle()
          style.textColor = tooltip.text.color
          style.headingColor = tooltip.text.color
          style.strongColor = tooltip.text.color
          style.emphasisColor = tooltip.text.color
          style.codeColor = tooltip.text.color
          style.quoteColor = tooltip.text.color
          style.mutedColor = tooltip.text.color
          style.bodyFontSize = tooltip.text.fontSize
          style.documentInsets = nimkit.insets(0.0)
          if view.effectiveAppearance().markdownColorMode() == kmcmDark:
            style.applyDarkMarkdownSyntaxColors()
          style.syntaxTokenColors[nimkit.stcOther] = tooltip.text.color
          richText = nimkit.markdownTextStorage(view.hoverText, style)
        else:
          richText = nimkit.newTextStorage(
            view.hoverText,
            nimkit.defaultTextAttributes(
              color = tooltip.text.color,
              fontSize = tooltip.text.fontSize,
              fontName = tooltip.text.fontName,
              fontFace = tooltip.text.fontFace,
            ),
          )
        nimkit.Window(window).showToolTipAtPoint(view, view.hoverPoint, richText)

protocol KosmoEditorHoverEvents of nimkit.ResponderEventProtocol:
  method mouseMoved(view: KosmoEditorView, event: nimkit.MouseEvent): bool =
    view.updatePointerHover(event.location)
    false

  method mouseExited(view: KosmoEditorView, event: nimkit.MouseEvent): bool =
    discard event
    view.clearPointerHover()
    false

protocol KosmoEditorHoverToolTip of nimkit.ViewProtocol:
  method toolTipAtPoint(view: KosmoEditorView, point: nimkit.Point): string =
    if view.hoverTarget.isSome and view.pointerHoverTarget(point) == view.hoverTarget:
      return view.hoverText

protocol KosmoEditorHoverLifecycle of nimkit.ViewLifecycleProtocol:
  proc hoverViewWillMoveToWindow(
      view: KosmoEditorView, window: nimkit.Responder
  ) {.slotFor: viewWillMoveToWindow.} =
    discard window
    view.clearPointerHover()

proc refresh*(view: KosmoEditorView)
proc syncPopupMenu(pane: KosmoEditorPane)
proc revealFileSearchMatch(view: KosmoMarkdownView, match: filesearch.FileSearchMatch)

proc shouldDeferInactiveRefresh(view: KosmoEditorView): bool =
  # Forced Input mode has no post-Insert state in which to drain deferred work;
  # Moe re-enters Insert when it switches the active buffer under that policy.
  not view.isActiveEditorGroup() and not view.editor.forceInputMode() and
    view.editor.mode() in {KosmoEditorMode.Insert, KosmoEditorMode.Replace}

proc refreshDeferredEditorGroups(view: KosmoEditorView) =
  if not view.isActiveEditorGroup() or view.tabsDelegate.isNil or
      view.tabsDelegate.dockController.isNil:
    return
  let controller = view.tabsDelegate.dockController[]
  for group in controller.groups:
    if group.editorView != view and group.editorView.inactiveRefreshDeferred:
      group.editorView.refresh()

proc commandBarTextVerticalOffset(bar: KosmoCommandBar): float32 =
  max((bar.bounds().size.height - bar.monoTextMetrics().lineHeight) / 2.0'f32, 0.0'f32)

proc syncCommandBar(view: KosmoEditorView, command: KosmoCommandLine) =
  let bar = view.commandBar
  if bar.isNil:
    return
  let visible = command.visible and view.isActiveEditorGroup()
  bar.hidden = not visible
  if not visible:
    return

  let runes = utf8RunesForText(command.text)
  let
    cursor = command.cursor.clamp(0, runes.len)
    columns = max(runes.len, cursor + 1)
    cursorColor = bar.cursorColor()
  let provider: nimkit.MonoTextRowProvider = proc(
      row: int, builder: var nimkit.MonoTextRowBuilder
  ) =
    for column in 0 ..< columns:
      let text =
        if column < runes.len:
          $runes[column]
        else:
          " "
      builder.addCell(
        text,
        nimkit.initMonoTextCellStyle(
          backgroundColor = cursorColor, hasBackgroundColor = column == cursor
        ),
      )
  bar.replaceGrid(1, columns, provider)

  let metrics = bar.monoTextMetrics()
  if metrics.cellWidth > 0.0'f32:
    let visibleColumns = max(int(floor(bar.bounds().size.width / metrics.cellWidth)), 1)
    let firstColumn = max(cursor - visibleColumns + 1, 0)
    bar.gridOffset = nimkit.initPoint(
      -firstColumn.float32 * metrics.cellWidth, bar.commandBarTextVerticalOffset()
    )

proc setIndexProgressHidden(bar: KosmoStatusBar, hidden: bool) =
  bar.indexProgress.hidden = hidden
  bar.indexSpinner.hidden = hidden
  bar.indexProgressLabel.hidden = hidden

proc syncIndexProgress(
    bar: KosmoStatusBar,
    progress: tuple[active: bool, percentage: int, hundredths: int, entryPoint: string],
) =
  if bar.indexProgress.hidden != not progress.active:
    bar.setIndexProgressHidden(not progress.active)
    if progress.active:
      bar.indexSpinner.startAnimation()
      let animation = nimkit.newPropertyAnimation[float32](
        nimkit.DynamicAgent(bar.indexSpinner),
        nimkit.`animationPhase=`(),
        0.0'f32,
        1.0'f32,
        duration = initDuration(milliseconds = 1000),
      )
      animation.loopCount = -1
      animation.cadence = nimkit.spinnerCadence()
      bar.indexSpinnerAnimation = animation
      if bar.window() of nimkit.Window:
        discard nimkit.Window(bar.window()).startAnimation(animation)
    else:
      bar.indexSpinner.stopAnimation()
      if not bar.indexSpinnerAnimation.isNil:
        if bar.window() of nimkit.Window:
          discard nimkit.Window(bar.window()).stopAnimation(bar.indexSpinnerAnimation)
        else:
          bar.indexSpinnerAnimation.stop()
        bar.indexSpinnerAnimation = nil
    bar.setNeedsLayout()
  let entryHidden = not progress.active or progress.entryPoint.len == 0
  if bar.indexEntryLabel.hidden != entryHidden:
    bar.indexEntryLabel.hidden = entryHidden
    bar.setNeedsLayout()
  if progress.active:
    bar.indexEntryLabel.text = progress.entryPoint
    bar.indexEntryLabel.toolTip = progress.entryPoint
    bar.indexProgress.value = progress.hundredths.float32 / 100
    bar.indexProgressLabel.text =
      $(progress.hundredths div 100) & "." &
      align($(progress.hundredths mod 100), 2, '0') & "%"

proc syncNimdexButton(bar: KosmoStatusBar, running: bool) =
  let title = if running: "Stop Nimdex" else: "Start Nimdex"
  if bar.nimdexButton.toolTip != title:
    bar.nimdexButton.icon = if running: bar.nimdexStopIcon else: bar.nimdexPlayIcon
    bar.nimdexButton.toolTip = title
    bar.nimdexButton.accessibilityLabel = title
    bar.nimdexButton.needsDisplay = true

proc syncIndexProgress(view: KosmoEditorView) =
  if not view.isActiveEditorGroup():
    return
  let progress = view.editor.nimdexProgress()
  if not view.tabsDelegate.isNil and not view.tabsDelegate.dockController.isNil:
    for host in view.tabsDelegate.dockController[].hosts:
      if not host.statusLabel.isNil and host.statusLabel.superview() of KosmoStatusBar:
        let bar = KosmoStatusBar(host.statusLabel.superview())
        bar.syncIndexProgress(progress)
        bar.syncNimdexButton(view.editor.nimdexRequested())
  elif not view.statusLabel.isNil and view.statusLabel.superview() of KosmoStatusBar:
    let bar = KosmoStatusBar(view.statusLabel.superview())
    bar.syncIndexProgress(progress)
    bar.syncNimdexButton(view.editor.nimdexRequested())

proc syncChrome(view: KosmoEditorView) =
  let tabs = view.visibleTabs(view.editor.tabs())
  view.syncTabs(tabs)
  view.syncIndexProgress()
  if view.isActiveEditorGroup() and not view.tabsDelegate.isNil and
      not view.tabsDelegate.dockController.isNil:
    let controller = view.tabsDelegate.dockController[]
    if not controller.frontend.isNil and not controller.frontend[].xSettingsWindow.isNil:
      controller.frontend[].xSettingsWindow.refreshNimdexStatus()
  if not view.statusLabel.isNil and view.isActiveEditorGroup():
    let document = (
      if view.dockGroup.isNil: nil
      else:
        view.dockGroup[].documentForIdentifier(view.dockGroup[].selectedTabIdentifier)
    )
    if document.isNil:
      let status = view.editor.status()
      let text = status.statusText(tabs, view.editor.workingDirectory())
      if view.statusLabel.text != text:
        view.statusLabel.text = text
      view.statusLabel.toolTip = status.message
    else:
      # An editor refresh must not replace the active document's title with
      # the status of an unrelated buffer behind it.
      view.statusLabel.text = document.title
      view.statusLabel.toolTip = document.tooltip
  if view.isActiveEditorGroup() and not view.tabsDelegate.isNil and
      not view.tabsDelegate.dockController.isNil:
    view.tabsDelegate.dockController[].syncKeyModeChoices()
  let command = view.editor.commandLine()
  view.syncCommandBar(command)
  let cursor = view.editor.cursor()
  view.setCursorPosition(cursor.row, cursor.column)
  view.cursorVisible = cursor.visible and not command.visible

func kosmoPaneOutlineColor(base: nimkit.Appearance): nimkit.Color =
  let accentColor = base.resolveColor(
    nimkit.controlStyle(nimkit.srDocumentTab),
    nimkit.StyleMarkColor,
    nimkit.color(0.20, 0.45, 0.92, 1.0),
  )
  nimkit.color(
    accentColor.r, accentColor.g, accentColor.b, accentColor.a * KosmoPaneOutlineOpacity
  )

proc installKosmoPaneIndicatorStyle(
    builder: var nimkit.ThemeBuilder, base: nimkit.Appearance
) =
  let selector = nimkit.initStyleSelector(nimkit.srBox, id = KosmoPaneIndicatorStyleId)
  builder.setStyle(selector, nimkit.StyleBorderColor, base.kosmoPaneOutlineColor())
  builder.setStyle(selector, nimkit.StyleBorderWidth, KosmoPaneOutlineWidth)
  builder.setStyle(selector, nimkit.StyleCornerRadius, 0.0'f32)

proc installKosmoMarkdownControlsStyle(builder: var nimkit.ThemeBuilder) =
  let controlsSelector =
    nimkit.initStyleSelector(nimkit.srBox, id = KosmoMarkdownControlsStyleId)
  builder.setStyle(controlsSelector, nimkit.StylePadding, nimkit.insets(4.0'f32))
  builder.setStyle(controlsSelector, nimkit.StyleBorderWidth, 0.0'f32)
  builder.setStyle(controlsSelector, nimkit.StyleCornerRadius, 0.0'f32)
  builder.setStyle(controlsSelector, nimkit.StyleBoxShadows, newSeq[nimkit.BoxShadow]())

proc stopMatterHighlightRefresh(view: KosmoEditorView) =
  if not view.isNil:
    view.matterRefreshActive = false
    view.matterRefreshPending = false

proc refreshMatterHighlighting(view: KosmoEditorView) {.slot.} =
  ## Completion can arrive after the last input/layout refresh. Coalesce a
  ## retained-grid update onto the next application frame without re-entering
  ## rendering from inside Sigils result delivery.
  if not view.matterRefreshActive or view.matterRefreshPending:
    return
  view.matterRefreshPending = true
  # The main-thread queue owns this reference until the callback runs. Sigils'
  # WeakRef is intentionally non-retaining but also non-invalidating, so it is
  # not safe for work that can outlive a detached pane.
  let owner = view
  scheduleMainThreadWork do() -> bool:
    owner.matterRefreshPending = false
    if owner.matterRefreshActive:
      owner.refresh()

proc applyKosmoEditorStyle(view: KosmoEditorView, base: nimkit.Appearance) =
  var builder = nimkit.initThemeBuilder(base.theme)
  let
    selector = nimkit.initStyleSelector(nimkit.srMonoTextView, id = KosmoEditorStyleId)
    previewTabSelector = nimkit.initStyleSelector(
      nimkit.srDocumentTab, classes = @[KosmoPreviewTabStyleClass]
    )
    inactiveTabSelector = nimkit.initStyleSelector(
      nimkit.srDocumentTab,
      {nimkit.ssSelected},
      classes = @[KosmoInactivePaneStyleClass],
    )
    tabContext = nimkit.controlStyle(nimkit.srDocumentTab)
    cursorColor =
      base.resolveMonoTextStyle(nimkit.controlStyle(nimkit.srMonoTextView)).cursorColor
    monoFontSize = base.resolveMonoTextStyle(nimkit.controlStyle(nimkit.srMonoTextView)).text.fontSize
    accentColor = base.resolveColor(
      tabContext, nimkit.StyleMarkColor, nimkit.color(0.20, 0.45, 0.92, 1.0)
    )
    normalTabFill =
      base.resolveFill(tabContext, nimkit.fill(nimkit.color(0.16, 0.18, 0.22, 1.0)))
    normalTabTextColor = base.resolveColor(
      tabContext, nimkit.StyleTextColor, nimkit.color(0.72, 0.74, 0.80, 1.0)
    )
    inactiveAccentColor = nimkit.color(
      accentColor.r,
      accentColor.g,
      accentColor.b,
      accentColor.a * KosmoInactiveTabAccentOpacity,
    )
    inactiveTabTextColor = nimkit.color(
      normalTabTextColor.r,
      normalTabTextColor.g,
      normalTabTextColor.b,
      normalTabTextColor.a * KosmoInactiveTabTextOpacity,
    )
  builder.setStyle(
    selector,
    nimkit.StyleCursorColor,
    nimkit.color(cursorColor.r, cursorColor.g, cursorColor.b, KosmoCursorOpacity),
  )
  builder.setStyle(selector, nimkit.StyleFocusRingWidth, 0.0'f32)
  builder.setStyle(selector, nimkit.StyleFocusRingInset, 0.0'f32)
  builder.setStyle(selector, nimkit.StyleCornerRadius, 0.0'f32)
  builder.setStyle(selector, nimkit.StyleCornerRadiusTopLeft, 0.0'f32)
  builder.setStyle(selector, nimkit.StyleCornerRadiusTopRight, 0.0'f32)
  builder.setStyle(selector, nimkit.StyleCornerRadiusBottomLeft, 0.0'f32)
  builder.setStyle(selector, nimkit.StyleCornerRadiusBottomRight, 0.0'f32)
  builder.setStyle(
    previewTabSelector, nimkit.StyleFontSlant, nimkit.styleKeyword(nimkit.fsItalic)
  )
  builder.setStyle(inactiveTabSelector, nimkit.StyleFill, normalTabFill)
  builder.setStyle(inactiveTabSelector, nimkit.StyleTextColor, inactiveTabTextColor)
  builder.setStyle(
    inactiveTabSelector,
    nimkit.StyleSelectionIndicatorFill,
    nimkit.fill(inactiveAccentColor),
  )
  builder.installKosmoPaneIndicatorStyle(base)
  builder.installKosmoMarkdownControlsStyle()
  let appearance = nimkit.Appearance(theme: builder.finish())
  view.styleId = KosmoEditorStyleId
  view.appearance = appearance
  view.fontSize = monoFontSize
  if not view.documentTabs.isNil:
    view.documentTabs.appearance = appearance
  if not view.commandBar.isNil:
    view.commandBar.fontSize = view.fontSize()
    view.commandBar.appearance = appearance
  if not view.dockGroup.isNil:
    let pane = view.dockGroup[].pane
    if not pane.activeIndicator.isNil:
      pane.activeIndicator.appearance = appearance
    if not pane.markdownControls.isNil:
      pane.markdownControls.appearance = appearance
      pane.markdownControls.syncMarkdownColorButton()

protocol KosmoEditorAppearanceObserver of nimkit.WindowAppearanceEvents:
  proc didChangeEffectiveAppearance(
      handler: KosmoEditorTabsHandler, appearance: nimkit.Appearance
  ) {.slot.} =
    let view = handler.editorView.target
    if not view.isNil:
      view.applyKosmoEditorStyle(appearance)
      view.refresh()

proc hasPaneFocus(group: KosmoEditorGroup): bool =
  if group.isNil or group.window.isNil or group.pane.isNil:
    return
  let window = group.window
  window.firstResponder().responderChainContains(group.pane) or
    window.fieldEditorClient().responderChainContains(group.pane)

protocol KosmoEditorFocusObserver of nimkit.WindowFocusEvents:
  proc didResignKeyWindow(handler: KosmoEditorTabsHandler) {.slot.} =
    let view = handler.editorView.target
    if not view.isNil:
      view.pendingPanePrefix = false

  proc didChangeFirstResponder(
      handler: KosmoEditorTabsHandler, previous: nimkit.Responder
  ) {.slot.} =
    discard previous
    let view = handler.editorView.target
    if view.isNil or handler.dockController.isNil:
      return
    let controller = handler.dockController[]
    view.pendingPanePrefix = false
    if view.dockGroup.isNil:
      return
    let group = view.dockGroup[]
    if not group.hasPaneFocus():
      group.updateActivePaneIndicator(false)
      return
    controller.activateGroup(view)
    group.updateActivePaneIndicator(true)

proc stopObservingWindow(handler: KosmoEditorTabsHandler) =
  if handler.isNil or handler.appearanceWindow.isNil:
    return
  handler.unobserveProtocol(handler.appearanceWindow[], nimkit.WindowAppearanceEvents)
  handler.unobserveProtocol(handler.appearanceWindow[], nimkit.WindowFocusEvents)
  handler.appearanceWindow = default(WeakRef[nimkit.Window])

proc observeAppearance(handler: KosmoEditorTabsHandler, window: nimkit.Window) =
  handler.stopObservingWindow()
  if window.isNil:
    return
  handler.appearanceWindow = window.unsafeWeakRef()
  handler.observeProtocol(window, nimkit.WindowAppearanceEvents)
  handler.observeProtocol(window, nimkit.WindowFocusEvents)

proc syncSelectedEditorContent(
    view: KosmoEditorView, tabs: openArray[KosmoTab]
): KosmoEditorContentKind =
  if view.dockGroup.isNil:
    return keckSyntax
  let
    group = view.dockGroup[]
    controller = view.tabsDelegate.dockController
    pane = group.pane
    selectedIdentifier = group.selectedTabIdentifier
  inc pane.markdownSyncGeneration
  let generation = pane.markdownSyncGeneration
  template stillSelected(): bool =
    not view.dockGroup.isNil and view.dockGroup[] == group and
      pane.markdownSyncGeneration == generation and
      group.selectedTabIdentifier == selectedIdentifier

  group.pane.pruneMarkdownPreviews(tabs)
  if not stillSelected():
    return keckStale
  var selectedId: KosmoBufferId
  if not group.selectedTabIdentifier.parseTabIdentifier(selectedId):
    group.pane.syncMarkdownControls(false)
    let document = group.documentForIdentifier(group.selectedTabIdentifier)
    document.updatePresentation(group.pane)
    if not document.isNil:
      let target = document.contentView.readerTarget()
      if target.isSome:
        document.contentView.applyReaderStyle(
          group.pane.markdownControls.markdownPresentationStyle(target.get)
        )
    return keckOther
  for tab in tabs:
    if tab.id != selectedId:
      continue
    if not tab.isPreviewableTab:
      group.pane.syncMarkdownControls(false)
      group.pane.setContentView(view)
      return keckSyntax
    let mode = view.markdownMode(selectedId)
    let language = tab.filePath.get.diagramPreviewLanguage()
    let sourceName =
      case language
      of "svg": "SVG"
      of "mermaid": "Mermaid"
      else: "Markdown"
    group.pane.syncMarkdownControls(true, mode, sourceName)
    if not stillSelected():
      return keckStale
    if mode == kmmPreview:
      let version = view.editor.bufferContentVersion(selectedId)
      if version.isNone:
        group.pane.setContentView(view)
        return keckSyntax
      let revision = view.editor.viewerGrammarRevision()
      let markdownView = group.pane.markdownViewForBuffer(selectedId)
      template previewIndex(): int =
        block:
          var found = -1
          for index, preview in pane.markdownPreviews:
            if preview.bufferId == selectedId and preview.view == markdownView:
              found = index
              break
          found

      template currentPreview(): bool =
        stillSelected() and previewIndex() >= 0 and
          view.editor.bufferContentVersion(selectedId) == version and
          view.editor.viewerGrammarRevision() == revision

      if not currentPreview():
        return keckStale
      group.pane.markdownView = markdownView
      markdownView.imageBasePath = tab.filePath.get.parentDir
      if not currentPreview():
        return keckStale
      markdownView.markdownStyle =
        group.pane.markdownControls.markdownPresentationStyle()
      if not currentPreview():
        return keckStale
      if markdownView.previewGrammarRevision != revision:
        markdownView.matterGrammarSources = view.editor.viewerGrammarSources()
        if not currentPreview():
          return keckStale
        markdownView.previewGrammarRevision = revision
      let recordIndex = previewIndex()
      if pane.markdownPreviews[recordIndex].contentVersion != version or
          pane.markdownPreviews[recordIndex].grammarRevision != revision:
        var
          state: nimkit.MarkdownViewState
          hasState = false
        let stateIndex = group.pane.markdownStateIndex(selectedId)
        if stateIndex >= 0:
          if group.pane.markdownPreviewStates[stateIndex].contentVersion == version:
            state = group.pane.markdownPreviewStates[stateIndex].state
            hasState = true
        let owner =
          if controller.isNil:
            nil
          else:
            controller[].sharedMarkdownOwner(
              markdownView, selectedId, version.get, language
            )
        var adopted = false
        if not owner.isNil:
          # A new revision resets folding unless an exact-version state was saved.
          adopted = markdownView.resumeMarkdown(owner, state)
          if not currentPreview():
            return keckStale
        if not adopted:
          var source = view.editor.bufferText(selectedId)
          if source.isNone:
            group.pane.setContentView(view)
            return keckSyntax
          var previewSource = markdownPreviewSource(move(source.get()), language)
          if hasState:
            discard markdownView.resumeMarkdown(move previewSource, state)
          else:
            markdownView.markdown = move previewSource
          if not currentPreview():
            return keckStale
        let currentIndex = previewIndex()
        pane.forgetMarkdownPreviewState(selectedId)
        pane.markdownPreviews[currentIndex].contentVersion = version
        pane.markdownPreviews[currentIndex].grammarRevision = revision
        pane.markdownPreviews[currentIndex].ownerId =
          if adopted:
            owner.markdownOwnerId()
          else:
            0
        if not controller.isNil:
          controller[].scheduleMarkdownPreviewReconcile()
      group.pane.setContentView(markdownView)
      if not currentPreview():
        return keckStale
      return keckMarkdownPreview
    group.pane.setContentView(view)
    return keckSyntax
  group.pane.syncMarkdownControls(false)
  keckOther

proc renderGrid(view: KosmoEditorView, rowOffset: int) =
  let metrics = view.monoTextMetrics()
  if metrics.cellWidth <= 0.0'f32 or metrics.lineHeight <= 0.0'f32:
    return
  let
    bounds = view.bounds()
    columns = max(int(ceil(bounds.size.width / metrics.cellWidth)), 1)
    rows = max(
      int(ceil(bounds.size.height / metrics.lineHeight)) + KosmoGridOverscanRows +
        KosmoMoeBottomAreaRows,
      1,
    )
  if view.renderBuffer.width != columns or view.renderBuffer.height != rows:
    view.renderBuffer.resize(columns.Natural, rows.Natural)
  view.editor.render(view.renderBuffer, view.editor.captureViewState())
  let visibleRows =
    max(int(floor(bounds.size.height / metrics.lineHeight + view.scrollOffsetRows)), 1)
  if view.editor.fitCursorToVisibleRows(visibleRows):
    view.editor.render(view.renderBuffer, view.editor.captureViewState())
  view.saveViewState()
  let provider: nimkit.MonoTextRowProvider = proc(
      row: int, builder: var nimkit.MonoTextRowBuilder
  ) =
    for column in 0 ..< columns:
      let cell = view.renderBuffer.cell(column, row)
      builder.addCell(cell.symbol, cell.toMonoTextCellStyle())
  view.replaceGrid(rows, columns, provider, rowOffset)
  view.gridOffset =
    nimkit.initPoint(0.0'f32, -view.scrollOffsetRows * metrics.lineHeight)
  view.syncChrome()
  if not view.dockGroup.isNil:
    view.dockGroup[].pane.syncPopupMenu()

proc handleHostCommands(view: KosmoEditorView): bool =
  if not view.isActiveEditorGroup():
    return
  var request = view.editor.takeHostCommandRequest()
  while request.isSome:
    result = true
    discard view.handleHostCommand(request.get)
    request = view.editor.takeHostCommandRequest()

proc refresh(view: KosmoEditorView, rowOffset: int) =
  if view.shouldDeferInactiveRefresh():
    view.inactiveRefreshDeferred = true
    return
  if view.isActiveEditorGroup():
    discard view.editor.pollFrontendWork()
    let bufferChange = view.editor.takeFrontendBufferChange()
    if bufferChange.isSome and view.adoptActiveBuffer(bufferChange):
      return
  if view.handleHostCommands() and not view.isActiveEditorGroup():
    return
  if view.editor.configViewerOpen():
    if view.isActiveEditorGroup() and view.editor.configViewerFocused() and
        not view.dockGroup.isNil and
        view.dockGroup[].selectedTabIdentifier != KosmoConfigTabIdentifier:
      discard view.openConfigDocument()
  elif not view.dockGroup.isNil:
    let group = view.dockGroup[]
    discard group.pane.documentTabs.closeTab(KosmoConfigTabIdentifier)
  view.inactiveRefreshDeferred = false
  defer:
    if view.editor.mode() notin {KosmoEditorMode.Insert, KosmoEditorMode.Replace}:
      view.refreshDeferredEditorGroups()
  if (view.editor.completionPopupVisible() or view.editor.commandLine().visible) and
      not view.isActiveEditorGroup():
    return
  let tabs = view.visibleTabs(view.editor.tabs())
  view.selectVisibleBuffer(tabs)
  case view.syncSelectedEditorContent(tabs)
  of keckStale:
    return
  of keckMarkdownPreview:
    view.syncChrome()
    view.cursorVisible = false
    if not view.commandBar.isNil:
      view.commandBar.hidden = true
    return
  of keckOther:
    if view.editor.mode() != KosmoEditorMode.Other:
      view.syncChrome()
      return
    if not view.dockGroup.isNil:
      view.dockGroup[].pane.setContentView(view)
  of keckSyntax:
    discard
  view.renderGrid(rowOffset)

proc refresh*(view: KosmoEditorView) =
  ## Render the current editor state into the synchronous cell-grid view.
  view.refresh(0)

proc toggleMarkdownMode(view: KosmoEditorView, id: KosmoBufferId): bool =
  for tab in view.editor.tabs():
    if tab.id != id or not tab.isPreviewableTab:
      continue
    if view.markdownMode(id) == kmmPreview:
      view.markdownSyntaxBufferIds.add id
    else:
      view.forgetMarkdownMode(id)
    view.lastTabs.setLen(0)
    view.refresh()
    return true

proc selectedMarkdownTabId(view: KosmoEditorView): Option[KosmoBufferId] =
  ## Return the selected buffer's id when it has a rendered preview.
  if view.dockGroup.isNil or view.editor.isNil:
    return
  var id: KosmoBufferId
  if not view.dockGroup[].selectedTabIdentifier.parseTabIdentifier(id):
    return
  for tab in view.editor.tabs():
    if tab.id == id and tab.isPreviewableTab:
      return some(id)

proc previewScope(view: KosmoEditorView): string =
  if not view.dockGroup.isNil: view.dockGroup[].identifier else: ""

proc mayReusePristineBuffer(view: KosmoEditorView): bool =
  if not view.usesBufferSubset:
    return true
  for tab in view.editor.tabs():
    if tab.active and tab.id in view.bufferIds:
      return true

proc openImageTab(view: KosmoEditorView, path: string, temporary: bool): bool

proc closeImagePreview(view: KosmoEditorView, keep = "") =
  if view.dockGroup.isNil:
    return
  for document in view.dockGroup[].documents:
    if document.identifier != keep and document.contentView of KosmoImageView and
        KosmoPreviewTabStyleClass in document.styleClasses:
      discard view.documentTabs.closeTab(document.identifier)
      return

proc openFile*(view: KosmoEditorView, path: string): bool {.discardable.} =
  ## Open images in their own pane documents and text in the editor.
  if path.isRasterImagePath():
    return view.openImageTab(path, temporary = false)
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  let outcome = view.editor.openFile(
    path,
    scope = view.previewScope(),
    reusePristineBuffer = view.mayReusePristineBuffer(),
  )
  if outcome.loaded:
    if view.adoptActiveBuffer():
      return true
    view.refresh()
    view.closeImagePreview()
    return true
  if not view.statusLabel.isNil:
    view.statusLabel.text = outcome.message

proc previewFile*(view: KosmoEditorView, path: string): bool {.discardable.} =
  ## Load `path` as the replaceable file-tree preview.
  if path.isRasterImagePath():
    return view.openImageTab(path, temporary = true)
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  let outcome = view.editor.previewFile(
    path,
    scope = view.previewScope(),
    reusePristineBuffer = view.mayReusePristineBuffer(),
  )
  if outcome.loaded:
    if view.adoptActiveBuffer():
      return true
    view.refresh()
    view.closeImagePreview()
    return true
  if not view.statusLabel.isNil:
    view.statusLabel.text = outcome.message

proc bufferColumn(match: filesearch.FileSearchMatch): int =
  let byteColumn = clamp(match.column - 1, 0, match.lineText.len)
  if byteColumn > 0:
    result = match.lineText[0 ..< byteColumn].runeLen

proc openSearchResult(
    view: KosmoEditorView,
    match: filesearch.FileSearchMatch,
    disposition: FileTreeOpenDisposition,
): bool =
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  let outcome =
    case disposition
    of fodTemporary:
      view.editor.previewFile(
        match.path,
        scope = view.previewScope(),
        reusePristineBuffer = view.mayReusePristineBuffer(),
      )
    of fodPermanent:
      view.editor.openFile(
        match.path,
        scope = view.previewScope(),
        reusePristineBuffer = view.mayReusePristineBuffer(),
      )
  if outcome.loaded:
    let redirected = view.adoptActiveBuffer()
    discard view.editor.revealLocation(
      max(match.line - 1, 0), match.bufferColumn(), centered = true
    )
    let target =
      if redirected and not view.tabsDelegate.dockController.isNil:
        view.tabsDelegate.dockController[].activeGroup.editorView
      else:
        view
    target.refresh()
    if not target.dockGroup.isNil:
      let pane = target.dockGroup[].pane
      if pane.contentView == pane.markdownView and not pane.markdownView.isNil:
        pane.markdownView.revealFileSearchMatch(match)
    return true
  if not view.statusLabel.isNil:
    view.statusLabel.text = outcome.message

proc scrollBy*(
    view: KosmoEditorView,
    deltaY: float32,
    row = 0,
    column = 0,
    modifiers: set[nimkit.KeyModifier] = {},
): ScrollOutcome =
  ## Translate fractional wheel input and accelerate Control-modified scrolling.
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  let multiplier =
    if nimkit.kmControl in modifiers: KosmoControlScrollMultiplier else: 1.0'f32
  view.scrollOffsetRows -= deltaY * multiplier
  let rows = int(floor(view.scrollOffsetRows))
  if rows == 0:
    result.handled = true
    let metrics = view.monoTextMetrics()
    view.gridOffset =
      nimkit.initPoint(0.0'f32, -view.scrollOffsetRows * metrics.lineHeight)
    return
  view.scrollOffsetRows -= rows.float32
  result = view.editor.handleScrollInput(
    initScrollInput(row, column, rows, modifiers.toMoeModifiers)
  )
  if result.appliedRows != rows:
    view.scrollOffsetRows = 0.0'f32
  view.refresh(result.appliedRows)

proc closeCurrentTab(controller: KosmoDockController, view: KosmoEditorView)
proc finishTabClose(controller: KosmoDockController, view: KosmoEditorView)
proc saveCurrentTab(
  controller: KosmoDockController,
  view: KosmoEditorView,
  savePanel: nimkit.SavePanel = nil,
): bool {.discardable.}

proc selectRelativeTab(
  controller: KosmoDockController, view: KosmoEditorView, offset: int
)

proc closeCurrentPaneTab(controller: KosmoDockController, group: KosmoEditorGroup)

proc closeWindow(
  controller: KosmoDockController, window: nimkit.Window
): bool {.discardable.}

proc saveCurrentPaneTab(
  controller: KosmoDockController,
  group: KosmoEditorGroup,
  savePanel: nimkit.SavePanel = nil,
): bool {.discardable.}

proc removeBuffer(group: KosmoEditorGroup, id: KosmoBufferId)

proc openPaneDocument(
  controller: KosmoDockController,
  group: KosmoEditorGroup,
  document: KosmoPaneDocument,
  insertAfterSelected = false,
  preserveVisibleTabs = false,
  select = true,
): bool

proc openTerminal(
  controller: KosmoDockController,
  group: KosmoEditorGroup,
  options: nimkit.TerminexSpawnOptions = nimkit.initTerminalSpawnOptions(),
  insertAfterSelected = true,
): bool

proc selectRelativePaneTab(
  controller: KosmoDockController, group: KosmoEditorGroup, offset: int
)

proc updateDockTarget(
  controller: KosmoDockController, tabs: nimkit.DocumentTabs, location: nimkit.Point
)

proc finishDockDrag(
  controller: KosmoDockController,
  tabs: nimkit.DocumentTabs,
  item: nimkit.DocumentTabItem,
  location: nimkit.Point,
)

proc hasUnsavedData(controller: KosmoDockController, window: nimkit.Window): bool =
  if controller.isNil or window.isNil:
    return
  let tabs = controller.editor.tabs()
  for group in controller.groups:
    if group.window != window:
      continue
    for tab in tabs:
      if tab.modified and (
        not group.editorView.usesBufferSubset or tab.id in group.editorView.bufferIds
      ):
        return true
    for document in group.documents:
      if document.modified:
        return true

proc hasUnsavedData(controller: KosmoDockController): bool =
  ## Return whether any editor pane of the controller reports unsaved changes.
  if controller.isNil:
    return
  let tabs = controller.editor.tabs()
  for group in controller.groups:
    for tab in tabs:
      if tab.modified and (
        not group.editorView.usesBufferSubset or tab.id in group.editorView.bufferIds
      ):
        return true
    for document in group.documents:
      if document.modified:
        return true

proc bufferHasUnsavedData(controller: KosmoDockController, id: KosmoBufferId): bool =
  if controller.isNil:
    return
  for tab in controller.editor.tabs():
    if tab.id == id:
      return tab.modified

proc presentUnsavedChangesConfirmation(
    controller: KosmoDockController,
    window: nimkit.Window,
    onDiscard: proc() {.closure.},
): bool {.discardable.} =
  if controller.isNil or window.isNil:
    return
  if controller.frontend.isNil:
    return
  let frontend = controller.frontend[]
  if frontend.isNil or frontend.application.isNil:
    return
  let alert = nimkit.newAlert(
    "Unsaved Changes",
    "This window has unsaved changes. Do you want to lose them?",
    style = nimkit.asWarning,
    buttons = ["Discard", "Cancel"],
  )
  alert.window.followDialogOwner(window)
  discard alert.rebuildAlertView()
  alert.contentView.layoutSubtreeIfNeeded()
  let app = frontend.application
  var session: nimkit.ModalSession
  alert.prepareForModal(
    proc(response: int) =
      if session.isNil:
        return
      let shouldClose = response == nimkit.PanelResponseOk
      app.endModalSession(session)
      alert.window.close()
      if shouldClose and not onDiscard.isNil:
        onDiscard()
  )
  session = app.beginModalSheet(window, alert.window)
  true

proc closeWindow(
    controller: KosmoDockController, window: nimkit.Window
): bool {.discardable.} =
  ## Close `window`; unsaved editors are reviewed through the window's
  ## delegate, the same review the window-manager close button runs.
  if controller.isNil or window.isNil:
    return
  window.close()
  true

proc closeTabWithConfirmation(
    controller: KosmoDockController,
    view: KosmoEditorView,
    group: KosmoEditorGroup,
    id: KosmoBufferId,
    afterClose: proc() {.closure.} = nil,
): bool =
  if not controller.bufferHasUnsavedData(id):
    result = view.closeTab(id).closed
    if result and not afterClose.isNil:
      afterClose()
    return
  discard controller.presentUnsavedChangesConfirmation(
    group.window,
    proc() =
      let outcome = view.closeTab(id, discardChanges = true)
      if outcome.closed:
        if not view.documentTabs.completeClose(id.tabIdentifier):
          controller.finishTabClose(view)
        if not afterClose.isNil:
          afterClose()
    ,
  )

proc sendKeyDownToMoe(view: KosmoEditorView, keyEvent: nimkit.KeyEvent): bool =
  view.scrollOffsetRows = 0.0'f32
  var keyOutcome: KosmoKeyOutcome
  let wasCommand = view.editor.mode() == KosmoEditorMode.Command
  if keyEvent.key == nimkit.keyEnter:
    keyOutcome = view.editor.handleKeyOutcome("Enter")
  elif keyEvent.awaitsCommittedText():
    if keyEvent.text.len > 0 and keyEvent.modifiers - {nimkit.kmShift} == {}:
      discard view.editor.handleTextInput(keyEvent.text)
    else:
      return false
  else:
    let notation = keyEvent.keyNotation()
    if notation.len > 0:
      keyOutcome = view.editor.handleKeyOutcome(notation)
  if keyOutcome.closeTabRequested and not view.tabsDelegate.dockController.isNil:
    view.tabsDelegate.dockController[].closeCurrentTab(view)
    return true
  if view.handleHostCommands():
    if view.isActiveEditorGroup():
      view.refresh()
    return true
  if wasCommand and keyEvent.key == nimkit.keyEnter and
      view.editor.mode() notin {KosmoEditorMode.Command, KosmoEditorMode.Other}:
    if view.adoptActiveBuffer():
      return true
  view.refresh()
  true

proc suppressPaneShortcutText(window: nimkit.Window, event: nimkit.KeyEvent) =
  if not window.isNil and event.awaitsCommittedText():
    window.suppressShortcutText(event.text)

proc handlePendingPaneKey(view: KosmoEditorView, event: nimkit.KeyEvent): bool =
  if not view.pendingPanePrefix:
    return false
  view.pendingPanePrefix = false
  if event.key == nimkit.keyEscape:
    return true
  let key = event.keyNotation()
  if key.len > 0 and view.editor.hasWindowKeyMapping(key):
    discard view.editor.handleKeyOutcome("C-w")
    discard view.sendKeyDownToMoe(event)
    return true
  let command = event.paneCommand()
  if command != kpcNone and not view.tabsDelegate.dockController.isNil and
      not view.dockGroup.isNil:
    view.dockGroup[].window.suppressPaneShortcutText(event)
    discard
      view.tabsDelegate.dockController[].performPaneCommand(view.dockGroup[], command)
    return true

  # Preserve Moe mappings for continuations Kosmo does not claim.
  discard view.editor.handleKeyOutcome("C-w")
  discard view.sendKeyDownToMoe(event)
  true

proc handlePaneKey(editorView: KosmoEditorView, event: nimkit.KeyEvent): bool =
  ## Route scoped pane commands from focused non-editor pane content.
  if editorView.isNil:
    return
  if editorView.tabsDelegate.isNil or editorView.tabsDelegate.dockController.isNil or
      editorView.dockGroup.isNil:
    return
  if editorView.pendingPanePrefix:
    editorView.pendingPanePrefix = false
    if event.key == nimkit.keyEscape:
      return true
    let command = event.paneCommand()
    if command != kpcNone:
      editorView.dockGroup[].window.suppressPaneShortcutText(event)
      discard editorView.tabsDelegate.dockController[].performPaneCommand(
        editorView.dockGroup[], command
      )
      return true
    return false
  if event.key == nimkit.keyForText("w") and event.modifiers == {nimkit.kmControl}:
    editorView.pendingPanePrefix = true
    return true

proc handleMarkdownPaneKey(view: KosmoMarkdownView, event: nimkit.KeyEvent): bool =
  ## Route scoped pane commands from a focused Markdown preview.
  if view.isNil or view.editorView.isNil:
    return
  view.editorView.target.handlePaneKey(event)

proc handleHostHelpKey(view: KosmoMarkdownView, event: nimkit.KeyEvent): bool =
  if view.isNil or view.editorView.isNil:
    return
  if event.modifiers != {} or event.key notin {nimkit.keyEscape, nimkit.keyQ}:
    return
  let editorView = view.editorView.target
  if editorView.dockGroup.isNil or editorView.tabsDelegate.dockController.isNil:
    return
  let group = editorView.dockGroup[]
  if group.selectedTabIdentifier != KosmoHelpTabIdentifier:
    return
  editorView.tabsDelegate.dockController[].closeCurrentPaneTab(group)
  true

proc kosmoEditorRawAction(
    receiver: nimkit.MonoTextView, event: nimkit.MonoTextRawEvent
): bool {.nimcall.} =
  let view = KosmoEditorView(receiver)
  view.clearPointerHover()
  if event.kind == nimkit.mtreMouseDown and not view.tabsDelegate.dockController.isNil:
    view.tabsDelegate.dockController[].activateGroup(view)
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  case event.kind
  of nimkit.mtreMouseDown, nimkit.mtreMouseDragged, nimkit.mtreMouseUp:
    if event.kind == nimkit.mtreMouseDown:
      let window = view.window()
      if window of nimkit.Window:
        discard nimkit.Window(window).makeFirstResponder(view)
    let action =
      case event.kind
      of nimkit.mtreMouseDown: paPress
      of nimkit.mtreMouseDragged: paDrag
      of nimkit.mtreMouseUp: paRelease
      else: paMove
    discard view.editor.handlePointerInput(
      initPointerInput(
        event.row,
        event.column,
        event.mouseEvent.button.toPointerButton,
        action,
        max(event.mouseEvent.clickCount, 1).Natural,
        event.mouseEvent.modifiers.toMoeModifiers,
      )
    )
    view.refresh()
    true
  of nimkit.mtreScrollWheel:
    discard view.scrollBy(
      event.scrollEvent.deltaY, event.row, event.column, event.scrollEvent.modifiers
    )
    true
  of nimkit.mtreKeyDown:
    let keyEvent = event.keyEvent
    if view.handlePendingPaneKey(keyEvent):
      return true
    view.sendKeyDownToMoe(keyEvent)
  of nimkit.mtreFlagsChanged:
    true

protocol KosmoEditorInput of nimkit.TextInputProtocol:
  method insertText(view: KosmoEditorView, text: string) =
    if nimkit.isInsertableText(text):
      view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
      view.scrollOffsetRows = 0.0'f32
      discard view.editor.handleTextInput(text)
      view.refresh()

proc editorCopy(view: KosmoEditorView) =
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  if view.editor.currentSelection().isSome:
    discard nimkit.generalPasteboard().replaceWithPlainText(view.editor.copySelection())
    view.refresh()

proc editorCut(view: KosmoEditorView) =
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  if view.editor.currentSelection().isSome:
    discard nimkit.generalPasteboard().replaceWithPlainText(view.editor.cutSelection())
    view.refresh()

proc editorPaste(view: KosmoEditorView) =
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  discard view.editor.handlePaste(nimkit.generalPasteboard().plainText())
  view.refresh()

proc refreshEditorSearch(
    view: KosmoEditorView,
    start = none(KosmoBufferCursor),
    direction = KosmoSearchDirection.Forward,
) =
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  let query = view.searchBar.query()
  if query.len == 0:
    discard view.editor.revealLocation(view.searchOrigin.line, view.searchOrigin.column)
    view.editor.clearSearch()
    view.searchBar.hasMatches = false
    view.searchBar.errorMessage = ""
  else:
    view.searchBar.hasMatches = view.editor.searchFrom(
      query,
      start.get(view.editor.bufferCursor()),
      direction,
      regularExpression = view.searchBar.regularExpression,
      caseSensitive = some(view.searchBar.caseSensitive),
    )
    view.searchBar.errorMessage = view.editor.searchError()
  view.refresh()

proc editorSearchQueryDidChange(view: KosmoEditorView, query: string) =
  discard query
  view.refreshEditorSearch(some(view.searchOrigin))

proc findPrevious*(view: KosmoEditorView) =
  ## Find the previous Moe match while retaining the floating search field.
  if not view.isNil and not view.searchBar.isNil:
    view.refreshEditorSearch(direction = KosmoSearchDirection.Backward)

proc findNext*(view: KosmoEditorView) =
  ## Find the next Moe match while retaining the floating search field.
  if not view.isNil and not view.searchBar.isNil:
    view.refreshEditorSearch()

proc replaceMatch*(view: KosmoEditorView, all = false): int {.discardable.} =
  if view.isNil or view.searchBar.isNil:
    return
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  result = view.editor.replaceSearch(
    view.searchBar.query(),
    view.searchBar.replacementField().text(),
    all,
    regularExpression = view.searchBar.regularExpression,
    caseSensitive = some(view.searchBar.caseSensitive),
  )
  view.searchOrigin = view.editor.bufferCursor()
  if view.editor.searchError().len > 0:
    view.searchBar.errorMessage = "Replacement error: " & view.editor.searchError()
  else:
    view.searchBar.hasMatches = view.editor.hasSearchMatches(
      view.searchBar.query(),
      regularExpression = view.searchBar.regularExpression,
      caseSensitive = some(view.searchBar.caseSensitive),
    )
    view.searchBar.errorMessage = view.editor.searchError()
  view.refresh()

func replacementField*(view: KosmoEditorView): nimkit.TextField =
  view.searchBar.replacementField()

proc dismissSearch*(view: KosmoEditorView) =
  ## Hide editor search, clear Moe's highlights, and return focus to the editor.
  if view.isNil or view.searchBar.isNil:
    return
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  view.searchBar.hidden = true
  view.editor.clearSearch()
  view.refresh()
  let owner = view.window()
  if owner of nimkit.Window:
    discard nimkit.Window(owner).makeFirstResponder(view)

proc showSearch*(view: KosmoEditorView, replacing = false): bool {.discardable.} =
  ## Focus editor search, showing replacement only when explicitly requested.
  if view.isNil or view.searchBar.isNil:
    return
  let owner = view.window()
  if not (owner of nimkit.Window):
    return
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  if view.searchBar.hidden():
    view.searchOrigin = view.editor.bufferCursor()
    view.searchBar.query = ""
    view.editor.clearSearch()
    view.searchBar.hasMatches = false
    view.searchBar.errorMessage = ""
    view.searchBar.hidden = false
  else:
    view.searchBar.queryField().selectedRange =
      nimkit.initTextRange(0, view.searchBar.query().runeLen)
  view.searchBar.replacementVisible = replacing
  view.setNeedsLayout()
  view.layoutSubtreeIfNeeded()
  result = nimkit.Window(owner).makeFirstResponder(view.searchBar.queryField())

func searchField*(view: KosmoEditorView): nimkit.TextField =
  if not view.isNil and not view.searchBar.isNil:
    result = view.searchBar.queryField()

proc searchVisible*(view: KosmoEditorView): bool =
  not view.isNil and not view.searchBar.isNil and not view.searchBar.hidden()

func editorSearchShortcutModifiers*(): set[nimkit.KeyModifier] =
  ## Return the platform-native Find modifiers used by Moe editor panes.
  when defined(macosx) or defined(macos):
    {nimkit.kmCommand}
  else:
    {nimkit.kmControl}

protocol KosmoEditorEditingCommands of nimkit.TextEditingCommandProtocol:
  method copy(view: KosmoEditorView, args: nimkit.ActionArgs) =
    discard args
    view.editorCopy()

  method cut(view: KosmoEditorView, args: nimkit.ActionArgs) =
    discard args
    view.editorCut()

  method paste(view: KosmoEditorView, args: nimkit.ActionArgs) =
    discard args
    view.editorPaste()

  method selectAll(view: KosmoEditorView, args: nimkit.ActionArgs) =
    discard args
    view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
    discard view.editor.selectAll()
    view.refresh()

  method undo(view: KosmoEditorView, args: nimkit.ActionArgs) =
    discard args
    view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
    discard view.editor.undo()
    view.refresh()

  method redo(view: KosmoEditorView, args: nimkit.ActionArgs) =
    discard args
    view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
    discard view.editor.redo()
    view.refresh()

func isEditingAction(action: string): bool =
  action.kosmoAction().kind == KosmoActionKind.Editing

proc handleKosmoKeyEquivalent(view: KosmoEditorView, event: nimkit.KeyEvent): bool =
  view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
  if view.handlePendingPaneKey(event):
    return true
  if event.key == nimkit.keyF:
    if event.modifiers == editorSearchShortcutModifiers():
      return view.showSearch()
    if event.modifiers == editorSearchShortcutModifiers() + {nimkit.kmOption}:
      return view.showSearch(replacing = true)
  if view.searchVisible() and event.key == nimkit.keyEscape and event.modifiers == {}:
    view.dismissSearch()
    return true
  if view.searchVisible() and event.key == nimkit.keyG:
    if event.modifiers == editorSearchShortcutModifiers():
      view.findNext()
      return true
    if event.modifiers == editorSearchShortcutModifiers() + {nimkit.kmShift}:
      view.findPrevious()
      return true
  # Key equivalents also traverse ancestors of the focused search controls.
  # Leave their Tab and editing commands to the standard widget handlers.
  let owner = view.window()
  if owner of nimkit.Window and nimkit.Window(owner).firstResponder() != view:
    return false
  if view.tabsDelegate.isNil or view.tabsDelegate.dockController.isNil:
    return false
  let controller = view.tabsDelegate.dockController[]
  if view.editor.mode() == KosmoEditorMode.Command and event.modifiers == {} and
      event.key in {nimkit.keyArrowUp, nimkit.keyArrowDown}:
    let popup = view.editor.popupMenu()
    if popup.isSome and popup.get.kind == KosmoPopupMenuKind.CommandCompletion:
      return view.sendKeyDownToMoe(
        nimkit.KeyEvent(
          key: nimkit.keyTab,
          keyCode: nimkit.keyTab.ord,
          modifiers:
            if event.key == nimkit.keyArrowUp:
              {nimkit.kmShift}
            else:
              {},
        )
      )
  if event.key == nimkit.keyTab and event.modifiers - {nimkit.kmShift} == {} and
      view.editor.mode() in
      {KosmoEditorMode.Insert, KosmoEditorMode.Replace, KosmoEditorMode.Command}:
    return view.sendKeyDownToMoe(event)
  if event.key == nimkit.keyForText("w") and event.modifiers == {nimkit.kmControl} and
      controller.editorInputPolicy != KosmoEditorInputPolicy.Native:
    if view.editor.mode() == KosmoEditorMode.Normal and
        not view.editor.hasWindowKeyMapping():
      view.pendingPanePrefix = true
      return true
    return view.sendKeyDownToMoe(event)

  let selector = controller.shortcutBindings.commandFor(event)
  if selector.isNone or not ($selector.get.name).isEditingAction():
    return false
  let sendToMoe =
    case controller.editorInputPolicy
    of KosmoEditorInputPolicy.Vim:
      true
    of KosmoEditorInputPolicy.Native:
      false
    of KosmoEditorInputPolicy.Hybrid:
      view.editor.mode() notin
        {KosmoEditorMode.Insert, KosmoEditorMode.Replace, KosmoEditorMode.Visual}
  if sendToMoe:
    return view.sendKeyDownToMoe(event)
  false

proc insideEditorPane(view: nimkit.View): bool =
  ## True when the view is an editor pane or lives inside one.
  var current = view
  while not current.isNil:
    if current of KosmoEditorPane:
      return true
    current = current.superview()
  false

proc keyViewOutsidePanes(tabs: nimkit.DocumentTabs, forward: bool): nimkit.View =
  ## Next or previous key view in the window key view loop that is not inside
  ## an editor pane, or nil when the loop only contains pane views. Walking
  ## the loop keeps the standard traversal order while stepping over the etab
  ## strips, editors and controls of the other panes.
  const MaxHops = 128
  var candidate =
    if forward:
      tabs.nextValidKeyView()
    else:
      tabs.previousValidKeyView()
  var hops = 0
  while not candidate.isNil and candidate.insideEditorPane() and hops < MaxHops:
    candidate =
      if forward:
        candidate.nextValidKeyView()
      else:
        candidate.previousValidKeyView()
    inc hops
  if hops >= MaxHops:
    return nil
  candidate

proc handleDocumentTabsKeyEquivalent(
    view: KosmoEditorView, tabs: nimkit.DocumentTabs, event: nimkit.KeyEvent
): bool =
  ## Tab cycles the etab selection on the focused strip, Return enters the
  ## editor, and arrows navigate the split panes by row and column; every
  ## other key keeps the standard widget handling. When Tab cannot select an
  ## adjacent tab it falls through to window key view traversal. Left and Right
  ## try the adjacent tab before navigating between split panes.
  if view.isNil or view.tabsDelegate.isNil:
    return
  let handler = view.tabsDelegate
  proc selectKeepingStripFocus(offset: int): bool =
    let wasKeyboardTabbing = handler.keyboardTabbing
    handler.keyboardTabbing = true
    defer:
      handler.keyboardTabbing = wasKeyboardTabbing
    tabs.selectRelative(offset)

  if event.key == nimkit.keyTab and event.modifiers - {nimkit.kmShift} == {}:
    return selectKeepingStripFocus(if nimkit.kmShift in event.modifiers: -1 else: 1)
  if event.key == nimkit.keyEnter and event.modifiers == {} and not view.dockGroup.isNil:
    let owner = view.window()
    if owner of nimkit.Window:
      discard nimkit.Window(owner).makeFirstResponder(
          nimkit.Responder(view.dockGroup[].pane.contentView)
        )
      return true
  case event.key
  of nimkit.keyArrowLeft, nimkit.keyArrowRight, nimkit.keyArrowUp, nimkit.keyArrowDown:
    if event.modifiers != {} or view.tabsDelegate.dockController.isNil or
        view.dockGroup.isNil:
      return
    let
      controller = view.tabsDelegate.dockController[]
      direction =
        case event.key
        of nimkit.keyArrowLeft: kpcFocusLeft
        of nimkit.keyArrowRight: kpcFocusRight
        of nimkit.keyArrowUp: kpcFocusAbove
        else: kpcFocusBelow
    if direction in {kpcFocusLeft, kpcFocusRight}:
      if selectKeepingStripFocus(if direction == kpcFocusRight: 1 else: -1):
        return true
    let neighbor = controller.spatialNeighborGroup(view.dockGroup[], direction)
    if not neighbor.isNil:
      discard controller.focusPaneTabStrip(neighbor)
      return true
    # At a pane edge, Left and Right hand focus to the next or previous ui
    # element outside the pane; Up and Down have no vertical neighbor here and
    # keep the focus on the strip.
    if direction notin {kpcFocusLeft, kpcFocusRight}:
      return true
    let owner = view.window()
    if owner of nimkit.Window:
      let window = nimkit.Window(owner)
      if window.autorecalculatesKeyViewLoop():
        window.recalculateKeyViewLoop()
      let outside = keyViewOutsidePanes(tabs, direction == kpcFocusRight)
      if not outside.isNil:
        discard window.makeFirstResponder(nimkit.Responder(outside))
      else:
        # The key view loop holds no view outside the panes: keep the standard
        # traversal fallback instead of leaving the focus on the strip.
        discard window.selectKeyViewFollowingView(tabs)
    return true
  else:
    discard

let performKeyEquivalent = nimkitSelectors.performKeyEquivalent()

protocol KosmoDocumentTabsKeyEquivalents of nimkit.ResponderCommandDispatchProtocol:
  method performKeyEquivalent(tabs: KosmoDocumentTabs, event: nimkit.KeyEvent): bool =
    handleDocumentTabsKeyEquivalent(tabs.editorView.target, tabs, event)

protocol KosmoEditorCommandDispatch of nimkit.ResponderCommandDispatchProtocol:
  method performKeyEquivalent(view: KosmoEditorView, event: nimkit.KeyEvent): bool =
    view.handleKosmoKeyEquivalent(event)

  method dispatchCommand(view: KosmoEditorView, args: nimkit.TryToPerformArgs): bool =
    if view.tabsDelegate.isNil or view.tabsDelegate.dockController.isNil:
      return false
    if ($args.selector.name).isEditingAction():
      view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
    let controller = view.tabsDelegate.dockController[]
    let panelNumber = args.selector.focusPanelNumber()
    if panelNumber > 0:
      discard controller.focusPanel(panelNumber)
      return true
    case $args.selector.name
    of KosmoNewFileAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].newEditorTab()
    of KosmoOpenFileAction:
      if not controller.frontend.isNil:
        controller.frontend[].chooseFile()
    of KosmoOpenProjectAction:
      if not controller.frontend.isNil and not controller.frontend[].xWindowManager.isNil:
        controller.frontend[].xWindowManager{}.chooseProject()
    of KosmoQuickOpenAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showQuickOpen()
    of KosmoNewTerminalAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].newTerminal()
    of KosmoShowTerminalAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showTerminal()
    of KosmoShowGitHubAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showGitHub()
    of KosmoShowAgentAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showAgentSessions()
    of KosmoShowGitDiffAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showGitDiff()
    of KosmoSaveAction:
      controller.saveCurrentTab(view)
    of KosmoCloseTabAction:
      controller.closeCurrentTab(view)
    of KosmoCloseWindowAction:
      let group = controller.groupForView(view)
      if not group.isNil:
        discard controller.closeWindow(group.window)
    of KosmoQuitAction:
      if not controller.frontend.isNil:
        controller.frontend[].requestQuit()
    of KosmoPreviousTabAction:
      controller.selectRelativeTab(view, -1)
    of KosmoNextTabAction:
      controller.selectRelativeTab(view, 1)
    of KosmoSplitHorizontalAction:
      discard
        controller.splitCurrentPaneTab(controller.groupForView(view), nimkit.dpBottom)
    of KosmoSplitVerticalAction:
      discard
        controller.splitCurrentPaneTab(controller.groupForView(view), nimkit.dpRight)
    of KosmoShowFileExplorerAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showFileExplorer()
    of KosmoRevealActiveFileAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].revealActiveFile()
    of KosmoFindInFilesAction, KosmoReplaceInFilesAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showFindInFiles(
          replacing = $args.selector.name == KosmoReplaceInFilesAction
        )
    of KosmoShowSettingsAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showSettings()
    of KosmoToggleMarkdownModeAction:
      let markdownId = view.selectedMarkdownTabId()
      if markdownId.isNone:
        return false
      if view.toggleMarkdownMode(markdownId.get):
        if not view.dockGroup.isNil and not view.dockGroup[].pane.isNil:
          let group = view.dockGroup[]
          if not group.window.isNil:
            discard
              group.window.makeFirstResponder(nimkit.Responder(group.pane.contentView))
      else:
        return false
    of KosmoCopyAction:
      view.editorCopy()
    of KosmoCutAction:
      view.editorCut()
    of KosmoPasteAction:
      view.editorPaste()
    of KosmoSelectAllAction:
      discard view.editor.selectAll()
      view.refresh()
    of KosmoUndoAction:
      discard view.editor.undo()
      view.refresh()
    of KosmoRedoAction:
      discard view.editor.redo()
      view.refresh()
    of "insertTab", "insertBacktab":
      # Normal mode Tab and Shift-Tab return to the pane's own etab strip so
      # the tab navigation continues within the pane instead of jumping to the
      # next split's strip or another ui element; Return enters the editor
      # again. Search controls keep the standard widget handling.
      let owner = view.window()
      if owner of nimkit.Window and nimkit.Window(owner).firstResponder() == view and
          not view.documentTabs.isNil:
        discard
          nimkit.Window(owner).makeFirstResponder(nimkit.Responder(view.documentTabs))
        return true
      return false
    else:
      return false
    true

proc targetView(handler: KosmoEditorTabsHandler): KosmoEditorView =
  handler.editorView.target

proc closeTabBatch(handler: KosmoEditorTabsHandler, pending: seq[string]) =
  ## Close tabs from this pane in order. After confirmed discards, resume with
  ## the remaining tabs from the same batch.
  let view = handler.targetView()
  if view.isNil or view.documentTabs.isNil:
    return
  let
    tabs = view.documentTabs
    controller = handler.dockController
  for index, identifier in pending:
    if not controller.isNil:
      var id: KosmoBufferId
      if identifier.parseTabIdentifier(id):
        let
          group = controller[].groupForView(view)
          item = tabs[identifier]
        if not group.isNil and not view.syncingTabs and tabs.canClose(item) and
            not controller[].bufferIsVisibleOutside(group, id) and
            controller[].bufferHasUnsavedData(id):
          let remaining = pending[index + 1 .. ^1]
          var weakHandler: BackRef[KosmoEditorTabsHandler]
          weakHandler.target = handler
          discard controller[].closeTabWithConfirmation(
            view,
            group,
            id,
            proc() =
              if not weakHandler.isNil:
                closeTabBatch(weakHandler{}, remaining)
            ,
          )
          return
    if not tabs.closeTab(identifier):
      return

proc closeTabsExcept(
    handler: KosmoEditorTabsHandler, view: KosmoEditorView, keepIdentifier: string
) =
  var pending: seq[string]
  for identifier in view.documentTabs.identifiers():
    if identifier != keepIdentifier:
      pending.add identifier
  closeTabBatch(handler, pending)

proc duplicateTabTo(
    handler: KosmoEditorTabsHandler,
    view: KosmoEditorView,
    identifier: string,
    position: nimkit.DockPosition,
) =
  ## Duplicate the etab with the identifier into a new pane at the position.
  if handler.dockController.isNil or view.dockGroup.isNil:
    return
  discard
    handler.dockController[].duplicatePaneTab(view.dockGroup[], identifier, position)

proc dismissActionPopup(sender: nimkit.DynamicAgent) =
  ## End the context menu session before an action that can present a modal
  ## sheet. The popup teardown closes the owner's auxiliary windows, which
  ## would otherwise dismiss the sheet before it can be answered.
  if sender of nimkit.PopupMenuButton:
    nimkit.PopupMenuButton(sender).closePopup()

proc toggleReaderColorMode(controls: KosmoMarkdownControls, target: KosmoThemeTarget)

proc tabRichTextThemeTarget(
    view: KosmoEditorView, identifier: string
): Option[KosmoThemeTarget] =
  if view.dockGroup.isNil:
    return
  var id: KosmoBufferId
  if identifier.parseTabIdentifier(id):
    for tab in view.editor.tabs():
      if tab.id == id and tab.isPreviewableTab:
        return some(KosmoThemeTarget.Markdown)
  else:
    let document = view.dockGroup[].documentForIdentifier(identifier)
    if not document.isNil:
      return document.contentView.readerTarget()

proc tabContextMenu(
    handler: KosmoEditorTabsHandler, item: nimkit.DocumentTabItem
): nimkit.Menu =
  ## Build actions for the clicked etab, retaining its identifier while the
  ## menu is open.
  if item.isNil or item.identifier().len == 0:
    return
  let view = handler.targetView()
  if view.isNil:
    return
  let identifier = item.identifier()
  result = nimkit.newMenu("Tab Actions")
  block:
    let
      closeSelector = nimkit.actionSelector(sig"kosmo.editorTabs.close")
      closeItem = nimkit.newMenuItem("Close", closeSelector)
    closeItem.validates = false
    closeItem.enabled = view.documentTabs.canClose(item)
    closeItem.target = nimkit.newActionTarget(closeSelector, handler, identifier) do(
      handler: KosmoEditorTabsHandler, identifier: string, sender: nimkit.DynamicAgent
    ):
      dismissActionPopup(sender)
      let view = handler.targetView()
      if not view.isNil:
        discard view.documentTabs.closeTab(identifier)
    discard result.add(closeItem)
  block:
    let
      closeOthersSelector = nimkit.actionSelector(sig"kosmo.editorTabs.closeOthers")
      closeOthersItem = nimkit.newMenuItem("Close others", closeOthersSelector)
    closeOthersItem.validates = false
    closeOthersItem.enabled = view.documentTabs.identifiers().len > 1
    closeOthersItem.target = nimkit.newActionTarget(
      closeOthersSelector, handler, identifier
    ) do(
      handler: KosmoEditorTabsHandler, identifier: string, sender: nimkit.DynamicAgent
    ):
      dismissActionPopup(sender)
      let view = handler.targetView()
      if not view.isNil:
        closeTabsExcept(handler, view, identifier)
    discard result.add(closeOthersItem)
  let duplicatesEnabled = not handler.dockController.isNil and not view.dockGroup.isNil
  discard result.addSeparator()
  block:
    let
      rightSelector = nimkit.actionSelector(sig"kosmo.editorTabs.duplicateRight")
      rightItem = nimkit.newMenuItem("Duplicate right", rightSelector)
    rightItem.validates = false
    rightItem.enabled = duplicatesEnabled
    rightItem.target = nimkit.newActionTarget(rightSelector, handler, identifier) do(
      handler: KosmoEditorTabsHandler, identifier: string, sender: nimkit.DynamicAgent
    ):
      let view = handler.targetView()
      if not view.isNil:
        duplicateTabTo(handler, view, identifier, nimkit.dpRight)
    discard result.add(rightItem)
  block:
    let
      belowSelector = nimkit.actionSelector(sig"kosmo.editorTabs.duplicateBelow")
      belowItem = nimkit.newMenuItem("Duplicate below", belowSelector)
    belowItem.validates = false
    belowItem.enabled = duplicatesEnabled
    belowItem.target = nimkit.newActionTarget(belowSelector, handler, identifier) do(
      handler: KosmoEditorTabsHandler, identifier: string, sender: nimkit.DynamicAgent
    ):
      let view = handler.targetView()
      if not view.isNil:
        duplicateTabTo(handler, view, identifier, nimkit.dpBottom)
    discard result.add(belowItem)
  if not view.dockGroup.isNil:
    let document = view.dockGroup[].documentForIdentifier(identifier)
    if not document.isNil and not document.onTabContextMenu.isNil:
      document.onTabContextMenu(document, result)
  let target = view.tabRichTextThemeTarget(identifier)
  if target.isSome and not view.dockGroup.isNil:
    let
      controls = view.dockGroup[].pane.markdownControls
      selector = nimkit.actionSelector(sig"kosmo.editorTabs.toggleReaderColorMode")
      title =
        if controls.readerColorMode(target.get) == kmcmLight:
          "Use dark reader colors"
        else:
          "Use light reader colors"
      colorItem = nimkit.newMenuItem(title, selector)
    discard result.addSeparator()
    colorItem.validates = false
    colorItem.target = nimkit.newActionTarget(selector, handler, target.get) do(
      handler: KosmoEditorTabsHandler,
      theme: KosmoThemeTarget,
      sender: nimkit.DynamicAgent
    ):
      dismissActionPopup(sender)
      let view = handler.targetView()
      if not view.isNil and not view.dockGroup.isNil:
        view.dockGroup[].pane.markdownControls.toggleReaderColorMode(theme)
    discard result.add(colorItem)

protocol KosmoEditorTabsDelegate of nimkit.DocumentTabsDelegate:
  method didSelectDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      item: nimkit.DocumentTabItem,
  ) =
    discard tabs
    let view = handler.targetView()
    if view.isNil:
      return
    if view.syncingTabs:
      return
    if not handler.dockController.isNil and not view.dockGroup.isNil:
      handler.dockController[].activatePaneTab(
        view.dockGroup[], item.identifier(), focus = not handler.keyboardTabbing
      )
      return
    var id: KosmoBufferId
    if item.identifier.parseTabIdentifier(id):
      view.saveViewState()
      view.editor.dismissCompletionPopup()
      view.editor.dismissCommandLine()
      if view.usesBufferSubset:
        view.selectedBufferId = some(id)
      if not handler.dockController.isNil:
        handler.dockController[].activateGroup(view)
      if view.usesBufferSubset:
        view.selectVisibleBuffer(view.visibleTabs(view.editor.tabs()))
      elif not view.editor.selectTab(id):
        view.lastTabs.setLen(0)
      view.refresh()

  method didDoubleClickDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      item: nimkit.DocumentTabItem,
  ) =
    discard tabs
    let view = handler.targetView()
    if view.isNil or view.syncingTabs:
      return
    var id: KosmoBufferId
    if not item.identifier.parseTabIdentifier(id):
      if not view.dockGroup.isNil:
        let document = view.dockGroup[].documentForIdentifier(item.identifier())
        if not document.isNil and document.contentView of KosmoImageView:
          document.styleClasses.setLen(0)
          view.syncTabs(view.editor.tabs())
      return
    for tab in view.editor.tabs():
      if tab.id == id and tab.temporary and tab.filePath.isSome:
        discard view.openFile(tab.filePath.get)
        return

  method didRightClickDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      item: nimkit.DocumentTabItem,
      event: nimkit.MouseEvent,
  ): bool =
    let view = handler.targetView()
    if view.isNil or view.syncingTabs:
      return false
    let menu = tabContextMenu(handler, item)
    if menu.isNil:
      return false
    not menu.popUpContextMenu(tabs, event).isNil

  method shouldCloseDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      item: nimkit.DocumentTabItem,
      index: int,
  ): bool =
    discard tabs
    discard index
    let view = handler.targetView()
    if view.isNil:
      return
    if view.syncingTabs:
      return
    var id: KosmoBufferId
    if item.identifier.parseTabIdentifier(id):
      if not handler.dockController.isNil and not view.dockGroup.isNil:
        let
          controller = handler.dockController[]
          group = view.dockGroup[]
        if controller.bufferIsVisibleOutside(group, id):
          group.removeBuffer(id)
          return true
        return controller.closeTabWithConfirmation(view, group, id)
      let outcome = view.closeTab(id)
      return outcome.closed
    if view.dockGroup.isNil:
      return
    let
      group = view.dockGroup[]
      documentIndex = group.documentIndex(item.identifier())
    if documentIndex < 0 or not group.documents[documentIndex].close():
      return
    group.documents.delete(documentIndex)
    let orderIndex = group.tabOrder.find(item.identifier())
    if orderIndex >= 0:
      group.tabOrder.delete(orderIndex)
    true

  method didCloseDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      item: nimkit.DocumentTabItem,
      index: int,
  ) =
    discard index
    let view = handler.targetView()
    if not view.isNil:
      if not view.dockGroup.isNil and tabs.selectedIdentifier.len > 0 and
          tabs.selectedIdentifier == view.dockGroup[].selectedTabIdentifier and
          tabs.selectedIdentifier != item.identifier:
        # Closing a background tab preserves the current content and its responder.
        view.syncTabs(view.editor.tabs())
        return
      if handler.dockController.isNil:
        view.refresh()
      else:
        handler.dockController[].finishTabClose(view)

  method didMoveDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      item: nimkit.DocumentTabItem,
      fromIndex: int,
      toIndex: int,
  ) =
    discard tabs
    discard fromIndex
    let view = handler.targetView()
    if view.isNil:
      return
    var id: KosmoBufferId
    if not view.dockGroup.isNil:
      let group = view.dockGroup[]
      let orderIndex = group.tabOrder.find(item.identifier())
      if orderIndex >= 0:
        group.tabOrder.delete(orderIndex)
        group.tabOrder.insert(item.identifier(), min(toIndex, group.tabOrder.len))
      if item.identifier.parseTabIdentifier(id) and view.usesBufferSubset:
        var bufferIds: seq[KosmoBufferId]
        for identifier in group.tabOrder:
          var bufferId: KosmoBufferId
          if identifier.parseTabIdentifier(bufferId):
            bufferIds.add bufferId
        view.bufferIds = bufferIds
        view.syncEditorTabOrder()
    elif item.identifier.parseTabIdentifier(id):
      if not view.editor.moveTab(id, toIndex.Natural):
        view.lastTabs.setLen(0)
    view.refresh()

  method didBeginDraggingDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      info: nimkit.DocumentTabDragInfo,
  ) =
    if not handler.dockController.isNil:
      handler.dockController[].updateDockTarget(tabs, info.location)

  method didDragDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      info: nimkit.DocumentTabDragInfo,
  ) =
    if not handler.dockController.isNil:
      handler.dockController[].updateDockTarget(tabs, info.location)

  method didEndDraggingDocumentTab(
      handler: KosmoEditorTabsHandler,
      tabs: nimkit.DocumentTabs,
      info: nimkit.DocumentTabDragInfo,
  ) =
    if not handler.dockController.isNil:
      handler.dockController[].finishDockDrag(tabs, info.item, info.location)

## Moe editor panes are entered with Return on an etab or with a click; they
## stay out of the window key view loop so Tab never lands inside the editor.
protocol KosmoEditorKeyViewParticipation of nimkit.ViewProtocol:
  method canBecomeKeyView(view: KosmoEditorView): bool =
    false

protocol KosmoEditorHintSurface of KosmoHintSurfaceProtocol:
  method showKosmoHintMode(view: KosmoEditorView, args: KosmoHintModeArgs): bool =
    ## Present hint markers over the editor's visible text area. The scan skips
    ## Moe's tab line, status area, and line-number gutters, and only reads the
    ## rendered grid, so register, search, hover, and completion state stays
    ## untouched. Terminal insertion is declined; only the focused terminal
    ## attaches the insert hook.
    if view.isNil or not args.kosmoHintActionSupported():
      return false
    let area = view.editor.gridTextArea()
    presentKosmoHints(
      view,
      view.collectMonoTextHints(
        args.kind,
        view.editor.workingDirectory(),
        area.firstRow,
        area.lastRow,
        area.firstColumn,
      ),
    ) do(hint: KosmoHint):
      discard runKosmoHintAction(hint, args.action, args.activation)

proc newKosmoEditorView*(editor = newKosmoEditor()): KosmoEditorView =
  let tabs = KosmoDocumentTabs()
  tabs.initDocumentTabsFields()
  discard tabs.withProtocol(KosmoDocumentTabsKeyEquivalents)
  result = KosmoEditorView(
    editor: editor,
    documentTabs: tabs,
    renderBuffer: newRenderBuffer(80, 24),
    matterRefreshActive: true,
    hoverRequestId: -1,
  )
  result.initMonoTextViewFields(editable = true)
  result.clipsToBounds = true
  result.padding = 0.0'f32
  result.fontSize = 14.0'f32
  result.textColor = nimkit.color(0.88, 0.9, 0.94, 1.0)
  result.backgroundColor = nimkit.color(0.04, 0.05, 0.07, 1.0)
  result.applyKosmoEditorStyle(result.effectiveAppearance())
  result.rawEventPolicy = nimkit.initMonoTextRawEventPolicy(
    capturedEvents = nimkit.AllMonoTextRawEvents - {nimkit.mtreKeyDown}
  )
  var owner: BackRef[KosmoEditorView]
  owner.target = result
  result.rawEventAction = kosmoEditorRawAction
  discard result.withProtocol(KosmoEditorInput)
  discard result.withProtocol(KosmoEditorEditingCommands)
  discard result.withProtocol(KosmoEditorCommandDispatch)
  discard result.withProtocol(KosmoEditorKeyViewParticipation)
  discard result.withProtocol(KosmoEditorHintSurface)
  discard result.withProtocol(KosmoEditorHoverEvents)
  discard result.withProtocol(KosmoEditorHoverToolTip)
  discard result.withProtocol(KosmoEditorHoverLifecycle)
  tabs.editorView = owner
  result.tabsDelegate = KosmoEditorTabsHandler(editorView: owner)
  discard result.tabsDelegate.withProtocol(KosmoEditorTabsDelegate)
  tabs.delegate = result.tabsDelegate
  connect(
    result.editor.matterHighlightingController(),
    matterHighlightCompleted,
    result,
    KosmoEditorView.refreshMatterHighlighting(),
  )
  let
    onQueryChanged: KosmoSearchQueryAction = proc(query: string) =
      let view = owner.target
      if not view.isNil:
        view.editorSearchQueryDidChange(query)
    onPrevious: KosmoSearchAction = proc() =
      let view = owner.target
      if not view.isNil:
        view.findPrevious()
    onNext: KosmoSearchAction = proc() =
      let view = owner.target
      if not view.isNil:
        view.findNext()
    onClose: KosmoSearchAction = proc() =
      let view = owner.target
      if not view.isNil:
        view.dismissSearch()
  result.searchBar =
    newKosmoSearchBar("editor text", onQueryChanged, onPrevious, onNext, onClose)
  result.searchBar.enableExpressions()
  result.searchBar.enableCaseSensitivity()
  result.searchBar.enableReplacement(
    proc() =
      let view = owner.target
      if not view.isNil:
        discard view.replaceMatch()
    ,
    proc() =
      let view = owner.target
      if not view.isNil:
        discard view.replaceMatch(all = true)
    ,
  )
  result.addSubview(result.searchBar)
  let
    bar = result.searchBar
    insetPriority = nimkit.initLayoutPriority(999)
  nimkit.activate(
    [
      bar[nimkit.atLeft].greaterThanOrEqualTo(result[nimkit.atLeft]),
      bar[nimkit.atTop].greaterThanOrEqualTo(result[nimkit.atTop]),
      bar[nimkit.atRight].lessThanOrEqualTo(result[nimkit.atRight]),
      bar[nimkit.atBottom].lessThanOrEqualTo(result[nimkit.atBottom]),
      bar[nimkit.atWidth].lessThanOrEqualTo(nimkit.SearchBarWidth),
      bar[nimkit.atTop].equalTo(
        result[nimkit.atTop], constant = nimkit.SearchBarInset, priority = insetPriority
      ),
      bar[nimkit.atRight].equalTo(
        result[nimkit.atRight],
        constant = -nimkit.SearchBarInset,
        priority = insetPriority,
      ),
      bar[nimkit.atWidth].lessThanOrEqualTo(
        result[nimkit.atWidth],
        constant = -2 * nimkit.SearchBarInset,
        priority = insetPriority,
      ),
    ]
  )
  result.syncChrome()

protocol KosmoCommandBarHitTesting of nimkit.ViewProtocol:
  method pointInside(bar: KosmoCommandBar, point: nimkit.Point): bool =
    discard bar
    discard point

proc newKosmoCommandBar(view: KosmoEditorView): KosmoCommandBar =
  result = KosmoCommandBar()
  result.initMonoTextViewFields()
  result.clipsToBounds = true
  result.padding = 0.0'f32
  result.fontSize = view.fontSize()
  result.textColor = nimkit.color(0.88, 0.9, 0.94, 1.0)
  result.cursorVisible = false
  result.styleId = KosmoEditorStyleId
  result.appearance = view.effectiveAppearance()
  result.hidden = true
  discard result.withProtocol(KosmoCommandBarHitTesting)

protocol KosmoPaneIndicatorDrawing of nimkit.ViewDrawingProtocol:
  method draw(indicator: KosmoPaneIndicator, context: nimkit.DrawContext) =
    let bounds = indicator.bounds()
    if bounds.isEmpty:
      return
    let
      styleContext = nimkit.controlStyle(nimkit.srBox, id = KosmoPaneIndicatorStyleId)
      outlineColor = context.appearance.resolveColor(
        styleContext,
        nimkit.StyleBorderColor,
        nimkit.color(0.20, 0.45, 0.92, KosmoPaneOutlineOpacity),
      )
      outlineWidth = context.appearance.resolveLength(
        styleContext, nimkit.StyleBorderWidth, KosmoPaneOutlineWidth
      )
      cornerRadius = context.appearance.resolveLength(
        styleContext, nimkit.StyleCornerRadius, 0.0'f32
      )
      inset = outlineWidth * 0.5'f32
      outlineRect = nimkit.rect(
        bounds.minX + inset,
        bounds.minY + inset,
        max(bounds.size.width - outlineWidth, 0.0'f32),
        max(bounds.size.height - outlineWidth, 0.0'f32),
      )
    discard context.addRenderRectangle(
      context.renderRectFor(outlineRect),
      nimkit.fill(nimkit.color(0.0, 0.0, 0.0, 0.0)),
      outlineColor,
      outlineWidth,
      cornerRadius,
    )

protocol KosmoPaneIndicatorHitTesting of nimkit.ViewProtocol:
  method pointInside(indicator: KosmoPaneIndicator, point: nimkit.Point): bool =
    discard indicator
    discard point

proc newKosmoPaneIndicator(): KosmoPaneIndicator =
  result = KosmoPaneIndicator()
  result.initViewFields()
  result.background = nimkit.color(0.0, 0.0, 0.0, 0.0)
  result.styleId = KosmoPaneIndicatorStyleId
  result.hidden = true
  discard result.withProtocol(KosmoPaneIndicatorDrawing)
  discard result.withProtocol(KosmoPaneIndicatorHitTesting)

proc selectedMarkdownBufferId(controls: KosmoMarkdownControls): Option[KosmoBufferId] =
  if controls.isNil or controls.editorView.isNil:
    return
  let view = controls.editorView.target
  if view.dockGroup.isNil:
    return
  var id: KosmoBufferId
  if not view.dockGroup[].selectedTabIdentifier.parseTabIdentifier(id):
    return
  for tab in view.editor.tabs():
    if tab.id == id and tab.isPreviewableTab:
      return some(id)

proc focusMarkdownContent(controls: KosmoMarkdownControls) =
  if controls.isNil or controls.editorView.isNil:
    return
  let view = controls.editorView.target
  if view.dockGroup.isNil:
    return
  let group = view.dockGroup[]
  if not group.window.isNil:
    discard group.window.makeFirstResponder(nimkit.Responder(group.pane.contentView))

proc toggleSelectedMarkdownMode(controls: KosmoMarkdownControls) =
  let id = controls.selectedMarkdownBufferId()
  if id.isNone or controls.editorView.isNil:
    return
  if controls.editorView.target.toggleMarkdownMode(id.get):
    controls.focusMarkdownContent()

proc toggleToolbarFocus(view: KosmoMarkdownView, focused: nimkit.Responder): bool =
  ## Toggle keyboard focus between the markdown preview and its preview controls.
  if view.editorView.isNil:
    return false
  let editorView = view.editorView.target
  if editorView.dockGroup.isNil or editorView.dockGroup[].pane.isNil:
    return false
  let controls = editorView.dockGroup[].pane.markdownControls
  if controls.isNil or controls.hidden():
    return false
  let owner = view.window()
  if not (owner of nimkit.Window):
    return false
  let window = nimkit.Window(owner)
  for control in [
    nimkit.Responder(controls.modeButton),
    nimkit.Responder(controls.colorModeButton),
    nimkit.Responder(controls.decreaseFontButton),
    nimkit.Responder(controls.increaseFontButton),
  ]:
    if not control.isNil and focused == control:
      focusMarkdownContent(controls)
      return true
  if not controls.modeButton.isNil:
    return window.makeFirstResponder(controls.modeButton)

proc toggleMarkdownControlsFocus(
    pane: KosmoEditorPane, focused: nimkit.Responder
): bool =
  ## Toggle keyboard focus between a markdown pane's content and its controls.
  ## Unlike the markdown-view toggle this also works in source mode, where the
  ## preview is detached from the pane and has no window of its own.
  if pane.isNil or pane.markdownControls.isNil or pane.markdownControls.hidden():
    return false
  let owner = pane.window()
  if not (owner of nimkit.Window):
    return false
  let
    window = nimkit.Window(owner)
    controls = pane.markdownControls
  for control in [
    nimkit.Responder(controls.modeButton),
    nimkit.Responder(controls.colorModeButton),
    nimkit.Responder(controls.decreaseFontButton),
    nimkit.Responder(controls.increaseFontButton),
  ]:
    if not control.isNil and focused == control:
      return window.makeFirstResponder(nimkit.Responder(pane.contentView))
  if not controls.modeButton.isNil:
    return window.makeFirstResponder(controls.modeButton)

protocol MarkdownToolbarFocus of nimkit.ToolbarFocusProtocol:
  method requestToolbarFocus(
      view: KosmoMarkdownView, focused: nimkit.Responder
  ): Option[bool] =
    some(view.toggleToolbarFocus(focused))

protocol EditorPaneToolbarFocus of nimkit.ToolbarFocusProtocol:
  method requestToolbarFocus(
      pane: KosmoEditorPane, focused: nimkit.Responder
  ): Option[bool] =
    # The controls are siblings of the preview and source editor. The pane can
    # toggle focus from either mode and from the controls themselves.
    if not pane.markdownControls.isNil and not pane.markdownControls.hidden():
      result = some(pane.toggleMarkdownControlsFocus(focused))

proc toggleReaderColorMode(controls: KosmoMarkdownControls, target: KosmoThemeTarget) =
  if controls.isNil:
    return
  let nextMode =
    if controls.readerColorMode(target) == kmcmLight: kmcmDark else: kmcmLight
  controls.xColorPreferences[target] =
    if nextMode == controls.configuredReaderColorMode(target):
      krcFollowTheme
    elif nextMode == kmcmLight:
      krcLight
    else:
      krcDark
  if not controls.editorView.isNil:
    controls.editorView.target.refresh()

proc changeMarkdownFontSize(controls: KosmoMarkdownControls, delta: float32) =
  if controls.isNil:
    return
  let nextSize = clamp(
    controls.xFontSize + delta,
    KosmoMarkdownMinimumFontSize,
    KosmoMarkdownMaximumFontSize,
  )
  if abs(nextSize - controls.xFontSize) <= 0.001'f32:
    return
  controls.xFontSize = nextSize
  if not controls.editorView.isNil:
    controls.editorView.target.refresh()

let
  toggleMarkdownModeAction = nimkit.actionSelector(KosmoToggleMarkdownModeAction)
  toggleMarkdownColorModeAction =
    nimkit.actionSelector(sig"kosmo.toggleMarkdownColorMode")
  decreaseMarkdownFontSizeAction =
    nimkit.actionSelector(sig"kosmo.decreaseMarkdownFontSize")
  increaseMarkdownFontSizeAction =
    nimkit.actionSelector(sig"kosmo.increaseMarkdownFontSize")
  KosmoMarkdownControlActions = nimkit.initProtocol(
    "KosmoMarkdownControlActions",
    [
      nimkit.requirement(toggleMarkdownModeAction),
      nimkit.requirement(toggleMarkdownColorModeAction),
      nimkit.requirement(decreaseMarkdownFontSizeAction),
      nimkit.requirement(increaseMarkdownFontSizeAction),
    ],
  )

protocol KosmoMarkdownControlsActionHandler of KosmoMarkdownControlActions:
  method toggleMarkdownModeAction(
      controls: KosmoMarkdownControls, args: nimkit.ActionArgs
  ) =
    discard args
    controls.toggleSelectedMarkdownMode()

  method toggleMarkdownColorModeAction(
      controls: KosmoMarkdownControls, args: nimkit.ActionArgs
  ) =
    discard args
    controls.toggleReaderColorMode(KosmoThemeTarget.Markdown)

  method decreaseMarkdownFontSizeAction(
      controls: KosmoMarkdownControls, args: nimkit.ActionArgs
  ) =
    discard args
    controls.changeMarkdownFontSize(-KosmoMarkdownFontSizeIncrement)

  method increaseMarkdownFontSizeAction(
      controls: KosmoMarkdownControls, args: nimkit.ActionArgs
  ) =
    discard args
    controls.changeMarkdownFontSize(KosmoMarkdownFontSizeIncrement)

proc newKosmoMarkdownControls(view: KosmoEditorView): KosmoMarkdownControls =
  let
    colorMode = view.effectiveAppearance().markdownColorMode()
    modeButton = nimkit.newButton("</>")
    colorModeButton = nimkit.newButton(if colorMode == kmcmLight: "Dark" else: "Light")
    decreaseFontButton = nimkit.newButton("A−")
    increaseFontButton = nimkit.newButton("A+")
    row = nimkit.newStackView(nimkit.laHorizontal)
  result = KosmoMarkdownControls(
    modeButton: modeButton,
    colorModeButton: colorModeButton,
    decreaseFontButton: decreaseFontButton,
    increaseFontButton: increaseFontButton,
    xFontSize: KosmoMarkdownDefaultFontSize,
  )
  result.editorView.target = view
  result.initBoxFields()
  discard result.withProtocol(KosmoMarkdownControlsActionHandler)
  result.styleId = KosmoMarkdownControlsStyleId
  result.accessibilityLabel = "Markdown preview controls"
  result.hidden = true

  modeButton.reservedTitles = ["</>", "MD"]
  modeButton.accessibilityLabel = "Edit Markdown source"
  modeButton.toolTip = "Edit Markdown source"
  colorModeButton.reservedTitles = ["Dark", "Light"]
  result.syncMarkdownColorButton()
  decreaseFontButton.accessibilityLabel = "Decrease Markdown font size"
  decreaseFontButton.toolTip = "Decrease Markdown font size"
  increaseFontButton.accessibilityLabel = "Increase Markdown font size"
  increaseFontButton.toolTip = "Increase Markdown font size"
  for button in [modeButton, colorModeButton, decreaseFontButton, increaseFontButton]:
    button.target = nimkit.Responder(result)
    button.setHuggingPriority(nimkit.LayoutPriorityHigh, nimkit.laHorizontal)
  modeButton.action = toggleMarkdownModeAction
  colorModeButton.action = toggleMarkdownColorModeAction
  decreaseFontButton.action = decreaseMarkdownFontSizeAction
  increaseFontButton.action = increaseMarkdownFontSizeAction

  row.spacing = 2.0'f32
  row.distribution = nimkit.svdFill
  row.addArrangedSubview(modeButton, colorModeButton)
  row.addFlexibleSpacer()
  row.addArrangedSubview(decreaseFontButton, increaseFontButton)
  result.contentView = row

proc applyKosmoSidebarStyle(pane: KosmoSidebarPane, base: nimkit.Appearance) =
  var builder = nimkit.initThemeBuilder(base.theme)
  let
    tabContext = nimkit.controlStyle(nimkit.srTab)
    selectedTabContext = nimkit.controlStyle(nimkit.srTab, {nimkit.ssSelected})
    inactiveTabSelector = nimkit.initStyleSelector(nimkit.srTab, {nimkit.ssSelected})
    activeTabSelector =
      nimkit.initStyleSelector(nimkit.srTab, {nimkit.ssSelected, nimkit.ssFocused})
    cancelButtonSelector =
      nimkit.initStyleSelector(nimkit.srButton, id = KosmoCancelSearchButtonStyleId)
    highlightedCancelButtonSelector = nimkit.initStyleSelector(
      nimkit.srButton, {nimkit.ssHighlighted}, id = KosmoCancelSearchButtonStyleId
    )
    normalTabFill =
      base.resolveFill(tabContext, nimkit.fill(nimkit.color(0.16, 0.18, 0.22, 1.0)))
    normalTabTextColor = base.resolveColor(
      tabContext, nimkit.StyleTextColor, nimkit.color(0.72, 0.74, 0.80, 1.0)
    )
    selectedTabFill = base.resolveFill(
      selectedTabContext, nimkit.fill(nimkit.color(0.18, 0.42, 0.88, 0.18))
    )
    selectedTabTextColor = base.resolveColor(
      selectedTabContext, nimkit.StyleTextColor, nimkit.color(0.22, 0.50, 0.92, 1.0)
    )
    selectedTabIndicatorFill = base.resolveFill(
      selectedTabContext,
      nimkit.fill(selectedTabTextColor),
      nimkit.StyleSelectionIndicatorFill,
    )
    inactiveTabTextColor = nimkit.color(
      normalTabTextColor.r,
      normalTabTextColor.g,
      normalTabTextColor.b,
      normalTabTextColor.a * KosmoInactiveTabTextOpacity,
    )
    inactiveTabIndicatorColor = nimkit.color(
      selectedTabTextColor.r,
      selectedTabTextColor.g,
      selectedTabTextColor.b,
      selectedTabTextColor.a * KosmoInactiveTabAccentOpacity,
    )
  builder.setStyle(inactiveTabSelector, nimkit.StyleFill, normalTabFill)
  builder.setStyle(inactiveTabSelector, nimkit.StyleTextColor, inactiveTabTextColor)
  builder.setStyle(
    inactiveTabSelector,
    nimkit.StyleSelectionIndicatorFill,
    nimkit.fill(inactiveTabIndicatorColor),
  )
  builder.setStyle(activeTabSelector, nimkit.StyleFill, selectedTabFill)
  builder.setStyle(activeTabSelector, nimkit.StyleTextColor, selectedTabTextColor)
  builder.setStyle(
    activeTabSelector, nimkit.StyleSelectionIndicatorFill, selectedTabIndicatorFill
  )
  builder.setStyle(
    cancelButtonSelector,
    nimkit.StyleFill,
    nimkit.fill(nimkit.color(0.12, 0.13, 0.16, 1.0)),
  )
  builder.setStyle(
    cancelButtonSelector, nimkit.StyleBorderColor, nimkit.color(0.38, 0.40, 0.46, 1.0)
  )
  builder.setStyle(
    cancelButtonSelector, nimkit.StyleTextColor, nimkit.color(0.88, 0.89, 0.92, 1.0)
  )
  builder.setStyle(cancelButtonSelector, nimkit.StyleBorderWidth, 1.0'f32)
  builder.setStyle(cancelButtonSelector, nimkit.StyleCornerRadius, 10.0'f32)
  builder.setStyle(
    cancelButtonSelector,
    nimkit.StyleChrome,
    nimkit.styleKeyword(nimkit.DefaultChromeName),
  )
  builder.setStyle(
    highlightedCancelButtonSelector,
    nimkit.StyleFill,
    nimkit.fill(nimkit.color(0.22, 0.23, 0.27, 1.0)),
  )
  builder.installKosmoPaneIndicatorStyle(base)
  let appearance = nimkit.Appearance(theme: builder.finish())
  pane.activeIndicator.appearance = appearance
  pane.tabs.appearance = appearance
  pane.searchPanel.cancelButton.appearance = appearance

proc hasSidebarFocus(pane: KosmoSidebarPane): bool =
  if pane.isNil or pane.observedWindow.isNil:
    return
  let window = pane.observedWindow[]
  window.firstResponder().responderChainContains(pane) or
    window.fieldEditorClient().responderChainContains(pane)

proc handleSidebarPaneKey(pane: KosmoSidebarPane, event: nimkit.KeyEvent): bool =
  if pane.dockController.isNil or not pane.hasSidebarFocus():
    return
  if pane.pendingPanePrefix:
    pane.pendingPanePrefix = false
    if event.key == nimkit.keyEscape:
      return true
    let command = event.paneCommand()
    if command in {kpcFocusLeft, kpcFocusRight}:
      pane.observedWindow[].suppressPaneShortcutText(event)
      if command == kpcFocusRight:
        discard pane.dockController[].focusFromSidebar()
      return true
  elif event.key == nimkit.keyW and event.modifiers == {nimkit.kmControl}:
    pane.pendingPanePrefix = true
    return true

proc sidebarKeyMethod(
    pane: KosmoSidebarPane, selector: nimkit.KeyEventSelector
): nimkit.DynamicMethod =
  var weakPane: BackRef[KosmoSidebarPane]
  weakPane.target = pane
  result = proc(self: nimkit.DynamicAgent, invocation: var nimkit.Invocation) =
    let event = invocation.argsAs(nimkit.KeyEvent)
    if not weakPane.isNil and weakPane{}.handleSidebarPaneKey(event):
      invocation.setResult(true)
    else:
      invocation.setResult(self.performNext(selector, event).get(false))

proc installSidebarKeys(pane: KosmoSidebarPane, target: nimkit.DynamicAgent) =
  # Handle continuations before a focused field or outline consumes their text.
  for selector in [nimkit.keyDown(), nimkitSelectors.performKeyEquivalent()]:
    discard target.pushMethod(selector, pane.sidebarKeyMethod(selector))

proc installSidebarFieldKeys(pane: KosmoSidebarPane, field: nimkit.TextField) =
  let cell = field.textFieldCell()
  var editor = cell.fieldEditorForView(field)
  if editor.isNil:
    editor = nimkit.newFieldEditor()
    let fieldEditor = editor
    let editorMethod: nimkit.DynamicMethod = proc(
        self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
    ) =
      invocation.setResult(fieldEditor)
    discard cell.replaceMethod(nimkit.fieldEditorForView(), editorMethod)
  editor.installKosmoFieldEditorCommands()
  pane.installSidebarKeys(editor)

proc updateSidebarFocus(pane: KosmoSidebarPane) =
  if pane.isNil:
    return
  let focused = pane.hasSidebarFocus()
  pane.tabs.focused = focused
  pane.activeIndicator.hidden = not focused
  pane.fileTree.showsFocusedRowHighlight = focused
  pane.searchPanel.resultsView.showsFocusedRowHighlight = focused
  if not pane.dockController.isNil:
    pane.dockController[].sidebarFocused = focused

protocol KosmoSidebarAppearanceObserver of nimkit.WindowAppearanceEvents:
  proc didChangeEffectiveAppearance(
      pane: KosmoSidebarPane, appearance: nimkit.Appearance
  ) {.slot.} =
    pane.applyKosmoSidebarStyle(appearance)

protocol KosmoSidebarFocusObserver of nimkit.WindowFocusEvents:
  proc didResignKeyWindow(pane: KosmoSidebarPane) {.slot.} =
    pane.pendingPanePrefix = false

  proc didChangeFirstResponder(
      pane: KosmoSidebarPane, previous: nimkit.Responder
  ) {.slot.} =
    discard previous
    pane.pendingPanePrefix = false
    pane.updateSidebarFocus()

proc stopObservingWindow(pane: KosmoSidebarPane) =
  if pane.isNil or pane.observedWindow.isNil:
    return
  pane.unobserveProtocol(pane.observedWindow[], nimkit.WindowAppearanceEvents)
  pane.unobserveProtocol(pane.observedWindow[], nimkit.WindowFocusEvents)
  pane.observedWindow = default(WeakRef[nimkit.Window])

proc observeWindow(pane: KosmoSidebarPane, window: nimkit.Window) =
  pane.stopObservingWindow()
  if window.isNil:
    return
  pane.observedWindow = window.unsafeWeakRef()
  pane.observeProtocol(window, nimkit.WindowAppearanceEvents)
  pane.observeProtocol(window, nimkit.WindowFocusEvents)
  pane.applyKosmoSidebarStyle(window.effectiveAppearance())
  pane.updateSidebarFocus()

protocol KosmoSidebarBrowserLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(area: KosmoSidebarBrowserArea) =
    let
      bounds = area.bounds()
      tabHeight = min(area.tabs.tabBarHeight, bounds.size.height)
    area.tabs.setFrameFromLayout(bounds)
    area.activeIndicator.setFrameFromLayout(
      nimkit.rect(
        0, tabHeight, bounds.size.width, max(bounds.size.height - tabHeight, 0)
      )
    )

protocol KosmoSidebarPaneLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(pane: KosmoSidebarPane) =
    let
      bounds = pane.bounds()
      previousHeight = pane.splitView.bounds().size.height
      contextHeight =
        if pane.setInitialDivider:
          pane.splitView.positionOfDivider(0)
        else:
          pane.contextPanel.preferredHeight()
    # Clip the full-width browser while the outer divider slides.
    let width = (if pane.slideWidth > 0: pane.slideWidth else: bounds.size.width)
    pane.splitView.setFrameFromLayout(nimkit.rect(0, 0, width, bounds.size.height))
    if bounds.size.height > 0 and (
      not pane.setInitialDivider or abs(previousHeight - bounds.size.height) > 0.001'f32
    ):
      pane.splitView.setPositionOfDivider(0, contextHeight)
      pane.setInitialDivider = true

proc newKosmoSidebarPane(
    tabs: nimkit.CompactTabView,
    fileBrowserPanel: FileBrowserPanel,
    searchPanel: KosmoFileSearchPanel,
): KosmoSidebarPane =
  let
    activeIndicator = newKosmoPaneIndicator()
    contextPanel = newKosmoContextPanel()
    splitView = nimkit.newSplitView(nimkit.laVertical)
    browserArea = KosmoSidebarBrowserArea(tabs: tabs, activeIndicator: activeIndicator)
  browserArea.initViewFields()
  browserArea.clipsToBounds = true
  browserArea.addSubview(tabs)
  browserArea.addSubview(activeIndicator)
  discard browserArea.withProtocol(KosmoSidebarBrowserLayout)
  splitView.addPane(
    contextPanel,
    minSize = KosmoContextPanelHeaderHeight,
    maxSize = KosmoContextPanelHeaderHeight,
  )
  splitView.addPane(browserArea, minSize = 160.0'f32)
  result = KosmoSidebarPane(
    contextPanel: contextPanel,
    splitView: splitView,
    tabs: tabs,
    fileTree: fileBrowserPanel.fileTree,
    searchPanel: searchPanel,
    activeIndicator: activeIndicator,
  )
  result.initViewFields()
  result.clipsToBounds = true
  result.addSubview(splitView)
  discard result.withProtocol(KosmoSidebarPaneLayout)
  result.installSidebarKeys(result)
  result.installSidebarKeys(fileBrowserPanel.fileTree)
  result.installSidebarKeys(searchPanel.resultsView)
  for field in [
    fileBrowserPanel.filterField, searchPanel.queryField, searchPanel.replacementField
  ]:
    result.installSidebarFieldKeys(field)
  result.updateSidebarFocus()

protocol KosmoStatusIconDrawing of nimkit.ViewDrawingProtocol:
  method draw(button: KosmoStatusIconButton, context: nimkit.DrawContext) =
    let
      bounds = button.bounds()
      labelContext = nimkit.controlStyle(
        nimkit.srTextField,
        classes = @[nimkit.LabelStyleClass, nimkit.LabelStatusStyleClass],
      )
      iconColor = context.appearance.resolveColor(
        labelContext, nimkit.StyleTextColor, nimkit.color(0.7, 0.7, 0.72, 1.0)
      )
      accentColor = context.appearance.resolveColor(
        nimkit.controlStyle(nimkit.srDocumentTab),
        nimkit.StyleMarkColor,
        nimkit.color(0.8, 0.3, 0.3, 1.0),
      )
      iconSize = min(15.0'f32, bounds.size.height - 8.0'f32)
      iconRect = nimkit.rect(
        (bounds.size.width - iconSize) * 0.5'f32,
        (bounds.size.height - iconSize) * 0.5'f32,
        iconSize,
        iconSize,
      )
    if button.highlighted():
      context.addRectangle(bounds, nimkit.fill(nimkit.color(1, 1, 1, 0.08)))
    context.addSvgMtsdf(iconRect, button.icon, nimkit.fill(iconColor))
    if button.selected:
      context.addRectangle(
        nimkit.rect(2, 0, bounds.size.width - 4.0'f32, 2), nimkit.fill(accentColor)
      )

proc newKosmoStatusIconButton(
    icon: nimkit.SvgMtsdfResource, title: string
): KosmoStatusIconButton =
  result = KosmoStatusIconButton(icon: icon)
  result.initButtonFields("")
  result.buttonType = nimkit.btMomentary
  result.accessibilityLabel = title
  result.toolTip = title
  result.focusable = false
  discard result.withProtocol(KosmoStatusIconDrawing)

const KosmoKeyModes = [
  KosmoKeyMode(
    identifier: "moe", title: "moe (vim)", inputPolicy: KosmoEditorInputPolicy.Vim
  ),
  KosmoKeyMode(
    identifier: "normal",
    title: "normal",
    inputPolicy: KosmoEditorInputPolicy.Native,
    forceInput: true,
  ),
]

protocol KosmoStatusBarLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(bar: KosmoStatusBar) =
    const percentageWidth = 100.0'f32
    const progressBaseWidth = 114.0'f32 + percentageWidth
    const entrySpinnerSpacing = 4.0'f32
    let bounds = bar.bounds()
    let
      choiceWidth = min(100.0'f32, max(bounds.size.width - 8.0'f32, 0.0'f32))
      choiceHeight = min(20.0'f32, max(bounds.size.height - 8.0'f32, 0.0'f32))
      choiceX = max(bounds.size.width - choiceWidth - 4.0'f32, 0.0'f32)
      choiceY = (bounds.size.height - choiceHeight) * 0.5'f32
    let reservedEntrySpacing =
      if not bar.indexEntryLabel.hidden and not bar.indexSpinner.hidden:
        entrySpinnerSpacing
      else:
        0.0'f32
    let entryWidth =
      if bar.indexEntryLabel.hidden:
        0.0'f32
      else:
        min(
          140.0'f32,
          max(
            choiceX - progressBaseWidth - KosmoStatusIconWidth - reservedEntrySpacing,
            0.0'f32,
          ),
        )
    let entrySpacing = if entryWidth > 0: reservedEntrySpacing else: 0.0'f32
    let progressWidth =
      if bar.indexProgress.hidden:
        min(KosmoStatusIconWidth, choiceX)
      else:
        min(
          progressBaseWidth + entryWidth + entrySpacing + KosmoStatusIconWidth, choiceX
        )
    let progressX = max(choiceX - progressWidth, 0.0'f32)
    let buttonWidth = min(KosmoStatusIconWidth, progressWidth)
    let buttonX = choiceX - buttonWidth
    bar.label.setFrameFromLayout(
      nimkit.rect(0, 0, max(progressX - 4.0'f32, 0.0'f32), bounds.size.height)
    )
    bar.nimdexSection.setFrameFromLayout(
      nimkit.rect(progressX, 0, progressWidth, bounds.size.height)
    )
    bar.indexEntryLabel.setFrameFromLayout(
      nimkit.rect(0, 0, entryWidth, bounds.size.height)
    )
    let buttonSize = min(buttonWidth, choiceHeight)
    bar.nimdexButton.setFrameFromLayout(
      nimkit.rect(
        buttonX - progressX + (buttonWidth - buttonSize) * 0.5'f32,
        (bounds.size.height - buttonSize) * 0.5'f32,
        buttonSize,
        buttonSize,
      )
    )
    bar.indexSpinner.setFrameFromLayout(
      nimkit.rect(entryWidth + entrySpacing, choiceY + 2, 16, 16)
    )
    bar.indexProgress.setFrameFromLayout(
      nimkit.rect(
        entryWidth + entrySpacing + 20,
        choiceY + 5,
        max(
          progressWidth - KosmoStatusIconWidth - entryWidth - entrySpacing -
            percentageWidth - 24,
          0.0'f32,
        ),
        10,
      )
    )
    bar.indexProgressLabel.setFrameFromLayout(
      nimkit.rect(
        max(buttonX - percentageWidth - progressX, 0.0'f32),
        0,
        min(percentageWidth, max(buttonX - progressX, 0.0'f32)),
        bounds.size.height,
      )
    )
    bar.keyModeChoice.setFrameFromLayout(
      nimkit.rect(choiceX, choiceY, choiceWidth, choiceHeight)
    )
    if not bar.fileButton.isNil:
      bar.fileButton.setFrameFromLayout(
        nimkit.rect(2, 0, KosmoStatusIconWidth, bounds.size.height)
      )
      bar.findButton.setFrameFromLayout(
        nimkit.rect(
          2.0'f32 + KosmoStatusIconWidth, 0, KosmoStatusIconWidth, bounds.size.height
        )
      )

proc applyKosmoStatusBarStyle(bar: KosmoStatusBar, base: nimkit.Appearance) =
  var builder = nimkit.initThemeBuilder(base.theme)
  let
    context = nimkit.controlStyle(
      nimkit.srTextField,
      id = KosmoStatusLabelStyleId,
      classes = @[nimkit.LabelStyleClass, nimkit.LabelStatusStyleClass],
    )
    selector = nimkit.initStyleSelector(
      nimkit.srTextField,
      id = KosmoStatusLabelStyleId,
      classes = @[nimkit.LabelStyleClass, nimkit.LabelStatusStyleClass],
    )
    fontSize =
      base.resolveLength(context, nimkit.StyleFontSize, nimkit.defaultFontSize())
    textInset =
      if bar.fileButton.isNil:
        8.0'f32
      else:
        2.0'f32 + KosmoStatusIconWidth * 2 + 10
  builder.setStyle(selector, nimkit.StyleFontSize, fontSize + 1.0'f32)
  builder.setStyle(selector, nimkit.StyleTextInsets, nimkit.insets(0.0'f32, textInset))
  let choiceSelector =
    nimkit.initStyleSelector(nimkit.srComboBox, id = KosmoKeyModeSelectorIdentifier)
  builder.setStyle(
    choiceSelector, nimkit.StyleFontSize, max(fontSize - 2.0'f32, 10.0'f32)
  )
  builder.setStyle(choiceSelector, nimkit.StyleTextInsets, nimkit.insets(0.0, 4.0))
  builder.setStyle(choiceSelector, nimkit.StyleIndicatorSize, 16.0'f32)
  builder.setStyle(choiceSelector, nimkit.StyleMinimumSize, nimkit.initSize(0, 20))
  let nimdexSelector =
    nimkit.initStyleSelector(nimkit.srBox, id = KosmoNimdexSectionStyleId)
  builder.setStyle(nimdexSelector, nimkit.StyleBorderWidth, 0.0'f32)
  let appearance = nimkit.Appearance(theme: builder.finish())
  bar.label.appearance = appearance
  bar.keyModeChoice.appearance = appearance
  bar.nimdexSection.appearance = appearance

protocol KosmoStatusBarAppearanceObserver of nimkit.WindowAppearanceEvents:
  proc didChangeEffectiveAppearance(
      bar: KosmoStatusBar, appearance: nimkit.Appearance
  ) {.slot.} =
    bar.applyKosmoStatusBarStyle(appearance)

proc stopObservingWindow(bar: KosmoStatusBar) =
  if bar.isNil or bar.observedWindow.isNil:
    return
  bar.unobserveProtocol(bar.observedWindow[], nimkit.WindowAppearanceEvents)
  bar.observedWindow = default(WeakRef[nimkit.Window])

proc observeWindow(bar: KosmoStatusBar, window: nimkit.Window) =
  bar.stopObservingWindow()
  if window.isNil:
    return
  bar.observedWindow = window.unsafeWeakRef()
  bar.observeProtocol(window, nimkit.WindowAppearanceEvents)
  bar.applyKosmoStatusBarStyle(window.effectiveAppearance())

proc newKosmoStatusBar(label: nimkit.Label, withSidebarButtons: bool): KosmoStatusBar =
  label.styleId = KosmoStatusLabelStyleId
  let
    menu = nimkit.newMenu("Editor keymode")
    choice = nimkit.newPopupMenuButton(KosmoKeyModes[0].title, menu)
    indexProgress = nimkit.newProgressIndicator()
    indexSpinner = nimkit.newProgressIndicator()
    indexProgressLabel = nimkit.newLabel("")
    indexEntryLabel = nimkit.newLabel("")
    playIcon = nimkit.newSvgMtsdfResource(KosmoPlayIconSvg, "kosmo-nimdex-play")
    stopIcon = nimkit.newSvgMtsdfResource(KosmoStopIconSvg, "kosmo-nimdex-stop")
    nimdexButton = newKosmoStatusIconButton(playIcon, "Start Nimdex")
    nimdexSection = nimkit.newBox()
  nimdexSection.identifier = KosmoNimdexSectionStyleId
  nimdexSection.styleId = KosmoNimdexSectionStyleId
  nimdexButton.identifier = "kosmo.nimdex.toggle"
  indexProgress.identifier = "kosmo.nimdex.progress"
  indexProgress.accessibilityLabel = "Nimdex indexing"
  indexProgress.toolTip = "Nimdex: estimated progress for the current entry point"
  indexProgress.maxValue = 100
  indexSpinner.identifier = "kosmo.nimdex.progress.spinner"
  indexSpinner.accessibilityLabel = "Nimdex indexing activity"
  indexSpinner.progressIndicatorStyle = nimkit.pisSpinning
  indexSpinner.indeterminate = true
  indexSpinner.displayedWhenStopped = false
  indexProgressLabel.identifier = "kosmo.nimdex.progress.percentage"
  indexEntryLabel.identifier = "kosmo.nimdex.progress.entrypoint"
  indexEntryLabel.hidden = true
  indexEntryLabel.alignment = nimkit.taRight
  choice.identifier = KosmoKeyModeSelectorIdentifier
  choice.styleId = KosmoKeyModeSelectorIdentifier
  choice.accessibilityLabel = "Editor keymode"
  choice.toolTip = "Editor keymode"
  choice.focusable = false
  for mode in KosmoKeyModes:
    let item = nimkit.newMenuItem(mode.title)
    item.identifier = mode.identifier
    menu.add(item)
  result = KosmoStatusBar(
    label: label,
    keyModeChoice: choice,
    indexProgress: indexProgress,
    indexSpinner: indexSpinner,
    indexProgressLabel: indexProgressLabel,
    indexEntryLabel: indexEntryLabel,
    nimdexButton: nimdexButton,
    nimdexSection: nimdexSection,
    nimdexPlayIcon: playIcon,
    nimdexStopIcon: stopIcon,
  )
  result.initViewFields()
  result.setIndexProgressHidden(true)
  result.addSubview(label)
  result.addSubview(choice)
  result.addSubview(nimdexSection)
  nimdexSection.addSubview(indexProgress)
  nimdexSection.addSubview(indexSpinner)
  nimdexSection.addSubview(indexProgressLabel)
  nimdexSection.addSubview(indexEntryLabel)
  nimdexSection.addSubview(nimdexButton)
  if withSidebarButtons:
    result.fileButton = newKosmoStatusIconButton(
      nimkit.newSvgMtsdfResource(KosmoFilesIconSvg, "kosmo-status-files"), "Files"
    )
    result.findButton = newKosmoStatusIconButton(
      nimkit.newSvgMtsdfResource(KosmoFindIconSvg, "kosmo-status-find"), "Find"
    )
    result.addSubview(result.fileButton)
    result.addSubview(result.findButton)
  discard result.withProtocol(KosmoStatusBarLayout)

proc syncKeyModeChoices(controller: KosmoDockController) =
  var selectedMode = KosmoKeyModes[0]
  for mode in KosmoKeyModes:
    if mode.inputPolicy == controller.editorInputPolicy:
      selectedMode = mode
      break
  for host in controller.hosts:
    let choice = host.contentView.viewWithIdentifier(KosmoKeyModeSelectorIdentifier)
    if choice of nimkit.PopupMenuButton:
      let button = nimkit.PopupMenuButton(choice)
      for item in button.menu().items():
        let selected = item.identifier() == selectedMode.identifier
        let state = if selected: nimkit.bsOn else: nimkit.bsOff
        if item.state() != state:
          item.state = state
      if button.title() != selectedMode.title:
        button.title = selectedMode.title

proc selectKeyMode(self: nimkit.DynamicAgent, invocation: var nimkit.Invocation) =
  let
    bar = KosmoStatusBar(self)
    controller = bar.dockController{}
    sender = invocation.argsAs(nimkit.ActionArgs).sender
  if not controller.isNil and not controller.frontend.isNil and sender of nimkit.MenuItem:
    let identifier = nimkit.MenuItem(sender).identifier()
    for mode in KosmoKeyModes:
      if mode.identifier == identifier:
        let frontend = controller.frontend[]
        frontend.setEditorInputPolicy(mode.inputPolicy)
        frontend.setForceInputMode(mode.forceInput)
        break
  invocation.setResult(())

proc configureKeyModeChoice(bar: KosmoStatusBar, controller: KosmoDockController) =
  bar.dockController.set(controller, controller.backRefs)
  let action = nimkit.actionSelector(sig"kosmo.selectKeyMode")
  discard bar.replaceMethod(action, nimkit.DynamicMethod(selectKeyMode))
  for index in 0 ..< KosmoKeyModes.len:
    let item = bar.keyModeChoice.menu()[index]
    item.action = action
    item.target = nimkit.Responder(bar)
  controller.syncKeyModeChoices()

proc configureNimdexButton(bar: KosmoStatusBar, controller: KosmoDockController) =
  bar.syncNimdexButton(controller.editor.nimdexRequested())
  bar.nimdexButton.action = nimkit.actionSelector(sig"kosmo.toggleNimdex")
  bar.nimdexButton.target = nimkit.newActionTarget(bar.nimdexButton.action, bar) do(
    bar: KosmoStatusBar, sender: nimkit.DynamicAgent
  ):
    let controller = bar.dockController{}
    if controller.isNil:
      return
    let editor = controller.editor
    if controller.frontend.isNil:
      return
    let frontend = controller.frontend[]
    let running = editor.nimdexRequested()
    if running:
      editor.disconnectNimdex()
    else:
      var command = editor.nimLspConfiguration().command
      if not frontend.xWindowManager.isNil:
        command = frontend.xWindowManager{}.config.nimLspCommand
      if command.len == 0:
        if frontend.showSettings() and not frontend.xSettingsWindow.isNil:
          let tabs = frontend.xSettingsWindow.contentView().viewWithIdentifier(
              KosmoSettingsTabsIdentifier
            )
          if tabs of nimkit.TabView:
            let tabView = nimkit.TabView(tabs)
            for index in 0 ..< tabView.len:
              if tabView[index].identifier() == KosmoNimdexSettingsTabIdentifier:
                tabView.selectedIndex = index
                break
        return
      let error = editor.connectNimdex(command)
      if error.len > 0:
        bar.label.text = error
        bar.label.toolTip = error
        return
    bar.syncNimdexButton(editor.nimdexRequested())
    for host in controller.hosts:
      if not host.statusLabel.isNil and host.statusLabel.superview() of KosmoStatusBar:
        KosmoStatusBar(host.statusLabel.superview()).syncNimdexButton(
          editor.nimdexRequested()
        )

proc sidebarSliding(content: KosmoContentView): bool =
  not content.sidebarAnimation.isNil and content.sidebarAnimation.isRunning()

proc sidebarVisible(frontend: KosmoApplication): bool =
  if not frontend.hasFileBrowser():
    return
  if frontend.documentView.sidebarSliding():
    return frontend.documentView.sidebarOpening
  not frontend.splitView.isPaneCollapsed(0)

proc syncSidebarButtons(frontend: KosmoApplication) =
  if frontend.isNil or frontend.documentView.isNil:
    return
  let bar = frontend.documentView.statusBar
  if bar.isNil or bar.fileButton.isNil:
    return
  let visible = frontend.sidebarVisible()
  bar.fileButton.selected = visible and frontend.sidebarTabs.selectedIndex == 0
  bar.findButton.selected = visible and frontend.sidebarTabs.selectedIndex == 1
  bar.fileButton.toolTip = if bar.fileButton.selected: "Hide Files" else: "Show Files"
  bar.findButton.toolTip = if bar.findButton.selected: "Hide Find" else: "Show Find"
  bar.fileButton.needsDisplay = true
  bar.findButton.needsDisplay = true

protocol KosmoEditorPaneLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(pane: KosmoEditorPane) =
    let
      bounds = pane.bounds()
      tabHeight = min(KosmoTabBarHeight, bounds.size.height)
      markdownToolbarVisible =
        not pane.markdownControls.isNil and not pane.markdownControls.hidden
      markdownToolbarHeight =
        if markdownToolbarVisible:
          min(KosmoMarkdownControlsHeight, max(bounds.size.height - tabHeight, 0.0'f32))
        else:
          0.0'f32
      contentTop = tabHeight + markdownToolbarHeight
      contentHeight = max(bounds.size.height - contentTop, 1.0'f32)
      commandBarHeight = min(
        monoTextMetrics(pane.commandBar).lineHeight * KosmoCommandBarLineHeightMultiplier,
        contentHeight,
      )
    pane.documentTabs.setFrameFromLayout(
      nimkit.rect(0, 0, bounds.size.width, tabHeight)
    )
    if not pane.contentView.isNil:
      pane.contentView.setFrameFromLayout(
        nimkit.rect(0, contentTop, bounds.size.width, contentHeight)
      )
    pane.commandBar.setFrameFromLayout(
      nimkit.rect(
        0,
        max(contentTop, bounds.size.height - commandBarHeight),
        bounds.size.width,
        commandBarHeight,
      )
    )
    pane.commandBar.gridOffset = nimkit.initPoint(
      pane.commandBar.gridOffset.x, pane.commandBar.commandBarTextVerticalOffset()
    )
    pane.activeIndicator.setFrameFromLayout(
      nimkit.rect(0, contentTop, bounds.size.width, contentHeight)
    )
    if not pane.markdownControls.isNil:
      pane.markdownControls.setFrameFromLayout(
        nimkit.rect(0, tabHeight, bounds.size.width, markdownToolbarHeight)
      )
    if pane.contentView == nimkit.View(pane.editorView):
      pane.editorView.refresh()
    pane.syncPopupMenu()

proc setContentView(pane: KosmoEditorPane, contentView: nimkit.View) =
  if pane.isNil or contentView.isNil or pane.contentView == contentView:
    return
  let owner = pane.window()
  let transferFocus =
    owner of nimkit.Window and not pane.contentView.isNil and
    nimkit.Window(owner).firstResponder().responderChainContains(pane.contentView)
  if pane.contentView.isNil:
    pane.addSubview(contentView, positioned = nimkit.svpBelow)
  elif not pane.replaceSubview(pane.contentView, contentView):
    pane.addSubview(contentView, positioned = nimkit.svpBelow)
  pane.contentView = contentView
  if contentView != nimkit.View(pane.editorView):
    pane.commandBar.hidden = true
  pane.setNeedsLayout()
  if transferFocus:
    var responder = nimkit.Responder(contentView)
    if not pane.dockGroup.isNil:
      let group = pane.dockGroup[]
      let document = group.documentForIdentifier(group.selectedTabIdentifier)
      if not document.isNil and document.contentView == contentView and
          not document.preferredFirstResponder.isNil:
        responder = nimkit.Responder(document.preferredFirstResponder)
    discard nimkit.Window(owner).makeFirstResponder(responder)
  if not pane.editorView.isNil and not pane.editorView.tabsDelegate.isNil and
      not pane.editorView.tabsDelegate.dockController.isNil:
    pane.editorView.tabsDelegate.dockController[].scheduleMarkdownPreviewReconcile()

proc dispatchContentEditingCommand(
    pane: KosmoEditorPane, args: nimkit.TryToPerformArgs
): bool =
  let command = args.selector.nativeEditingCommand()
  if command.isNone or pane.contentView == nimkit.View(pane.editorView):
    return
  let selector = command.get()
  # Retry Kosmo's namespaced shortcut as a native command within the visible
  # content. This also reaches text views created lazily by document viewers.
  let owner = pane.window()
  if owner of nimkit.Window:
    let focused = nimkit.Window(owner).firstResponder()
    if focused.responderChainContains(pane):
      let claimsCommand = proc(target: nimkit.Responder): bool =
        # A local action claims the command even if tryToPerform returns false.
        target.tryToPerform(selector, args.sender) or
          not target.localMethod(selector).isNil
      let handledBy =
        focused.responderChain(nimkit.Responder(pane)).findFirst(claimsCommand)
      if handledBy.isSome:
        return true
  # Container focus uses the document's preferred responder, just as tab
  # activation does. Markdown buffer previews are hosted directly by the pane.
  var preferred: nimkit.Responder
  if pane.contentView == nimkit.View(pane.markdownView):
    preferred = pane.markdownView.textView()
  elif not pane.dockGroup.isNil:
    let group = pane.dockGroup[]
    let document = group.documentForIdentifier(group.selectedTabIdentifier)
    if not document.isNil:
      preferred = document.preferredFirstResponder
  if not preferred.isNil:
    discard preferred.tryToPerform(selector, args.sender)
  # Unsupported edits belong to the visible document too. In particular,
  # pasting into a reader must never modify the hidden Moe buffer.
  true

protocol KosmoEditorPaneEvents of nimkit.ResponderEventProtocol:
  method mouseDown(pane: KosmoEditorPane, event: nimkit.MouseEvent): bool =
    if event.button != nimkit.mbPrimary or pane.dockGroup.isNil or pane.contentView.isNil or
        not pane.contentView.frame().contains(event.location):
      return
    let handler = pane.editorView.tabsDelegate
    if handler.isNil or handler.dockController.isNil:
      return
    handler.dockController[].focusGroup(pane.dockGroup[])

protocol KosmoPaneHost of KosmoPaneHostProtocol:
  method handleReaderPaneKey(pane: KosmoEditorPane, event: nimkit.KeyEvent): bool =
    pane.editorView.handlePaneKey(event)

  method handleTerminalPaneCommand(
      pane: KosmoEditorPane, command: KosmoPaneCommand
  ): bool =
    let handler = pane.editorView.tabsDelegate
    if not pane.dockGroup.isNil and not handler.isNil and
        not handler.dockController.isNil:
      return handler.dockController[].performPaneCommand(pane.dockGroup[], command)

protocol KosmoEditorPaneCommandDispatch of nimkit.ResponderCommandDispatchProtocol:
  method dispatchCommand(pane: KosmoEditorPane, args: nimkit.TryToPerformArgs): bool =
    if pane.dockGroup.isNil:
      return false
    let group = pane.dockGroup[]
    if group.editorView.tabsDelegate.isNil or
        group.editorView.tabsDelegate.dockController.isNil:
      return false
    let controller = group.editorView.tabsDelegate.dockController[]
    if pane.dispatchContentEditingCommand(args):
      return true
    if ($args.selector.name).isEditingAction():
      group.editorView.selectVisibleBuffer(
        group.editorView.visibleTabs(group.editorView.editor.tabs())
      )
    let panelNumber = args.selector.focusPanelNumber()
    if panelNumber > 0:
      discard controller.focusPanel(panelNumber)
      return true
    case $args.selector.name
    of KosmoNewFileAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].newEditorTab()
    of KosmoOpenFileAction:
      if not controller.frontend.isNil:
        controller.frontend[].chooseFile()
    of KosmoOpenProjectAction:
      if not controller.frontend.isNil and not controller.frontend[].xWindowManager.isNil:
        controller.frontend[].xWindowManager{}.chooseProject()
    of KosmoQuickOpenAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showQuickOpen()
    of KosmoNewTerminalAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].newTerminal()
    of KosmoShowTerminalAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showTerminal()
    of KosmoShowGitHubAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showGitHub()
    of KosmoShowAgentAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showAgentSessions()
    of KosmoShowGitDiffAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showGitDiff()
    of KosmoSaveAction:
      controller.saveCurrentPaneTab(group)
    of KosmoCloseTabAction:
      controller.closeCurrentPaneTab(group)
    of KosmoCloseWindowAction:
      discard controller.closeWindow(group.window)
    of KosmoQuitAction:
      if not controller.frontend.isNil:
        controller.frontend[].requestQuit()
    of KosmoPreviousTabAction:
      controller.selectRelativePaneTab(group, -1)
    of KosmoNextTabAction:
      controller.selectRelativePaneTab(group, 1)
    of KosmoSplitHorizontalAction:
      discard controller.splitCurrentPaneTab(group, nimkit.dpBottom)
    of KosmoSplitVerticalAction:
      discard controller.splitCurrentPaneTab(group, nimkit.dpRight)
    of KosmoShowFileExplorerAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showFileExplorer()
    of KosmoRevealActiveFileAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].revealActiveFile()
    of KosmoFindInFilesAction, KosmoReplaceInFilesAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showFindInFiles(
          replacing = $args.selector.name == KosmoReplaceInFilesAction
        )
    of KosmoShowSettingsAction:
      if not controller.frontend.isNil:
        discard controller.frontend[].showSettings()
    of KosmoToggleMarkdownModeAction:
      let markdownId = group.editorView.selectedMarkdownTabId()
      if markdownId.isNone:
        return false
      if group.editorView.toggleMarkdownMode(markdownId.get):
        if not group.window.isNil:
          discard group.window.makeFirstResponder(nimkit.Responder(pane.contentView))
      else:
        return false
    of KosmoFocusToolbarAction:
      # Route through the pane as well as the content view so pane-hosted tools
      # in detached windows can toggle focus to their toolbars.
      return controller.focusToolToolbar()
    of KosmoHintOpenUrlAction:
      return controller.showHintMode(khkLink, khaOpen)
    of KosmoHintOpenPathAction:
      return controller.showHintMode(khkPath, khaOpen)
    of KosmoHintCopyWordAction:
      return controller.showHintMode(khkWord, khaCopy)
    of KosmoHintCopyHashAction:
      return controller.showHintMode(khkHash, khaCopy)
    of KosmoHintInsertAction:
      return controller.showHintMode(khkPath, khaInsert)
    of KosmoCopyAction:
      group.editorView.editorCopy()
    of KosmoCutAction:
      group.editorView.editorCut()
    of KosmoPasteAction:
      group.editorView.editorPaste()
    of KosmoSelectAllAction:
      discard group.editorView.editor.selectAll()
      group.editorView.refresh()
    of KosmoUndoAction:
      discard group.editorView.editor.undo()
      group.editorView.refresh()
    of KosmoRedoAction:
      discard group.editorView.editor.redo()
      group.editorView.refresh()
    else:
      return false
    true

proc localMarkdownLinkPath(pane: KosmoEditorPane, url: urls.Url): string =
  if not url.isFileUrl() or (not url.hasScheme() and url.host().len > 0):
    return
  let path = url.localFilePath(pane.markdownView.imageBasePath)
  if path.len > 0:
    result = absolutePath(path)

protocol KosmoMarkdownLinkDelegate of nimkit.TextViewDelegateProtocol:
  method tvClickedLink(
      handler: KosmoMarkdownLinkHandler,
      textView: nimkit.TextView,
      link: string,
      range: nimkit.TextRange,
  ): bool =
    let pane = handler.pane.target
    if pane.isNil:
      return
    let
      attachment = textView.attachmentAtIndex(int(range.location)).attachment
      url = urls.initUrl(link)
      isWebLink = url.isHttpUrl()
      path = pane.localMarkdownLinkPath(url)
    # A click on a local raster attachment can use the full-size image tab.
    # Preserve the existing behavior for embedded diagrams and remote media.
    if attachment.identifier.len > 0 and not path.isRasterImagePath():
      return true
    if not isWebLink and path.len == 0:
      return link.len > 0
    if not isWebLink and not fileExists(path) and not dirExists(path):
      return false
    if pane.dockGroup.isNil:
      return false
    let group = pane.dockGroup[]
    if group.editorView.tabsDelegate.dockController.isNil:
      return false
    let controller = group.editorView.tabsDelegate.dockController[]
    if controller.frontend.isNil:
      return false
    if isWebLink:
      return controller.frontend[].application.workspace().openUrl(url).succeeded
    controller.frontend[].openPath(path)

proc attachMarkdownLinkHandler(view: KosmoMarkdownView, pane: KosmoEditorPane) =
  let handler = KosmoMarkdownLinkHandler()
  handler.pane.target = pane
  discard handler.withProtocol(KosmoMarkdownLinkDelegate)
  view.textView().delegate = handler

proc searchField*(view: KosmoMarkdownView): nimkit.TextField =
  view.search.bar.queryField()

proc searchVisible*(view: KosmoMarkdownView): bool =
  view.search.searchVisible()

proc searchMatchCount*(view: KosmoMarkdownView): int =
  view.search.searchMatchCount()

proc showSearch*(view: KosmoMarkdownView): bool {.discardable.} =
  view.search.showSearch()

proc revealPendingMarkdownSearch(view: KosmoMarkdownView) =
  if view.pendingSearchRange.isSome:
    # The layout completion signal invalidates the editor's measurement before
    # its document frame grows. Update that frame before scrolling to the match.
    view.layoutSubtreeIfNeeded()
    if view.isMarkdownLayoutPending():
      return
    let range = view.pendingSearchRange.get
    if revealTextMatch(view.textView(), view.scrollView(), range):
      view.pendingSearchRange = none(nimkit.TextRange)
      view.selectMarkdownRange(range)

proc renderedFileSearchRange(
    view: KosmoMarkdownView, match: filesearch.FileSearchMatch
): Option[nimkit.TextRange] =
  let
    column = clamp(match.column - 1, 0, match.lineText.len)
    stop = clamp(column + match.matchLength, column, match.lineText.len)
    query = match.lineText[column ..< stop]
    source = view.markdown()
  if query.len == 0:
    return
  var lineStart = 0
  for line in 1 ..< match.line:
    discard line
    let newline = source.find('\n', lineStart)
    if newline < 0:
      return
    lineStart = newline + 1
  let matchStop = lineStart + stop
  if matchStop > source.len:
    return
  # Markdown removes delimiters and link destinations from the displayed text.
  # Count rendered occurrences through this source match, rather than counting
  # raw file matches or treating source columns as displayed rune offsets.
  let
    prefix = nimkit
      .markdownTextStorage(
        source[0 ..< matchStop],
        style = view.markdownStyle(),
        config = view.markdownConfig(),
        syntaxHighlighter = nil,
      )
      .stringValue()
    occurrence = plainSearchRanges(prefix, query).len - 1
    ranges = plainSearchRanges(view.textView().stringValue(), query)
  if occurrence in 0 ..< ranges.len:
    result = some(ranges[occurrence])

proc revealPendingFileSearchMatch(view: KosmoMarkdownView) =
  if view.pendingFileSearchMatch.isNone or view.isMarkdownParsing():
    return
  let match = view.pendingFileSearchMatch.get
  view.pendingFileSearchMatch = none(filesearch.FileSearchMatch)
  view.pendingSearchRange = view.renderedFileSearchRange(match)
  view.revealPendingMarkdownSearch()

proc revealFileSearchMatch(view: KosmoMarkdownView, match: filesearch.FileSearchMatch) =
  view.pendingSearchRange = none(nimkit.TextRange)
  view.pendingFileSearchMatch = some(match)
  view.revealPendingFileSearchMatch()

proc markdownSearchDidParse(view: KosmoMarkdownView, workerThreadId: int) {.slot.} =
  discard workerThreadId
  let fileMatch = view.pendingFileSearchMatch
  view.search.refreshSearch()
  view.pendingFileSearchMatch = fileMatch
  view.revealPendingFileSearchMatch()

proc markdownSearchDidLayout(
    view: KosmoMarkdownView, snapshot: nimkit.TextLayoutSnapshot
) {.slot.} =
  discard snapshot
  view.revealPendingMarkdownSearch()

protocol MarkdownSearchHost of TextSearchHostProtocol:
  method textSearchSources(view: KosmoMarkdownView): seq[string] =
    @[view.textView().stringValue()]

  method revealTextSearchMatch(view: KosmoMarkdownView, match: KosmoViewerMatch) =
    view.pendingFileSearchMatch = none(filesearch.FileSearchMatch)
    view.pendingSearchRange = some(match.range)
    view.revealPendingMarkdownSearch()

  method clearTextSearchMatch(view: KosmoMarkdownView) =
    view.pendingSearchRange = none(nimkit.TextRange)
    view.pendingFileSearchMatch = none(filesearch.FileSearchMatch)
    view.selectMarkdownRange(nimkit.initTextRange(0, 0))

protocol MarkdownReaderPresentation of KosmoReaderPresentationProtocol:
  method readerThemeTarget(view: KosmoMarkdownView): Option[KosmoThemeTarget] =
    some(KosmoThemeTarget.Markdown)

  method applyReaderStyle(view: KosmoMarkdownView, style: nimkit.MarkdownStyle) =
    view.markdownStyle = style

proc markdownHintWorkingDirectory(view: KosmoMarkdownView): string =
  if not view.editorView.isNil:
    view.editorView.target.editor.workingDirectory()
  else:
    getCurrentDir()

protocol KosmoMarkdownHintSurface of KosmoHintSurfaceProtocol:
  method showKosmoHintMode(view: KosmoMarkdownView, args: KosmoHintModeArgs): bool =
    ## Present hint markers over rendered Markdown text. Embedded code blocks
    ## are separate text views and stay unhinted for now. Terminal insertion is
    ## declined; only the focused terminal attaches the insert hook.
    if view.isNil or not args.kosmoHintActionSupported():
      return false
    let
      textView = view.textView()
      workingDirectory = view.markdownHintWorkingDirectory()
    presentKosmoHints(
      textView, textView.collectTextViewHints(args.kind, workingDirectory)
    ) do(hint: KosmoHint):
      discard runKosmoHintAction(hint, args.action, args.activation)

proc newKosmoMarkdownView(editorView: KosmoEditorView): KosmoMarkdownView =
  result = KosmoMarkdownView()
  result.initMarkdownViewFields(syntaxHighlighter = nimkit.matterSyntaxHighlighter)
  result.scrollView().controlScrollMultiplier = KosmoControlScrollMultiplier
  discard result.withProtocol(MarkdownReaderPresentation)
  discard result.withProtocol(KosmoMarkdownHintSurface)
  discard result.withProtocol(MarkdownToolbarFocus)
  discard result.withProtocol(MarkdownSearchHost)
  result.matterGrammarSources = editorView.editor.viewerGrammarSources()
  result.previewGrammarRevision = editorView.editor.viewerGrammarRevision()
  result.editorView.target = editorView
  result.search = newKosmoViewerSearch(result, "Markdown")
  result.connect(nimkit.markdownDidFinishParsing, result, markdownSearchDidParse)
  result.textView().layoutManager().connect(
    nimkit.layoutDidComplete, result, markdownSearchDidLayout
  )
  let keyEquivalentMethod: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    let event = invocation.argsAs(nimkit.KeyEvent)
    let markdownView = KosmoMarkdownView(self)
    if markdownView.search.handleSearchKey(event):
      invocation.setResult(true)
    elif markdownView.handleHostHelpKey(event):
      invocation.setResult(true)
    elif markdownView.handleMarkdownPaneKey(event):
      invocation.setResult(true)
    else:
      invocation.setResult(markdownView.handleMarkdownNavigationKey(event))
  discard
    result.replaceMethod(nimkitSelectors.performKeyEquivalent(), keyEquivalentMethod)

proc openImageTab(view: KosmoEditorView, path: string, temporary: bool): bool =
  if view.dockGroup.isNil or view.tabsDelegate.isNil or
      view.tabsDelegate.dockController.isNil:
    return
  let
    controller = view.tabsDelegate.dockController[]
    resolved = resolvedEditorFilePath(path, view.editor.workingDirectory())
    identifier = "kosmo.image." & resolved
  for group in controller.groups:
    let document = group.documentForIdentifier(identifier)
    if not document.isNil:
      if not temporary:
        document.styleClasses.setLen(0)
      controller.activatePaneTab(group, identifier)
      return true

  let
    panel = newKosmoImageView(resolved)
    weakController = controller.unsafeWeakRef()
  let keyHandler: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    if not weakController.isNil:
      for group in weakController[].groups:
        if group.selectedTabIdentifier == identifier:
          invocation.setResult(
            group.editorView.handlePaneKey(invocation.argsAs(nimkit.KeyEvent))
          )
          return
  discard panel.replaceMethod(nimkitSelectors.performKeyEquivalent(), keyHandler)
  let document = newKosmoPaneDocument(
    identifier,
    resolved.lastPathPart(),
    panel,
    tooltip = resolved,
    onClose = proc(document: KosmoPaneDocument): bool =
      KosmoImageView(document.contentView).close()
      true,
  )
  if temporary:
    document.styleClasses.add KosmoPreviewTabStyleClass
  result = controller.openPaneDocument(view.dockGroup[], document)
  if result:
    view.closeImagePreview(keep = identifier)
  else:
    panel.close()

proc openHelpDocument(view: KosmoEditorView): bool =
  if view.isNil or view.dockGroup.isNil or view.tabsDelegate.dockController.isNil:
    return
  let controller = view.tabsDelegate.dockController[]
  for group in controller.groups:
    if not group.documentForIdentifier(KosmoHelpTabIdentifier).isNil:
      controller.activatePaneTab(group, KosmoHelpTabIdentifier)
      return true

  let
    group = view.dockGroup[]
    helpView = newKosmoMarkdownView(view)
  helpView.markdown = view.editor.helpText()
  let document = newKosmoPaneDocument(
    identifier = KosmoHelpTabIdentifier,
    title = "Moe Help",
    contentView = helpView,
    preferredFirstResponder = helpView.textView(),
    tooltip = "Moe Help",
    onActivate = proc(document: KosmoPaneDocument, hostPane: nimkit.View) =
      let pane = KosmoEditorPane(hostPane)
      let helpView = KosmoMarkdownView(document.contentView)
      helpView.editorView.target = pane.editorView
      helpView.attachMarkdownLinkHandler(pane)
      helpView.markdownStyle = pane.markdownControls.markdownPresentationStyle(),
  )
  controller.openPaneDocument(group, document, insertAfterSelected = true)

proc openConfigDocument(view: KosmoEditorView): bool =
  if view.isNil or view.dockGroup.isNil or view.tabsDelegate.dockController.isNil:
    return
  let controller = view.tabsDelegate.dockController[]
  for group in controller.groups:
    if not group.documentForIdentifier(KosmoConfigTabIdentifier).isNil:
      controller.activatePaneTab(group, KosmoConfigTabIdentifier)
      return true

  view.syncTabs(view.editor.tabs())
  if not view.editor.openConfigViewer():
    return
  let group = view.dockGroup[]
  let editor = view.editor
  let document = newKosmoPaneDocument(
    identifier = KosmoConfigTabIdentifier,
    title = "Moe Config",
    contentView = view,
    preferredFirstResponder = view,
    tooltip = "Moe Config",
    onActivate = proc(document: KosmoPaneDocument, hostPane: nimkit.View) =
      let pane = KosmoEditorPane(hostPane)
      document.contentView = pane.editorView
      document.preferredFirstResponder = pane.editorView
      discard editor.focusConfigViewer(),
    onClose = proc(document: KosmoPaneDocument): bool =
      discard document
      editor.closeConfigViewer()
      true,
  )
  controller.openPaneDocument(
    group, document, insertAfterSelected = true, preserveVisibleTabs = true
  )

proc showOutputDocument(view: KosmoEditorView, text: string, keepFocus: bool): bool =
  if view.isNil or view.dockGroup.isNil or view.tabsDelegate.dockController.isNil:
    return
  let controller = view.tabsDelegate.dockController[]
  let source = controller.activeGroup
  if not keepFocus:
    discard view.editor.focusTextWindow()
  for group in controller.groups:
    let document = group.documentForIdentifier(KosmoOutputTabIdentifier)
    if not document.isNil:
      nimkit.TextView(document.preferredFirstResponder).stringValue = text
      if not keepFocus:
        controller.activatePaneTab(group, document.identifier)
      return true
  let output = nimkit.newTextView(text)
  output.editable = false
  let scroll = nimkit.newScrollView(documentView = output)
  scroll.controlScrollMultiplier = KosmoControlScrollMultiplier
  let document = newKosmoPaneDocument(
    KosmoOutputTabIdentifier,
    "Command Output",
    scroll,
    output,
    tooltip = "Build and command output",
  )
  let previous = source.selectedTabIdentifier
  result = controller.openPaneDocument(source, document, insertAfterSelected = true)
  if result and keepFocus:
    controller.activatePaneTab(source, previous)

proc openRecoveryDocument(view: KosmoEditorView): bool =
  if view.isNil or view.dockGroup.isNil or view.tabsDelegate.dockController.isNil:
    return
  let controller = view.tabsDelegate.dockController[]
  discard view.editor.focusTextWindow()
  for group in controller.groups:
    let document = group.documentForIdentifier(KosmoRecoveryTabIdentifier)
    if not document.isNil:
      KosmoRecoveryView(document.contentView).refresh()
      controller.activatePaneTab(group, document.identifier)
      return true
  let editor = view.editor
  let recoveryView = newKosmoRecoveryView(editor)
  var host: BackRef[KosmoDockController]
  host.set(controller, controller.backRefs)
  recoveryView.onRestore = proc(copyPath: string): FileOpenResult =
    result = editor.restoreRecoveryCopy(copyPath)
    if result.loaded and not host.isNil and not host{}.activeGroup.isNil:
      let active = host{}.activeGroup.editorView
      discard active.adoptActiveBuffer()
      let group = host{}.activeGroup
      if not group.isNil and group.editorView.selectedBufferId.isSome:
        host{}.activatePaneTab(
          group, group.editorView.selectedBufferId.get.tabIdentifier
        )
      active.refresh()
  let document = newKosmoPaneDocument(
    KosmoRecoveryTabIdentifier,
    "Recovered Work",
    recoveryView,
    preferredFirstResponder = recoveryView.preferredResponder(),
    tooltip = "Preserved unsaved work",
  )
  controller.openPaneDocument(
    controller.activeGroup, document, insertAfterSelected = true
  )

proc rebaseMarkdownPreviewAccess(controller: KosmoDockController) =
  var ordered: seq[tuple[pane: KosmoEditorPane, index: int, stamp: uint64]]
  for group in controller.groups:
    if not group.pane.isNil:
      for index, preview in group.pane.markdownPreviews:
        ordered.add (group.pane, index, preview.lastUsed)
  ordered.sort do(left, right: auto) -> int:
    cmp(left.stamp, right.stamp)
  for index, item in ordered:
    item.pane.markdownPreviews[item.index].lastUsed = uint64(index + 1)
  controller.markdownPreviewAccessClock = uint64(ordered.len)

proc touchMarkdownPreview(
    controller: KosmoDockController, pane: KosmoEditorPane, index: int
) =
  if controller.isNil:
    return
  if controller.markdownPreviewAccessClock == high(uint64):
    controller.rebaseMarkdownPreviewAccess()
  inc controller.markdownPreviewAccessClock
  pane.markdownPreviews[index].lastUsed = controller.markdownPreviewAccessClock
  controller.watchMarkdownPreview(pane.markdownPreviews[index].view)

proc markdownViewForBuffer(
    pane: KosmoEditorPane, id: KosmoBufferId
): KosmoMarkdownView =
  let controller =
    if pane.editorView.tabsDelegate.dockController.isNil:
      nil
    else:
      pane.editorView.tabsDelegate.dockController[]
  for index in 0 ..< pane.markdownPreviews.len:
    if pane.markdownPreviews[index].bufferId == id:
      let cached = pane.markdownPreviews[index]
      result = cached.view
      pane.markdownPreviews.delete(index)
      pane.markdownPreviews.add cached
      controller.touchMarkdownPreview(pane, pane.markdownPreviews.high)
      return
  if pane.markdownPreviews.len == 0 and
      pane.markdownView notin pane.markdownRetiringViews:
    result = pane.markdownView
  else:
    result = newKosmoMarkdownView(pane.editorView)
    result.attachMarkdownLinkHandler(pane)
  pane.markdownPreviews.add KosmoMarkdownPreview(bufferId: id, view: result)
  controller.touchMarkdownPreview(pane, pane.markdownPreviews.high)

proc popupItemText(item: KosmoPopupMenuItem): string =
  if item.detail.len == 0:
    return item.title
  item.title & "    " & item.detail

proc syncPopupMenu(pane: KosmoEditorPane) =
  if pane.isNil or pane.popupList.isNil or pane.editorView.isNil:
    return
  let menu =
    if pane.contentView == nimkit.View(pane.editorView):
      pane.editorView.editor.popupMenu()
    else:
      none(KosmoPopupMenu)
  pane.popupMenuState = menu
  pane.popupList.hidden = menu.isNone
  pane.popupList.needsDisplay = true
  if menu.isNone:
    pane.popupHighlightedIndex = -1
    return

  let
    popup = menu.get
    metrics = pane.editorView.monoTextMetrics()
    rowHeight = max(metrics.lineHeight, 22.0'f32)
    paneBounds = pane.bounds()
  var longestItemWidth = 0
  for item in popup.items:
    longestItemWidth = max(longestItemWidth, popupItemText(item).runeLen)
  let
    visibleCount = min(
      min(max(popup.maxVisibleItems, 1), popup.items.len),
      max(int(floor(paneBounds.size.height / rowHeight)), 1),
    )
    popupHeight = min(visibleCount.float32 * rowHeight, paneBounds.size.height)
    popupWidth = min(
      max(200.0'f32, longestItemWidth.float32 * metrics.cellWidth + 28.0'f32),
      paneBounds.size.width,
    )
    (anchorX, anchorY) = block:
      case popup.kind
      of KosmoPopupMenuKind.Completion:
        (
          pane.editorView.frame.origin.x + popup.anchorColumn.float32 * metrics.cellWidth,
          pane.editorView.frame.origin.y +
            (popup.anchorRow.float32 + 1.0'f32) * metrics.lineHeight +
            pane.editorView.gridOffset.y,
        )
      of KosmoPopupMenuKind.CommandCompletion:
        (pane.commandBar.frame.origin.x, pane.commandBar.frame.origin.y - popupHeight)
    x = anchorX.clamp(0.0'f32, max(paneBounds.size.width - popupWidth, 0.0'f32))
    initialY =
      if popup.kind == KosmoPopupMenuKind.Completion and
          anchorY + popupHeight > paneBounds.size.height:
        anchorY - popupHeight - metrics.lineHeight
      else:
        anchorY
    y = initialY.clamp(0.0'f32, max(paneBounds.size.height - popupHeight, 0.0'f32))
  pane.popupList.setFrameFromLayout(nimkit.rect(x, y, popupWidth, popupHeight))

protocol EditorPopupDataSource of nimkit.PopupListDataSource:
  method totalCount(pane: KosmoEditorPane, popupList: nimkit.PopupListView): int =
    if pane.popupMenuState.isSome: pane.popupMenuState.get.items.len else: 0

  method visibleCount(pane: KosmoEditorPane, popupList: nimkit.PopupListView): int =
    if pane.popupMenuState.isNone:
      return 0
    let
      paneBounds = pane.bounds()
      rowHeight = max(pane.editorView.monoTextMetrics().lineHeight, 22.0'f32)
      popup = pane.popupMenuState.get
    min(
      min(max(popup.maxVisibleItems, 1), popup.items.len),
      max(int(floor(paneBounds.size.height / rowHeight)), 1),
    )

  method topIndex(pane: KosmoEditorPane, popupList: nimkit.PopupListView): int =
    if pane.popupMenuState.isSome: pane.popupMenuState.get.firstIndex else: 0

  method selectionIndex(pane: KosmoEditorPane, popupList: nimkit.PopupListView): int =
    if pane.popupMenuState.isSome: pane.popupMenuState.get.selectedIndex else: -1

  method highlightIndex(pane: KosmoEditorPane, popupList: nimkit.PopupListView): int =
    pane.popupHighlightedIndex

  method heightOfRow(pane: KosmoEditorPane, popupList: nimkit.PopupListView): float32 =
    max(pane.editorView.monoTextMetrics().lineHeight, 22.0'f32)

  method rowAtIndex(
      pane: KosmoEditorPane, popupList: nimkit.PopupListView, index: int
  ): nimkit.PopupListItem =
    if pane.popupMenuState.isSome:
      let popup = pane.popupMenuState.get
      if index in 0 ..< popup.items.len:
        result.text = popupItemText(popup.items[index])

  method isInteractive(pane: KosmoEditorPane, popupList: nimkit.PopupListView): bool =
    pane.popupMenuState.isSome and pane.editorView.isActiveEditorGroup()

  method isShowing(pane: KosmoEditorPane, popupList: nimkit.PopupListView): bool =
    pane.popupMenuState.isSome and pane.editorView.isActiveEditorGroup()

protocol EditorPopupDelegate of nimkit.PopupListDelegate:
  method highlightRow(
      pane: KosmoEditorPane, popupList: nimkit.PopupListView, index: int
  ) =
    if pane.popupMenuState.isSome:
      pane.popupHighlightedIndex = index
      discard pane.editorView.editor.selectPopupMenuItem(index)
      popupList.needsDisplay = true

  method activateRow(
      pane: KosmoEditorPane, popupList: nimkit.PopupListView, index: int
  ) =
    discard pane.editorView.editor.activatePopupMenuItem(index)
    pane.popupHighlightedIndex = -1
    pane.editorView.refresh()

  method dismissList(pane: KosmoEditorPane, popupList: nimkit.PopupListView) =
    pane.editorView.editor.dismissPopupMenu()
    pane.popupHighlightedIndex = -1
    pane.editorView.refresh()

  method scrollByRows(
      pane: KosmoEditorPane, popupList: nimkit.PopupListView, delta: int
  ) =
    pane.editorView.editor.scrollPopupMenu(delta)
    pane.editorView.refresh()

proc newEditorPopupList(pane: KosmoEditorPane): nimkit.PopupListView =
  discard pane.withProtocol(EditorPopupDataSource)
  discard pane.withProtocol(EditorPopupDelegate)
  result = nimkit.newPopupListView(dataSource = pane, delegate = pane)
  result.focusable = false
  result.setPopupListRoles(nimkit.srComboBox, nimkit.srComboBoxItem)

proc newKosmoEditorPane(editorView: KosmoEditorView): KosmoEditorPane =
  let
    commandBar = newKosmoCommandBar(editorView)
    markdownView = newKosmoMarkdownView(editorView)
    markdownControls = newKosmoMarkdownControls(editorView)
    activeIndicator = newKosmoPaneIndicator()
  result = KosmoEditorPane(
    documentTabs: editorView.documentTabs,
    editorView: editorView,
    commandBar: commandBar,
    markdownView: markdownView,
    markdownControls: markdownControls,
    contentView: editorView,
    activeIndicator: activeIndicator,
  )
  editorView.commandBar = commandBar
  result.initViewFields()
  result.addSubview(result.documentTabs)
  result.addSubview(editorView)
  result.addSubview(commandBar)
  result.addSubview(activeIndicator)
  result.addSubview(markdownControls)
  result.popupList = result.newEditorPopupList()
  result.popupList.hidden = true
  result.addSubview(result.popupList)
  discard result.withProtocol(KosmoEditorPaneLayout)
  discard result.withProtocol(KosmoEditorPaneEvents)
  discard result.withProtocol(KosmoEditorPaneCommandDispatch)
  discard result.withProtocol(KosmoPaneHost)
  discard result.withProtocol(EditorPaneToolbarFocus)
  result.markdownView.attachMarkdownLinkHandler(result)

proc groupForView(
    controller: KosmoDockController, view: KosmoEditorView
): KosmoEditorGroup =
  for group in controller.groups:
    if group.editorView == view:
      return group
