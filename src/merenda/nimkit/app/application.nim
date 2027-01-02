import ./devcontrolsupport
import std/[monotimes, options, os, times]

import sigils/selectors
import sigils/threadBase
import sigils/threadDefault

when defined(ios):
  from figdraw import finishPendingFrames
  from figdraw/windowing import runUIKitApp, TickEvent, UIKitSceneEvent
  import ../core/iosfonts
elif defined(macosx):
  import darwin/foundation/nsautoreleasepool
  import darwin/objc/runtime

import ../core/events
import ../../foundation/backrefs
import ../../foundation/mainthreadwork
import ../terminal/terminaltrace
import ./notifications
import ../controls/menus
import ../controls/fontpickers
import ../controls/nativemenus as nativeMenus
when (defined(linux) or defined(bsd)) and not defined(android):
  import ../controls/globalmenu
import ../drawing/images
import ../drawing/textrendering
import ../responder/keybindings
import ../responder/responders
import ../core/selectors as nimkitSelectors
import ../themes
import ../core/types
import ../view/views
import ./userdefaults
import ./animations
import ./backend as nimkitBackend
import ./nativeeventloop
import ./panels
import ./settings
import ./workspaces
import ../app/windows

when devControlAvailable:
  import ./devcontrol
  export DevControlOptions

type
  SupplementalFontCatalogProvider* = proc(): seq[FontCatalogEntry] {.closure.}
    ## Supplies application-private fonts when Merenda Settings is first opened.

  ApplicationAboutLink* = nativeMenus.AboutPanelLink

  ApplicationAboutInfo* = object
    version*: string
    buildVersion*: string
    credits*: string
    creditLinks*: seq[ApplicationAboutLink]

  MainMenuPresentation* = enum
    mmpAutomatic
    mmpNative
    mmpInWindow

  ModalSessionState* = enum
    mssRunning
    mssStopped
    mssAborted

  ModalSessionMode* = enum
    msmApplicationModal
    msmWindowModal

  ModalSession* = ref object
    panelOwner: Responder
    window*: Window
    parentWindow*: Window
    previousKeyWindow*: Window
    previousMainWindow*: Window
    mode*: ModalSessionMode
    state*: ModalSessionState
    response*: int

  Application* = ref object of Responder
    xApplicationName: string
    xAboutInfo: ApplicationAboutInfo
    xIcon: ImageResource
    xWindows: seq[Window]
    xOrderedWindows: seq[Window]
    xDelegate: DynamicAgent
    xActionTargets: seq[Responder]
    xAppearance: Appearance
    xHasAppearance: bool
    xInvertScrolling: bool
    xUiScale: float32
    xHasUiScale: bool
    xCurrentEvent: KeyEvent
    xHasCurrentEvent: bool
    xKeyWindow: Window
    xMainWindow: Window
    xMainMenu: Menu
    xWindowsMenu: Menu
    xServicesMenu: Menu
    xDynamicWindowsMenuItems: seq[MenuItem]
    xMainMenuPresentation: MainMenuPresentation
    xRunning: bool
    xActive: bool
    xInBackground: bool
    xHidden: bool
    xHiddenWindows: seq[Window]
    xLaunched: bool
    xTerminating: bool
    xModalSessions: seq[ModalSession]
    xUserDefaults: UserDefaults
    xWorkspace: Workspace
    xAnimationScheduler: AnimationScheduler
    xAnimationClock: AnimationSchedulerClock
    xRenderExecutionMode: RenderExecutionMode
    xRenderThreads: WindowRenderThreads
    xApplicationThreadId: int
    xAutomaticallyStartsLocalSigilThread: bool
    xMerendaSettingsWindow: MerendaSettingsWindow
    xSupplementalFontCatalogProvider: SupplementalFontCatalogProvider
    xMerendaSettingsThemeIdentifier: string
    xMerendaSettingsSaveHandler: SettingsSaveHandler
    xMerendaSettingsAutoSaveDefaults: bool
    xMerendaSettingsDefaults: MerendaSettings
    xHasMerendaSettingsDefaults: bool
    when devControlAvailable:
      xDevController: DevController

const WindowDidOrderFrontSelector = "_nimkitWindowDidOrderFront"
const WindowDidOrderBackSelector = "_nimkitWindowDidOrderBack"
const WindowDidOrderOutSelector = "_nimkitWindowDidOrderOut"
const WindowDidCloseSelector = "_nimkitWindowDidClose"

var sharedApplicationInstance: Application

proc hide*(app: Application)
proc terminate*(app: Application): TerminationReply {.discardable.}
proc stop*(app: Application)
proc addWindow*(app: Application, window: Window)
proc activateWindow*(app: Application, window: Window)
proc updateWindowsMenu*(app: Application)
proc installStandardMainMenu*(app: Application)
proc showMerendaSettings*(app: Application)
proc modalSession*(app: Application): ModalSession
proc endModalSession*(app: Application, session: ModalSession)
proc performMenuKeyEquivalent*(app: Application, event: KeyEvent): bool
proc runForFrames*(app: Application, frames: Natural): int
proc run*(app: Application)
proc drainAnimations*(app: Application): int {.discardable.}
proc nextAnimationDeadline(app: Application, now: MonoTime): Option[MonoTime]
proc setKeyWindow*(app: Application, window: Window)
proc setMainWindow*(app: Application, window: Window)
proc noteWindowOrderedFront(app: Application, window: Window)
proc noteWindowOrderedBack(app: Application, window: Window)
proc noteWindowOrderedOut(app: Application, window: Window)
proc noteWindowClosed(app: Application, window: Window)
proc keyEquivalentDispatchStart(app: Application): Responder
proc syncMainMenuPresentation(app: Application)
proc syncMenuBarPresenters(app: Application)
proc runApplicationFrame(app: Application): int
proc prepareApplicationEventLoop(app: Application)
proc pollApplicationEvents(app: Application)
proc waitForApplicationEvents(app: Application)
proc pumpNativeApplication(app: Application): Duration

template withApplicationEventLoop(app: Application, body: untyped) =
  withNativeEventLoop(
    proc(): Duration =
      app.pumpNativeApplication()
  ):
    body

proc resolvedApplicationName(name: string): string =
  if name.len > 0:
    return name
  let executableName = getAppFilename().splitFile.name
  if executableName.len > 0:
    return executableName
  "Application"

proc orderFrontWindowAction*(): ActionSelector =
  actionSelector(sig"orderFrontWindow")

