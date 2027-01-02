import std/unittest
import merenda/foundation/backrefs
import merenda/nimkit
import ./fixtures/widgetflows

suite "NimKit modal lifetimes":
  test "closing a window releases its active field editor":
    var weakWindow, weakField, weakEditor: BackRef[Responder]
    block:
      let
        app = newApplication("Editing lifetime")
        window = newWindow("Editor")
        field = newTextField("Draft")
      window.setContentView(field)
      app.addWindow(window)
      window.makeKeyAndOrderFront()
      require window.clickView(field)
      weakWindow.target = Responder(window)
      weakField.target = Responder(field)
      weakEditor.target = Responder(window.fieldEditor())
      window.close()
      discard app.runForFrames(1)
    check weakWindow.isNil
    check weakField.isNil
    check weakEditor.isNil

  test "prepared sheet choices reach their callback and editing resumes in the owner":
    var weakOwner, weakUnrelated, weakEditor: BackRef[Responder]
    var weakAlerts, weakAlertWindows, weakAlertContents: array[3, BackRef[Responder]]
    block:
      let
        app = newApplication("Sheet workflow")
        owner = newWindow("Owner", frame = rect(0, 0, 360, 160))
        unrelated = newWindow("Unrelated", frame = rect(0, 0, 360, 160))
        editor = newTextField("Draft", frame = rect(10, 10, 280, 30))
        root = newView()
      weakOwner.target = Responder(owner)
      weakUnrelated.target = Responder(unrelated)
      weakEditor.target = Responder(editor)
      root.addSubview(editor)
      owner.setContentView(root)
      unrelated.setContentView(newTextField("Unchanged"))
      app.addWindow(owner)
      app.addWindow(unrelated)
      owner.makeKeyAndOrderFront()
      require owner.clickView(editor)
      defer:
        owner.close()
        unrelated.close()
        discard app.runForFrames(1)
      var responses: seq[int]
      for index, choice in [1, 0, 1]:
        let alert = newAlert("Unsaved changes", buttons = ["Discard", "Cancel"])
        weakAlerts[index].target = Responder(alert)
        weakAlertWindows[index].target = Responder(alert.window)
        alert.prepareForModal(
          proc(response: int) =
            responses.add response
            app.stopModal(response)
        )
        weakAlertContents[index].target = Responder(alert.contentView)
        # Use the prepared window overload: installing another default handler
        # would drop the caller's completion callback.
        let session = app.beginModalSheet(owner, alert.window)
        require not session.isNil
        let belongsToOwner = session.parentWindow == owner
        check belongsToOwner
        let previousResponses = responses.len
        require alert.window.clickView(alert.buttonViews[choice])
        require responses.len == previousResponses + 1
        check responses[^1] == alert.buttonResponse(choice)
        check session.state == mssStopped
        check session.response == responses[^1]
        app.endModalSession(session)
        alert.window.close()
        check alert.window.isClosed()
        check alert.responseHandler.isNil
        for button in alert.buttonViews:
          check Button(button).target.isNil
        check app.modalSession().isNil
        let ownerIsKey = app.keyWindow() == owner
        check ownerIsKey
        let before = editor.text
        require owner.dispatchTextInput(" resumed")
        check editor.text != before
        check TextField(unrelated.contentView()).text == "Unchanged"
    check weakOwner.isNil
    check weakUnrelated.isNil
    check weakEditor.isNil
    for index in 0 ..< weakAlerts.len:
      check weakAlerts[index].isNil
      check weakAlertWindows[index].isNil
      check weakAlertContents[index].isNil

  test "closing from an alert response releases the callback and button action":
    var weakAlert: BackRef[Responder]
    var weakWindow: BackRef[Responder]
    var weakEditor: BackRef[Responder]

    # Keep the captured alert local to the response callback's scope.
    proc respondAndClose() =
      let alert = newAlert("Complete", buttons = ["Close"])
      weakAlert.target = Responder(alert)
      weakWindow.target = Responder(alert.window)
      var responses: seq[int]
      proc afterClose() =
        responses.add 10

      alert.prepareForModal(
        proc(response: int) =
          responses.add response
          alert.window.close()
          afterClose()
      )

      let button = Button(alert.buttonViews[0])
      require alert.window.clickView(button)
      weakEditor.target = Responder(alert.window.fieldEditor())
      check responses == @[alert.buttonResponse(0), 10]
      check alert.window.isClosed()
      check alert.responseHandler.isNil
      check button.target.isNil

    respondAndClose()
    check weakAlert.isNil
    check weakWindow.isNil
    check weakEditor.isNil

  test "alerts grow to keep their buttons below a tall accessory view":
    let
      alert = newAlert("Log in", "Details", buttons = ["Log in", "Cancel"])
      form = newStackView(laVertical)
      originalHeight = alert.window.frame().size.height
    defer:
      alert.window.close()
    form.alignment = svaFill
    form.spacing = 8
    for index in 0 ..< 3:
      form.addArrangedSubview(newTextField())
    alert.setAccessoryView(form)
    discard alert.contentView()
    alert.window.contentView.layoutSubtreeIfNeeded()
    let window = alert.window.frame()
    check window.size.height > originalHeight
    for button in alert.buttonViews:
      check button.pointToWindow(initPoint(0, button.frame().size.height)).y <=
        window.size.height

  test "closing a modal aborts its running session and repeated ending is harmless":
    let
      app = newApplication("Modal lifetime test")
      parent = newWindow("Parent")
      dialog = newWindow("Dialog")
    app.addWindow(parent)
    parent.makeKeyAndOrderFront()
    defer:
      parent.close()
      dialog.close()
      discard app.runForFrames(1)
    let session = app.beginModalSession(dialog)
    dialog.close()
    check session.state == mssAborted
    check app.modalSession().isNil
    check app.keyWindow() == parent
    # An aborted session returns without entering the native event loop.
    check app.runModalSession(session) == 0
    let another = newWindow("Another dialog")
    defer:
      another.close()
    let active = app.beginModalSession(another)
    app.endModalSession(session)
    check app.modalSession() == active
    check app.keyWindow() == another

  test "closing a lower modal preserves the active dialog and stopped responses":
    let
      app = newApplication("Nested modal test")
      parent = newWindow("Parent")
      first = newWindow("First")
      second = newWindow("Second")
    app.addWindow(parent)
    parent.makeKeyAndOrderFront()
    defer:
      second.close()
      first.close()
      parent.close()
      discard app.runForFrames(1)
    let lower = app.beginModalSession(first)
    let active = app.beginModalSession(second)
    first.close()
    check lower.state == mssAborted
    check app.modalSession() == active
    check app.keyWindow() == second
    check app.mainWindow() == second
    app.stopModal(42)
    second.close()
    check active.state == mssStopped
    check active.response == 42
    check app.modalSession().isNil

  test "closing a window closes its attached child windows":
    var weakParent, weakDialog: BackRef[Responder]
    block:
      let
        app = newApplication("Child window lifetime")
        parent = newWindow("Parent")
        unrelated = newWindow("Unrelated")
        dialog = newWindow("Dialog")
      weakParent.target = Responder(parent)
      weakDialog.target = Responder(dialog)
      app.addWindow(parent)
      app.addWindow(unrelated)
      parent.makeKeyAndOrderFront()
      parent.addChildWindow(dialog)
      parent.close()
      check dialog.isClosed()
      check not unrelated.isClosed()
      unrelated.close()
      discard app.runForFrames(1)
    check weakParent.isNil
    check weakDialog.isNil

  test "closing a child window on its own leaves the parent open":
    let
      app = newApplication("Child detach lifetime")
      parent = newWindow("Parent")
      dialog = newWindow("Dialog")
    app.addWindow(parent)
    parent.makeKeyAndOrderFront()
    parent.addChildWindow(dialog)
    dialog.close()
    check dialog.isClosed()
    check not parent.isClosed()
    parent.close()

  test "adding an owned child window again moves it to the new parent":
    let
      app = newApplication("Child re-parenting")
      first = newWindow("First")
      second = newWindow("Second")
      dialog = newWindow("Dialog")
    app.addWindow(first)
    app.addWindow(second)
    first.addChildWindow(dialog)
    second.addChildWindow(dialog)
    first.close()
    check not dialog.isClosed()
    second.close()
    check dialog.isClosed()

  test "closing the owner window ends a modal session running on its child dialog":
    let
      app = newApplication("Child modal lifetime")
      parent = newWindow("Parent")
      dialog = newWindow("Dialog")
    app.addWindow(parent)
    parent.makeKeyAndOrderFront()
    parent.addChildWindow(dialog)
    let session = app.beginModalSession(dialog)
    require not session.isNil
    parent.close()
    check dialog.isClosed()
    check session.state == mssAborted
    check app.modalSession().isNil
    check app.runModalSession(session) == 0

  test "dismissing a transient session leaves attached child windows open":
    let
      app = newApplication("Child survives transient dismissal")
      parent = newWindow("Parent", frame = rect(0, 0, 240, 140))
      dialog = newWindow("Dialog")
      root = newView(frame = rect(0, 0, 240, 140))
      anchor = newView(frame = rect(8, 8, 120, 24))
    root.addSubview(anchor)
    parent.setContentView(root)
    anchor.focusable = true
    app.addWindow(parent)
    parent.makeKeyAndOrderFront()
    parent.addChildWindow(dialog)
    parent.beginTransientSession(
      owner = Responder(anchor), restoreResponder = Responder(anchor)
    )
    check parent.hasActiveTransientSession()
    check parent.dismissTransientSession(tdrEscape)
    check not parent.hasActiveTransientSession()
    check not dialog.isClosed()
    parent.close()
    check dialog.isClosed()

  test "escape dismisses a transient session started on a child window":
    let
      app = newApplication("Child transient escape")
      parent = newWindow("Parent", frame = rect(0, 0, 240, 140))
      dialog = newWindow("Dialog", frame = rect(0, 0, 240, 140))
      root = newView(frame = rect(0, 0, 240, 140))
      anchor = newView(frame = rect(8, 8, 120, 24))
    root.addSubview(anchor)
    dialog.setContentView(root)
    anchor.focusable = true
    app.addWindow(parent)
    parent.makeKeyAndOrderFront()
    parent.addChildWindow(dialog)
    dialog.beginTransientSession(
      owner = Responder(anchor), restoreResponder = Responder(anchor)
    )
    check dialog.hasActiveTransientSession()
    check dialog.dispatchKeyDown(KeyEvent(key: keyEscape, keyCode: keyEscape.ord))
    check not dialog.hasActiveTransientSession()
    parent.close()
    check dialog.isClosed()

  test "undisplayed dialogs release even with a retained response button":
    var weakAlert: BackRef[Alert]
    var weakOpen: BackRef[OpenPanel]
    var weakSave: BackRef[SavePanel]
    var button: Button
    block:
      let alert = newAlert("Unshown")
      let openPanel = newOpenPanel()
      let savePanel = newSavePanel()
      weakAlert.target = alert
      weakOpen.target = openPanel
      weakSave.target = savePanel
      discard alert.rebuildAlertView()
      discard openPanel.rebuildOpenPanelView()
      discard savePanel.rebuildSavePanelView()
      button = Button(alert.buttonViews[0])
    check weakAlert.isNil
    check weakOpen.isNil
    check weakSave.isNil
    check button.sendAction()

  test "the session keeps a temporary sheet alive until it ends":
    let app = newApplication()
    let owner = newWindow("Owner")
    app.addWindow(owner)
    var weakAlert: BackRef[Alert]
    var session: ModalSession
    block:
      let alert = newAlert("Temporary")
      weakAlert.target = alert
      session = app.beginModalSheet(owner, alert)
    require not weakAlert.isNil
    check Button(weakAlert.target.buttonViews[0]).sendAction()
    check session.state == mssStopped
    app.endModalSession(session)
    check weakAlert.isNil
    session.window.close()
    owner.close()
    discard app.runForFrames(1)
