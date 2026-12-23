## Native dialogs and context menus must preserve document window stacking order.
when defined(macosx):
  import std/[monotimes, os, times, unittest]

  import darwin/app_kit/[nsapplication, nswindow]
  import darwin/foundation/nsarray
  import darwin/objc/runtime
  from figdraw/windowing/siwinshim import WindowCocoa, nativeWindowHandle

  import merenda/nimkit
  import merenda/nimkit/app/backgroundpresentation
  import merenda/nimkit/app/windows as nimkitWindows

  proc orderedWindows(app: NSApplication): NSArray[NSWindow] {.objc: "orderedWindows".}
  proc isActive(app: NSApplication): BOOL {.objc: "isActive".}
  proc isVisible(window: NSWindow): BOOL {.objc: "isVisible".}

  proc cocoaWindow(window: nimkitWindows.Window): NSWindow =
    cast[NSWindow](WindowCocoa(window.nativeWindowOrNil()).nativeWindowHandle())

  proc nativeDocumentOrder(windows: openArray[nimkitWindows.Window]): seq[int] =
    for native in NSApplication.sharedApplication().orderedWindows():
      for index, window in windows:
        if native == window.cocoaWindow():
          result.add index

  proc windowIndex(
      windows: openArray[nimkitWindows.Window], window: nimkitWindows.Window
  ): int =
    for index, candidate in windows:
      if candidate == window:
        return index
    -1

  proc waitForNativeFront(
      app: Application, windows: openArray[nimkitWindows.Window], frontIndex: int
  ): bool =
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while getMonoTime() < deadline:
      # A CI desktop may give keyboard focus to another application. Force
      # our requested document order before checking modal restacking.
      windows[frontIndex].cocoaWindow().orderFrontRegardless()
      discard app.runForFrames(1)
      let order = nativeDocumentOrder(windows)
      if order.len == windows.len and order[0] == frontIndex:
        return true
      sleep(1)

  proc buttonWithTitle(view: View, title: string): Button =
    if view of Button and Button(view).title == title:
      return Button(view)
    for child in view.subviews():
      result = child.buttonWithTitle(title)
      if not result.isNil:
        return

  suite "NimKit native window activation":
    test "background tests keep web links out of the system browser":
      let
        app = newApplication("Background Link Test")
        workspace = app.workspace()
        background = backgroundPresentation()
      require workspace.supports(wfOpenUrls) == (not background)
      if background:
        let response = workspace.openUrl("https://example.com")
        check not response.handled
        check not response.succeeded

    test "background presentation shows windows without activating the application":
      if not backgroundPresentation():
        skip()
      else:
        let app = newApplication("Background Presentation Test")
        var windows: seq[nimkitWindows.Window]
        defer:
          for window in windows:
            window.close()
        for index in 0 ..< 2:
          let window = newWindow("Background " & $index, frame = rect(80, 80, 200, 120))
          windows.add window
          window.setContentView(newLabel("Background " & $index))
          app.addWindow(window)
          window.makeKeyAndOrderFront()
          window.ensureNativeWindow()
          require window.nativeReady
          # A second request raises a window that is already on screen.
          window.makeKeyAndOrderFront()
        # Activation arrives as an event, so give the window server time to send it.
        let deadline = getMonoTime() + initDuration(milliseconds = 500)
        var activated = false
        while getMonoTime() < deadline and not activated:
          discard app.runForFrames(1)
          activated = NSApplication.sharedApplication().isActive()
          sleep(5)
        check not activated
        for window in windows:
          check window.cocoaWindow().isVisible()
        check app.keyWindow() == windows[^1]

    test "modal dialogs preserve their owner's document window order":
      let app = newApplication("Native Modal Activation Test")
      var windows: seq[nimkitWindows.Window]
      defer:
        for window in windows:
          window.close()
      for index in 0 ..< 3:
        let window = newWindow("Document " & $index, frame = rect(80, 80, 360, 240))
        windows.add window
        window.setContentView(newLabel("Document " & $index))
        app.addWindow(window)
        window.makeKeyAndOrderFront()
        window.ensureNativeWindow()
        require window.nativeReady

      for ownerIndex in [0, 2, 1]:
        let owner = windows[ownerIndex]
        owner.makeKeyAndOrderFront()
        owner.cocoaWindow().makeKeyAndOrderFront(cast[ID](nil))
        require app.waitForNativeFront(windows, ownerIndex)
        let before = nativeDocumentOrder(windows)
        for response in ["Cancel", "Discard"]:
          let alert = newAlert("Unsaved Changes", buttons = ["Discard", "Cancel"])
          defer:
            alert.window.close()
          let keyBefore = app.keyWindow()
          let session = app.beginModalSheet(owner, alert)
          require not session.isNil
          let confirmationBelongsToOwner = session.parentWindow == owner
          check confirmationBelongsToOwner
          check session.mode == msmWindowModal
          session.window.ensureNativeWindow()
          require session.window.nativeReady
          check nativeDocumentOrder(windows) == before
          let confirmationIsKey = app.keyWindow() == session.window
          check confirmationIsKey
          let button = session.window.contentView().buttonWithTitle(response)
          require not button.isNil
          session.window.contentView().layoutSubtreeIfNeeded()
          let bounds = button.bounds()
          check session.window.clickAt(
            button.pointToWindow(
              initPoint(
                bounds.origin.x + bounds.size.width / 2,
                bounds.origin.y + bounds.size.height / 2,
              )
            )
          )
          check session.state == mssStopped
          app.endModalSession(session)
          alert.window.close()
          check app.modalSession().isNil
          let ownerIsKey = app.keyWindow() == owner
          checkpoint "owner=" & $ownerIndex & " pre-session key=" &
            $windowIndex(windows, keyBefore) & " previous key=" &
            $windowIndex(windows, session.previousKeyWindow) & " restored key=" &
            $windowIndex(windows, app.keyWindow()) & " response=" & response
          check ownerIsKey
          check nativeDocumentOrder(windows) == before
          check not owner.isClosed