proc installApplicationCommandMethods(app: Application) =
  let aboutMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let application = Application(self)
    nativeMenus.showStandardAboutPanel(
      application.xApplicationName, application.xAboutInfo.version,
      application.xAboutInfo.buildVersion, application.xAboutInfo.credits,
      application.xAboutInfo.creditLinks,
    )
    invocation.setResult(())
  discard
    app.replaceMethod(actionSelector(sig"orderFrontStandardAboutPanel"), aboutMethod)

  let hideMethod: DynamicMethod = proc(self: DynamicAgent, invocation: var Invocation) =
    Application(self).hide()
    invocation.setResult(())
  discard app.replaceMethod(actionSelector(sig"hide"), hideMethod)

  let hideOthersMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    discard self
    nativeMenus.hideOtherNativeApplications()
    invocation.setResult(())
  discard
    app.replaceMethod(actionSelector(sig"hideOtherApplications"), hideOthersMethod)

  let unhideAllMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    discard self
    nativeMenus.unhideAllNativeApplications()
    invocation.setResult(())
  discard app.replaceMethod(actionSelector(sig"unhideAllApplications"), unhideAllMethod)

  let terminateMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    discard Application(self).terminate()
    invocation.setResult(())
  discard app.replaceMethod(actionSelector(sig"terminate"), terminateMethod)

  let orderFrontWindowMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let args = invocation.argsAs(ActionArgs)
    if not args.sender.isNil and args.sender of MenuItem:
      let represented = MenuItem(args.sender).representedObject()
      if represented of Window:
        Application(self).activateWindow(Window(represented))
    invocation.setResult(())
  discard app.replaceMethod(orderFrontWindowAction(), orderFrontWindowMethod)

  let showMerendaSettingsMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    Application(self).showMerendaSettings()
    invocation.setResult(())
  discard app.replaceMethod(
    actionSelector(sig"showMerendaSettings"), showMerendaSettingsMethod
  )

  let keyEquivalentMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let event = invocation.argsAs(KeyEvent)
    invocation.setResult(Application(self).performMenuKeyEquivalent(event))
  discard app.replaceMethod(nimkitSelectors.performKeyEquivalent(), keyEquivalentMethod)

  let windowOrderedFrontMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let args = invocation.argsAs(ActionArgs)
    if args.sender of Window:
      Application(self).noteWindowOrderedFront(Window(args.sender))
    invocation.setResult(())
  discard app.replaceMethod(
    actionSelector(WindowDidOrderFrontSelector), windowOrderedFrontMethod
  )

  let windowOrderedBackMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let args = invocation.argsAs(ActionArgs)
    if args.sender of Window:
      Application(self).noteWindowOrderedBack(Window(args.sender))
    invocation.setResult(())
  discard app.replaceMethod(
    actionSelector(WindowDidOrderBackSelector), windowOrderedBackMethod
  )

  let windowOrderedOutMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let args = invocation.argsAs(ActionArgs)
    if args.sender of Window:
      Application(self).noteWindowOrderedOut(Window(args.sender))
    invocation.setResult(())
  discard
    app.replaceMethod(actionSelector(WindowDidOrderOutSelector), windowOrderedOutMethod)

  let windowClosedMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let args = invocation.argsAs(ActionArgs)
    if args.sender of Window:
      Application(self).noteWindowClosed(Window(args.sender))
    invocation.setResult(())
  discard app.replaceMethod(actionSelector(WindowDidCloseSelector), windowClosedMethod)

proc applicationForwardingTarget(app: Application, selector: SigilName): DynamicAgent =
  if not app.xDelegate.isNil and app.xDelegate.respondsTo(selector):
    return app.xDelegate

proc installApplicationForwarding(app: Application) =
  app.setForwardingTarget(
    proc(self: DynamicAgent, selector: SigilName): DynamicAgent =
      applicationForwardingTarget(Application(self), selector)
  )

proc newApplication*(applicationName = ""): Application =
  result = Application(
    xApplicationName: resolvedApplicationName(applicationName),
    xWorkspace: nimkitBackend.newNativeWorkspace(),
    xAutomaticallyStartsLocalSigilThread: true,
  )
  initResponder(result)
  result.installApplicationForwarding()
  result.installApplicationCommandMethods()
  when defined(macosx) and not defined(ios):
    result.installStandardMainMenu()

proc sharedApplication*(): Application =
  if sharedApplicationInstance.isNil:
    sharedApplicationInstance = newApplication()
  sharedApplicationInstance

func applicationName*(app: Application): string =
  app.xApplicationName

func aboutInfo*(app: Application): ApplicationAboutInfo =
  app.xAboutInfo

proc `aboutInfo=`*(app: Application, info: ApplicationAboutInfo) =
  app.xAboutInfo = info

proc icon*(app: Application): ImageResource =
  app.xIcon

proc `icon=`*(app: Application, icon: ImageResource) =
  app.xIcon = icon
  for window in app.xWindows:
    if not window.isNil:
      window.icon = icon

proc userDefaults*(app: Application): UserDefaults =
  if app.xUserDefaults.isNil:
    app.xUserDefaults = sharedUserDefaults()
  app.xUserDefaults

proc merendaSettingsThemeIdentifier*(app: Application): string =
  ## Return the built-in theme identifier shown by Merenda Settings.
  if not app.isNil:
    result = app.xMerendaSettingsThemeIdentifier

proc `merendaSettingsThemeIdentifier=`*(app: Application, identifier: string) =
  ## Set the built-in theme identifier shown by Merenda Settings.
  if app.isNil:
    return
  app.xMerendaSettingsThemeIdentifier = identifier

proc merendaSettingsSaveHandler*(app: Application): SettingsSaveHandler =
  ## Return the handler used by Save as Default in Merenda Settings.
  if not app.isNil:
    result = app.xMerendaSettingsSaveHandler

proc `merendaSettingsSaveHandler=`*(app: Application, handler: SettingsSaveHandler) =
  ## Set the handler used by Save as Default in Merenda Settings.
  if not app.isNil:
    app.xMerendaSettingsSaveHandler = handler

proc merendaSettingsDefaults*(app: Application): MerendaSettings =
  ## Return the saved baseline used by Reset in Merenda Settings.
  if not app.isNil and app.xHasMerendaSettingsDefaults:
    result = app.xMerendaSettingsDefaults

func hasMerendaSettingsBaseline(defaults: MerendaSettings): bool =
  defaults.theme.len > 0 or defaults.appearance.theme.isInitialized

proc `merendaSettingsDefaults=`*(app: Application, defaults: MerendaSettings) =
  ## Set the saved baseline used by Reset in Merenda Settings.
  if app.isNil:
    return
  app.xMerendaSettingsDefaults = defaults
  app.xHasMerendaSettingsDefaults = defaults.hasMerendaSettingsBaseline()

proc merendaSettingsAutoSaveDefaults*(app: Application): bool =
  ## Whether Merenda Settings automatically saves committed changes.
  not app.isNil and app.xMerendaSettingsAutoSaveDefaults

proc `merendaSettingsAutoSaveDefaults=`*(app: Application, enabled: bool) =
  ## Set whether Merenda Settings automatically saves committed changes.
  if app.isNil:
    return
  app.xMerendaSettingsAutoSaveDefaults = enabled
  if not app.xMerendaSettingsWindow.isNil:
    app.xMerendaSettingsWindow.autoSaveDefaults = enabled

proc invertScrolling*(app: Application): bool =
  ## Whether wheel scrolling is inverted for the application's windows.
  app.xInvertScrolling

proc `invertScrolling=`*(app: Application, inverted: bool) =
  ## Set the wheel-scrolling direction for existing and future windows.
  app.xInvertScrolling = inverted
  for window in app.xWindows:
    if not window.isNil:
      window.invertScrolling = inverted
  if not app.xMerendaSettingsWindow.isNil:
    app.xMerendaSettingsWindow.invertScrolling = inverted

proc uiScale*(app: Application): float32 =
  if app.xHasUiScale:
    return app.xUiScale
  for window in app.xWindows:
    if not window.isNil and window.nativeReady:
      return window.uiScale()
  nimkitBackend.currentUiScale()

proc `uiScale=`*(app: Application, scale: float32) =
  let normalizedScale = nimkitBackend.validatedUiScale(scale)
  app.xUiScale = normalizedScale
  app.xHasUiScale = true
  for window in app.xWindows:
    if not window.isNil:
      window.uiScale = normalizedScale
  if not app.xMerendaSettingsWindow.isNil:
    app.xMerendaSettingsWindow.uiScale = normalizedScale

proc textRendering*(app: Application): TextRenderingSettings =
  ## The glyph rendering options every window uses.
  discard app
  currentTextRendering()

proc `textRendering=`*(app: Application, settings: TextRenderingSettings) =
  ## Set the glyph rendering options and redraw the application's windows.
  publishTextRendering(settings)
  if app.isNil:
    return
  for window in app.xWindows:
    window.refreshTextRendering()
  if not app.xMerendaSettingsWindow.isNil:
    app.xMerendaSettingsWindow.textRendering = settings

proc workspace*(app: Application): Workspace =
  if app.xWorkspace.isNil:
    app.xWorkspace = newWorkspace()
  app.xWorkspace

