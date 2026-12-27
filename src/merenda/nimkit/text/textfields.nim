import std/unicode
from std/strutils import repeat, strip

import sigils/core

import ../accessibility/accessibility
import ../controls/controls
import ../core/objectvalues
import ../core/selectors
import ../core/events
import ../core/types
import ../app/pasteboards
import ../app/windows
import ../themes
import ../drawing

import ./fieldeditors
import ./textstorage
import ./textruneutils
import ./texttypes
import ./textviews
export controls
export texttypes

type
  LabelStyle* = enum
    lsBody
    lsTitle
    lsHeading
    lsStatus
    lsForm

  TextFieldCell* = ref object of ActionCell

  TextFieldFlag = enum
    tfEditable
    tfSelectable
    tfEditing
    tfDropdownIndicator
    tfBezelHidden
    tfWraps
    tfSecure

  TextFieldFlags = set[TextFieldFlag]

  TextField* = ref object of Control
    xStringValue: string
    xPlaceholder: string
    xAlignment: TextAlignment
    xTextColor: Color
    xFlags: TextFieldFlags
    xInsertionPoint: int
    xSelectionAnchor: int
    xLayoutStorage: TextStorage
    xLayoutManager: TextLayoutManager

  Label* = ref object of TextField
    xLabelStyle: LabelStyle

  SecureTextField* = ref object of TextField
    ## A text field for passwords. It shows a bullet for each character,
    ## edits in place rather than in the window's shared field editor, and
    ## has no copy or cut, so the text stays in the field.

proc setEditedString(
  textField: TextField, value: string, cursor: int, anchor: int, notify = true
)

proc selectAllText(textField: TextField)
proc activeFieldEditor(textField: TextField): FieldEditor
proc layoutFieldEditor(textField: TextField)
proc textFieldStyleContext(textField: TextField): StyleContext
proc textFieldStyle(textField: TextField): TextFieldStyle
proc textFieldChromeRole(textField: TextField): ChromeRole
proc syncLayout(textField: TextField)
proc syncLayout(textField: TextField, style: TextFieldStyle)
proc validateEditedObjectText(textField: TextField, value: string): bool
proc commitEditedObjectText(textField: TextField, value: string, cursor, anchor: int)

func toAccessibilityTextRange(range: TextRange): AccessibilityTextRange =
  initAccessibilityTextRange(int(range.location), int(range.length))

func toTextRange(range: AccessibilityTextRange): TextRange =
  initTextRange(int(range.location), int(range.length))

proc currentAccessibilitySelection(textField: TextField): TextRange =
  let editor = textField.activeFieldEditor()
  if not editor.isNil:
    return textviews.selectedRange(TextView(editor))
  let
    start = min(textField.xSelectionAnchor, textField.xInsertionPoint)
    stop = max(textField.xSelectionAnchor, textField.xInsertionPoint)
  initTextRange(start, stop - start)

proc postSelectionChanged(textField: TextField, before: TextRange) =
  if textField.currentAccessibilitySelection() != before:
    textField.postAccessibilityNotification(anSelectionChanged)

protocol TextFieldEvents:
  proc textDidChange*(textField: TextField, sender: DynamicAgent) {.signal.}
  proc dropdownIndicatorPressed*(textField: TextField, sender: DynamicAgent) {.signal.}

protocol TextFieldProtocol {.setterStyle: nim.} from TextField:
  property stringValue -> string
  property placeholder -> string
  property alignment -> TextAlignment
  property textColor -> Color
  property selectedRange -> TextRange
  property editable -> bool
  property selectable -> bool

  method stringValue(textField: TextField): string =
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return textviews.stringValue(TextView(editor))
    textField.xStringValue

  method placeholder(textField: TextField): string =
    ## A display-only hint for an empty, unfocused field.
    textField.xPlaceholder

  method `placeholder=`(textField: TextField, value: string) =
    if textField.xPlaceholder == value:
      return
    textField.xPlaceholder = value
    textField.needsDisplay = true

  method `stringValue=`(textField: TextField, value: string) =
    if textField.xStringValue == value:
      Control(textField).setObjectValue(toObj(value))
      return
    let cursor = min(textField.xInsertionPoint, value.runeLen)
    let anchor = min(textField.xSelectionAnchor, value.runeLen)
    textField.setEditedString(value, cursor, anchor)
    Control(textField).setObjectValue(toObj(value))
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      textviews.setStringValue(TextView(editor), value)

  method alignment(textField: TextField): TextAlignment =
    textField.xAlignment

  method `alignment=`(textField: TextField, alignment: TextAlignment) =
    if textField.xAlignment == alignment:
      return
    textField.xAlignment = alignment
    textField.needsDisplay = true

  method textColor(textField: TextField): Color =
    if textField.xTextColor.a > 0.0:
      return textField.xTextColor

    textField.effectiveAppearance().resolveColor(
      textField.textFieldStyleContext(), StyleTextColor, DefaultTextFieldTextColor
    )

  method `textColor=`(textField: TextField, color: Color) =
    if textField.xTextColor == color:
      return
    textField.xTextColor = color
    textField.needsDisplay = true

  method editable(textField: TextField): bool =
    textField.isEditable()

  method selectable(textField: TextField): bool =
    textField.isSelectable()

  method isEditable*(textField: TextField): bool =
    tfEditable in textField.xFlags

  method `editable=`*(textField: TextField, editable: bool) =
    if (tfEditable in textField.xFlags) == editable:
      return
    if editable:
      textField.xFlags.incl(tfEditable)
    else:
      textField.xFlags.excl(tfEditable)
    textField.focusable = editable or textField.isSelectable()
    textField.invalidateIntrinsicContentSize()

  method isSelectable*(textField: TextField): bool =
    tfSelectable in textField.xFlags

  method `selectable=`*(textField: TextField, selectable: bool) =
    if (tfSelectable in textField.xFlags) == selectable:
      return
    if selectable:
      textField.xFlags.incl(tfSelectable)
    else:
      textField.xFlags.excl(tfSelectable)
    textField.focusable = selectable or textField.isEditable
    textField.invalidateIntrinsicContentSize()

  method isEditing*(textField: TextField): bool =
    tfEditing in textField.xFlags

  method selectedRange(textField: TextField): TextRange =
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return textviews.selectedRange(TextView(editor))
    let
      start = min(textField.xSelectionAnchor, textField.xInsertionPoint)
      stop = max(textField.xSelectionAnchor, textField.xInsertionPoint)
    initTextRange(start, stop - start)

  method `selectedRange=`(textField: TextField, value: TextRange) =
    let previousSelection = textField.selectedRange()
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      textviews.setSelectedRange(TextView(editor), value)
    let
      total = textField.xStringValue.runeLen
      start = max(0, min(int(value.location), total))
      length = max(0, min(int(value.length), total - start))
    textField.xSelectionAnchor = start
    textField.xInsertionPoint = start + length
    textField.needsDisplay = true
    textField.postSelectionChanged(previousSelection)

  method insertionPoint*(textField: TextField): int =
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return textviews.insertionPoint(TextView(editor))
    textField.xInsertionPoint

  method selectionAnchor*(textField: TextField): int =
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return textviews.selectionAnchor(TextView(editor))
    textField.xSelectionAnchor

  method becomeFirstResponder(textField: TextField): bool =
    if not textField.isEnabled or
        (not textField.isEditable() and not textField.isSelectable()):
      return false
    textField.xFlags.incl(tfEditing)
    textField.selectAllText()
    true

  method resignFirstResponder(textField: TextField): bool =
    textField.xFlags.excl(tfEditing)
    textField.needsDisplay = true
    true

