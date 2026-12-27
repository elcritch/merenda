import std/[options, strutils, times, unicode, unittest]

import figdraw
import ./fixtures/rendergeometry

import sigils/core

import merenda/nimkit
import merenda/nimkit/core/types as nimkitTypes

const TextFieldGeometryEpsilon = 0.5'f32

type CustomEditorTextFieldCell = ref object of TextFieldCell
  editor: FieldEditor

type TextFieldChangeSpy = ref object of Agent
  changeCount: int

type TextFieldPasteboardProvider = ref object of DynamicAgent
  text: string

protocol TextFieldPasteboardProviderProtocol of PasteboardProviderProtocol:
  method pasteboardTypes(
      provider: TextFieldPasteboardProvider, pasteboard: Pasteboard
  ): seq[string] =
    if provider.text.len > 0:
      result.add PasteboardTypeString

  method stringForPasteboardType(
      provider: TextFieldPasteboardProvider, request: PasteboardTypeRequest
  ): string =
    if request.kind == PasteboardTypeString: provider.text else: ""

  method setStringForPasteboardType(
      provider: TextFieldPasteboardProvider, request: PasteboardStringRequest
  ): bool =
    if request.kind != PasteboardTypeString:
      return false
    provider.text = request.value
    true

  method clearPasteboardContents(
      provider: TextFieldPasteboardProvider, pasteboard: Pasteboard
  ): bool =
    provider.text = ""
    true

proc newTextFieldPasteboardProvider(text: string): TextFieldPasteboardProvider =
  result = TextFieldPasteboardProvider(text: text)
  discard result.withProtocol(TextFieldPasteboardProviderProtocol)

proc rememberTextFieldChange(spy: TextFieldChangeSpy, sender: DynamicAgent) {.slot.} =
  inc spy.changeCount

protocol CustomEditorTextFieldCellProtocol of CellEditingProtocol:
  method fieldEditorForView(
      cell: CustomEditorTextFieldCell, controlView: View
  ): FieldEditor =
    cell.editor

proc newCustomEditorTextFieldCell(editor: FieldEditor): CustomEditorTextFieldCell =
  result = CustomEditorTextFieldCell(editor: editor)
  initTextFieldCellFields(result)
  discard result.withProtocol(CustomEditorTextFieldCellProtocol)

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

proc renderedRect(node: Fig): nimkitTypes.Rect =
  nimkitTypes.rect(
    node.screenBox.x.float32, node.screenBox.y.float32, node.screenBox.w.float32,
    node.screenBox.h.float32,
  )

proc containsRect(outer, inner: nimkitTypes.Rect): bool =
  inner.minX >= outer.minX - 0.01'f32 and inner.minY >= outer.minY - 0.01'f32 and
    inner.maxX <= outer.maxX + 0.01'f32 and inner.maxY <= outer.maxY + 0.01'f32

proc checkClose(actual, expected: float32) =
  check abs(actual - expected) <= TextFieldGeometryEpsilon

func center(rect: nimkitTypes.Rect): nimkitTypes.Point =
  initPoint(
    rect.origin.x + rect.size.width / 2.0'f32,
    rect.origin.y + rect.size.height / 2.0'f32,
  )

proc checkRectClose(actual, expected: nimkitTypes.Rect) =
  checkClose(actual.origin.x, expected.origin.x)
  checkClose(actual.origin.y, expected.origin.y)
  checkClose(actual.size.width, expected.size.width)
  checkClose(actual.size.height, expected.size.height)

proc rectsClose(actual, expected: nimkitTypes.Rect): bool =
  abs(actual.origin.x - expected.origin.x) <= TextFieldGeometryEpsilon and
    abs(actual.origin.y - expected.origin.y) <= TextFieldGeometryEpsilon and
    abs(actual.size.width - expected.size.width) <= TextFieldGeometryEpsilon and
    abs(actual.size.height - expected.size.height) <= TextFieldGeometryEpsilon

proc nodeRenderedInView(node: Fig, view: View): bool =
  view.rectToWindow(view.bounds).containsRect(node.renderedRect())

proc renderedTextInView(nodes: openArray[Fig], view: View, text: string): bool =
  for node in nodes:
    if node.kind == nkText and node.renderedText() == text and
        node.nodeRenderedInView(view):
      return true

proc renderedSelectionInView(nodes: openArray[Fig], view: View): bool =
  for node in nodes:
    if node.kind == nkRectangle and node.fill.kind == flColor and
        node.fill.color == color(0.24, 0.56, 1.0, 0.34).rgba and node.screenBox.w > 1.0 and
        node.screenBox.h > 0.0 and node.nodeRenderedInView(view):
      return true

proc renderedCaretInView(
    nodes: openArray[Fig], view: View, color: nimkitTypes.Color
): bool =
  for node in nodes:
    if node.kind == nkRectangle and node.fill.kind == flColor and
        node.fill.color == color.rgba and abs(node.screenBox.w - 1.0) <= 0.01 and
        node.screenBox.h > 4.0 and node.nodeRenderedInView(view):
      return true

proc renderedFocusRingInView(nodes: openArray[Fig], view: View): bool =
  let viewRect = view.rectToWindow(view.bounds)
  for node in nodes:
    if node.kind == nkRectangle and node.stroke.weight > 1.0 and
        not viewRect.intersection(node.renderedRect()).isEmpty:
      return true

proc renderedFocusRingOutsetsView(nodes: openArray[Fig], view: View): bool =
  let viewRect = view.rectToWindow(view.bounds)
  for node in nodes:
    if node.kind != nkRectangle or node.stroke.weight <= 1.0:
      continue
    let ringRect = node.renderedRect()
    if ringRect.minX < viewRect.minX and ringRect.minY < viewRect.minY and
        ringRect.maxX > viewRect.maxX and ringRect.maxY > viewRect.maxY:
      return true

proc renderedSelectionRingInView(
    nodes: openArray[Fig], view: View, style: SelectionRingStyle
): bool =
  let expected = view.rectToWindow(view.bounds.inset(style.insets))
  for node in nodes:
    if node.kind == nkRectangle and node.stroke.fill.kind == flColor and
        node.stroke.fill.color == style.strokeColor.rgba and
        abs(node.stroke.weight - style.lineWidth) <= TextFieldGeometryEpsilon and
        node.renderedRect().rectsClose(expected):
      return true

proc renderedOpaqueBackgroundForView(nodes: openArray[Fig], view: View): bool =
  let viewRect = view.rectToWindow(view.bounds)
  for node in nodes:
    if node.kind == nkRectangle and node.fill.kind == flColor and
        node.fill.color != color(0.0, 0.0, 0.0, 0.0).rgba and
        node.renderedRect() == viewRect:
      return true