proc `workspace=`*(app: Application, workspace: Workspace) =
  app.xWorkspace = workspace

proc supplementalFontCatalogProvider*(
    app: Application
): SupplementalFontCatalogProvider =
  ## Returns the provider for fonts that are not registered with the host OS.
  app.xSupplementalFontCatalogProvider

proc `supplementalFontCatalogProvider=`*(
    app: Application, provider: SupplementalFontCatalogProvider
) =
  ## Sets a lazy provider used by subsequently created settings panels.
  app.xSupplementalFontCatalogProvider = provider

proc animationScheduler*(app: Application): AnimationScheduler =
  if app.xAnimationScheduler.isNil:
    app.xAnimationScheduler = newAnimationScheduler()
  app.xAnimationScheduler

proc animationClock*(app: Application): AnimationSchedulerClock =
  if app.xAnimationClock.isNil:
    app.xAnimationClock = newAnimationSchedulerClock()
  app.xAnimationClock

proc startAnimationClock*(app: Application) =
  let clock = app.animationClock()
  if not clock.isNil and not clock.isRunning:
    clock.start()

proc stopAnimationClock*(app: Application) =
  if app.xAnimationClock.isNil:
    return
  app.xAnimationClock.stop()

proc startAnimation*(app: Application, animation: Animation): bool {.discardable.} =
  let scheduler = app.animationScheduler()
  if scheduler.isNil:
    return false
  if not app.xAnimationClock.isNil:
    scheduler.frameInterval = app.xAnimationClock.frameInterval
  result = scheduler.startAnimation(animation)

proc stopAnimation*(
    app: Application, animation: Animation, finished = false
): bool {.discardable.} =
  if app.xAnimationScheduler.isNil:
    return false
  result = app.xAnimationScheduler.stopAnimation(animation, finished)

proc drainAnimationsAt(app: Application, now: MonoTime): int =
  if app.xAnimationScheduler.isNil:
    return 0
  if not app.xAnimationClock.isNil:
    app.xAnimationScheduler.frameInterval = app.xAnimationClock.frameInterval
  app.xAnimationScheduler.advance(now)

proc drainAnimations*(app: Application): int {.discardable.} =
  app.drainAnimationsAt(getMonoTime())

proc nextAnimationDeadline(app: Application, now: MonoTime): Option[MonoTime] =
  if not app.xAnimationScheduler.isNil:
    if not app.xAnimationClock.isNil:
      app.xAnimationScheduler.frameInterval = app.xAnimationClock.frameInterval
    result = app.xAnimationScheduler.nextDeadline(now)
  for window in app.xWindows:
    if window.isNil or not window.isVisible:
      continue
    let candidate = window.nextAnimationDeadline(now)
    if candidate.isSome and (result.isNone or candidate.get() < result.get()):
      result = candidate

proc hasAppearance*(app: Application): bool =
  app.xHasAppearance

proc appearance*(app: Application): Appearance =
  if not app.xHasAppearance:
    return initAppearance()
  app.xAppearance

proc effectiveAppearance*(app: Application): Appearance =
  if not app.xHasAppearance:
    if not app.xAppearance.theme.isInitialized:
      app.xAppearance = initAppearance()
    return app.xAppearance
  app.xAppearance

proc retainActionTarget*(app: Application, target: Responder) =
  ## Keep a responder alive for application commands between windows. The
  ## target must not own the application while retained here.
  if not target.isNil and target notin app.xActionTargets:
    app.xActionTargets.add target

proc releaseActionTarget*(app: Application, target: Responder) =
  let index = app.xActionTargets.find(target)
  if index >= 0:
    app.xActionTargets.delete(index)

proc delegate*(app: Application): DynamicAgent =
  app.xDelegate

proc `delegate=`*(app: Application, delegate: DynamicAgent) =
  app.xDelegate = delegate

proc `delegate=`*(app: Application, delegate: Responder) =
  app.delegate = DynamicAgent(delegate)

proc currentEvent*(app: Application): Option[KeyEvent] =
  if not app.xHasCurrentEvent:
    return none(KeyEvent)
  some(app.xCurrentEvent)

proc setCurrentEvent*(app: Application, event: KeyEvent) =
  app.xCurrentEvent = event
  app.xHasCurrentEvent = true

proc clearCurrentEvent*(app: Application) =
  app.xCurrentEvent = KeyEvent()
  app.xHasCurrentEvent = false

proc removeWindow(windows: var seq[Window], window: Window): bool =
  let idx = windows.find(window)
  if idx >= 0:
    windows.delete(idx)
    return true

proc includeOrderedWindow(app: Application, window: Window) =
  if window.isNil or window in app.xOrderedWindows:
    return
  app.xOrderedWindows.add window

proc moveWindowToFront(app: Application, window: Window) =
  if window.isNil:
    return
  discard app.xOrderedWindows.removeWindow(window)
  app.xOrderedWindows.insert(window, 0)

proc moveWindowToBack(app: Application, window: Window) =
  if window.isNil:
    return
  discard app.xOrderedWindows.removeWindow(window)
  app.xOrderedWindows.add window

proc frontVisibleWindow(app: Application, excluding: Window = nil): Window =
  for window in app.xOrderedWindows:
    if window != excluding and not window.isNil and window.isVisible:
      return window

proc restoreFocusAfterWindowHidden(app: Application, window: Window) =
  if app.xHidden:
    return
  let replacement = app.frontVisibleWindow(excluding = window)
  if app.xKeyWindow == window:
    app.setKeyWindow(replacement)
  if app.xMainWindow == window:
    app.setMainWindow(replacement)

proc restoreFocusAfterWindowClosed(app: Application, window: Window) =
  let replacement = app.frontVisibleWindow(excluding = window)
  if app.xKeyWindow == window:
    app.setKeyWindow(replacement)
  if app.xMainWindow == window:
    app.setMainWindow(replacement)

proc noteWindowOrderedFront(app: Application, window: Window) =
  if window.isNil or window.isClosed:
    return
  if window notin app.xWindows:
    app.addWindow(window)
  app.moveWindowToFront(window)
  if window.isKeyWindow:
    app.setKeyWindow(window)
  if window.isMainWindow:
    app.setMainWindow(window)
  app.updateWindowsMenu()

proc noteWindowOrderedBack(app: Application, window: Window) =
  if window.isNil or window.isClosed:
    return
  if window notin app.xWindows:
    app.addWindow(window)
  app.moveWindowToBack(window)
  app.updateWindowsMenu()

proc noteWindowOrderedOut(app: Application, window: Window) =
  if window.isNil:
    return
  app.restoreFocusAfterWindowHidden(window)
  app.updateWindowsMenu()

proc noteWindowClosed(app: Application, window: Window) =
  if window.isNil:
    return
  if not app.xMerendaSettingsWindow.isNil and app.xMerendaSettingsWindow.window == window:
    app.xMerendaSettingsWindow = nil
  # Closing via native chrome or a dialog button must unblock the application,
  # including sessions below the currently active modal window.
  for index in countdown(app.xModalSessions.high, 0):
    let session = app.xModalSessions[index]
    if session.window == window:
      app.endModalSession(session)
  discard app.xOrderedWindows.removeWindow(window)
  app.restoreFocusAfterWindowClosed(window)
  app.updateWindowsMenu()

proc keyWindow*(app: Application): Window =
  app.xKeyWindow

proc mainWindow*(app: Application): Window =
  app.xMainWindow

proc setKeyWindow*(app: Application, window: Window) =
  if app.xKeyWindow == window:
    return
  if not app.xKeyWindow.isNil:
    app.xKeyWindow.setKeyWindow(false)
  app.xKeyWindow = window
  if not window.isNil:
    window.setKeyWindow(true)
  app.updateWindowsMenu()