protocol DefaultTextFieldCellEditing of CellEditingProtocol:
  method fieldEditorForView(cell: TextFieldCell, controlView: View): FieldEditor =
    nil

  method setUpFieldEditorAttributes(
      cell: TextFieldCell, editor: FieldEditor, controlView: View
  ) =
    if editor.isNil:
      return
    if controlView of TextField:
      let textField = TextField(controlView)
      let style = textField.effectiveAppearance().resolveTextFieldStyle(
          textField.textFieldStyleContext()
        )
      editor.editable = textField.isEditable()
      editor.selectable = textField.isSelectable()
      editor.alignment = textField.alignment()
      editor.textColor = style.text.color
      editor.typingAttributes =
        defaultTextAttributes(style.text.color, style.text.fontSize)
      editor.allowsUndo = true
      if editor.textStorage().len > 0:
        editor.textStorage().setAttributes(
          initTextRange(0, editor.textStorage().len),
          defaultTextAttributes(style.text.color, style.text.fontSize),
        )

  method editWithFrame(
      cell: TextFieldCell, frame: Rect, controlView: View, editor: FieldEditor
  ) =
    if editor.isNil:
      return
    cell.setUpFieldEditorAttributes(editor, controlView)
    editor.frame = frame
    editor.bounds = rect(0.0, 0.0, frame.size.width, frame.size.height)
    if not controlView.isNil and editor.superview() != controlView:
      controlView.addSubview(editor)

  method selectWithFrame(
      cell: TextFieldCell,
      frame: Rect,
      controlView: View,
      editor: FieldEditor,
      start, length: int,
  ) =
    cell.editWithFrame(frame, controlView, editor)
    if not editor.isNil:
      editor.selectedRange = initTextRange(start, length)
      TextView(editor).scrollInsertionPointToVisible()

  method endEditing(cell: TextFieldCell, editor: FieldEditor, controlView: View) =
    if not editor.isNil and editor.superview() == controlView:
      editor.removeFromSuperview()

protocol DefaultTextFieldFieldEditorClient of FieldEditorClient:
  method fieldEditorForClient(
      textField: TextField, defaultEditor: FieldEditor
  ): FieldEditor =
    let editor = textField.textFieldCell().fieldEditorForView(textField)
    if editor.isNil: defaultEditor else: editor

  method usesFieldEditor(textField: TextField, editor: FieldEditor): bool =
    # The shared field editor holds plain text that it can copy, so a secure
    # field edits in place instead.
    tfSecure notin textField.xFlags and textField.isEnabled and
      (textField.isEditable() or textField.isSelectable())

  method stringForFieldEditor(textField: TextField, editor: FieldEditor): string =
    textField.xStringValue

  method setStringFromFieldEditor(
      textField: TextField, editor: FieldEditor, value: string
  ) =
    textField.setEditedString(
      value,
      textviews.insertionPoint(TextView(editor)),
      textviews.selectionAnchor(TextView(editor)),
      notify = true,
    )
    Control(textField).clearValidationError()

  method didChangeTextInEditor(textField: TextField, editor: FieldEditor) =
    textField.needsDisplay = true

  method shouldBeginEditing(textField: TextField, editor: FieldEditor): bool =
    textField.isEnabled and (textField.isEditable() or textField.isSelectable())

  method didBeginEditing(textField: TextField, editor: FieldEditor) =
    let previousSelection = textField.selectedRange()
    textField.setCurrentEditor(editor)
    textField.xFlags.incl(tfEditing)
    textField.focused = true
    textField.focusVisible = editor.isFocusVisible()
    textField.textFieldCell().selectWithFrame(
      textField.fieldEditorFrame(), textField, editor, 0, editor.textStorage().len
    )
    textField.needsDisplay = true
    textField.postSelectionChanged(previousSelection)

  method didChangeFocusInEditor(textField: TextField, editor: FieldEditor) =
    if editor == textField.activeFieldEditor():
      textField.focused = editor.isFocused()
      textField.focusVisible = editor.isFocusVisible()

  method shouldEndEditing(textField: TextField, editor: FieldEditor): bool =
    textField.validateEditedObjectText(textviews.stringValue(TextView(editor)))

  method didEndEditing(textField: TextField, editor: FieldEditor) =
    textField.commitEditedObjectText(
      textviews.stringValue(TextView(editor)),
      textviews.insertionPoint(TextView(editor)),
      textviews.selectionAnchor(TextView(editor)),
    )
    textField.textFieldCell().endEditing(editor, textField)
    textField.setCurrentEditor(nil)
    textField.xFlags.excl(tfEditing)
    textField.focused = false
    textField.focusVisible = false
    textField.needsDisplay = true

  method validationErrorForEditor(
      textField: TextField, editor: FieldEditor
  ): ObjectValidationError =
    Control(textField).validationError()

  method didEndEditingMovement(
      textField: TextField, editor: FieldEditor, movement: TextEditMovement
  ) =
    let owner = textField.window()
    let ownerWindow =
      if owner of Window:
        Window(owner)
      else:
        nil
    case movement
    of temTab:
      if textField.textFieldCell().sendsActionOnEndEditing():
        discard textField.sendAction()
      if not ownerWindow.isNil:
        if not ownerWindow.selectKeyViewFollowingView(textField) and
            ownerWindow.firstResponder() == editor:
          discard ownerWindow.makeFirstResponder(nil)
    of temBacktab:
      if textField.textFieldCell().sendsActionOnEndEditing():
        discard textField.sendAction()
      if not ownerWindow.isNil:
        if not ownerWindow.selectKeyViewPrecedingView(textField) and
            ownerWindow.firstResponder() == editor:
          discard ownerWindow.makeFirstResponder(nil)
    of temReturn:
      discard textField.sendAction()
      if not ownerWindow.isNil and ownerWindow.firstResponder() == editor and
          editor.client().isNil:
        discard ownerWindow.makeFirstResponder(nil)
    of temNone:
      if textField.textFieldCell().sendsActionOnEndEditing():
        discard textField.sendAction()

