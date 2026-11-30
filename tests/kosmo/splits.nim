import std/[monotimes, options, os, osproc, strutils, tempfiles, times, unittest]

import figdraw
import sigils/threads

import merenda/nimkit
when defined(merendaNimkitDynlib):
  from merenda/nimkit as monoTextViews import nil
else:
  import merenda/nimkit/text/monotextviews as monoTextViews
import merenda/kosmo/kosmo
import fixtures/ui

type QueuedPaneRefresh = ref object of Agent
  view: KosmoEditorView
  calls: int

proc refreshPane(refresh: QueuedPaneRefresh) {.slot.} =
  inc refresh.calls
  refresh.view.refresh()

proc paneRefreshRequested(refresh: QueuedPaneRefresh) {.signal.}

proc numberedLines(prefix: string, count: Natural): string =
  var lines = newSeqOfCap[string](count)
  for index in 0 ..< count:
    lines.add prefix & " row " & $index
  lines.join("\n")

proc displayedText(view: KosmoEditorView): string =
  monoTextViews.stringValue(MonoTextView(view))

proc signalSubscriptionCount(source: Agent, signal: string): int =
  for _ in source.getSubscriptions(toSigilName(signal)):
    inc result

proc hasPaneOutline(pane: KosmoEditorPane, color: Color, width: float32): bool =
  let
    renders = buildRenders(pane)[DefaultDrawLevel]
    contentSize = pane.contentView.frame().size
  for node in renders.nodes:
    if node.kind == nkRectangle and node.stroke.weight == width and
        node.stroke.fill.kind == flColor and node.stroke.fill.color == color.rgba and
        abs(node.screenBox.w - (contentSize.width - width)) <= 0.01'f32 and
        abs(node.screenBox.h - (contentSize.height - width)) <= 0.01'f32:
      return true