proc setMainWindow*(app: Application, window: Window) =
  if app.xMainWindow == window:
    return
  if not app.xMainWindow.isNil:
    app.xMainWindow.setMainWindow(false)
  app.xMainWindow = window
  if not window.isNil:
    window.setMainWindow(true)
  app.updateWindowsMenu()

proc mainMenu*(app: Application): Menu =
  app.xMainMenu

proc nativeMainMenuAvailable*(): bool =
  ## Whether the system shows the main menu outside the window: always on
  ## macOS; on Linux and the BSDs while a desktop's global menu holds it.
  when defined(macosx) and not defined(ios):
    true
  elif (defined(linux) or defined(bsd)) and not defined(android):
    nativeMenus.nativeMenusShown()
  else:
    false

func mainMenuPresentation*(app: Application): MainMenuPresentation =
  app.xMainMenuPresentation

proc usesNativeMainMenu*(app: Application): bool =
  if not nativeMainMenuAvailable():
    return false
  app.xMainMenuPresentation != mmpInWindow

proc exportsNativeMainMenu(app: Application): bool =
  ## Whether the main menu is handed to the system. On Linux and the BSDs it
  ## is offered to a global menu once a window is on screen, and the window
  ## keeps its menu bar until a registrar takes the menu.
  if app.xMainMenuPresentation == mmpInWindow:
    return false
  when defined(macosx) and not defined(ios):
    result = true
  elif (defined(linux) or defined(bsd)) and not defined(android):
    if app.xMainMenu.isNil or not globalMenuEnabled():
      return false
    for window in app.xWindows:
      if not window.isNil and not window.isClosed and window.nativeReady:
        return true

proc syncMenuBarPresenters(view: View, menu: Menu, presentedNatively: bool) =
  if view of MenuBar:
    let menuBar = MenuBar(view)
    menuBar.hidden = presentedNatively and menuBar.menu() == menu
  for child in view.subviews():
    child.syncMenuBarPresenters(menu, presentedNatively)

proc syncMenuBarPresenters(app: Application) =
  let presentedNatively = app.usesNativeMainMenu()
  for window in app.xWindows:
    if not window.isNil and not window.contentView().isNil:
      window.contentView().syncMenuBarPresenters(app.xMainMenu, presentedNatively)

proc syncMainMenuPresentation(app: Application) =
  if app.exportsNativeMainMenu():
    when (defined(linux) or defined(bsd)) and not defined(android):
      nimkitBackend.prepareAnyThreadWake()
      nativeMenus.installNativeMenuWaker(nimkitBackend.wakeFromAnyThread)
    # The native menu stays installed after the app is released. Capture the
    # app weakly so the installed menu doesn't keep it and its windows alive.
    var weakApp: BackRef[Application]
    weakApp.target = app
    app.xMainMenu.installNativeMainMenu(
      proc(): Responder =
        let app = weakApp.target
        if not app.isNil:
          result = app.keyEquivalentDispatchStart()
    )
    when defined(macosx) and not defined(ios):
      app.xWindowsMenu.installNativeWindowsMenu()
      app.xServicesMenu.installNativeServicesMenu()
  else:
    Menu(nil).installNativeMainMenu()
  app.xMainMenu.presentedNatively = app.usesNativeMainMenu()
  app.syncMenuBarPresenters()

proc `mainMenuPresentation=`*(app: Application, presentation: MainMenuPresentation) =
  if app.xMainMenuPresentation == presentation:
    return
  app.xMainMenuPresentation = presentation
  app.syncMainMenuPresentation()

proc `mainMenu=`*(app: Application, menu: Menu) =
  if app.xMainMenu != menu:
    app.xMainMenu.presentedNatively = false
  app.xMainMenu = menu
  if not menu.isNil:
    menu.setNextResponder(app)
  app.syncMainMenuPresentation()

proc windowsMenu*(app: Application): Menu =
  app.xWindowsMenu

proc `windowsMenu=`*(app: Application, menu: Menu) =
  if app.xWindowsMenu == menu:
    return
  if not app.xWindowsMenu.isNil:
    for item in app.xDynamicWindowsMenuItems:
      discard app.xWindowsMenu.delete(item)
  app.xDynamicWindowsMenuItems.setLen(0)
  app.xWindowsMenu = menu
  if not menu.isNil:
    menu.setNextResponder(app)
  app.syncMainMenuPresentation()
  app.updateWindowsMenu()

proc servicesMenu*(app: Application): Menu =
  app.xServicesMenu

proc `servicesMenu=`*(app: Application, menu: Menu) =
  app.xServicesMenu = menu
  if not menu.isNil:
    menu.setNextResponder(app)
  app.syncMainMenuPresentation()

proc addStandardMenu(
    mainMenu: Menu, title: string, submenu: Menu
): MenuItem {.discardable.} =
  result = newMenuItem(title)
  result.submenu = submenu
  discard mainMenu.add(result)

proc addStandardApplicationItem(
    menu: Menu,
    app: Application,
    title: string,
    action: ActionSelector,
    keyEquivalent = "",
    modifiers: set[KeyModifier] = {},
): MenuItem {.discardable.} =
  result = menu.add(title, action, keyEquivalent, modifiers)
  result.target = app

proc installStandardMainMenu*(app: Application) =
  let
    shortcut = shortcutModifiers()
    appName = app.applicationName()
    mainMenu = newMenu("Main")
    applicationMenu = newMenu(appName)
    fileMenu = newMenu("File")
    editMenu = newMenu("Edit")
    windowMenu = newMenu("Window")
    helpMenu = newMenu("Help")
    servicesMenu = newMenu("Services")

  applicationMenu.addStandardApplicationItem(
    app, "About " & appName, actionSelector(sig"orderFrontStandardAboutPanel")
  )
  applicationMenu.addSeparator()
  applicationMenu.addStandardApplicationItem(
    app, "Settings…", actionSelector(sig"showMerendaSettings"), ",", shortcut
  )
  applicationMenu.addSeparator()
  applicationMenu.addStandardMenu("Services", servicesMenu)
  applicationMenu.addSeparator()
  applicationMenu.addStandardApplicationItem(
    app, "Hide " & appName, actionSelector(sig"hide"), "h", shortcut
  )
  applicationMenu.addStandardApplicationItem(
    app,
    "Hide Others",
    actionSelector(sig"hideOtherApplications"),
    "h",
    shortcut + {kmOption},
  )
  applicationMenu.addStandardApplicationItem(
    app, "Show All", actionSelector(sig"unhideAllApplications")
  )
  applicationMenu.addSeparator()
  applicationMenu.addStandardApplicationItem(
    app, "Quit " & appName, actionSelector(sig"terminate"), "q", shortcut
  )

  discard fileMenu.add("Close Window", actionSelector(sig"performClose"), "w", shortcut)

  discard editMenu.add("Undo", actionSelector(sig"undo"), "z", shortcut)
  discard editMenu.add("Redo", actionSelector(sig"redo"), "z", shortcut + {kmShift})
  editMenu.addSeparator()
  discard editMenu.add("Cut", actionSelector(sig"cut"), "x", shortcut)
  discard editMenu.add("Copy", actionSelector(sig"copy"), "c", shortcut)
  discard editMenu.add("Paste", actionSelector(sig"paste"), "v", shortcut)
  editMenu.addSeparator()
  discard editMenu.add("Select All", actionSelector(sig"selectAll"), "a", shortcut)

  discard
    windowMenu.add("Minimize", actionSelector(sig"performMiniaturize"), "m", shortcut)
  discard windowMenu.add("Zoom", actionSelector(sig"performZoom"))
  windowMenu.addSeparator()
  windowMenu.addStandardApplicationItem(
    app, "Merenda Settings", actionSelector(sig"showMerendaSettings")
  )
  windowMenu.addSeparator()

  discard helpMenu.add(appName & " Help", actionSelector(sig"showHelp"))

  mainMenu.addStandardMenu(appName, applicationMenu)
  mainMenu.addStandardMenu("File", fileMenu)
  mainMenu.addStandardMenu("Edit", editMenu)
  mainMenu.addStandardMenu("Window", windowMenu)
  mainMenu.addStandardMenu("Help", helpMenu)

  app.windowsMenu = windowMenu
  app.servicesMenu = servicesMenu
  app.mainMenu = mainMenu

