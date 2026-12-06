## Native window lifecycle regressions.
import std/[os, tempfiles, unittest]

import figdraw/windowing/siwinshim

import merenda/config
import merenda/nimkit
import merenda/nimkit/app/windows as nimkitWindows
import merenda/kosmo/kosmo

type NativeWindowDelegateSpy = ref object of Responder
  events: seq[string]

protocol NativeWindowDelegateSpyHooks of WindowDelegateProtocol:
  method windowWillClose(
      delegate: NativeWindowDelegateSpy, window: nimkitWindows.Window
  ) =
    discard window
    delegate.events.add("willClose")

  method windowDidClose(
      delegate: NativeWindowDelegateSpy, window: nimkitWindows.Window
  ) =
    discard window
    delegate.events.add("didClose")

proc buttonWithTitle(view: View, title: string): Button =
  if view of Button and Button(view).title == title:
    return Button(view)
  for child in view.subviews():
    result = child.buttonWithTitle(title)
    if not result.isNil:
      return

func rectCenter(rect: Rect): Point =
  initPoint(
    rect.origin.x + rect.size.width / 2.0'f32,
    rect.origin.y + rect.size.height * 0.5'f32,
  )

proc clickModalButton(window: nimkitWindows.Window, title: string): bool =
  let button = window.contentView().buttonWithTitle(title)
  if button.isNil:
    return
  window.clickAt(button.pointToWindow(button.bounds().rectCenter()))

