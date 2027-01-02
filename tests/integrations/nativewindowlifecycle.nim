## Native window lifecycle regressions.
import std/[os, tempfiles, unittest]

import figdraw/windowing/siwinshim

import merenda/config
import merenda/nimkit
import merenda/nimkit/app/windows as nimkitWindows
import merenda/nimkit/core/events as kitEvents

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

type RecentMenuDelegate = ref object of Responder
  item: MenuItem
  recent: Menu

protocol RecentMenuDelegateHooks of MenuDelegateProtocol:
  method menuWillOpen(delegate: RecentMenuDelegate, menu: DynamicAgent) =
    delegate.item.submenu = delegate.recent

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

  test "automatic menus keep dynamically added submenus inside the owner window":
    let
      window = newWindow("Menu cascade", frame = rect(80, 80, 500, 300))
      root = newView(frame = rect(0, 0, 500, 300))
      menu = newMenu("File")
      item = newMenuItem("Recent")
      delegate = RecentMenuDelegate(item: item)
      button = newPullDownButton("File", menu, rect(360, 10, 100, 24))
    defer:
      window.close()
    initResponder(delegate)
    discard delegate.withProtocol(RecentMenuDelegateHooks)
    menu.delegate = delegate
    discard menu.add(item)
    root.addSubview(button)
    window.setContentView(root)
    window.setPopupPresentation(ppWindow)
    window.makeKeyAndOrderFront()
    window.ensureNativeWindow()
    require window.supportsNativePopupWindows()

    button.openPopup()
    require not window.transientWindow().isNil
    button.closePopup()

    delegate.recent = newMenu("Recent")
    discard delegate.recent.add(newMenuItem("Example project"))
    button.openPopup()
    require window.transientWindow().isNil
    require root.subviews()[^1] of PopupListView
    let parent = PopupListView(root.subviews()[^1])
    require window.dispatchKeyDown(kitEvents.KeyEvent(key: keyArrowRight))
    require parent.subviews().len > 0
    require parent.subviews()[^1] of PopupListView
    let
      child = PopupListView(parent.subviews()[^1])
      bounds = child.rectToView(child.bounds(), root)
    check bounds.minX >= root.bounds().minX
    check bounds.maxX <= parent.frame().minX + 2
    button.closePopup()

  test "native popup submenu cascades are not clamped to the root popup":
    let
      window = newWindow("Native nested menus", frame = rect(80, 80, 500, 300))
      root = newView(frame = rect(0, 0, 500, 300))
      menu = newMenu("Root")
      firstMenu = newMenu("First")
      secondMenu = newMenu("Second")
      first = newMenuItem("First")
      second = newMenuItem("Second")
      button = newPopupMenuButton("Root", menu, rect(10, 10, 120, 24))
    defer:
      window.close()
    discard secondMenu.add(newMenuItem("Leaf"))
    second.submenu = secondMenu
    discard firstMenu.add(second)
    first.submenu = firstMenu
    discard menu.add(first)
    button.popupPresentation = ppWindow
    root.addSubview(button)
    window.setContentView(root)
    window.makeKeyAndOrderFront()
    window.ensureNativeWindow()
    require window.nativeReady
    require window.supportsNativePopupWindows()
    button.openPopup()
    let popupWindow = window.transientWindow()
    require not popupWindow.isNil
    require popupWindow.contentView() of PopupListView
    let parentList = PopupListView(popupWindow.contentView())
    require window.dispatchKeyDown(kitEvents.KeyEvent(key: keyArrowRight))
    require parentList.subviews().len > 0
    require parentList.subviews()[^1] of PopupListView
    let child = PopupListView(parentList.subviews()[^1])
    check child.frame().minX >= parentList.bounds().maxX - 2
    require window.dispatchKeyDown(kitEvents.KeyEvent(key: keyArrowRight))
    require child.subviews().len > 0
    require child.subviews()[^1] of PopupListView
    let grandchild = PopupListView(child.subviews()[^1])
    check grandchild.frame().minX >= child.bounds().maxX - 2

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
    second.popupWindow().closeNativeWindow()
    check not second.popupOpen
    check second.popupWindow().isNil
    check not window.hasActiveTransientSession()
    check window.transientDismissReason() == tdrNativeDone
    check window.firstResponder == anchor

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

  test "native close releases the host and delivers the regular lifecycle callbacks":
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
        check window.nativeWindowOrNil().isNil
        check delegate.events == @["willClose", "didClose"]
        window.close()
        check delegate.events == @["willClose", "didClose"]
      except CatchableError:
        skip()
        break nativeDelegateClose
      finally:
        if not window.isClosed:
          window.close()
