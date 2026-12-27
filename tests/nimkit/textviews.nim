import std/[random, sequtils, strutils, unicode, unittest]

from figdraw import len, `[]`, nkRectangle, flColor

import merenda/nimkit
import merenda/nimkit/text/textruneutils

const TextGeometryEpsilon = 0.01'f32

type TestPasteboardProvider = ref object of DynamicAgent
  text: string
  clearCount: int
  writtenText: seq[string]

type SmartInsertionStorage = ref object of TextStorage
  reported: string

method storageString(storage: SmartInsertionStorage): string =
  storage.reported

proc referenceSmartInsertion(
    source: string, selected: TextRange, insertion: string
): string =
  result = insertion
  if insertion.len == 0:
    return
  let
    inserted = utf8RunesForText(insertion)
    text = utf8RunesForText(source)
    first = int(selected.location)
    last = selected.maxIndex
  if inserted.len == 0:
    return
  if first > 0 and first <= text.len and text[first - 1].isWordRune and
      inserted[0].isWordRune:
    result = " " & result
  if last < text.len and text[last].isWordRune and inserted[inserted.len - 1].isWordRune:
    result.add ' '

type TextViewDelegateSpy = ref object of DynamicAgent
  allowBegin: bool
  allowChange: bool
  beginRequests: int
  didBegin: int
  didEnd: int
  shouldChanges: int
  didChanges: int
  selections: seq[seq[TextRange]]
  completions: seq[string]
  clickedLinks: seq[string]
  validation: bool
  hasValidation: bool
  serviceRequests: seq[TextServiceRequest]
  serviceResponse: TextServiceResponse

type TextViewCheckerSpy = ref object of DynamicAgent
  checkingResults: seq[TextCheckingResult]
  dataResults: seq[TextCheckingResult]

type TextUndoReentrySpy = ref object of DynamicAgent
  view: TextView
  replacement: TextStorage
  manager: UndoManager

proc changeUndoStorage(spy: TextUndoReentrySpy, sender: DynamicAgent) {.slot.} =
  discard sender
  if not spy.view.isNil:
    let view = spy.view
    spy.view = nil
    if not spy.replacement.isNil:
      view.textStorage = spy.replacement
    if not spy.manager.isNil:
      view.textStorage().undoManager = spy.manager

type TextCommandSpy = ref object of DynamicAgent
  selectors: seq[string]
  handled: seq[bool]

proc checkClose(actual, expected: float32) =
  check abs(actual - expected) <= TextGeometryEpsilon