proc isActive*(app: Application): bool =
  app.xActive

proc isInBackground*(app: Application): bool =
  ## An inactive app can still be visible during an interruption.
  app.xInBackground

proc isHidden*(app: Application): bool =
  app.xHidden

proc isTerminating*(app: Application): bool =
  app.xTerminating

proc sendDelegate(app: Application, selector: Selector[DynamicAgent, EmptyArgs]) =
  if not app.xDelegate.isNil:
    discard app.xDelegate.sendLocalIfHandled(selector, DynamicAgent(app))

proc postApplicationNotification(app: Application, kind: NotificationKind) =
  emit sharedNotificationCenter().notificationReceived(
    initNotification(
      kind,
      sender = DynamicAgent(app),
      payload = initApplicationNotificationPayload(
        active = app.xActive,
        hidden = app.xHidden,
        terminating = app.xTerminating,
        inBackground = app.xInBackground,
      ),
    )
  )

proc postApplicationAppearanceNotification(app: Application) =
  emit sharedNotificationCenter().notificationReceived(
    initNotification(
      nkApplicationAppearanceDidChange,
      sender = DynamicAgent(app),
      payload = initAppearanceNotificationPayload(
        atkApplication, app.effectiveAppearance(), app.xHasAppearance
      ),
    )
  )

proc willFinishLaunching*(app: Application) =
  app.sendDelegate(appWillFinishLaunching())
  app.postApplicationNotification(nkApplicationWillFinishLaunching)

proc finishLaunching*(app: Application) =
  if app.xLaunched:
    return
  app.willFinishLaunching()
  app.xLaunched = true
  app.sendDelegate(appDidFinishLaunching())
  app.postApplicationNotification(nkApplicationDidFinishLaunching)

proc willEnterForeground*(app: Application) =
  ## The scene is about to become visible, including on first launch.
  app.xInBackground = false
  app.sendDelegate(appWillEnterForeground())
  app.postApplicationNotification(nkApplicationWillEnterForeground)

proc activate*(app: Application) =
  if app.xActive:
    return
  app.xActive = true
  app.sendDelegate(appDidBecomeActive())
  app.postApplicationNotification(nkApplicationDidBecomeActive)

proc deactivate*(app: Application) =
  if not app.xActive:
    return
  app.xActive = false
  app.sendDelegate(appDidResignActive())
  app.postApplicationNotification(nkApplicationDidResignActive)

proc didEnterBackground*(app: Application) =
  ## Save state here while the platform still allows the app to run.
  if app.xInBackground:
    return
  app.xInBackground = true
  app.sendDelegate(appDidEnterBackground())
  app.postApplicationNotification(nkApplicationDidEnterBackground)

proc hide*(app: Application) =
  if app.xHidden:
    return
  app.sendDelegate(appWillHide())
  app.postApplicationNotification(nkApplicationWillHide)
  app.xHidden = true
  app.xHiddenWindows.setLen(0)
  for window in app.xWindows:
    if not window.isNil:
      if window.isVisible:
        app.xHiddenWindows.add window
      window.orderOut()
  app.sendDelegate(appDidHide())
  app.postApplicationNotification(nkApplicationDidHide)

proc unhide*(app: Application) =
  if not app.xHidden:
    return
  app.sendDelegate(appWillUnhide())
  app.postApplicationNotification(nkApplicationWillUnhide)
  app.xHidden = false
  for window in app.xHiddenWindows:
    if not window.isNil and not window.isClosed:
      window.orderFront()
  if not app.xKeyWindow.isNil and not app.xKeyWindow.isClosed:
    app.xKeyWindow.makeKeyAndOrderFront()
  app.xHiddenWindows.setLen(0)
  app.sendDelegate(appDidUnhide())
  app.postApplicationNotification(nkApplicationDidUnhide)

proc replyToApplicationShouldTerminate*(app: Application, shouldTerminate: bool) =
  if shouldTerminate:
    app.xTerminating = true
    app.sendDelegate(appWillTerminate())
    app.postApplicationNotification(nkApplicationWillTerminate)
    app.stop()
  else:
    app.xTerminating = false

proc terminate*(app: Application): TerminationReply {.discardable.} =
  if not app.modalSession().isNil:
    app.xTerminating = true
    return trLater
  result = trNow
  if not app.xDelegate.isNil:
    result =
      app.xDelegate.trySendLocal(appShouldTerminate(), DynamicAgent(app)).get(trNow)
  case result
  of trCancel:
    app.xTerminating = false
  of trNow:
    app.replyToApplicationShouldTerminate(true)
  of trLater:
    app.xTerminating = true

proc propagateAppearance(app: Application) =
  let inherited = app.effectiveAppearance()
  for window in app.xWindows:
    window.setInheritedAppearance(inherited)

proc setAppearance*(app: Application, appearance: Appearance) =
  app.xAppearance = appearance
  app.xHasAppearance = true
  app.propagateAppearance()
  app.postApplicationAppearanceNotification()

proc clearAppearance*(app: Application) =
  if not app.xHasAppearance:
    return
  app.xAppearance = Appearance()
  app.xHasAppearance = false
  app.propagateAppearance()
  app.postApplicationAppearanceNotification()

proc windowsMenuIsCurrent(app: Application): bool =
  var index = 0
  for window in app.xWindows:
    if not window.isNil and not window.isClosed:
      if index >= app.xDynamicWindowsMenuItems.len:
        return false
      let
        item = app.xDynamicWindowsMenuItems[index]
        state = if window == app.xMainWindow: bsOn else: bsOff
      if item notin app.xWindowsMenu.items() or
          item.representedObject() != DynamicAgent(window) or
          item.title() != window.title() or item.state() != state:
        return false
      inc index
  index == app.xDynamicWindowsMenuItems.len

proc updateWindowsMenu*(app: Application) =
  if app.xWindowsMenu.isNil:
    return
  # Shortcut dispatch checks this menu even when no window state has changed.
  # Each removal/addition synchronizes the native menu bar, so preserve the
  # existing items until their windows, titles or selection actually differ.
  if app.windowsMenuIsCurrent():
    return
  let menu = app.xWindowsMenu
  for item in app.xDynamicWindowsMenuItems:
    discard menu.delete(item)
  app.xDynamicWindowsMenuItems.setLen(0)
  for window in app.xWindows:
    if not window.isNil and not window.isClosed:
      let item = newMenuItem(window.title(), orderFrontWindowAction())
      item.target = app
      item.representedObject = DynamicAgent(window)
      if window == app.xMainWindow:
        item.state = bsOn
      discard menu.add(item)
      app.xDynamicWindowsMenuItems.add item

proc activateWindow*(app: Application, window: Window) =
  if window.isNil or window.isClosed:
    return
  if window notin app.xWindows:
    app.addWindow(window)
  if app.xHidden:
    app.xHidden = false
  window.makeKeyAndOrderFront()
  app.moveWindowToFront(window)
  app.setMainWindow(window)
  app.setKeyWindow(window)
  app.updateWindowsMenu()

proc showWindow*(
    app: Application, window: Window, contentView: View, firstResponder: Responder = nil
): Window {.discardable.} =
  ## Preserve current focus unless an available first responder is supplied.
  if window.isNil:
    return nil
  window.setContentView(contentView)
  if window.canReceiveKeyboardInput(firstResponder):
    discard window.makeFirstResponder(firstResponder)
  when not defined(ios):
    if not window.canReceiveKeyboardInput(window.firstResponder()):
      discard window.selectNextKeyView()
  app.activateWindow(window)
  window

