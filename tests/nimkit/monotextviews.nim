import std/[strutils, unicode, unittest]

import figdraw
import pkg/bumpy
import sigils/core

import merenda/nimkit

type MonoTextAccessibilitySpy = ref object of Agent
  notifications: seq[AccessibilityNotification]

proc rememberAccessibilityNotification(
    spy: MonoTextAccessibilitySpy, notification: AccessibilityNotification
) {.slot.} =
  spy.notifications.add notification

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add $node.textLayout.displayRune(glyphIndex)

proc clickView(window: Window, view: View): bool =
  let bounds = view.bounds()
  window.clickAt(
    view.pointToWindow(initPoint(bounds.size.width / 2.0, bounds.size.height / 2.0))
  )

suite "nimkit mono text views":
  test "monospace font follows the theme until explicitly overridden":
    var builder = initThemeBuilder(initTheme())
    builder.setFontName(frMonospace, "Ubuntu.ttf")
    let view = newMonoTextViewer("theme font")
    view.appearance = initAppearance(builder.finish())

    check view.fontName == "Ubuntu.ttf"
    view.fontName = DefaultMonoFontName
    check view.fontName == DefaultMonoFontName
    view.fontName = ""
    check view.fontName == "Ubuntu.ttf"

  test "plain text API stores lines and exposes grid cells":
    let view = newMonoTextViewer("alpha\nbeta")

    check view.lineCount == 2
    check view.lines == @["alpha", "beta"]
    check view.stringValue == "alpha\nbeta"
    check view.maxColumnCount == 5
    check view.cellAt(1, 1).text == "e"

    view.setGridSize(3, 4)
    check view.lineCount == 3
    check view.maxColumnCount == 4
    view.replaceCells(
      1,
      1,
      [
        styledMonoTextCell("X", color(0.9, 0.1, 0.1)),
        styledMonoTextCell("Y", color(0.9, 0.1, 0.1)),
      ],
    )
    check view.cellAt(1, 1).text == "X"
    check view.cellAt(1, 2).foregroundColor == color(0.9, 0.1, 0.1)

  test "bulk grid replacement coalesces updates and skips unchanged grids":
    let
      root = newView(frame = rect(0, 0, 240, 120))
      view = newMonoTextViewer(frame = rect(0, 0, 240, 120))
      spy = MonoTextAccessibilitySpy()
    var cells = [
      initMonoTextCell("A"),
      initMonoTextCell("B"),
      initMonoTextCell("C"),
      initMonoTextCell("D"),
      initMonoTextCell("E"),
      initMonoTextCell("F"),
    ]
    let provider: MonoTextRowProvider = proc(
        row: int, builder: var MonoTextRowBuilder
    ) =
      for column in 0 ..< 3:
        builder.addCell(cells[row * 3 + column])

    root.addSubview(view)
    root.layoutSubtreeIfNeeded()
    view.connect(
      accessibilityNotificationPosted, spy, rememberAccessibilityNotification
    )
    view.replaceGrid(2, 3, provider)
    root.layoutSubtreeIfNeeded()

    check view.lineCount == 2
    check view.maxColumnCount == 3
    check view.stringValue == "ABC\nDEF"
    check spy.notifications == @[anValueChanged]
    check not root.needsLayout()

    root.clearNeedsDisplayTree()
    cells[0] = initMonoTextCell("G")
    view.replaceGrid(2, 3, provider)
    check view.stringValue == "GBC\nDEF"
    check spy.notifications == @[anValueChanged, anValueChanged]
    check view.needsDisplay()
    check not root.needsLayout()

    expect ValueError:
      view.replaceGrid(2, 3) do(row: int, builder: var MonoTextRowBuilder):
        if row == 0:
          builder.addCell(cells[0])
    check view.stringValue == "GBC\nDEF"
    check spy.notifications == @[anValueChanged, anValueChanged]

    root.clearNeedsDisplayTree()
    view.replaceGrid(2, 3, provider)
    check not view.needsDisplay()
    view.replaceGrid(2, 3, provider)
    check spy.notifications == @[anValueChanged, anValueChanged]
    check not root.needsLayout()
    check not view.needsLayout()

  test "streamed rows retain multi-rune cells and skip unchanged content":
    let
      root = newView(frame = rect(0, 0, 240, 120))
      view = newMonoTextViewer(frame = rect(0, 0, 240, 120))
      accent = initMonoTextCell("e\xcc\x81", traits = {mttBold})
      wide = initMonoTextCell("\xe6\x97\xa5")
      continuation = initMonoTextCell(" ")
    root.addSubview(view)
    root.layoutSubtreeIfNeeded()

    let provider: MonoTextRowProvider = proc(
        row: int, builder: var MonoTextRowBuilder
    ) =
      if row == 0:
        builder.addCell(
          accent.text,
          MonoTextCellStyle(foregroundColor: accent.foregroundColor, traits: {mttBold}),
        )
        builder.addCell(wide)
        builder.addCell(continuation)
      else:
        builder.addCell(initMonoTextCell("A"))
        builder.addCell(initMonoTextCell("B"))
        builder.addCell(initMonoTextCell("C"))

    view.replaceGrid(2, 3, provider)
    check view.cellAt(0, 0) == accent
    check view.cellAt(0, 1) == wide
    check view.cellAt(0, 2) == continuation
    check view.columnCount(0) == 3
    check view.stringValue() == "e\xcc\x81\xe6\x97\xa5 \nABC"
    check view.lineRange(0).length == 4

    root.clearNeedsDisplayTree()
    view.replaceGrid(2, 3, provider)
    check not view.needsDisplay()

    let changedProvider: MonoTextRowProvider = proc(
        row: int, builder: var MonoTextRowBuilder
    ) =
      if row == 0:
        builder.addCell(initMonoTextCell("A"))
        builder.addCell(initMonoTextCell("B"))
        builder.addCell(initMonoTextCell("C"))
      else:
        builder.addCell(initMonoTextCell("D"))
        builder.addCell(initMonoTextCell("E"))
        builder.addCell(initMonoTextCell("F"))
    view.replaceGrid(2, 3, changedProvider, rowOffset = 1)
    check view.stringValue() == "ABC\nDEF"
    view.replaceGrid(2, 3, changedProvider, rowOffset = low(int))
    check view.stringValue() == "ABC\nDEF"

    expect ValueError:
      view.replaceGrid(2, 3) do(row: int, builder: var MonoTextRowBuilder):
        builder.addCell(initMonoTextCell("X"))

  test "whole-row grid scrolling replaces only newly exposed rows":
    let
      root = newView(frame = rect(0, 0, 240, 120))
      view = newMonoTextViewer(frame = rect(0, 0, 240, 120))
      spy = MonoTextAccessibilitySpy()
    let initialRows = ["ABC", "DEF", "GHI", "JKL"]
    view.replaceGrid(4, 3) do(row: int, builder: var MonoTextRowBuilder):
      for cell in initialRows[row]:
        builder.addCell($cell, initMonoTextCellStyle())
    root.addSubview(view)
    root.layoutSubtreeIfNeeded()
    view.connect(
      accessibilityNotificationPosted, spy, rememberAccessibilityNotification
    )

    view.scrollGridRows(1) do(row: int, builder: var MonoTextRowBuilder):
      for cell in "MNO":
        builder.addCell($cell, initMonoTextCellStyle())
    check view.stringValue() == "DEF\nGHI\nJKL\nMNO"
    check spy.notifications == @[anValueChanged]
    check view.needsDisplay()
    check not root.needsLayout()

    let replacementRows = ["PQR", "STU"]
    view.scrollGridRows(-2) do(row: int, builder: var MonoTextRowBuilder):
      for cell in replacementRows[row]:
        builder.addCell($cell, initMonoTextCellStyle())
    check view.stringValue() == "PQR\nSTU\nDEF\nGHI"
    check spy.notifications == @[anValueChanged, anValueChanged]

    expect ValueError:
      view.scrollGridRows(1) do(row: int, builder: var MonoTextRowBuilder):
        builder.addCell("X", initMonoTextCellStyle())
    check view.stringValue() == "PQR\nSTU\nDEF\nGHI"

  test "shifted grid rows keep their glyph style and follow their new position":
    let
      view = newMonoTextViewer("A\nB\nC", frame = rect(0, 0, 240, 120))
      initialColor = color(0.8, 0.2, 0.4)
      editedColor = color(0.2, 0.4, 0.8)
    view.setCell(1, 0, styledMonoTextCell("B", initialColor))

    proc renderedB(): Fig =
      for node in view.buildRenders()[DefaultDrawLevel].nodes:
        if node.kind == nkText and node.renderedText() == "B":
          return node
      raise newException(AssertionDefect, "expected the grid to render B")

    let before = renderedB()
    view.scrollGridRows(1) do(row: int, builder: var MonoTextRowBuilder):
      builder.addCell(initMonoTextCell("D"))
    let shifted = renderedB()
    check shifted.screenBox.y < before.screenBox.y
    check shifted.textLayout.spanColors == @[fill(initialColor.rgba)]

    view.setCell(0, 0, styledMonoTextCell("B", editedColor))
    check renderedB().textLayout.spanColors == @[fill(editedColor.rgba)]

  test "grid offset translates cell geometry without changing the view frame":
    let view = newMonoTextViewer("first\nsecond", frame = rect(0, 0, 240, 120))
    view.padding = 0.0'f32
    let
      metrics = view.monoTextMetrics()
      originalFrame = view.frame()
      offset = initPoint(4.0'f32, -metrics.lineHeight / 2.0'f32)

    view.gridOffset = offset

    check view.gridOffset == offset
    check view.frame() == originalFrame
    check view.lineBounds(0).origin == offset
    check view.rowColumnAtPoint(initPoint(4.0'f32, metrics.lineHeight * 0.75'f32)).row ==
      1

  test "editor handles cursor movement insertion and deletion":
    let
      window = newWindow("Mono editor", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      editor = newMonoTextEditor("abc\ndef", frame = rect(0, 0, 200, 90))

    root.addSubview(editor)
    window.setContentView(root)
    check window.makeFirstResponder(editor)

    editor.setCursorPosition(0, 1)
    check window.dispatchKeyDown(KeyEvent(text: "Z", key: keyZ))
    check editor.stringValue == "aZbc\ndef"
    check editor.cursorRow == 0
    check editor.cursorColumn == 2

    check window.dispatchKeyDown(KeyEvent(key: keyEnter))
    check editor.lines == @["aZ", "bc", "def"]
    check editor.cursorRow == 1
    check editor.cursorColumn == 0

    check window.dispatchKeyDown(KeyEvent(key: keyBackspace))
    check editor.lines == @["aZbc", "def"]
    check editor.cursorRow == 0
    check editor.cursorColumn == 2

  test "raw event forwarding can consume key and mouse input":
    let
      window = newWindow("Mono raw", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      view = newMonoTextEditor("abcdef", frame = rect(0, 0, 200, 90))

    var forwarded: seq[MonoTextRawEvent]
    view.rawEventHandler = proc(event: MonoTextRawEvent): bool =
      forwarded.add event
      true

    root.addSubview(view)
    window.setContentView(root)
    check window.makeFirstResponder(view)

    check window.dispatchKeyDown(KeyEvent(key: keyA, modifiers: {kmControl}))
    check forwarded.len == 1
    check forwarded[0].kind == mtreKeyDown
    check forwarded[0].input == "<C-a>"
    check view.stringValue == "abcdef"

    let point = view.pointToWindow(initPoint(view.padding + 2.0, view.padding + 2.0))
    check window.mouseDownAt(point, clickCount = 2)
    check forwarded.len == 2
    check forwarded[1].kind == mtreMouseDown
    check forwarded[1].row == 0
    check forwarded[1].column == 0
    check forwarded[1].input == "<2-LeftMouse><0,0>"

  test "raw event policy controls forwarding and capture separately":
    let
      window = newWindow("Mono raw policy", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      view = newMonoTextEditor("abcdef", frame = rect(0, 0, 200, 90))

    var forwarded: seq[MonoTextRawEventKind]
    view.rawEventPolicy = initMonoTextRawEventPolicy(
      forwardedEvents = {mtreKeyDown}, capturedEvents = {mtreKeyDown}
    )
    view.rawEventHandler = proc(event: MonoTextRawEvent): bool =
      forwarded.add event.kind
      false

    root.addSubview(view)
    window.setContentView(root)
    check window.makeFirstResponder(view)

    view.setCursorPosition(0, 0)
    check window.dispatchKeyDown(KeyEvent(text: "Z", key: keyZ))
    check forwarded == @[mtreKeyDown]
    check view.stringValue == "abcdef"

    view.capturedRawEvents = {}
    check window.dispatchKeyDown(KeyEvent(text: "Y", key: keyY))
    check forwarded == @[mtreKeyDown, mtreKeyDown]
    check view.stringValue == "Yabcdef"

    let point = view.pointToWindow(initPoint(view.padding + 2.0, view.padding + 2.0))
    check window.mouseDownAt(point)
    check forwarded == @[mtreKeyDown, mtreKeyDown]

  test "a saved raw action keeps its receiver when a closure replaces it":
    proc recordInput(
        receiver: MonoTextView, event: MonoTextRawEvent
    ): bool {.nimcall.} =
      receiver.stringValue = event.input
      true

    let
      window = newWindow("Mono raw action", frame = rect(0, 0, 240, 120))
      view = newMonoTextViewer()
    view.rawEventAction = recordInput
    window.setContentView(view)
    require window.makeFirstResponder(view)
    require window.dispatchKeyDown(KeyEvent(key: keyA, text: "a"))
    check view.stringValue == "a"

    let saved = view.rawEventHandler()
    require not saved.isNil
    var calls = 0
    view.rawEventHandler = proc(event: MonoTextRawEvent): bool =
      inc calls
      true
    require window.dispatchKeyDown(KeyEvent(key: keyB, text: "b"))
    check calls == 1
    check view.stringValue == "a"
    check saved(MonoTextRawEvent(kind: mtreKeyDown, input: "saved"))
    check view.stringValue == "saved"
    check calls == 1

    view.rawEventAction = recordInput
    require window.dispatchKeyDown(KeyEvent(key: keyC, text: "c"))
    check view.stringValue == "c"
    check calls == 1
    view.rawEventHandler = nil
    check view.rawEventHandler().isNil
    check not window.dispatchKeyDown(KeyEvent(key: keyD, text: "d"))

  test "raw event policy checkboxes drive synthesized user input":
    let
      window = newWindow("Mono policy controls", frame = rect(0, 0, 420, 180))
      root = newView(frame = rect(0, 0, 420, 180))
      forwardKeys = newCheckBox("Forward key events", frame = rect(10, 10, 140, 28))
      captureKeys = newCheckBox("Capture key events", frame = rect(155, 10, 140, 28))
      forwardMouse = newCheckBox("Forward mouse events", frame = rect(300, 10, 110, 28))
      editor = newMonoTextEditor("abc", frame = rect(10, 55, 240, 90))
      policyAction = actionSelector("monoTextPolicyCheckboxChanged")

    proc applyPolicy() =
      var
        forwarded: MonoTextRawEventKinds = {}
        captured: MonoTextRawEventKinds = {}
      if forwardKeys.state == bsOn:
        forwarded = forwarded + {mtreKeyDown, mtreFlagsChanged}
      if captureKeys.state == bsOn:
        captured = captured + {mtreKeyDown, mtreFlagsChanged}
      if forwardMouse.state == bsOn:
        forwarded =
          forwarded + {mtreMouseDown, mtreMouseDragged, mtreMouseUp, mtreScrollWheel}
      editor.rawEventPolicy = initMonoTextRawEventPolicy(
        forwardedEvents = forwarded, capturedEvents = captured
      )

    let policyTarget = newActionTarget(policyAction) do(sender: DynamicAgent):
      discard sender
      applyPolicy()
      let owner = editor.window()
      if owner of Window:
        discard Window(owner).makeFirstResponder(editor)

    var forwarded: seq[MonoTextRawEventKind]
    editor.rawEventHandler = proc(event: MonoTextRawEvent): bool =
      forwarded.add event.kind
      false

    forwardKeys.state = bsOn
    forwardMouse.state = bsOff
    for checkbox in [forwardKeys, captureKeys, forwardMouse]:
      checkbox.target = policyTarget
      checkbox.action = policyAction
      root.addSubview(checkbox)
    root.addSubview(editor)
    window.setContentView(root)
    applyPolicy()
    check window.makeFirstResponder(editor)

    editor.setCursorPosition(0, 0)
    check window.dispatchKeyDown(KeyEvent(text: "Z", key: keyZ, keyCode: keyZ.ord))
    check window.dispatchTextInput("Z")
    check forwarded == @[mtreKeyDown]
    check editor.stringValue == "Zabc"

    check window.clickView(captureKeys)
    check captureKeys.state == bsOn
    check window.firstResponder == editor
    check window.dispatchKeyDown(KeyEvent(key: keyY, keyCode: keyY.ord))
    check window.dispatchTextInput("Y")
    check forwarded == @[mtreKeyDown, mtreKeyDown]
    check editor.stringValue == "Zabc"

    check window.clickView(captureKeys)
    check captureKeys.state == bsOff
    discard window.dispatchKeyDown(KeyEvent(key: keyX, keyCode: keyX.ord))
    check window.dispatchTextInput("X")
    check forwarded == @[mtreKeyDown, mtreKeyDown, mtreKeyDown]
    check editor.stringValue == "ZXabc"

    check window.clickView(forwardKeys)
    check forwardKeys.state == bsOff
    discard window.dispatchKeyDown(KeyEvent(key: keyQ, keyCode: keyQ.ord))
    check window.dispatchTextInput("Q")
    check forwarded == @[mtreKeyDown, mtreKeyDown, mtreKeyDown]
    check editor.stringValue == "ZXQabc"

    let editorPoint =
      editor.pointToWindow(initPoint(editor.padding + 2.0, editor.padding + 2.0))
    check window.mouseDownAt(editorPoint)
    check forwarded == @[mtreKeyDown, mtreKeyDown, mtreKeyDown]

    check window.clickView(forwardMouse)
    check forwardMouse.state == bsOn
    check window.mouseDownAt(editorPoint)
    check forwarded == @[mtreKeyDown, mtreKeyDown, mtreKeyDown, mtreMouseDown]

  test "captured raw tab key bypasses key view navigation":
    let
      window = newWindow("Mono raw tab", frame = rect(0, 0, 260, 120))
      root = newView(frame = rect(0, 0, 260, 120))
      view = newMonoTextEditor("abcdef", frame = rect(0, 0, 160, 80))
      next = newButton("Next", frame = rect(170, 0, 70, 28))

    var forwarded: seq[string]
    view.rawEventPolicy = initMonoTextRawEventPolicy(
      forwardedEvents = {mtreKeyDown}, capturedEvents = {mtreKeyDown}
    )
    view.rawEventHandler = proc(event: MonoTextRawEvent): bool =
      forwarded.add event.input
      false

    root.addSubview(view)
    root.addSubview(next)
    window.setContentView(root)
    check window.makeFirstResponder(view)

    check window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    check forwarded == @["<Tab>"]
    check window.firstResponder() == view
    check view.stringValue == "abcdef"

  test "theme drives mono text chrome surface":
    let
      surfaceFill = color(0.12, 0.16, 0.20, 1.0)
      surfaceBorder = color(0.70, 0.80, 0.90, 1.0)
      view = newMonoTextViewer("theme", frame = rect(0, 0, 220, 80))
    var builder = initThemeBuilder(initTheme())
    builder[srMonoTextView, StyleFill] = fill(surfaceFill)
    builder[srMonoTextView, StyleBorderColor] = surfaceBorder
    builder[srMonoTextView, StyleBorderWidth] = 2.0
    builder[srMonoTextView, StyleCornerRadius] = 5.0
    builder[srMonoTextView, StyleChrome] = styleKeyword(DefaultChromeName)

    let list = buildRenders(view, initAppearance(builder.finish()))[DefaultDrawLevel]

    var foundSurface = false
    for node in list.nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == surfaceFill.rgba:
        foundSurface = true
        check node.stroke.weight == 2.0
        check node.stroke.fill.kind == flColor
        check node.stroke.fill.color == surfaceBorder.rgba

    check foundSurface

  test "explicit view background drives mono text chrome surface":
    let
      themeFill = color(0.88, 0.90, 0.94, 1.0)
      viewFill = color(0.08, 0.09, 0.11, 1.0)
      view = newMonoTextViewer("background", frame = rect(0, 0, 220, 80))
    var builder = initThemeBuilder(initTheme())
    builder[srMonoTextView, StyleFill] = fill(themeFill)
    builder[srMonoTextView, StyleChrome] = styleKeyword(DefaultChromeName)
    view.backgroundColor = viewFill

    let list = buildRenders(view, initAppearance(builder.finish()))[DefaultDrawLevel]

    var
      viewFillCount = 0
      foundThemeFill = false
    for node in list.nodes:
      if node.kind != nkRectangle or node.fill.kind != flColor:
        continue
      if node.fill.color == viewFill.rgba:
        inc viewFillCount
      if node.fill.color == themeFill.rgba:
        foundThemeFill = true
    check viewFillCount >= 2
    check not foundThemeFill

  test "focus ring type none suppresses the mono text focus ring":
    let
      focusColor = color(0.93, 0.17, 0.61, 0.84)
      view = newMonoTextViewer("focused", frame = rect(0, 0, 220, 80))
    var builder = initThemeBuilder(initTheme())
    builder[srMonoTextView, StyleFocusRingWidth] = 4.0
    builder[srMonoTextView, StyleFocusRingColor] = focusColor
    view.focused = true
    view.focusVisible = true
    view.focusRingType = frtNone

    let list = buildRenders(view, initAppearance(builder.finish()))[DefaultDrawLevel]
    var foundFocusRing = false
    for node in list.nodes:
      if node.kind == nkRectangle and node.stroke.fill.kind == flColor and
          node.stroke.fill.color == focusColor.rgba:
        foundFocusRing = true
    check not foundFocusRing

  test "rendered monospace cells use backend-correct glyph identities":
    let view = newMonoTextViewer("AB", frame = rect(0, 0, 220, 80))
    let list = buildRenders(view)[DefaultDrawLevel]

    var foundText = false
    for node in list.nodes:
      if node.kind == nkText and node.renderedText() == "AB":
        foundText = true
        require node.textLayout.arrangedGlyphs.len == 2
        if selectedTextBackend() != TextBackendKind.Pixie:
          let font = getFigFont(node.textLayout.arrangedGlyphs[0].fontId)
          for index, rune in [Rune('A'), Rune('B')]:
            let shaped = typeset(
              bumpy.rect(0, 0, 80, 40), font, $rune, minContent = false, wrap = false
            )
            require shaped.arrangedGlyphs.len == 1
            check node.textLayout.arrangedGlyphs[index].glyphId ==
              shaped.arrangedGlyphs[0].glyphId
        else:
          for index, rune in [Rune('A'), Rune('B')]:
            let glyph = node.textLayout.arrangedGlyphs[index]
            check glyph.glyphId == syntheticFontGlyphId(glyph.fontId, rune)

    check foundText

  test "monospace checkbox cells use symbol fallback and keep their grid positions":
    let view = newMonoTextViewer("☐☑☒", frame = rect(0, 0, 220, 80))
    view.fontName = "JetBrainsMonoNerdFontMono-Regular.ttf.zip"
    let list = buildRenders(view)[DefaultDrawLevel]
    var foundText = false
    for node in list.nodes:
      if node.kind == nkText and node.renderedText() == "☐☑☒":
        foundText = true
        require node.textLayout.arrangedGlyphs.len == 3
        let glyphs = node.textLayout.arrangedGlyphs
        for glyph in glyphs:
          check glyph.glyphId != FontGlyphId(0)
          check getTypefaceSource(getFigFont(glyph.fontId).typefaceId).name.find(
            "JetBrainsMonoNerdFontMono"
          ) < 0
        check glyphs[1].pos.x - glyphs[0].pos.x > 0
        check abs(
          (glyphs[2].pos.x - glyphs[1].pos.x) - (glyphs[1].pos.x - glyphs[0].pos.x)
        ) < 0.001
    check foundText

  test "row glyph batches preserve cell positions across colors and blank backgrounds":
    let
      view = newMonoTextViewer(frame = rect(0, 0, 240, 80))
      red = color(0.9, 0.1, 0.1)
      green = color(0.1, 0.9, 0.1)
      background = color(0.1, 0.2, 0.8)
      cells = [
        styledMonoTextCell("A", red),
        styledMonoTextCell("B", green),
        styledMonoTextCell(" ", red, background, hasBackgroundColor = true),
        styledMonoTextCell("C", red),
        initMonoTextCell("X", traits = {mttHidden}),
      ]
    view.replaceGrid(1, cells.len) do(row: int, builder: var MonoTextRowBuilder):
      for cell in cells:
        builder.addCell(cell)
    let
      metrics = view.monoTextMetrics()
      list = buildRenders(view)[DefaultDrawLevel]
    var
      textNodes = 0
      sawBackground = false
      sawRed = false
    for node in list.nodes:
      if node.kind == nkText:
        inc textNodes
        let text = node.renderedText()
        check text in ["AC", "B"]
        if text == "AC":
          sawRed = true
          check abs(
            node.textLayout.positions[1].x - node.textLayout.positions[0].x -
              3 * metrics.cellWidth
          ) < 0.01
      elif node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == background.rgba:
        sawBackground = true
    check textNodes == 2
    check sawRed
    check sawBackground
    check view.stringValue() == "AB CX"

  test "adjacent terminal backgrounds span foreground changes but stop at gaps":
    let
      view = newMonoTextViewer(frame = rect(0, 0, 220, 80))
      red = color(0.9, 0.1, 0.1)
      green = color(0.1, 0.9, 0.1)
      blue = color(0.1, 0.2, 0.8)
      cells = [
        styledMonoTextCell("A", red, blue, true),
        initMonoTextCell("B", green, blue, true, true, decorations = {mtdUnderline}),
        styledMonoTextCell(" ", red, blue, true),
        initMonoTextCell(),
        styledMonoTextCell("C", green, blue, true),
      ]
    view.replaceGrid(1, cells.len) do(row: int, builder: var MonoTextRowBuilder):
      for cell in cells:
        builder.addCell(cell)
    let width = view.monoTextMetrics().cellWidth
    var backgrounds, underlines: seq[float32]
    for node in buildRenders(view)[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor:
        if node.fill.color == blue.rgba:
          backgrounds.add node.screenBox.w.float32
        elif node.fill.color == green.rgba:
          underlines.add node.screenBox.w.float32
    require backgrounds.len == 2
    check abs(backgrounds[0] - 3 * width) < 0.01
    check abs(backgrounds[1] - width) < 0.01
    require underlines.len == 1
    check abs(underlines[0] - width) < 0.01

  test "italic monospace cells retain a monospaced typeface":
    let
      view = newMonoTextViewer(frame = rect(0, 0, 220, 80))
      cells = [
        initMonoTextCell("A", traits = {mttItalic}),
        initMonoTextCell("B", traits = {mttItalic}),
      ]
    view.replaceGrid(1, cells.len) do(row: int, builder: var MonoTextRowBuilder):
      for cell in cells:
        builder.addCell(cell)

    let list = buildRenders(view)[DefaultDrawLevel]
    var foundText = false
    for node in list.nodes:
      if node.kind == nkText and node.renderedText() == "AB":
        foundText = true
        require node.textLayout.arrangedGlyphs.len == cells.len
        let font = getFigFont(node.textLayout.arrangedGlyphs[0].fontId)
        check getTypefaceInfo(font.typefaceId).monospace

    check foundText

  test "rendering only emits visible monospace rows":
    var lines: seq[string]
    for index in 0 ..< 80:
      lines.add "line" & $index

    let view = newMonoTextViewer(lines.join("\n"), frame = rect(0, 0, 260, 90))
    let metrics = view.monoTextMetrics()
    view.bounds = rect(0, view.padding + metrics.lineHeight * 30.0'f32, 260, 90)

    let list = buildRenders(view)[DefaultDrawLevel]

    var
      textCount = 0
      sawVisibleRow = false
      sawFirstRow = false
    for node in list.nodes:
      if node.kind == nkText:
        inc textCount
        let text = node.renderedText()
        if text == "line30":
          sawVisibleRow = true
        if text == "line0":
          sawFirstRow = true

    check textCount > 0
    check textCount < 12
    check sawVisibleRow
    check not sawFirstRow