proc clampIndex(total, index: int): int {.inline.} =
  max(0, min(index, total))

proc runeCount(textField: TextField): int {.inline.} =
  textField.xStringValue.runeLen

const SecureTextBullet = "•"

proc displayedText(textField: TextField, value: string): string =
  ## `value` as the field shows it: a bullet per character when secure.
  (if tfSecure in textField.xFlags: SecureTextBullet.repeat(value.runeLen)
  else: value)

proc previousWordStop(textField: TextField, index: int): int =
  ## Where moving back a word from `index` stops. A secure field is one word,
  ## so the move does not reveal where its words begin.
  if tfSecure notin textField.xFlags:
    result = textField.xStringValue.previousWordBoundary(index)

proc nextWordStop(textField: TextField, index: int): int =
  ## Where moving forward a word from `index` stops; the end of a secure field.
  result = (
    if tfSecure in textField.xFlags: textField.xStringValue.runeLen
    else: textField.xStringValue.nextWordBoundary(index)
  )

proc selectionBounds(total, anchor, cursor: int): tuple[start, stop: int] =
  let
    clampedAnchor = clampIndex(total, anchor)
    clampedCursor = clampIndex(total, cursor)
  result.start = min(clampedAnchor, clampedCursor)
  result.stop = max(clampedAnchor, clampedCursor)

proc currentSelection(textField: TextField): tuple[start, stop: int] =
  selectionBounds(
    textField.runeCount, textField.xSelectionAnchor, textField.xInsertionPoint
  )

proc activeFieldEditor(textField: TextField): FieldEditor =
  activeEditor(Control(textField))

proc currentEditor*(textField: TextField): FieldEditor =
  currentEditor(Control(textField))

proc validateEditedObjectText(textField: TextField, value: string): bool =
  let parsed = Control(textField).parseEditedObjectValue(value, ovrTextField)
  if parsed.failed():
    return Control(textField).rejectObjectValueEdit(parsed.error)
  Control(textField).validateObjectValueForWriteback(parsed.value)

proc commitEditedObjectText(textField: TextField, value: string, cursor, anchor: int) =
  let committed = Control(textField).commitEditedObjectText(value, ovrTextField)
  let displayValue =
    if committed:
      Control(textField).formattedObjectValue(ovrTextField)
    else:
      value
  textField.setEditedString(displayValue, cursor, anchor)

proc setObjectValue*(textField: TextField, value: ObjectValue, notify = false) =
  Control(textField).setObjectValue(value, notify)
  let displayValue = Control(textField).formattedObjectValue(ovrTextField)
  let cursor = min(textField.xInsertionPoint, displayValue.runeLen)
  let anchor = min(textField.xSelectionAnchor, displayValue.runeLen)
  textField.setEditedString(displayValue, cursor, anchor)

proc `objectValue=`*(textField: TextField, value: ObjectValue) =
  textField.setObjectValue(value)

const DropdownIndicatorWidth* = 24.0'f32

proc reserveAccessories(textField: TextField, style: var TextFieldStyle) =
  # Keep text and the field editor clear of the dropdown indicator.
  if tfDropdownIndicator in textField.xFlags:
    style.text.insets.right += DropdownIndicatorWidth

proc textFieldStyle(textField: TextField): TextFieldStyle =
  result = textField.effectiveAppearance().resolveTextFieldStyle(
      textField.textFieldStyleContext(), textField.textColor()
    )
  textField.reserveAccessories(result)

proc showsDropdownIndicator*(textField: TextField): bool =
  ## Whether the field draws a dropdown chevron at its trailing edge, as a
  ## combo box, `<input list>` or editable QComboBox does.
  tfDropdownIndicator in textField.xFlags

proc `showsDropdownIndicator=`*(textField: TextField, value: bool) =
  if value == textField.showsDropdownIndicator:
    return
  if value:
    textField.xFlags.incl tfDropdownIndicator
  else:
    textField.xFlags.excl tfDropdownIndicator
  textField.invalidateIntrinsicContentSize()
  textField.setNeedsLayout()
  textField.needsDisplay = true

proc bezeled*(textField: TextField): bool =
  ## Whether the field draws its own background, border and focus ring, like
  ## NSTextField's `isBezeled`. Turn it off when a container draws the bezel
  ## around the field and other content.
  tfBezelHidden notin textField.xFlags

proc `bezeled=`*(textField: TextField, value: bool) =
  if value == textField.bezeled:
    return
  if value:
    textField.xFlags.excl tfBezelHidden
  else:
    textField.xFlags.incl tfBezelHidden
  textField.needsDisplay = true

proc dropdownIndicatorRect*(textField: TextField): Rect =
  ## The clickable chevron area, in the field's bounds. Empty when hidden.
  if textField.showsDropdownIndicator:
    let bounds = textField.bounds
    let width = min(DropdownIndicatorWidth, bounds.size.width)
    result = rect(bounds.maxX - width, bounds.origin.y, width, bounds.size.height)

proc textFieldChromeRole(textField: TextField): ChromeRole =
  if textField of Label: crTextLabel else: crTextField