protocol ApplicationSettingsObserver of MerendaSettingsEvents:
  proc settingsAppearanceChanged(app: Application, value: Appearance) {.slot.} =
    app.setAppearance(value)

  proc settingsInvertScrollingChanged(app: Application, value: bool) {.slot.} =
    app.invertScrolling = value

  proc settingsUiScaleChanged(app: Application, value: float32) {.slot.} =
    app.uiScale = value

  proc settingsTextRenderingChanged(
      app: Application, value: TextRenderingSettings
  ) {.slot.} =
    app.textRendering = value

  proc settingsThemeChanged(app: Application, value: string) {.slot.} =
    app.merendaSettingsThemeIdentifier = value

  proc settingsAutoSaveChanged(app: Application, value: bool) {.slot.} =
    app.merendaSettingsAutoSaveDefaults = value

  proc settingsDefaultsSaved(app: Application, values: MerendaSettings) {.slot.} =
    app.xMerendaSettingsDefaults = values
    app.xHasMerendaSettingsDefaults = true

proc showMerendaSettings*(app: Application) =
  ## Opens Merenda's built-in appearance, typography, and behavior settings panel.
  if app.xMerendaSettingsWindow.isNil or app.xMerendaSettingsWindow.window.isClosed:
    var supplementalFonts: seq[FontCatalogEntry]
    if not app.xSupplementalFontCatalogProvider.isNil:
      try:
        supplementalFonts = app.xSupplementalFontCatalogProvider()
      except CatchableError:
        discard
    app.xMerendaSettingsWindow = newMerendaSettingsWindow(
      initialAppearance = app.effectiveAppearance(),
      supplementalFonts = supplementalFonts,
      invertScrolling = app.invertScrolling(),
      initialUiScale = app.uiScale(),
      initialTextRendering = app.textRendering(),
      initialTheme = app.merendaSettingsThemeIdentifier(),
      saveDefaultsHandler = app.xMerendaSettingsSaveHandler,
      autoSaveDefaults = app.merendaSettingsAutoSaveDefaults(),
      initialDefaults =
        if app.xHasMerendaSettingsDefaults:
          app.xMerendaSettingsDefaults
        else:
          MerendaSettings(),
    )
    app.observeProtocol(app.xMerendaSettingsWindow, ApplicationSettingsObserver)
    if not app.xHasMerendaSettingsDefaults:
      app.xMerendaSettingsDefaults = app.xMerendaSettingsWindow.currentSettings()
      app.xHasMerendaSettingsDefaults = true
  app.xMerendaSettingsWindow.resetSelections()
  # The panel is a child of the window it was opened from, so closing that
  # window also closes the panel instead of leaving the application running
  # with a lone dialog.
  app.xKeyWindow.addChildWindow(app.xMerendaSettingsWindow.window)
  discard app.showWindow(
    app.xMerendaSettingsWindow.window,
    app.xMerendaSettingsWindow.contentView(),
    app.xMerendaSettingsWindow.firstResponder(),
  )

proc runWindow*(
    app: Application, window: Window, contentView: View, firstResponder: Responder = nil
) =
  discard app.showWindow(window, contentView, firstResponder)
  app.run()

proc addWindow*(app: Application, window: Window) =
  if window.isNil:
    return
  if window notin app.xWindows:
    when defined(ios):
      if app.xWindows.len > 0:
        raise newException(ValueError, "iOS supports one application window")
    app.xWindows.add window
  app.includeOrderedWindow(window)
  window.setNextResponder(app)
  window.invertScrolling = app.xInvertScrolling
  if app.xHasUiScale:
    window.uiScale = app.xUiScale
  window.setInheritedAppearance(app.effectiveAppearance())
  if not app.xIcon.isNil:
    window.icon = app.xIcon
  if not app.xRenderThreads.isNil:
    window.useRenderThreads(app.xRenderThreads)
  if app.xMainWindow.isNil:
    app.setMainWindow(window)
  if app.xKeyWindow.isNil:
    app.setKeyWindow(window)
  app.updateWindowsMenu()
  app.syncMenuBarPresenters()

proc windows*(app: Application): lent seq[Window] =
  app.xWindows

proc orderedWindows*(app: Application): lent seq[Window] =
  app.xOrderedWindows

proc isRunning*(app: Application): bool =
  app.xRunning

type
  ClientSigilThreadHook* = proc(start: bool): pointer {.nimcall, raises: [].}
  ClientSigilPollHook* = proc() {.nimcall, raises: [].}

var
  clientSigilThreadHook: ClientSigilThreadHook
  pollClientSigilThread: ClientSigilPollHook
  clientSigilThread {.threadvar.}: SigilThreadPtr

proc setClientSigilHooks*(thread: ClientSigilThreadHook, poll: ClientSigilPollHook) =
  ## Lets an executable that loads NimKit as a shared library run its own
  ## Sigils scheduler from the application loop. `thread` returns that
  ## scheduler, starting the default one when `start` is true, and `poll`
  ## drains it once per frame.
  clientSigilThreadHook = thread
  pollClientSigilThread = poll

proc automaticallyStartsLocalSigilThread*(app: Application): bool =
  ## Whether the application installs a default local Sigils scheduler when
  ## it first pumps a frame and no local scheduler already exists.
  app.xAutomaticallyStartsLocalSigilThread

proc `automaticallyStartsLocalSigilThread=`*(app: Application, value: bool) =
  ## Sets automatic local Sigils scheduler installation. Set this before the
  ## application starts; disabling it does not replace or remove an existing
  ## local scheduler.
  if app.xRunning:
    raise newException(
      ValueError,
      "set automaticallyStartsLocalSigilThread before running the application",
    )
  app.xAutomaticallyStartsLocalSigilThread = value

proc renderExecutionMode*(app: Application): RenderExecutionMode =
  app.xRenderExecutionMode

proc `renderExecutionMode=`*(app: Application, mode: RenderExecutionMode) =
  if app.xRunning:
    raise
      newException(ValueError, "set renderExecutionMode before running the application")
  app.xRenderExecutionMode = mode

proc usesDedicatedRenderer(app: Application): bool =
  case app.xRenderExecutionMode
  of remMainThread:
    false
  of remDedicatedThread:
    if not dedicatedRendererSupported():
      raise newException(ValueError, "the current backend has no dedicated renderer")
    true
  of remAutomatic:
    dedicatedRendererSupported()

proc applicationThreadId*(app: Application): int =
  app.xApplicationThreadId

proc keyEquivalentDispatchStart(app: Application): Responder =
  let window = app.xKeyWindow
  if window.isNil:
    return app
  if window.firstResponder().isNil:
    return window
  window.keyDispatchTarget()

proc performMenuKeyEquivalent*(app: Application, event: KeyEvent): bool =
  if app.xMainMenu.isNil:
    return false
  app.setCurrentEvent(event)
  app.updateWindowsMenu()
  app.xMainMenu.performKeyEquivalent(event, app.keyEquivalentDispatchStart())

proc beginModalSession*(
    app: Application,
    window: Window,
    mode = msmApplicationModal,
    parentWindow: Window = nil,
): ModalSession =
  if window.isNil:
    return nil
  when defined(ios):
    raise newException(ValueError, "UIKit does not support a nested modal event loop")
  else:
    result = ModalSession(
      panelOwner: window.panelOwner(),
      window: window,
      parentWindow: parentWindow,
      previousKeyWindow: app.xKeyWindow,
      previousMainWindow: app.xMainWindow,
      mode: mode,
      state: mssRunning,
    )
    app.xModalSessions.add result
    if window notin app.xWindows:
      app.addWindow(window)
    if mode == msmWindowModal and not parentWindow.isNil:
      parentWindow.beginSheet(window)
    else:
      window.makeKeyAndOrderFront()
    app.setKeyWindow(window)
    app.setMainWindow(window)