proc caretPoint(textView: TextView, index: int): Point =
  let caret = textView.layoutManager().caretRect(index)
  initPoint(caret.origin.x, caret.origin.y + caret.size.height * 0.5'f32)

proc rememberTextCommand(
    spy: TextCommandSpy, selector: CommandSelector, handled: bool
) {.slot.} =
  spy.selectors.add $selector.name
  spy.handled.add handled

protocol TestPasteboardProviderProtocol of PasteboardProviderProtocol:
  method pasteboardTypes(
      provider: TestPasteboardProvider, pasteboard: Pasteboard
  ): seq[string] =
    if provider.text.len > 0:
      result.add PasteboardTypeString

  method stringForPasteboardType(
      provider: TestPasteboardProvider, request: PasteboardTypeRequest
  ): string =
    if request.kind == PasteboardTypeString: provider.text else: ""

  method setStringForPasteboardType(
      provider: TestPasteboardProvider, request: PasteboardStringRequest
  ): bool =
    if request.kind != PasteboardTypeString:
      return false
    provider.text = request.value
    provider.writtenText.add request.value
    true

  method clearPasteboardContents(
      provider: TestPasteboardProvider, pasteboard: Pasteboard
  ): bool =
    provider.text = ""
    inc provider.clearCount
    true

proc newTestPasteboardProvider(text = ""): TestPasteboardProvider =
  result = TestPasteboardProvider(text: text)
  discard result.withProtocol(TestPasteboardProviderProtocol)

protocol TextViewDelegateSpyProtocol of TextViewDelegateProtocol:
  method tvShouldBeginEdit(spy: TextViewDelegateSpy, textView: TextView): bool =
    discard textView
    inc spy.beginRequests
    spy.allowBegin

  method tvDidBeginEdit(spy: TextViewDelegateSpy, textView: TextView) =
    discard textView
    inc spy.didBegin

  method tvDidEndEdit(spy: TextViewDelegateSpy, textView: TextView) =
    discard textView
    inc spy.didEnd

  method tvShouldChange(
      spy: TextViewDelegateSpy,
      textView: TextView,
      range: TextRange,
      replacement: TextStorage,
  ): bool =
    discard textView
    discard range
    discard replacement
    inc spy.shouldChanges
    spy.allowChange

  method tvDidChange(spy: TextViewDelegateSpy, textView: TextView, range: TextRange) =
    discard textView
    discard range
    inc spy.didChanges

  method tvSelectionChanged(
      spy: TextViewDelegateSpy, textView: TextView, ranges: seq[TextRange]
  ) =
    discard textView
    spy.selections.add ranges

  method tvCompletions(
      spy: TextViewDelegateSpy, textView: TextView, prefix: string, range: TextRange
  ): seq[string] =
    discard textView
    discard prefix
    discard range
    spy.completions

  method tvClickedLink(
      spy: TextViewDelegateSpy, textView: TextView, link: string, range: TextRange
  ): bool =
    discard textView
    discard range
    spy.clickedLinks.add link
    true

  method tvValidateCommand(
      spy: TextViewDelegateSpy, textView: TextView, action: ActionSelector
  ): bool =
    discard textView
    discard action
    if spy.hasValidation:
      return spy.validation
    false

  method tvPerformService(
      spy: TextViewDelegateSpy, textView: TextView, request: TextServiceRequest
  ): TextServiceResponse =
    discard textView
    spy.serviceRequests.add request
    spy.serviceResponse

protocol TextViewCheckerSpyProtocol of TextViewCheckingProtocol:
  method tvCheckingResults(
      spy: TextViewCheckerSpy, textView: TextView, range: TextRange
  ): seq[TextCheckingResult] =
    discard textView
    discard range
    spy.checkingResults

  method tvDataDetections(
      spy: TextViewCheckerSpy, textView: TextView, range: TextRange
  ): seq[TextCheckingResult] =
    discard textView
    discard range
    spy.dataResults

proc newTextViewDelegateSpy(
    allowBegin = true, allowChange = true
): TextViewDelegateSpy =
  result = TextViewDelegateSpy(allowBegin: allowBegin, allowChange: allowChange)
  discard result.withProtocol(TextViewDelegateSpyProtocol)

proc newTextViewCheckerSpy(): TextViewCheckerSpy =
  result = TextViewCheckerSpy()
  discard result.withProtocol(TextViewCheckerSpyProtocol)

suite "nimkit text views":
  test "default marked text preserves the foreground and supports an explicit override":
    let textView = newTextView("abc", frame = rect(0, 0, 160, 24))
    let foreground = color(0.9, 0.8, 0.7, 1)
    textView.richText = false
    textView.textColor = foreground
    textView.selectedRange = initTextRange(1, 1)
    textView.setMarkedTextValue("かな", initTextRange(2, 0), initTextRange(0, 0))
    let marked = textView.displayedTextAttributesForTesting(1)
    check marked.foregroundColor == foreground
    check marked.underline
    var custom = defaultTextAttributes(color(0.2, 0.4, 0.8, 1))
    custom.underline = true
    textView.markedTextAttributes = custom
    check textView.displayedTextAttributesForTesting(1).foregroundColor ==
      custom.foregroundColor

  test "rich text drawing reuses the managed layout":
    let textView = newTextView("Cached rich text")
    textView.frame = rect(0.0, 0.0, 240.0, 80.0)

    check not textView.layoutManager().hasValidLayout()
    discard buildRenders(textView)
    check textView.layoutManager().hasValidLayout()

    discard buildRenders(textView)
    check textView.layoutManager().hasValidLayout()

  test "selection color follows the theme until explicitly overridden":
    let
      textView = newTextView("Selected", frame = rect(0, 0, 240, 60))
      customSelection = color(0.2, 0.8, 0.4, 0.5)
      firstColor = color(0.7, 0.2, 0.5, 0.6)
      secondColor = color(0.2, 0.3, 0.8, 0.7)
    var first = initAppearance()
    first[srTextView, StyleSelectionColor] = firstColor
    var second = initAppearance()
    second[srTextView, StyleSelectionColor] = secondColor
    textView.appearance = first
    check textView.selectionColor == firstColor
    textView.appearance = second
    check textView.selectionColor == secondColor
    textView.selectionColor = customSelection
    textView.appearance = first
    check textView.selectionColor == customSelection
    textView.clearSelectionColorOverride()
    check textView.selectionColor == firstColor

  test "content backgrounds keep the theme's selection hue but stay readable":
    let
      textView = newTextView("Selected", frame = rect(0, 0, 240, 60))
      opaqueSelection = color(0.34, 0.18, 0.23, 0.92)
    var appearance = initAppearance()
    appearance[srTextView, StyleSelectionColor] = opaqueSelection
    textView.appearance = appearance
    check textView.selectionColor == opaqueSelection
    textView.backgroundColor = color(1, 1, 1, 1)
    let light = textView.selectionColor
    textView.backgroundColor = color(0.12, 0.12, 0.13, 1)
    let dark = textView.selectionColor
    for adapted in [light, dark]:
      check adapted.a < 0.5'f32
      check abs(adapted.hsl().h - opaqueSelection.hsl().h) < 1.0'f32
    check dark.a > light.a
    let custom = color(0.2, 0.8, 0.4, 0.5)
    textView.selectionColor = custom
    check textView.selectionColor == custom

  test "a margin bar can mark the selection in place of the highlight":
    let
      textView =
        newTextView("First line\nSecond line\nThird", frame = rect(0, 0, 240, 90))
      selection = color(0.2, 0.4, 0.9, 0.5)
    var container = textView.textContainer()
    container.insets = insets(4, 28)
    textView.textContainer = container
    textView.selectionColor = selection
    textView.selectedRange = initTextRange(11, 11)
    let lineHeight = textView.characterRect(11).size.height

    proc painted(fillColor: Color): seq[Rect] =
      for node in buildRenders(textView)[DefaultDrawLevel].nodes:
        if node.kind == nkRectangle and node.fill.kind == flColor and
            node.fill.color == fillColor.rgba:
          result.add rect(
            node.screenBox.x, node.screenBox.y, node.screenBox.w, node.screenBox.h
          )

    check painted(selection).len > 0
    textView.selectionDisplay = tsdMarginBar
    var bar = selection
    bar.a = 1
    let bars = painted(bar)
    check painted(selection).len == 0
    require bars.len == 1
    # The bar sits in the left margin, beside just the selected line.
    check bars[0].maxX < 28
    check abs(bars[0].size.height - lineHeight) < 1
    check bars[0].minY >= lineHeight - 1

  test "text view inserts and replaces selected text":
    let textView = newTextView("abcdef", frame = rect(0, 0, 160, 24))

    textView.selectedRange = initTextRange(2, 2)
    discard textView.send(insertText(), "XY")

    check textView.stringValue == "abXYef"
    check textView.selectedRange == initTextRange(4, 0)

  test "text views accept Option-generated and composed characters":
    let
      window = newWindow("International input", frame = rect(0, 0, 240, 120))
      view = newTextView("", frame = rect(0, 0, 240, 120))
    defer:
      window.close()
    window.setContentView(view)
    require window.makeFirstResponder(view)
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
    check view.stringValue == "[]•ü"

  test "text view delete and movement commands update selection":
    let textView = newTextView("one two", frame = rect(0, 0, 160, 24))

    textView.selectedRange = initTextRange(7, 0)
    discard textView.send(moveWordLeft(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(4, 0)

    discard
      textView.send(deleteWordForward(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.stringValue == "one "
    check textView.selectedRange == initTextRange(4, 0)

    discard textView.send(deleteBackward(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.stringValue == "one"
    check textView.selectedRange == initTextRange(3, 0)

  test "text view keeps attributed storage":
    let
      textView = newTextView("abc", frame = rect(0, 0, 160, 24))
      accent = defaultTextAttributes(color(0.9, 0.1, 0.1))

    textView.textStorage().setAttributes(initTextRange(0, 3), accent)
    textView.selectedRange = initTextRange(1, 1)
    discard textView.send(insertText(), "Z")

    check textView.stringValue == "aZc"
    check textView.textStorage().attributesAt(1) == accent

  test "text view uses explicit typing attributes for inserted text":
    let
      textView = newTextView("abc", frame = rect(0, 0, 160, 24))
      accent = TextAttributes(
        foregroundColor: color(0.2, 0.4, 0.8), fontSize: 15.0, underline: true
      )

    textView.selectedRange = initTextRange(1, 0)
    textView.typingAttributes = accent
    discard textView.send(insertText(), "Z")

    check textView.stringValue == "aZbc"
    check textView.textStorage().attributesAt(1) == accent

  test "text view insertion at styled run end inherits previous attributes":
    let
      textView = newTextView("Title\nBody", frame = rect(0, 0, 200, 80))
      titleAttributes = defaultTextAttributes(color(0.95, 0.42, 0.78), 18.0)

    textView.textStorage().setAttributes(initTextRange(0, 5), titleAttributes)
    textView.selectedRange = initTextRange(5, 0)
    textView.insertTextValue("!")

    check textView.stringValue == "Title!\nBody"
    check textView.textStorage().attributesAt(5) == titleAttributes

  test "text view marked text replaces selection and commits through insert text":
    let textView = newTextView("abcd", frame = rect(0, 0, 160, 24))

    textView.selectedRange = initTextRange(1, 2)
    textView.setMarkedTextValue("XY", initTextRange(1, 0), initTextRange(0, 0))

    check textView.hasMarkedText
    check textView.markedRange == initTextRange(1, 2)
    check textView.selectedRange == initTextRange(2, 0)
    check textView.stringValue == "aXYd"

    textView.insertTextValue("Z")
    check not textView.hasMarkedText
    check textView.stringValue == "aZd"
    check textView.selectedRange == initTextRange(2, 0)
    check textView.undoText()
    check textView.stringValue == "abcd"
    check textView.selectedRange == initTextRange(1, 2)

  test "rejected marked text leaves the active value and mark unchanged":
    let
      textView = newTextView("abcd", frame = rect(0, 0, 160, 24))
      delegate = newTextViewDelegateSpy(allowChange = false)
    textView.delegate = DynamicAgent(delegate)
    textView.selectedRange = initTextRange(1, 2)
    textView.setMarkedTextValue("XY", initTextRange(1, 0), initTextRange(0, 0))
    check textView.stringValue == "abcd"
    check not textView.hasMarkedText
    check not textView.undoText()
    delegate.allowChange = true
    textView.setMarkedTextValue("XY", initTextRange(1, 0), initTextRange(0, 0))
    check textView.hasMarkedText
    check textView.stringValue == "aXYd"

  test "text view exposes text input client marked text geometry":
    let
      textView = newTextView("abcd", frame = rect(12, 18, 180, 48))
      accent = defaultTextAttributes(color(0.1, 0.3, 0.8), 14.0)

    textView.textStorage().setAttributes(initTextRange(1, 2), accent)
    textView.selectedRange = initTextRange(1, 2)
    textView.setMarkedTextValue("XY", initTextRange(1, 0), initTextRange(0, 0))

    let
      substring = textView.attributedSubstringForRange(initTextRange(1, 2))
      firstRect = textView.firstRectForCharacterRange(initTextRange(1, 1))
      index = textView.characterIndexForPoint(
        initPoint(
          firstRect.origin.x + firstRect.size.width * 0.5'f32,
          firstRect.origin.y + firstRect.size.height * 0.5'f32,
        )
      )

    check textView.hasMarkedText
    check textView.markedRange == initTextRange(1, 2)
    check textView.selectedRange == initTextRange(2, 0)
    check textView.send(textInputHasMarkedText(), ()) == true
    check textView.send(textInputSelectedRange(), ()) == initTextRange(2, 0)
    check substring.stringValue() == "XY"
    check textView
      .send(textInputAttributedSubstringForRange(), initTextRange(1, 2))
      .stringValue() == "XY"
    check substring.attributesAt(0).foregroundColor == accent.foregroundColor
    check "foregroundColor" in textView.validAttributesForMarkedText()
    check not firstRect.isEmpty
    check index == 1

  test "text view undo and redo restore text and selection":
    let textView = newTextView("abc", frame = rect(0, 0, 160, 24))

    textView.selectedRange = initTextRange(3, 0)
    textView.insertTextValue("d")

    check textView.stringValue == "abcd"
    check textView.selectedRange == initTextRange(4, 0)
    check textView.undoText()
    check textView.stringValue == "abc"
    check textView.selectedRange == initTextRange(3, 0)
    check textView.redoText()
    check textView.stringValue == "abcd"
    check textView.selectedRange == initTextRange(4, 0)

  test "formatting a mixed selection preserves other styles and undoes as one edit":
    let view = newTextView("abcd")
    view.selectedRange = initTextRange(1, 2)
    require view.toggleTextFormat(tfBold)
    view.selectedRange = initTextRange(0, 2)
    require view.toggleTextFormat(tfItalic)
    let mixed = view.textStorage().attributeRuns()
    require view.toggleTextFormat(tfBold)
    check view.selectedRange == initTextRange(0, 2)
    check view.textStorage().attributesAt(0).textFormats() == {tfBold, tfItalic}
    check view.textStorage().attributesAt(2).textFormats() == {tfBold}
    require view.undoText()
    check view.textStorage().attributeRuns() == mixed
    require view.redoText()
    require view.toggleTextFormat(tfBold)
    check view.textStorage().attributesAt(1).textFormats() == {tfItalic}
    view.setCursor(4)
    require view.toggleTextFormat(tfUnderline)
    view.insertTextValue("!")
    check view.textStorage().attributesAt(4).hasUnderline
    check not view.textStorage().attributesAt(3).hasUnderline
    view.richText = false
    check not view.toggleTextFormat(tfBold)

  test "undo preserves separate recorded states across unrecorded text changes":
    let textView = newTextView("abc")
    textView.insertTextValue("d")
    textView.textStorage().stringValue = "X"
    textView.selectedRange = initTextRange(1, 0)
    textView.insertTextValue("y")
    check textView.stringValue == "Xy"
    check textView.undoText()
    check textView.stringValue == "X"
    check textView.undoText()
    check textView.stringValue == "abc"
    check textView.redoText()
    check textView.stringValue == "abcd"
    check textView.redoText()
    check textView.stringValue == "Xy"

  test "undo restores replacements crossing differently styled runs":
    let
      textView = newTextView("abcdef")
      red = defaultTextAttributes(color(0.9, 0.1, 0.2))
      blue = defaultTextAttributes(color(0.1, 0.2, 0.9))
    textView.textStorage().setAttributes(initTextRange(0, 3), red)
    textView.textStorage().setAttributes(initTextRange(3, 3), blue)
    let originalRuns = textView.textStorage().attributeRuns()
    textView.selectedRange = initTextRange(2, 2)
    textView.insertTextValue("X")
    let changedRuns = textView.textStorage().attributeRuns()
    check textView.stringValue == "abXef"
    check textView.undoText()
    check textView.stringValue == "abcdef"
    check textView.selectedRange == initTextRange(2, 2)
    check textView.textStorage().attributeRuns() == originalRuns
    check textView.redoText()
    check textView.stringValue == "abXef"
    check textView.textStorage().attributeRuns() == changedRuns

  test "undo preserves unrecorded attribute changes between edits":
    let
      textView = newTextView("a")
      accent = defaultTextAttributes(color(0.9, 0.1, 0.1))
      plain = textView.textStorage().attributesAt(0)
    textView.insertTextValue("b")
    textView.textStorage().setAttributes(initTextRange(0, 1), accent)
    textView.selectedRange = initTextRange(2, 0)
    textView.insertTextValue("c")
    check textView.undoText()
    check textView.stringValue == "ab"
    check textView.textStorage().attributesAt(0) == accent
    check textView.undoText()
    check textView.stringValue == "a"
    check textView.textStorage().attributesAt(0) == plain
    check textView.redoText()
    check textView.stringValue == "ab"
    check textView.textStorage().attributesAt(0) == plain
    check textView.redoText()
    check textView.stringValue == "abc"
    check textView.textStorage().attributesAt(0) == accent

  test "undo ignores unrecorded live changes and redo restores its recorded state":
    let textView = newTextView("a")
    textView.insertTextValue("b")
    textView.textStorage().stringValue = "external"
    check textView.undoText()
    check textView.stringValue == "a"
    check textView.redoText()
    check textView.stringValue == "ab"

  test "undo retains Unicode and malformed bytes across edits":
    let textView = newTextView("é😀\xffz")
    textView.selectedRange = initTextRange(1, 2)
    textView.insertTextValue("中")
    check textView.stringValue == "é中z"
    check textView.undoText()
    check textView.stringValue == "é😀\xffz"
    check textView.selectedRange == initTextRange(1, 2)
    check textView.redoText()
    check textView.stringValue == "é中z"

  test "external overlapping storage and its undo manager keep snapshot history":
    let
      red = defaultTextAttributes(color(0.9, 0.1, 0.2))
      blue = defaultTextAttributes(color(0.1, 0.2, 0.9))
      storage = newTextStorage(
        "abcdef",
        @[
          TextAttributeRun(range: initTextRange(0, 4), attributes: red),
          TextAttributeRun(range: initTextRange(1, 1), attributes: blue),
          TextAttributeRun(range: initTextRange(3, 3), attributes: blue),
        ],
      )
      originalRuns = storage.attributeRuns()
      manager = newUndoManager()
      textView = newTextView()
    defer:
      manager.clearAll()
    storage.undoManager = manager
    textView.textStorage = storage
    textView.selectedRange = initTextRange(2, 1)
    textView.insertTextValue("Z")
    check manager.undoCount == 1
    check textView.undoText()
    check textView.stringValue == "abcdef"
    check textView.textStorage().attributeRuns() == originalRuns
    check textView.redoText()
    check textView.stringValue == "abZdef"
    check manager.undoCount == 1

  test "undo handles storage replacement from a change observer":
    let
      textView = newTextView("a")
      replacement = newTextStorage("ab")
      spy = TextUndoReentrySpy(view: textView, replacement: replacement)
    textView.connect(textDidChange, spy, changeUndoStorage)
    textView.insertTextValue("b")
    check textView.stringValue == "ab"
    textView.insertTextValue("c")
    check textView.undoText()
    check textView.stringValue == "ab"
    check textView.undoText()
    check textView.stringValue == "a"
    check textView.redoText()
    check textView.stringValue == "ab"
    check textView.redoText()
    check textView.stringValue == "abc"

  test "undo handles an undo manager attached by a change observer":
    let
      textView = newTextView("a")
      manager = newUndoManager()
      spy = TextUndoReentrySpy(view: textView, manager: manager)
    defer:
      manager.clearAll()
    textView.connect(textDidChange, spy, changeUndoStorage)
    textView.insertTextValue("b")
    check manager.undoCount == 0
    textView.insertTextValue("c")
    check manager.undoCount == 1
    check textView.undoText()
    check textView.stringValue == "ab"
    check textView.undoText()
    check textView.stringValue == "a"
    check textView.redoText()
    check textView.stringValue == "ab"
    check textView.redoText()
    check textView.stringValue == "abc"
    check manager.undoCount == 1

  test "grouped snapshot history remains adjacent to delta edits":
    let textView = newTextView("a")
    textView.insertTextValue("b")
    textView.beginUndoGrouping()
    textView.insertTextValue("c")
    textView.insertTextValue("d")
    textView.endUndoGrouping()
    textView.insertTextValue("e")
    for expected in ["abcd", "ab", "a"]:
      check textView.undoText()
      check textView.stringValue == expected
    for expected in ["ab", "abcd", "abcde"]:
      check textView.redoText()
      check textView.stringValue == expected

  test "composition snapshot remains adjacent to earlier edits":
    let textView = newTextView("a")
    textView.insertTextValue("b")
    textView.selectedRange = initTextRange(1, 1)
    textView.setMarkedTextValue("XY", initTextRange(1, 0), initTextRange(0, 0))
    textView.insertTextValue("Z")
    check textView.stringValue == "aZ"
    check textView.undoText()
    check textView.stringValue == "ab"
    check textView.selectedRange == initTextRange(1, 1)
    check textView.undoText()
    check textView.stringValue == "a"
    check textView.redoText()
    check textView.stringValue == "ab"
    check textView.redoText()
    check textView.stringValue == "aZ"

  test "attributed paste snapshot remains adjacent to earlier edits":
    let
      textView = newTextView("a")
      pasteboard = pasteboardWithUniqueName()
      accent = defaultTextAttributes(color(0.9, 0.1, 0.2))
    textView.insertTextValue("b")
    require pasteboard.setTextStorage(
      PasteboardTypeTextStorage, newTextStorage("c", accent)
    )
    require textView.insertTextFromPasteboard(pasteboard)
    check textView.stringValue == "abc"
    check textView.textStorage().attributesAt(2) == accent
    check textView.undoText()
    check textView.stringValue == "ab"
    check textView.undoText()
    check textView.stringValue == "a"
    check textView.redoText()
    check textView.stringValue == "ab"
    check textView.redoText()
    check textView.stringValue == "abc"
    check textView.textStorage().attributesAt(2) == accent

  test "an unrecorded no-op preserves the redo branch":
    let textView = newTextView("a")
    textView.insertTextValue("b")
    check textView.undoText()
    check textView.stringValue == "a"
    textView.insertTextValue("")
    check textView.redoText()
    check textView.stringValue == "ab"

  test "a grouped edit after undo discards the redo branch":
    let textView = newTextView("a")
    textView.insertTextValue("b")
    textView.insertTextValue("c")
    check textView.undoText()
    check textView.stringValue == "ab"
    textView.beginUndoGrouping()
    textView.insertTextValue("d")
    textView.insertTextValue("e")
    textView.endUndoGrouping()
    check not textView.redoText()
    check textView.undoText()
    check textView.stringValue == "ab"
    check textView.undoText()
    check textView.stringValue == "a"
    check textView.redoText()
    check textView.stringValue == "ab"
    check textView.redoText()
    check textView.stringValue == "abde"

  test "text view delegate gates edits and receives lifecycle callbacks":
    let
      textView = newTextView("ab", frame = rect(0, 0, 160, 24))
      delegate = newTextViewDelegateSpy(allowBegin = true, allowChange = false)

    textView.delegate = DynamicAgent(delegate)
    textView.selectedRange = initTextRange(2, 0)
    textView.insertTextValue("x")

    check textView.stringValue == "ab"
    check delegate.beginRequests == 1
    check delegate.didBegin == 1
    check delegate.shouldChanges == 1
    check delegate.didChanges == 0

    delegate.allowChange = true
    textView.insertTextValue("x")
    textView.endEditing()

    check textView.stringValue == "abx"
    check delegate.didChanges == 1
    check delegate.didEnd == 1

  test "text view supports multiple and rectangular selection hooks":
    let textView = newTextView("alpha\nbeta\ngamma", frame = rect(0, 0, 240, 120))

    textView.selectionGranularity = tsgWord
    textView.selectRange(1, textView.selectionGranularity)
    check textView.selectedRange == initTextRange(0, 5)

    textView.allowsMultipleSelectedRanges = true
    textView.selectedRanges = @[initTextRange(0, 5), initTextRange(6, 4)]
    check textView.selectedRanges.len == 2

    textView.allowsRectangularSelection = true
    let rectSelection = textView.setRectangularSelection(
      textView.caretPoint(0), initPoint(200.0, textView.caretPoint(11).y)
    )
    check rectSelection.ranges.len >= 2
    textView.allowsRectangularSelection = false
    check textView.rectangularSelection.ranges.len == 0

  test "smart insertion streams neighbors with malformed UTF-8 parity":
    let view = newTextView()
    view.smartInsertDeleteEnabled = true
    view.allowsUndo = false
    var rng = initRand(0x7319)
    const alphabet = ['a', 'Z', '4', '_', ' ', '\0', '\xff', '\xc1', '\x80', '\xe2']
    for trial in 0 ..< 500:
      var source = newString(rng.rand(0 .. 12))
      var insertion = newString(rng.rand(0 .. 8))
      for ch in source.mitems:
        ch = alphabet[rng.rand(alphabet.high)]
      for ch in insertion.mitems:
        ch = alphabet[rng.rand(alphabet.high)]
      view.stringValue = source
      let
        total = view.textStorage().len
        first = rng.rand(0 .. total)
        count = rng.rand(0 .. total - first)
        selected = initTextRange(first, count)
        expected = referenceSmartInsertion(source, selected, insertion)
        model = newTextStorage(source)
      model.replace(selected, expected)
      view.selectedRange = selected
      view.insertTextValue(insertion)
      check view.stringValue == model.stringValue()

  test "smart insertion handles Unicode neighbors and clamped selections":
    for (position, length, insertion, expected) in [
      (1, 0, "X", "éX abc😀def"),
      (4, 0, "X", "éabc X😀def"),
      (8, 0, "X", "éabc😀def X"),
      (2, 4, "X", "éa X ef"),
      (2, 0, "λ", "éaλbc😀def"),
      (99, 3, "X", "éabc😀def X"),
    ]:
      let view = newTextView("éabc😀def")
      view.smartInsertDeleteEnabled = true
      view.selectedRange = initTextRange(position, length)
      view.insertTextValue(insertion)
      check view.stringValue == expected

  test "smart insertion uses gap and overridden storage string boundaries":
    let
      gapView = newTextView()
      customView = newTextView()
      custom = SmartInsertionStorage(reported: "a")
    gapView.textStorage = newTextGapStorage("abcd")
    gapView.smartInsertDeleteEnabled = true
    gapView.selectedRange = initTextRange(2, 0)
    gapView.insertTextValue("x")
    check gapView.stringValue == "ab x cd"

    custom.initTextStorageFields(" ")
    customView.textStorage = custom
    customView.smartInsertDeleteEnabled = true
    customView.selectedRange = initTextRange(1, 0)
    customView.insertTextValue("x")
    check custom.substring(initTextRange(0, custom.len)) == "  x"

  test "text view smart insert substitution and undo grouping are reusable":
    let textView = newTextView("helloworld", frame = rect(0, 0, 180, 24))

    textView.smartInsertDeleteEnabled = true
    textView.selectedRange = initTextRange(5, 0)
    textView.insertTextValue("big")
    check textView.stringValue == "hello big world"

    textView.stringValue = ""
    textView.substitutionOptions = {tsoSmartDashes}
    textView.insertTextValue("--")
    check textView.stringValue == "\226\128\148"

    textView.stringValue = ""
    textView.smartInsertDeleteEnabled = false
    textView.substitutionOptions = {}
    textView.beginUndoGrouping()
    textView.insertTextValue("a")
    textView.insertTextValue("b")
    textView.endUndoGrouping()
    check textView.stringValue == "ab"
    check textView.undoText()
    check textView.stringValue == ""

  test "text view find indicators checking and completion use pure contracts":
    let
      textView = newTextView(
        "alpha beta alpha https://example.test", frame = rect(0, 0, 260, 80)
      )
      replaceView = newTextView("one two one", frame = rect(0, 0, 200, 40))
      checker = newTextViewCheckerSpy()
      delegate = newTextViewDelegateSpy()

    let found = textView.showFindIndicators("alpha")
    check found == @[initTextRange(0, 5), initTextRange(11, 5)]
    check textView.findIndicators.len == 2

    check replaceView.replaceFirstText("one", "1")
    check replaceView.stringValue == "1 two one"
    check replaceView.replaceAllText("one", "1") == 1
    check replaceView.stringValue == "1 two 1"
    check replaceView.replaceAllText("1", "1") == 0

    checker.checkingResults =
      @[initTextCheckingResult(tckSpelling, initTextRange(6, 4), "spelling")]
    textView.textChecker = DynamicAgent(checker)
    textView.substitutionOptions = {tsoDataDetection}
    let checks = textView.checkText()
    textView.applyTextCheckingResults(checks)

    check checks.len == 2
    check textView.textStorage().attributesAt(6).underline
    check textView.textStorage().attributesAt(17).link == "https://example.test"

    textView.stringValue = "alp"
    textView.selectedRange = initTextRange(3, 0)
    delegate.completions = @["alphabet"]
    textView.delegate = DynamicAgent(delegate)
    let panel = textView.completeText()
    check panel.visible
    check textView.acceptCompletion()
    check textView.stringValue == "alphabet"

  test "text view search and URL detection preserve UTF-8 rune offsets":
    let textView =
      newTextView("λ alpha λ https://example.test/終", frame = rect(0, 0, 280, 80))

    check textView.findTextRanges("λ") == @[initTextRange(0, 1), initTextRange(8, 1)]
    let caseTextView = newTextView("α Alpha α ALPHA", frame = rect(0, 0, 220, 24))
    check caseTextView.findTextRanges("alpha", caseSensitive = false) ==
      @[initTextRange(2, 5), initTextRange(10, 5)]
    textView.substitutionOptions = {tsoDataDetection}
    let checks = textView.checkText()
    check checks.len == 1
    check checks[0].range == initTextRange(10, 22)
    check checks[0].link == "https://example.test/終"

    let malformedTextView = newTextView("a\xF0z", frame = rect(0, 0, 120, 24))
    check malformedTextView.findTextRanges("z") == @[initTextRange(2, 1)]

  test "text view exposes caret selection and paragraph editing attributes":
    let
      textView = newTextView("abc", frame = rect(0, 0, 160, 24))
      selectedAttributes = defaultTextAttributes(color(1.0, 1.0, 1.0, 1.0), 14.0)
      caretColor = color(0.9, 0.1, 0.2, 1.0)
      tabStop = initTextTabStop(48.0)
    var paragraph = initTextParagraphStyle(tabStops = [tabStop])

    paragraph.lineSpacing = 2.0
    textView.selectedTextAttributes = selectedAttributes
    textView.insertionPointColor = caretColor
    textView.insertionPointVisible = false
    textView.insertionPointBlinkPeriod = 0.25
    textView.markedTextAttributes = selectedAttributes
    textView.setParagraphStyle(initTextRange(0, 3), paragraph)
    textView.defaultParagraphStyle = paragraph
    textView.usesRuler = true
    textView.rulerVisible = true

    check textView.selectedTextAttributes == selectedAttributes
    check textView.insertionPointColor == caretColor
    check not textView.insertionPointVisible
    check textView.insertionPointBlinkPeriod == 0.25'f32
    check textView.markedTextAttributes == selectedAttributes
    check textView.paragraphStyleAt(1).tabStops.len == 1
    check textView.typingAttributes.paragraphStyle == paragraph
    check textView.rulerVisible

    textView.usesRuler = false
    check not textView.rulerVisible

  test "text view exposes accessibility parameterized text attributes":
    let textView = newTextView("Title\nBody", frame = rect(0, 0, 220, 90))
    var attributes = textView.textStorage().attributesAt(0)
    attributes.link = "https://example.test"
    attributes.fontName = "ExampleSans.ttf"
    attributes.fontSize = 18.0
    attributes.language = initLanguageTag("ja_JP.UTF-8")
    textView.textStorage().setAttributes(initTextRange(0, 5), attributes)
    textView.allowsMultipleSelectedRanges = true
    textView.selectedRanges = @[initTextRange(0, 5), initTextRange(6, 4)]

    let
      selectedRanges = textView.accessibilitySelectedTextRanges()
      visibleRange = textView.accessibilityVisibleCharacterRange()
      attributed =
        textView.accessibilityAttributedStringForRange(initAccessibilityTextRange(0, 5))
      rangeValue =
        textView.accessibilityAttributeValue(AccessibilityAttributeSelectedTextRanges)
      visibleValue = textView.accessibilityAttributeValue(
        AccessibilityAttributeVisibleCharacterRange
      )
      insertionLine =
        textView.accessibilityAttributeValue(AccessibilityAttributeInsertionPointLine)

    check selectedRanges ==
      @[initAccessibilityTextRange(0, 5), initAccessibilityTextRange(6, 4)]
    check visibleRange.length > 0
    check attributed.stringValue == "Title"
    check attributed.runs.len == 1
    check attributed.runs[0].attributes.anyIt(
      it.name == "link" and it.value == "https://example.test"
    )
    check attributed.runs[0].attributes.anyIt(
      it.name == "fontName" and it.value == "ExampleSans.ttf"
    )
    check attributed.runs[0].attributes.anyIt(
      it.name == "language" and it.value == "ja-JP"
    )
    check rangeValue.kind == avTextRanges
    check visibleValue.kind == avTextRange
    check insertionLine.kind == avInt
    check insertionLine.intValue == textView.lineForIndex(5)

  test "text view pagination ruler and stability snapshots are deterministic":
    let textView =
      newTextView("One\nTwo\nThree\nFour\nFive", frame = rect(0, 0, 140, 80))
    let tabStop = initTextTabStop(42.0)
    var paragraph = initTextParagraphStyle(tabStops = [tabStop])
    paragraph.firstLineHeadIndent = 12.0
    paragraph.headIndent = 8.0
    textView.setParagraphStyle(initTextRange(0, textView.textStorage().len), paragraph)

    let
      pageOptions = initTextPageLayoutOptions(
        pageSize = initSize(200.0, 36.0),
        contentInsets = insets(0.0),
        firstPageNumber = 1,
        displayScale = 1.0,
      )
      pages = textView.paginateTextView(pageOptions)
      ruler = textView.rulerMetrics(initTextRange(0, 3))
      scaleOne = textView.layoutStabilitySnapshot(
        TextLayoutStabilityOptions(
          displayScale: 1.0, fontSize: 12.0, pageOptions: pageOptions
        )
      )
      scaleTwo = textView.layoutStabilitySnapshot(
        TextLayoutStabilityOptions(
          displayScale: 2.0, fontSize: 12.0, pageOptions: pageOptions
        )
      )
      largerFont = textView.layoutStabilitySnapshot(
        TextLayoutStabilityOptions(
          displayScale: 1.0, fontSize: 18.0, pageOptions: pageOptions
        )
      )

    check pages.len >= 2
    check pages[0].pageNumber == 1
    check pages[0].lineFragments.len > 0
    check ruler.firstLineHeadIndent == 12.0'f32
    check ruler.headIndent == 8.0'f32
    check ruler.tabStops == @[tabStop]
    check scaleOne.lineFragments.len == scaleTwo.lineFragments.len
    check scaleOne.lineFragments[0].textRange == scaleTwo.lineFragments[0].textRange
    check largerFont.contentSize.height >= scaleOne.contentSize.height

  test "text view validates commands and dispatches clicked links":
    let
      textView = newTextView("link", frame = rect(0, 0, 160, 24))
      delegate = newTextViewDelegateSpy()
    var attributes = textView.textStorage().attributesAt(0)

    check not textView.validateTextCommand(actionSelector("copy"))
    textView.selectedRange = initTextRange(0, 4)
    check textView.validateTextCommand(actionSelector("copy"))
    check textView.validateTextCommand(actionSelector("cut"))

    textView.selectedRange = initTextRange(4, 0)
    textView.insertTextValue("!")
    check textView.validateTextCommand(actionSelector("undo"))

    attributes.link = "https://example.test"
    textView.textStorage().setAttributes(initTextRange(0, 4), attributes)
    delegate.hasValidation = true
    delegate.validation = true
    textView.delegate = DynamicAgent(delegate)
    check textView.clickTextAtPoint(textView.caretPoint(1))
    check delegate.clickedLinks == @["https://example.test"]

    delegate.hasValidation = true
    delegate.validation = false
    check not textView.validateTextCommand(actionSelector("paste"))
    delegate.validation = true
    check textView.validateTextCommand(actionSelector("paste"))

  test "text view copy cut and paste use the general pasteboard":
    let
      pasteboard = generalPasteboard()
      source = newTextView("abcd", frame = rect(0, 0, 160, 24))
      target = newTextView("zz", frame = rect(0, 0, 160, 24))

    pasteboard.clearContents()
    source.selectedRange = initTextRange(1, 2)

    check source.copyText()
    check pasteboard.stringForType(PasteboardTypeString) == "bc"

    target.selectedRange = initTextRange(1, 0)
    check target.pasteText()
    check target.stringValue == "zbcz"
    check target.selectedRange == initTextRange(3, 0)

    check source.cutText()
    check source.stringValue == "ad"
    check source.selectedRange == initTextRange(1, 0)

  test "plain text views normalize attributed paste while rich views retain it":
    let
      pasteboard = pasteboardWithUniqueName()
      attributes = defaultTextAttributes(color(0.7, 0.1, 0.2), 48)
      source = newTextStorage("ensureArrangement", attributes)
    require pasteboard.setTextStorage(PasteboardTypeTextStorage, source)
    for rich in [false, true]:
      let view = newTextView()
      view.richText = rich
      let typingAttributes = view.typingAttributes()
      require view.insertTextFromPasteboard(pasteboard)
      check view.stringValue() == "ensureArrangement"
      check view.textStorage().attributesAt(0) ==
        (if rich: attributes else: typingAttributes)

  test "text view services can replace selected attributed text":
    let
      textView = newTextView("abcdef", frame = rect(0, 0, 180, 40))
      delegate = newTextViewDelegateSpy()
      replacementAttributes = defaultTextAttributes(color(0.7, 0.1, 0.2), 13.0)

    delegate.serviceResponse = TextServiceResponse(
      handled: true,
      replacementRange: initTextRange(1, 3),
      replacement: newAttributedString("XYZ", replacementAttributes),
    )
    textView.delegate = DynamicAgent(delegate)
    textView.selectedRange = initTextRange(1, 3)

    let response = textView.performSelectedTextService()

    check response.handled
    check delegate.serviceRequests.len == 1
    check delegate.serviceRequests[0].stringValue == "bcd"
    check delegate.serviceRequests[0].attributedString.stringValue == "bcd"
    check textView.stringValue == "aXYZef"
    check textView.textStorage().attributesAt(1).foregroundColor ==
      replacementAttributes.foregroundColor

  test "text view rich transfer dragging and attachments use pure contracts":
    let
      source = newTextView("link image end", frame = rect(0, 0, 260, 80))
      target = newTextView("drop", frame = rect(0, 0, 260, 80))
      pasteboard = pasteboardWithUniqueName()

    var linkAttributes = source.textStorage().attributesAt(0)
    linkAttributes.link = "https://example.test"
    linkAttributes.underlineStyle = tldsSingle
    source.textStorage().setAttributes(initTextRange(0, 4), linkAttributes)

    var imageAttributes = source.textStorage().attributesAt(5)
    imageAttributes.attachment = initTextAttachment(
      identifier = "image-1",
      contentType = "image/png",
      fileName = "image.png",
      fileUrl = "file:///tmp/image.png",
    )
    source.textStorage().setAttributes(initTextRange(5, 5), imageAttributes)
    source.selectedRange = initTextRange(0, source.textStorage().len)

    check source.writeSelectionToPasteboard(
      pasteboard, [ttfPlainText, ttfAttributedText, ttfHTML, ttfURL, ttfFilePromise]
    )
    check pasteboard.stringForType(PasteboardTypeString) == "link image end"
    check pasteboard.attributedString().attributesAt(0).link == "https://example.test"
    check pasteboard.html().contains("link image end")
    check pasteboard.urlForType(PasteboardTypeUrl) == "https://example.test"
    check pasteboard.fileForType(PasteboardTypeFilePromise) == "image.png"

    let
      attachments = source.selectedAttachmentPresentations()
      images = source.selectedImageAttachments()
      promised = source.selectedFilePromiseAttachments()
    check attachments.len == 1
    check attachments[0].cell.attachment.identifier == "image-1"
    check images.len == 1
    check promised.len == 1

    let session = source.beginDraggingSelectedText(
      {dgoCopy}, pasteboardWithUniqueName().pasteboardName()
    )
    check not session.isNil
    check session.items().len >= 3
    check session.promisedFileItems().len == 1

    target.selectedRange = initTextRange(target.textStorage().len, 0)
    check session.performDraggingOperation(DynamicAgent(target), target.caretPoint(4))
    check target.stringValue == "droplink image end"

  test "text view contextual menu routes open link through selector commands":
    let
      textView = newTextView("link", frame = rect(0, 0, 180, 40))
      delegate = newTextViewDelegateSpy()
    var attributes = textView.textStorage().attributesAt(0)
    attributes.link = "https://example.test"
    textView.textStorage().setAttributes(initTextRange(0, 4), attributes)
    delegate.hasValidation = true
    delegate.validation = true
    textView.delegate = DynamicAgent(delegate)

    let
      menu = textView.contextualMenuForText(textView.caretPoint(1))
      item = menu[0]

    check item.title == "Open Link"
    check item.validate(Responder(textView))
    check item.perform(Responder(textView))
    check delegate.clickedLinks == @["https://example.test"]

  test "text view document controller helper opens attachment documents":
    let
      app = newApplication()
      controller = newDocumentController(app)
      document = newDocument("file:///tmp/image.png", "png")
      attachment = initTextAttachment(
        identifier = "image-1",
        contentType = "image/png",
        fileName = "image.png",
        fileUrl = "file:///tmp/image.png",
      )

    controller.addDocument(document)
    check controller.openAttachmentDocument(attachment, app) == document

  test "general pasteboard is named and can sync string data through a provider":
    let
      pasteboard = generalPasteboard()
      previousProvider = pasteboard.provider
      provider = newTestPasteboardProvider()
      target = newTextView("zz", frame = rect(0, 0, 160, 24))
      source = newTextView("abcd", frame = rect(0, 0, 160, 24))

    pasteboard.provider = nil
    pasteboard.clearContents()
    pasteboard.provider = provider
    check pasteboard == pasteboardWithName(GeneralPasteboardName)
    check pasteboardWithName(FindPasteboardName) ==
      pasteboardWithName(FindPasteboardName)
    check pasteboardWithUniqueName() != pasteboardWithUniqueName()

    provider.text = "clip"
    target.selectedRange = initTextRange(1, 0)
    check target.pasteText()
    check target.stringValue == "zclipz"
    check target.selectedRange == initTextRange(5, 0)

    source.selectedRange = initTextRange(1, 2)
    check source.copyText()
    check provider.writtenText[^1] == "bc"
    check pasteboard.availableTypeFromArray(
      [PasteboardTypeTextStorage, PasteboardTypeString]
    ) == PasteboardTypeTextStorage

    pasteboard.provider = nil
    pasteboard.clearContents()
    pasteboard.provider = previousProvider

  test "text view newline and tab commands insert text":
    let textView = newTextView("ab", frame = rect(0, 0, 160, 24))

    textView.selectedRange = initTextRange(1, 0)
    discard textView.send(insertNewline(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.stringValue == "a\nb"
    check textView.selectedRange == initTextRange(2, 0)

    discard textView.send(insertTab(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.stringValue == "a\n\tb"
    check textView.selectedRange == initTextRange(3, 0)

  test "text view dispatches key bindings and IME commands through selectors":
    let
      window = newWindow("Text command dispatch", frame = rect(0, 0, 260, 120))
      root = newView(frame = rect(0, 0, 260, 120))
      textView = newTextView("alpha\nbeta", frame = rect(12, 12, 180, 80))
      spy = TextCommandSpy()

    textView.connect(textCommandDispatched, spy, rememberTextCommand)
    root.addSubview(textView)
    window.setContentView(root)
    window.setKeyBindingProfile(kbpMacOS)

    textView.selectedRange = initTextRange(textView.textStorage().len, 0)
    check window.makeFirstResponder(textView)
    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowUp, keyCode: keyArrowUp.ord, modifiers: {kmCommand})
    )
    check textView.selectedRange == initTextRange(0, 0)

    doCommandBySelector(
      Responder(textView), moveToEndOfDocument(), DynamicAgent(textView)
    )
    check textView.selectedRange == initTextRange(textView.textStorage().len, 0)
    check spy.selectors[^2] == "moveToBeginningOfDocument"
    check spy.selectors[^1] == "moveToEndOfDocument"
    check spy.handled[^2] and spy.handled[^1]

  test "macOS control a and e cross wrapped lines but stop at hard breaks":
    let
      window = newWindow("Logical line movement", frame = rect(0, 0, 240, 400))
      root = newView(frame = rect(0, 0, 240, 400))
      line = "αβγ words ".repeat(12)
      value = "top\n" & line & "\n\nlast\n"
      first = "top\n".runeLen
      last = first + line.runeLen
      middle = first + 25
      textView = newTextView(value, frame = rect(12, 12, 100, 360))

    textView.textContainer = initTextContainer(
      initSize(100, 360),
      wraps = true,
      widthTracksTextView = true,
      heightTracksTextView = true,
    )
    root.addSubview(textView)
    window.setContentView(root)
    window.setKeyBindingProfile(kbpMacOS)
    require window.makeFirstResponder(textView)

    proc press(key: Key, modifiers: set[KeyModifier]) =
      check window.dispatchKeyDown(
        KeyEvent(key: key, keyCode: key.ord, modifiers: modifiers)
      )

    for gap in [false, true]:
      if gap:
        textView.textStorage = newTextGapStorage(value)
      textView.selectedRange = initTextRange(middle, 0)
      let manager = textView.layoutManager()
      check manager.caretRect(first).origin.y < manager.caretRect(middle).origin.y
      check manager.caretRect(middle).origin.y < manager.caretRect(last).origin.y

      press(keyE, {kmControl})
      check textView.selectedRange == initTextRange(last, 0)
      press(keyA, {kmControl})
      check textView.selectedRange == initTextRange(first, 0)

      textView.selectedRange = initTextRange(middle, 0)
      press(keyArrowRight, {kmCommand})
      check textView.insertionPoint < last
      check textView.insertionPoint > first
      press(keyArrowLeft, {kmCommand})
      check textView.insertionPoint > first

      # An empty line and the empty paragraph after the final newline do not
      # jump into the adjacent logical line.
      textView.selectedRange = initTextRange(last + 1, 0)
      press(keyA, {kmControl})
      press(keyE, {kmControl})
      check textView.selectedRange == initTextRange(last + 1, 0)
      textView.selectedRange = initTextRange(value.runeLen, 0)
      press(keyA, {kmControl})
      press(keyE, {kmControl})
      check textView.selectedRange == initTextRange(value.runeLen, 0)

  test "logical line movement excludes CRLF and collapses a selection":
    let textView = newTextView("first\r\nsecond\r\nthird")
    textView.selectedRange = initTextRange(9, 2)
    discard
      textView.send(moveToEndOfParagraph(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(13, 0)
    discard textView.send(
      moveToBeginningOfParagraph(), ActionArgs(sender: DynamicAgent(textView))
    )
    check textView.selectedRange == initTextRange(7, 0)

  test "macOS control p and n move between visual lines":
    let
      window = newWindow("Text control line movement", frame = rect(0, 0, 260, 120))
      root = newView(frame = rect(0, 0, 260, 120))
      textView = newTextView("abc\ndef\nghi", frame = rect(12, 12, 180, 90))

    root.addSubview(textView)
    window.setContentView(root)
    window.setKeyBindingProfile(kbpMacOS)
    check window.makeFirstResponder(textView)

    textView.selectedRange = initTextRange(1, 0)
    check window.dispatchKeyDown(
      KeyEvent(key: keyN, keyCode: keyN.ord, modifiers: {kmControl})
    )
    check textView.selectedRange == initTextRange(5, 0)

    check window.dispatchKeyDown(
      KeyEvent(key: keyP, keyCode: keyP.ord, modifiers: {kmControl})
    )
    check textView.selectedRange == initTextRange(1, 0)

  test "text view line deletion and document movement selectors work":
    let textView = newTextView("alpha\nbeta", frame = rect(0, 0, 180, 80))

    textView.selectedRange = initTextRange(8, 0)
    discard textView.send(
      deleteToBeginningOfLine(), ActionArgs(sender: DynamicAgent(textView))
    )
    check textView.stringValue == "alpha\nta"
    check textView.selectedRange == initTextRange(6, 0)

    discard textView.send(
      insertParagraphSeparator(), ActionArgs(sender: DynamicAgent(textView))
    )
    check textView.stringValue == "alpha\n\nta"
    discard
      textView.send(moveToEndOfDocument(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(textView.textStorage().len, 0)

  test "text view caret after newline starts on the next visual line":
    let
      textRect = rect(0, 0, 200, 100)
      layout = textLayout(textRect, newTextStorage("A\nB"), taLeft, wrap = false)
      firstLineStart = caretRect(textRect, layout, 0)
      firstLineEnd = caretRect(textRect, layout, 1)
      afterNewline = caretRect(textRect, layout, 2)

    checkClose(afterNewline.origin.x, firstLineStart.origin.x)
    check afterNewline.origin.y > firstLineEnd.origin.y

  test "text view caret supports blank lines between newline characters":
    let
      textRect = rect(0, 0, 200, 140)
      layout = textLayout(textRect, newTextStorage("A\n\nB"), taLeft, wrap = false)
      firstLineStart = caretRect(textRect, layout, 0)
      firstLineEnd = caretRect(textRect, layout, 1)
      blankLineStart = caretRect(textRect, layout, 2)
      finalLineStart = caretRect(textRect, layout, 3)

    checkClose(blankLineStart.origin.x, firstLineStart.origin.x)
    checkClose(finalLineStart.origin.x, firstLineStart.origin.x)
    check blankLineStart.origin.y > firstLineEnd.origin.y
    check finalLineStart.origin.y > blankLineStart.origin.y

  test "text view hit testing line starts returns indexes after newlines":
    let manager = newTextLayoutManager(
      newTextStorage("A\nB"),
      initTextContainer(initSize(200, 100), insets(0.0), wraps = false),
    )
    let afterNewline = manager.caretRect(2)

    check manager.textIndexAtPoint(
      initPoint(
        afterNewline.origin.x + 0.5'f32,
        afterNewline.origin.y + afterNewline.size.height * 0.5'f32,
      )
    ) == 2

  test "text view hit testing blank lines returns newline boundary indexes":
    let manager = newTextLayoutManager(
      newTextStorage("A\n\nB"),
      initTextContainer(initSize(200, 140), insets(0.0), wraps = false),
    )
    let
      blankLineStart = manager.caretRect(2)
      finalLineStart = manager.caretRect(3)

    check manager.textIndexAtPoint(
      initPoint(
        blankLineStart.origin.x + 0.5'f32,
        blankLineStart.origin.y + blankLineStart.size.height * 0.5'f32,
      )
    ) == 2
    check manager.textIndexAtPoint(
      initPoint(
        finalLineStart.origin.x + 0.5'f32,
        finalLineStart.origin.y + finalLineStart.size.height * 0.5'f32,
      )
    ) == 3
    check manager.textIndexAtPoint(
      initPoint(
        blankLineStart.origin.x + 0.5'f32,
        max(blankLineStart.origin.y, finalLineStart.origin.y - 1.0'f32),
      )
    ) == 2

  test "text view hit testing beyond line end clamps to that visual line":
    let manager = newTextLayoutManager(
      newTextStorage("Title\nSecond"),
      initTextContainer(initSize(240, 120), insets(8.0), wraps = false),
    )
    let
      firstLineEnd = manager.caretRect(5)
      secondLineStart = manager.caretRect(6)

    check manager.textIndexAtPoint(
      initPoint(
        firstLineEnd.origin.x + 80.0'f32,
        firstLineEnd.origin.y + firstLineEnd.size.height * 0.5'f32,
      )
    ) == 5
    check manager.textIndexAtPoint(
      initPoint(
        secondLineStart.origin.x + 80.0'f32,
        secondLineStart.origin.y + secondLineStart.size.height * 0.5'f32,
      )
    ) > 5

  test "double and triple clicks select words and wrapped paragraphs":
    let
      window = newWindow("Text multi-click selection", frame = rect(0, 0, 240, 400))
      root = newView(frame = rect(0, 0, 240, 400))
      paragraph = "naïve café κόσμος words ".repeat(4)
      value = "head\n" & paragraph & "\nlast"
      first = "head\n".runeLen
      cafe = first + "naïve ".runeLen
      greek = first + "naïve café ".runeLen
      textView = newTextView(value, frame = rect(12, 12, 60, 350))
    defer:
      window.close()
    textView.textContainer = initTextContainer(
      initSize(60, 350),
      wraps = true,
      widthTracksTextView = true,
      heightTracksTextView = true,
    )
    root.addSubview(textView)
    window.setContentView(root)
    discard window.buildRenders()
    proc point(index: int): Point =
      let area = textView.characterRect(index)
      textView.pointToWindow(
        initPoint(
          area.origin.x + area.size.width * 0.25'f32,
          area.origin.y + area.size.height * 0.5'f32,
        )
      )

    proc click(index, count: int) =
      let location = point(index)
      check window.mouseDownAt(location, clickCount = count)
      check window.mouseUpAt(location, clickCount = count)

    click(cafe + 1, 2)
    check textView.selectedRange == initTextRange(cafe, "café".runeLen)
    click(greek + 2, 2)
    check textView.selectedRange == initTextRange(greek, "κόσμος".runeLen)
    check textView.characterRect(first).origin.y < textView.characterRect(greek).origin.y
    click(greek + 2, 3)
    check textView.selectedRange == initTextRange(first, paragraph.runeLen + 1)

    let start = point(cafe + 1)
    let finish = point(greek + 2)
    check window.mouseDownAt(start, clickCount = 2)
    check window.mouseDraggedAt(finish)
    check window.mouseUpAt(finish)
    check textView.selectedRange ==
      initTextRange(cafe, greek + "κόσμος".runeLen - cafe)

  test "text view mouse drag selects text from the mouse down anchor":
    let textView = newTextView("abcdef", frame = rect(0, 0, 240, 80))

    check textView.mouseDown(
      MouseEvent(location: textView.caretPoint(1), button: mbPrimary)
    )
    check textView.mouseDragged(
      MouseEvent(location: textView.caretPoint(4), button: mbPrimary)
    )
    check textView.selectedRange == initTextRange(1, 3)
    check textView.selectionAnchor == 1
    check textView.insertionPoint == 4
    check textView.mouseUp(
      MouseEvent(location: textView.caretPoint(4), button: mbPrimary)
    )

  test "text view reverse mouse drag keeps a normalized selected range":
    let textView = newTextView("abcdef", frame = rect(0, 0, 240, 80))

    check textView.mouseDown(
      MouseEvent(location: textView.caretPoint(4), button: mbPrimary)
    )
    check textView.mouseDragged(
      MouseEvent(location: textView.caretPoint(1), button: mbPrimary)
    )
    check textView.selectedRange == initTextRange(1, 3)
    check textView.selectionAnchor == 4
    check textView.insertionPoint == 1
    check textView.mouseUp(
      MouseEvent(location: textView.caretPoint(1), button: mbPrimary)
    )

  test "text view mouse drag beyond a line end selects to that visual line end":
    let textView = newTextView("Title\nSecond", frame = rect(0, 0, 240, 120))
    let
      firstLineStart = textView.caretPoint(0)
      firstLineEnd = textView.layoutManager().caretRect(5)
      dragPoint = initPoint(
        firstLineEnd.origin.x + 80.0'f32,
        firstLineEnd.origin.y + firstLineEnd.size.height * 0.5'f32,
      )

    check textView.mouseDown(MouseEvent(location: firstLineStart, button: mbPrimary))
    check textView.mouseDragged(MouseEvent(location: dragPoint, button: mbPrimary))
    check textView.selectedRange == initTextRange(0, 5)
    check textView.mouseUp(MouseEvent(location: dragPoint, button: mbPrimary))

  test "text view up and down commands move between visual lines":
    let textView = newTextView("abc\ndef\nghi", frame = rect(0, 0, 200, 120))

    textView.selectedRange = initTextRange(1, 0)
    discard textView.send(moveDown(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(5, 0)

    discard textView.send(moveDown(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(9, 0)

    discard textView.send(moveUp(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(5, 0)

  test "text view up and down commands move through blank lines":
    let textView = newTextView("ab\n\ncd", frame = rect(0, 0, 200, 120))

    textView.selectedRange = initTextRange(1, 0)
    discard textView.send(moveDown(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(3, 0)

    discard textView.send(moveDown(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(4, 0)

    discard textView.send(moveUp(), ActionArgs(sender: DynamicAgent(textView)))
    check textView.selectedRange == initTextRange(3, 0)

  test "text view shift up and down extends selection":
    let textView = newTextView("abc\ndef", frame = rect(0, 0, 200, 90))

    textView.selectedRange = initTextRange(1, 0)
    discard textView.send(
      moveDownAndModifySelection(), ActionArgs(sender: DynamicAgent(textView))
    )
    check textView.selectedRange == initTextRange(1, 4)

    discard textView.send(
      moveUpAndModifySelection(), ActionArgs(sender: DynamicAgent(textView))
    )
    check textView.selectedRange == initTextRange(1, 0)

  test "field editor ignoring commands insert literal newline and tab":
    let editor = newFieldEditor()

    TextView(editor).stringValue = "ab"
    TextView(editor).selectedRange = initTextRange(1, 0)
    discard editor.send(
      insertNewlineIgnoringFieldEditor(), ActionArgs(sender: DynamicAgent(editor))
    )
    discard editor.send(
      insertTabIgnoringFieldEditor(), ActionArgs(sender: DynamicAgent(editor))
    )

    check TextView(editor).stringValue == "a\n\tb"
    check TextView(editor).selectedRange == initTextRange(3, 0)