func textFieldTextContainer(bounds, textRect: Rect): TextContainer =
  let textInsets = insets(
    textRect.origin.y,
    textRect.origin.x,
    max(bounds.size.height - textRect.maxY, 0.0'f32),
    max(bounds.size.width - textRect.maxX, 0.0'f32),
  )
  initTextContainer(bounds.size, textInsets)

proc hasUniformAttributes(storage: TextStorage, attributes: TextAttributes): bool =
  if storage.len == 0:
    return true
  var covered = 0
  for run in storage.runs:
    if run.attributes != attributes:
      return false
    covered += int(run.range.length)
  covered == storage.len

proc syncLayout(textField: TextField, style: TextFieldStyle) =
  let
    textRect = style.textFieldTextRect(textField.bounds)
    attributes = defaultTextAttributes(style.text.color, style.text.fontSize)
  let shown = textField.displayedText(textField.xStringValue)
  if textField.xLayoutStorage.isNil:
    textField.xLayoutStorage = newTextStorage(shown, attributes)
  elif textField.xLayoutStorage.stringValue() != shown:
    textField.xLayoutStorage.stringValue = shown
  if textField.xLayoutStorage.len > 0 and
      not textField.xLayoutStorage.hasUniformAttributes(attributes):
    textField.xLayoutStorage.setAttributes(
      initTextRange(0, textField.xLayoutStorage.len), attributes
    )

  if textField.xLayoutManager.isNil:
    textField.xLayoutManager = newTextLayoutManager(textField.xLayoutStorage)
  textField.xLayoutManager.textStorage = textField.xLayoutStorage
  textField.xLayoutManager.textContainer =
    textFieldTextContainer(textField.bounds, textRect)
  textField.xLayoutManager.textStyle = style.text
  textField.xLayoutManager.alignment = textField.xAlignment

proc syncLayout(textField: TextField) =
  textField.syncLayout(textField.textFieldStyle())

proc layoutManager*(textField: TextField): TextLayoutManager =
  textField.syncLayout()
  textField.xLayoutManager

proc fieldEditorFrame(textField: TextField): Rect =
  let style = textField.textFieldStyle()
  style.textFieldTextRect(textField.bounds)

proc layoutFieldEditor(textField: TextField) =
  let editor = textField.activeFieldEditor()
  if editor.isNil:
    return
  let frame = textField.fieldEditorFrame()
  editor.frame = frame
  editor.bounds = rect(editor.bounds.origin.x, 0.0, frame.size.width, frame.size.height)
  TextView(editor).scrollInsertionPointToVisible()

proc setCursor(textField: TextField, index: int, extending = false) =
  let previousSelection = textField.selectedRange()
  let cursor = clampIndex(textField.runeCount, index)
  textField.xInsertionPoint = cursor
  if not extending:
    textField.xSelectionAnchor = cursor
  textField.needsDisplay = true
  textField.postSelectionChanged(previousSelection)

proc setEditedString(
    textField: TextField, value: string, cursor: int, anchor: int, notify = true
) =
  let
    changed = textField.xStringValue != value
    previousSelection = textField.selectedRange()
  textField.xStringValue = value
  let total = textField.runeCount
  textField.xInsertionPoint = clampIndex(total, cursor)
  textField.xSelectionAnchor = clampIndex(total, anchor)
  if changed:
    textField.invalidateIntrinsicContentSize()
  textField.needsDisplay = true
  if changed and notify:
    emit textField.textDidChange(DynamicAgent(textField))
  if changed:
    textField.postAccessibilityNotification(anValueChanged)
  textField.postSelectionChanged(previousSelection)

proc selectAllText(textField: TextField) =
  let previousSelection = textField.selectedRange()
  textField.xSelectionAnchor = 0
  textField.xInsertionPoint = textField.runeCount
  textField.needsDisplay = true
  textField.postSelectionChanged(previousSelection)

proc replaceSelectedText(textField: TextField, insertion: string) =
  if not textField.isEditable():
    return
  let
    current = textField.xStringValue
    selected = textField.currentSelection()
    value =
      current.runeSubStr(0, selected.start) & insertion &
      current.runeSubStr(selected.stop)
    cursor = selected.start + insertion.runeLen
  textField.setEditedString(value, cursor, cursor)

proc deleteBackwardText(textField: TextField) =
  if not textField.isEditable():
    return
  let
    current = textField.xStringValue
    selected = textField.currentSelection()
  if selected.stop > selected.start:
    textField.replaceSelectedText("")
    return
  if selected.start <= 0:
    return
  let
    cursor = selected.start - 1
    value = current.runeSubStr(0, cursor) & current.runeSubStr(selected.start)
  textField.setEditedString(value, cursor, cursor)

proc deleteForwardText(textField: TextField) =
  if not textField.isEditable():
    return
  let
    current = textField.xStringValue
    total = textField.runeCount
    selected = textField.currentSelection()
  if selected.stop > selected.start:
    textField.replaceSelectedText("")
    return
  if selected.start >= total:
    return
  let value =
    current.runeSubStr(0, selected.start) & current.runeSubStr(selected.start + 1)
  textField.setEditedString(value, selected.start, selected.start)

proc deleteWordBackwardText(textField: TextField) =
  if not textField.isEditable():
    return
  let
    current = textField.xStringValue
    selected = textField.currentSelection()
  if selected.stop > selected.start:
    textField.replaceSelectedText("")
    return
  let cursor = textField.previousWordStop(selected.start)
  if cursor == selected.start:
    return
  let value = current.runeSubStr(0, cursor) & current.runeSubStr(selected.start)
  textField.setEditedString(value, cursor, cursor)

proc deleteWordForwardText(textField: TextField) =
  if not textField.isEditable():
    return
  let
    current = textField.xStringValue
    selected = textField.currentSelection()
  if selected.stop > selected.start:
    textField.replaceSelectedText("")
    return
  let cursor = textField.nextWordStop(selected.start)
  if cursor == selected.start:
    return
  let value = current.runeSubStr(0, selected.start) & current.runeSubStr(cursor)
  textField.setEditedString(value, selected.start, selected.start)

proc deleteToBeginningOfLineText(textField: TextField) =
  if not textField.isEditable():
    return
  let selected = textField.currentSelection()
  if selected.stop > selected.start:
    textField.replaceSelectedText("")
    return
  if selected.start > 0:
    textField.setEditedString(textField.xStringValue.runeSubStr(selected.start), 0, 0)

proc deleteToEndOfLineText(textField: TextField) =
  if not textField.isEditable():
    return
  let selected = textField.currentSelection()
  if selected.stop > selected.start:
    textField.replaceSelectedText("")
    return
  if selected.start < textField.runeCount:
    let value = textField.xStringValue.runeSubStr(0, selected.start)
    textField.setEditedString(value, selected.start, selected.start)

proc text*(textField: TextField): string =
  textField.stringValue()

proc `text=`*(textField: TextField, value: string) =
  textField.stringValue = value

proc editing*(textField: TextField): bool =
  textField.isEditing()

method textFieldInputHasMarkedText(textField: TextField): bool {.selector.} =
  discard textField
  false

method textFieldInputMarkedRange(textField: TextField): TextRange {.selector.} =
  discard textField
  initTextRange(0, 0)

method textFieldInputSelectedRange(textField: TextField): TextRange {.selector.} =
  let editor = textField.activeFieldEditor()
  if not editor.isNil:
    return textviews.selectedRange(TextView(editor))
  let
    start = min(textField.xSelectionAnchor, textField.xInsertionPoint)
    stop = max(textField.xSelectionAnchor, textField.xInsertionPoint)
  initTextRange(start, stop - start)

method textFieldInputAttributedSubstringForRange(
    textField: TextField, range: TextRange
): AttributedString {.selector.} =
  discard textField.layoutManager()
  textField.xLayoutStorage.sliceTextStorage(range)

method textFieldInputValidAttributesForMarkedText(
    textField: TextField
): seq[string] {.selector.} =
  discard textField
  @ValidMarkedTextAttributes

method textFieldInputFirstRectForCharacterRange(
    textField: TextField, range: TextRange
): Rect {.selector.} =
  let clamped = initTextRange(
    min(int(range.location), textField.runeCount),
    min(int(range.length), max(textField.runeCount - int(range.location), 0)),
  )
  if clamped.length > 0:
    let rects = textField.layoutManager().selectionRects(clamped)
    if rects.len > 0:
      return textField.rectToWindow(rects[0])
  textField.rectToWindow(textField.layoutManager().characterRect(int(clamped.location)))

method textFieldInputCharacterIndexForPoint(
    textField: TextField, point: Point
): int {.selector.} =
  textField.layoutManager().textIndexAtPoint(textField.pointFromWindow(point))

proc installTextFieldInputClientMethods(textField: TextField) =
  discard
    textField.addMethod(selectors.textInputHasMarkedText, textFieldInputHasMarkedText)
  discard textField.addMethod(selectors.textInputMarkedRange, textFieldInputMarkedRange)
  discard
    textField.addMethod(selectors.textInputSelectedRange, textFieldInputSelectedRange)
  discard textField.addMethod(
    selectors.textInputAttributedSubstringForRange,
    textFieldInputAttributedSubstringForRange,
  )
  discard textField.addMethod(
    selectors.textInputValidAttributesForMarkedText,
    textFieldInputValidAttributesForMarkedText,
  )
  discard textField.addMethod(
    selectors.textInputFirstRectForCharacterRange,
    textFieldInputFirstRectForCharacterRange,
  )
  discard textField.addMethod(
    selectors.textInputCharacterIndexForPoint, textFieldInputCharacterIndexForPoint
  )

protocol DefaultTextFieldInput of TextInputProtocol:
  method wantsSoftwareKeyboard(textField: TextField): bool =
    textField.isEnabled() and textField.isEditable()

  method insertText(textField: TextField, text: string) =
    if textField.isEditable() and text.isInsertableText:
      textField.replaceSelectedText(text)

protocol DefaultTextFieldCommands of TextEditingCommandProtocol:
  method selectText(textField: TextField, args: ActionArgs) =
    textField.selectAllText()

  method selectAll(textField: TextField, args: ActionArgs) =
    textField.selectAllText()

  method paste(textField: TextField, args: ActionArgs) =
    ## Paste plain text while the field edits in place, as a secure field
    ## does, such as a password from a password manager.
    let pasteboard = generalPasteboard()
    if pasteboard.isNil or not textField.isEditable():
      return
    let text =
      case pasteboard.availableTypeFromArray(
        [PasteboardTypeTextStorage, PasteboardTypeString]
      )
      of PasteboardTypeTextStorage:
        let storage = pasteboard.textStorageForType(PasteboardTypeTextStorage)
        (if storage.isNil: "" else: storage.stringValue())
      of PasteboardTypeString:
        pasteboard.stringForType(PasteboardTypeString)
      else:
        ""
    let line = text.strip(leading = false, chars = {'\r', '\n'})
    if line.len > 0:
      textField.replaceSelectedText(line)

  method deleteBackward(textField: TextField, args: ActionArgs) =
    textField.deleteBackwardText()

  method deleteForward(textField: TextField, args: ActionArgs) =
    textField.deleteForwardText()

  method deleteWordBackward(textField: TextField, args: ActionArgs) =
    textField.deleteWordBackwardText()

  method deleteWordForward(textField: TextField, args: ActionArgs) =
    textField.deleteWordForwardText()

  method deleteToBeginningOfLine(textField: TextField, args: ActionArgs) =
    textField.deleteToBeginningOfLineText()

  method deleteToEndOfLine(textField: TextField, args: ActionArgs) =
    textField.deleteToEndOfLineText()

  method moveLeft(textField: TextField, args: ActionArgs) =
    if not textField.isEditable() and not textField.isSelectable():
      return
    let selected = textField.currentSelection()
    if selected.stop > selected.start:
      textField.setCursor(selected.start)
    else:
      textField.setCursor(selected.start - 1)

  method moveRight(textField: TextField, args: ActionArgs) =
    if not textField.isEditable() and not textField.isSelectable():
      return
    let selected = textField.currentSelection()
    if selected.stop > selected.start:
      textField.setCursor(selected.stop)
    else:
      textField.setCursor(selected.stop + 1)

  method moveWordLeft(textField: TextField, args: ActionArgs) =
    if not textField.isEditable() and not textField.isSelectable():
      return
    let selected = textField.currentSelection()
    if selected.stop > selected.start:
      textField.setCursor(selected.start)
    else:
      textField.setCursor(textField.previousWordStop(selected.start))

  method moveWordRight(textField: TextField, args: ActionArgs) =
    if not textField.isEditable() and not textField.isSelectable():
      return
    let selected = textField.currentSelection()
    if selected.stop > selected.start:
      textField.setCursor(selected.stop)
    else:
      textField.setCursor(textField.nextWordStop(selected.stop))

  method moveWordBackward(textField: TextField, args: ActionArgs) =
    textField.moveWordLeft(args)

  method moveWordForward(textField: TextField, args: ActionArgs) =
    textField.moveWordRight(args)

  method moveToBeginningOfLine(textField: TextField, args: ActionArgs) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(0)

  method moveToEndOfLine(textField: TextField, args: ActionArgs) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(textField.runeCount)

  method moveToBeginningOfParagraph(textField: TextField, args: ActionArgs) =
    textField.moveToBeginningOfLine(args)

  method moveToEndOfParagraph(textField: TextField, args: ActionArgs) =
    textField.moveToEndOfLine(args)

  method moveToBeginningOfDocument(textField: TextField, args: ActionArgs) =
    textField.moveToBeginningOfLine(args)

  method moveToEndOfDocument(textField: TextField, args: ActionArgs) =
    textField.moveToEndOfLine(args)

  method moveLeftAndModifySelection(textField: TextField, args: ActionArgs) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(textField.xInsertionPoint - 1, extending = true)

  method moveRightAndModifySelection(textField: TextField, args: ActionArgs) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(textField.xInsertionPoint + 1, extending = true)

  method moveWordLeftAndModifySelection(textField: TextField, args: ActionArgs) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(
        textField.previousWordStop(textField.xInsertionPoint), extending = true
      )

  method moveWordRightAndModifySelection(textField: TextField, args: ActionArgs) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(
        textField.nextWordStop(textField.xInsertionPoint), extending = true
      )

  method moveWordBackwardAndModifySelection(textField: TextField, args: ActionArgs) =
    textField.moveWordLeftAndModifySelection(args)

  method moveWordForwardAndModifySelection(textField: TextField, args: ActionArgs) =
    textField.moveWordRightAndModifySelection(args)

  method moveToBeginningOfLineAndModifySelection(
      textField: TextField, args: ActionArgs
  ) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(0, extending = true)

  method moveToEndOfLineAndModifySelection(textField: TextField, args: ActionArgs) =
    if textField.isEditable() or textField.isSelectable():
      textField.setCursor(textField.runeCount, extending = true)

  method moveToBeginningOfDocumentAndModifySelection(
      textField: TextField, args: ActionArgs
  ) =
    textField.moveToBeginningOfLineAndModifySelection(args)

  method moveToEndOfDocumentAndModifySelection(textField: TextField, args: ActionArgs) =
    textField.moveToEndOfLineAndModifySelection(args)

protocol DefaultTextFieldDrawing of ViewDrawingProtocol:
  method draw(textField: TextField, context: DrawContext) =
    let absoluteFrame = context.renderRectFor(textField.bounds)
    let states: set[WidgetState] = textField.widgetStateSet()
    let styleContext = controlStyle(
      srTextField, states, id = textField.styleId, classes = textField.styleClasses
    )
    var style =
      context.appearance.resolveTextFieldStyle(styleContext, textField.textColor)
    textField.reserveAccessories(style)
    let chrome = chromeContext(
      context.appearance.resolveChromeName(styleContext),
      textField.textFieldChromeRole(),
      cpFace,
      style.box.fill,
      states,
    )

    let textFieldRoot =
      if textField.bezeled:
        context.drawChromeBacking(
          chrome,
          initChromeExtras(
            context.renderViewParent(),
            absoluteFrame,
            cornerRadius = style.box.cornerRadius,
            cornerRadii = style.box.cornerRadii,
          ),
        )
        let root = context.addRenderRectangle(
          absoluteFrame,
          context.appearance.chromeFill(chrome),
          style.box.borderColor,
          style.box.borderWidth,
          style.box.cornerRadius,
          style.box.shadows,
          cornerRadii = style.box.cornerRadii,
        )
        context.drawChromeExtras(
          chrome,
          initChromeExtras(
            root,
            absoluteFrame,
            cornerRadius = style.box.cornerRadius,
            cornerRadii = style.box.cornerRadii,
          ),
        )
        if ssFocusVisible in states:
          context.addFocusRing(absoluteFrame, style.box)
        root
      else:
        context.addRenderRectangle(absoluteFrame, fill(color(0.0, 0.0, 0.0, 0.0)))
    if textField.showsDropdownIndicator:
      var indicatorColor = style.text.color
      indicatorColor.a *= 0.7
      let indicatorFrame = context.renderRectFor(textField.dropdownIndicatorRect())
      if not context.drawChromeMark(
        chromeContext(chrome.name, crComboBox, cpMark, style.box.fill, states),
        initChromeExtras(textFieldRoot, indicatorFrame, markColor = indicatorColor),
      ):
        context.addComboBoxArrow(textFieldRoot, indicatorFrame, indicatorColor)

    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return

    if textField.stringValue.len == 0 and textField.xPlaceholder.len > 0 and
        not textField.isEditing:
      let textRect = style.textFieldTextRect(textField.bounds)
      var hintStyle = style.text
      hintStyle.color.a *= 0.5
      context.addText(
        textRect,
        clippedText(textField.xPlaceholder, textRect.size.width, hintStyle),
        hintStyle,
        alignment = textField.alignment,
      )
      return

    if tfWraps in textField.xFlags and not textField.isEditing:
      let textRect = style.textFieldTextRect(textField.bounds)
      discard context.addText(
        textRect,
        wrappedTextLayout(
          textRect,
          textField.displayedText(textField.stringValue),
          style.text,
          textField.alignment,
        ),
      )
      return

    textField.syncLayout(style)
    let
      manager = textField.xLayoutManager
      # Drawing clips and lays out its own line; only editing needs the
      # manager's glyph layout, for selection and caret rects.
      textRect = manager.containerBounds()
      textValue = clippedText(
        textField.displayedText(textField.stringValue), textRect.size.width, style.text
      )
      layout = textLayout(textRect, textValue, style.text, textField.alignment)
      selectedRange = textField.selectedRange
    # The drawn line is centered in the text rect, while the manager lays
    # out from its top, so the caret comes from the drawn line and the
    # selection moves down to it.
    let
      caret = caretRect(textRect, layout, textField.insertionPoint)
      lineOffset = caret.origin.y - manager.caretRect(textField.insertionPoint).origin.y
    if textField.isEditing and selectedRange.length > 0:
      for rect in manager.selectionRects(selectedRange):
        discard context.addRectangle(
          rect(
            rect.origin.x, rect.origin.y + lineOffset, rect.size.width, rect.size.height
          ),
          style.selectionColor,
        )
    discard context.addText(textRect, layout)

    if textField.isEditing and textField.isEditable and selectedRange.length == 0:
      context.addRectangle(caret, style.text.color)

proc forwardFieldEditorMouse(
    textField: TextField, selector: MouseEventSelector, event: MouseEvent
): bool =
  let editor = textField.activeFieldEditor()
  if not editor.isNil:
    var editorEvent = event
    editorEvent.location = editor.pointFromView(event.location, textField)
    result = editor.handleMouse(selector, editorEvent)

protocol DefaultTextFieldEvents of ResponderEventProtocol:
  method mouseDown(textField: TextField, event: MouseEvent): bool =
    if event.button == mbPrimary and textField.isEnabled and
        textField.dropdownIndicatorRect().contains(event.location):
      let owner = textField.window()
      if owner of Window and textField.isEditable():
        discard Window(owner).makeFirstResponder(textField, focusVisible = false)
      emit textField.dropdownIndicatorPressed(textField)
      return true
    if event.button == mbPrimary and (
      textField.isEditable() or textField.isSelectable()
    ):
      let owner = textField.window()
      if owner of Window:
        discard Window(owner).makeFirstResponder(textField, focusVisible = false)
      if not textField.forwardFieldEditorMouse(mouseDown(), event):
        textField.selectedRange = initTextRange(textField.runeCount, 0)
      return true

  method mouseDragged(textField: TextField, event: MouseEvent): bool =
    textField.forwardFieldEditorMouse(mouseDragged(), event)

  method mouseUp(textField: TextField, event: MouseEvent): bool =
    textField.forwardFieldEditorMouse(mouseUp(), event)

  method keyDown(textField: TextField, event: KeyEvent): bool =
    if textField.isEditable() and event.modifiers - {kmShift} == {} and
        event.text.isInsertableText():
      textField.replaceSelectedText(event.text)
      return true

proc textFieldStyleContext(textField: TextField): StyleContext =
  let states: set[WidgetState] = textField.widgetStateSet()
  controlStyle(
    srTextField, states, id = textField.styleId, classes = textField.styleClasses
  )

protocol DefaultTextFieldLayout of ViewLayoutProtocol:
  method layoutStyleContext(textField: TextField): StyleContext =
    textField.textFieldStyleContext()

  method layoutSubviews(textField: TextField) =
    textField.syncLayout()
    textField.layoutFieldEditor()

protocol DefaultTextFieldAccessibility of AccessibilityProtocol:
  method accessibilityRole(textField: TextField): AccessibilityRole =
    if textField of Label: arStaticText else: arTextField

  method accessibilityLabel(textField: TextField): string =
    if textField.xAccessibilityLabel.len > 0:
      textField.xAccessibilityLabel
    elif textField of Label:
      textField.stringValue()
    else:
      textField.identifier()

  method accessibilityValue(textField: TextField): string =
    if textField of Label:
      ""
    else:
      textField.displayedText(textField.stringValue())

  method accessibilityTraits(textField: TextField): AccessibilityTraits =
    result = textField.xAccessibilityTraits
    if not textField.isEnabled():
      result.incl atDisabled
    if textField.focused():
      result.incl atFocused
    if textField.isEditable():
      result.incl atEditable
    if textField.isSelectable():
      result.incl atSelectable
    if textField of Label and Label(textField).xLabelStyle in {lsTitle, lsHeading}:
      result.incl atHeader

  method isAccessibilityElement(textField: TextField): bool =
    true

  method accessibilityTextLength(textField: TextField): int =
    if textField of Label:
      textField.stringValue().runeLen
    else:
      textField.stringValue().runeLen

  method accessibilitySelectedTextRange(textField: TextField): AccessibilityTextRange =
    if textField of Label:
      return initAccessibilityTextRange(0, 0)
    textField.selectedRange().toAccessibilityTextRange()

  method setAccessibilitySelectedTextRange(
      textField: TextField, range: AccessibilityTextRange
  ): bool =
    if (not textField.isEditable() and not textField.isSelectable()):
      return false
    textField.selectedRange = range.toTextRange()
    true

  method accessibilityInsertionPoint(textField: TextField): int =
    if textField of Label:
      0
    else:
      textField.insertionPoint()

  method setAccessibilityInsertionPoint(textField: TextField, index: int): bool =
    if (not textField.isEditable() and not textField.isSelectable()):
      return false
    textField.setCursor(index)
    true

  method accessibilityBoundsForTextRange(
      textField: TextField, range: AccessibilityTextRange
  ): seq[Rect] =
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return TextView(editor).accessibilityBoundsForTextRange(range)
    for rect in textField.layoutManager().selectionRects(range.toTextRange()):
      result.add textField.rectToWindow(rect)

  method accessibilityBoundsForCharacter(textField: TextField, index: int): Rect =
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return TextView(editor).accessibilityBoundsForCharacter(index)
    textField.rectToWindow(textField.layoutManager().characterRect(index))

  method accessibilityCharacterIndexAtPoint(textField: TextField, point: Point): int =
    let editor = textField.activeFieldEditor()
    if not editor.isNil:
      return TextView(editor).accessibilityCharacterIndexAtPoint(point)
    int(
      textField
        .layoutManager()
        .textRangeAtPoint(textField.pointFromWindow(point)).location
    )

  method accessibilityLineRange(
      textField: TextField, line: int
  ): AccessibilityTextRange =
    textField.layoutManager().lineRange(line).toAccessibilityTextRange()

  method accessibilityLineForCharacter(textField: TextField, index: int): int =
    textField.layoutManager().lineForIndex(index)

  method accessibilityBoundsForLine(textField: TextField, line: int): Rect =
    textField.rectToWindow(textField.layoutManager().lineBounds(line))

proc wrappedSize(textField: TextField, width: float32): Size =
  ## The field's size when its text wraps to fit `width`.
  let
    style = textField.effectiveAppearance().resolveTextFieldStyle(
        textField.textFieldStyleContext(), textField.textColor()
      )
    textWidth = style.textFieldTextRect(rect(0.0, 0.0, width, 0.0)).size.width
    textSize = textField.stringValue().wrappedTextSize(textWidth, style.text)
  initSize(width, style.textFieldControlSize(textSize).height)

protocol DefaultTextFieldCellMeasurement of CellMeasurementProtocol:
  method cellSize(cell: TextFieldCell): IntrinsicSize =
    let view = cell.controlView()
    if view of TextField:
      let
        textField = TextField(view)
        style = textField.effectiveAppearance().resolveTextFieldStyle(
            textField.textFieldStyleContext(), textField.textColor()
          )
        textSize =
          if textField.isEditable() or textField.isSelectable():
            textNaturalSize("", style.text)
          else:
            textNaturalSize(textField.stringValue(), style.text)
      return initIntrinsicSize(style.textFieldControlSize(textSize))

    let style = initAppearance().resolveTextFieldStyle(controlStyle(srTextField))
    initIntrinsicSize(style.textFieldControlSize(textNaturalSize("", style.text)))

  method cellSizeForBounds(cell: TextFieldCell, bounds: Rect): Size =
    let view = cell.controlView()
    if view of TextField and tfWraps in TextField(view).xFlags:
      return TextField(view).wrappedSize(bounds.size.width)
    cell.cellSize().resolveIntrinsicSize(bounds.size)

proc initTextFieldCellFields*(cell: TextFieldCell) =
  initActionCellFields(cell)
  discard cell.withProtocol(DefaultTextFieldCellMeasurement)
  discard cell.withProtocol(DefaultTextFieldCellEditing)

proc newTextFieldCell*(): TextFieldCell =
  result = TextFieldCell()
  initTextFieldCellFields(result)

proc textFieldCell*(textField: TextField): TextFieldCell =
  let controlCell = textField.cell()
  if controlCell of TextFieldCell:
    return TextFieldCell(controlCell)
  let replacement = newTextFieldCell()
  textField.setCell(replacement)
  replacement

proc initTextFieldFields*(textField: TextField, value = "", frame: Rect = AutoRect) =
  initControlFields(textField, frame, newTextFieldCell())
  textField.clipsToBounds = true
  textField.xStringValue = value
  textField.xAlignment = taLeft
  textField.xTextColor = color(0.0, 0.0, 0.0, 0.0)
  textField.xFlags = {tfEditable, tfSelectable}
  textField.xInsertionPoint = value.runeLen
  textField.xSelectionAnchor = textField.xInsertionPoint
  textField.xLayoutStorage = newTextStorage(value)
  textField.xLayoutManager = newTextLayoutManager(textField.xLayoutStorage)
  Control(textField).setObjectValue(toObj(value))
  textField.focusable = true
  discard textField.withProto()
  discard textField.withProtocol(DefaultTextFieldInput)
  discard textField.withProtocol(DefaultTextFieldCommands)
  discard textField.withProtocol(DefaultTextFieldFieldEditorClient)
  discard textField.withProtocol(DefaultTextFieldDrawing)
  discard textField.withProtocol(DefaultTextFieldEvents)
  discard textField.withProtocol(DefaultTextFieldLayout)
  discard textField.withProtocol(DefaultTextFieldAccessibility)
  textField.installTextFieldInputClientMethods()
  textField.applyInitialFrame(frame)

proc newTextField*(value = "", frame: Rect = AutoRect): TextField =
  result = TextField()
  initTextFieldFields(result, value, frame)

proc initSecureTextFieldFields*(
    textField: SecureTextField, value = "", frame: Rect = AutoRect
) =
  ## Initializes a custom `SecureTextField` subtype.
  initTextFieldFields(textField, value, frame)
  textField.xFlags.incl(tfSecure)
  textField.syncLayout()

proc newSecureTextField*(value = "", frame: Rect = AutoRect): SecureTextField =
  ## Creates a field for a password or other secret.
  result = SecureTextField()
  initSecureTextFieldFields(result, value, frame)

func labelStyleClass(style: LabelStyle): string =
  case style
  of lsBody: LabelStyleClass
  of lsTitle: LabelTitleStyleClass
  of lsHeading: LabelHeadingStyleClass
  of lsStatus: LabelStatusStyleClass
  of lsForm: LabelFormStyleClass

func labelStyleClasses(style: LabelStyle): seq[string] =
  if style == lsBody:
    @[LabelStyleClass]
  else:
    @[LabelStyleClass, style.labelStyleClass]

func defaultAlignment(style: LabelStyle): TextAlignment =
  case style
  of lsTitle: taCenter
  of lsForm: taRight
  else: taLeft

proc labelStyle*(label: Label): LabelStyle =
  label.xLabelStyle

proc `labelStyle=`*(label: Label, style: LabelStyle) =
  label.xLabelStyle = style
  label.styleClasses = style.labelStyleClasses()
  label.alignment = style.defaultAlignment()

protocol WrappingLabelLayout of ViewLayoutProtocol:
  method layoutSizeThatFits(label: Label, proposedSize: FittingSize): Size =
    # Wrapping text is as tall as its lines at the offered width.
    if tfWraps in label.xFlags and proposedSize.hasWidth:
      label.wrappedSize(proposedSize.width).constrainSize(proposedSize)
    else:
      label.intrinsicSizeThatFits(proposedSize)

proc wraps*(label: Label): bool =
  ## Whether the label wraps its text onto as many lines as its height holds,
  ## instead of clipping it to one line. `sizeThatFits` with a width then
  ## gives the height of the wrapped text.
  tfWraps in label.xFlags

proc `wraps=`*(label: Label, wraps: bool) =
  if label.wraps == wraps:
    return
  if wraps:
    label.xFlags.incl(tfWraps)
    if not label.measuresSizeThatFits():
      discard label.withProtocol(WrappingLabelLayout)
  else:
    label.xFlags.excl(tfWraps)
  label.invalidateIntrinsicContentSize()
  label.needsDisplay = true

proc initLabelFields*(
    label: Label, value = "", style: LabelStyle = lsBody, frame: Rect = AutoRect
) =
  initTextFieldFields(label, value, frame)
  label.editable = false
  label.selectable = false
  label.labelStyle = style

proc newLabel*(value = "", style: LabelStyle = lsBody, frame: Rect = AutoRect): Label =
  result = Label()
  initLabelFields(result, value, style, frame)

proc newTitleLabel*(value = "", frame: Rect = AutoRect): Label =
  newLabel(value, lsTitle, frame)

proc newHeadingLabel*(value = "", frame: Rect = AutoRect): Label =
  newLabel(value, lsHeading, frame)

proc newStatusLabel*(value = "", frame: Rect = AutoRect): Label =
  newLabel(value, lsStatus, frame)

proc newFormLabel*(value = "", frame: Rect = AutoRect): Label =
  newLabel(value, lsForm, frame)