proc beginModalSheet*(
    app: Application, parentWindow: Window, sheet: Window
): ModalSession =
  app.beginModalSession(sheet, msmWindowModal, parentWindow)

proc modalSession*(app: Application): ModalSession =
  if app.xModalSessions.len == 0:
    return nil
  app.xModalSessions[^1]

proc stopModal*(app: Application, response = 0) =
  let session = app.modalSession()
  if not session.isNil:
    session.response = response
    session.state = mssStopped

proc abortModal*(app: Application) =
  let session = app.modalSession()
  if not session.isNil:
    session.state = mssAborted

proc endModalSession*(app: Application, session: ModalSession) =
  if session.isNil:
    return
  let idx = app.xModalSessions.find(session)
  if idx < 0:
    return
  let wasActive = idx == app.xModalSessions.high
  if session.state == mssRunning:
    session.state = mssAborted
  app.xModalSessions.delete(idx)
  session.panelOwner = nil
  if session.mode == msmWindowModal and not session.parentWindow.isNil:
    session.parentWindow.endSheet(session.window)
  elif not session.window.isNil:
    session.window.orderOut()
  if wasActive:
    if not session.previousMainWindow.isNil and not session.previousMainWindow.isClosed:
      app.setMainWindow(session.previousMainWindow)
    if not session.previousKeyWindow.isNil and not session.previousKeyWindow.isClosed:
      app.setKeyWindow(session.previousKeyWindow)
  app.updateWindowsMenu()

proc runModalSession*(app: Application, session: ModalSession): int =
  if session.isNil:
    return 0
  app.prepareApplicationEventLoop()
  let wasRunning = app.xRunning
  app.xRunning = true
  try:
    withApplicationEventLoop(app):
      while app.xRunning and session.state == mssRunning:
        app.pollApplicationEvents()
        let activeWindows = app.runApplicationFrame()
        if activeWindows == 0:
          session.state = mssAborted
        elif session.state == mssRunning:
          app.waitForApplicationEvents()
      if not app.xRunning and session.state == mssRunning:
        session.state = mssAborted
  finally:
    if not wasRunning:
      app.xRunning = false
  result = session.response

proc runModalForWindow*(app: Application, window: Window): int =
  let session = app.beginModalSession(window)
  result = app.runModalSession(session)
  app.endModalSession(session)

proc runModalForWindow*(
    app: Application, window: Window, mode: ModalSessionMode, parentWindow: Window = nil
): int =
  let session = app.beginModalSession(window, mode, parentWindow)
  result = app.runModalSession(session)
  app.endModalSession(session)

proc runModalSheet*(app: Application, parentWindow: Window, sheet: Window): int =
  app.runModalForWindow(sheet, msmWindowModal, parentWindow)

proc modalResponseHandler(app: Application): proc(response: int) {.closure.} =
  var receiver: BackRef[Application]
  receiver.target = app
  result = proc(response: int) =
    let current = receiver.target
    if not current.isNil:
      current.stopModal(response)

proc runModal*(app: Application, alert: Alert): int =
  if alert.isNil:
    return 0
  alert.prepareForModal(app.modalResponseHandler())
  app.runModalForWindow(alert.window)

proc runModal*(app: Application, panel: OpenPanel): int =
  if panel.isNil:
    return 0
  panel.prepareForModal(app.modalResponseHandler())
  app.runModalForWindow(panel.window)

proc runModal*(app: Application, panel: SavePanel): int =
  if panel.isNil:
    return 0
  panel.prepareForModal(app.modalResponseHandler())
  app.runModalForWindow(panel.window)

proc beginModalSheet*(
    app: Application, parentWindow: Window, alert: Alert
): ModalSession =
  if alert.isNil:
    return nil
  alert.prepareForModal(app.modalResponseHandler())
  app.beginModalSheet(parentWindow, alert.window)

proc beginModalSheet*(
    app: Application, parentWindow: Window, panel: OpenPanel
): ModalSession =
  if panel.isNil:
    return nil
  panel.prepareForModal(app.modalResponseHandler())
  app.beginModalSheet(parentWindow, panel.window)

proc beginModalSheet*(
    app: Application, parentWindow: Window, panel: SavePanel
): ModalSession =
  if panel.isNil:
    return nil
  panel.prepareForModal(app.modalResponseHandler())
  app.beginModalSheet(parentWindow, panel.window)

proc runModal*(alert: Alert, app = sharedApplication()): int =
  app.runModal(alert)

proc runModal*(panel: OpenPanel, app = sharedApplication()): int =
  app.runModal(panel)

proc runModal*(panel: SavePanel, app = sharedApplication()): int =
  app.runModal(panel)

proc windowBlockedByModal*(app: Application, window: Window): bool =
  let session = app.modalSession()
  if session.isNil or window.isNil:
    return false
  if window == session.window:
    return false
  case session.mode
  of msmApplicationModal:
    true
  of msmWindowModal:
    window == session.parentWindow

when devControlAvailable:
  proc stopDevControl*(app: Application) =
    ## Closes the development socket and pending client connections.
    app.xDevController.close()
    app.xDevController = nil

  proc startDevControl*(app: Application, options = DevControlOptions()) =
    ## Starts local development control on the application thread.
    if not app.xDevController.isNil:
      raise newException(ValueError, "Development control is already running")
    app.xDevController = newDevController(
      options,
      proc(): seq[Window] =
        app.xWindows,
      proc(window: Window): bool =
        app.windowBlockedByModal(window),
      proc(): Appearance =
        app.effectiveAppearance(),
      proc(appearance: Appearance) =
        app.setAppearance(appearance),
    )

proc runApplicationFrame(app: Application): int =
  checkNativeEventLoop()
  recordTerminalTrace("application-frame-start")
  defer:
    recordTerminalTrace("application-frame-end")
  when defined(macosx) and not defined(ios):
    # Native event polling has its own pool, but queued work, animations and
    # window updates below also create autoreleased Cocoa objects.
    let pool = NSAutoreleasePool.alloc().init()
    defer:
      pool.drain()
  nimkitBackend.acknowledgeNativeEventLoopWake()
  if hasLocalSigilThread():
    discard getCurrentSigilThread().pollAll(NonBlocking)
  if not pollClientSigilThread.isNil:
    pollClientSigilThread()
  recordTerminalTrace("application-signals-end")
  discard drainMainThreadWork()
  if pollNativeMainMenu():
    app.xMainMenu.presentedNatively = app.usesNativeMainMenu()
    app.syncMenuBarPresenters()
  recordTerminalTrace("application-work-end")
  when devControlAvailable:
    app.xDevController.poll()
  let now = getMonoTime()
  discard app.drainAnimationsAt(now)
  recordTerminalTrace("application-animations-end")
  var
    removedWindow = false
    hostWindowCreated = false
    idx = 0
  while idx < app.xWindows.len:
    let window = app.xWindows[idx]
    if window.isNil or window.isClosed:
      if not window.isNil and window.nextResponder() == Responder(app):
        window.clearNextResponder()
      if not window.isNil:
        discard app.xOrderedWindows.removeWindow(window)
        discard app.xHiddenWindows.removeWindow(window)
        app.restoreFocusAfterWindowClosed(window)
      app.xWindows.delete(idx)
      removedWindow = true
    else:
      if window.isVisible:
        let wasNativeReady = window.nativeReady
        if not app.xRenderThreads.isNil:
          window.useRenderThreads(app.xRenderThreads)
        window.pumpNativeWindowFrame()
        if not wasNativeReady and window.nativeReady:
          hostWindowCreated = true
        if not window.isClosed:
          inc result
      inc idx
  app.xRenderThreads.reapFinishedThreads()
  if removedWindow:
    app.updateWindowsMenu()
    when (defined(linux) or defined(bsd)) and not defined(android):
      if not hostWindowCreated and globalMenuRunning() and
          not app.exportsNativeMainMenu():
        app.syncMainMenuPresentation()
  if hostWindowCreated:
    app.syncMainMenuPresentation()

