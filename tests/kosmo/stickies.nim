import std/[os, tempfiles, unittest]

import merenda/nimkit
import merenda/kosmo/kosmo

proc openStickyProject(manager: KosmoWindowManager, folder: string): KosmoApplication =
  result = manager.openProject(folder)
  require not result.isNil
  result.contentView.layoutSubtreeIfNeeded()

suite "Kosmo sticky notes":
  test "notes float over the workspace and persist per folder in the config directory":
    let
      root = createTempDir("kosmo-stickies-", "")
      configPath = root / "config" / "config.json"
      project = root / "project"
      other = root / "other"
    createDir(project)
    createDir(other)
    defer:
      removeDir(root)

    block:
      let manager =
        newKosmoWindowManager(newApplication("Kosmo stickies"), configPath = configPath)
      defer:
        manager.close()
      let frontend = manager.openStickyProject(project)
      let sticky = frontend.newStickyNote()
      require not sticky.isNil
      check frontend.window.firstResponder() == sticky.textView
      sticky.textView.insertTextValue("Remember the milk")
      check sticky.stickyNote.text == "Remember the milk"

      # The header drags the note; the folded-away corner lets clicks through.
      let
        window = frontend.window
        start = sticky.frame()
        header = sticky.pointToWindow(initPoint(StickyFoldSize + 40, 6))
        corner = sticky.pointToWindow(initPoint(3, 3))
      check sticky.hitTestLevel(initPoint(40, 6)) == StickyDrawLevel.int
      check frontend.contentView.hitTest(frontend.contentView.pointFromWindow(header)) ==
        sticky
      check frontend.contentView.hitTest(frontend.contentView.pointFromWindow(corner)) !=
        sticky
      require window.mouseDownAt(header)
      discard window.mouseDraggedAt(initPoint(header.x + 60, header.y + 30))
      discard window.mouseUpAt(initPoint(header.x + 60, header.y + 30))
      check sticky.frame().origin == initPoint(start.origin.x + 60, start.origin.y + 30)
      require frontend.stickyBoard().saveStickies()

      let stored = stickyNotesPath(root / "config" / "stickies", project)
      check fileExists(stored)
      check loadStickyNotes(stored, other).len == 0

    block:
      let manager = newKosmoWindowManager(
        newApplication("Kosmo stickies reopened"), configPath = configPath
      )
      defer:
        manager.close()
      let unrelated = manager.openStickyProject(other)
      check unrelated.stickyBoard().stickyViews().len == 0

      let
        frontend = manager.openStickyProject(project)
        views = frontend.stickyBoard().stickyViews()
      require views.len == 1
      let sticky = views[0]
      check sticky.stickyNote.text == "Remember the milk"
      check sticky.textView.stringValue() == "Remember the milk"

      # The close box deletes the note, and an empty board removes its file.
      let close = sticky.pointToWindow(
        initPoint(sticky.bounds().maxX - 10, StickyHeaderHeight / 2)
      )
      require frontend.window.mouseDownAt(close)
      discard frontend.window.mouseUpAt(close)
      check frontend.stickyBoard().stickyViews().len == 0
      check sticky.superview().isNil
      require frontend.stickyBoard().saveStickies()
      check not fileExists(stickyNotesPath(root / "config" / "stickies", project))

  test "Quick Open creates a focused note with local editing and persistent styles":
    let
      root = createTempDir("kosmo-sticky-edit-", "")
      manager = newKosmoWindowManager(
        newApplication("Sticky editing"), configPath = root / "config.json"
      )
      frontend = manager.openStickyProject(root)
      window = frontend.window
      board = frontend.stickyBoard()
    defer:
      manager.close()
      removeDir(root)
    require frontend.showQuickOpen()
    require window.dispatchTextInput(">new sticky")
    check frontend.quickOpenPanel.resultsView.itemText(0) == "New Sticky Note"
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    require board.stickyViews().len == 1
    let editor = board.stickyViews()[0].textView
    require window.firstResponder() == editor
    template shortcut(code: Key, mods: set[nimkit.KeyModifier] = {}) =
      require window.dispatchKeyDown(
        KeyEvent(key: code, modifiers: shortcutModifiers() + mods)
      )

    require window.dispatchTextInput("café 📝")
    shortcut(keyZ)
    check editor.stringValue == ""
    shortcut(keyZ, {nimkit.kmShift})
    check editor.stringValue == "café 📝"
    shortcut(keyA)
    shortcut(keyB)
    editor.selectedRange = initTextRange(3, 3)
    shortcut(keyI)
    shortcut(keyU)
    shortcut(keyX, {nimkit.kmShift})
    shortcut(keyZ)
    check editor.textStorage().attributesAt(3).textFormats() ==
      {tfBold, tfItalic, tfUnderline}
    shortcut(keyZ, {nimkit.kmShift})
    block:
      let
        pasteboard = generalPasteboard()
        provider = pasteboard.provider
      pasteboard.provider = nil
      defer:
        pasteboard.clearContents()
        pasteboard.provider = provider
      shortcut(keyC)
      editor.setCursor(6)
      shortcut(keyV)
      check editor.stringValue == "café 📝é 📝"
      check editor.textStorage().attributesAt(8).textFormats() ==
        {tfBold, tfItalic, tfUnderline, tfStrikethrough}
      shortcut(keyZ)
      check editor.stringValue == "café 📝"
    require board.saveStickies()
    board.showStickyFolder(root / "other")
    board.showStickyFolder(root)
    require board.stickyViews().len == 1
    let restored = board.stickyViews()[0].textView
    check restored.stringValue == "café 📝"
    check restored.textStorage().attributesAt(2).textFormats() == {tfBold}
    check restored.textStorage().attributesAt(5).textFormats() ==
      {tfBold, tfItalic, tfUnderline, tfStrikethrough}
    check not restored.undoText()