suite "nimkit text fields":
  test "pasting styled text into a field uses the field's text metrics":
    let
      window = newWindow("Field editor styled paste", frame = rect(0, 0, 520, 240))
      root = newView(frame = rect(0, 0, 520, 240))
      field = newTextField("", frame = rect(20, 20, 320, 34))
      source = newTextView("ensureArrangement", frame = rect(20, 90, 480, 100))
      pasteboard = generalPasteboard()
      previousProvider = pasteboard.provider
      modifiers = shortcutModifiers()
    pasteboard.provider = nil
    pasteboard.clearContents()
    defer:
      window.close()
      pasteboard.clearContents()
      pasteboard.provider = previousProvider
    source.textStorage().setAttributes(
      initTextRange(0, 17), defaultTextAttributes(color(1, 0, 0), 48)
    )
    root.addSubview(field)
    root.addSubview(source)
    window.setContentView(root)
    require window.makeFirstResponder(source)
    require window.dispatchKeyDown(
      KeyEvent(key: keyA, keyCode: keyA.ord, modifiers: modifiers)
    )
    require window.dispatchKeyDown(
      KeyEvent(key: keyC, keyCode: keyC.ord, modifiers: modifiers)
    )
    require window.makeFirstResponder(field)
    let
      editor = TextView(field.currentEditor())
      attributes = editor.typingAttributes()
    require window.dispatchKeyDown(
      KeyEvent(key: keyV, keyCode: keyV.ord, modifiers: modifiers)
    )
    check field.text() == "ensureArrangement"
    check field.selectedRange() == initTextRange(17, 0)
    check editor.textStorage().attributesAt(0).fontSize == attributes.fontSize
    check editor.textStorage().attributesAt(0).foregroundColor ==
      attributes.foregroundColor
    let caret = editor.rectToWindow(editor.layoutManager().caretRect(17))
    check field.rectToWindow(field.bounds()).containsRect(caret)
    check window.buildRenders()[DefaultDrawLevel].resolvedNodes().renderedTextInView(
      field, "ensureArrangement"
    )
    require window.dispatchKeyDown(
      KeyEvent(key: keyArrowLeft, keyCode: keyArrowLeft.ord)
    )
    require window.dispatchKeyDown(
      KeyEvent(key: keyBackspace, keyCode: keyBackspace.ord)
    )
    require window.dispatchTextInput("n")
    check field.text() == "ensureArrangement"

  test "shared field editor keeps undo and redo within the current editing session":
    for profile in KeyBindingProfile:
      checkpoint $profile
      let
        window = newWindow("Field editor history", frame = rect(0, 0, 420, 180))
        root = newView(frame = rect(0, 0, 420, 180))
        first = newTextField("", frame = rect(20, 20, 320, 34))
        second = newTextField("", frame = rect(20, 70, 320, 34))
        modifiers =
          if profile == kbpMacOS:
            {kmCommand}
          else:
            {kmControl}
        undo = KeyEvent(key: keyZ, keyCode: keyZ.ord, modifiers: modifiers)
        redo =
          if profile == kbpMacOS:
            KeyEvent(key: keyZ, keyCode: keyZ.ord, modifiers: modifiers + {kmShift})
          else:
            KeyEvent(key: keyY, keyCode: keyY.ord, modifiers: modifiers)
      defer:
        window.close()
      window.setKeyBindingProfile(profile)
      root.addSubview(first)
      root.addSubview(second)
      window.setContentView(root)
      require window.makeFirstResponder(first)
      require window.dispatchTextInput("ensureArrangement")
      require window.dispatchKeyDown(undo)
      check first.text() == ""
      require window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
      require window.fieldEditorClient() == second
      discard window.dispatchKeyDown(redo)
      check second.text() == ""
      require window.dispatchTextInput("replacement")
      require window.dispatchKeyDown(undo)
      check second.text() == ""
      require window.dispatchKeyDown(redo)
      check second.text() == "replacement"
      require window.dispatchKeyDown(
        KeyEvent(key: keyTab, keyCode: keyTab.ord, modifiers: {kmShift})
      )
      require window.fieldEditorClient() == first
      discard window.dispatchKeyDown(undo)
      check first.text() == ""
      check second.text() == "replacement"

  test "field editor mouse drags select text for replacement in either direction":
    let
      window = newWindow("Field editor selection", frame = rect(0, 0, 420, 180))
      root = newView(frame = rect(0, 0, 420, 180))
      field = newTextField("", frame = rect(20, 20, 360, 34))
    defer:
      window.close()
    root.addSubview(field)
    window.setContentView(root)
    for backwards in [false, true]:
      field.text = "ensureArrangement"
      require window.makeFirstResponder(field)
      discard window.buildRenders()
      let
        editor = TextView(field.currentEditor())
        start = if backwards: 17 else: 6
        finish = if backwards: 6 else: 17
        firstCaret = editor.layoutManager().caretRect(start)
        lastCaret = editor.layoutManager().caretRect(finish)
        firstPoint = editor.pointToWindow(firstCaret.center())
        lastPoint = editor.pointToWindow(lastCaret.center())
      if backwards:
        require window.makeFirstResponder(nil)
      require window.mouseDownAt(firstPoint)
      discard window.mouseDraggedAt(lastPoint)
      discard window.mouseUpAt(lastPoint)
      check field.selectedRange() == initTextRange(6, 11)
      require window.dispatchTextInput("Layout")
      check field.text() == "ensureLayout"

  test "field editor double and triple clicks select a word and all text":
    let
      window = newWindow("Field multi-click", frame = rect(0, 0, 420, 120))
      root = newView(frame = rect(0, 0, 420, 120))
      field = newTextField("one café final", frame = rect(20, 20, 360, 34))
    defer:
      window.close()
    root.addSubview(field)
    window.setContentView(root)
    require window.makeFirstResponder(field)
    discard window.buildRenders()
    let editor = TextView(field.currentEditor())
    let point = editor.pointToWindow(editor.layoutManager().caretRect(5).center())
    check window.mouseDownAt(point, clickCount = 2)
    check window.mouseUpAt(point, clickCount = 2)
    check field.selectedRange() == initTextRange(4, 4)
    check window.mouseDownAt(point, clickCount = 3)
    check window.mouseUpAt(point, clickCount = 3)
    check field.selectedRange() == initTextRange(0, "one café final".runeLen)

  test "placeholders share text geometry and never intercept editing or become content":
    let
      window = newWindow("Placeholder", frame = rect(0, 0, 300, 140))
      root = newView(frame = rect(0, 0, 300, 140))
      field = newTextField(frame = rect(20, 20, 240, 34))
    defer:
      window.close()
    field.placeholder = "Replace with"
    root.addSubview(field)
    window.setContentView(root)
    let before = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check before.renderedTextInView(field, "Replace with")
    check field.stringValue == ""
    let expectedRect = field
      .effectiveAppearance()
      .resolveTextFieldStyle(controlStyle(srTextField), field.textColor)
      .textFieldTextRect(field.bounds)
    var hintRect: nimkitTypes.Rect
    for node in before:
      if node.kind == nkText and node.renderedText() == "Replace with":
        hintRect = node.renderedRect()
        checkClose(node.renderedRect().minX, field.rectToWindow(expectedRect).minX)
    field.text = "Replace with"
    let valueNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    for node in valueNodes:
      if node.kind == nkText and node.renderedText() == "Replace with":
        checkRectClose(node.renderedRect(), hintRect)
    field.text = ""
    require window.mouseDownAt(field.pointToWindow(initPoint(40, 16)))
    check window.fieldEditorClient() == field
    let focused = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check not focused.renderedTextInView(field, "Replace with")
    require window.dispatchTextInput("dog")
    check field.text == "dog"
    require window.makeFirstResponder(nil)
    check window.buildRenders()[DefaultDrawLevel].resolvedNodes().renderedTextInView(
      field, "dog"
    )
    field.text = ""
    check window.buildRenders()[DefaultDrawLevel].resolvedNodes().renderedTextInView(
      field, "Replace with"
    )

  test "text fields default to editable selectable first-responder controls":
    let field = newTextField("abc", frame = rect(0, 0, 120, 24))

    check field.isEditable
    check field.isSelectable
    check field.focusable
    check field.clipsToBounds
    check field.selectedRange == initTextRange(3, 0)
    check field.insertionPoint == 3

    field.text = "abcd"
    field.alignment = taCenter
    field.editable = false
    field.selectable = false

    check field.text == "abcd"
    check field.stringValue == "abcd"
    check field.alignment == taCenter
    check not field.editable
    check not field.selectable

  test "text field backing uses unmasked rounded rect":
    let
      root = newView(frame = rect(0, 0, 180, 80))
      field = newTextField("Ada", frame = rect(12, 18, 120, 26))
      appearance = initAppearance()
      style =
        appearance.resolveTextFieldStyle(controlStyle(srTextField), field.textColor)
      expected = field.rectToWindow(field.bounds)

    root.addSubview(field)

    let list = buildRenders(root, appearance)[DefaultDrawLevel]

    var backingFound = false
    for node in list.resolvedNodes():
      if node.kind == nkRectangle and node.fill == style.box.fill and
          node.renderedRect().rectsClose(expected):
        backingFound = true
        check NfRectMaskContent notin node.flags
        check NfClipContent notin node.flags

    check backingFound

  test "labels are styled non-editable text fields":
    let
      body = newLabel("Body")
      title = newTitleLabel("Title")
      heading = newHeadingLabel("Heading")
      status = newStatusLabel("Status")
      form = newFormLabel("Name")

    for label in [body, title, heading, status, form]:
      check not label.editable
      check not label.selectable
      check not label.focusable
      check label.clipsToBounds

    check body.labelStyle == lsBody
    check body.styleClasses == @[LabelStyleClass]
    check body.alignment == taLeft
    check title.labelStyle == lsTitle
    check title.styleClasses == @[LabelStyleClass, LabelTitleStyleClass]
    check title.alignment == taCenter
    check heading.labelStyle == lsHeading
    check heading.styleClasses == @[LabelStyleClass, LabelHeadingStyleClass]
    check status.labelStyle == lsStatus
    check status.styleClasses == @[LabelStyleClass, LabelStatusStyleClass]
    check form.labelStyle == lsForm
    check form.styleClasses == @[LabelStyleClass, LabelFormStyleClass]
    check form.alignment == taRight

    title.labelStyle = lsForm
    check title.labelStyle == lsForm
    check title.styleClasses == @[LabelStyleClass, LabelFormStyleClass]
    check title.alignment == taRight

  test "multiline labels measure and stack to multiple lines":
    let
      root = newView(frame = rect(0, 0, 240, 120))
      stack = newStackView(laVertical, frame = rect(0, 0, 220, 120))
      single = newStatusLabel("Kind / Owner / Status")
      multi = newStatusLabel("Kind / Owner / Status\nSelected / Trail")
      singleHeight = single.intrinsicContentSize().height

    stack.spacing = 0.0
    stack.addArrangedSubview(single, multi)
    root.addSubview(stack)
    root.layoutSubtreeIfNeeded()

    check multi.intrinsicContentSize().height > singleHeight
    check singleHeight < 40.0'f32
    check multi.intrinsicContentSize().height < 70.0'f32
    check multi.frame().size.height > single.frame().size.height

  test "first responder text input replaces the current selection":
    let
      window = newWindow("Text input", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abc", frame = rect(10, 10, 140, 24))
      appearance = initAppearance(initDarkBSDTheme())

    root.appearance = appearance
    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    check window.firstResponder == window.fieldEditor()
    check window.fieldEditorClient() == field
    check field.currentEditor == window.fieldEditor()
    check window.fieldEditor().superview == field
    check window.fieldEditor().selectionColor ==
      appearance.resolveTextFieldStyle(controlStyle(srTextField)).selectionColor
    check field.isEditing
    check field.selectedRange == initTextRange(0, 3)

    check window.dispatchKeyDown(KeyEvent(text: "X", key: keyX, keyCode: keyX.ord))
    check field.stringValue == "X"
    check field.selectedRange == initTextRange(1, 0)

    check window.dispatchKeyDown(KeyEvent(text: "y", key: keyY, keyCode: keyY.ord))
    check field.stringValue == "Xy"
    check field.selectedRange == initTextRange(2, 0)

  test "active field editor selection follows effective theme without losing edits":
    let
      window = newWindow("Theme selection", frame = rect(0, 0, 240, 120))
      root = newView()
      field = newTextField("Selected", frame = rect(10, 10, 140, 30))
    defer:
      window.close()
    root.addSubview(field)
    window.setContentView(root)
    require window.makeFirstResponder(field)
    for tint in [color(0.7, 0.2, 0.3, 0.6), color(0.2, 0.6, 0.7, 0.5)]:
      var appearance = initAppearance()
      appearance[srTextField, StyleSelectionColor] = tint
      root.appearance = appearance
      check window.fieldEditor().selectionColor == tint
      field.selectedRange = initTextRange(0, field.text.len)
      let renders = window.buildRenders()
      var selectionFound = false
      for node in renders[DefaultDrawLevel].nodes:
        if node.kind == nkRectangle and node.fill == fill(tint):
          selectionFound = true
      check selectionFound
      require window.dispatchTextInput("Edited")
      check field.text == "Edited"

  test "field editor keeps caret aligned with passive text field text":
    let
      window = newWindow("Text alignment", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("Edit me", frame = rect(10, 10, 140, 30))

    root.addSubview(field)
    window.setContentView(root)

    let
      style = field.effectiveAppearance().resolveTextFieldStyle(
          controlStyle(srTextField), field.textColor()
        )
      passiveTextRect = style.textFieldTextRect(field.bounds)
      passiveLayout =
        textLayout(passiveTextRect, field.stringValue(), style.text, field.alignment())
      passiveCaret = caretRect(passiveTextRect, passiveLayout, 0)

    check window.makeFirstResponder(field)
    discard window.buildRenders()

    let
      editor = window.fieldEditor()
      activeCaret = editor.layoutManager().caretRect(0)
      activeCaretX = editor.frame().origin.x + activeCaret.origin.x
      activeCaretY = editor.frame().origin.y + activeCaret.origin.y

    check editor.textContainer().insets.top > 0.0'f32
    checkClose(activeCaretX, passiveCaret.origin.x)
    checkClose(activeCaretY, passiveCaret.origin.y)

  test "field editor scrolls long text to keep the caret visible":
    let
      window = newWindow("Text scrolling", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("", frame = rect(10, 10, 80, 30))

    root.addSubview(field)
    window.setContentView(root)
    check window.makeFirstResponder(field)
    discard window.buildRenders()

    let editor = window.fieldEditor()
    check editor.clipsToBounds()
    check editor.bounds().origin.x == 0.0'f32

    for ch in "viewProtocolSearchTextLongerThanField":
      editor.insertText($ch)
    discard window.buildRenders()

    let
      bounds = editor.bounds()
      caret = editor.layoutManager().caretRect(editor.textStorage().len)
    check bounds.origin.x > 0.0'f32
    check caret.minX >= bounds.minX
    check caret.maxX <= bounds.maxX + TextFieldGeometryEpsilon

    editor.moveToBeginningOfLineText()
    check editor.bounds().origin.x == 0.0'f32

  for queriesInputState in [false, true]:
    let testName =
      if queriesInputState:
        "scrolled field editor keeps accepting edits during native text input queries"
      else:
        "scrolled field editor keeps accepting edits without native text input queries"
    test testName:
      let
        window = newWindow("Text scrolling edits", frame = rect(0, 0, 240, 120))
        root = newView(frame = rect(0, 0, 240, 120))
        field = newTextField("", frame = rect(10, 10, 80, 30))
      defer:
        window.close()
      root.addSubview(field)
      window.setContentView(root)
      require window.makeFirstResponder(field)

      template edit(action: untyped, redraw = true) =
        if queriesInputState:
          discard window.textInputState()
        require action
        if queriesInputState:
          discard window.textInputState()
        if redraw or queriesInputState:
          discard window.buildRenders()

      proc pressKey(key: Key, redraw = true) =
        edit(window.dispatchKeyDown(KeyEvent(key: key, keyCode: key.ord)), redraw)

      let text = "viewProtocolSearchTextLongerThanField"
      for ch in text:
        edit(window.dispatchTextInput($ch))
      check field.stringValue == text
      pressKey(keyBackspace)
      check field.stringValue == text[0 ..^ 2]
      pressKey(keyArrowLeft, redraw = false)
      pressKey(keyArrowLeft)
      edit(window.dispatchTextInput("X"))
      check field.stringValue == text[0 ..^ 4] & "X" & text[^3 ..^ 2]
      let editor = window.fieldEditor()
      check editor.selectedRange == initTextRange(text.len - 2, 0)
      edit(window.dispatchTextInput("Y"))
      check field.stringValue == text[0 ..^ 4] & "XY" & text[^3 ..^ 2]

  test "field editor text rect and accessibility geometry do not shift on focus":
    let
      window = newWindow("Text geometry", frame = rect(0, 0, 260, 140))
      root = newView(frame = rect(0, 0, 260, 140))
      field = newTextField("Offset text", frame = rect(14, 18, 168, 34))

    root.addSubview(field)
    window.setContentView(root)

    let
      passiveTextRect = field.layoutManager().layoutBounds()
      passiveTextRectInWindow = field.rectToWindow(passiveTextRect)
      passiveChar = field.accessibilityBoundsForCharacter(0)
      passiveLine = field.accessibilityBoundsForLine(0)

    check passiveTextRect.origin.x > 0.0'f32
    check passiveTextRectInWindow.containsRect(passiveChar)
    check passiveTextRectInWindow.containsRect(passiveLine)
    check passiveLine.containsRect(passiveChar)

    check window.makeFirstResponder(field)
    discard window.buildRenders()

    let
      editor = window.fieldEditor()
      activeChar = field.accessibilityBoundsForCharacter(0)
      activeLine = field.accessibilityBoundsForLine(0)

    checkRectClose(editor.frame(), passiveTextRect)
    check editor.textContainer().insets.top > 0.0'f32
    check passiveTextRectInWindow.containsRect(activeChar)
    check passiveTextRectInWindow.containsRect(activeLine)
    check not activeChar.isEmpty
    check not activeLine.isEmpty
    check field.accessibilityCharacterIndexAtPoint(
      initPoint(
        passiveChar.origin.x + passiveChar.size.width * 0.5'f32,
        passiveChar.origin.y + passiveChar.size.height * 0.5'f32,
      )
    ) == 0
    check field.accessibilityCharacterIndexAtPoint(
      initPoint(
        activeChar.origin.x + activeChar.size.width * 0.5'f32,
        activeChar.origin.y + activeChar.size.height * 0.5'f32,
      )
    ) == 0

  test "field editor exposes text input client geometry and command dispatch":
    let
      window = newWindow("Field editor input client", frame = rect(0, 0, 260, 140))
      root = newView(frame = rect(0, 0, 260, 140))
      field = newTextField("abcdef", frame = rect(14, 18, 168, 34))
      spy = TextFieldChangeSpy()

    field.connect(textDidChange, spy, rememberTextFieldChange)
    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    let
      editor = window.fieldEditor()
      textView = TextView(editor)
      textRectInWindow = field.rectToWindow(field.layoutManager().layoutBounds())

    textView.selectedRange = initTextRange(3, 0)
    let
      substring = textView.attributedSubstringForRange(initTextRange(1, 2))
      firstRect = textView.firstRectForCharacterRange(initTextRange(3, 1))
      hitIndex = textView.characterIndexForPoint(
        initPoint(
          firstRect.origin.x + firstRect.size.width * 0.5'f32,
          firstRect.origin.y + firstRect.size.height * 0.5'f32,
        )
      )

    check editor.superview == field
    check textRectInWindow.containsRect(firstRect)
    check substring.stringValue() == "bc"
    check hitIndex == 3
    check not textView.hasMarkedText
    check textView.markedRange == initTextRange(0, 0)
    check "fontSize" in textView.validAttributesForMarkedText()

    doCommandBySelector(
      Responder(editor), deleteToBeginningOfLine(), DynamicAgent(editor)
    )

    check field.stringValue == "def"
    check field.selectedRange == initTextRange(0, 0)
    check field.currentEditor == editor
    check window.firstResponder == editor
    check spy.changeCount == 1

  test "window-backed field editor renders live text before blur":
    let
      window = newWindow("Text field render", frame = rect(0, 0, 420, 220))
      root = newView(frame = rect(0, 0, 420, 220))
      title = newTitleLabel("Text Field", frame = rect(28, 24, 240, 28))
      field = newTextField("Edit me", frame = rect(28, 70, 240, 30))
      secondField = newTextField("Tab here", frame = rect(28, 112, 240, 30))
      status =
        newStatusLabel("Values: Edit me / Tab here", frame = rect(28, 154, 320, 24))

    root.appearance = initAppearance(initAquaTheme())
    root.addSubviews(autoNames(title, field, secondField, status))
    window.setContentView(root)

    check window.makeFirstResponder(field)
    let focusedNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check focusedNodes.renderedSelectionInView(field)
    check focusedNodes.renderedFocusRingInView(field)
    check focusedNodes.renderedFocusRingOutsetsView(field)

    check window.dispatchKeyDown(KeyEvent(text: "X", key: keyX, keyCode: keyX.ord))
    let editedNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check editedNodes.renderedTextInView(field, "X")
    check editedNodes.renderedCaretInView(field, field.textColor())
    check editedNodes.renderedFocusRingInView(field)
    check editedNodes.renderedFocusRingOutsetsView(field)

  test "field editor does not paint an opaque background over text field chrome":
    let
      window = newWindow("Field editor chrome", frame = rect(0, 0, 420, 180))
      root = newView(frame = rect(0, 0, 420, 180))
      field = newTextField("Edit me", frame = rect(28, 44, 240, 30))

    root.addSubview(field)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(40, 58))
    check field.isFocused
    check not field.isFocusVisible
    let editor = window.fieldEditor()
    check editor.superview == field

    let nodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check not nodes.renderedOpaqueBackgroundForView(editor)

  test "tabbing through field editor keeps constrained showcase layout stretched":
    let
      window = newWindow("Controls Showcase", frame = rect(0, 0, 760, 500))
      root = newView()
      layout = newStackView(laVertical)
      bodyRow = newStackView(laHorizontal)
      inputColumn = newStackView(laVertical)
      buttonRow = newStackView(laHorizontal)
      choiceColumn = newStackView(laVertical)
      popupColumn = newStackView(laVertical)
      title = newTitleLabel("Nimkit Controls")
      summary = newStatusLabel("/ Building UI / Toggle: Off")
      inputTitle = newHeadingLabel("Text Fields")
      nameField = newTextField("")
      noteField = newTextField("Building UI")
      actionTitle = newHeadingLabel("Buttons")
      pushButton = newButton("Push")
      toggleButton = newButton("Toggle Off")
      actionCountLabel = newStatusLabel("Push count: 0")
      choiceTitle = newHeadingLabel("Choices")
      downloads = newCheckBox("Enable downloads")
      notifications = newCheckBox("Show notifications")
      sync = newCheckBox("Sync over cellular")
      sizeTitle = newHeadingLabel("Radio Buttons")
      small = newRadioButton("Small")
      medium = newRadioButton("Medium")
      large = newRadioButton("Large")
      popupTitle = newHeadingLabel("Combo Boxes")
      priority = newComboBox(["Low", "Medium", "High"])
      color = newComboBox(["Red", "Green", "Blue"])

    root.background = color(0.95, 0.96, 0.98)
    layout.spacing = 16.0
    layout.alignment = svaFill
    bodyRow.spacing = 28.0
    bodyRow.alignment = svaFill
    bodyRow.distribution = svdFill
    for column in [inputColumn, choiceColumn, popupColumn]:
      column.spacing = 10.0
      column.alignment = svaFill
    popupColumn.distribution = svdNatural
    buttonRow.spacing = 8.0
    buttonRow.alignment = svaFill
    buttonRow.distribution = svdFillEqually

    buttonRow.addArrangedSubview(pushButton, toggleButton)
    inputColumn.addArrangedSubview(
      inputTitle, nameField, noteField, actionTitle, buttonRow, actionCountLabel
    )
    inputColumn.addFlexibleSpacer()
    choiceColumn.addArrangedSubview(
      choiceTitle, downloads, notifications, sync, sizeTitle, small, medium, large
    )
    choiceColumn.addFlexibleSpacer()
    popupColumn.addArrangedSubview(popupTitle, priority, color)
    bodyRow.addArrangedSubview(inputColumn, choiceColumn, popupColumn)
    layout.addArrangedSubview(title, bodyRow, summary)

    root.addSubview(layout)
    layout.pinEdges(
      toGuide = root.contentLayoutGuide(insets(22.0, 24.0, 0.0, 24.0)),
      edges = {leLeft, leTop, leRight},
    )
    window.setContentView(root)
    check window.makeFirstResponder(nameField)
    root.frame = rect(0, 0, 760, 500)

    discard window.buildRenders()
    let stretchedWidth = layout.frame.size.width
    check stretchedWidth > 700.0'f32
    check title.frame.size.width == stretchedWidth
    check summary.frame.size.width == stretchedWidth

    check window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    check window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    discard window.buildRenders()

    check layout.frame.size.width == stretchedWidth
    check title.frame.size.width == stretchedWidth
    check summary.frame.size.width == stretchedWidth

    check not root.needsUpdateConstraints
    check window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    check window.firstResponder == toggleButton
    check not root.needsUpdateConstraints
    discard window.buildRenders()
    check layout.frame.size.width == stretchedWidth
    check title.frame.size.width == stretchedWidth
    check summary.frame.size.width == stretchedWidth

  test "insertText respects text field editability":
    let field = newTextField("abc", frame = rect(0, 0, 120, 24))

    field.editable = false
    discard field.send(insertText(), "x")
    check field.stringValue == "abc"
    check field.selectedRange == initTextRange(3, 0)

    field.editable = true
    discard field.send(insertText(), "x")
    check field.stringValue == "abcx"
    check field.selectedRange == initTextRange(4, 0)

  test "the shared field editor requests a software keyboard only for an editable client":
    let
      window = newWindow("Keyboard")
      field = newTextField("abc")
      editor = window.fieldEditor()
    window.setContentView(field)
    check not editor.trySendLocal(wantsSoftwareKeyboard()).get()
    require window.makeFirstResponder(field)
    require window.firstResponder == editor
    check editor.trySendLocal(wantsSoftwareKeyboard()).get()
    field.editable = false
    check not editor.trySendLocal(wantsSoftwareKeyboard()).get()
    check not field.trySendLocal(wantsSoftwareKeyboard()).get()

  test "secure fields mask text, edit in place, paste and never copy":
    let
      pasteboard = generalPasteboard()
      previousProvider = pasteboard.provider
      provider = newTextFieldPasteboardProvider("from manager\n")
      window = newWindow("Secure field", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newSecureTextField("", frame = rect(10, 10, 180, 34))

    window.setKeyBindingProfile(kbpMacOS)
    pasteboard.provider = nil
    pasteboard.clearContents()
    pasteboard.provider = provider
    root.addSubview(field)
    window.setContentView(root)
    # The shared field editor could copy the text, so the field edits itself.
    check window.makeFirstResponder(field)
    check window.firstResponder == field
    check field.currentEditor.isNil

    for (ch, key) in [("p", keyP), ("w", keyW), (" ", keySpace), ("1", key1)]:
      check window.dispatchKeyDown(KeyEvent(text: ch, key: key, keyCode: key.ord))
    check field.stringValue == "pw 1"
    check field.layoutManager().textStorage.stringValue() == "••••"
    check field.accessibilityValue() == "••••"

    # Word moves treat the secret as one word, hiding where its words start.
    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowLeft, keyCode: keyArrowLeft.ord, modifiers: {kmOption})
    )
    check field.selectedRange == initTextRange(0, 0)

    field.selectedRange = initTextRange(0, 4)
    discard window.dispatchKeyDown(
      KeyEvent(key: keyC, keyCode: keyC.ord, modifiers: {kmCommand})
    )
    check provider.text == "from manager\n"

    check window.dispatchKeyDown(
      KeyEvent(key: keyV, keyCode: keyV.ord, modifiers: {kmCommand})
    )
    check field.stringValue == "from manager"
    check field.layoutManager().textStorage.stringValue() == "•".repeat(12)

    # The caret sits on the drawn, vertically centered dots, not above them.
    field.selectedRange = initTextRange(12, 0)
    var dots, caret: nimkitTypes.Rect
    for node in window.buildRenders()[DefaultDrawLevel].resolvedNodes():
      let nodeRect = node.renderedRect()
      if node.kind == nkText and node.renderedText() == "•".repeat(12):
        dots = nodeRect
      elif node.kind == nkRectangle and nodeRect.size.width <= 1.5'f32 and
          field.rectToWindow(field.bounds).containsRect(nodeRect):
        caret = nodeRect
    check dots.size.height > 0.0'f32
    check caret.size.height > 0.0'f32
    let
      caretMiddle = caret.origin.y + caret.size.height / 2.0'f32
      dotsMiddle = dots.origin.y + dots.size.height / 2.0'f32
    check abs(caretMiddle - dotsMiddle) <= 2.0'f32

    pasteboard.provider = nil
    pasteboard.clearContents()
    pasteboard.provider = previousProvider

  test "text fields accept Option-generated and composed characters":
    let
      window = newWindow("International input", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("", frame = rect(10, 10, 140, 24))
    defer:
      window.close()
    root.addSubview(field)
    window.setContentView(root)
    require window.makeFirstResponder(field)
    for (key, modifiers, text) in [
      (key5, {kmOption}, "["),
      (key6, {kmOption}, "]"),
      (key8, {kmOption, kmShift}, "•"),
    ]:
      discard window.dispatchKeyDown(KeyEvent(key: key, modifiers: modifiers))
      require window.dispatchTextInput(text)
    discard window.dispatchKeyDown(KeyEvent(key: keyU, modifiers: {kmOption}))
    discard window.dispatchKeyDown(KeyEvent(key: keyU))
    require window.dispatchTextInput("ü")
    check field.stringValue == "[]•ü"

  test "default edit commands move and delete text":
    let
      window = newWindow("Text commands", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abcdef", frame = rect(10, 10, 140, 24))

    root.addSubview(field)
    window.setContentView(root)
    check window.makeFirstResponder(field)

    field.selectedRange = initTextRange(3, 0)
    check window.dispatchKeyDown(KeyEvent(key: keyBackspace, keyCode: keyBackspace.ord))
    check field.stringValue == "abdef"
    check field.selectedRange == initTextRange(2, 0)

    check window.dispatchKeyDown(KeyEvent(key: keyDelete, keyCode: keyDelete.ord))
    check field.stringValue == "abef"
    check field.selectedRange == initTextRange(2, 0)

    check window.dispatchKeyDown(KeyEvent(key: keyArrowLeft, keyCode: keyArrowLeft.ord))
    check field.selectedRange == initTextRange(1, 0)

    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord, modifiers: {kmShift})
    )
    check field.selectedRange == initTextRange(1, 1)

    check window.dispatchKeyDown(KeyEvent(text: "Z", key: keyZ, keyCode: keyZ.ord))
    check field.stringValue == "aZef"
    check field.selectedRange == initTextRange(2, 0)

  test "macOS profile moves and deletes by word":
    let
      window = newWindow("Text word commands", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("one two three", frame = rect(10, 10, 180, 24))

    window.setKeyBindingProfile(kbpMacOS)
    root.addSubview(field)
    window.setContentView(root)
    check window.makeFirstResponder(field)

    field.selectedRange = initTextRange(0, 0)
    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord, modifiers: {kmOption})
    )
    check field.selectedRange == initTextRange(3, 0)

    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord, modifiers: {kmOption})
    )
    check field.selectedRange == initTextRange(7, 0)

    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowLeft, keyCode: keyArrowLeft.ord, modifiers: {kmOption})
    )
    check field.selectedRange == initTextRange(4, 0)

    check window.dispatchKeyDown(
      KeyEvent(
        key: keyArrowRight, keyCode: keyArrowRight.ord, modifiers: {kmShift, kmOption}
      )
    )
    check field.selectedRange == initTextRange(4, 3)

    field.selectedRange = initTextRange(field.stringValue.len, 0)
    check window.dispatchKeyDown(
      KeyEvent(key: keyBackspace, keyCode: keyBackspace.ord, modifiers: {kmOption})
    )
    check field.stringValue == "one two "
    check field.selectedRange == initTextRange(8, 0)

  test "macOS control a and e move within the shared single-line field editor":
    let
      window = newWindow("Field control movement", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("one two three", frame = rect(10, 10, 180, 24))
    window.setKeyBindingProfile(kbpMacOS)
    root.addSubview(field)
    window.setContentView(root)
    require window.makeFirstResponder(field)
    field.selectedRange = initTextRange(5, 0)
    check window.dispatchKeyDown(
      KeyEvent(key: keyE, keyCode: keyE.ord, modifiers: {kmControl})
    )
    check field.selectedRange == initTextRange(13, 0)
    check window.dispatchKeyDown(
      KeyEvent(key: keyA, keyCode: keyA.ord, modifiers: {kmControl})
    )
    check field.selectedRange == initTextRange(0, 0)

  test "windows profile uses control arrows for word movement":
    let
      window = newWindow("Text windows word commands", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("one two", frame = rect(10, 10, 180, 24))

    window.setKeyBindingProfile(kbpWindows)
    root.addSubview(field)
    window.setContentView(root)
    check window.makeFirstResponder(field)

    field.selectedRange = initTextRange(0, 0)
    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord, modifiers: {kmControl})
    )
    check field.selectedRange == initTextRange(3, 0)

    check window.dispatchKeyDown(
      KeyEvent(
        key: keyArrowRight, keyCode: keyArrowRight.ord, modifiers: {kmShift, kmControl}
      )
    )
    check field.selectedRange == initTextRange(3, 4)

  test "control character text input after command shortcuts is ignored":
    let
      window = newWindow("Text control input", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abcdef", frame = rect(10, 10, 180, 24))

    window.setKeyBindingProfile(kbpMacOS)
    root.addSubview(field)
    window.setContentView(root)
    check window.makeFirstResponder(field)
    field.selectedRange = initTextRange(6, 0)

    check window.dispatchKeyDown(
      KeyEvent(key: keyA, keyCode: keyA.ord, modifiers: {kmControl})
    )
    check field.selectedRange == initTextRange(0, 0)

    discard window.dispatchKeyDown(KeyEvent(text: "\x01", keyCode: 0))
    check field.stringValue == "abcdef"
    check field.selectedRange == initTextRange(0, 0)

  test "select all shortcut selects and replaces the full value":
    let
      window = newWindow("Text select all", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abcdef", frame = rect(10, 10, 140, 24))

    root.addSubview(field)
    window.setContentView(root)
    check window.makeFirstResponder(field)
    field.selectedRange = initTextRange(2, 0)

    check window.dispatchKeyDown(
      KeyEvent(key: keyA, keyCode: keyA.ord, modifiers: shortcutModifiers())
    )
    check field.selectedRange == initTextRange(0, 6)

    check window.dispatchKeyDown(KeyEvent(text: "q", key: keyQ, keyCode: keyQ.ord))
    check field.stringValue == "q"
    check field.selectedRange == initTextRange(1, 0)

  test "paste shortcut inserts provider-backed general pasteboard text":
    let
      pasteboard = generalPasteboard()
      previousProvider = pasteboard.provider
      provider = newTextFieldPasteboardProvider("clip")
      window = newWindow("Text paste", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("az", frame = rect(10, 10, 140, 24))

    pasteboard.provider = nil
    pasteboard.clearContents()
    pasteboard.provider = provider
    root.addSubview(field)
    window.setContentView(root)
    check window.makeFirstResponder(field)
    field.selectedRange = initTextRange(1, 0)

    check window.dispatchKeyDown(
      KeyEvent(key: keyV, keyCode: keyV.ord, modifiers: shortcutModifiers())
    )
    check field.stringValue == "aclipz"
    check field.selectedRange == initTextRange(5, 0)

    pasteboard.provider = nil
    pasteboard.clearContents()
    pasteboard.provider = previousProvider

  test "mouse down focuses text field and places caret at clicked position":
    let
      window = newWindow("Text mouse", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abcdef", frame = rect(10, 10, 140, 24))

    root.addSubview(field)
    window.setContentView(root)

    check window.mouseDownAt(
      field.pointToWindow(field.layoutManager().characterRect(1).center())
    )
    check window.firstResponder == window.fieldEditor()
    check window.fieldEditorClient() == field
    check field.currentEditor == window.fieldEditor()
    check window.fieldEditor().superview == field
    check field.isFocused
    check not field.isFocusVisible
    check field.isEditing
    check field.selectedRange == initTextRange(1, 0)

    check window.makeFirstResponder(field)
    check window.firstResponder == window.fieldEditor()
    check field.isFocused
    check field.isFocusVisible
    check window.fieldEditor().isFocusVisible

    check window.mouseDownAt(
      field.pointToWindow(field.layoutManager().characterRect(2).center())
    )
    check window.firstResponder == window.fieldEditor()
    check window.fieldEditorClient() == field
    check field.currentEditor == window.fieldEditor()
    check window.fieldEditor().superview == field
    check field.isFocused
    check not field.isFocusVisible
    check not window.fieldEditor().isFocusVisible
    check field.isEditing

  test "first click selects text field shows selection ring and starts cursor blink":
    let
      window = newWindow("Text click selection", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abcdef", frame = rect(10, 10, 140, 24))
      inspector = newViewInspector(root)
      ringStyle = initSelectionRingStyle(
        strokeColor = color(0.95, 0.12, 0.35, 1.0),
        lineWidth = 5.0'f32,
        cornerRadius = 6.0'f32,
        insets = insets(2.0'f32),
      )

    inspector.selectionRingStyle = ringStyle
    root.addSubview(field)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(20, 20), timestamp = 10.0)
    let editor = window.fieldEditor()
    check inspector.selectedView == field
    check window.firstResponder == editor
    check window.fieldEditorClient() == field
    check field.currentEditor == editor
    check field.isFocused
    check not field.isFocusVisible
    check editor.insertionPointVisible
    check window.animationScheduler().animationCount == 1

    let nodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check nodes.renderedSelectionRingInView(field, ringStyle)

    check window.animationScheduler().tick(initDuration(milliseconds = 916)) == 1
    check editor.insertionPointVisible
    check window.animationScheduler().tick(initDuration(milliseconds = 1)) == 1
    check not editor.insertionPointVisible

  test "tab focus starts text field cursor blink":
    let
      window = newWindow("Text tab blink", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      button = newButton("Before", frame = rect(10, 10, 80, 28))
      field = newTextField("abcdef", frame = rect(100, 10, 120, 24))

    root.addSubview(button)
    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(button)
    check window.animationScheduler().animationCount == 0

    check window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    let editor = window.fieldEditor()
    check window.firstResponder == editor
    check window.fieldEditorClient() == field
    check field.currentEditor == editor
    check field.isFocused
    check field.isFocusVisible
    check editor.insertionPointVisible
    check window.animationScheduler().animationCount == 1

    check window.animationScheduler().tick(initDuration(milliseconds = 916)) == 1
    check editor.insertionPointVisible
    check window.animationScheduler().tick(initDuration(milliseconds = 1)) == 1
    check not editor.insertionPointVisible

  test "direct text field mouse down focuses and blinks field editor caret":
    let
      window = newWindow("Direct text mouse", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abcdef", frame = rect(10, 10, 140, 24))

    root.addSubview(field)
    window.setContentView(root)

    check field.handleMouse(
      mouseDown(), MouseEvent(location: initPoint(10, 12), button: mbPrimary)
    )
    let editor = window.fieldEditor()
    check window.firstResponder == editor
    check window.fieldEditorClient() == field
    check field.currentEditor == editor
    check editor.superview == field
    check field.isFocused
    check not field.isFocusVisible
    check editor.insertionPointVisible
    check window.animationScheduler().animationCount == 1

    check window.animationScheduler().tick(initDuration(milliseconds = 1000)) == 1
    check not editor.insertionPointVisible

    editor.setCursor(2)
    check editor.insertionPointVisible

    check window.makeFirstResponder(nil)
    check window.animationScheduler().animationCount == 0
    check editor.insertionPointVisible

  test "empty text field edit mode blinks and renders caret":
    let
      window = newWindow("Empty text blink", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("", frame = rect(10, 10, 140, 24))

    root.addSubview(field)
    window.setContentView(root)

    check window.mouseDownAt(initPoint(20, 20), timestamp = 10.0)
    let editor = window.fieldEditor()
    check window.firstResponder == editor
    check window.fieldEditorClient() == field
    check field.currentEditor == editor
    check editor.superview == field
    check field.isEditing
    check editor.insertionPointVisible
    check window.animationScheduler().animationCount == 1
    check editor.frame().size.width > 1.0'f32
    check editor.frame().size.height > 0.0'f32

    let visibleNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check visibleNodes.renderedCaretInView(field, field.textColor())

    check window.animationScheduler().tick(initDuration(milliseconds = 1000)) == 1
    check not editor.insertionPointVisible
    let hiddenNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check not hiddenNodes.renderedCaretInView(field, field.textColor())

  test "field editor keeps blinking after deleting last character":
    let
      window = newWindow("Delete to empty blink", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("a", frame = rect(10, 10, 140, 24))

    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    let editor = window.fieldEditor()
    check editor.stringValue == "a"
    check editor.insertionPointVisible
    check window.animationScheduler().animationCount == 1

    check window.dispatchKeyDown(KeyEvent(key: keyBackspace, keyCode: keyBackspace.ord))
    check editor.stringValue == ""
    check field.stringValue == ""
    check editor.insertionPointVisible
    check window.animationScheduler().animationCount == 1
    check editor.frame().size.width > 1.0'f32
    check editor.frame().size.height > 0.0'f32

    let visibleNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check visibleNodes.renderedCaretInView(field, field.textColor())

    check window.animationScheduler().tick(initDuration(milliseconds = 1000)) == 1
    check not editor.insertionPointVisible
    let hiddenNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check not hiddenNodes.renderedCaretInView(field, field.textColor())
    check window.animationScheduler().tick(initDuration(milliseconds = 1000)) == 1
    check editor.insertionPointVisible
    let visibleAgainNodes = window.buildRenders()[DefaultDrawLevel].resolvedNodes()
    check visibleAgainNodes.renderedCaretInView(field, field.textColor())

  test "return ends field editor editing and sends text field action":
    let
      window = newWindow("Text return", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abc", frame = rect(10, 10, 140, 24))
      action = actionSelector("textFieldReturnAction")

    var actionCount = 0

    proc onReturn(sender: DynamicAgent) =
      check sender == DynamicAgent(field)
      inc actionCount

    field.target = newActionTarget(action, onReturn)
    field.action = action
    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    check window.firstResponder == window.fieldEditor()
    check window.fieldEditor().superview == field
    check window.dispatchKeyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
    check actionCount == 1
    check not field.isEditing
    check field.currentEditor.isNil
    check window.fieldEditor().superview.isNil
    check not field.isFocused
    check window.firstResponder != window.fieldEditor()

  test "return action can refocus text field and keep caret blinking":
    let
      window = newWindow("Text return refocus", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abc", frame = rect(10, 10, 140, 24))
      action = actionSelector("textFieldReturnRefocusAction")

    var actionCount = 0

    proc onReturn(sender: DynamicAgent) =
      check sender == DynamicAgent(field)
      inc actionCount
      field.text = ""
      discard window.makeFirstResponder(field)

    field.target = newActionTarget(action, onReturn)
    field.action = action
    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    check window.dispatchKeyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
    let editor = window.fieldEditor()
    check actionCount == 1
    check field.isEditing
    check field.currentEditor == editor
    check window.firstResponder == editor
    check window.fieldEditorClient() == field
    check editor.superview == field
    check editor.stringValue == ""
    check editor.insertionPointVisible
    check window.animationScheduler().animationCount == 1

    check window.animationScheduler().tick(initDuration(milliseconds = 1000)) == 1
    check not editor.insertionPointVisible

  test "validateEditing syncs field editor text without ending editing":
    let
      window = newWindow("Validate editing", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abc", frame = rect(10, 10, 140, 24))
      spy = TextFieldChangeSpy()

    field.connect(textDidChange, spy, rememberTextFieldChange)
    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    let editor = field.currentEditor
    check editor == window.fieldEditor()

    TextView(editor).insertTextValue("draft")
    check spy.changeCount == 0
    check field.validateEditing()
    check spy.changeCount == 1
    check field.currentEditor == editor
    check window.firstResponder == editor
    check field.stringValue == "draft"

  test "abortEditing cancels field editor text and clears first responder":
    let
      window = newWindow("Abort editing", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abc", frame = rect(10, 10, 140, 24))

    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    let editor = field.currentEditor
    TextView(editor).insertTextValue("draft")

    check field.abortEditing()
    check field.stringValue == "abc"
    check field.currentEditor.isNil
    check editor.superview.isNil
    check window.firstResponder.isNil

  test "sendsActionOnEndEditing sends action before tab key-view movement":
    let
      window = newWindow("End editing action", frame = rect(0, 0, 260, 120))
      root = newView(frame = rect(0, 0, 260, 120))
      first = newTextField("one", frame = rect(10, 10, 100, 24))
      second = newTextField("two", frame = rect(10, 44, 100, 24))
      action = actionSelector("textFieldEndEditingAction")

    var actionCount = 0

    proc onEndEditing(sender: DynamicAgent) =
      check sender == DynamicAgent(first)
      inc actionCount

    first.textFieldCell().sendsActionOnEndEditing = true
    first.target = newActionTarget(action, onEndEditing)
    first.action = action
    root.addSubview(first)
    root.addSubview(second)
    window.setContentView(root)

    check window.makeFirstResponder(first)
    check window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    check actionCount == 1
    check window.fieldEditorClient() == second

  test "text field cells can provide a custom field editor":
    let
      window = newWindow("Custom editor", frame = rect(0, 0, 240, 120))
      root = newView(frame = rect(0, 0, 240, 120))
      field = newTextField("abc", frame = rect(10, 10, 140, 24))
      customEditor = newFieldEditor()
      customCell = newCustomEditorTextFieldCell(customEditor)

    field.setCell(customCell)
    root.addSubview(field)
    window.setContentView(root)

    check window.makeFirstResponder(field)
    check window.firstResponder == customEditor
    check window.fieldEditorClient() == field
    check field.currentEditor == customEditor
    check customEditor.superview == field
    check customEditor.selectedRange == initTextRange(0, 3)
