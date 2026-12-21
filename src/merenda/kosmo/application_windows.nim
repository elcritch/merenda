# Kosmo content views, window management, and application lifecycle.

var
  activeConvenienceSessions {.threadvar.}: seq[KosmoWindowManager]
  sessionAppearanceObserver {.threadvar.}: nimkit.NotificationObserverToken
  knownSessions {.threadvar.}: seq[backrefs.BackRef[KosmoWindowManager]]
  adaptiveSession {.threadvar.}: backrefs.BackRef[KosmoWindowManager]
  sessionTerminationObserver {.threadvar.}: nimkit.NotificationObserverToken
  sessionStoppedObserver {.threadvar.}: nimkit.NotificationObserverToken

proc close*(manager: KosmoWindowManager)
proc openProject*(
  manager: KosmoWindowManager, path: string
): KosmoApplication {.discardable.}

proc application*(manager: KosmoWindowManager): nimkit.Application =
  if not manager.ownedApplication.isNil:
    return manager.ownedApplication
  manager.sessionApplication{}

proc sessionAppearanceChanged(notification: nimkit.Notification)
proc releaseTerminatingSessions(notification: nimkit.Notification)

proc registerKnownSession(manager: KosmoWindowManager): bool =
  for index in countdown(knownSessions.high, 0):
    if knownSessions[index].isNil:
      knownSessions.delete(index)
    elif knownSessions[index]{} == manager:
      return
  if sessionAppearanceObserver.id == 0:
    let center = nimkit.sharedNotificationCenter()
    sessionAppearanceObserver =
      center.observe(nimkit.nkApplicationAppearanceDidChange, sessionAppearanceChanged)
    sessionTerminationObserver =
      center.observe(nimkit.nkApplicationWillTerminate, releaseTerminatingSessions)
    sessionStoppedObserver = center.observe(
      nimkit.nkApplicationDidStopWithoutWindows, releaseTerminatingSessions
    )
  var reference: backrefs.BackRef[KosmoWindowManager]
  reference.target = manager
  knownSessions.add reference
  result = true

proc lastKnownSession(
    app: nimkit.Application, requireFrontend = false
): KosmoWindowManager =
  for index in countdown(knownSessions.high, 0):
    let candidate = knownSessions[index]{}
    if not candidate.isNil and (
      if app.isNil: not candidate.application.isNil
      else: candidate.application == app
    ):
      if not requireFrontend:
        return candidate
      for frontend in candidate.frontends:
        if not frontend.xClosed:
          return candidate

proc forgetKnownSession(manager: KosmoWindowManager) =
  for index in countdown(knownSessions.high, 0):
    if knownSessions[index].isNil or knownSessions[index]{} == manager:
      knownSessions.delete(index)

  if knownSessions.len == 0:
    for token in [
      sessionAppearanceObserver, sessionTerminationObserver, sessionStoppedObserver
    ]:
      discard token.unregister()
    sessionAppearanceObserver = default(nimkit.NotificationObserverToken)
    sessionTerminationObserver = default(nimkit.NotificationObserverToken)
    sessionStoppedObserver = default(nimkit.NotificationObserverToken)

proc sessionsFor(sender: nimkit.DynamicAgent): seq[KosmoWindowManager] =
  # Notification routes retain sender filters. Match through the weak registry
  # instead, taking a snapshot because callbacks may close sessions.
  for reference in knownSessions:
    let manager = reference{}
    if not manager.isNil and nimkit.DynamicAgent(manager.application) == sender:
      result.add manager

proc releaseTerminatingSessions(notification: nimkit.Notification) =
  for manager in sessionsFor(notification.sender):
    if not manager.sessionApplication.isNil:
      manager.close()

proc activateConvenienceSession(manager: KosmoWindowManager) =
  # Live frontends own their application, so it cannot own their manager too.
  manager.application.releaseActionTarget(manager)
  activeConvenienceSessions.add manager

proc releaseActiveSession(manager: KosmoWindowManager) =
  let index = activeConvenienceSessions.find(manager)
  if index >= 0:
    activeConvenienceSessions.delete(index)

protocol KosmoContentCommandDispatch of nimkit.ResponderCommandDispatchProtocol:
  method dispatchCommand(
      content: KosmoContentView, args: nimkit.TryToPerformArgs
  ): bool =
    let frontend = content.frontend{}
    if frontend.isNil or frontend.xClosed:
      return false
    let panelNumber = args.selector.focusPanelNumber()
    if panelNumber > 0:
      discard frontend.dockController.focusPanel(panelNumber)
      return true
    case $args.selector.name
    of KosmoNewTerminalAction:
      discard frontend.newTerminal()
    of KosmoShowTerminalAction:
      discard frontend.showTerminal()
    of KosmoShowFileExplorerAction:
      discard frontend.showFileExplorer()
    of KosmoRevealActiveFileAction:
      discard frontend.revealActiveFile()
    of KosmoFindInFilesAction, KosmoReplaceInFilesAction:
      discard frontend.showFindInFiles(
        replacing = $args.selector.name == KosmoReplaceInFilesAction
      )
    of KosmoQuickOpenAction:
      discard frontend.showQuickOpen()
    of KosmoFocusToolbarAction:
      return frontend.dockController.focusToolToolbar()
    else:
      return false
    true

const
  SidebarMinWidth = 128.0'f32
  SidebarMaxWidth = 420.0'f32