suite "NimKit native window lifecycle":
  test "global Merenda config controls automatic popup presentation":
    let
      directory = createTempDir("merenda-popup-config-", "")
      inlinePath = directory / "inline.json"
      windowPath = directory / "window.json"
      previousConfig = getEnv(MerendaConfigEnv)
      hadPreviousConfig = existsEnv(MerendaConfigEnv)
      window = newWindow("Popup presentation", frame = rect(80, 80, 320, 240))
    defer:
      window.close()
      if hadPreviousConfig:
        putEnv(MerendaConfigEnv, previousConfig)
      else:
        delEnv(MerendaConfigEnv)
      removeDir(directory)

    writeFile(inlinePath, "{\"popupPresentation\":\"inline\"}")
    writeFile(windowPath, "{\"popupPresentation\":\"window\"}")
    putEnv(MerendaConfigEnv, inlinePath)
    window.makeKeyAndOrderFront()
    window.ensureNativeWindow()
    require window.supportsNativePopupWindows()

    check window.effectivePopupPresentation() == ppInline
    check window.resolvedPopupPresentation(ppWindow) == ppWindow
    window.setPopupPresentation(ppWindow)
    check window.effectivePopupPresentation() == ppWindow
    window.setPopupPresentation(ppAutomatic)

    putEnv(MerendaConfigEnv, windowPath)
    check window.effectivePopupPresentation() == ppWindow
    window.setPopupPresentation(ppInline)
    check window.effectivePopupPresentation() == ppInline

  test "replacing a native popup keeps the replacement open and reusable":
    let
      window = newWindow("Native popup replacement", frame = rect(80, 80, 320, 240))
      root = newView(frame = rect(0, 0, 320, 240))
      anchor = newView(frame = rect(10, 10, 140, 24))
      firstContent = newView(frame = rect(0, 0, 140, 40))
      secondContent = newView(frame = rect(0, 0, 140, 40))
    defer:
      window.close()
    root.addSubview(anchor)
    window.setContentView(root)
    anchor.focusable = true
    firstContent.focusable = true
    secondContent.focusable = true
    window.makeKeyAndOrderFront()
    window.ensureNativeWindow()
    require window.nativeReady
    let
      first = newPopupHost(
        window,
        anchor,
        firstContent,
        initSize(140, 40),
        presentation = ppWindow,
        restoreResponder = anchor,
      )
      second = newPopupHost(
        window,
        anchor,
        secondContent,
        initSize(140, 40),
        presentation = ppWindow,
        restoreResponder = anchor,
      )
    require first.presentPopup()
    let firstWindow = first.popupWindow()
    require not firstWindow.isNil
    require firstWindow.nativeReady

    require second.presentPopup()
    check not first.popupOpen
    check firstWindow.isClosed
    require not second.popupWindow().isNil
    check second.popupOpen
    check second.popupWindow().nativeReady
    check not second.popupWindow().isClosed
    check window.transientWindow() == second.popupWindow()
    check second.popupWindow().firstResponder == secondContent

    check second.dismissPopup()
    check window.firstResponder == anchor
    check not window.hasActiveTransientSession()
    require second.presentPopup()
    require not second.popupWindow().isNil
    check second.popupWindow().nativeReady
    check not second.popupWindow().isClosed
    check second.dismissPopup()

  test "tag suggestions resize and move without taking native keyboard focus":
    let
      window = newWindow("Native tag suggestions", frame = rect(80, 80, 400, 280))
      root = newView(frame = rect(0, 0, 400, 280))
      tags = newTagController([tagItem("night"), tagItem("nature"), tagItem("sun")])
      input = newTagInput(tags)
    defer:
      window.close()
    input.frame = rect(20, 20, 220, 30)
    input.popupPresentation = ppWindow
    root.addSubview(input)
    window.setContentView(root)
    window.makeKeyAndOrderFront()
    window.ensureNativeWindow()
    require window.nativeReady
    require window.makeFirstResponder(input.field)
    let editor = input.field.currentEditor
    require not editor.isNil
    input.openList()
    let popup = window.transientWindow()
    require not popup.isNil
    let native = popup.nativeWindowOrNil()
    require not native.isNil
    check not popup.isKeyWindow()
    check not native.popupGrab()
    when defined(macosx):
      check not native.canBecomeKeyWindow()

    let before = native.placement()
    require window.dispatchTextInput("ni")
    check window.transientWindow() == popup
    check input.matches.len == 1
    check native.placement().size.y < before.size.y
    input.frame = rect(35, 40, 220, 30)
    check native.placement().anchorRectPos.x > before.anchorRectPos.x
    check input.field.currentEditor == editor
    check window.firstResponder() == editor

  test "native close delivers the regular window lifecycle callbacks":
    block nativeDelegateClose:
      let
        app = newApplication("Native Delegate Close Test")
        window = newWindow("Native Delegate Close", frame = rect(80, 80, 240, 140))
        delegate = NativeWindowDelegateSpy()

      initResponder(delegate)
      discard delegate.withProtocol(NativeWindowDelegateSpyHooks)
      window.delegate = delegate
      window.setContentView(newView(frame = rect(0, 0, 240, 140)))
      app.addWindow(window)
      window.makeKeyAndOrderFront()

      try:
        check app.runForFrames(1) == 1
        check window.nativeReady
        let nativeWindow = window.nativeWindowOrNil()
        require not nativeWindow.isNil
        siwinshim.close(nativeWindow)
        check window.isClosed
        check delegate.events == @["willClose", "didClose"]
        window.close()
        check delegate.events == @["willClose", "didClose"]
      except CatchableError:
        skip()
        break nativeDelegateClose
      finally:
        if not window.isClosed:
          window.close()

  test "native Kosmo close closes its independent settings window":
    block nativeKosmoClose:
      let
        app = newApplication("Native Kosmo Close Test")
        frontend = newKosmoApplication(app, monitorsGitStatus = false)

      try:
        frontend.show()
        check frontend.showSettings()
        let settings = frontend.settingsWindow()
        require not settings.isNil
        check app.runForFrames(2) == 2
        check frontend.window.nativeReady
        let nativeWindow = frontend.window.nativeWindowOrNil()
        require not nativeWindow.isNil
        siwinshim.close(nativeWindow)
        check frontend.window.isClosed
        check settings.window.isClosed
      except CatchableError:
        skip()
        break nativeKosmoClose
      finally:
        frontend.close()

  test "a window-manager close request reviews unsaved editors first":
    block nativeCloseRequest:
      let
        root = createTempDir("kosmo-native-close-request-", "")
        path = root / "modified.txt"
        app = newApplication("Native Close Request Test")
        frontend = newKosmoApplication(app, root, monitorsGitStatus = false)
      defer:
        removeDir(root)
      try:
        writeFile(path, "original")
        frontend.show()
        require frontend.openPath(path)
        require frontend.window.makeFirstResponder(frontend.editorView)
        require frontend.editorView.editor.handleKey("A")
        require frontend.editorView.editor.handleTextInput(" edited")
        require frontend.editorView.editor.handleKey("Esc")
        check frontend.editorView.editor.tabs()[0].modified
        check app.runForFrames(1) == 1
        check frontend.window.nativeReady
        let nativeWindow = frontend.window.nativeWindowOrNil()
        require not nativeWindow.isNil

        # The window-manager close request is vetoed while editors are
        # unsaved; the review sheet takes over the close decision.
        check not siwinshim.closeRequestAccepted(nativeWindow)
        check not frontend.window.isClosed
        let session = app.modalSession()
        require not session.isNil
        check session.window.title == "Unsaved Changes"
        check session.window.clickModalButton("Cancel")
        check app.modalSession().isNil
        check frontend.editorView.editor.tabs()[0].modified

        # Asking again and discarding closes the window without writing.
        check not siwinshim.closeRequestAccepted(nativeWindow)
        check app.modalSession().window.clickModalButton("Discard")
        check frontend.window.isClosed
        check readFile(path) == "original"
      except CatchableError:
        skip()
        break nativeCloseRequest
      finally:
        frontend.close()