proc prepareApplicationEventLoop(app: Application) =
  when defined(merenda.devControl):
    if app.xDevController.isNil and
        (getEnv("MERENDA_DEV_CONTROL") == "1" or getEnv("MERENDA_DEV_SOCKET").len > 0):
      app.startDevControl(DevControlOptions(socketPath: getEnv("MERENDA_DEV_SOCKET")))
  if app.xAutomaticallyStartsLocalSigilThread and not hasLocalSigilThread():
    startLocalThreadDefault()
  if not clientSigilThreadHook.isNil:
    clientSigilThread = cast[SigilThreadPtr](clientSigilThreadHook(
      app.xAutomaticallyStartsLocalSigilThread
    ))

proc pollApplicationEvents(app: Application) =
  recordTerminalTrace("native-poll-start")
  defer:
    recordTerminalTrace("native-poll-end")
  # Native damage schedules onRender; event activity alone does not dirty views.
  for window in app.xWindows:
    if not window.isNil and window.isVisible and window.nativeReady:
      if hasLocalSigilThread():
        nimkitBackend.installNativeEventLoopWaker(getCurrentSigilThread())
      nimkitBackend.installClientNativeEventLoopWaker(clientSigilThread)
      discard nimkitBackend.pollNativeEvents()
      break

proc nextApplicationWait(app: Application): Duration =
  if hasPendingMainThreadWork():
    return
  let
    now = getMonoTime()
    deadline = app.nextAnimationDeadline(now)
  result =
    if deadline.isSome:
      max(deadline.get() - now, initDuration())
    else:
      Duration.high
  result = min(result, mainThreadTimerDelay(now))
  # The release event can wake us just before the worker finishes cleanup.
  if app.xRenderThreads.hasStoppingThreads():
    result = min(result, initDuration(milliseconds = 16))
  when devControlAvailable:
    if not app.xDevController.isNil:
      result = min(result, initDuration(milliseconds = 20))

proc pumpNativeApplication(app: Application): Duration =
  discard app.runApplicationFrame()
  app.nextApplicationWait()

proc waitForApplicationEvents(app: Application) =
  if hasPendingMainThreadWork():
    return
  recordTerminalTrace("native-wait-start")
  defer:
    recordTerminalTrace("native-wait-end")
  if hasLocalSigilThread():
    nimkitBackend.installNativeEventLoopWaker(getCurrentSigilThread())
  nimkitBackend.installClientNativeEventLoopWaker(clientSigilThread)
  withMainThreadTimerWake(nimkitBackend.wakeNativeEventLoop):
    discard nimkitBackend.waitForNativeEvents(app.nextApplicationWait())

proc runForFrames*(app: Application, frames: Natural): int =
  if frames == 0:
    return 0
  when defined(ios):
    raise
      newException(ValueError, "Use Application.run on iOS. UIKit drives the frames.")
  else:
    app.prepareApplicationEventLoop()
    let wasRunning = app.xRunning
    var keepRunning = wasRunning
    app.xRunning = true
    withApplicationEventLoop(app):
      while app.xRunning:
        app.pollApplicationEvents()
        let activeWindows = app.runApplicationFrame()
        inc result
        if result >= frames.int:
          break
        if activeWindows == 0:
          keepRunning = false
          break
    if app.xRunning:
      app.xRunning = keepRunning

when defined(ios):
  proc withBodySize(appearance: Appearance): Appearance =
    # Recompile var(--font-size) at theme priority so explicit CSS and
    # application font sizes retain their precedence.
    var builder = initThemeBuilder(appearance.theme, sroTheme)
    builder["font.size"] = bodyFontSize()
    initAppearance(builder.finish())

  proc refreshBodySize(view: View) =
    if view.isNil:
      return
    if view.hasAppearance:
      view.appearance = view.appearance.withBodySize()
    for child in view.subviews:
      child.refreshBodySize()

  proc refreshDynamicType(app: Application, window: Window) =
    if not refreshBodyFontSize() or fontSizeOverrideFromEnv().isSome:
      return
    app.xAppearance = app.effectiveAppearance().withBodySize()
    app.propagateAppearance()
    if window.hasAppearance:
      window.setAppearance(window.appearance.withBodySize())
    window.contentView.refreshBodySize()
    app.postApplicationAppearanceNotification()

  proc runUIKitScene(app: Application) =
    let window = app.frontVisibleWindow()
    if window.isNil:
      raise newException(ValueError, "Show a window before starting UIKit")

    # UIKit can reconnect the scene with a new view and Metal layer. The
    # logical window and its controls live for the lifetime of the app.
    proc connect() =
      window.ensureNativeWindow()
      let native = window.nativeWindowOrNil()
      native.eventsHandler.onTick = proc(event: TickEvent) =
        if app.xRunning:
          app.refreshDynamicType(window)
          discard app.runApplicationFrame()
      app.finishLaunching()

    proc sceneChanged(event: UIKitSceneEvent) =
      case event
      of UIKitSceneEvent.willEnterForeground:
        app.refreshDynamicType(window)
        app.willEnterForeground()
      of UIKitSceneEvent.didBecomeActive:
        app.activate()
      of UIKitSceneEvent.willResignActive:
        app.deactivate()
      of UIKitSceneEvent.didEnterBackground:
        # Siwin has paused the display link. Finish the last Metal submission
        # before returning to UIKit, even when the window stays open.
        let renderer = window.rendererOrNil()
        if not renderer.isNil:
          renderer.finishPendingFrames()
        app.didEnterBackground()

    runUIKitApp(connect, sceneChanged)

proc run*(app: Application) =
  app.xApplicationThreadId = getThreadId()
  app.prepareApplicationEventLoop()
  var noVisibleWindows = false
  try:
    if app.usesDedicatedRenderer():
      app.xRenderThreads = WindowRenderThreads()
      for window in app.xWindows:
        if not window.isNil:
          window.useRenderThreads(app.xRenderThreads)

    app.xRunning = true
    when (defined(linux) or defined(bsd)) and not defined(android):
      # A previous run may have stopped with a native window still open.
      if app.exportsNativeMainMenu():
        app.syncMainMenuPresentation()
    when defined(ios):
      app.runUIKitScene()
    else:
      withApplicationEventLoop(app):
        while app.xRunning:
          app.pollApplicationEvents()
          let activeWindows = app.runApplicationFrame()
          if activeWindows == 0:
            noVisibleWindows = true
            app.xRunning = false
          elif app.xRunning:
            app.waitForApplicationEvents()
  finally:
    try:
      for window in app.xWindows:
        if not window.isNil:
          window.useRenderThreads(nil)
          window.useThreadRenderer(nil)
    finally:
      app.xRenderThreads.shutdown()
      app.xRenderThreads = nil
      app.xRunning = false
      app.stopAnimationClock()
      when (defined(linux) or defined(bsd)) and not defined(android):
        if globalMenuRunning():
          Menu(nil).installNativeMainMenu()
          app.xMainMenu.presentedNatively = false
          app.syncMenuBarPresenters()
      when devControlAvailable:
        app.stopDevControl()
      if noVisibleWindows:
        var hasOpenWindows = false
        for window in app.xWindows:
          if not window.isNil and not window.isClosed:
            hasOpenWindows = true
            break
        if not hasOpenWindows:
          app.postApplicationNotification(nkApplicationDidStopWithoutWindows)

proc stop*(app: Application) =
  app.xRunning = false