proc animateSidebar(content: KosmoContentView, progress: float32) {.slot.} =
  let
    target = (if content.sidebarOpening: content.fileTreeWidth else: 0.0'f32)
    fraction = nimkit.easeInOutTiming().easedProgress(progress)
    width = content.sidebarStartWidth + (target - content.sidebarStartWidth) * fraction
  content.splitView.setPaneSizeLimits(0, width, width)

proc finishSidebarAnimation(content: KosmoContentView) {.slot.} =
  let split = content.splitView
  split.setPaneCollapsed(0, not content.sidebarOpening)
  split.setPaneSizeLimits(0, SidebarMinWidth, SidebarMaxWidth)
  if content.sidebarOpening:
    split.setPositionOfDivider(0, content.fileTreeWidth)
  if not content.frontend.isNil:
    let pane = content.frontend{}.sidebarPane
    pane.slideWidth = 0
    pane.needsLayout = true

proc setSidebarVisible(frontend: KosmoApplication, visible: bool) =
  let
    content = frontend.documentView
    split = frontend.splitView
  if frontend.sidebarVisible() != visible:
    if content.window().isNil or not content.setInitialDivider:
      split.setPaneCollapsed(0, not visible)
    else:
      content.sidebarStartWidth = split.positionOfDivider(0)
      if content.sidebarSliding():
        discard frontend.window.stopAnimation(content.sidebarAnimation)
      elif not visible:
        content.fileTreeWidth = content.sidebarStartWidth
      split.setPaneCollapsed(0, false)
      content.sidebarOpening = visible
      frontend.sidebarPane.slideWidth = content.fileTreeWidth
      content.animateSidebar(0)
      discard frontend.window.startAnimation(content.sidebarAnimation)
  frontend.syncSidebarButtons()

proc newKosmoContentView(
    splitView: nimkit.SplitView,
    statusLabel: nimkit.Label,
    quickOpenPanel: QuickOpenPanel,
    hasFileBrowser: bool,
): KosmoContentView =
  result = KosmoContentView(
    splitView: splitView,
    statusBar: newKosmoStatusBar(statusLabel, withSidebarButtons = hasFileBrowser),
    statusLabel: statusLabel,
    quickOpenPanel: quickOpenPanel,
  )
  result.initViewFields()
  if hasFileBrowser:
    result.sidebarAnimation = nimkit.newAnimation(initDuration(milliseconds = 200))
    result.sidebarAnimation.connect(progressChanged, result, animateSidebar)
    result.sidebarAnimation.connect(finished, result, finishSidebarAnimation)
  result.addSubview(splitView)
  result.addSubview(result.statusBar)
  result.addSubview(quickOpenPanel)
  discard result.withProtocol(KosmoContentLayout)
  discard result.withProtocol(KosmoContentCommandDispatch)

proc showFileExplorer*(frontend: KosmoApplication): bool {.discardable.} =
  ## Select the files sidebar tab and focus its tree.
  if frontend.isNil or not frontend.hasFileBrowser() or frontend.sidebarTabs.isNil or
      frontend.fileTree.isNil:
    return
  if not frontend.sidebarTabs.trySelect(0):
    return
  frontend.setSidebarVisible(true)
  result = frontend.window.makeFirstResponder(frontend.fileTree)
  if result:
    frontend.dockController.activatePanelWindow(frontend.window)

proc revealActiveFile*(frontend: KosmoApplication): bool {.discardable.} =
  ## Reveal the selected editor tab when it is visible in the file-browser scope.
  if frontend.isNil or not frontend.hasFileBrowser() or frontend.fileTree.isNil or
      frontend.sidebarTabs.isNil or frontend.dockController.isNil:
    return
  let
    controller = frontend.dockController
    group = controller.activePaneGroup()
  if group.isNil:
    return
  var bufferId: KosmoBufferId
  if not group.selectedTabIdentifier.parseTabIdentifier(bufferId):
    return
  for tab in controller.editor.tabs():
    if tab.id == bufferId and tab.filePath.isSome:
      let path =
        resolvedEditorFilePath(tab.filePath.get, controller.editor.workingDirectory())
      if frontend.fileTree.revealPath(path):
        result = frontend.showFileExplorer()
      return

proc showFindInFiles*(
    frontend: KosmoApplication, replacing = false
): bool {.discardable.} =
  ## Focus file search, showing replacement only when explicitly requested.
  if frontend.isNil or not frontend.hasFileBrowser() or frontend.sidebarTabs.isNil or
      frontend.searchPanel.isNil:
    return
  frontend.searchPanel.rootPaths = frontend.fileTree.rootPaths
  if not frontend.sidebarTabs.trySelect(1):
    return
  frontend.setSidebarVisible(true)
  frontend.searchPanel.replacementVisible = replacing
  result = frontend.searchPanel.focusQuery()
  if result:
    frontend.dockController.activatePanelWindow(frontend.window)

proc toggleSidebarTab(frontend: KosmoApplication, index: int) =
  if frontend.isNil or not frontend.hasFileBrowser():
    return
  if frontend.sidebarVisible() and frontend.sidebarTabs.selectedIndex == index:
    frontend.setSidebarVisible(false)
    let group = frontend.dockController.activePaneGroup()
    if not group.isNil and group.window == frontend.window:
      discard frontend.window.makeFirstResponder(group.preferredPaneResponder())
  elif index == 0:
    discard frontend.showFileExplorer()
  else:
    discard frontend.showFindInFiles()

proc showQuickOpen*(frontend: KosmoApplication): bool {.discardable.} =
  ## Search project files or type `>` to run a Kosmo command.
  if frontend.isNil or frontend.quickOpenPanel.isNil or frontend.fileTree.isNil:
    return
  result =
    frontend.quickOpenPanel.present(frontend.window, frontend.fileTree.rootPaths, nil)

protocol KosmoQuickOpenFiles of QuickOpenFileProtocol:
  method openQuickFile(lifecycle: KosmoWindowLifecycle, path: string) =
    let frontend = lifecycle.frontend{}
    if not frontend.isNil and not frontend.xClosed:
      let activeView = frontend.dockController.editorDestinationView()
      if not activeView.isNil:
        discard activeView.openFile(path)

func preferEditorPanes*(frontend: KosmoApplication): bool =
  ## Return whether new editor tabs prefer panes not displaying terminals.
  not frontend.isNil and frontend.xPreferEditorPanes

proc `preferEditorPanes=`*(frontend: KosmoApplication, enabled: bool) =
  ## Apply and persist the editor pane preference across project windows.
  if frontend.isNil:
    return
  if frontend.xWindowManager.isNil:
    frontend.xPreferEditorPanes = enabled
    if not frontend.xSettingsWindow.isNil:
      frontend.xSettingsWindow.preferEditorPanes = enabled
  else:
    let manager = frontend.xWindowManager{}
    manager.config.preferEditorPanes = enabled
    for target in manager.frontends:
      if not target.xClosed:
        target.xPreferEditorPanes = enabled
        if not target.xSettingsWindow.isNil:
          target.xSettingsWindow.preferEditorPanes = enabled
    discard manager.config.saveKosmoConfig(manager.configPath)

func terminalOptionAsMeta*(frontend: KosmoApplication): bool =
  ## Return whether Kosmo terminals use Option/Alt as the Meta modifier.
  not frontend.isNil and frontend.xTerminalOptionAsMeta

func terminalInputPolicy*(frontend: KosmoApplication): KosmoTerminalInputPolicy =
  ## Return the terminal Control shortcut policy, independent of editor input.
  if not frontend.isNil:
    result = frontend.xTerminalInputPolicy

proc applyTerminalInputPolicy(
    frontend: KosmoApplication, policy: KosmoTerminalInputPolicy
) =
  frontend.xTerminalInputPolicy = policy
  if not frontend.xSettingsWindow.isNil:
    frontend.xSettingsWindow.terminalInputPolicy = policy
  for group in frontend.dockController.groups:
    for document in group.documents:
      if document.contentView of KosmoTerminalView:
        KosmoTerminalView(document.contentView).terminalInputPolicy = policy

proc `terminalInputPolicy=`*(
    frontend: KosmoApplication, policy: KosmoTerminalInputPolicy
) =
  ## Apply and persist the choice for all current and future Kosmo terminals.
  if frontend.isNil or frontend.dockController.isNil:
    return
  if frontend.xWindowManager.isNil:
    frontend.applyTerminalInputPolicy(policy)
  else:
    let manager = frontend.xWindowManager{}
    manager.config.terminalInput = policy.terminalInputPolicyName()
    for target in manager.frontends:
      if not target.xClosed:
        target.applyTerminalInputPolicy(policy)
    discard manager.config.saveKosmoConfig(manager.configPath)

proc applyTerminalOptionAsMeta(frontend: KosmoApplication, enabled: bool) =
  frontend.xTerminalOptionAsMeta = enabled
  if not frontend.xSettingsWindow.isNil:
    frontend.xSettingsWindow.optionAsMeta = enabled
  if frontend.dockController.isNil:
    return
  for group in frontend.dockController.groups:
    for document in group.documents:
      if document.contentView of nimkit.TerminalView:
        nimkit.TerminalView(document.contentView).optionAsMeta = enabled

proc `terminalOptionAsMeta=`*(frontend: KosmoApplication, enabled: bool) =
  ## Apply and persist the preference across current and future project windows.
  if frontend.isNil:
    return
  if frontend.xWindowManager.isNil:
    frontend.applyTerminalOptionAsMeta(enabled)
  else:
    let manager = frontend.xWindowManager{}
    manager.config.terminalOptionAsMeta = enabled
    for target in manager.frontends:
      if not target.xClosed:
        target.applyTerminalOptionAsMeta(enabled)
    discard manager.config.saveKosmoConfig(manager.configPath)

func justifyMarkdown*(frontend: KosmoApplication): bool =
  ## Return whether Markdown readers justify paragraphs with optimal breaking.
  not frontend.isNil and frontend.xJustifyMarkdown

proc applyJustifyMarkdown(frontend: KosmoApplication, enabled: bool) =
  frontend.xJustifyMarkdown = enabled
  if not frontend.xSettingsWindow.isNil:
    frontend.xSettingsWindow.justifyMarkdown = enabled
  if frontend.dockController.isNil:
    return
  for group in frontend.dockController.groups:
    let
      pane = group.pane
      reader = pane.contentView
      target = reader.readerTarget()
    if target.isSome:
      reader.applyReaderStyle(
        pane.markdownControls.markdownPresentationStyle(target.get)
      )

proc `justifyMarkdown=`*(frontend: KosmoApplication, enabled: bool) =
  ## Apply and persist Markdown justification across current and future windows.
  if frontend.isNil:
    return
  if frontend.xWindowManager.isNil:
    frontend.applyJustifyMarkdown(enabled)
  else:
    let manager = frontend.xWindowManager{}
    manager.config.justifyMarkdown = enabled
    for target in manager.frontends:
      if not target.xClosed:
        target.applyJustifyMarkdown(enabled)
    discard manager.config.saveKosmoConfig(manager.configPath)

func terminalLinksEnabled*(frontend: KosmoApplication): bool =
  ## Return whether modifier-hover and modifier-click terminal links are enabled.
  not frontend.isNil and frontend.xTerminalLinksEnabled

proc `terminalLinksEnabled=`*(frontend: KosmoApplication, enabled: bool) =
  ## Apply terminal link activation to current and future terminals.
  if frontend.isNil:
    return
  frontend.xTerminalLinksEnabled = enabled
  if not frontend.xSettingsWindow.isNil:
    frontend.xSettingsWindow.terminalLinksEnabled = enabled
  if frontend.dockController.isNil:
    return
  for group in frontend.dockController.groups:
    for document in group.documents:
      if document.contentView of nimkit.TerminalView:
        nimkit.TerminalView(document.contentView).allowsLinkActivation = enabled

func moeThemeSettings(themes: openArray[ContentTheme]): seq[KosmoMoeThemeSetting] =
  for theme in themes:
    result.add KosmoMoeThemeSetting(
      identifier: theme.identifier, name: theme.name, preview: theme.palette
    )

proc refreshAdaptiveChrome(manager: KosmoWindowManager) =
  ## Recolor the adaptive merenda theme after its source palette changed.
  if manager.isNil or manager.application.isNil:
    return
  if not manager.application.merendaSettingsThemeIdentifier().isAdaptiveMerendaTheme() and
      not manager.config.merendaTheme.isAdaptiveMerendaTheme():
    return
  var appearance = manager.application.effectiveAppearance()
  let compiled = nimkit.parseCssTheme(
    nimkit.adaptiveThemeCss(moeThemePalette(manager.config.moeTheme)), appearance.theme
  )
  if compiled.diagnostics.len > 0:
    return
  appearance.theme = compiled.theme
  manager.application.setAppearance(appearance)

proc interfaceAppearance(manager: KosmoWindowManager): Option[nimkit.Appearance] =
  ## Compose the Kosmo-only appearance over the current Merenda appearance.
  if manager.isNil or manager.application.isNil or manager.interfaceStyle.isEmpty:
    return
  some(
    manager.application.effectiveAppearance().composeAppearance(
      manager.interfaceStyle, inheritsFontSize = true
    )
  )

proc applyInterfaceAppearance(
    window: nimkit.Window, appearance: Option[nimkit.Appearance]
) =
  if window.isNil:
    return
  if appearance.isSome:
    window.setAppearance(appearance.get)
  else:
    window.clearAppearance()

proc applyInterfaceAppearance(frontend: KosmoApplication, window: nimkit.Window) =
  if not frontend.isNil and not frontend.xWindowManager.isNil:
    window.applyInterfaceAppearance(frontend.xWindowManager{}.interfaceAppearance())

proc refreshInterfaceAppearance(
    frontend: KosmoApplication, appearance: Option[nimkit.Appearance]
) =
  frontend.window.applyInterfaceAppearance(appearance)
  if not frontend.dockController.isNil:
    for host in frontend.dockController.hosts:
      if host.window != frontend.window:
        host.window.applyInterfaceAppearance(appearance)
  if not frontend.xSettingsWindow.isNil:
    frontend.xSettingsWindow.window.applyInterfaceAppearance(appearance)

proc refreshInterfaceAppearance(manager: KosmoWindowManager) =
  ## Restyle every Kosmo window after the Kosmo or Merenda appearance changed.
  let appearance = manager.interfaceAppearance()
  manager.aboutWindow.applyInterfaceAppearance(appearance)
  for frontend in manager.frontends:
    if not frontend.xClosed:
      frontend.refreshInterfaceAppearance(appearance)

proc interfaceStyle*(frontend: KosmoApplication): KosmoInterfaceStyle =
  ## Return the theme and fonts applied only to Kosmo windows.
  if not frontend.isNil and not frontend.xWindowManager.isNil:
    result = frontend.xWindowManager{}.interfaceStyle

proc effectiveTheme(manager: KosmoWindowManager): nimkit.SettingsTheme =
  if manager.interfaceStyle.theme.len > 0:
    nimkit.settingsTheme(manager.interfaceStyle.theme)
  else:
    nimkit.settingsTheme(manager.application.merendaSettingsThemeIdentifier())

proc syncTextThemeAppearance(manager: KosmoWindowManager)

proc storeInterfaceStyle(frontend: KosmoApplication, style: KosmoInterfaceStyle): bool =
  ## Apply a Kosmo-only style and report whether it was persisted.
  if frontend.isNil or frontend.xWindowManager.isNil:
    return
  let manager = frontend.xWindowManager{}
  manager.interfaceStyle = style
  manager.config.storeKosmoInterfaceStyle(style)
  manager.syncTextThemeAppearance()
  manager.refreshInterfaceAppearance()
  manager.configPath.len == 0 or manager.config.saveKosmoConfig(manager.configPath)

proc `interfaceStyle=`*(frontend: KosmoApplication, style: KosmoInterfaceStyle) =
  ## Apply and persist a Kosmo-only theme and fonts without changing the
  ## application-wide Merenda appearance. An empty style follows Merenda Settings.
  discard frontend.storeInterfaceStyle(style)

proc commitInterfaceSettings(
    frontend: KosmoApplication, settings, previous: nimkit.MerendaSettings
): bool =
  if frontend.isNil or frontend.xClosed:
    return
  # An open panel can still display fonts inherited before Merenda's appearance changed.
  let
    changes = settings.interfaceStyle(previous.appearance)
    overrides = settings.interfaceStyle(frontend.application.effectiveAppearance())
  var style = frontend.interfaceStyle
  if settings.theme != previous.theme:
    style.theme = overrides.theme
  for role in nimkit.FontRole:
    if changes.fontNames[role].len > 0 or
        settings.appearance.fontFaces(role) != previous.appearance.fontFaces(role):
      style.fontNames[role] = overrides.fontNames[role]
      style.fontFaces[role] = overrides.fontFaces[role]
  if changes.fontSize != 0.0'f32:
    style.fontSize = overrides.fontSize
  frontend.storeInterfaceStyle(style)

proc supplementalFonts(app: nimkit.Application): seq[nimkit.FontCatalogEntry] =
  let provider = app.supplementalFontCatalogProvider()
  if not provider.isNil:
    try:
      result = provider()
    except CatchableError:
      discard

proc applyEditorTheme(frontend: KosmoApplication, theme: ContentTheme): bool =
  let outcome = frontend.dockController.editor.applyMoeTheme(theme)
  for group in frontend.dockController.groups:
    group.editorView.refresh()
  if not outcome.applied and not frontend.statusLabel.isNil:
    frontend.statusLabel.text = outcome.message
  outcome.applied

proc applyTerminalTheme(frontend: KosmoApplication, theme: ContentTheme) =
  frontend.xTerminalTheme = theme.identifier
  frontend.xTerminalPalette =
    if theme.kind == ctkDefault:
      nimkit.initTerminalPalette()
    else:
      theme.toTerminalPalette()
  for group in frontend.dockController.groups:
    for document in group.documents:
      if document.contentView of nimkit.TerminalView:
        nimkit.TerminalView(document.contentView).palette = frontend.xTerminalPalette

proc applyRichTextTheme(
    frontend: KosmoApplication, theme: ContentTheme, target: KosmoThemeTarget
) =
  for item in KosmoRichTextTargets:
    if target.themeTargetIncludes(item):
      frontend.xRichTextThemes[item] = theme
  for group in frontend.dockController.groups:
    for item in KosmoRichTextTargets:
      if target.themeTargetIncludes(item):
        group.pane.markdownControls.xColorPreferences[item] = krcFollowTheme
    group.editorView.refresh()

proc currentTextThemes(frontend: KosmoApplication): KosmoTextThemes =
  result[KosmoThemeTarget.Moe] =
    frontend.dockController.editor.activeMoeThemeIdentifier()
  result[KosmoThemeTarget.Terminal] = frontend.xTerminalTheme
  for item in KosmoRichTextTargets:
    result[item] = frontend.xRichTextThemes[item].identifier

proc syncThemePanels(manager: KosmoWindowManager) =
  for frontend in manager.frontends:
    if not frontend.xClosed and not frontend.xSettingsWindow.isNil and
        not frontend.xSettingsWindow.window.isClosed():
      frontend.xSettingsWindow.updateTextThemeSettings(
        manager.textThemeAppearance,
        manager.config.textThemes,
        frontend.currentTextThemes(),
      )

proc applyTextTheme(
    frontend: KosmoApplication, theme: ContentTheme, target: KosmoThemeTarget
): bool =
  ## Apply one validated palette to all windows sharing this configuration.
  let manager = frontend.xWindowManager{}
  if target.themeTargetIncludes(KosmoThemeTarget.Moe) and
      not frontend.applyEditorTheme(theme):
    return
  proc applyTo(window: KosmoApplication) =
    if window != frontend and target.themeTargetIncludes(KosmoThemeTarget.Moe):
      discard window.applyEditorTheme(theme)
    if target.themeTargetIncludes(KosmoThemeTarget.Terminal):
      window.applyTerminalTheme(theme)
    if target in {
      KosmoThemeTarget.RichText, KosmoThemeTarget.All, KosmoThemeTarget.Markdown,
      KosmoThemeTarget.GitDiff, KosmoThemeTarget.GitHub,
    }:
      window.applyRichTextTheme(theme, target)

  applyTo(frontend)
  if not manager.isNil:
    for other in manager.frontends:
      if other != frontend and not other.xClosed:
        applyTo(other)
    if target.themeTargetIncludes(KosmoThemeTarget.Terminal):
      manager.config.terminalTheme = theme.identifier
    if target.themeTargetIncludes(KosmoThemeTarget.Markdown):
      manager.config.markdownTheme = theme.identifier
    if target.themeTargetIncludes(KosmoThemeTarget.GitDiff):
      manager.config.gitDiffTheme = theme.identifier
    if target.themeTargetIncludes(KosmoThemeTarget.GitHub):
      manager.config.gitHubTheme = theme.identifier
    if target.themeTargetIncludes(KosmoThemeTarget.Moe) and
        manager.config.moeTheme != theme.identifier:
      manager.config.moeTheme = theme.identifier
      manager.refreshAdaptiveChrome()
      if manager.interfaceStyle.theme.isAdaptiveMerendaTheme():
        manager.refreshInterfaceAppearance()
  true

proc setTheme(
    frontend: KosmoApplication, identifier: string, target: KosmoThemeTarget
): bool =
  if frontend.isNil or frontend.dockController.isNil:
    return
  if identifier.len == 0 and target in KosmoRichTextTargets:
    result = frontend.applyTextTheme(ContentTheme(), target)
  else:
    for theme in frontend.dockController.editor.availableMoeThemes():
      if theme.identifier == identifier and theme.validContentTheme():
        result = frontend.applyTextTheme(theme, target)
        break
  if result and not frontend.xWindowManager.isNil:
    let manager = frontend.xWindowManager{}
    discard manager.config.saveKosmoConfig(manager.configPath)
    manager.syncThemePanels()

proc setMoeTheme*(frontend: KosmoApplication, identifier: string): bool =
  ## Apply an available Moe theme and repaint every editor pane.
  frontend.setTheme(identifier, KosmoThemeTarget.Moe)

proc setTerminalTheme*(frontend: KosmoApplication, identifier: string): bool =
  ## Apply a theme to current and future terminal views.
  frontend.setTheme(identifier, KosmoThemeTarget.Terminal)

proc applyTextThemeDefaults(
    manager: KosmoWindowManager, previous = KosmoTextThemePreferences()
) =
  ## Discover palettes once for the entire appearance change.
  for frontend in manager.frontends:
    if frontend.xClosed:
      continue
    let
      themes = frontend.dockController.editor.availableMoeThemes()
      catalog = themes.moeThemeSettings()
      appearance = manager.textThemeAppearance
      defaults = manager.config.textThemes.textThemeDefaults(appearance, catalog)
    var oldDefaults: KosmoTextThemes
    if previous.followAppearance:
      oldDefaults = previous.textThemeDefaults(appearance, catalog)
    for item in KosmoThemeItems:
      # Editing a default leaves unrelated manual choices in place.
      if oldDefaults[item] != defaults[item]:
        for theme in themes:
          if theme.identifier == defaults[item]:
            discard frontend.applyTextTheme(theme, item)
            break
    break

proc syncTextThemeAppearance(manager: KosmoWindowManager) =
  let appearance = manager.effectiveTheme()
  if manager.textThemeAppearance == appearance:
    return
  # Adaptive chrome can post another appearance notification during application.
  manager.textThemeAppearance = appearance
  if manager.config.textThemes.followAppearance:
    manager.applyTextThemeDefaults()
  manager.syncThemePanels()

proc storeTextThemePreferences(
    frontend: KosmoApplication, prefs: KosmoTextThemePreferences
): bool =
  if frontend.isNil or frontend.xWindowManager.isNil:
    return
  let manager = frontend.xWindowManager{}
  let previous = manager.config.textThemes
  manager.config.textThemes = prefs
  if prefs.followAppearance:
    manager.applyTextThemeDefaults(previous)
  manager.syncThemePanels()
  if manager.configPath.len > 0:
    return manager.config.saveKosmoConfig(manager.configPath)
  result = true

proc findNestedMenuItem(menu: nimkit.Menu, identifier: string): nimkit.MenuItem =
  if menu.isNil:
    return
  for item in menu.items():
    if item.identifier() == identifier:
      return item
    let nested = item.submenu().findNestedMenuItem(identifier)
    if not nested.isNil:
      return nested

func hasMenuKeyEquivalent(action: KosmoAction): bool =
  ## Toolbar focus is context dependent: it toggles only when the focused tool
  ## has a toolbar and must stay available to the focused content otherwise,
  ## including terminal programs that use F5. A menu key equivalent performs
  ## through the window's menu unconditionally and would consume the key even
  ## when no toolbar applies, so this action routes only through the window's
  ## binding table and keeps its menu item without an accelerator.
  action.identifier != KosmoFocusToolbarAction

proc synchronizeKosmoMenuBindings(frontend: KosmoApplication) =
  if frontend.isNil or frontend.dockController.isNil:
    return
  let menu = frontend.application.mainMenu()
  for action in kosmoActions():
    let item = menu.findNestedMenuItem(action.identifier)
    if item.isNil:
      continue
    if not action.hasMenuKeyEquivalent():
      item.setKeyEquivalent("")
      continue
    var found = false
    for binding in frontend.dockController.shortcutBindings.bindings:
      if binding.selector == nimkit.actionSelector(action.identifier) and
          binding.sequence.strokes.len == 1:
        let stroke = binding.sequence.strokes[0]
        item.setKeyEquivalent(stroke.key, stroke.modifiers)
        found = true
        break
    if not found:
      item.setKeyEquivalent("")

proc updateShortcutSettingsWindow(frontend: KosmoApplication) =
  if frontend.isNil or frontend.xSettingsWindow.isNil:
    return
  let controller = frontend.dockController
  frontend.xSettingsWindow.shortcutProfile = controller.shortcutProfile
  frontend.xSettingsWindow.editorInputPolicy = controller.editorInputPolicy
  frontend.xSettingsWindow.forceInputMode = controller.editor.forceInputMode()
  frontend.xSettingsWindow.shortcuts =
    controller.shortcutBindings.kosmoShortcutSettings()

proc setShortcutProfile*(frontend: KosmoApplication, profile: KosmoShortcutProfile) =
  ## Apply a shortcut profile immediately to every Kosmo window and menu.
  if frontend.isNil or frontend.dockController.isNil or
      frontend.dockController.shortcutProfile == profile:
    return
  let controller = frontend.dockController
  controller.shortcutProfile = profile
  controller.shortcutBindings = initKosmoKeyBindings(profile)
  for host in controller.hosts:
    controller.installShortcutBindings(host.window)
  frontend.synchronizeKosmoMenuBindings()
  frontend.updateShortcutSettingsWindow()

func shortcutProfile*(frontend: KosmoApplication): KosmoShortcutProfile =
  if frontend.isNil or frontend.dockController.isNil:
    defaultKosmoShortcutProfile()
  else:
    frontend.dockController.shortcutProfile

proc updateViewerGrammars(view: nimkit.View, sources: seq[nimkit.MatterGrammarSource]) =
  if view of KosmoGitDiffPanel:
    KosmoGitDiffPanel(view).matterGrammarSources = sources
  elif view of nimkit.MarkdownView:
    nimkit.MarkdownView(view).matterGrammarSources = sources
  else:
    for child in view.subviews():
      child.updateViewerGrammars(sources)

proc reloadInstalledVscodeGrammars*(frontend: KosmoApplication) =
  ## Apply newly installed grammars to editors, cached previews, and open viewers.
  if frontend.isNil or frontend.dockController.isNil:
    return
  let editor = frontend.dockController.editor
  editor.reloadInstalledVscodeGrammars()
  let
    sources = editor.viewerGrammarSources()
    revision = editor.viewerGrammarRevision()
  for group in frontend.dockController.groups:
    group.pane.markdownView.matterGrammarSources = sources
    group.pane.markdownView.previewGrammarRevision = revision
    for preview in group.pane.markdownPreviews:
      if preview.view != group.pane.markdownView:
        preview.view.matterGrammarSources = sources
        preview.view.previewGrammarRevision = revision
    for document in group.documents:
      document.contentView.updateViewerGrammars(sources)
    group.editorView.refresh()
  if not frontend.xSettingsWindow.isNil:
    frontend.xSettingsWindow.textMateGrammars = editor.availableTextMateGrammars()

proc setEditorInputPolicy*(frontend: KosmoApplication, policy: KosmoEditorInputPolicy) =
  ## Apply Moe/native key routing immediately to every editor pane.
  if frontend.isNil or frontend.dockController.isNil:
    return
  frontend.dockController.editorInputPolicy = policy
  frontend.dockController.syncKeyModeChoices()
  frontend.updateShortcutSettingsWindow()

func editorInputPolicy*(frontend: KosmoApplication): KosmoEditorInputPolicy =
  if frontend.isNil or frontend.dockController.isNil:
    defaultKosmoEditorInputPolicy()
  else:
    frontend.dockController.editorInputPolicy

proc setForceInputMode*(frontend: KosmoApplication, enabled: bool) =
  ## Apply Moe's forced Input mode policy to every current and future buffer.
  if frontend.isNil or frontend.dockController.isNil:
    return
  frontend.dockController.editor.forceInputMode = enabled
  for group in frontend.dockController.groups:
    group.editorView.refresh()
  frontend.dockController.syncKeyModeChoices()
  frontend.updateShortcutSettingsWindow()

func forceInputMode*(frontend: KosmoApplication): bool =
  if frontend.isNil or frontend.dockController.isNil:
    false
  else:
    frontend.dockController.editor.forceInputMode()

func settingsWindow*(frontend: KosmoApplication): KosmoSettingsWindow =
  ## Return Kosmo's settings controller after the panel has been created.
  if not frontend.isNil:
    result = frontend.xSettingsWindow

protocol KosmoNimdexSettingsTargetMethods of KosmoNimdexSettingsDelegate:
  method nimdexSettingsAutoStart(delegate: KosmoNimdexSettingsTarget, enabled: bool) =
    let manager = delegate.manager{}
    if not manager.isNil:
      manager.config.nimdexAutoStart = enabled
      discard manager.config.saveKosmoConfig(manager.configPath)

  method nimdexSettingsStatus(delegate: KosmoNimdexSettingsTarget): string =
    let controller = delegate.controller{}
    if controller.isNil:
      return "Disconnected"
    controller.editor.nimdexConnectionStatus()

  method nimdexSettingsAction(
      delegate: KosmoNimdexSettingsTarget, command: string, connect: bool
  ): string =
    let controller = delegate.controller{}
    if controller.isNil:
      return "The editor window is closed."
    if not connect:
      controller.editor.disconnectNimdex()
      return
    result = controller.editor.connectNimdex(command)
    let manager = delegate.manager{}
    if result.len == 0 and not manager.isNil:
      manager.config.nimLspCommand = command
      if not manager.config.saveKosmoConfig(manager.configPath) and
          manager.configPath.len > 0:
        return "Connecting; could not save the setting."

proc changeJustifyMarkdown(
    lifecycle: KosmoWindowLifecycle, sender: nimkit.DynamicAgent
) {.nimcall.} =
  if not lifecycle.frontend.isNil and sender of nimkit.Button:
    lifecycle.frontend{}.justifyMarkdown = nimkit.Button(sender).state == nimkit.bsOn

proc showSettings*(frontend: KosmoApplication): bool {.discardable.} =
  ## Present Kosmo's settings, including Merenda's Appearance and Typography
  ## pages scoped to Kosmo windows.
  if frontend.isNil or frontend.application.isNil:
    return
  let
    shortcuts = frontend.dockController.shortcutBindings.kosmoShortcutSettings()
    moeThemes = frontend.dockController.editor.availableMoeThemes()
    moeThemeSettings = moeThemes.moeThemeSettings()
    textMateGrammars = frontend.dockController.editor.availableTextMateGrammars()
    selectedMoeThemeIdentifier =
      frontend.dockController.editor.activeMoeThemeIdentifier()
  if frontend.xSettingsWindow.isNil or frontend.xSettingsWindow.window.isClosed():
    if not frontend.xSettingsWindow.isNil:
      frontend.xSettingsWindow.close()
    let weakFrontend = frontend.xWindowLifecycle.frontend
    var previousInterfaceSettings: nimkit.MerendaSettings
    let nimdexTarget = KosmoNimdexSettingsTarget()
    nimkit.initResponder(nimdexTarget)
    nimdexTarget.controller.set(
      frontend.dockController, frontend.dockController.backRefs
    )
    nimdexTarget.manager{} = frontend.xWindowManager{}
    discard nimdexTarget.withProtocol(KosmoNimdexSettingsTargetMethods)
    frontend.xNimdexSettingsTarget = nimdexTarget
    frontend.xSettingsWindow = newKosmoSettingsWindow(
      nimdexCommand =
        if not frontend.xWindowManager.isNil:
          frontend.xWindowManager{}.config.nimLspCommand
        else:
          frontend.dockController.editor.nimLspConfiguration().command,
      nimdexAutoStart =
        not frontend.xWindowManager.isNil and
        frontend.xWindowManager{}.config.nimdexAutoStart,
      nimdexDelegate = frontend.xNimdexSettingsTarget,
      preferEditorPanes = frontend.xPreferEditorPanes,
      preferEditorPanesHandler = proc(enabled: bool) =
        if not weakFrontend.isNil:
          weakFrontend{}.preferEditorPanes = enabled
      ,
      optionAsMeta = frontend.xTerminalOptionAsMeta,
      optionAsMetaHandler = proc(enabled: bool) =
        if not weakFrontend.isNil:
          weakFrontend{}.terminalOptionAsMeta = enabled
      ,
      terminalLinksEnabled = frontend.xTerminalLinksEnabled,
      terminalLinksHandler = proc(enabled: bool) =
        if not weakFrontend.isNil:
          weakFrontend{}.terminalLinksEnabled = enabled
      ,
      justifyMarkdown = frontend.xJustifyMarkdown,
      justifyMarkdownTarget = nimkit.newActionTarget(
        nimkit.actionSelector(KosmoJustifyMarkdownAction),
        frontend.xWindowLifecycle,
        changeJustifyMarkdown,
      ),
      terminalInputPolicy = frontend.xTerminalInputPolicy,
      terminalInputPolicyHandler = proc(policy: KosmoTerminalInputPolicy) =
        if not weakFrontend.isNil:
          weakFrontend{}.terminalInputPolicy = policy
      ,
      shortcutProfile = frontend.dockController.shortcutProfile,
      shortcutProfileHandler = proc(profile: KosmoShortcutProfile) =
        if not weakFrontend.isNil:
          weakFrontend{}.setShortcutProfile(profile)
      ,
      editorInputPolicy = frontend.dockController.editorInputPolicy,
      editorInputPolicyHandler = proc(policy: KosmoEditorInputPolicy) =
        if not weakFrontend.isNil:
          weakFrontend{}.setEditorInputPolicy(policy)
      ,
      forceInputMode = frontend.dockController.editor.forceInputMode(),
      forceInputModeHandler = proc(enabled: bool) =
        if not weakFrontend.isNil:
          weakFrontend{}.setForceInputMode(enabled)
      ,
      shortcuts = shortcuts,
      moeThemes = moeThemeSettings,
      selectedMoeThemeIdentifier = selectedMoeThemeIdentifier,
      selectedTerminalThemeIdentifier = frontend.xTerminalTheme,
      selectedMarkdownThemeIdentifier =
        frontend.xRichTextThemes[KosmoThemeTarget.Markdown].identifier,
      selectedGitDiffThemeIdentifier =
        frontend.xRichTextThemes[KosmoThemeTarget.GitDiff].identifier,
      selectedGitHubThemeIdentifier =
        frontend.xRichTextThemes[KosmoThemeTarget.GitHub].identifier,
      moeThemeHandler = proc(identifier: string, target: KosmoThemeTarget): bool =
        if not weakFrontend.isNil:
          return weakFrontend{}.setTheme(identifier, target)
      ,
      textMateGrammars = textMateGrammars,
      interfaceAppearance = frontend.window.effectiveAppearance(),
      interfaceTheme = frontend.interfaceStyle.theme,
      inheritedAppearanceProvider = proc(): nimkit.Appearance =
        if weakFrontend.isNil:
          nimkit.initAppearance()
        else:
          weakFrontend{}.application.effectiveAppearance(),
      interfaceStyleHandler = proc(settings: nimkit.MerendaSettings): bool =
        if not weakFrontend.isNil:
          result =
            weakFrontend{}.commitInterfaceSettings(settings, previousInterfaceSettings)
          previousInterfaceSettings = settings
      ,
      supplementalFonts = frontend.application.supplementalFonts(),
      inheritedTheme = frontend.application.merendaSettingsThemeIdentifier(),
      textThemePreferences =
        if frontend.xWindowManager.isNil:
          KosmoTextThemePreferences()
        else:
          frontend.xWindowManager{}.config.textThemes,
      textThemeHandler = proc(prefs: KosmoTextThemePreferences): bool =
        if not weakFrontend.isNil:
          return weakFrontend{}.storeTextThemePreferences(prefs)
      ,
    )
    previousInterfaceSettings =
      frontend.xSettingsWindow.interfaceSettings().currentSettings()
    frontend.applyInterfaceAppearance(frontend.xSettingsWindow.window)
    frontend.xSettingsWindow.vscodeGrammarInstalledHandler = proc() =
      if weakFrontend.isNil or weakFrontend{}.dockController.isNil:
        return
      weakFrontend{}.reloadInstalledVscodeGrammars()
  else:
    frontend.xSettingsWindow.preferEditorPanes = frontend.xPreferEditorPanes
    frontend.xSettingsWindow.optionAsMeta = frontend.xTerminalOptionAsMeta
    frontend.xSettingsWindow.terminalLinksEnabled = frontend.xTerminalLinksEnabled
    frontend.xSettingsWindow.terminalInputPolicy = frontend.xTerminalInputPolicy
    frontend.xSettingsWindow.justifyMarkdown = frontend.xJustifyMarkdown
    frontend.updateShortcutSettingsWindow()
    frontend.xSettingsWindow.updateMoeThemes(
      moeThemeSettings,
      selectedMoeThemeIdentifier,
      frontend.xTerminalTheme,
      frontend.xRichTextThemes[KosmoThemeTarget.Markdown].identifier,
      frontend.xRichTextThemes[KosmoThemeTarget.GitDiff].identifier,
      frontend.xRichTextThemes[KosmoThemeTarget.GitHub].identifier,
    )
    frontend.xSettingsWindow.textMateGrammars = textMateGrammars
  result = not frontend.application.showWindow(
    frontend.xSettingsWindow.window, frontend.xSettingsWindow.contentView,
    frontend.xSettingsWindow.firstResponder,
  ).isNil

proc gitDiffOpenFileHandler(
    frontend: KosmoApplication
): proc(path: string) {.closure.} =
  let weakFrontend = frontend.xWindowLifecycle.frontend
  result = proc(path: string) =
    if not weakFrontend.isNil:
      discard weakFrontend{}.openPath(path)

proc showGitDiffSnapshot(
    frontend: KosmoApplication,
    snapshot: GitDiffSnapshot,
    refreshesRepository: bool,
    command = "",
    identifier = "",
    title = "",
    tooltip = "",
    grammarSources = none(seq[nimkit.MatterGrammarSource]),
    localFiles = true,
): bool =
  ## Show a repository diff, a static snapshot, or the output of `command`.
  ## A nonempty `identifier` keeps a static snapshot out of the project's
  ## repository diff tab.
  if frontend.isNil or frontend.dockController.isNil:
    return
  let
    controller = frontend.dockController
    identifier =
      if identifier.len > 0:
        identifier
      else:
        gitDiffTabIdentifier(snapshot.rootPath)
    title =
      if title.len > 0:
        title
      else:
        "Git Diff · " & (
          if snapshot.scopePath.len > 0: snapshot.scopePath.lastPathPart()
          elif refreshesRepository: snapshot.rootPath.lastPathPart()
          elif command.len > 0: command
          else: "stdin"
        )
    tooltip =
      if tooltip.len > 0:
        tooltip
      elif refreshesRepository:
        "Current Git diff"
      elif command.len > 0:
        "Output of `" & command & "` in " & snapshot.rootPath
      else:
        "Piped Git diff"
  for group in controller.groups:
    let document = group.documentForIdentifier(identifier)
    if not document.isNil:
      if not group.window.isNil and not group.window.isClosed():
        if document.contentView of KosmoGitDiffPanel:
          frontend.gitDiffPanel = KosmoGitDiffPanel(document.contentView)
          if refreshesRepository:
            frontend.gitDiffPanel.displayRepositoryDiff(
              snapshot.rootPath, snapshot.scopePath
            )
          elif command.len > 0:
            frontend.gitDiffPanel.displayCommandDiff(command, snapshot.rootPath)
          else:
            frontend.gitDiffPanel.displayDiff(snapshot)
        document.title = title
        document.tooltip = tooltip
        controller.activatePanelWindow(group.window)
        controller.activatePaneTab(group, document.identifier)
        return true
      discard document.close()
      let documentIndex = group.documentIndex(document.identifier)
      if documentIndex >= 0:
        group.documents.delete(documentIndex)
      let orderIndex = group.tabOrder.find(document.identifier)
      if orderIndex >= 0:
        group.tabOrder.delete(orderIndex)

  let group = controller.activePaneGroup()
  if group.isNil:
    return
  let
    panel =
      if refreshesRepository:
        newKosmoGitDiffPanel(
          snapshot.rootPath,
          group.pane.markdownControls.markdownPresentationStyle(
            KosmoThemeTarget.GitDiff
          ),
          snapshot.scopePath,
        )
      else:
        newKosmoGitDiffPanel(
          snapshot,
          group.pane.markdownControls.markdownPresentationStyle(
            KosmoThemeTarget.GitDiff
          ),
          grammarSources = grammarSources,
        )
    weakFrontend = frontend.xWindowLifecycle.frontend
    document = newKosmoPaneDocument(
      identifier = identifier,
      title = title,
      contentView = panel,
      preferredFirstResponder = panel.markdownView.textView(),
      tooltip = tooltip,
      onClose = proc(document: KosmoPaneDocument): bool =
        let panel = KosmoGitDiffPanel(document.contentView)
        panel.close()
        if not weakFrontend.isNil and weakFrontend{}.gitDiffPanel == panel:
          weakFrontend{}.gitDiffPanel = nil
          for candidate in weakFrontend{}.gitDiffPanels():
            if candidate != panel:
              weakFrontend{}.gitDiffPanel = candidate
        true,
    )
  if localFiles:
    panel.onOpenFile = frontend.gitDiffOpenFileHandler()
  if command.len > 0:
    panel.displayCommandDiff(command, snapshot.rootPath)
  if controller.openPaneDocument(group, document):
    frontend.gitDiffPanel = panel
    return true
  panel.close()

proc nearestGitDirectory(directory: string): string =
  var parent = absolutePath(directory)
  while true:
    if dirExists(parent / ".git") or fileExists(parent / ".git"):
      return parent
    let next = parent.parentDir()
    if next == parent:
      break
    parent = next
  # Let the worker report that this path is outside a repository.
  absolutePath(directory)

proc editorGitDirectory(frontend: KosmoApplication): string =
  let group = frontend.dockController.activePaneGroup()
  if group.isNil:
    return
  var id: KosmoBufferId
  if not group.selectedTabIdentifier.parseTabIdentifier(id):
    return
  for tab in group.editorView.editor.tabs():
    if tab.id == id and tab.filePath.isSome:
      return nearestGitDirectory(absolutePath(tab.filePath.get).parentDir())

proc gitViewRoot(frontend: KosmoApplication, path: string): string =
  if path.len > 0:
    return nearestGitDirectory(
      if dirExists(path):
        path
      else:
        absolutePath(path).parentDir()
    )
  let editorRoot = frontend.editorGitDirectory()
  if editorRoot.len > 0:
    return editorRoot
  let group = frontend.dockController.activePaneGroup()
  if not group.isNil:
    let document = group.documentForIdentifier(group.selectedTabIdentifier)
    if not document.isNil:
      if document.contentView of KosmoGitDiffPanel:
        result = KosmoGitDiffPanel(document.contentView).snapshot.rootPath
      elif document.contentView of KosmoGitHubPanel:
        result = KosmoGitHubPanel(document.contentView).snapshot.rootPath
  if result.len == 0:
    let projectRoot = frontend.fileTree.rootPath
    result = nearestGitDirectory(
      if projectRoot.len > 0:
        projectRoot
      else:
        getCurrentDir()
    )

proc showBranchComparison(frontend: KosmoApplication, root, branch: string) =
  if frontend.showGitDiffSnapshot(
    GitDiffSnapshot(source: gdsRepository, rootPath: nearestGitDirectory(root)),
    refreshesRepository = true,
  ):
    frontend.gitDiffPanel.selectComparison(
      GitDiffComparison(
        kind: gdckRevisionRange,
        fromRevision: "HEAD",
        toRevision: "refs/heads/" & branch,
      )
    )

proc showGitActionError(frontend: KosmoApplication, title, message: string) =
  let alert = nimkit.newAlert(title, message)
  defer:
    alert.window.close()
  frontend.window.attachDialog(alert.window)
  discard frontend.application.runModal(alert)

proc confirmBranchRemoval(
    frontend: KosmoApplication,
    root, base: string,
    branches: seq[gitstatus.GitBranchInfo],
    cleanup, bulk: bool,
): seq[gitstatus.GitBranchInfo] =
  let title =
    if bulk:
      "Clean Up Merged Branches"
    elif cleanup:
      "Clean Up " & branches[0].name
    else:
      "Delete " & branches[0].name
  let message =
    if bulk:
      "Select the local branches to remove from " & root.lastPathPart() & "."
    elif cleanup:
      "Remove this local branch after verifying its merge into " & base & "?"
    else:
      "This local branch may contain unmerged commits. Delete it anyway?"
  let confirm =
    if bulk:
      "Clean Up Selected"
    elif cleanup:
      "Clean Up"
    else:
      "Delete Branch"
  let alert = nimkit.newAlert(
    title, message, style = nimkit.asWarning, buttons = ["Cancel", confirm]
  )
  defer:
    alert.window.close()
  frontend.window.attachDialog(alert.window)
  var choices: seq[nimkit.Button]
  if bulk:
    let rows = nimkit.newStackView(nimkit.laVertical)
    rows.spacing = 4
    rows.alignment = nimkit.svaFill
    rows.setInheritedAppearance(frontend.window.effectiveAppearance())
    for branch in branches:
      let choice = nimkit.newCheckBox(branch.name)
      choice.state = nimkit.bsOn
      rows.addArrangedSubview(choice)
      choices.add choice
    let
      size = rows.fittingSize()
      height = min(size.height, 220.0'f32)
      scroll = nimkit.newScrollView(documentView = rows)
    rows.frame = nimkit.rect(0, 0, max(size.width, 400), size.height)
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    nimkit.newLayoutConstraint(scroll, nimkit.atHeight, constant = height).activate()
    alert.accessoryView = scroll
    alert.window.frame =
      nimkit.rect(alert.window.frame().origin, nimkit.initSize(460, 160 + height))
  if frontend.application.runModal(alert) != alert.buttonResponse(1):
    return
  if bulk:
    for index, choice in choices:
      if choice.state == nimkit.bsOn:
        result.add branches[index]
  else:
    result = branches

proc canChangeGitWorkTree(
    frontend: KosmoApplication, manager: KosmoWindowManager, title: string
): bool =
  for existing in manager.frontends:
    for tab in existing.dockController.editor.tabs():
      if tab.modified:
        frontend.showGitActionError(
          title, "Save or close unsaved editor changes first."
        )
        return false
  true

proc canonicalPath(path: string): string =
  try:
    expandFilename(path)
  except OSError:
    normalizedPath(absolutePath(path))

func pathWithin(path, directory: string): bool =
  path == directory or path.startsWith(directory / "")

proc canRemoveWorktree(
    frontend: KosmoApplication,
    manager: KosmoWindowManager,
    worktree: gitstatus.GitWorktreeInfo,
): bool =
  const title = "Cannot remove worktree"
  let directory = canonicalPath(worktree.path)
  for existing in manager.frontends:
    for root in existing.fileTree.rootPaths:
      if canonicalPath(root).pathWithin(directory):
        frontend.showGitActionError(
          title, "Close the Kosmo window or folder showing " & root & " first."
        )
        return false
    let editor = existing.dockController.editor
    for tab in editor.tabs():
      if tab.modified and tab.filePath.isSome and
          canonicalPath(absolutePath(tab.filePath.get, editor.workingDirectory))
          .pathWithin(directory):
        frontend.showGitActionError(
          title, "Save or close unsaved editor changes in the worktree first."
        )
        return false
  true

proc confirmWorktreeRemoval(
    frontend: KosmoApplication, worktree: gitstatus.GitWorktreeInfo
): tuple[confirmed, force: bool] =
  let
    kept =
      if worktree.branch.len > 0:
        " The branch " & worktree.branch & " is kept."
      else:
        ""
    message =
      if worktree.prunable:
        "The worktree folder at " & worktree.path &
          " is missing. Remove Git's record of it?"
      else:
        "Delete the worktree folder at " & worktree.path & "?" & kept
    alert = nimkit.newAlert(
      "Remove Worktree " & worktree.path.lastPathPart(),
      message,
      style = nimkit.asWarning,
      buttons = ["Cancel", "Remove Worktree"],
    )
    force = nimkit.newCheckBox("Discard uncommitted and untracked changes")
  defer:
    alert.window.close()
  frontend.window.attachDialog(alert.window)
  if not worktree.prunable:
    alert.window.frame = nimkit.rect(
      alert.window.frame().origin,
      nimkit.initSize(alert.window.frame().size.width, KosmoRenameAlertHeight),
    )
    alert.accessoryView = force
    discard alert.rebuildAlertView()
  if frontend.application.runModal(alert) == alert.buttonResponse(1):
    result = (true, force.state == nimkit.bsOn)

proc promptWorktreeCreation(
    frontend: KosmoApplication, request: gitstatus.GitWorktreeRequest
): tuple[confirmed, open: bool, request: gitstatus.GitWorktreeRequest] =
  let
    title =
      if request.createBranch:
        "New Worktree"
      else:
        "Check Out " & request.branch & " in New Worktree"
    message =
      if request.createBranch:
        "Create a branch from " & (if request.base.len > 0: request.base else: "HEAD") &
          " and check it out in a new worktree."
      else:
        "Choose where to check out " & request.branch & "."
    alert = nimkit.newAlert(title, message, buttons = ["Cancel", "Create Worktree"])
    rows = nimkit.newStackView(nimkit.laVertical)
    branchField = nimkit.newTextField(request.branch)
    locationField = nimkit.newTextField(request.path)
    openBox = nimkit.newCheckBox("Open in a new window")
  defer:
    alert.window.close()
  frontend.window.attachDialog(alert.window)
  rows.spacing = 4
  rows.alignment = nimkit.svaFill
  rows.setInheritedAppearance(frontend.window.effectiveAppearance())
  if request.createBranch:
    rows.addArrangedSubview(nimkit.newLabel("Branch name"))
    rows.addArrangedSubview(branchField)
  locationField.placeholder = "Beside the main worktree, named after the branch"
  rows.addArrangedSubview(nimkit.newLabel("Location"))
  rows.addArrangedSubview(locationField)
  openBox.state = nimkit.bsOn
  rows.addArrangedSubview(openBox)
  let size = rows.fittingSize()
  rows.frame = nimkit.rect(0, 0, 400, size.height)
  nimkit.newLayoutConstraint(rows, nimkit.atHeight, constant = size.height).activate()
  alert.accessoryView = rows
  alert.window.frame =
    nimkit.rect(alert.window.frame().origin, nimkit.initSize(460, 170 + size.height))
  discard alert.rebuildAlertView()
  discard alert.window.makeFirstResponder(
    if request.createBranch: branchField else: locationField
  )
  if frontend.application.runModal(alert) != alert.buttonResponse(1):
    return
  result.request = request
  result.request.branch = branchField.text().strip()
  result.request.path = locationField.text().strip().expandTilde()
  if result.request.branch.len == 0:
    frontend.showGitActionError("Could not create worktree", "Enter a branch name.")
    return
  result.confirmed = true
  result.open = openBox.state == nimkit.bsOn

proc reloadGitWorkTrees(manager: KosmoWindowManager) =
  for existing in manager.frontends:
    for tab in existing.dockController.editor.tabs():
      if tab.filePath.isSome:
        let path = absolutePath(
          tab.filePath.get, existing.dockController.editor.workingDirectory
        )
        if fileExists(path):
          existing.dockController.editor.reloadUnmodifiedFile(path)
    existing.fileTree.refresh()
    discard existing.fileTree.refreshGitStatus()
    for group in existing.dockController.groups:
      group.editorView.refresh()

proc showPullRequestDiff*(
    frontend: KosmoApplication, rootPath: string, item: GitHubItem
): bool {.discardable.} =
  ## Fetch and open the PR's base-to-head comparison without checking out a branch.
  let repository = item.pullRequestRepository()
  if frontend.isNil or repository.len == 0 or item.baseBranch.len == 0 or
      item.headBranch.len == 0:
    return
  if not frontend.showGitDiffSnapshot(
    GitDiffSnapshot(source: gdsRepository, rootPath: rootPath),
    refreshesRepository = true,
  ):
    return
  let prefix = "refs/kosmo/pull/" & $item.number
  frontend.gitDiffPanel.selectComparison(
    GitDiffComparison(
      kind: gdckRevisionRange,
      fromRevision: prefix & "/base",
      toRevision: prefix & "/head",
      pullRequestRepository: repository,
      pullRequestNumber: item.number,
      pullRequestBaseBranch: item.baseBranch,
      pullRequestHeadBranch: item.headBranch,
    )
  )
  true

proc showGitHub*(frontend: KosmoApplication, path = ""): bool {.discardable.} =
  ## Show GitHub issues and PRs for a path, the focused project root, or the
  ## active repository. Each repository root has its own tab; showing a root
  ## again selects and refreshes that tab.
  if frontend.isNil or frontend.dockController.isNil:
    return
  var projectPath = path
  if projectPath.len == 0:
    let tree = frontend.fileTree
    let window = frontend.application.keyWindow()
    if not tree.isNil and not window.isNil and window.firstResponder == tree:
      let selected = tree.selectedItemIdentifier()
      if selected in tree.rootPaths:
        projectPath = selected
  let root = frontend.gitViewRoot(projectPath)
  let controller = frontend.dockController
  let identifier = gitHubTabIdentifier(root)
  let title = "GitHub · " & root.lastPathPart()
  for group in controller.groups:
    let document = group.documentForIdentifier(identifier)
    if not document.isNil:
      if not group.window.isNil and not group.window.isClosed():
        frontend.gitHubPanel = KosmoGitHubPanel(document.contentView)
        frontend.gitHubPanel.displayRepository(root)
        document.title = title
        document.tooltip = root
        controller.activatePanelWindow(group.window)
        controller.activatePaneTab(group, document.identifier)
        return true
      discard document.close()
      let documentIndex = group.documentIndex(document.identifier)
      if documentIndex >= 0:
        group.documents.delete(documentIndex)
      let orderIndex = group.tabOrder.find(document.identifier)
      if orderIndex >= 0:
        group.tabOrder.delete(orderIndex)
  let group = controller.activePaneGroup()
  if group.isNil:
    return
  let panel = newKosmoGitHubPanel(
    root, group.pane.markdownControls.markdownPresentationStyle(KosmoThemeTarget.GitHub)
  )
  let weakFrontend = frontend.xWindowLifecycle.frontend
  let document = newKosmoPaneDocument(
    identifier,
    title,
    panel,
    preferredFirstResponder = panel.markdownView.textView(),
    tooltip = root,
    onClose = proc(document: KosmoPaneDocument): bool =
      let panel = KosmoGitHubPanel(document.contentView)
      panel.close()
      if not weakFrontend.isNil and weakFrontend{}.gitHubPanel == panel:
        weakFrontend{}.gitHubPanel = nil
        for candidate in weakFrontend{}.gitHubPanels():
          if candidate != panel:
            weakFrontend{}.gitHubPanel = candidate
      true,
  )
  panel.linkHandler = proc(link: string): bool =
    if not weakFrontend.isNil:
      return weakFrontend{}.application.workspace().openUrl(link).succeeded
  panel.diffHandler = proc(rootPath: string, item: GitHubItem): bool =
    if not weakFrontend.isNil:
      return weakFrontend{}.showPullRequestDiff(rootPath, item)
  if controller.openPaneDocument(group, document):
    frontend.gitHubPanel = panel
    return true
  panel.close()

proc agentProjectRoot(frontend: KosmoApplication, path: string): string =
  ## Use the focused project root, the root holding the active tab's file or
  ## repository, then the first root. Each root has its own tab, and new chats
  ## start in it. Discovery runs on the panel worker.
  if path.len > 0:
    return normalizedPath(absolutePath(path))
  let tree = frontend.fileTree
  var roots: seq[string]
  if not tree.isNil:
    let window = frontend.application.keyWindow()
    if not window.isNil and window.firstResponder == tree:
      let selected = tree.selectedItemIdentifier()
      if selected in tree.rootPaths:
        return normalizedPath(absolutePath(selected))
    for root in tree.rootPaths:
      roots.add normalizedPath(absolutePath(root))
  var active: string
  let group = frontend.dockController.activePaneGroup()
  if not group.isNil:
    var id: KosmoBufferId
    if group.selectedTabIdentifier.parseTabIdentifier(id):
      for tab in group.editorView.editor.tabs():
        if tab.id == id and tab.filePath.isSome:
          active = absolutePath(tab.filePath.get)
    else:
      let document = group.documentForIdentifier(group.selectedTabIdentifier)
      if not document.isNil:
        if document.contentView of KosmoAgentPanel:
          let panel = KosmoAgentPanel(document.contentView)
          if panel.remoteConnection.isNil:
            return panel.projectPath
        elif document.contentView of KosmoGitDiffPanel:
          let diff = KosmoGitDiffPanel(document.contentView)
          if not diff.onOpenFile.isNil:
            active = diff.snapshot.rootPath
        elif document.contentView of KosmoGitHubPanel:
          active = KosmoGitHubPanel(document.contentView).snapshot.rootPath
  if active.len > 0:
    active = normalizedPath(active)
    # The innermost root wins when roots are nested.
    for root in roots:
      if (active == root or active.isRelativeTo(root)) and root.len > result.len:
        result = root
    if result.len > 0:
      return
  result =
    (if roots.len > 0: roots[0]
    elif active.len > 0: active
    else: getCurrentDir())

proc agentTabIdentifier(rootPath: string): string =
  KosmoAgentTabIdentifier & ":" & rootPath

proc showAgentEditDiff(
    frontend: KosmoApplication, title, rootPath, patch: string, panel: KosmoAgentPanel
): bool =
  let snapshot = parseGitDiff(patch, rootPath)
  let remote = panel.remoteConnection
  let host = (if remote.isNil: "" else: remote.project.host & ":")
  frontend.showGitDiffSnapshot(
    snapshot,
    refreshesRepository = false,
    identifier = KosmoAgentDiffTabIdentifier & host,
    localFiles = remote.isNil,
    grammarSources = some(panel.markdownView.matterGrammarSources()),
    title = "Agent Diff · " & host & title,
    tooltip = "Edits recorded by agents in " & host & rootPath,
  )

proc openAgentSessions(
  frontend: KosmoApplication,
  path: string,
  filter: Option[AgentFilter],
  remote = RemoteProject(),
  remember = true,
): bool

proc trackRemoteProject(
    frontend: KosmoApplication,
    panel: KosmoAgentPanel,
    root: string,
    project: RemoteProject,
    remember: bool,
) =
  if frontend.xWindowManager.isNil:
    return
  let owner = frontend.xWindowManager
  let record = proc() =
    if not owner.isNil:
      let manager = owner{}
      manager.config.recordRemoteProject(root, project, remember)
      discard manager.config.saveKosmoConfig(manager.configPath)
  panel.onRemoteReady = nil
  if not remember or panel.remoteConnection.mode in {persistent, direct}:
    record()
  else:
    # Failed connections must not displace a working entry.
    panel.onRemoteReady = record

proc connectAgentProject(
    frontend: KosmoApplication, root: string, choice: RemoteProject
) =
  if choice.path.len > 0:
    discard frontend.openAgentSessions(root, none(AgentFilter), choice)
    return
  var previous = choice
  if not frontend.xWindowManager.isNil:
    for project in frontend.xWindowManager{}.config.remoteProjects.getOrDefault(root):
      if choice.host.len == 0 or project.host == choice.host:
        previous = project
        break
  let
    alert = nimkit.newAlert(
      "Connect via SSH",
      "Open a remote agent tab. The host needs kosmo-remote and a signed-in agent.",
      buttons = ["Cancel", "Connect"],
    )
    rows = nimkit.newStackView(nimkit.laVertical)
    host = nimkit.newTextField(previous.host)
    folder = nimkit.newTextField(previous.path)
    persistentBox =
      nimkit.newCheckBox("Keep agents running after disconnect when available")
    remember = nimkit.newCheckBox("Remember this destination for this workspace")
  defer:
    alert.window.close()
  frontend.window.attachDialog(alert.window)
  rows.spacing = 5
  rows.alignment = nimkit.svaFill
  rows.setInheritedAppearance(frontend.window.effectiveAppearance())
  host.placeholder = "SSH alias or user@host"
  folder.placeholder = "~/src/" & root.lastPathPart()
  persistentBox.state = (if previous.direct: nimkit.bsOff else: nimkit.bsOn)
  remember.state = nimkit.bsOn
  for view in [
    nimkit.View(nimkit.newLabel("Host")),
    host,
    nimkit.newLabel("Remote project folder"),
    folder,
    persistentBox,
    remember,
  ]:
    rows.addArrangedSubview(view)
  let height = rows.fittingSize().height
  rows.frame = nimkit.rect(0, 0, 440, height)
  nimkit.newLayoutConstraint(rows, nimkit.atHeight, constant = height).activate()
  alert.accessoryView = rows
  alert.window.frame =
    nimkit.rect(alert.window.frame().origin, nimkit.initSize(500, 186 + height))
  discard alert.rebuildAlertView()
  discard alert.window.makeFirstResponder(if choice.host.len > 0: folder else: host)
  if frontend.application.runModal(alert) != alert.buttonResponse(1):
    return
  let target = RemoteProject(
    host: strutils.strip(host.text()),
    path: strutils.strip(folder.text()),
    direct: persistentBox.state != nimkit.bsOn,
  )
  if not target.host.validHost() or target.path.len == 0:
    frontend.showGitActionError(
      "Could not connect", "Enter an SSH host and a remote project folder."
    )
    return
  discard frontend.openAgentSessions(
    root, none(AgentFilter), target, remember.state == nimkit.bsOn
  )

proc agentRemotePicker(frontend: KosmoApplication, root: string): AgentRemotePicker =
  when defined(posix):
    let owner = frontend.xWindowLifecycle.frontend
    result.destinations = proc(): AgentDestinations =
      if owner.isNil:
        return
      result.hosts = configuredSshHosts()
      let frontend = owner{}
      if not frontend.xWindowManager.isNil:
        result.recent =
          frontend.xWindowManager{}.config.remoteProjects.getOrDefault(root)
      # Connection indicators reflect open tabs only. Never probe an alias.
      for (_, _, panel) in frontend.agentDocuments():
        let remote = panel.remoteConnection
        if not remote.isNil and remote.mode in {persistent, direct}:
          result.connected.add remote.project
    result.select = proc(project: RemoteProject) =
      if not owner.isNil:
        owner{}.connectAgentProject(root, project)
    result.clearHistory = proc() =
      if not owner.isNil and not owner{}.xWindowManager.isNil:
        let manager = owner{}.xWindowManager{}
        manager.config.remoteProjects.del(root)
        discard manager.config.saveKosmoConfig(manager.configPath)

proc openAgentSessions(
    frontend: KosmoApplication,
    path: string,
    filter: Option[AgentFilter],
    remote: RemoteProject,
    remember: bool,
): bool =
  ## Show the prompts and edits of a project's agent sessions.
  if frontend.isNil or frontend.dockController.isNil:
    return
  let
    controller = frontend.dockController
    root = frontend.agentProjectRoot(path)
    isRemote = remote.host.len > 0
    identifier = agentTabIdentifier(
      if isRemote:
        "ssh://" & remote.host & "/" & remote.path
      else:
        root
    )
  for group in controller.groups:
    let document = group.documentForIdentifier(identifier)
    if not document.isNil and not group.window.isNil and not group.window.isClosed():
      let panel = KosmoAgentPanel(document.contentView)
      if isRemote:
        frontend.trackRemoteProject(panel, root, remote, remember)
      if isRemote and panel.remoteConnection.mode == disconnected:
        panel.remoteConnection.project = remote
        panel.reconnect()
      elif filter.isSome and panel.providerFilter != filter.get():
        panel.selectProvider(filter.get())
      else:
        panel.refresh()
      controller.activatePanelWindow(group.window)
      controller.activatePaneTab(group, document.identifier)
      return true
  let group = controller.activePaneGroup()
  if group.isNil:
    return
  var directories =
    [apClaude: defaultDirectory(apClaude), apCodex: defaultDirectory(apCodex)]
  if not frontend.xWindowManager.isNil:
    let config = frontend.xWindowManager{}.config
    for (provider, chosen) in [
      (apClaude, config.agentClaudeDirectory), (apCodex, config.agentCodexHome)
    ]:
      if chosen.len > 0 and dirExists(chosen):
        directories[provider] = chosen
  let weakFrontend = frontend.xWindowLifecycle.frontend
  let panel = newKosmoAgentPanel(
    (if isRemote: remote.path else: root),
    group.pane.markdownControls.markdownPresentationStyle(KosmoThemeTarget.Markdown),
    configDirectory = directories[apClaude],
    codexDirectory = directories[apCodex],
    filter = filter.get(afAll),
    remote = remote,
    remotePicker = frontend.agentRemotePicker(root),
  )
  if isRemote:
    frontend.trackRemoteProject(panel, root, remote, remember)
  panel.markdownView.matterGrammarSources = controller.editor.viewerGrammarSources()
  let document = newKosmoPaneDocument(
    identifier,
    panel.tabTitle(),
    panel,
    preferredFirstResponder = panel.composer.textView(),
    tooltip =
      "Agent sessions in " & (if isRemote: remote.host & ":" & remote.path
      else: root),
    onClose = proc(document: KosmoPaneDocument): bool =
      KosmoAgentPanel(document.contentView).close()
      true,
  )
  var weakPanel: backrefs.BackRef[KosmoAgentPanel]
  weakPanel.target = panel
  panel.diffHandler = proc(title, rootPath, patch: string): bool =
    if not weakFrontend.isNil and not weakPanel.isNil:
      return weakFrontend{}.showAgentEditDiff(title, rootPath, patch, weakPanel{})
  if not isRemote:
    panel.openFileHandler = proc(path: string): bool =
      if not weakFrontend.isNil:
        return weakFrontend{}.openPath(path)
  panel.webLinkHandler = proc(link: string): bool =
    if not weakFrontend.isNil:
      return weakFrontend{}.application.workspace().openUrl(link).succeeded
  panel.terminalHandler = proc(directory, command: string): bool =
    if not weakFrontend.isNil:
      return weakFrontend{}.openTerminalCommand(directory, command)
  panel.profileHandler = proc(provider: AgentProvider, directory: string) =
    if isRemote:
      return
    # New Agent session tabs open with the account chosen last.
    if weakFrontend.isNil or weakFrontend{}.xWindowManager.isNil:
      return
    let manager = weakFrontend{}.xWindowManager{}
    let chosen = (if directory == defaultDirectory(provider): "" else: directory)
    case provider
    of apClaude:
      manager.config.agentClaudeDirectory = chosen
    of apCodex:
      manager.config.agentCodexHome = chosen
    discard manager.config.saveKosmoConfig(manager.configPath)
  if controller.openPaneDocument(group, document):
    return true
  panel.close()

proc showAgentSessions*(frontend: KosmoApplication, path = ""): bool {.discardable.} =
  frontend.openAgentSessions(path, none(AgentFilter))

proc showClaudeSessions*(frontend: KosmoApplication, path = ""): bool {.discardable.} =
  frontend.openAgentSessions(path, some(afClaude))

proc deliverAgentHookEvent*(
    frontend: KosmoApplication, event: AgentHookEvent
): bool {.discardable.} =
  ## Update open Agent session tabs for the event's project.
  for (group, document, panel) in frontend.agentDocuments():
    if panel.handleHookEvent(event):
      group.syncAgentTitle(document, panel)
      result = true

proc showGitDiff*(frontend: KosmoApplication, path = ""): bool {.discardable.} =
  ## Show the selected editor file's repository, or a scoped diff for an explicit path.
  if frontend.isNil:
    return
  frontend.showGitDiffSnapshot(
    GitDiffSnapshot(
      source: gdsRepository,
      rootPath: frontend.gitViewRoot(path),
      scopePath:
        if path.len > 0:
          normalizedPath(absolutePath(path))
        else:
          "",
    ),
    refreshesRepository = true,
  )

proc updateProjectWindowTitle(frontend: KosmoApplication)
proc syncStickyFolder(frontend: KosmoApplication)
proc newStickyNote*(frontend: KosmoApplication): KosmoStickyView {.discardable.}

proc performFileTreeAction(
    frontend: KosmoApplication, path: string, action: FileTreeItemAction
) =
  if action in {ftiaCopyFullPath, ftiaCopyRelativePath}:
    let fullPath = normalizedPath(absolutePath(path))
    let copiedPath =
      if action == ftiaCopyRelativePath:
        frontend.fileTree.projectRelativePath(fullPath)
      else:
        fullPath
    discard nimkit.generalPasteboard().replaceWithPlainText(copiedPath)
    return
  if action == ftiaGitDiff:
    discard frontend.showGitDiff(path)
    return
  if action == ftiaAgentSessions:
    discard frontend.showAgentSessions(path)
    return
  if action == ftiaRemoveRoot:
    if frontend.fileTree.removeRootPath(path):
      frontend.updateProjectWindowTitle()
      frontend.syncStickyFolder()
      if not frontend.searchPanel.isNil:
        frontend.searchPanel.rootPaths = frontend.fileTree.rootPaths
    return
  let
    renaming = action == ftiaRename
    title = if renaming: "Rename" else: "Delete"
    alert = nimkit.newAlert(
      title & " " & path.lastPathPart(),
      if renaming:
        path
      else:
        "Permanently delete " & path & "?",
      buttons = [title, "Cancel"],
    )
    nameField = nimkit.newTextField(path.lastPathPart())
  defer:
    alert.window.close()
  frontend.window.attachDialog(alert.window)
  if renaming:
    alert.window.frame = nimkit.rect(
      alert.window.frame().origin,
      nimkit.initSize(alert.window.frame().size.width, KosmoRenameAlertHeight),
    )
    alert.accessoryView = nameField
  discard alert.rebuildAlertView()
  if renaming:
    discard alert.window.makeFirstResponder(nameField)
  if frontend.application.runModal(alert) != 1:
    return
  try:
    if renaming:
      discard frontend.fileTree.renameItem(path, nameField.text())
    else:
      frontend.fileTree.deleteItem(path)
    for panel in frontend.gitDiffPanels():
      panel.scheduleRepositoryRefresh()
    for panel in frontend.gitHubPanels():
      panel.scheduleRepositoryRefresh()
  except CatchableError as error:
    let failure = nimkit.newAlert("Could not " & title.toLowerAscii(), error.msg)
    defer:
      failure.window.close()
    frontend.window.attachDialog(failure.window)
    discard frontend.application.runModal(failure)

proc showCommandGitDiff*(
    frontend: KosmoApplication, command, workingDirectory: string
): bool {.discardable.} =
  ## Show the diff printed by a shell command; Refresh re-runs the command.
  frontend.showGitDiffSnapshot(
    GitDiffSnapshot(
      source: gdsStandardInput, rootPath: normalizedPath(absolutePath(workingDirectory))
    ),
    refreshesRepository = false,
    command = command,
  )

proc showPipedGitDiff*(
    frontend: KosmoApplication, content, workingDirectory: string
): bool {.discardable.} =
  ## Show a static unified diff received through standard input.
  frontend.showGitDiffSnapshot(
    parseGitDiff(content, workingDirectory), refreshesRepository = false
  )

func ownsWindow(frontend: KosmoApplication, window: nimkit.Window): bool =
  if frontend.isNil or window.isNil or frontend.dockController.isNil:
    return
  for host in frontend.dockController.hosts:
    if host.window == window:
      return true

proc showAbout(manager: KosmoWindowManager) =
  if manager.aboutWindow.isNil or manager.aboutWindow.isClosed():
    manager.aboutWindow = manager.application.newKosmoAboutWindow()
  manager.aboutWindow.applyInterfaceAppearance(manager.interfaceAppearance())
  manager.application.activateWindow(manager.aboutWindow)

proc closeAbout(manager: KosmoWindowManager) =
  if not manager.aboutWindow.isNil:
    manager.aboutWindow.close()
    manager.aboutWindow = nil

proc closeKeyAuxiliaryWindow(manager: KosmoWindowManager): bool =
  let window = manager.application.keyWindow()
  if window.isNil:
    return
  for frontend in manager.frontends:
    if frontend.ownsWindow(window):
      return
  discard window.sendAction(nimkit.actionSelector(sig"performClose"))
  true

proc activeFrontend(manager: KosmoWindowManager): KosmoApplication =
  if manager.isNil:
    return
  let keyWindow = manager.application.keyWindow()
  for frontend in manager.frontends:
    if not frontend.xClosed and frontend.ownsWindow(keyWindow):
      return frontend
  let mainWindow = manager.application.mainWindow()
  for frontend in manager.frontends:
    if not frontend.xClosed and frontend.ownsWindow(mainWindow):
      return frontend
  if manager.frontends.len > 0:
    for index in countdown(manager.frontends.high, 0):
      if not manager.frontends[index].xClosed:
        return manager.frontends[index]

const
  KosmoReviewSaveResponse = nimkit.PanelResponseOk
  KosmoReviewDiscardResponse = 2

proc sessionHasUnsavedData(manager: KosmoWindowManager): bool =
  ## Return whether any open frontend of the session reports unsaved changes.
  if manager.isNil:
    return
  for frontend in manager.frontends:
    if not frontend.xClosed and frontend.dockController.hasUnsavedData():
      return true

proc groupForBuffer(
    controller: KosmoDockController, id: KosmoBufferId
): KosmoEditorGroup =
  ## Return the group presenting the buffer, preferring the active pane.
  let active = controller.activePaneGroup()
  if not active.isNil and id in active.editorView.bufferIds:
    return active
  for group in controller.groups:
    if id in group.editorView.bufferIds:
      return group

proc unsavedTabIds(
    controller: KosmoDockController, window: nimkit.Window = nil
): seq[KosmoBufferId] =
  ## Return the unsaved editor tab identifiers of the controller, or only the
  ## ones presented by `window` when given.
  if controller.isNil:
    return
  let tabs = controller.editor.tabs()
  for group in controller.groups:
    if not window.isNil and group.window != window:
      continue
    for tab in tabs:
      if tab.modified and (
        not group.editorView.usesBufferSubset or tab.id in group.editorView.bufferIds
      ) and tab.id notin result:
        result.add tab.id

proc saveUnsavedEditorTabs(
    controller: KosmoDockController,
    window: nimkit.Window = nil,
    savePanel: nimkit.SavePanel = nil,
): bool =
  ## Save the controller's unsaved editor tabs — all of them, or only the ones
  ## presented by `window` — asking for a file for the untitled ones. The first
  ## save the user cancels or that fails stops the review and returns false,
  ## leaving the window or session running.
  if controller.isNil:
    return true
  let dirtyIds = controller.unsavedTabIds(window)
  for group in controller.groups:
    if not window.isNil and group.window != window:
      continue
    for document in group.documents:
      if document.modified and not document.save():
        return false
  for id in dirtyIds:
    let group = controller.groupForBuffer(id)
    if group.isNil:
      continue
    controller.activatePaneTab(group, id.tabIdentifier, focus = false)
    if not controller.saveCurrentPaneTab(group, savePanel):
      return false
  true

proc discardUnsavedEditorTabs(
    controller: KosmoDockController, window: nimkit.Window = nil
) =
  ## Forget the unsaved edits of the controller's editor tabs — all of them,
  ## or only the ones presented by `window` — so a reviewed close cannot lose
  ## work the user chose to drop.
  if controller.isNil:
    return
  for id in controller.unsavedTabIds(window):
    controller.editor.markBufferSaved(id)
  for group in controller.groups:
    if not window.isNil and group.window != window:
      continue
    for document in group.documents:
      document.modified = false
    group.editorView.lastTabs.setLen(0)
    group.editorView.refresh()

proc saveSessionUnsavedData(
    manager: KosmoWindowManager, savePanel: nimkit.SavePanel = nil
): bool =
  ## Save the unsaved editors of every open frontend; see saveUnsavedEditorTabs.
  for frontend in manager.frontends:
    if frontend.xClosed:
      continue
    if not frontend.dockController.saveUnsavedEditorTabs(savePanel = savePanel):
      return false
  true

proc presentUnsavedChangesReview(
    controller: KosmoDockController,
    window: nimkit.Window,
    informativeText, discardTitle: string,
    onSave, onDiscard: proc() {.closure.},
): bool {.discardable.} =
  ## Present the Save/Discard/Cancel review sheet for unsaved work owned by
  ## the controller. `onSave` and `onDiscard` run after the sheet closes;
  ## cancelling runs neither. Returns false when no sheet could be presented.
  if controller.isNil or window.isNil:
    return
  let frontend = controller.frontend[]
  if frontend.isNil or frontend.application.isNil:
    return
  let app = frontend.application
  if not app.modalSession().isNil:
    # A sheet or panel is already reviewing something; stacking another
    # review on top of it would leave the first session orphaned.
    return
  let alert = nimkit.newAlert(
    "Unsaved Changes",
    informativeText,
    style = nimkit.asWarning,
    buttons = ["Save", discardTitle, "Cancel"],
  )
  alert.window.followDialogOwner(window)
  discard alert.rebuildAlertView()
  alert.contentView.layoutSubtreeIfNeeded()
  var session: nimkit.ModalSession
  alert.prepareForModal(
    proc(response: int) =
      if session.isNil:
        return
      app.endModalSession(session)
      alert.window.close()
      case response
      of KosmoReviewSaveResponse:
        onSave()
      of KosmoReviewDiscardResponse:
        onDiscard()
      else:
        discard
  )
  session = app.beginModalSheet(window, alert.window)
  true

proc requestQuit*(manager: KosmoWindowManager, savePanel: nimkit.SavePanel = nil) =
  ## Quit Kosmo, first reviewing unsaved editors with the user. `savePanel`
  ## replaces the Save As flow for untitled editors, which keeps tests free of
  ## a nested modal loop.
  if manager.isNil:
    return
  let app = manager.application
  if app.isNil:
    return
  if not manager.sessionHasUnsavedData():
    discard app.terminate()
    return
  let frontend = manager.activeFrontend()
  if frontend.isNil or frontend.window.isNil:
    # Without a window to host the review the unsaved work cannot be
    # presented, so keep the session running instead of losing it silently.
    return
  discard frontend.dockController.presentUnsavedChangesReview(
    frontend.window,
    "Kosmo has editors with unsaved changes.",
    "Discard All",
    onSave = proc() =
      if manager.saveSessionUnsavedData(savePanel):
        discard app.terminate()
    ,
    onDiscard = proc() =
      discard app.terminate(),
  )

proc requestQuit*(frontend: KosmoApplication) =
  ## Quit through the owning session so unsaved editors are reviewed first.
  if frontend.isNil:
    return
  let manager = frontend.xWindowManager{}
  if not manager.isNil:
    manager.requestQuit()
  elif not frontend.application.isNil:
    discard frontend.application.terminate()

proc reviewWindowClose(
    controller: KosmoDockController,
    window: nimkit.Window,
    savePanel: nimkit.SavePanel = nil,
): bool =
  ## Review unsaved editors before `window` closes. Returns false when a
  ## review sheet took over the close decision or vetoed it.
  if controller.isNil or window.isNil:
    return true
  let
    frontend = controller.frontend[]
    # Closing the primary window tears down every window of the frontend, so
    # its review covers all of the frontend's editors.
    reviewsWholeFrontend = not frontend.isNil and frontend.window == window
    scope = if reviewsWholeFrontend: nil else: window
  let hasUnsaved =
    if reviewsWholeFrontend:
      controller.hasUnsavedData()
    else:
      controller.hasUnsavedData(window)
  if not hasUnsaved:
    return true
  discard controller.presentUnsavedChangesReview(
    window,
    if reviewsWholeFrontend:
      "Kosmo has editors with unsaved changes."
    else:
      "This window has editors with unsaved changes.",
    "Discard",
    onSave = proc() =
      if controller.saveUnsavedEditorTabs(scope, savePanel):
        window.close()
    ,
    onDiscard = proc() =
      controller.discardUnsavedEditorTabs(scope)
      window.close(),
  )
  false

proc performKosmoMenuAction(
    self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
) =
  let
    manager = KosmoWindowManager(self)
    identifier = $invocation.selector
  invocation.setResult(())
  case identifier
  of "orderFrontStandardAboutPanel":
    manager.showAbout()
    return
  of KosmoQuitAction:
    manager.requestQuit()
    return
  of KosmoOpenFileAction:
    manager.chooseFile()
    return
  of KosmoOpenProjectAction:
    manager.chooseProject()
    return
  of KosmoCloseTabAction, KosmoCloseWindowAction:
    if manager.closeKeyAuxiliaryWindow():
      return
  else:
    discard
  let active = manager.activeFrontend()
  if active.isNil:
    return
  let
    controller = active.dockController
    group = controller.activePaneGroup()
  case identifier
  of KosmoShowSettingsAction:
    discard active.showSettings()
  of KosmoNewFileAction:
    discard active.newEditorTab()
  of KosmoQuickOpenAction:
    discard active.showQuickOpen()
  of KosmoNewTerminalAction:
    discard active.newTerminal()
  of KosmoShowTerminalAction:
    discard active.showTerminal()
  of KosmoShowGitDiffAction:
    discard active.showGitDiff()
  of KosmoShowGitHubAction:
    discard active.showGitHub()
  of KosmoShowAgentAction:
    discard active.showAgentSessions()
  of KosmoNewStickyAction:
    discard active.newStickyNote()
  of KosmoSaveAction:
    controller.saveCurrentPaneTab(group)
  of KosmoCloseTabAction:
    controller.closeCurrentPaneTab(group)
  of KosmoCloseWindowAction:
    if not group.isNil:
      discard controller.closeWindow(group.window)
  of KosmoPreviousTabAction:
    controller.selectRelativePaneTab(group, -1)
  of KosmoNextTabAction:
    controller.selectRelativePaneTab(group, 1)
  of KosmoSplitHorizontalAction:
    discard controller.splitCurrentPaneTab(group, nimkit.dpBottom)
  of KosmoSplitVerticalAction:
    discard controller.splitCurrentPaneTab(group, nimkit.dpRight)
  of KosmoShowFileExplorerAction:
    discard active.showFileExplorer()
  of KosmoRevealActiveFileAction:
    discard active.revealActiveFile()
  of KosmoFindInFilesAction, KosmoReplaceInFilesAction:
    discard active.showFindInFiles(replacing = identifier == KosmoReplaceInFilesAction)
  of KosmoFocusToolbarAction:
    discard controller.focusToolToolbar()
  else:
    if identifier.startsWith(KosmoFocusPanelActionPrefix):
      discard
        controller.focusPanel(nimkit.actionSelector(identifier).focusPanelNumber())

proc installKosmoMenuActions(manager: KosmoWindowManager) =
  for identifier in [
    "orderFrontStandardAboutPanel", KosmoQuitAction, KosmoOpenFileAction,
    KosmoOpenProjectAction, KosmoShowSettingsAction, KosmoNewFileAction,
    KosmoQuickOpenAction, KosmoNewTerminalAction, KosmoShowTerminalAction,
    KosmoShowGitDiffAction, KosmoShowGitHubAction, KosmoShowAgentAction,
    KosmoNewStickyAction, KosmoSaveAction, KosmoCloseTabAction, KosmoCloseWindowAction,
    KosmoPreviousTabAction, KosmoNextTabAction, KosmoSplitHorizontalAction,
    KosmoSplitVerticalAction, KosmoShowFileExplorerAction, KosmoRevealActiveFileAction,
    KosmoFindInFilesAction, KosmoReplaceInFilesAction, KosmoFocusToolbarAction,
  ]:
    discard manager.replaceMethod(
      nimkit.actionSelector(identifier), nimkit.DynamicMethod(performKosmoMenuAction)
    )
  for index in 1 .. KosmoMaxFocusPanelShortcut:
    discard manager.replaceMethod(
      nimkit.actionSelector(index.focusPanelAction()),
      nimkit.DynamicMethod(performKosmoMenuAction),
    )

proc unregister(manager: KosmoWindowManager, frontend: KosmoApplication) =
  if manager.isNil:
    return
  let index = manager.frontends.find(frontend)
  if index >= 0:
    manager.frontends.delete(index)
    if manager.frontends.len == 0:
      manager.closeAbout()
      if not manager.sessionApplication.isNil:
        # Keep menu commands available only as long as the application lives.
        manager.application.retainActionTarget(manager)
        manager.releaseActiveSession()

protocol KosmoQuickOpenCommands of nimkit.ResponderCommandDispatchProtocol:
  method dispatchCommand(
      lifecycle: KosmoWindowLifecycle, args: nimkit.TryToPerformArgs
  ): bool =
    # A sidebar can open Quick Open without an editor in its responder chain.
    let frontend = lifecycle.frontend{}
    if frontend.isNil or frontend.xClosed:
      return false
    let item = frontend.application.mainMenu().findNestedMenuItem($args.selector.name)
    not item.isNil and item.perform(frontend.window.keyDispatchTarget())

protocol KosmoWindowLifecycleDelegate of nimkit.WindowDelegateProtocol:
  method windowShouldClose(
      lifecycle: KosmoWindowLifecycle, window: nimkit.Window
  ): bool =
    # The window-manager close button and window.close() both arrive here;
    # the review sheet closes the window when the user decides.
    if lifecycle.frontend.isNil:
      return true
    let frontend = lifecycle.frontend{}
    if frontend.isNil or frontend.xClosed or frontend.dockController.isNil:
      return true
    frontend.dockController.reviewWindowClose(window)

  method windowDidClose(lifecycle: KosmoWindowLifecycle, window: nimkit.Window) =
    discard window
    if not lifecycle.frontend.isNil:
      lifecycle.frontend{}.close()

func persistedFontName(appearance: nimkit.Appearance, role: nimkit.FontRole): string =
  appearance.fontName(role)

proc saveMerendaSettings(
    manager: KosmoWindowManager, settings: nimkit.MerendaSettings
): bool =
  if manager.isNil or manager.configPath.len == 0:
    return
  var config = manager.config
  config.merendaTheme = settings.theme
  config.merendaFont = settings.appearance.persistedFontName(nimkit.frUI)
  config.merendaMonoFont = settings.appearance.persistedFontName(nimkit.frMonospace)
  if config.merendaFont == KosmoInterfaceFontName:
    config.merendaFont = ""
  if config.merendaMonoFont == KosmoMonospaceFontName:
    config.merendaMonoFont = ""
  config.merendaFontSize = settings.appearance.resolveLength(
    nimkit.controlStyle(nimkit.srTextView),
    nimkit.StyleFontSize,
    nimkit.defaultFontSize(),
  )
  config.merendaInvertScrolling = settings.invertScrolling
  config.merendaUiScale = settings.uiScale
  config.merendaGlyphPositioning = $settings.textRendering.positioning
  config.merendaLcdFiltering = settings.textRendering.lcdFiltering
  config.merendaTextHinting = ($settings.textRendering.hinting).toLowerAscii()
  config.merendaAutoSaveDefaults = settings.autoSaveDefaults
  if not config.saveKosmoConfig(manager.configPath):
    return
  manager.config = config
  if not manager.application.isNil:
    manager.application.merendaSettingsThemeIdentifier = settings.theme
    manager.application.merendaSettingsAutoSaveDefaults = settings.autoSaveDefaults
  true

proc currentAdaptivePalette(): nimkit.ContentThemePalette =
  var manager = adaptiveSession{}
  if manager.isNil:
    manager = lastKnownSession(nil)
    adaptiveSession.target = manager
  if manager.isNil:
    return nimkit.initContentPalette()
  moeThemePalette(manager.config.moeTheme)

proc installKosmoSettingsSaveHandler(
    app: nimkit.Application, manager: KosmoWindowManager
) =
  if app.isNil:
    return
  if manager.isNil or manager.configPath.len == 0:
    app.merendaSettingsSaveHandler = nil
  else:
    var managerRef: backrefs.BackRef[KosmoWindowManager]
    managerRef.target = manager
    app.merendaSettingsSaveHandler = proc(settings: nimkit.MerendaSettings): bool =
      let target = managerRef{}
      if not target.isNil:
        return target.saveMerendaSettings(settings)

proc retargetManagerMenu(
    menu: nimkit.Menu, oldManager, replacement: KosmoWindowManager
) =
  if menu.isNil:
    return
  for item in menu.items():
    if item.target() == nimkit.DynamicAgent(oldManager):
      item.target = nimkit.Responder(replacement)
    if not item.submenu().isNil:
      retargetManagerMenu(item.submenu(), oldManager, replacement)

proc sessionAppearanceChanged(notification: nimkit.Notification) =
  for manager in sessionsFor(notification.sender):
    manager.syncTextThemeAppearance()
    if not manager.interfaceStyle.isEmpty:
      manager.refreshInterfaceAppearance()

proc newKosmoWindowManager*(
    app = nimkit.sharedApplication(),
    keyBindingsPath = "",
    configPath = "",
    assetCacheDirectory = "",
): KosmoWindowManager =
  ## Create the owner for all project and file windows in a Kosmo session.
  let config = loadKosmoConfig(configPath)
  result = KosmoWindowManager(
    ownedApplication: app,
    keyBindingsPath: keyBindingsPath,
    configPath: configPath,
    config: config,
    interfaceStyle: config.kosmoInterfaceStyle(),
  )
  nimkit.initResponder(result)
  result.installKosmoMenuActions()
  discard result.registerKnownSession()
  if not app.isNil:
    adaptiveSession.target = result
    nimkit.registerAdaptivePaletteProvider(currentAdaptivePalette)
    app.installKosmoSettingsSaveHandler(result)
  app.configureKosmoApplicationAssets(config, assetCacheDirectory)
  result.textThemeAppearance = result.effectiveTheme()

func hasFileBrowser*(frontend: KosmoApplication): bool =
  ## Return whether this window displays a project file browser.
  not frontend.isNil and frontend.xHasFileBrowser

func cliWindowId*(frontend: KosmoApplication): string =
  ## Return the private routing identifier inherited by terminals from this window.
  if not frontend.isNil:
    result = frontend.xCliWindowId

func projectWindowTitle(rootPaths: openArray[string]): string =
  const maxVisibleRoots = 3
  result = "Kosmo"
  let visible = min(rootPaths.len, maxVisibleRoots)
  for index in 0 ..< visible:
    result.add " • " & listings.fileBrowserDisplayName(rootPaths[index])
  if visible < rootPaths.len:
    result.add " • … " & $(rootPaths.len - visible) & " more"

proc updateProjectWindowTitle(frontend: KosmoApplication) =
  if not frontend.isNil and not frontend.window.isNil and not frontend.fileTree.isNil:
    frontend.window.title = projectWindowTitle(frontend.fileTree.rootPaths)

func stickyFolder(frontend: KosmoApplication): string =
  ## Sticky notes belong to the primary project folder, or the editor's directory.
  if frontend.fileTree.rootPath.len > 0:
    frontend.fileTree.rootPath
  else:
    frontend.editorView.editor.workingDirectory()

proc syncStickyFolder(frontend: KosmoApplication) =
  if not frontend.isNil and not frontend.documentView.isNil:
    frontend.documentView.stickyBoard.showStickyFolder(frontend.stickyFolder())

proc stickyBoard*(frontend: KosmoApplication): KosmoStickyBoard =
  ## Return the floating sticky notes for this window.
  if not frontend.isNil and not frontend.documentView.isNil:
    result = frontend.documentView.stickyBoard

proc newStickyNote*(frontend: KosmoApplication): KosmoStickyView {.discardable.} =
  ## Add a sticky note to this window's project folder and focus it.
  if frontend.isNil or frontend.xClosed:
    return
  frontend.syncStickyFolder()
  result = frontend.stickyBoard().addSticky()

proc managedWindows*(manager: KosmoWindowManager): seq[KosmoApplication] =
  ## Return the live Kosmo windows owned by this session.
  if manager.isNil:
    return
  for frontend in manager.frontends:
    if not frontend.xClosed:
      result.add frontend

proc configureKosmoApplicationMenu(frontend: KosmoApplication) =
  let mainMenu = frontend.application.mainMenu()
  if mainMenu.isNil or mainMenu.len == 0:
    return
  let applicationMenu = mainMenu[0].submenu()
  if not applicationMenu.isNil and applicationMenu.len > 2:
    let settingsItem = applicationMenu[2]
    let manager =
      if frontend.xWindowManager.isNil:
        nil
      else:
        frontend.xWindowManager{}
    settingsItem.identifier = KosmoShowSettingsAction
    settingsItem.action = nimkit.actionSelector(KosmoShowSettingsAction)
    settingsItem.target = manager
    let aboutAction = nimkit.actionSelector(sig"orderFrontStandardAboutPanel")
    for item in applicationMenu.items():
      if item.action().name == aboutAction.name:
        item.target = manager
        break

proc configureKosmoStandardActionMenus(frontend: KosmoApplication) =
  let mainMenu = frontend.application.mainMenu()
  if mainMenu.isNil or mainMenu.len < 3:
    return
  let editMenu = mainMenu[2].submenu()
  if not editMenu.isNil:
    for item in editMenu.items():
      let action = item.action()
      var identifier = ""
      if action.name == nimkit.undo().name:
        identifier = KosmoUndoAction
      elif action.name == nimkit.redo().name:
        identifier = KosmoRedoAction
      elif action.name == nimkit.cut().name:
        identifier = KosmoCutAction
      elif action.name == nimkit.copy().name:
        identifier = KosmoCopyAction
      elif action.name == nimkit.paste().name:
        identifier = KosmoPasteAction
      elif action.name == nimkit.selectAll().name:
        identifier = KosmoSelectAllAction
      if identifier.len > 0:
        item.identifier = identifier

  let applicationMenu = mainMenu[0].submenu()
  if applicationMenu.isNil:
    return
  for item in applicationMenu.items():
    if item.action().name == nimkit.terminate().name or
        item.identifier() == KosmoQuitAction:
      item.identifier = KosmoQuitAction
      item.action = nimkit.actionSelector(KosmoQuitAction)
      item.target = frontend.xWindowManager{}
      break

proc configureKosmoWorkspaceMenu(frontend: KosmoApplication) =
  let windowMenu = frontend.application.windowsMenu()
  if windowMenu.isNil:
    return
  let manager = frontend.xWindowManager{}
  if not windowMenu.findNestedMenuItem(KosmoNextTabAction).isNil:
    proc retarget(menu: nimkit.Menu) =
      for item in menu.items():
        let identifier = item.identifier()
        if identifier in [
          KosmoPreviousTabAction, KosmoNextTabAction, KosmoSplitHorizontalAction,
          KosmoSplitVerticalAction, KosmoShowFileExplorerAction,
          KosmoRevealActiveFileAction, KosmoFindInFilesAction,
          KosmoReplaceInFilesAction, KosmoFocusToolbarAction,
        ] or identifier.startsWith(KosmoFocusPanelActionPrefix):
          item.target = manager
        if not item.submenu().isNil:
          retarget(item.submenu())

    retarget(windowMenu)
    return

  proc addAction(title, identifier: string) =
    let item = nimkit.newMenuItem(title, nimkit.actionSelector(identifier))
    item.identifier = identifier
    item.target = manager
    discard windowMenu.add(item)

  windowMenu.addSeparator()
  addAction("Previous Tab", KosmoPreviousTabAction)
  addAction("Next Tab", KosmoNextTabAction)
  windowMenu.addSeparator()
  addAction("Split Below", KosmoSplitHorizontalAction)
  addAction("Split Right", KosmoSplitVerticalAction)
  windowMenu.addSeparator()
  addAction("Show Files", KosmoShowFileExplorerAction)
  addAction("Reveal Active File", KosmoRevealActiveFileAction)
  addAction("Find in Files", KosmoFindInFilesAction)
  addAction("Replace in Files", KosmoReplaceInFilesAction)

  let
    focusMenu = nimkit.newMenu("Focus Panel")
    focusMenuItem = nimkit.newMenuItem("Focus Panel")
  focusMenuItem.submenu = focusMenu
  for panelNumber in 1 .. KosmoMaxFocusPanelShortcut:
    let
      targetPanelNumber = panelNumber
      identifier = targetPanelNumber.focusPanelAction()
    let item = nimkit.newMenuItem(
      "Panel " & $targetPanelNumber, nimkit.actionSelector(identifier)
    )
    item.identifier = identifier
    item.target = manager
    discard focusMenu.add(item)
  discard windowMenu.add(focusMenuItem)
  addAction("Focus Tool Toolbar", KosmoFocusToolbarAction)

proc newKosmoApplication*(
    manager: KosmoWindowManager,
    filePath = "",
    hasFileBrowser = true,
    monitorsGitStatus = true,
): KosmoApplication =
  ## Create an unpresented Kosmo window owned by `manager`.
  ## Disable `monitorsGitStatus` for short-lived frontends that do not need repository
  ## decorations.
  let
    app = manager.application
    keyBindingsPath = manager.keyBindingsPath
  if manager.registerKnownSession() and not app.isNil:
    adaptiveSession.target = manager
    nimkit.registerAdaptivePaletteProvider(currentAdaptivePalette)
    app.installKosmoSettingsSaveHandler(manager)
  var shortcutConfiguration = initKosmoShortcutConfiguration()
  var keyBindingErrors: seq[string]
  if keyBindingsPath.len > 0:
    let loaded = loadKosmoShortcutConfiguration(keyBindingsPath, shortcutConfiguration)
    shortcutConfiguration = loaded.configuration
    keyBindingErrors = loaded.errors
  let existingMainMenu = app.mainMenu()
  if existingMainMenu.isNil or existingMainMenu.len < 5 or
      existingMainMenu[1].title != "File" or existingMainMenu[2].title != "Edit" or
      existingMainMenu[3].title != "Window" or existingMainMenu[4].title != "Help":
    app.installStandardMainMenu()
  let
    initialRootPath =
      if not hasFileBrowser:
        ""
      elif dirExists(filePath):
        absolutePath(filePath)
      elif getCurrentDir().isFilesystemRoot():
        ""
      else:
        getCurrentDir()
    editorWorkingDirectory =
      if initialRootPath.len > 0:
        initialRootPath
      elif fileExists(filePath):
        absolutePath(filePath).parentDir()
      else:
        getCurrentDir()
    editorView = newKosmoEditorView(
      newKosmoEditor(
        workingDirectory = editorWorkingDirectory,
        nimLspCommand =
          if manager.config.nimdexAutoStart: manager.config.nimLspCommand else: "",
      )
    )
    editorPane = newKosmoEditorPane(editorView)
    fileTree = newFileTree(
      initialRootPath, indentationPerLevel = manager.config.fileTreeIndentation
    )
    fileBrowserPanel = newFileBrowserPanel(fileTree)
    searchPanel = newKosmoFileSearchPanel(fileTree.rootPath)
    quickOpenPanel = newQuickOpenPanel(fileTree.rootPath, fileTree.workspaceFiles)
    sidebarTabs = nimkit.newCompactTabView(
      [
        nimkit.initCompactTabItem(
          KosmoFilesTabIdentifier,
          "Files",
          nimkit.newSvgMtsdfResource(KosmoFilesIconSvg, "kosmo-files"),
          fileBrowserPanel,
        ),
        nimkit.initCompactTabItem(
          KosmoFindTabIdentifier,
          "Find",
          nimkit.newSvgMtsdfResource(KosmoFindIconSvg, "kosmo-find"),
          searchPanel,
        ),
      ]
    )
    sidebarPane = newKosmoSidebarPane(sidebarTabs, fileBrowserPanel, searchPanel)
    splitView = nimkit.newSplitView(nimkit.laHorizontal)
    dockView = nimkit.newDockView()
    mainMenu = app.mainMenu()
    fileMenu = nimkit.newMenu("File")
    fileItem = mainMenu[1]
    newItem = nimkit.newMenuItem("New…", nimkit.actionSelector(KosmoNewFileAction))
    openItem = nimkit.newMenuItem("Open…", nimkit.actionSelector(KosmoOpenFileAction))
    openProjectItem = nimkit.newMenuItem(
      "Open Project…", nimkit.actionSelector(KosmoOpenProjectAction)
    )
    quickOpenItem =
      nimkit.newMenuItem("Open Quickly…", nimkit.actionSelector(KosmoQuickOpenAction))
    terminalItem =
      nimkit.newMenuItem("New Terminal", nimkit.actionSelector(KosmoNewTerminalAction))
    showTerminalItem = nimkit.newMenuItem(
      "Show Terminal", nimkit.actionSelector(KosmoShowTerminalAction)
    )
    gitDiffItem =
      nimkit.newMenuItem("Show Git Diff", nimkit.actionSelector(KosmoShowGitDiffAction))
    gitHubItem = nimkit.newMenuItem(
      "Show GitHub Issues and PRs", nimkit.actionSelector(KosmoShowGitHubAction)
    )
    agentItem = nimkit.newMenuItem(
      "Show Agent Sessions", nimkit.actionSelector(KosmoShowAgentAction)
    )
    stickyItem =
      nimkit.newMenuItem("New Sticky Note", nimkit.actionSelector(KosmoNewStickyAction))
    saveItem = nimkit.newMenuItem("Save", nimkit.actionSelector(KosmoSaveAction))
    closeTabItem =
      nimkit.newMenuItem("Close Tab", nimkit.actionSelector(KosmoCloseTabAction))
    closeWindowItem =
      nimkit.newMenuItem("Close Window", nimkit.actionSelector(KosmoCloseWindowAction))
  sidebarTabs.tabBarHeight = 0.0'f32
  newItem.identifier = KosmoNewFileAction
  openItem.identifier = KosmoOpenFileAction
  openProjectItem.identifier = KosmoOpenProjectAction
  quickOpenItem.identifier = KosmoQuickOpenAction
  terminalItem.identifier = KosmoNewTerminalAction
  showTerminalItem.identifier = KosmoShowTerminalAction
  gitDiffItem.identifier = KosmoShowGitDiffAction
  gitDiffItem.validates = false
  gitHubItem.identifier = KosmoShowGitHubAction
  gitHubItem.validates = false
  agentItem.identifier = KosmoShowAgentAction
  agentItem.validates = false
  stickyItem.identifier = KosmoNewStickyAction
  stickyItem.validates = false
  saveItem.identifier = KosmoSaveAction
  closeTabItem.identifier = KosmoCloseTabAction
  closeWindowItem.identifier = KosmoCloseWindowAction
  fileItem.submenu = fileMenu
  discard fileMenu.add(newItem)
  discard fileMenu.add(openItem)
  discard fileMenu.add(openProjectItem)
  fileMenu.addSeparator()
  discard fileMenu.add(quickOpenItem)
  discard fileMenu.add(terminalItem)
  discard fileMenu.add(showTerminalItem)
  discard fileMenu.add(gitDiffItem)
  discard fileMenu.add(gitHubItem)
  discard fileMenu.add(agentItem)
  discard fileMenu.add(stickyItem)
  fileMenu.addSeparator()
  discard fileMenu.add(saveItem)
  fileMenu.addSeparator()
  discard fileMenu.add(closeTabItem)
  discard fileMenu.add(closeWindowItem)

  if hasFileBrowser:
    splitView.addPane(
      sidebarPane,
      minSize = SidebarMinWidth,
      maxSize = SidebarMaxWidth,
      collapsible = true,
    )
  splitView.addPane(dockView, minSize = 320.0'f32)

  let
    statusLabel = nimkit.newStatusLabel("Ready")
    documentView =
      newKosmoContentView(splitView, statusLabel, quickOpenPanel, hasFileBrowser)
    contentView = nimkit.newMenuRootView(mainMenu, documentView)
  editorView.statusLabel = statusLabel
  editorView.syncChrome()
  documentView.stickyBoard =
    newKosmoStickyBoard(documentView, defaultKosmoStickiesDirectory(manager.configPath))
  result = KosmoApplication(
    application: app,
    window: nimkit.newWindow(
      projectWindowTitle(fileTree.rootPaths), nimkit.rect(120, 100, 1024, 720)
    ),
    editorView: editorView,
    editorPane: editorPane,
    documentTabs: editorView.documentTabs,
    statusLabel: statusLabel,
    fileTree: fileTree,
    fileBrowserPanel: fileBrowserPanel,
    sidebarPane: sidebarPane,
    sidebarTabs: sidebarTabs,
    searchPanel: searchPanel,
    quickOpenPanel: quickOpenPanel,
    splitView: splitView,
    dockView: dockView,
    contentView: contentView,
    documentView: documentView,
    xPreferEditorPanes: manager.config.preferEditorPanes,
    xTerminalOptionAsMeta: manager.config.terminalOptionAsMeta,
    xTerminalLinksEnabled: true,
    xJustifyMarkdown: manager.config.justifyMarkdown,
    xTerminalInputPolicy: parseTerminalInputPolicy(manager.config.terminalInput),
    xHasFileBrowser: hasFileBrowser,
    xCliWindowId: randomIdentifier(),
  )
  result.xWindowManager.target = manager
  result.window.setInheritedAppearance(app.effectiveAppearance())
  result.window.applyInterfaceAppearance(manager.interfaceAppearance())
  let
    controller = KosmoDockController(
      editor: editorView.editor,
      markdownPreviewByteBudget: DefaultMarkdownPreviewByteBudget,
      shortcutBindings: shortcutConfiguration.bindings,
      shortcutProfile: shortcutConfiguration.profile,
      editorInputPolicy: shortcutConfiguration.editorInput,
    )
    mainHost = KosmoDockHost(
      workspace: dockView,
      window: result.window,
      contentView: contentView,
      statusLabel: statusLabel,
      primary: true,
    )
  result.dockController = controller
  var frontendRef: backrefs.BackRef[KosmoApplication]
  frontendRef.set(result, result.backRefs)
  result.xWindowLifecycle =
    KosmoWindowLifecycle(frontend: frontendRef, monitorsGitStatus: monitorsGitStatus)
  nimkit.initResponder(result.xWindowLifecycle)
  discard result.xWindowLifecycle.withProtocol(KosmoWindowLifecycleDelegate)
  discard result.xWindowLifecycle.withProtocol(KosmoQuickOpenCommands)
  discard result.xWindowLifecycle.withProtocol(KosmoQuickOpenFiles)
  documentView.frontend = frontendRef
  result.window.delegate = result.xWindowLifecycle
  quickOpenPanel.commandTarget = result.xWindowLifecycle
  if manager.frontends.len == 0 and not manager.sessionApplication.isNil:
    manager.activateConvenienceSession()
  manager.frontends.add result
  controller.frontend = result.unsafeWeakRef()
  sidebarPane.dockController = controller.unsafeWeakRef()
  sidebarPane.observeWindow(result.window)
  documentView.statusBar.observeWindow(result.window)
  documentView.statusBar.configureKeyModeChoice(controller)
  documentView.statusBar.configureNimdexButton(controller)
  if hasFileBrowser:
    for index, button in [
      documentView.statusBar.fileButton, documentView.statusBar.findButton
    ]:
      button.action = (
        if index == 0: nimkit.actionSelector(sig"kosmo.toggleFilesSidebar")
        else: nimkit.actionSelector(sig"kosmo.toggleFindSidebar")
      )
      button.target = nimkit.newActionTarget(button.action, documentView, int(index)) do(
        content: KosmoContentView, tab: int, sender: nimkit.DynamicAgent
      ):
        let frontend = content.frontend{}
        if not frontend.isNil and not frontend.xClosed:
          frontend.toggleSidebarTab(tab)
  result.syncSidebarButtons()
  quickOpenPanel.observeWindow(result.window)
  result.syncStickyFolder()
  controller.hosts.add mainHost
  controller.installShortcutBindings(result.window)
  discard controller.newEditorGroup(
    dockView,
    result.window,
    editorView.editor.initialBufferIds(),
    editorView,
    editorPane,
    addToWorkspace = true,
  )

  result.configureKosmoApplicationMenu()
  result.configureKosmoStandardActionMenus()
  result.configureKosmoWorkspaceMenu()
  result.synchronizeKosmoMenuBindings()
  for item in [
    newItem, openItem, openProjectItem, quickOpenItem, terminalItem, showTerminalItem,
    gitDiffItem, gitHubItem, agentItem, stickyItem, saveItem, closeTabItem,
    closeWindowItem,
  ]:
    item.target = manager
  fileTree.onOpenFile = proc(path: string, disposition: FileTreeOpenDisposition) =
    if frontendRef.isNil:
      return
    let activeView = frontendRef{}.dockController.editorDestinationView()
    if activeView.isNil:
      return
    case disposition
    of fodTemporary:
      discard activeView.previewFile(path)
    of fodPermanent:
      discard activeView.openFile(path)
  fileTree.onItemAction = proc(path: string, action: FileTreeItemAction) =
    if not frontendRef.isNil:
      frontendRef{}.performFileTreeAction(path, action)
  var branchManager: backrefs.BackRef[KosmoWindowManager]
  branchManager.target = manager
  fileBrowserPanel.onSelectBranch = proc(root, branch: string) =
    if not frontendRef.isNil and not branchManager.isNil and
        frontendRef{}.canChangeGitWorkTree(branchManager{}, "Cannot switch branch"):
      discard frontendRef{}.fileTree.switchBranch(root, branch)
  fileBrowserPanel.onCheckOutRemoteBranch = proc(root, remoteBranch: string) =
    if not frontendRef.isNil and not branchManager.isNil and
        frontendRef{}.canChangeGitWorkTree(
          branchManager{}, "Cannot check out remote branch"
        ):
      discard frontendRef{}.fileTree.checkOutRemoteBranch(root, remoteBranch)
  fileTree.onBranchSwitched = proc(root, branch: string, code: int, output: string) =
    if frontendRef.isNil or branchManager.isNil:
      return
    branchManager{}.reloadGitWorkTrees()
    if code != 0:
      frontendRef{}.showGitActionError("Could not switch branch", output.strip())
  fileBrowserPanel.onCompareBranch = proc(root, branch: string) =
    if not frontendRef.isNil:
      frontendRef{}.showBranchComparison(root, branch)
  fileBrowserPanel.onRemoveBranches = proc(
      root, base: string, branches: seq[gitstatus.GitBranchInfo], cleanup, bulk: bool
  ) =
    if not frontendRef.isNil and branches.len > 0:
      let selected =
        frontendRef{}.confirmBranchRemoval(root, base, branches, cleanup, bulk)
      if frontendRef{}.fileTree.removeBranches(root, selected, cleanup):
        frontendRef{}.statusLabel.text = "Removing local branches…"
  fileBrowserPanel.onUpdateRepository = proc(
      root, branch: string, action: gitstatus.GitRepositoryAction
  ) =
    if frontendRef.isNil or branchManager.isNil:
      return
    if action == gitstatus.GitRepositoryAction.PullCurrentBranch and
        not frontendRef{}.canChangeGitWorkTree(
          branchManager{}, "Cannot pull current branch"
        ):
      return
    if frontendRef{}.fileTree.performGitAction(root, branch, action):
      frontendRef{}.statusLabel.text = "Updating Git repository…"
  var opensCreatedWorktree = false
  fileBrowserPanel.onCreateWorktree = proc(
      root: string, request: gitstatus.GitWorktreeRequest
  ) =
    if frontendRef.isNil:
      return
    let choice = frontendRef{}.promptWorktreeCreation(request)
    if choice.confirmed and frontendRef{}.fileTree.createWorktree(root, choice.request):
      opensCreatedWorktree = choice.open
      frontendRef{}.statusLabel.text = "Creating worktree…"
  fileBrowserPanel.onOpenTerminal = proc(directory: string) =
    if frontendRef.isNil or frontendRef{}.dockController.isNil:
      return
    let controller = frontendRef{}.dockController
    discard controller.openTerminal(
      controller.activePaneGroup(),
      nimkit.initTerminalSpawnOptions(workingDirectory = directory),
    )
  fileBrowserPanel.onRemoveWorktree = proc(
      root: string, worktree: gitstatus.GitWorktreeInfo
  ) =
    if frontendRef.isNil or branchManager.isNil or
        not frontendRef{}.canRemoveWorktree(branchManager{}, worktree):
      return
    let choice = frontendRef{}.confirmWorktreeRemoval(worktree)
    if choice.confirmed and
        frontendRef{}.fileTree.removeWorktree(root, worktree, choice.force):
      frontendRef{}.statusLabel.text = "Removing worktree…"
  fileTree.onRepositoryUpdated = proc(
      root, branch: string,
      action: gitstatus.GitRepositoryAction,
      code: int,
      output: string,
  ) =
    if frontendRef.isNil or branchManager.isNil:
      return
    if action == gitstatus.GitRepositoryAction.PullCurrentBranch:
      branchManager{}.reloadGitWorkTrees()
    frontendRef{}.statusLabel.text =
      if code == 0:
        case action
        of gitstatus.GitRepositoryAction.PullCurrentBranch:
          "Updated " & branch
        of gitstatus.GitRepositoryAction.CleanupBranches:
          "Cleaned up merged local branches"
        of gitstatus.GitRepositoryAction.DeleteBranch:
          "Deleted " & branch
        of gitstatus.GitRepositoryAction.CreateWorktree:
          "Created worktree at " & output
        of gitstatus.GitRepositoryAction.RemoveWorktree:
          "Removed worktree"
        else:
          "Updated " & branch & " from origin"
      else:
        case action
        of gitstatus.GitRepositoryAction.CleanupBranches,
            gitstatus.GitRepositoryAction.DeleteBranch:
          "Could not remove some branches"
        of gitstatus.GitRepositoryAction.CreateWorktree:
          "Could not create worktree"
        of gitstatus.GitRepositoryAction.RemoveWorktree:
          "Could not remove worktree"
        else:
          "Git update failed"
    if code != 0:
      frontendRef{}.showGitActionError(frontendRef{}.statusLabel.text, output.strip())
    if action == gitstatus.GitRepositoryAction.CreateWorktree:
      if code == 0 and opensCreatedWorktree:
        discard branchManager{}.openProject(output)
      opensCreatedWorktree = false
  searchPanel.onOpenResult = proc(
      match: filesearch.FileSearchMatch, disposition: FileTreeOpenDisposition
  ) =
    if frontendRef.isNil:
      return
    let activeView = frontendRef{}.dockController.editorDestinationView()
    if not activeView.isNil:
      discard activeView.openSearchResult(match, disposition)
  searchPanel.canReplaceFile = proc(path: string): bool =
    if frontendRef.isNil:
      return false
    not frontendRef{}.dockController.editor.hasUnsavedFileChanges(path)
  searchPanel.onFileReplaced = proc(path: string) =
    if not frontendRef.isNil:
      frontendRef{}.dockController.editor.reloadUnmodifiedFile(path)
      for group in frontendRef{}.dockController.groups:
        group.editorView.refresh()
  editorView.editor.configureClipboard(
    read = proc(selection: KosmoClipboardSelection): string =
      nimkit.generalPasteboard().plainText(),
    write = proc(selection: KosmoClipboardSelection, text: string): bool =
      nimkit.generalPasteboard().replaceWithPlainText(text),
  )
  when not defined(merendaTests):
    editorView.editor.configureRecovery(getCacheDir() / "kosmo" / "recovery")
    let hooksPath = getHomeDir() / ".config" / "moe" / "moerc.toml"
    if fileExists(hooksPath):
      let loaded = editorView.editor.loadHooks(hooksPath)
      if not loaded.loaded:
        statusLabel.text = loaded.message
  if fileExists(filePath):
    discard result.dockController.activeEditorView().openFile(filePath)
  elif dirExists(filePath):
    statusLabel.text = absolutePath(filePath)
  if keyBindingErrors.len > 0:
    statusLabel.text = keyBindingErrors.join("; ")
  result.xTerminalPalette = nimkit.initTerminalPalette()
  result.xTerminalTheme = KosmoMoeDefaultThemeIdentifier
  if manager.config.textThemes.followAppearance and manager.frontends.len == 1:
    manager.applyTextThemeDefaults()
  else:
    for (item, identifier) in [
      (KosmoThemeTarget.Moe, manager.config.moeTheme),
      (KosmoThemeTarget.Terminal, manager.config.terminalTheme),
      (KosmoThemeTarget.Markdown, manager.config.markdownTheme),
      (KosmoThemeTarget.GitDiff, manager.config.gitDiffTheme),
      (KosmoThemeTarget.GitHub, manager.config.gitHubTheme),
    ]:
      if identifier.len > 0:
        discard result.setTheme(identifier, item)
  when not defined(merendaTests):
    if editorView.editor.recoveryEntries().len > 0:
      discard editorView.openRecoveryDocument()
  # Background editor work must advance even when Git decorations are disabled.
  fileTree.workspaceFiles.connect(
    workspacePulse, result.xWindowLifecycle, pollWorkspaceGit
  )
  fileTree.workspaceFiles.startMonitoring()
  editorView.editor.gitStatusEnabled = monitorsGitStatus
  controller.syncKeyModeChoices()
  if monitorsGitStatus:
    discard fileTree.startGitStatusMonitoring()
    result.dockController.editor.useEventDrivenGit()
    fileTree.workspaceFiles.connect(
      workspaceRepositoryDidChange, result.xWindowLifecycle, workspaceGitChanged
    )

proc newKosmoApplication*(
    app = nimkit.sharedApplication(),
    filePath = "",
    keyBindingsPath = "",
    hasFileBrowser = true,
    monitorsGitStatus = true,
    configPath = "",
): KosmoApplication =
  let manager = newKosmoWindowManager(
    app, keyBindingsPath = keyBindingsPath, configPath = configPath
  )
  manager.sessionApplication.target = app
  manager.ownedApplication = nil
  result = newKosmoApplication(manager, filePath, hasFileBrowser, monitorsGitStatus)

proc openProject*(
    manager: KosmoWindowManager, path: string
): KosmoApplication {.discardable.} =
  ## Create and show a project window rooted at `path`.
  if manager.isNil or path.len == 0 or not dirExists(path):
    return
  result = newKosmoApplication(manager, absolutePath(path), hasFileBrowser = true)
  result.show()

proc openProject*(
    frontend: KosmoApplication, path: string
): KosmoApplication {.discardable.} =
  ## Create a project window in the same application session as `frontend`.
  if frontend.isNil or frontend.xWindowManager.isNil:
    return
  result = frontend.xWindowManager{}.openProject(path)

proc openFileWindow(
    manager: KosmoWindowManager, path: string
): KosmoApplication {.discardable.} =
  if manager.isNil or not fileExists(path):
    return
  result = newKosmoApplication(manager, absolutePath(path), hasFileBrowser = false)
  result.show()

proc openPath*(manager: KosmoWindowManager, path: string): bool {.discardable.} =
  ## Apply Open… semantics to the active window, creating one when necessary.
  if manager.isNil:
    return
  let frontend = manager.activeFrontend()
  if not frontend.isNil:
    return frontend.openPath(path)
  if dirExists(path):
    result = not manager.openProject(path).isNil
  elif fileExists(path):
    result = not manager.openFileWindow(path).isNil

proc centerWindowOnWindow(panel, window: nimkit.Window) =
  ## Center the panel on the window so dialogs appear where the user works.
  ## Desktop coordinates can be negative on monitors left of or above the
  ## primary display, so the centered origin is deliberately not clamped:
  ## clamping it to zero would drag the dialog away from its parent window on
  ## multi-monitor systems.
  let
    frame = window.frame()
    size = panel.frame().size
    x = frame.origin.x + (frame.size.width - size.width) / 2
    y = frame.origin.y + (frame.size.height - size.height) / 2
  panel.frame = nimkit.rect(nimkit.initPoint(x, y), size)

proc chooseFile(frontend: KosmoApplication) =
  if frontend.isNil:
    return
  let panel = nimkit.newOpenPanel()
  defer:
    panel.window.close()
  panel.message = "Open a file or add a folder to this window."
  panel.canChooseDirectories = true
  panel.directoryUrl = frontend.fileTree.rootPath
  centerWindowOnWindow(panel.window, frontend.window)
  frontend.window.attachDialog(panel.window)
  if frontend.application.runModal(panel) == nimkit.PanelResponseOk:
    discard frontend.openPath(nimkit.filePathFromUrl(panel.selectedUrl()))

proc chooseFile(manager: KosmoWindowManager) =
  if manager.isNil:
    return
  let frontend = manager.activeFrontend()
  if not frontend.isNil:
    frontend.chooseFile()
    return
  let panel = nimkit.newOpenPanel()
  defer:
    panel.window.close()
  panel.message = "Open a file or folder in Kosmo."
  panel.canChooseDirectories = true
  panel.directoryUrl = getCurrentDir()
  manager.application.mainWindow().attachDialog(panel.window)
  if manager.application.runModal(panel) != nimkit.PanelResponseOk:
    return
  discard manager.openPath(nimkit.filePathFromUrl(panel.selectedUrl()))

proc chooseProject(manager: KosmoWindowManager) =
  if manager.isNil:
    return
  let
    frontend = manager.activeFrontend()
    panel = nimkit.newOpenPanel()
  defer:
    panel.window.close()
  panel.window.title = "Open Project"
  panel.message = "Choose a folder to open in a new Kosmo window."
  panel.prompt = "Open Project"
  panel.canChooseFiles = false
  panel.canChooseDirectories = true
  panel.directoryUrl =
    if frontend.isNil or frontend.fileTree.rootPath.len == 0:
      getCurrentDir()
    else:
      frontend.fileTree.rootPath
  if not frontend.isNil:
    frontend.window.attachDialog(panel.window)
  else:
    manager.application.mainWindow().attachDialog(panel.window)
  if manager.application.runModal(panel) == nimkit.PanelResponseOk:
    discard manager.openProject(nimkit.filePathFromUrl(panel.selectedUrl()))

proc loadKosmoKeyBindings*(
    frontend: KosmoApplication, path: string
): nimkit.KeyBindingJsonResult =
  ## Reset Kosmo shortcuts to their defaults, then apply overrides from `path`.
  if frontend.isNil or frontend.dockController.isNil:
    result.errors.add "The Kosmo frontend is closed"
    return
  let loaded = loadKosmoShortcutConfiguration(path)
  result.applied = loaded.applied
  result.errors = loaded.errors
  frontend.dockController.shortcutBindings = loaded.configuration.bindings
  frontend.dockController.shortcutProfile = loaded.configuration.profile
  frontend.dockController.editorInputPolicy = loaded.configuration.editorInput
  for host in frontend.dockController.hosts:
    frontend.dockController.installShortcutBindings(host.window)
  frontend.dockController.syncKeyModeChoices()
  frontend.synchronizeKosmoMenuBindings()
  frontend.updateShortcutSettingsWindow()

proc openPath*(frontend: KosmoApplication, path: string): bool {.discardable.} =
  ## Open a file here, or add a folder to this window's visible browser.
  if frontend.isNil or frontend.xClosed or frontend.dockController.isNil:
    return
  if dirExists(path):
    if not frontend.hasFileBrowser():
      if frontend.xWindowManager.isNil:
        return
      return not frontend.xWindowManager{}.openProject(path).isNil
    let root = normalizedPath(absolutePath(path))
    result = root in frontend.fileTree.rootPaths or frontend.fileTree.addRootPath(root)
  else:
    let location =
      nimkit.resolveTerminalFileLocation(path, getCurrentDir(), allowMissing = true)
    if location.isSome and dirExists(location.get().path.parentDir()):
      result = frontend.openFileLocation(location.get())
  if result and dirExists(path):
    frontend.updateProjectWindowTitle()
    frontend.syncStickyFolder()
    if not frontend.searchPanel.isNil:
      frontend.searchPanel.rootPaths = frontend.fileTree.rootPaths

proc frontendForCliRequest(
    manager: KosmoWindowManager, originWindow: string
): KosmoApplication =
  if originWindow.len > 0:
    for frontend in manager.frontends:
      if not frontend.xClosed and frontend.xCliWindowId == originWindow:
        return frontend
  manager.activeFrontend()

proc openCliRequest(
    manager: KosmoWindowManager, request: KosmoCliOpenRequest
): KosmoCliOpenResponse =
  if manager.isNil:
    result.errors.add "Kosmo has no active window manager"
    return
  if request.kind == kcrAttachTmux:
    var destination = manager.frontendForCliRequest(request.originWindow)
    if destination.isNil:
      destination = newKosmoApplication(manager, hasFileBrowser = false)
      destination.show()
    else:
      let group = destination.dockController.activePaneGroup()
      if not group.isNil:
        manager.application.activateWindow(group.window)
    try:
      destination.attachTmux(request.tmuxSession, request.sshHost)
    except CatchableError as error:
      destination.statusLabel.text = error.msg
      result.errors.add error.msg
    result.delivered = true
    return
  if request.kind in {kcrClaudeEvent, kcrCodexEvent}:
    let event =
      try:
        (
          if request.kind == kcrClaudeEvent: parseClaudeHookEvent(request.claudeEvent)
          else: parseAgentHookEvent(request.agentEvent, apCodex)
        )
      except ValueError as error:
        result.errors.add error.msg
        result.delivered = true
        return
    for frontend in manager.frontends:
      if not frontend.xClosed:
        frontend.deliverAgentHookEvent(event)
    result.delivered = true
    return
  if request.kind == kcrOpenStdin:
    var destination = manager.frontendForCliRequest(request.originWindow)
    if destination.isNil:
      destination = newKosmoApplication(manager, hasFileBrowser = false)
    let controller = destination.dockController
    let group = controller.editorDestination()
    let id = controller.editor.newStdinBuffer(
      request.stdinName, request.stdinText, request.workingDirectory
    )
    if id.isNone:
      result.errors.add "Kosmo could not create the stdin buffer"
    else:
      group.addBuffer(id.get)
      controller.activatePaneTab(group, id.get.tabIdentifier)
      destination.show()
    result.delivered = true
    return
  if request.kind == kcrShowDiffCommand:
    var destination = manager.frontendForCliRequest(request.originWindow)
    if destination.isNil:
      destination = newKosmoApplication(manager, hasFileBrowser = false)
      destination.show()
    if not destination.showCommandGitDiff(request.diffCommand, request.workingDirectory):
      result.errors.add "Kosmo could not open the Git diff command"
    result.delivered = true
    return
  if request.kind == kcrShowDiff:
    var destination = manager.frontendForCliRequest(request.originWindow)
    if destination.isNil:
      destination = newKosmoApplication(manager, hasFileBrowser = false)
      destination.show()
    let snapshot = parseGitDiff(request.diffText, request.workingDirectory)
    if not destination.showGitDiffSnapshot(snapshot, refreshesRepository = false):
      result.errors.add "Kosmo could not open the piped Git diff"
    elif snapshot.errorMessage.len > 0:
      result.errors.add snapshot.errorMessage
    result.delivered = true
    return
  if request.add:
    let destination = manager.frontendForCliRequest(request.originWindow)
    if not destination.isNil:
      for path in request.paths:
        if dirExists(path) and not destination.hasFileBrowser():
          result.errors.add "Kosmo cannot add a folder to an editor-only window: " & path
        elif fileExists(path) or dirExists(path) or dirExists(path.parentDir()):
          if not destination.openPath(path):
            result.errors.add "Kosmo could not add path: " & path
        else:
          result.errors.add "Kosmo cannot open path: " & path
      destination.show()
      result.delivered = true
      return
  var
    folders: seq[string]
    files: seq[string]
  for path in request.paths:
    if dirExists(path):
      folders.add path
    elif fileExists(path) or dirExists(path.parentDir()):
      files.add path
    else:
      result.errors.add "Kosmo cannot open path: " & path

  var destination: KosmoApplication
  if folders.len > 0:
    destination = manager.openProject(folders[0])
    if destination.isNil:
      result.errors.add "Kosmo could not open project folder: " & folders[0]
    else:
      for index in 1 ..< folders.len:
        if not destination.openPath(folders[index]):
          result.errors.add "Kosmo could not add project folder: " & folders[index]
  elif files.len > 0:
    destination = manager.frontendForCliRequest(request.originWindow)
    if destination.isNil:
      # A window opened for files keeps the file browser visible, rooted at the
      # first file's folder so the tree, search, and quick open cover the file.
      destination = newKosmoApplication(
        manager, absolutePath(files[0]).parentDir(), hasFileBrowser = true
      )

  if not destination.isNil:
    for path in files:
      if not destination.openPath(path):
        result.errors.add "Kosmo could not open file: " & path
    destination.show()
  result.delivered = true

when defined(merendaTests):
  proc openCliRequestForTesting*(
      manager: KosmoWindowManager, request: KosmoCliOpenRequest
  ): KosmoCliOpenResponse =
    manager.openCliRequest(request)

  proc saveActiveTabForTesting*(
      frontend: KosmoApplication, panel: nimkit.SavePanel
  ): bool {.discardable.} =
    if frontend.isNil or frontend.dockController.isNil:
      return
    frontend.dockController.saveCurrentPaneTab(
      frontend.dockController.activePaneGroup(), panel
    )

  proc reviewWindowCloseForTesting*(
      frontend: KosmoApplication, savePanel: nimkit.SavePanel = nil
  ): bool =
    ## Review the frontend's window for unsaved editors like the
    ## window-manager close request does, answering the Save As flow for
    ## untitled editors through `savePanel`.
    if frontend.isNil or frontend.dockController.isNil:
      return true
    frontend.dockController.reviewWindowClose(frontend.window, savePanel)

proc openDocument*(
    frontend: KosmoApplication, document: KosmoPaneDocument
): bool {.discardable.} =
  ## Open any view-backed document in the currently focused pane.
  if frontend.isNil or frontend.dockController.isNil:
    return
  let group = frontend.dockController.activePaneGroup()
  frontend.dockController.openPaneDocument(group, document)

proc openTerminal*(
    frontend: KosmoApplication, options = nimkit.initTerminalSpawnOptions()
): bool {.discardable.} =
  ## Open a terminal document in the currently focused pane.
  if frontend.isNil or frontend.dockController.isNil:
    return
  let group = frontend.dockController.activePaneGroup()
  frontend.dockController.openTerminal(group, options)

proc editorGroups*(frontend: KosmoApplication): seq[KosmoEditorGroup] =
  ## Return the editor groups currently hosted by Kosmo dock workspaces.
  if not frontend.isNil and not frontend.dockController.isNil:
    result = frontend.dockController.groups

proc detachedEditorWindows*(frontend: KosmoApplication): seq[nimkit.Window] =
  ## Return the live windows created by detaching document tabs.
  if frontend.isNil or frontend.dockController.isNil:
    return
  for host in frontend.dockController.hosts:
    if not host.primary and not host.window.isNil and not host.window.isClosed():
      result.add host.window

proc show*(frontend: KosmoApplication) =
  ## Present the Kosmo window and make the editor its first responder.
  if not frontend.isNil:
    discard frontend.application.showWindow(
      frontend.window, frontend.contentView, frontend.dockController.activeEditorView()
    )

proc close*(frontend: KosmoApplication) =
  ## Tear down the frontend and its windows. For an interactive close with
  ## unsaved-change review, call frontend.window.close() instead.
  if frontend.isNil or frontend.xClosed:
    return
  frontend.xClosed = true
  frontend.stickyBoard().saveStickies()
  for attachment in frontend.tmuxAttachments:
    attachment.disconnectTmux()
  frontend.tmuxAttachments.setLen(0)
  if not frontend.quickOpenPanel.isNil and frontend.quickOpenPanel.isOpen():
    frontend.quickOpenPanel.dismiss()
  if not frontend.xSettingsWindow.isNil:
    frontend.xSettingsWindow.close()
    if not frontend.xSettingsWindow.window.isClosed():
      frontend.xSettingsWindow.window.close()
  if not frontend.dockController.isNil:
    frontend.dockController.closeMarkdownPreviewCache()
    for group in frontend.dockController.groups:
      group.editorView.stopMatterHighlightRefresh()
      group.editorView.tabsDelegate.stopObservingWindow()
      for document in group.documents:
        discard document.close()
    let hosts = frontend.dockController.hosts
    for host in hosts:
      if not host.primary and not host.window.isNil and not host.window.isClosed():
        host.window.close()
  if not frontend.sidebarPane.isNil:
    frontend.sidebarPane.stopObservingWindow()
  if not frontend.documentView.isNil:
    if frontend.documentView.sidebarSliding():
      discard frontend.window.stopAnimation(frontend.documentView.sidebarAnimation)
    frontend.documentView.statusBar.stopObservingWindow()
  if not frontend.quickOpenPanel.isNil:
    frontend.quickOpenPanel.stopObservingWindow()
  if not frontend.editorView.isNil:
    frontend.editorView.editor.close()
  if not frontend.searchPanel.isNil:
    frontend.searchPanel.close()
  if not frontend.fileTree.isNil:
    frontend.fileTree.stopGitStatusMonitoring()
    frontend.fileTree.workspaceFiles.close()
  if not frontend.window.isNil and not frontend.window.isClosed():
    frontend.window.close()
  let manager = frontend.xWindowManager{}
  frontend.xWindowManager.clear()
  if not manager.isNil:
    manager.unregister(frontend)

proc close*(manager: KosmoWindowManager) =
  ## Release every live frontend owned by this Kosmo session.
  if manager.isNil:
    return
  let
    app = manager.application
    restoresSaveHandler = not app.isNil and lastKnownSession(app) == manager
    restoresPalette = adaptiveSession{} == manager
  manager.forgetKnownSession()
  if not manager.sessionApplication.isNil:
    app.releaseActionTarget(manager)
    manager.releaseActiveSession()
  var replacement = lastKnownSession(app, requireFrontend = true)
  if replacement.isNil:
    replacement = lastKnownSession(app)
  if not app.isNil:
    retargetManagerMenu(app.mainMenu(), manager, replacement)
    if restoresSaveHandler:
      app.installKosmoSettingsSaveHandler(lastKnownSession(app))
  if restoresPalette:
    adaptiveSession.target = lastKnownSession(nil)
  let frontends = manager.frontends
  manager.frontends.setLen(0)
  manager.closeAbout()
  for frontend in frontends:
    frontend.close()
  if not manager.cliServer.isNil:
    manager.cliServer.close()
    manager.cliServer = nil

proc runKosmoRequest*(initialRequest: Option[KosmoCliOpenRequest]) =
  logTextBackend()
  let
    app = nimkit.sharedApplication()
    keyBindingsPath = defaultKosmoKeyBindingsPath()
    configPath = defaultKosmoConfigPath()
    manager = newKosmoWindowManager(
      app,
      keyBindingsPath = if fileExists(keyBindingsPath): keyBindingsPath else: "",
      configPath = configPath,
    )
  defer:
    manager.close()
  var cliManager: backrefs.BackRef[KosmoWindowManager]
  cliManager.target = manager
  try:
    manager.cliServer = startKosmoCliOpenServer(
      proc(request: KosmoCliOpenRequest): KosmoCliOpenResponse =
        let target = cliManager{}
        if not target.isNil:
          return target.openCliRequest(request)
        KosmoCliOpenResponse(errors: @["Kosmo has no active window manager"])
    )
  except CatchableError as error:
    stderr.writeLine("Kosmo CLI routing is unavailable: " & error.msg)
  defer:
    if not manager.cliServer.isNil:
      manager.cliServer.close()

  if initialRequest.isNone:
    newKosmoApplication(manager).show()
  else:
    let response = manager.openCliRequest(initialRequest.get())
    for message in response.errors:
      stderr.writeLine(message)

  let installation = installedKosmo(getAppFilename())
  var
    approvedUpdate: string
    updateChecker: KosmoUpdateChecker
  if KosmoGitHashOverride.len > 0 and installation.directory.len > 0 and
      canInstallKosmoUpdate():
    let previousFailure = consumeKosmoUpdateFailure()
    if previousFailure.len > 0:
      scheduleMainThreadWork(
        proc(): bool =
          let alert = nimkit.newAlert(
            "Kosmo could not update",
            "See the update log for details: " & previousFailure,
          )
          defer:
            alert.window.close()
          let updateFrontend = manager.activeFrontend()
          if not updateFrontend.isNil:
            updateFrontend.window.attachDialog(alert.window)
          discard app.runModal(alert)
          false
      )
    updateChecker = startKosmoUpdateCheck(
      KosmoVersion,
      proc(version: string) =
        if not app.isRunning():
          return
        let alert = nimkit.newAlert(
          "Kosmo update available",
          "Kosmo " & version & " is available. Install it after Kosmo closes?",
          buttons = ["Install on Exit", "Later"],
        )
        defer:
          alert.window.close()
        let target = cliManager{}
        let frontend =
          if target.isNil:
            nil
          else:
            target.activeFrontend()
        if not frontend.isNil:
          frontend.window.attachDialog(alert.window)
        if app.runModal(alert) == nimkit.PanelResponseOk:
          approvedUpdate = version
      ,
    )
  defer:
    updateChecker.close()
  app.run()
  updateChecker.close()
  if approvedUpdate.len > 0:
    try:
      launchKosmoUpdate(installation, approvedUpdate)
    except CatchableError as error:
      try:
        recordKosmoUpdateFailure(error.msg)
      except CatchableError:
        stderr.writeLine("Could not start Kosmo update: " & error.msg)