suite "Kosmo":
  test "dragging a document tab to an editor edge creates a split group":
    let
      root = createTempDir("merenda-kosmo-dock-split-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Dock Split Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)

    let
      sourceTabs = frontend.documentTabs
      tabRect = sourceTabs.tabRect(0)
      start = sourceTabs.pointToWindow(
        initPoint(
          tabRect.minX + tabRect.size.width * 0.5'f32,
          tabRect.minY + tabRect.size.height * 0.5'f32,
        )
      )
      drop = frontend.dockView.pointToWindow(
        initPoint(
          frontend.dockView.bounds().maxX - 4.0'f32,
          frontend.dockView.bounds().minY +
            frontend.dockView.bounds().size.height * 0.5'f32,
        )
      )
      bufferCount = frontend.editorView.editor.tabs().len

    check frontend.window.mouseDownAt(start)
    check frontend.window.mouseDraggedAt(drop)
    check frontend.dockView.dropTarget().position == dpRight
    check frontend.window.mouseUpAt(drop)
    frontend.contentView.layoutSubtreeIfNeeded()

    let groups = frontend.editorGroups()
    check groups.len == 2
    let left = groups[0].panel.rectToView(groups[0].panel.bounds(), frontend.dockView)
    let right = groups[1].panel.rectToView(groups[1].panel.bounds(), frontend.dockView)
    check left.maxX <= right.minX
    check groups[0].pane.documentTabs.selectedItem().title == "second.txt"
    check groups[1].pane.documentTabs.selectedItem().title == "first.txt"
    check groups[0].editorView.documentTabs.len == 1
    check groups[1].editorView.documentTabs.len == 1
    check frontend.editorView.editor.tabs().len == bufferCount
    check frontend.window.firstResponder() == Responder(groups[1].editorView)

    let
      paneIndicatorContext = controlStyle(srBox, id = KosmoPaneIndicatorStyleId)
      paneAppearance = groups[1].pane.documentTabs.effectiveAppearance()
      paneOutlineColor = paneAppearance.resolveColor(
        paneIndicatorContext, StyleBorderColor, color(0.0, 0.0, 0.0, 0.0)
      )
      paneOutlineWidth =
        paneAppearance.resolveLength(paneIndicatorContext, StyleBorderWidth, 0.0'f32)
    check not groups[0].pane.hasPaneOutline(paneOutlineColor, paneOutlineWidth)
    check groups[1].pane.hasPaneOutline(paneOutlineColor, paneOutlineWidth)

    let sourceGroupPoint =
      groups[0].editorView.pointToWindow(initPoint(12.0'f32, 12.0'f32))
    check frontend.window.mouseDownAt(sourceGroupPoint)
    check frontend.window.mouseUpAt(sourceGroupPoint)
    check frontend.window.firstResponder() == Responder(groups[0].editorView)
    check groups[0].pane.hasPaneOutline(paneOutlineColor, paneOutlineWidth)
    check not groups[1].pane.hasPaneOutline(paneOutlineColor, paneOutlineWidth)

    check groups[1].editorView.documentTabs.closeTab(
      groups[1].editorView.documentTabs[0]
    )
    check frontend.editorGroups().len == 1
    check frontend.dockView.len == 1
    check frontend.dockView.rootView() == groups[0].panel
    check not (frontend.dockView.rootView() of SplitView)

  test "mouse pane splits preserve unrelated pane width":
    let
      root = createTempDir("merenda-kosmo-dock-split-sizing-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
      thirdPath = root / "third.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    writeFile(thirdPath, "third")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeFile(thirdPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Dock Split Sizing Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)
    check frontend.openPath(thirdPath)

    let
      sourceTabs = frontend.documentTabs
      sourceTabRect = sourceTabs.tabRect(0)
      sourceStart = sourceTabs.pointToWindow(
        initPoint(
          sourceTabRect.minX + sourceTabRect.size.width * 0.5'f32,
          sourceTabRect.minY + sourceTabRect.size.height * 0.5'f32,
        )
      )
      firstDrop = frontend.dockView.pointToWindow(
        initPoint(
          frontend.dockView.bounds().maxX - 4.0'f32,
          frontend.dockView.bounds().minY +
            frontend.dockView.bounds().size.height * 0.5'f32,
        )
      )

    check frontend.window.mouseDownAt(sourceStart)
    check frontend.window.mouseDraggedAt(firstDrop)
    check frontend.window.mouseUpAt(firstDrop)
    frontend.contentView.layoutSubtreeIfNeeded()

    var groups = frontend.editorGroups()
    require groups.len == 2
    let unrelatedWidth = groups[0].panel.frame().size.width
    let
      movingTabs = groups[0].editorView.documentTabs
      movingTabRect = movingTabs.tabRect(0)
      movingStart = movingTabs.pointToWindow(
        initPoint(
          movingTabRect.minX + movingTabRect.size.width * 0.5'f32,
          movingTabRect.minY + movingTabRect.size.height * 0.5'f32,
        )
      )
      targetPanelBounds = groups[1].panel.bounds()
      secondDrop = groups[1].panel.pointToWindow(
        initPoint(
          targetPanelBounds.maxX - 4.0'f32,
          targetPanelBounds.minY + targetPanelBounds.size.height * 0.5'f32,
        )
      )

    check frontend.window.mouseDownAt(movingStart)
    check frontend.window.mouseDraggedAt(secondDrop)
    check frontend.dockView.dropTarget().position == dpRight
    check frontend.window.mouseUpAt(secondDrop)
    frontend.contentView.layoutSubtreeIfNeeded()

    groups = frontend.editorGroups()
    require groups.len == 3
    check abs(groups[0].panel.frame().size.width - unrelatedWidth) <= 0.01'f32
    check abs(groups[1].panel.frame().size.width - groups[2].panel.frame().size.width) <=
      0.01'f32

  test "keyboard pane splits preserve unrelated pane width":
    let frontend =
      newKosmoApplication(newApplication("Kosmo Keyboard Split Sizing Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.window.makeFirstResponder(frontend.editorView)

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyV, keyCode: keyV.ord, modifiers: {})
    )
    frontend.contentView.layoutSubtreeIfNeeded()

    var groups = frontend.editorGroups()
    require groups.len == 2
    let unrelatedWidth = groups[0].panel.frame().size.width

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyV, keyCode: keyV.ord, modifiers: {})
    )
    frontend.contentView.layoutSubtreeIfNeeded()

    groups = frontend.editorGroups()
    require groups.len == 3
    check abs(groups[0].panel.frame().size.width - unrelatedWidth) <= 0.01'f32
    check abs(groups[1].panel.frame().size.width - groups[2].panel.frame().size.width) <=
      0.01'f32

  test "q and x commands close the active tab and its empty split":
    let
      root = createTempDir("merenda-kosmo-command-close-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Command Close Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)

    let
      sourceTabs = frontend.documentTabs
      tabRect = sourceTabs.tabRect(0)
      start = sourceTabs.pointToWindow(
        initPoint(
          tabRect.minX + tabRect.size.width * 0.5'f32,
          tabRect.minY + tabRect.size.height * 0.5'f32,
        )
      )
      drop = frontend.dockView.pointToWindow(
        initPoint(
          frontend.dockView.bounds().maxX - 4.0'f32,
          frontend.dockView.bounds().minY +
            frontend.dockView.bounds().size.height * 0.5'f32,
        )
      )

    check frontend.window.mouseDownAt(start)
    check frontend.window.mouseDraggedAt(drop)
    check frontend.window.mouseUpAt(drop)
    frontend.contentView.layoutSubtreeIfNeeded()

    let groups = frontend.editorGroups()
    check groups.len == 2
    let commandGroupPoint = groups[1].editorView.pointToWindow(initPoint(12, 12))
    check frontend.window.mouseDownAt(commandGroupPoint)
    check not frontend.window.dispatchKeyDown(
      KeyEvent(key: keySemicolon, keyCode: keySemicolon.ord, modifiers: {kmShift})
    )
    check frontend.window.dispatchTextInput(":")
    check frontend.window.dispatchTextInput("q")
    check frontend.window.dispatchKeyDown(
      KeyEvent(text: "\n", key: keyEnter, keyCode: keyEnter.ord)
    )

    check frontend.editorGroups().len == 1
    check frontend.dockView.len == 1
    check not (frontend.dockView.rootView() of SplitView)
    check frontend.editorView.editor.tabs().len == 1
    check frontend.editorView.editor.tabs()[0].title == "second.txt"

    check frontend.openPath(firstPath)
    check frontend.editorView.editor.tabs().len == 2
    check not frontend.window.dispatchKeyDown(
      KeyEvent(key: keySemicolon, keyCode: keySemicolon.ord, modifiers: {kmShift})
    )
    check frontend.window.dispatchTextInput(":")
    check frontend.window.dispatchTextInput("x")
    check frontend.window.dispatchKeyDown(
      KeyEvent(text: "\n", key: keyEnter, keyCode: keyEnter.ord)
    )

    check frontend.editorGroups().len == 1
    check frontend.editorView.editor.tabs().len == 1
    check frontend.editorView.editor.tabs()[0].title == "second.txt"

  test "q closes the Moe config tab and returns to the file tab":
    let
      root = createTempDir("merenda-kosmo-config-close-", "")
      filePath = root / "config-test.txt"
    writeFile(filePath, "config panel host")
    defer:
      removeFile(filePath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Config Close Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(filePath)
    check frontend.window.makeFirstResponder(frontend.editorView)
    let tabIdentifier = frontend.documentTabs.selectedIdentifier
    check frontend.documentTabs.len == 1

    check not frontend.window.dispatchKeyDown(
      KeyEvent(key: keySemicolon, keyCode: keySemicolon.ord, modifiers: {kmShift})
    )
    check frontend.window.dispatchTextInput(":")
    check frontend.window.dispatchTextInput("config")
    check frontend.window.dispatchKeyDown(
      KeyEvent(text: "\n", key: keyEnter, keyCode: keyEnter.ord)
    )
    check frontend.editorView.editor.mode() == KosmoEditorMode.Other
    check frontend.documentTabs.len == 2
    check frontend.documentTabs.selectedIdentifier == KosmoConfigTabIdentifier

    check not frontend.window.dispatchKeyDown(
      KeyEvent(key: keySemicolon, keyCode: keySemicolon.ord, modifiers: {kmShift})
    )
    check frontend.window.dispatchTextInput(":")
    check frontend.window.dispatchTextInput("q")
    check frontend.window.dispatchKeyDown(
      KeyEvent(text: "\n", key: keyEnter, keyCode: keyEnter.ord)
    )

    check frontend.editorView.editor.mode() == KosmoEditorMode.Normal
    check frontend.documentTabs.len == 1
    check frontend.documentTabs.selectedIdentifier == tabIdentifier

  test "queued pane refreshes preserve grids during clicks and keyboard edits":
    let root = createTempDir("merenda-kosmo-pane-reentry-", "")
    let paths = [root / "first.txt", root / "second.txt"]
    let names = ["first", "second"]
    for index, path in paths:
      writeFile(path, numberedLines(names[index], 80))
    defer:
      for path in paths:
        removeFile(path)
      removeDir(root)

    let frontend = newKosmoApplication(
      newApplication("Kosmo Pane Reentry Test"), monitorsGitStatus = false
    )
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    require frontend.openPath(paths[0])
    require frontend.window.makeFirstResponder(frontend.editorView)
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    require frontend.window.dispatchKeyDown(KeyEvent(key: keyV, keyCode: keyV.ord))
    # Consume the split shortcut's suppressed text commit before editing.
    require frontend.window.dispatchTextInput("v")
    frontend.contentView.layoutSubtreeIfNeeded()
    require frontend.openPath(paths[1])
    let groups = frontend.editorGroups()
    require groups.len == 2
    let refresh = QueuedPaneRefresh(view: groups[1].editorView)
    connectQueued(refresh, paneRefreshRequested, refresh, refreshPane)

    # Deliver the other pane's redraw at the old mid-render polling point.
    # Neither its content nor its projection ownership may leak into this grid.
    emit refresh.paneRefreshRequested()
    groups[0].editorView.refresh()
    check "first row 0" in groups[0].editorView.displayedText()
    check "second row" notin groups[0].editorView.displayedText()
    check refresh.calls == 0
    discard getCurrentSigilThread().pollAll(NonBlocking)
    check refresh.calls == 1

    for index, group in groups:
      let other = groups[1 - index]
      refresh.view = other.editorView
      let point = group.editorView.pointToWindow(initPoint(100, 30))
      emit refresh.paneRefreshRequested()
      require frontend.window.mouseDownAt(point)
      require frontend.window.mouseUpAt(point)
      require frontend.window.firstResponder() == Responder(group.editorView)
      check names[index] & " row" in group.editorView.displayedText()
      check names[1 - index] & " row" notin group.editorView.displayedText()
      let selected = group.editorView.editor.captureViewState().bufferId
      require selected.isSome
      let beforeEdit = group.editorView.editor.bufferText(selected.get)
      require beforeEdit.isSome
      discard getCurrentSigilThread().pollAll(NonBlocking)
      let otherBuffer = group.editorView.editor.captureViewState().bufferId
      require otherBuffer.isSome
      require otherBuffer != selected
      let otherBeforeEdit = group.editorView.editor.bufferText(otherBuffer.get)
      emit refresh.paneRefreshRequested()
      require frontend.window.dispatchTextInput("x")
      check group.editorView.editor.captureViewState().bufferId == selected
      check group.editorView.editor.bufferText(selected.get).get.len ==
        beforeEdit.get.len - 1
      check group.editorView.editor.bufferText(otherBuffer.get) == otherBeforeEdit
      check names[index] & " row" in group.editorView.displayedText()
      check names[1 - index] & " row" notin group.editorView.displayedText()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      check names[index] & " row" in group.editorView.displayedText()
      check names[1 - index] & " row" in other.editorView.displayedText()

  test "clicking between editor panes moves the caret without selecting text":
    let frontend = newKosmoApplication(newApplication("Kosmo Pane Click Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    let editor = frontend.editorView.editor
    require editor.handleKey("i")
    require editor.handleTextInput(
      "alpha beta gamma ".repeat(40) & "\nsecond line text"
    )
    require editor.handleKey("Esc")
    frontend.editorView.refresh()
    require frontend.window.makeFirstResponder(frontend.editorView)
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    require frontend.window.dispatchKeyDown(KeyEvent(key: keyV, keyCode: keyV.ord))
    frontend.contentView.layoutSubtreeIfNeeded()
    let groups = frontend.editorGroups()
    require groups.len == 2
    require frontend.dockView.rootView() of SplitView
    let split = SplitView(frontend.dockView.rootView())
    split.setPositionOfDivider(0, split.bounds().size.width * 0.3'f32)
    frontend.contentView.layoutSubtreeIfNeeded()

    var points: array[2, Point]
    for index, group in groups:
      group.editorView.refresh()
      require editor.revealLocation(0, 80)
      group.editorView.refresh()
      let
        cursor = editor.cursor()
        metrics = group.editorView.monoTextMetrics()
      points[index] = group.editorView.pointToWindow(
        initPoint(
          (cursor.column.float32 + 0.5'f32) * metrics.cellWidth,
          (cursor.row.float32 + 0.5'f32) * metrics.lineHeight,
        )
      )

    for interleaveRefresh in [false, true]:
      for _ in 0 ..< 3:
        for index, group in groups:
          require frontend.window.mouseDownAt(points[index])
          if interleaveRefresh:
            groups[1 - index].editorView.refresh()
          require frontend.window.mouseUpAt(points[index])
          group.editorView.refresh()
          check frontend.window.firstResponder() == Responder(group.editorView)
          check editor.mode() == KosmoEditorMode.Normal
          check editor.currentSelection().isNone
          check editor.bufferCursor() == KosmoBufferCursor(line: 0, column: 80)

  test "duplicated buffer panes keep independent selections during repeated refreshes":
    let pasteboard = generalPasteboard()
    var savedClipboard: seq[tuple[kind: string, item: PasteboardItem]]
    for kind in pasteboard.types():
      savedClipboard.add (kind, pasteboard.itemForType(kind))
    defer:
      pasteboard.clearContents()
      for (kind, item) in savedClipboard:
        discard pasteboard.setItem(kind, item)
    let frontend = newKosmoApplication(newApplication("Kosmo Split Selection Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    let editor = frontend.editorView.editor
    require editor.handleKey("i")
    require editor.handleTextInput("alpha beta gamma\nsecond line text\nthird line")
    require editor.handleKey("Esc")
    frontend.editorView.refresh()
    require frontend.window.makeFirstResponder(frontend.editorView)
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    require frontend.window.dispatchKeyDown(KeyEvent(key: keyV, keyCode: keyV.ord))
    frontend.contentView.layoutSubtreeIfNeeded()
    let groups = frontend.editorGroups()
    require groups.len == 2
    check groups[0].pane.documentTabs.selectedIdentifier ==
      groups[1].pane.documentTabs.selectedIdentifier

    groups[0].editorView.refresh()
    require editor.revealLocation(0, 1)
    require editor.handleKey("v")
    require editor.handleKey("l")
    groups[0].editorView.refresh()
    let
      firstSelection = editor.currentSelection()
      firstCursor = editor.bufferCursor()
      firstText = editor.selectedText()
    require firstSelection.isSome

    groups[1].editorView.refresh()
    check editor.currentSelection().isNone
    check editor.bufferCursor() != firstCursor
    require editor.revealLocation(1, 2)
    require editor.handleKey("v")
    require editor.handleKey("l")
    groups[1].editorView.refresh()
    let
      secondSelection = editor.currentSelection()
      secondCursor = editor.bufferCursor()
      secondText = editor.selectedText()
    require secondSelection.isSome

    for _ in 0 .. 4:
      groups[0].editorView.refresh()
      check editor.currentSelection() == firstSelection
      check editor.bufferCursor() == firstCursor
      check editor.selectedText() == firstText
      groups[1].editorView.refresh()
      check editor.currentSelection() == secondSelection
      check editor.bufferCursor() == secondCursor
      check editor.selectedText() == secondText

    require groups[0].editorView.tryToPerform(actionSelector(KosmoCopyAction))
    check generalPasteboard().plainText() == firstText

    groups[0].editorView.refresh()
    require editor.handleKey("Esc")
    require editor.revealLocation(0, 1)
    groups[0].editorView.refresh()
    let
      startCursor = editor.cursor()
      metrics = groups[0].editorView.monoTextMetrics()
      startPoint = groups[0].editorView.pointToWindow(
        initPoint(
          (startCursor.column.float32 + 0.5'f32) * metrics.cellWidth,
          (startCursor.row.float32 + 0.5'f32) * metrics.lineHeight,
        )
      )
    require editor.revealLocation(1, 4)
    groups[0].editorView.refresh()
    let
      finishCursor = editor.cursor()
      finishPoint = groups[0].editorView.pointToWindow(
        initPoint(
          (finishCursor.column.float32 + 0.5'f32) * metrics.cellWidth,
          (finishCursor.row.float32 + 0.5'f32) * metrics.lineHeight,
        )
      )
    require frontend.window.mouseDownAt(startPoint)
    groups[1].editorView.refresh()
    require frontend.window.mouseDraggedAt(finishPoint)
    groups[1].editorView.refresh()
    require frontend.window.mouseUpAt(finishPoint)
    groups[0].editorView.refresh()
    let draggedSelection = editor.currentSelection()
    require draggedSelection.isSome
    check draggedSelection.get.anchor == KosmoBufferCursor(line: 0, column: 1)
    check draggedSelection.get.focus == KosmoBufferCursor(line: 1, column: 4)
    groups[1].editorView.refresh()
    check editor.currentSelection() == secondSelection

  test "split editor groups keep independent cursor scroll and motion state":
    let
      root = createTempDir("merenda-kosmo-split-state-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, numberedLines("first", 80))
    writeFile(secondPath, numberedLines("second", 80))
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Split State Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)

    let
      sourceTabs = frontend.documentTabs
      tabRect = sourceTabs.tabRect(0)
      start = sourceTabs.pointToWindow(
        initPoint(
          tabRect.minX + tabRect.size.width * 0.5'f32,
          tabRect.minY + tabRect.size.height * 0.5'f32,
        )
      )
      drop = frontend.dockView.pointToWindow(
        initPoint(
          frontend.dockView.bounds().maxX - 4.0'f32,
          frontend.dockView.bounds().minY +
            frontend.dockView.bounds().size.height * 0.5'f32,
        )
      )

    check frontend.window.mouseDownAt(start)
    check frontend.window.mouseDraggedAt(drop)
    check frontend.window.mouseUpAt(drop)
    frontend.contentView.layoutSubtreeIfNeeded()

    let groups = frontend.editorGroups()
    check groups.len == 2
    check groups[0].editorView.documentTabs.models()[0].title == "second.txt"
    check groups[1].editorView.documentTabs.models()[0].title == "first.txt"

    groups[0].editorView.refresh()
    check groups[0].editorView.keyDown(
      KeyEvent(text: "j", key: keyJ, keyCode: keyJ.ord)
    )
    let firstCursor = frontend.editorView.editor.cursor()
    groups[1].editorView.refresh()
    check groups[1].editorView.keyDown(
      KeyEvent(text: "j", key: keyJ, keyCode: keyJ.ord)
    )
    check groups[1].editorView.keyDown(
      KeyEvent(text: "j", key: keyJ, keyCode: keyJ.ord)
    )
    groups[0].editorView.refresh()
    check frontend.editorView.editor.cursor() == firstCursor

    let scroll = groups[0].editorView.scrollBy(-8.0'f32, row = 2, column = 2)
    check scroll.appliedRows == 8
    let firstScrolledGrid = groups[0].editorView.displayedText()
    check "second row 8" in firstScrolledGrid

    groups[1].editorView.refresh()
    groups[0].editorView.refresh()
    check groups[0].editorView.displayedText() == firstScrolledGrid

    let secondScroll = groups[1].editorView.scrollBy(-3.0'f32, row = 2, column = 2)
    check secondScroll.appliedRows == 3
    let secondScrolledGrid = groups[1].editorView.displayedText()
    check "first row 3" in secondScrolledGrid

    groups[0].editorView.refresh()
    check groups[0].editorView.displayedText() == firstScrolledGrid
    groups[1].editorView.refresh()
    check groups[1].editorView.displayedText() == secondScrolledGrid

    let secondFocusPoint = groups[1].editorView.pointToWindow(initPoint(12, 12))
    check frontend.window.mouseDownAt(secondFocusPoint)
    check "first.txt" in frontend.statusLabel.text
    groups[0].editorView.refresh()
    check "first.txt" in frontend.statusLabel.text
    let firstFocusPoint = groups[0].editorView.pointToWindow(initPoint(12, 12))
    check frontend.window.mouseDownAt(firstFocusPoint)
    check "second.txt" in frontend.statusLabel.text
    groups[1].editorView.refresh()
    check "second.txt" in frontend.statusLabel.text

    let inactiveGridBeforeCommand = groups[1].editorView.displayedText()
    check not frontend.window.dispatchKeyDown(
      KeyEvent(key: keySemicolon, keyCode: keySemicolon.ord, modifiers: {kmShift})
    )
    check frontend.window.dispatchTextInput(":")
    check frontend.window.dispatchTextInput("set")
    check not groups[0].pane.commandBar.hidden()
    check groups[1].pane.commandBar.hidden()
    check frontend.window.mouseDownAt(secondFocusPoint)
    check groups[0].pane.commandBar.hidden()
    check groups[1].pane.commandBar.hidden()
    check not frontend.editorView.editor.commandLine().visible
    check groups[1].editorView.displayedText() == inactiveGridBeforeCommand

    groups[0].editorView.refresh()
    let firstCursorBeforePageMotion = frontend.editorView.editor.cursor()
    groups[1].editorView.refresh()
    check groups[1].editorView.keyDown(
      KeyEvent(text: "f", key: keyF, keyCode: keyF.ord, modifiers: {kmControl})
    )
    groups[0].editorView.refresh()
    check frontend.editorView.editor.cursor() == firstCursorBeforePageMotion

    groups[1].editorView.refresh()
    check groups[1].editorView.keyDown(
      KeyEvent(text: "b", key: keyB, keyCode: keyB.ord, modifiers: {kmControl})
    )
    groups[0].editorView.refresh()
    check frontend.editorView.editor.cursor() == firstCursorBeforePageMotion

    let inactiveGridBeforeCompletion = groups[0].editorView.displayedText()
    let
      metrics = groups[1].editorView.monoTextMetrics()
      focusPoint = groups[1].editorView.pointToWindow(
        initPoint(metrics.cellWidth * 12.0'f32, metrics.lineHeight * 2.0'f32)
      )
    check frontend.window.mouseDownAt(focusPoint)
    check groups[1].editorView.keyDown(
      KeyEvent(text: "a", key: keyA, keyCode: keyA.ord)
    )
    check groups[1].editorView.keyDown(
      KeyEvent(text: " ", key: keySpace, keyCode: keySpace.ord)
    )
    check groups[1].editorView.keyDown(
      KeyEvent(text: "f", key: keyF, keyCode: keyF.ord)
    )
    check groups[1].editorView.keyDown(
      KeyEvent(text: "p", key: keyP, keyCode: keyP.ord, modifiers: {kmControl})
    )
    check frontend.editorView.editor.completionPopupVisible()
    let popupMenu = groups[1].editorView.editor.popupMenu()
    check popupMenu.isSome
    if popupMenu.isSome:
      check popupMenu.get.kind == KosmoPopupMenuKind.Completion
      check popupMenu.get.items.len > 0
    var popupListVisible = false
    for subview in groups[1].pane.subviews():
      if subview of PopupListView:
        let popupList = PopupListView(subview)
        popupListVisible = not popupList.hidden() and popupList.itemCount() > 0
        break
    check popupListVisible
    groups[0].editorView.refresh()
    check groups[0].editorView.displayedText() == inactiveGridBeforeCompletion

  test "dragging a document tab outside every workspace creates a window":
    let
      root = createTempDir("merenda-kosmo-dock-window-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Dock Window Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)

    let
      sourceTabs = frontend.documentTabs
      tabRect = sourceTabs.tabRect(0)
      start = sourceTabs.pointToWindow(
        initPoint(
          tabRect.minX + tabRect.size.width * 0.5'f32,
          tabRect.minY + tabRect.size.height * 0.5'f32,
        )
      )
      drop = initPoint(
        frontend.window.frame().size.width + 180.0'f32,
        frontend.window.frame().size.height + 180.0'f32,
      )

    check frontend.window.mouseDownAt(start)
    check frontend.window.mouseDraggedAt(drop)
    check frontend.window.mouseUpAt(drop)
    check frontend.editorGroups().len == 2
    check frontend.detachedEditorWindows().len == 1
    let detachedWindow = frontend.detachedEditorWindows()[0]
    check detachedWindow.contentView() != nil
    check frontend.editorView.editor.tabs().len == 2
    let
      primaryChoiceView =
        frontend.contentView.viewWithIdentifier(KosmoKeyModeSelectorIdentifier)
      detachedChoiceView =
        detachedWindow.contentView().viewWithIdentifier(KosmoKeyModeSelectorIdentifier)
    require primaryChoiceView of PopupMenuButton
    require detachedChoiceView of PopupMenuButton
    let
      primaryChoice = PopupMenuButton(primaryChoiceView)
      detachedChoice = PopupMenuButton(detachedChoiceView)
    require primaryChoice.menu()[1].perform(frontend.editorView)
    check detachedChoice.title == "normal"
    check frontend.forceInputMode()
    require detachedChoice.menu()[0].perform(frontend.editorView)
    check primaryChoice.title == "moe (vim)"
    check not frontend.forceInputMode()

    let terminal = newKosmoTerminalView()
    defer:
      terminal.close()
    frontend.application.addWindow(frontend.window)
    frontend.application.activateWindow(detachedWindow)
    let detachedGroup = frontend.editorGroups()[1]
    require detachedWindow.makeFirstResponder(detachedGroup.editorView)
    require frontend.openDocument(
      newKosmoPaneDocument("detached-terminal", "Terminal", terminal)
    )
    require frontend.newEditorTab()
    frontend.application.activateWindow(frontend.window)
    require frontend.window.makeFirstResponder(frontend.editorView)
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyJ, keyCode: keyJ.ord, modifiers: shortcutModifiers())
    )
    check frontend.application.keyWindow() == detachedWindow
    check detachedWindow.firstResponder() == Responder(terminal)
    check detachedGroup.pane.contentView == View(terminal)
    check frontend.editorGroups().len == 2

  test "native tab bar sits above the editor grid":
    let frontend = newKosmoApplication(newApplication("Kosmo Tabs Layout Test"))
    defer:
      frontend.close()
    frontend.contentView.frame = rect(0, 0, 640, 480)
    frontend.contentView.layoutSubtreeIfNeeded()

    frontend.documentTabs.checkVisibleIn(frontend.editorPane)
    frontend.editorView.checkVisibleIn(frontend.editorPane)
    check frontend.documentTabs.frame().maxY <= frontend.editorView.frame().minY
    check abs(frontend.editorView.frame().maxY - frontend.editorPane.bounds().maxY) < 1

  test "settled editor refresh does not re-dirty its containing layout":
    let
      root = createTempDir("kosmo-layout-", "")
      app = newApplication("Kosmo Layout Test")
      frontend = newKosmoApplication(app, root, monitorsGitStatus = false)
    defer:
      frontend.close()
      removeDir(root)

    frontend.contentView.frame = rect(0, 0, 640, 480)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    var cleanFrames = 0
    while getMonoTime() < deadline and cleanFrames < 2:
      discard app.runForFrames(1)
      frontend.contentView.layoutSubtreeIfNeeded()
      if not frontend.contentView.needsLayout() and
          not frontend.contentView.contentView().needsLayout():
        inc cleanFrames
      else:
        cleanFrames = 0
      sleep(1)

    check cleanFrames == 2
    check not frontend.contentView.needsLayout()
    check not frontend.contentView.contentView().needsLayout()
