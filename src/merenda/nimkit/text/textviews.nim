import std/[hashes, math, options, strutils, unicode]

from figdraw import
  GlyphArrangement, arrangedGlyphs, glyphArrangementView, len, lineGlyphRanges,
  positions, runes, selectionRects, shareGlyphArrangement, spans, fonts, spanColors,
  `[]`
from pkg/vmath import x, y
from thetos/box import Box, isEmpty, unsafeGet

import sigils/core

import ../accessibility/accessibility
from ../app/animationtime import SharedAnimationRate
import ../app/dragging
import ../drawing
import ../core/events
import ../app/pasteboards
import ../app/workspaces
import ../core/selectors
import ../../foundation/urls
import ./textlayout
import ./textstorage
import ./textsnapshots
import ./textruneutils
import ./texttypes
import ../themes
import ../core/types
import ../view/views

export views
export textlayout
export textstorage
export texttypes

type
  TextViewFlag = enum
    tvEditable
    tvSelectable
    tvRichText
    tvFieldEditor
    tvAllowsUndo

  TextViewFlags = set[TextViewFlag]

  TextUndoRecord = object
    isDelta: bool
    position: int
    removed, inserted: TextStorage
    storageBefore: TextStorage
    storageAfter: TextStorage
    selectionBefore: TextRange
    selectionAfter: TextRange

  TextSelectionGranularity* = enum
    tsgCharacter
    tsgWord
    tsgLine
    tsgParagraph
    tsgDocument

  TextSubstitutionOption* = enum
    tsoSmartQuotes
    tsoSmartDashes
    tsoDataDetection

  TextSubstitutionOptions* = set[TextSubstitutionOption]

  TextCheckingKind* = enum
    tckSpelling
    tckGrammar
    tckLink
    tckData

  TextCheckingResult* = object
    kind*: TextCheckingKind
    range*: TextRange
    message*: string
    replacement*: string
    link*: string
    attributes*: TextAttributes

  TextRectSelection* = object
    anchor*: Point
    focus*: Point
    bounds*: Rect
    ranges*: seq[TextRange]

  TextSelectionDisplay* = enum
    tsdHighlight ## Fill the selected text with the selection color.
    tsdMarginBar
      ## Mark the selected lines with a bar in the left margin, leaving the
      ## text unpainted, as a reading cursor.

  TextFindIndicator* = object
    range*: TextRange
    rects*: seq[Rect]
    color*: Color
    visible*: bool

  TextCompletionPanel* = object
    prefix*: string
    range*: TextRange
    completions*: seq[string]
    selectedIndex*: int
    visible*: bool

  TextServiceRequest* = SelectedTextServiceRequest
  TextServiceResponse* = SelectedTextServiceResponse

  TextAttachmentCell* = object
    attachment*: TextAttachment
    range*: TextRange
    frame*: Rect

  TextAttachmentPresentation* = object
    attachment*: TextAttachment
    range*: TextRange
    frame*: Rect
    cell*: TextAttachmentCell
    view*: View

  TextPageLayoutOptions* = object
    pageSize*: Size
    contentInsets*: EdgeInsets
    firstPageNumber*: Natural
    displayScale*: float32

  TextPageFragment* = object
    pageIndex*: Natural
    pageNumber*: Natural
    containerIndex*: TextContainerIndex
    textRange*: TextRange
    pageRect*: Rect
    contentRect*: Rect
    usedRect*: Rect
    lineFragments*: seq[TextLineFragment]

  TextRulerMetrics* = object
    range*: TextRange
    paragraphStyle*: TextParagraphStyle
    rulerRect*: Rect
    firstLineHeadIndent*: float32
    headIndent*: float32
    tailIndent*: float32
    tabStops*: seq[TextTabStop]

  TextLayoutStabilityOptions* = object
    displayScale*: float32
    fontSize*: float32
    pageOptions*: TextPageLayoutOptions

  TextLayoutStabilitySnapshot* = object
    textHash*: int
    layoutHash*: int
    displayScale*: float32
    fontSize*: float32
    containerRect*: Rect
    usedRect*: Rect
    contentSize*: Size
    lineFragments*: seq[TextLineFragment]
    pageFragments*: seq[TextPageFragment]

  TextReplaceResult = object
    accepted: bool
    valueChanged: bool

  TextView* = ref object of View
    xTextStorage: TextStorage
    xTextContainer: TextContainer
    xLayoutManager: TextLayoutManager
    xPropagatesIntrinsicContentSizeChanges: bool
    xDelegate: DynamicAgent
    xTextChecker: DynamicAgent
    xFlags: TextViewFlags
    xAlignment: TextAlignment
    xSelectionAnchor: int
    xInsertionPoint: int
    xSelectionAffinity: TextAffinity
    xSelectionGranularity: TextSelectionGranularity
    xAllowsMultipleSelectedRanges: bool
    xSelectedRanges: seq[TextRange]
    xTextTint: TextTint
    xAllowsRectangularSelection: bool
    xRectangularSelection: TextRectSelection
    xTextColor: Color
    xTextStyleOverride: TextStyle
    xSelectionColor: Color
    xHasSelectionColorOverride: bool
    xSelectionDisplay: TextSelectionDisplay
    xTypingAttributes: TextAttributes
    xSelectedTextAttributes: TextAttributes
    xHasTextStyleOverride: bool
    xHasSelectedTextAttributes: bool
    xInsertionPointColor: Color
    xInsertionPointVisible: bool
    xInsertionPointBlinkPeriod: float32
    xMarkedTextAttributes: TextAttributes
    xHasMarkedTextAttributes: bool
    xFindIndicators: seq[TextFindIndicator]
    xCheckingResults: seq[TextCheckingResult]
    xCompletionPanel: TextCompletionPanel
    xSubstitutionOptions: TextSubstitutionOptions
    xSmartInsertDelete: bool
    xDefaultParagraphStyle: TextParagraphStyle
    xUsesRuler: bool
    xRulerVisible: bool
    xEditing: bool
    xMarkedRange: TextRange
    xHasMarkedText: bool
    xMarkedUndoStorage: TextStorage
    xMarkedUndoSelection: TextRange
    xUndoStack: seq[TextUndoRecord]
    xUndoHead: TextStorage
    xOwnsUndoStorage: bool
    xRedoStack: seq[TextUndoRecord]
    xUndoGroupingDepth: Natural
    xGroupedUndoBefore: TextStorage
    xGroupedUndoSelection: TextRange
    xHasGroupedUndo: bool
    xApplyingUndo: bool
    xSelectingWithMouse: bool
    xMouseSelectionGranularity: TextSelectionGranularity
    xMouseSelectionAnchorRange: TextRange
    xDraggingSession: DraggingSession

const
  TextUnderlayRenderSlot* = initRenderSlotId(0x54455854'u32, 1)
  TextLineRenderSlotNamespace = 0x544c494e'u32
  TextOverlayRenderSlot* = initRenderSlotId(0x54455854'u32, 2)
  TextViewportRenderSlot* = initRenderSlotId(0x54455854'u32, 3)
  SelectionMarginBarWidth = 3.0'f32
  SelectionMarginBarGap = 11.0'f32 ## Between the margin bar and the text.

func textLineRenderSlotId*(line: int): RenderSlotId =
  ## Returns the stable retained-render slot for one visual text line.
  initRenderSlotId(TextLineRenderSlotNamespace, max(line, 0).uint32)

proc invalidateTextSelectionDrawing(textView: TextView) =
  textView.setNeedsDisplayInRenderSlot(TextUnderlayRenderSlot)
  textView.setNeedsDisplayInRenderSlot(TextOverlayRenderSlot)

proc syncLayout(textView: TextView)
proc clearMarkedText(textView: TextView)
proc textViewStringValue(textView: TextView): string
proc setTextViewStringValue(textView: TextView, value: string)
proc textViewSelectedRange(textView: TextView): TextRange
proc setTextViewSelectedRange(textView: TextView, value: TextRange)
proc textViewInsertionPoint(textView: TextView): int
proc textViewSelectionAnchor(textView: TextView): int
proc updateTextContainer(textView: TextView)
proc currentVisualLineBounds(textView: TextView): tuple[first, last: int]
proc clampedRange(textView: TextView, range: TextRange): TextRange
proc setCursor*(textView: TextView, index: int, extending = false)
proc selectAllText*(textView: TextView)
proc replaceSelectedText*(textView: TextView, insertion: string)
proc insertTextValue*(textView: TextView, insertion: string)
proc setMarkedTextValue*(
  textView: TextView, text: string, selectedRange, replacementRange: TextRange
)

proc unmarkMarkedText*(textView: TextView)
proc copyText*(textView: TextView): bool
proc cutText*(textView: TextView): bool
proc pasteText*(textView: TextView): bool
proc undoText*(textView: TextView): bool
proc redoText*(textView: TextView): bool
proc deleteBackwardText*(textView: TextView)
proc deleteForwardText*(textView: TextView)
proc deleteWordBackwardText*(textView: TextView)
proc deleteWordForwardText*(textView: TextView)
proc deleteToBeginningOfLineText*(textView: TextView)
proc deleteToEndOfLineText*(textView: TextView)
proc insertLineBreakText*(textView: TextView)
proc insertParagraphSeparatorText*(textView: TextView)
proc moveLeftText*(textView: TextView, extending = false)
proc moveRightText*(textView: TextView, extending = false)
proc moveUpText*(textView: TextView, extending = false)
proc moveDownText*(textView: TextView, extending = false)
proc moveWordLeftText*(textView: TextView, extending = false)
proc moveWordRightText*(textView: TextView, extending = false)
proc moveToBeginningOfLineText*(textView: TextView, extending = false)
proc moveToEndOfLineText*(textView: TextView, extending = false)
proc moveToBeginningOfParagraphText*(textView: TextView)
proc moveToEndOfParagraphText*(textView: TextView)
proc moveToBeginningOfDocumentText*(textView: TextView, extending = false)
proc moveToEndOfDocumentText*(textView: TextView, extending = false)
proc attributedSubstringForRange*(
  textView: TextView, range: TextRange
): AttributedString

proc validAttributesForMarkedText*(textView: TextView): seq[string]
proc firstRectForCharacterRange*(textView: TextView, range: TextRange): Rect
proc characterIndexForPoint*(textView: TextView, point: Point): int
proc performTextInputCommand*(
  textView: TextView, selector: CommandSelector, sender: DynamicAgent = nil
): bool

proc textIndexAtPoint*(textView: TextView, point: Point): int
proc selectionRects*(textView: TextView, range: TextRange): seq[Rect]
proc characterRect*(textView: TextView, index: int): Rect
proc lineRange*(textView: TextView, line: int): TextRange
proc lineForIndex*(textView: TextView, index: int): int
proc lineBounds*(textView: TextView, line: int): Rect
proc selectedRanges*(textView: TextView): seq[TextRange]
proc beginEditing*(textView: TextView): bool
proc endEditing*(textView: TextView)
proc shouldChangeText(
  textView: TextView, range: TextRange, replacement: TextStorage
): bool

proc finishTextMutation(
  textView: TextView, changedRange: TextRange, valueChanged = true
)

func toAccessibilityTextRange(range: TextRange): AccessibilityTextRange =
  initAccessibilityTextRange(int(range.location), int(range.length))

func toTextRange(range: AccessibilityTextRange): TextRange =
  initTextRange(int(range.location), int(range.length))

protocol TextViewEvents:
  proc textWillChange*(textView: TextView, range: TextRange) {.signal.}
  proc textDidChange*(textView: TextView, sender: DynamicAgent) {.signal.}
  proc textSelectionDidChange*(textView: TextView, ranges: seq[TextRange]) {.signal.}
  proc textCommandDispatched*(
    textView: TextView, selector: CommandSelector, handled: bool
  ) {.signal.}

  proc textEditingDidBegin*(textView: TextView) {.signal.}
  proc textEditingDidEnd*(textView: TextView) {.signal.}

protocol TextViewDelegateProtocol:
  method tvShouldBeginEdit*(textView: TextView): bool {.optional.}
  method tvDidBeginEdit*(textView: TextView) {.optional.}
  method tvDidEndEdit*(textView: TextView) {.optional.}
  method tvShouldChange*(
    textView: TextView, range: TextRange, replacement: TextStorage
  ): bool {.optional.}

  method tvDidChange*(textView: TextView, range: TextRange) {.optional.}
  method tvSelectionChanged*(textView: TextView, ranges: seq[TextRange]) {.optional.}

  method tvClickedLink*(
    textView: TextView, link: string, range: TextRange
  ): bool {.optional.}

  method tvClickedAttachment*(
    textView: TextView, attachment: TextAttachment, range: TextRange
  ): bool {.optional.}

  method tvCompletions*(
    textView: TextView, prefix: string, range: TextRange
  ): seq[string] {.optional.}

  method tvValidateCommand*(
    textView: TextView, action: ActionSelector
  ): bool {.optional.}

  method tvPerformService*(
    textView: TextView, request: TextServiceRequest
  ): TextServiceResponse {.optional.}

  method tvAttachmentView*(
    textView: TextView, attachment: TextAttachment, range: TextRange, frame: Rect
  ): View {.optional.}

  method tvAttachmentCell*(
    textView: TextView, attachment: TextAttachment, range: TextRange, frame: Rect
  ): TextAttachmentCell {.optional.}

protocol TextViewCheckingProtocol:
  method tvCheckingResults*(
    textView: TextView, range: TextRange
  ): seq[TextCheckingResult] {.optional.}

  method tvDataDetections*(
    textView: TextView, range: TextRange
  ): seq[TextCheckingResult] {.optional.}

protocol TextViewHitTestingProtocol:
  method tvAttributeIndexAtPoint*(point: Point, nearestIndex: int): int {.optional.}
    ## Return the character at the interactive region, or -1 outside it.

proc textDrawRect(textView: TextView): Rect =
  ## Text is laid out in content coordinates, independent of any bounds offset.
  rect(initPoint(0.0'f32, 0.0'f32), textView.bounds.size).inset(
    textView.xTextContainer.insets
  )

proc scrollInsertionPointToVisible*(textView: TextView) =
  ## Shift a field editor's bounds origin so its single-line insertion point
  ## stays within the visible width.
  if textView.isNil or tvFieldEditor notin textView.xFlags or
      textView.xLayoutManager.isNil:
    return
  let bounds = textView.bounds
  if bounds.size.width <= 0.0'f32:
    return
  textView.updateTextContainer()
  let
    manager = textView.xLayoutManager
    trailingInset = textView.xTextContainer.insets.right
    caret = manager.caretRect(textView.xInsertionPoint)
    contentMaxX = manager.caretRect(textView.xTextStorage.len).maxX + trailingInset
    maxOffset = max(contentMaxX - bounds.size.width, 0.0'f32)
  var offset = bounds.origin.x
  if caret.minX < offset:
    offset = caret.minX - textView.xTextContainer.insets.left
  elif caret.maxX + trailingInset > offset + bounds.size.width:
    offset = caret.maxX + trailingInset - bounds.size.width
  offset = clamp(offset, 0.0'f32, maxOffset)
  textView.setBoundsOriginFromLayout(initPoint(offset, bounds.origin.y))

proc dispatchSelectionChanged(textView: TextView, before: seq[TextRange]) =
  if textView.isNil:
    return
  textView.scrollInsertionPointToVisible()
  let after = textView.selectedRanges()
  if after == before:
    return
  emit textView.textSelectionDidChange(after)
  if not textView.xDelegate.isNil:
    discard textView.xDelegate.trySendLocal(
      tvSelectionChanged(), (textView: textView, ranges: after)
    )
  textView.postAccessibilityNotification(anSelectionChanged)

proc postSelectionChanged(textView: TextView, before: TextRange) =
  textView.dispatchSelectionChanged(@[before])

proc showInsertionPoint(textView: TextView) =
  if textView.xInsertionPointVisible:
    return
  textView.xInsertionPointVisible = true
  textView.setNeedsDisplayInRenderSlot(TextOverlayRenderSlot)

proc isControlInput(rune: Rune): bool =
  let code = rune.int
  code < 32 or (code >= 127 and code <= 159)

proc isInsertableText*(text: string): bool =
  if text.len == 0:
    return false
  for rune in text.runes:
    if rune.isControlInput:
      return false
  true

proc shouldInsertText(event: KeyEvent): bool =
  if event.modifiers - {kmShift} != {}:
    return false
  event.text.isInsertableText()

proc clampIndex(total, index: int): int {.inline.} =
  max(0, min(index, total))

const ValidMarkedTextAttributes* = [
  "foregroundColor", "fontName", "fontSize", "language", "paragraphStyle",
  "baselineOffset", "kerning", "ligatureLevel", "expansion", "backgroundColor",
  "shadow", "link", "underlineStyle", "strikethroughStyle", "attachment", "underline",
  "strikethrough",
]

proc initTextCheckingResult*(
    kind: TextCheckingKind,
    range: TextRange,
    message = "",
    replacement = "",
    link = "",
    attributes = defaultTextAttributes(),
): TextCheckingResult =
  TextCheckingResult(
    kind: kind,
    range: range,
    message: message,
    replacement: replacement,
    link: link,
    attributes: attributes,
  )

proc lineRangeAtIndex(textView: TextView, index: int): TextRange =
  let line = textView.lineForIndex(index)
  textView.lineRange(line)

proc paragraphRangeAtIndex(textView: TextView, index: int): TextRange =
  textView.xTextStorage.paragraphRangeForRange(initTextRange(index, 0))

proc selectionRangeForGranularity(
    textView: TextView, index: int, granularity: TextSelectionGranularity
): TextRange =
  case granularity
  of tsgCharacter:
    initTextRange(index, 0)
  of tsgWord:
    textView.textViewStringValue().wordRangeAt(index)
  of tsgLine:
    textView.lineRangeAtIndex(index)
  of tsgParagraph:
    textView.paragraphRangeAtIndex(index)
  of tsgDocument:
    initTextRange(0, textView.xTextStorage.len)

proc textStorage*(textView: TextView): TextStorage =
  textView.xTextStorage

proc propagatesIntrinsicContentSizeChanges*(textView: TextView): bool =
  textView.xPropagatesIntrinsicContentSizeChanges

proc `propagatesIntrinsicContentSizeChanges=`*(textView: TextView, value: bool) =
  if textView.xPropagatesIntrinsicContentSizeChanges == value:
    return
  textView.xPropagatesIntrinsicContentSizeChanges = value
  if value:
    textView.invalidateIntrinsicContentSize()

proc invalidateTextViewIntrinsicContentSize(textView: TextView) =
  if textView.xPropagatesIntrinsicContentSizeChanges:
    textView.invalidateIntrinsicContentSize()

proc setTextTint*(textView: TextView, range: TextRange, tint: Color) =
  ## Multiply the current foreground colors in one temporary rune range.
  ## Replaces any previous tint without editing the text or its layout.
  let next = TextTint(range: range, color: tint)
  if textView.xTextTint != next:
    textView.xTextTint = next
    textView.setNeedsDisplayInRenderSlot(TextViewportRenderSlot)

proc clearTextTint*(textView: TextView) =
  ## Show the current stored colors again, including any highlighting updates.
  textView.setTextTint(TextRange(), Color())

proc `textStorage=`*(textView: TextView, storage: TextStorage) =
  let
    previousValue = textView.textViewStringValue()
    previousSelection = textView.textViewSelectedRange()
  textView.xTextTint = TextTint()
  textView.xOwnsUndoStorage = false
  textView.xTextStorage =
    if storage.isNil:
      newTextStorage()
    else:
      storage
  textView.syncLayout()
  let total = textView.xTextStorage.len
  textView.xInsertionPoint = clampIndex(total, textView.xInsertionPoint)
  textView.xSelectionAnchor = clampIndex(total, textView.xSelectionAnchor)
  let
    selectionStart = min(textView.xSelectionAnchor, textView.xInsertionPoint)
    selectionStop = max(textView.xSelectionAnchor, textView.xInsertionPoint)
  textView.xSelectedRanges =
    @[initTextRange(selectionStart, selectionStop - selectionStart)]
  textView.clearMarkedText()
  textView.invalidateTextViewIntrinsicContentSize()
  textView.needsDisplay = true
  if textView.textViewStringValue() != previousValue:
    textView.postAccessibilityNotification(anValueChanged)
  textView.postSelectionChanged(previousSelection)

proc layoutManager*(textView: TextView): TextLayoutManager =
  textView.xLayoutManager

proc textContainer*(textView: TextView): TextContainer =
  textView.xTextContainer

proc `textContainer=`*(textView: TextView, container: TextContainer) =
  textView.xTextContainer = container
  textView.syncLayout()
  textView.needsDisplay = true

proc textViewStringValue(textView: TextView): string =
  textView.xTextStorage.stringValue()

proc setTextViewStringValue(textView: TextView, value: string) =
  let previousValue = textView.textViewStringValue()
  if previousValue == value:
    return
  let
    previousRanges = textView.selectedRanges()
    replacement = newTextStorage(value, textView.xTypingAttributes)
    changedRange = initTextRange(0, previousValue.runeLen)
  if not textView.shouldChangeText(changedRange, replacement):
    return
  emit textView.textWillChange(changedRange)
  textView.xTextStorage.stringValue = value
  let total = textView.xTextStorage.len
  textView.xInsertionPoint = total
  textView.xSelectionAnchor = total
  textView.xSelectedRanges = @[initTextRange(total, 0)]
  textView.showInsertionPoint()
  textView.clearMarkedText()
  textView.finishTextMutation(initTextRange(0, total))
  textView.dispatchSelectionChanged(previousRanges)

proc editable*(textView: TextView): bool =
  tvEditable in textView.xFlags

proc `editable=`*(textView: TextView, editable: bool) =
  if editable == textView.editable:
    return
  if editable:
    textView.xFlags.incl tvEditable
  else:
    textView.xFlags.excl tvEditable
  textView.focusable = tvEditable in textView.xFlags or tvSelectable in textView.xFlags

proc selectable*(textView: TextView): bool =
  tvSelectable in textView.xFlags

proc `selectable=`*(textView: TextView, selectable: bool) =
  if selectable == textView.selectable:
    return
  if selectable:
    textView.xFlags.incl tvSelectable
  else:
    textView.xFlags.excl tvSelectable
  textView.focusable = tvEditable in textView.xFlags or tvSelectable in textView.xFlags

proc richText*(textView: TextView): bool =
  tvRichText in textView.xFlags

proc `richText=`*(textView: TextView, richText: bool) =
  if richText == textView.richText:
    return
  if richText:
    textView.xFlags.incl tvRichText
  else:
    textView.xFlags.excl tvRichText

proc isFieldEditor*(textView: TextView): bool =
  tvFieldEditor in textView.xFlags

proc `fieldEditor=`*(textView: TextView, fieldEditor: bool) =
  if fieldEditor == textView.isFieldEditor:
    return
  if fieldEditor:
    textView.xFlags.incl tvFieldEditor
  else:
    textView.xFlags.excl tvFieldEditor

proc allowsUndo*(textView: TextView): bool =
  tvAllowsUndo in textView.xFlags

proc `allowsUndo=`*(textView: TextView, allowsUndo: bool) =
  if allowsUndo == textView.allowsUndo:
    return
  if allowsUndo:
    textView.xFlags.incl tvAllowsUndo
  else:
    textView.xFlags.excl tvAllowsUndo
    textView.xUndoStack.setLen(0)
    textView.xRedoStack.setLen(0)
    textView.xUndoHead = nil
    textView.xMarkedUndoStorage = nil
    textView.xGroupedUndoBefore = nil
    textView.xHasGroupedUndo = false

proc delegate*(textView: TextView): DynamicAgent =
  textView.xDelegate

proc `delegate=`*(textView: TextView, delegate: DynamicAgent) =
  textView.xDelegate = delegate

proc textChecker*(textView: TextView): DynamicAgent =
  textView.xTextChecker

proc `textChecker=`*(textView: TextView, checker: DynamicAgent) =
  textView.xTextChecker = checker

proc alignment*(textView: TextView): TextAlignment =
  textView.xAlignment

proc `alignment=`*(textView: TextView, alignment: TextAlignment) =
  if textView.xAlignment == alignment:
    return
  textView.xAlignment = alignment
  textView.syncLayout()
  textView.needsDisplay = true

proc textColor*(textView: TextView): Color =
  if textView.xTextColor.a > 0.0:
    textView.xTextColor
  else:
    textView
      .effectiveAppearance()
      .resolveTextFieldStyle(
        controlStyle(
          if textView.isFieldEditor: srTextField else: srTextView,
          textView.widgetStateSet(),
          id = textView.styleId,
          classes = textView.styleClasses,
        )
      ).text.color

proc textStyle(textView: TextView): TextStyle =
  if textView.isNil:
    return initAppearance().resolveTextStyle(
        controlStyle(srTextView), color(0.08, 0.09, 0.11), insets(0.0)
      )
  if textView.xHasTextStyleOverride:
    result = textView.xTextStyleOverride
    if textView.xTextColor.a > 0.0:
      result.color = textView.xTextColor
    return
  let role = if textView.isFieldEditor: srTextField else: srTextView
  result = textView.effectiveAppearance().resolveTextStyle(
      controlStyle(
        role,
        textView.widgetStateSet(),
        id = textView.styleId,
        classes = textView.styleClasses,
      ),
      color(0.08, 0.09, 0.11),
      insets(0.0),
    )
  if textView.xTextColor.a > 0.0:
    result.color = textView.xTextColor

proc resolvedTextStyle*(textView: TextView): TextStyle =
  ## Resolves the text style currently used for layout and drawing.
  textView.textStyle()

proc setTextStyleOverride*(textView: TextView, style: TextStyle) =
  textView.xTextStyleOverride = style
  textView.xHasTextStyleOverride = true
  textView.xTypingAttributes =
    defaultTextAttributes(style.color, style.fontSize, style.fontName, style.language)
  textView.syncLayout()
  textView.needsDisplay = true

proc clearTextStyleOverride*(textView: TextView) =
  if not textView.xHasTextStyleOverride:
    return
  textView.xHasTextStyleOverride = false
  let style = textView.textStyle()
  textView.xTypingAttributes =
    defaultTextAttributes(style.color, style.fontSize, style.fontName, style.language)
  textView.syncLayout()
  textView.needsDisplay = true

proc `textColor=`*(textView: TextView, color: Color) =
  if textView.xTextColor == color:
    return
  textView.xTextColor = color
  let style = textView.textStyle()
  textView.xTypingAttributes =
    defaultTextAttributes(style.color, style.fontSize, style.fontName, style.language)
  textView.needsDisplay = true

func contentSelectionColor*(themeColor, background: Color): Color =
  ## Keep the theme's selection hue, with a lightness and opacity that leave
  ## text readable on a background chosen by a content theme. Theme selection
  ## colors are tuned for the theme's own fields, and some are nearly opaque.
  let
    darkBackground =
      0.2126'f32 * background.r + 0.7152'f32 * background.g + 0.0722'f32 * background.b <
      0.5'f32
    hue = themeColor.hsl()
  result = hsl(hue.h, hue.s, 55.0'f32).color()
  result.a = (if darkBackground: 0.42'f32 else: 0.32'f32)

proc selectionColor*(textView: TextView): Color =
  ## The override, or the theme's text selection color. A text view that
  ## paints its own background, as content-themed readers do, gets that color
  ## adapted to its background.
  if textView.xHasSelectionColorOverride:
    return textView.xSelectionColor
  let role = if textView.isFieldEditor: srTextField else: srTextView
  result = textView.effectiveAppearance().resolveColor(
      controlStyle(
        role,
        textView.widgetStateSet(),
        id = textView.styleId,
        classes = textView.styleClasses,
      ),
      StyleSelectionColor,
      textView.xSelectionColor,
    )
  let background = textView.backgroundColor
  if background.a >= 0.5'f32:
    result = result.contentSelectionColor(background)

proc `selectionColor=`*(textView: TextView, color: Color) =
  if textView.xHasSelectionColorOverride and textView.xSelectionColor == color:
    return
  textView.xSelectionColor = color
  textView.xHasSelectionColorOverride = true
  textView.setNeedsDisplayInRenderSlot(TextUnderlayRenderSlot)

proc clearSelectionColorOverride*(textView: TextView) =
  if not textView.xHasSelectionColorOverride:
    return
  textView.xHasSelectionColorOverride = false
  textView.setNeedsDisplayInRenderSlot(TextUnderlayRenderSlot)

proc selectionDisplay*(textView: TextView): TextSelectionDisplay =
  textView.xSelectionDisplay

proc `selectionDisplay=`*(textView: TextView, display: TextSelectionDisplay) =
  ## Choose how the selection shows: highlighted, or as a bar in the margin
  ## beside its lines.
  if textView.xSelectionDisplay == display:
    return
  textView.xSelectionDisplay = display
  textView.setNeedsDisplayInRenderSlot(TextUnderlayRenderSlot)

proc selectedTextAttributes*(textView: TextView): TextAttributes =
  if not textView.xHasSelectedTextAttributes:
    defaultTextAttributes(color(1.0, 1.0, 1.0, 1.0))
  else:
    textView.xSelectedTextAttributes

proc `selectedTextAttributes=`*(textView: TextView, attributes: TextAttributes) =
  textView.xSelectedTextAttributes = attributes
  textView.xHasSelectedTextAttributes = true
  textView.needsDisplay = true

proc clearSelectedTextAttributes*(textView: TextView) =
  textView.xHasSelectedTextAttributes = false
  textView.needsDisplay = true

proc typingAttributes*(textView: TextView): TextAttributes =
  textView.xTypingAttributes

proc `typingAttributes=`*(textView: TextView, attributes: TextAttributes) =
  if textView.xTypingAttributes == attributes:
    return
  textView.xTypingAttributes = attributes

proc insertionPointColor*(textView: TextView): Color =
  if textView.xInsertionPointColor.a > 0.0:
    textView.xInsertionPointColor
  else:
    textView.textColor()

proc `insertionPointColor=`*(textView: TextView, color: Color) =
  if textView.xInsertionPointColor == color:
    return
  textView.xInsertionPointColor = color
  textView.setNeedsDisplayInRenderSlot(TextOverlayRenderSlot)

proc insertionPointVisible*(textView: TextView): bool =
  textView.xInsertionPointVisible

proc `insertionPointVisible=`*(textView: TextView, visible: bool) =
  if textView.xInsertionPointVisible == visible:
    return
  textView.xInsertionPointVisible = visible
  textView.setNeedsDisplayInRenderSlot(TextOverlayRenderSlot)

proc insertionPointBlinkPeriod*(textView: TextView): float32 =
  textView.xInsertionPointBlinkPeriod

proc `insertionPointBlinkPeriod=`*(textView: TextView, period: float32) =
  textView.xInsertionPointBlinkPeriod = max(period, 0.0'f32)

proc markedTextAttributes*(textView: TextView): TextAttributes =
  textView.xMarkedTextAttributes

proc `markedTextAttributes=`*(textView: TextView, attributes: TextAttributes) =
  if textView.xHasMarkedTextAttributes and textView.xMarkedTextAttributes == attributes:
    return
  textView.xMarkedTextAttributes = attributes
  textView.xHasMarkedTextAttributes = true
  textView.needsDisplay = true

proc selectionAffinity*(textView: TextView): TextAffinity =
  textView.xSelectionAffinity

proc `selectionAffinity=`*(textView: TextView, affinity: TextAffinity) =
  textView.xSelectionAffinity = affinity

proc selectionGranularity*(textView: TextView): TextSelectionGranularity =
  textView.xSelectionGranularity

proc `selectionGranularity=`*(
    textView: TextView, granularity: TextSelectionGranularity
) =
  if textView.xSelectionGranularity == granularity:
    return
  textView.xSelectionGranularity = granularity

proc allowsMultipleSelectedRanges*(textView: TextView): bool =
  textView.xAllowsMultipleSelectedRanges

proc `allowsMultipleSelectedRanges=`*(textView: TextView, value: bool) =
  if textView.xAllowsMultipleSelectedRanges == value:
    return
  textView.xAllowsMultipleSelectedRanges = value
  if not value and textView.xSelectedRanges.len > 1:
    textView.setTextViewSelectedRange(textView.xSelectedRanges[0])

proc allowsRectangularSelection*(textView: TextView): bool =
  textView.xAllowsRectangularSelection

proc `allowsRectangularSelection=`*(textView: TextView, value: bool) =
  textView.xAllowsRectangularSelection = value
  if not value:
    textView.xRectangularSelection = TextRectSelection()

proc rectangularSelection*(textView: TextView): TextRectSelection =
  textView.xRectangularSelection

proc findIndicators*(textView: TextView): seq[TextFindIndicator] =
  textView.xFindIndicators

proc checkingResults*(textView: TextView): seq[TextCheckingResult] =
  textView.xCheckingResults

proc completionPanel*(textView: TextView): TextCompletionPanel =
  textView.xCompletionPanel

proc substitutionOptions*(textView: TextView): TextSubstitutionOptions =
  textView.xSubstitutionOptions

proc `substitutionOptions=`*(textView: TextView, options: TextSubstitutionOptions) =
  textView.xSubstitutionOptions = options

proc smartInsertDeleteEnabled*(textView: TextView): bool =
  textView.xSmartInsertDelete

proc `smartInsertDeleteEnabled=`*(textView: TextView, enabled: bool) =
  textView.xSmartInsertDelete = enabled

proc defaultParagraphStyle*(textView: TextView): TextParagraphStyle =
  textView.xDefaultParagraphStyle

proc `defaultParagraphStyle=`*(textView: TextView, style: TextParagraphStyle) =
  textView.xDefaultParagraphStyle = style
  textView.xTypingAttributes.paragraphStyle = style

proc usesRuler*(textView: TextView): bool =
  textView.xUsesRuler

proc `usesRuler=`*(textView: TextView, value: bool) =
  textView.xUsesRuler = value
  if not value:
    textView.xRulerVisible = false

proc rulerVisible*(textView: TextView): bool =
  textView.xUsesRuler and textView.xRulerVisible

proc `rulerVisible=`*(textView: TextView, value: bool) =
  textView.xRulerVisible = value and textView.xUsesRuler

proc hasMarkedText*(textView: TextView): bool =
  textView.xHasMarkedText

proc markedRange*(textView: TextView): TextRange =
  if textView.hasMarkedText:
    textView.xMarkedRange
  else:
    initTextRange(0, 0)

proc attributedSubstringForRange*(
    textView: TextView, range: TextRange
): AttributedString =
  if textView.xTextStorage.isNil:
    return newTextStorage()
  textView.xTextStorage.sliceTextStorage(textView.clampedRange(range))

proc validAttributesForMarkedText*(textView: TextView): seq[string] =
  discard textView
  @ValidMarkedTextAttributes

proc firstRectForCharacterRange*(textView: TextView, range: TextRange): Rect =
  let clamped = textView.clampedRange(range)
  if clamped.length > 0:
    let rects = textView.selectionRects(clamped)
    if rects.len > 0:
      return textView.rectToWindow(rects[0])
  textView.rectToWindow(textView.characterRect(int(clamped.location)))

proc characterIndexForPoint*(textView: TextView, point: Point): int =
  textView.textIndexAtPoint(textView.pointFromWindow(point))

proc textViewInsertionPoint(textView: TextView): int =
  textView.xInsertionPoint

proc textViewSelectionAnchor(textView: TextView): int =
  textView.xSelectionAnchor

proc updateTypingAttributesForSelection(textView: TextView) =
  if textView.xTextStorage.len == 0:
    return
  let
    total = textView.xTextStorage.len
    anchor = clampIndex(total, textView.xSelectionAnchor)
    cursor = clampIndex(total, textView.xInsertionPoint)
    selectedStart = min(anchor, cursor)
    index =
      if anchor == cursor and cursor > 0:
        min(cursor - 1, total - 1)
      else:
        max(0, min(selectedStart, total - 1))
  textView.xTypingAttributes = textView.xTextStorage.attributesAt(index)

proc textViewSelectedRange(textView: TextView): TextRange =
  if textView.xSelectedRanges.len > 0:
    return textView.xSelectedRanges[0]
  let
    start = min(textView.xSelectionAnchor, textView.xInsertionPoint)
    stop = max(textView.xSelectionAnchor, textView.xInsertionPoint)
  initTextRange(start, stop - start)

proc normalizedSelectedRanges(
    textView: TextView, ranges: openArray[TextRange]
): seq[TextRange] =
  for range in ranges:
    result.add textView.clampedRange(range)
    if not textView.xAllowsMultipleSelectedRanges:
      break
  if result.len == 0:
    result.add initTextRange(textView.xInsertionPoint, 0)

proc setTextViewSelectedRange(textView: TextView, value: TextRange) =
  let previousRanges = textView.selectedRanges()
  let
    total = textView.xTextStorage.len
    start = max(0, min(int(value.location), total))
    length = max(0, min(int(value.length), total - start))
    clamped = initTextRange(start, length)
  textView.xSelectionAnchor = start
  textView.xInsertionPoint = start + length
  textView.xSelectedRanges = @[clamped]
  textView.updateTypingAttributesForSelection()
  textView.showInsertionPoint()
  textView.invalidateTextSelectionDrawing()
  textView.dispatchSelectionChanged(previousRanges)

proc stringValue*(textView: TextView): string =
  textView.textViewStringValue()

proc `stringValue=`*(textView: TextView, value: string) =
  textView.setTextViewStringValue(value)

proc setStringValue*(textView: TextView, value: string) =
  textView.setTextViewStringValue(value)

proc selectedRange*(textView: TextView): TextRange =
  textView.textViewSelectedRange()

proc `selectedRange=`*(textView: TextView, value: TextRange) =
  textView.setTextViewSelectedRange(value)

proc setSelectedRange*(textView: TextView, value: TextRange) =
  textView.setTextViewSelectedRange(value)

proc selectedRanges*(textView: TextView): seq[TextRange] =
  if textView.xSelectedRanges.len == 0:
    @[textView.textViewSelectedRange()]
  else:
    textView.xSelectedRanges

proc setSelectedRanges*(textView: TextView, ranges: openArray[TextRange]) =
  let nextRanges = textView.normalizedSelectedRanges(ranges)
  if nextRanges.len == 0:
    return
  let previousRanges = textView.selectedRanges()
  textView.xSelectedRanges = nextRanges
  textView.xSelectionAnchor = int(nextRanges[0].location)
  textView.xInsertionPoint = nextRanges[0].maxIndex
  textView.updateTypingAttributesForSelection()
  textView.showInsertionPoint()
  textView.invalidateTextSelectionDrawing()
  textView.dispatchSelectionChanged(previousRanges)

proc `selectedRanges=`*(textView: TextView, ranges: seq[TextRange]) =
  textView.setSelectedRanges(ranges)

proc selectRange*(textView: TextView, index: int, granularity = tsgCharacter) =
  textView.setTextViewSelectedRange(
    textView.selectionRangeForGranularity(index, granularity)
  )

proc setRectangularSelection*(
    textView: TextView, anchor, focus: Point
): TextRectSelection =
  if not textView.xAllowsRectangularSelection:
    return TextRectSelection()
  let
    x0 = min(anchor.x, focus.x)
    y0 = min(anchor.y, focus.y)
    x1 = max(anchor.x, focus.x)
    y1 = max(anchor.y, focus.y)
    bounds = rect(x0, y0, x1 - x0, y1 - y0)
  var ranges: seq[TextRange]
  textView.updateTextContainer()
  for fragment in textView.xLayoutManager.lineFragments():
    if fragment.fragmentRect.intersection(bounds).isEmpty:
      discard
    else:
      ranges.add fragment.textRange
  textView.xRectangularSelection =
    TextRectSelection(anchor: anchor, focus: focus, bounds: bounds, ranges: ranges)
  if ranges.len > 0:
    textView.setSelectedRanges(ranges)
  textView.xRectangularSelection

proc insertionPoint*(textView: TextView): int =
  textView.textViewInsertionPoint()

proc selectionAnchor*(textView: TextView): int =
  textView.textViewSelectionAnchor()

proc currentSelection(textView: TextView): tuple[start, stop: int] =
  let
    total = textView.xTextStorage.len
    anchor = clampIndex(total, textView.xSelectionAnchor)
    cursor = clampIndex(total, textView.xInsertionPoint)
  result.start = min(anchor, cursor)
  result.stop = max(anchor, cursor)

proc clampedRange(textView: TextView, range: TextRange): TextRange =
  let
    total = textView.xTextStorage.len
    start = clampIndex(total, int(range.location))
    length = max(0, min(int(range.length), total - start))
  initTextRange(start, length)

proc setSelection(textView: TextView, range: TextRange) =
  let previousRanges = textView.selectedRanges()
  let clamped = textView.clampedRange(range)
  textView.xSelectionAnchor = int(clamped.location)
  textView.xInsertionPoint = clamped.maxIndex
  textView.xSelectedRanges = @[clamped]
  textView.updateTypingAttributesForSelection()
  textView.showInsertionPoint()
  textView.dispatchSelectionChanged(previousRanges)

proc clearMarkedText(textView: TextView) =
  textView.xHasMarkedText = false
  textView.xMarkedRange = initTextRange(0, 0)
  textView.xMarkedUndoStorage = nil
  textView.xMarkedUndoSelection = initTextRange(0, 0)

proc denseUndoRuns(storage: TextStorage): bool =
  var stop = 0
  for run in storage.runs(initTextRange(0, storage.len)):
    if int(run.range.location) != stop or run.range.length == 0:
      return false
    stop = run.range.maxIndex
  stop == storage.len

proc sameUndoContent(first, second: TextStorage): bool =
  if first.len != second.len or not first.sameStorageText(second) or
      not first.denseUndoRuns() or not second.denseUndoRuns():
    return false
  for run in first.runs(initTextRange(0, first.len)):
    let other = second.attributeRunAt(int(run.range.location))
    if run.range != other.range or run.attributes != other.attributes:
      return false
  true

proc sameUndoSegment(
    first: TextStorage, firstStart: int, second: TextStorage, secondStart, length: int
): bool =
  let
    firstSnapshot = first.textSnapshot()
    secondSnapshot = second.textSnapshot()
    firstByte = firstSnapshot.byteOffset(firstStart)
    secondByte = secondSnapshot.byteOffset(secondStart)
    firstEnd = firstSnapshot.byteOffset(firstStart + length)
    secondEnd = secondSnapshot.byteOffset(secondStart + length)
    byteCount = firstEnd - firstByte
  if byteCount != secondEnd - secondByte:
    return false
  if byteCount > 0 and
      not equalMem(
        unsafeAddr firstSnapshot.bytes[firstByte],
        unsafeAddr secondSnapshot.bytes[secondByte],
        byteCount,
      ):
    return false
  var offset = 0
  while offset < length:
    let
      firstRun = first.attributeRunAt(firstStart + offset)
      secondRun = second.attributeRunAt(secondStart + offset)
    if firstRun.attributes != secondRun.attributes:
      return false
    let step = min(
      length - offset,
      min(
        firstRun.range.maxIndex - firstStart - offset,
        secondRun.range.maxIndex - secondStart - offset,
      ),
    )
    if step <= 0:
      return false
    offset += step
  true

proc matchesUndoEdit(
    before, after: TextStorage, range: TextRange, inserted: TextStorage
): bool =
  let
    start = int(range.location)
    tailLength = before.len - range.maxIndex
  if after.len != before.len - int(range.length) + inserted.len or
      not after.denseUndoRuns():
    return false
  before.sameUndoSegment(0, after, 0, start) and
    inserted.sameUndoSegment(0, after, start, inserted.len) and
    before.sameUndoSegment(range.maxIndex, after, start + inserted.len, tailLength)

proc undoDeltaStorage(
    source: TextStorage, record: TextUndoRecord, backwards: bool
): TextStorage =
  result = source.copyTextStorage()
  let
    removed = if backwards: record.inserted else: record.removed
    inserted = if backwards: record.removed else: record.inserted
  result.replace(initTextRange(record.position, removed.len), inserted)

proc materializeUndoHistory(textView: TextView) =
  ## Break a delta chain into independent snapshots before an unrecorded change
  ## or a snapshot-only operation creates a discontinuity in history.
  if textView.xUndoHead.isNil:
    return
  var cursor = textView.xUndoHead
  for index in countdown(textView.xUndoStack.high, 0):
    if textView.xUndoStack[index].isDelta:
      let before = cursor.undoDeltaStorage(textView.xUndoStack[index], true)
      textView.xUndoStack[index].storageBefore = before
      textView.xUndoStack[index].storageAfter = cursor
      textView.xUndoStack[index].isDelta = false
      textView.xUndoStack[index].removed = nil
      textView.xUndoStack[index].inserted = nil
    cursor = textView.xUndoStack[index].storageBefore

proc recordUndo(
    textView: TextView,
    before: TextStorage,
    beforeSelection: TextRange,
    afterSelection: TextRange,
) =
  if before.isNil or textView.xApplyingUndo or not textView.allowsUndo:
    return
  if textView.xUndoGroupingDepth > 0:
    if not textView.xHasGroupedUndo:
      textView.xGroupedUndoBefore = before
      textView.xGroupedUndoSelection = beforeSelection
      textView.xHasGroupedUndo = true
    return
  if beforeSelection == afterSelection and before.sameUndoContent(textView.xTextStorage):
    return
  textView.xRedoStack.setLen(0)
  var hasDeltas = false
  for record in textView.xUndoStack:
    if record.isDelta:
      hasDeltas = true
      break
  if hasDeltas and
      (not textView.xOwnsUndoStorage or not textView.xUndoHead.sameUndoContent(before)):
    textView.materializeUndoHistory()
  let after = textView.xTextStorage.copyTextStorage()
  textView.xUndoHead = after
  textView.xUndoStack.add TextUndoRecord(
    storageBefore: before,
    storageAfter: after,
    selectionBefore: beforeSelection,
    selectionAfter: afterSelection,
  )

proc beginUndoGrouping*(textView: TextView) =
  inc textView.xUndoGroupingDepth

proc endUndoGrouping*(textView: TextView) =
  if textView.xUndoGroupingDepth == 0:
    return
  dec textView.xUndoGroupingDepth
  if textView.xUndoGroupingDepth > 0 or not textView.xHasGroupedUndo:
    return
  let
    before = textView.xGroupedUndoBefore
    beforeSelection = textView.xGroupedUndoSelection
    afterSelection = textView.textViewSelectedRange()
  textView.xHasGroupedUndo = false
  textView.xGroupedUndoBefore = nil
  textView.recordUndo(before, beforeSelection, afterSelection)

proc beginEditing*(textView: TextView): bool =
  if textView.xEditing:
    return true
  if not textView.xDelegate.isNil:
    let shouldBegin =
      textView.xDelegate.trySendLocal(tvShouldBeginEdit(), textView).get(true)
    if not shouldBegin:
      return false
  textView.xEditing = true
  emit textView.textEditingDidBegin()
  if not textView.xDelegate.isNil:
    discard textView.xDelegate.trySendLocal(tvDidBeginEdit(), textView)
  true

proc endEditing*(textView: TextView) =
  if not textView.xEditing:
    return
  textView.xEditing = false
  emit textView.textEditingDidEnd()
  if not textView.xDelegate.isNil:
    discard textView.xDelegate.trySendLocal(tvDidEndEdit(), textView)

proc shouldChangeText(
    textView: TextView, range: TextRange, replacement: TextStorage
): bool =
  if not textView.beginEditing():
    return false
  if textView.xDelegate.isNil:
    return true

  textView.xDelegate
    .trySendLocal(
      tvShouldChange(), (textView: textView, range: range, replacement: replacement)
    )
    .get(true)

proc finishTextMutation(
    textView: TextView, changedRange: TextRange, valueChanged: bool
) =
  textView.syncLayout()
  textView.invalidateTextViewIntrinsicContentSize()
  textView.needsDisplay = true
  if not textView.xDelegate.isNil:
    discard textView.xDelegate.trySendLocal(
      tvDidChange(), (textView: textView, range: changedRange)
    )
  emit textView.textDidChange(DynamicAgent(textView))
  if valueChanged:
    textView.postAccessibilityNotification(anValueChanged)

proc replaceRange(
    textView: TextView,
    range: TextRange,
    inserted: TextStorage,
    record = true,
    clearMark = true,
    captureMarkedUndo = false,
    localInsertion = false,
    preserveSelection = false,
): TextReplaceResult {.discardable.} =
  if not textView.editable:
    return
  let
    beforeSelection = textView.textViewSelectedRange()
    clamped = textView.clampedRange(range)
    insertedLength = inserted.len
    nextSelection = initTextRange(int(clamped.location) + insertedLength, 0)

  if not textView.shouldChangeText(clamped, inserted):
    return
  result.accepted = true
  let
    valueChanged = textView.xTextStorage.substring(clamped) != inserted.stringValue()
    needsUndo =
      record and textView.allowsUndo and not textView.xApplyingUndo and
      (textView.xUndoGroupingDepth == 0 or not textView.xHasGroupedUndo)
  var deltaCandidate =
    needsUndo and localInsertion and textView.xOwnsUndoStorage and
    textView.xUndoGroupingDepth == 0 and not textView.xHasMarkedText and
    not captureMarkedUndo and textView.xTextStorage.undoManager().isNil and
    textView.xTextStorage.delegate().isNil and textView.xTextStorage.denseUndoRuns() and
    inserted.denseUndoRuns()
  if deltaCandidate and not textView.xUndoHead.isNil and
      not textView.xUndoHead.sameUndoContent(textView.xTextStorage):
    deltaCandidate = false
  let
    storageBeforeEdit = textView.xTextStorage
    undoHeadBefore = textView.xUndoHead
    before =
      if needsUndo:
        textView.xTextStorage.copyTextStorage()
      else:
        nil
    removed =
      if deltaCandidate:
        textView.xTextStorage.sliceTextStorage(clamped)
      else:
        nil
    insertedCopy =
      if deltaCandidate:
        inserted.copyTextStorage()
      else:
        nil
  if captureMarkedUndo and textView.allowsUndo and not textView.xApplyingUndo:
    textView.xMarkedUndoStorage = textView.xTextStorage.copyTextStorage()
    textView.xMarkedUndoSelection = beforeSelection
  emit textView.textWillChange(clamped)
  textView.xTextStorage.replace(clamped, inserted)
  if clearMark:
    textView.clearMarkedText()
  if preserveSelection:
    textView.updateTypingAttributesForSelection()
  else:
    textView.setSelection(nextSelection)
  textView.finishTextMutation(
    initTextRange(int(clamped.location), insertedLength), valueChanged
  )
  if record and (textView.xUndoGroupingDepth == 0 or not textView.xHasGroupedUndo):
    let afterSelection = textView.textViewSelectedRange()
    if deltaCandidate and textView.allowsUndo and textView.xOwnsUndoStorage and
        textView.xTextStorage == storageBeforeEdit and
        textView.xUndoHead == undoHeadBefore and
        textView.xTextStorage.undoManager().isNil and
        textView.xTextStorage.delegate().isNil and
        (valueChanged or beforeSelection != afterSelection):
      let patch = TextUndoRecord(
        isDelta: true,
        position: int(clamped.location),
        removed: removed,
        inserted: insertedCopy,
        selectionBefore: beforeSelection,
        selectionAfter: afterSelection,
      )
      if before.matchesUndoEdit(textView.xTextStorage, clamped, insertedCopy):
        textView.xUndoHead = textView.xTextStorage.copyTextStorage()
        textView.xUndoStack.add patch
        textView.xRedoStack.setLen(0)
      else:
        textView.recordUndo(before, beforeSelection, afterSelection)
    else:
      textView.recordUndo(before, beforeSelection, afterSelection)
  result.valueChanged = valueChanged

proc replaceRange(
    textView: TextView,
    range: TextRange,
    insertion: string,
    attributes: TextAttributes,
    record = true,
    clearMark = true,
    captureMarkedUndo = false,
): TextReplaceResult {.discardable.} =
  result = textView.replaceRange(
    range,
    newTextStorage(insertion, attributes),
    record = record,
    clearMark = clearMark,
    captureMarkedUndo = captureMarkedUndo,
    localInsertion = true,
  )

proc toggleTextFormat*(textView: TextView, format: TextFormat): bool =
  ## Apply one undoable style change across the selection, preserving other
  ## attributes. With a caret only, change the style of subsequent input.
  if not textView.editable or not textView.richText or textView.xHasMarkedText:
    return
  let selected = textView.textViewSelectedRange()
  if selected.length == 0:
    let enabled = format notin textView.xTypingAttributes.textFormats()
    textView.xTypingAttributes.setTextFormat(format, enabled)
    return true

  let replacement = textView.xTextStorage.sliceTextStorage(selected)
  var runs = replacement.attributeRuns()
  var enable = false
  for run in runs:
    if format notin run.attributes.textFormats():
      enable = true
      break
  for run in runs.mitems:
    run.attributes.setTextFormat(format, enable)
  replacement.overlayAttributeRanges(runs)
  textView.replaceRange(selected, replacement, preserveSelection = true).accepted

proc foldedSearchText(text: string): string =
  result = newStringOfCap(text.len)
  for rune in text.runes:
    result.add rune.toUTF8().toLowerAscii()

proc normalizedSearchText(text: string): string =
  if text.validateUtf8() < 0:
    return text
  result = newStringOfCap(text.len)
  for rune in text.runes:
    result.add rune.toUTF8()

proc applyTextSubstitutions(textView: TextView, insertion: string): string =
  result = insertion
  if tsoSmartDashes in textView.xSubstitutionOptions:
    result = result.replace("--", "\226\128\148")
  if tsoSmartQuotes in textView.xSubstitutionOptions:
    var
      converted = ""
      openDoubleQuote = true
    for rune in result.runes:
      case rune
      of Rune('"'):
        if openDoubleQuote:
          converted.add "\226\128\156"
        else:
          converted.add "\226\128\157"
        openDoubleQuote = not openDoubleQuote
      of Rune('\''):
        converted.add "\226\128\153"
      else:
        converted.add rune.toUTF8()
    result = converted

proc applySmartInsert(
    textView: TextView, selected: TextRange, insertion: string
): string =
  result = insertion
  if not textView.xSmartInsertDelete or insertion.len == 0:
    return
  var
    firstWord = false
    lastWord = false
    hasRune = false
  for rune in insertion.runes:
    if not hasRune:
      firstWord = rune.isWordRune
      hasRune = true
    lastWord = rune.isWordRune
  if not hasRune:
    return
  let
    source = textView.textViewStringValue()
    start = int(selected.location)
    stop = selected.maxIndex
  var
    previousWord = false
    nextWord = false
    index = 0
  for rune in source.runes:
    if index == start - 1:
      previousWord = rune.isWordRune
    if index == stop:
      nextWord = rune.isWordRune
      break
    inc index
  let
    prefix = if start > 0 and previousWord and firstWord: " " else: ""
    suffix = if nextWord and lastWord: " " else: ""
  result = prefix & insertion & suffix

proc preparedInsertion(
    textView: TextView, selected: TextRange, insertion: string
): string =
  textView.applySmartInsert(selected, textView.applyTextSubstitutions(insertion))

proc setFindIndicators*(
    textView: TextView,
    ranges: openArray[TextRange],
    color = color(1.0, 0.82, 0.24, 0.45),
) =
  textView.xFindIndicators.setLen(0)
  for range in ranges:
    let clamped = textView.clampedRange(range)
    if clamped.length > 0:
      textView.xFindIndicators.add TextFindIndicator(
        range: clamped,
        rects: textView.selectionRects(clamped),
        color: color,
        visible: true,
      )
  textView.setNeedsDisplayInRenderSlot(TextUnderlayRenderSlot)

proc clearFindIndicators*(textView: TextView) =
  if textView.xFindIndicators.len == 0:
    return
  textView.xFindIndicators.setLen(0)
  textView.setNeedsDisplayInRenderSlot(TextUnderlayRenderSlot)

proc findTextRanges*(
    textView: TextView, needle: string, caseSensitive = true
): seq[TextRange] =
  if needle.len == 0:
    return
  var
    haystack = normalizedSearchText(textView.textViewStringValue())
    target = normalizedSearchText(needle)
    targetLength = target.runeLen
  if targetLength == 0:
    return
  if not caseSensitive:
    haystack = haystack.foldedSearchText()
    target = target.foldedSearchText()

  var
    byteIndex = 0
    runeIndex = 0
  while byteIndex < haystack.len:
    let matchByte = haystack.find(target, byteIndex)
    if matchByte < 0:
      break
    while byteIndex < matchByte:
      byteIndex += max(haystack.runeLenAt(byteIndex), 1)
      inc runeIndex
    result.add initTextRange(runeIndex, targetLength)
    byteIndex = matchByte + target.len
    runeIndex += targetLength

proc showFindIndicators*(
    textView: TextView, needle: string, caseSensitive = true
): seq[TextRange] =
  result = textView.findTextRanges(needle, caseSensitive)
  textView.setFindIndicators(result)

proc replaceFirstText*(
    textView: TextView, needle, replacement: string, caseSensitive = true
): bool =
  if not textView.editable:
    return false
  let ranges = textView.findTextRanges(needle, caseSensitive)
  if ranges.len == 0:
    return false
  textView.replaceRange(ranges[0], replacement, textView.xTypingAttributes)
  true

proc replaceAllText*(
    textView: TextView, needle, replacement: string, caseSensitive = true
): int =
  if not textView.editable:
    return 0
  let ranges = textView.findTextRanges(needle, caseSensitive)
  if ranges.len == 0:
    return 0
  textView.beginUndoGrouping()
  for index in countdown(ranges.len - 1, 0):
    if textView.replaceRange(ranges[index], replacement, textView.xTypingAttributes).valueChanged:
      inc result
  textView.endUndoGrouping()

proc detectUrlRanges(textView: TextView, range: TextRange): seq[TextCheckingResult] =
  let
    clamped = textView.clampedRange(range)
    source = textView.xTextStorage.substring(clamped)
    text = normalizedSearchText(source)
  var
    byteIndex = 0
    runeIndex = 0
  while byteIndex < text.len:
    let
      httpByte = text.find("http://", byteIndex)
      httpsByte = text.find("https://", byteIndex)
      matchByte =
        if httpByte < 0:
          httpsByte
        elif httpsByte < 0:
          httpByte
        else:
          min(httpByte, httpsByte)
    if matchByte < 0:
      break
    while byteIndex < matchByte:
      byteIndex += max(text.runeLenAt(byteIndex), 1)
      inc runeIndex
    let
      startByte = matchByte
      startRune = runeIndex
    var
      stopByte = startByte
      stopRune = startRune
    while stopByte < text.len:
      let rune = text.runeAt(stopByte)
      if rune.isWhiteSpace:
        break
      stopByte += max(text.runeLenAt(stopByte), 1)
      inc stopRune
    result.add initTextCheckingResult(
      tckLink,
      initTextRange(int(clamped.location) + startRune, stopRune - startRune),
      link = text[startByte ..< stopByte],
    )
    byteIndex = stopByte
    runeIndex = stopRune

proc checkText*(textView: TextView, range: TextRange): seq[TextCheckingResult] =
  let clamped = textView.clampedRange(range)
  if not textView.xTextChecker.isNil:
    result.add textView.xTextChecker
      .trySendLocal(tvCheckingResults(), (textView: textView, range: clamped))
      .get(@[])
  if tsoDataDetection in textView.xSubstitutionOptions:
    result.add textView.detectUrlRanges(clamped)
  if not textView.xTextChecker.isNil:
    result.add textView.xTextChecker
      .trySendLocal(tvDataDetections(), (textView: textView, range: clamped))
      .get(@[])
  textView.xCheckingResults = result

proc checkText*(textView: TextView): seq[TextCheckingResult] =
  textView.checkText(initTextRange(0, textView.xTextStorage.len))

proc clearTextCheckingResults*(textView: TextView) =
  if textView.xCheckingResults.len == 0:
    return
  textView.xCheckingResults.setLen(0)
  textView.needsDisplay = true

proc applyTextCheckingResults*(
    textView: TextView, results: openArray[TextCheckingResult]
) =
  if textView.xTextStorage.isNil:
    return
  textView.xTextStorage.beginEditing()
  for checking in results:
    let clamped = textView.clampedRange(checking.range)
    if clamped.length > 0:
      var attributes = textView.xTextStorage.attributesAt(int(clamped.location))
      if checking.attributes != defaultTextAttributes():
        attributes = checking.attributes
      else:
        case checking.kind
        of tckSpelling:
          attributes.underline = true
          attributes.underlineStyle = tldsSingle
        of tckGrammar:
          attributes.underline = true
          attributes.underlineStyle = tldsDouble
        of tckLink, tckData:
          attributes.link =
            if checking.link.len > 0:
              checking.link
            else:
              textView.xTextStorage.substring(clamped)
      textView.xTextStorage.setAttributes(clamped, attributes)
  textView.xTextStorage.endEditing()
  textView.xCheckingResults = @results
  textView.syncLayout()
  textView.invalidateTextViewIntrinsicContentSize()
  textView.needsDisplay = true

proc checkSpellingAndGrammar*(textView: TextView): seq[TextCheckingResult] =
  result = textView.checkText()
  textView.applyTextCheckingResults(result)

proc completionPrefixRange*(textView: TextView): TextRange =
  let selected = textView.textViewSelectedRange()
  if selected.length > 0:
    return selected
  textView.textViewStringValue().wordRangeAt(textView.xInsertionPoint)

proc completeText*(textView: TextView): TextCompletionPanel =
  let
    range = textView.completionPrefixRange()
    prefix = textView.xTextStorage.substring(range)
    completions =
      if textView.xDelegate.isNil:
        @[]
      else:
        textView.xDelegate
          .trySendLocal(
            tvCompletions(), (textView: textView, prefix: prefix, range: range)
          )
          .get(@[])
  textView.xCompletionPanel = TextCompletionPanel(
    prefix: prefix,
    range: range,
    completions: completions,
    selectedIndex: if completions.len > 0: 0 else: -1,
    visible: completions.len > 0,
  )
  textView.needsDisplay = true
  textView.xCompletionPanel

proc dismissCompletionPanel*(textView: TextView) =
  textView.xCompletionPanel.visible = false
  textView.needsDisplay = true

proc acceptCompletion*(textView: TextView, index = -1): bool =
  if not textView.editable or not textView.xCompletionPanel.visible:
    return false
  let selectedIndex = if index >= 0: index else: textView.xCompletionPanel.selectedIndex
  if selectedIndex < 0 or selectedIndex >= textView.xCompletionPanel.completions.len:
    return false
  let replacement = textView.xCompletionPanel.completions[selectedIndex]
  textView.replaceRange(
    textView.xCompletionPanel.range, replacement, textView.xTypingAttributes
  )
  textView.dismissCompletionPanel()
  true

func overlapRange(a, b: TextRange): TextRange =
  let
    start = max(int(a.location), int(b.location))
    stop = min(a.maxIndex, b.maxIndex)
  initTextRange(start, max(stop - start, 0))

func unionRange(a, b: TextRange): TextRange =
  if a.length == 0:
    return b
  if b.length == 0:
    return a
  let
    start = min(int(a.location), int(b.location))
    stop = max(a.maxIndex, b.maxIndex)
  initTextRange(start, stop - start)

func nonEmptyRanges(ranges: openArray[TextRange]): seq[TextRange] =
  for range in ranges:
    if range.length > 0:
      result.add range

func escapedHtml(text: string): string =
  for ch in text:
    case ch
    of '&':
      result.add "&amp;"
    of '<':
      result.add "&lt;"
    of '>':
      result.add "&gt;"
    of '"':
      result.add "&quot;"
    else:
      result.add ch

func escapedRtf(text: string): string =
  for ch in text:
    case ch
    of '\\':
      result.add "\\\\"
    of '{':
      result.add "\\{"
    of '}':
      result.add "\\}"
    of '\n':
      result.add "\\par "
    else:
      result.add ch

func roundToScale(value, scale: float32): float32 =
  if scale <= 0.0'f32:
    value
  else:
    round(value * scale) / scale

func roundRectToScale(rect: Rect, scale: float32): Rect =
  if rect.isEmpty or scale <= 0.0'f32:
    return rect
  rect(
    rect.origin.x.roundToScale(scale),
    rect.origin.y.roundToScale(scale),
    rect.size.width.roundToScale(scale),
    rect.size.height.roundToScale(scale),
  )

func roundLineFragmentToScale(
    fragment: TextLineFragment, scale: float32
): TextLineFragment =
  result = fragment
  result.fragmentRect = result.fragmentRect.roundRectToScale(scale)
  result.usedRect = result.usedRect.roundRectToScale(scale)
  result.baseline = result.baseline.roundToScale(scale)
  result.ascent = result.ascent.roundToScale(scale)
  result.descent = result.descent.roundToScale(scale)
  result.leading = result.leading.roundToScale(scale)

proc unionRects(rects: openArray[Rect]): Rect =
  for rect in rects:
    if rect.isEmpty:
      continue
    if result.isEmpty:
      result = rect
    else:
      result = result.union(rect)

proc selectedTextRangesForTransfer(textView: TextView): seq[TextRange] =
  result = textView.selectedRanges().nonEmptyRanges()
  if result.len == 0:
    let selected = textView.textViewSelectedRange()
    if selected.length > 0:
      result.add selected

proc selectedTextStorage*(textView: TextView): TextStorage =
  result = newTextStorage()
  if textView.xTextStorage.isNil:
    return
  for range in textView.selectedTextRangesForTransfer():
    result.replace(
      initTextRange(result.len, 0), textView.xTextStorage.sliceTextStorage(range)
    )

proc selectedText*(textView: TextView): string =
  if textView.xTextStorage.isNil:
    return ""
  for range in textView.selectedTextRangesForTransfer():
    result.add textView.xTextStorage.substring(range)

proc selectedTextServiceRequest*(textView: TextView): TextServiceRequest =
  let selected = textView.textViewSelectedRange()
  TextServiceRequest(
    range: selected,
    selectedRanges: textView.selectedRanges(),
    stringValue: textView.selectedText(),
    attributedString: textView.selectedTextStorage(),
  )

proc performSelectedTextService*(
    textView: TextView, workspace: Workspace = nil, serviceIdentifier = ""
): TextServiceResponse =
  var request = textView.selectedTextServiceRequest()
  request.workspace = workspace
  request.serviceIdentifier = serviceIdentifier
  if not textView.xDelegate.isNil:
    result = textView.xDelegate
      .trySendLocal(tvPerformService(), (textView: textView, request: request))
      .get(TextServiceResponse())
  if not result.handled and not workspace.isNil:
    result = workspace.performSelectedTextService(request)
  if result.handled and not result.replacement.isNil and textView.editable:
    let replacementRange =
      if result.replacementRange.length > 0:
        textView.clampedRange(result.replacementRange)
      else:
        textView.clampedRange(request.range)
    if textView.shouldChangeText(replacementRange, result.replacement):
      textView.replaceRange(replacementRange, result.replacement)

proc firstSelectedLink(textView: TextView): tuple[link: string, range: TextRange] =
  if textView.xTextStorage.isNil:
    return
  for selected in textView.selectedTextRangesForTransfer():
    for run in textView.xTextStorage.runs:
      let overlap = run.range.overlapRange(selected)
      if overlap.length > 0 and run.attributes.hasLink:
        return (run.attributes.link, overlap)

proc selectedAttachmentPresentations*(
    textView: TextView
): seq[TextAttachmentPresentation] =
  if textView.xTextStorage.isNil:
    return
  for selected in textView.selectedTextRangesForTransfer():
    for run in textView.xTextStorage.runs:
      let overlap = run.range.overlapRange(selected)
      if overlap.length == 0 or not run.attributes.hasAttachment:
        continue
      let rect = textView.selectionRects(overlap).unionRects()
      let frame =
        if rect.isEmpty:
          textView.characterRect(int(overlap.location))
        else:
          rect
      let delegateView =
        if textView.xDelegate.isNil:
          nil
        else:
          textView.xDelegate
            .trySendLocal(
              tvAttachmentView(),
              (
                textView: textView,
                attachment: run.attributes.attachment,
                range: overlap,
                frame: frame,
              ),
            )
            .get(nil)
      let delegateCell =
        if textView.xDelegate.isNil:
          TextAttachmentCell()
        else:
          textView.xDelegate
            .trySendLocal(
              tvAttachmentCell(),
              (
                textView: textView,
                attachment: run.attributes.attachment,
                range: overlap,
                frame: frame,
              ),
            )
            .get(TextAttachmentCell())
      let cell =
        if delegateCell.attachment.identifier.len > 0 or
            delegateCell.attachment.contentType.len > 0 or
            delegateCell.attachment.fileName.len > 0 or
            delegateCell.attachment.fileUrl.len > 0:
          delegateCell
        else:
          TextAttachmentCell(
            attachment: run.attributes.attachment, range: overlap, frame: frame
          )
      result.add TextAttachmentPresentation(
        attachment: run.attributes.attachment,
        range: overlap,
        frame: frame,
        cell: cell,
        view: delegateView,
      )

proc attachmentPresentations*(textView: TextView): seq[TextAttachmentPresentation] =
  if textView.xTextStorage.isNil:
    return
  for run in textView.xTextStorage.runs:
    if not run.attributes.hasAttachment:
      continue
    let rect = textView.selectionRects(run.range).unionRects()
    let frame =
      if rect.isEmpty:
        textView.characterRect(int(run.range.location))
      else:
        rect
    result.add TextAttachmentPresentation(
      attachment: run.attributes.attachment,
      range: run.range,
      frame: frame,
      cell: TextAttachmentCell(
        attachment: run.attributes.attachment, range: run.range, frame: frame
      ),
    )

func isImageAttachment*(attachment: TextAttachment): bool =
  attachment.contentType.isImageMediaType() or
    initUrl(attachment.fileName).mediaType().isImageMediaType() or
    attachment.fileUrlValue().mediaType().isImageMediaType()

func promisedFileName*(attachment: TextAttachment): string =
  if attachment.fileName.len > 0:
    attachment.fileName
  elif attachment.fileUrl.len > 0:
    attachment.fileUrl
  else:
    ""

proc selectedImageAttachments*(textView: TextView): seq[TextAttachmentPresentation] =
  for presentation in textView.selectedAttachmentPresentations():
    if presentation.attachment.isImageAttachment():
      result.add presentation

proc selectedFilePromiseAttachments*(
    textView: TextView
): seq[TextAttachmentPresentation] =
  for presentation in textView.selectedAttachmentPresentations():
    if presentation.attachment.promisedFileName().len > 0:
      result.add presentation

proc writeSelectionToPasteboard*(
    textView: TextView,
    pasteboard: Pasteboard,
    formats: openArray[TextTransferFormat] =
      [ttfAttributedText, ttfPlainText, ttfURL, ttfFilePromise],
): bool =
  if textView.isNil or pasteboard.isNil or not textView.selectable:
    return false
  let ranges = textView.selectedTextRangesForTransfer()
  if ranges.len == 0:
    return false

  var types: seq[string]
  for format in formats:
    let pasteboardType = pasteboardTypeForTextFormat(format)
    if pasteboardType.len > 0 and pasteboardType notin types:
      types.add pasteboardType
  if PasteboardTypeString notin types:
    types.add PasteboardTypeString
  if PasteboardTypeTextStorage notin types:
    types.add PasteboardTypeTextStorage
  pasteboard.declareTypes(types)

  let
    text = textView.selectedText()
    storage = textView.selectedTextStorage()
  for format in formats:
    case format
    of ttfPlainText:
      discard pasteboard.setPlainText(text)
      discard pasteboard.setString(PasteboardTypeString, text)
    of ttfAttributedText:
      discard pasteboard.setAttributedString(storage)
      discard pasteboard.setTextStorage(PasteboardTypeTextStorage, storage)
    of ttfRTF:
      discard pasteboard.setRtfData("{\\rtf1 " & text.escapedRtf() & "}")
    of ttfRTFD:
      discard pasteboard.setRtfdData("NimKit-RTFD\n" & text)
    of ttfHTML:
      discard pasteboard.setHtml("<pre>" & text.escapedHtml() & "</pre>")
    of ttfURL:
      let link = textView.firstSelectedLink()
      if link.link.len > 0:
        discard pasteboard.setUrl(PasteboardTypeUrl, link.link)
    of ttfFilePromise:
      for presentation in textView.selectedFilePromiseAttachments():
        let fileName = presentation.attachment.promisedFileName()
        if fileName.len > 0:
          discard pasteboard.setFile(PasteboardTypeFilePromise, fileName)
          break
  true

proc insertTextFromPasteboard*(textView: TextView, pasteboard: Pasteboard): bool =
  if pasteboard.isNil or not textView.editable:
    return false
  let selected =
    if textView.xHasMarkedText:
      textView.xMarkedRange
    else:
      textView.textViewSelectedRange()
  let kind =
    pasteboard.availableTypeFromArray([PasteboardTypeTextStorage, PasteboardTypeString])
  case kind
  of PasteboardTypeTextStorage:
    let storage = pasteboard.textStorageForType(PasteboardTypeTextStorage)
    if storage.isNil:
      return false
    if textView.isFieldEditor or not textView.richText:
      textView.insertTextValue(storage.stringValue())
    else:
      textView.replaceRange(selected, storage)
    true
  of PasteboardTypeString:
    textView.insertTextValue(pasteboard.stringForType(PasteboardTypeString))
    true
  else:
    false

proc selectedTextDraggingItems*(textView: TextView): seq[DraggingItem] =
  if textView.selectedTextRangesForTransfer().len == 0:
    return
  let
    storage = textView.selectedTextStorage()
    text = textView.selectedText()
    frame = textView.selectionRects(textView.textViewSelectedRange()).unionRects()
  if storage.len > 0:
    result.add initDraggingItem(
      PasteboardTypeTextStorage, initPasteboardTextStorageItem(storage), frame
    )
    result.add initDraggingItem(
      PasteboardTypeString, initPasteboardStringItem(text), frame
    )
  let link = textView.firstSelectedLink()
  if link.link.len > 0:
    result.add initDraggingItem(
      PasteboardTypeUrl,
      initPasteboardUrlItem(link.link),
      textView.selectionRects(link.range).unionRects(),
    )
  for presentation in textView.selectedFilePromiseAttachments():
    let
      fileName = presentation.attachment.promisedFileName()
      item =
        if presentation.attachment.fileUrl.len > 0:
          initPasteboardFileItem(presentation.attachment.fileUrl)
        else:
          initPasteboardFileItem(fileName)
    if fileName.len > 0:
      result.add initPromisedFileDraggingItem(fileName, item, presentation.frame)

proc beginDraggingSelectedText*(
    textView: TextView,
    allowedOperations: DragOperations = {dgoCopy, dgoMove},
    pasteboardName = DragPasteboardName,
): DraggingSession =
  if not textView.selectable:
    return nil
  let items = textView.selectedTextDraggingItems()
  if items.len == 0:
    return nil
  result = beginDraggingSession(
    DynamicAgent(textView), items, allowedOperations, pasteboardName
  )
  textView.xDraggingSession = result

proc acceptsTextDrop*(textView: TextView, info: DraggingInfo): DragOperations =
  if not textView.editable or info.pasteboard.isNil:
    return NoDragOperations
  let accepted = info.pasteboard.availableTypeFromArray(
    [PasteboardTypeTextStorage, PasteboardTypeString]
  )
  if accepted.len == 0:
    NoDragOperations
  else:
    info.allowedOperations * {dgoCopy, dgoMove}

proc performTextDrop*(textView: TextView, info: DraggingInfo): bool =
  if textView.acceptsTextDrop(info) == NoDragOperations:
    return false
  if not info.location.hasAutoMetric:
    textView.setCursor(textView.textIndexAtPoint(info.location))
  textView.insertTextFromPasteboard(info.pasteboard)

proc linkRangeAtIndex(textView: TextView, index: int, link: string): TextRange =
  if link.len == 0:
    return initTextRange(index, 0)
  let total = textView.xTextStorage.len
  var
    start = clampIndex(total, index)
    stop = start
  while start > 0 and textView.xTextStorage.attributesAt(start - 1).link == link:
    dec start
  while stop < total and textView.xTextStorage.attributesAt(stop).link == link:
    inc stop
  initTextRange(start, stop - start)

proc attachmentRangeAtIndex(
    textView: TextView, index: int, attachment: TextAttachment
): TextRange =
  let total = textView.xTextStorage.len
  var
    start = clampIndex(total, index)
    stop = start
  while start > 0 and
      textView.xTextStorage.attributesAt(start - 1).attachment == attachment:
    dec start
  while stop < total and
      textView.xTextStorage.attributesAt(stop).attachment == attachment:
    inc stop
  initTextRange(start, stop - start)

proc linkAtIndex*(
    textView: TextView, index: int
): tuple[link: string, range: TextRange] =
  if index < 0 or index >= textView.xTextStorage.len:
    return
  let attributes = textView.xTextStorage.attributesAt(index)
  if attributes.hasLink:
    result = (attributes.link, textView.linkRangeAtIndex(index, attributes.link))

proc attributeIndexAtPoint*(textView: TextView, point: Point): int =
  ## Hit-test link and attachment attributes independently of caret placement.
  result = textView.textIndexAtPoint(point)
  let manager = textView.xLayoutManager
  if manager.usesBackgroundLayout() and not manager.hasLayoutForCurrentStorage():
    result = -1
  else:
    result = textView
      .trySendLocal(tvAttributeIndexAtPoint(), (point: point, nearestIndex: result))
      .get(result)

proc linkAtPoint*(
    textView: TextView, point: Point
): tuple[link: string, range: TextRange] =
  textView.linkAtIndex(textView.attributeIndexAtPoint(point))

proc attachmentAtIndex*(
    textView: TextView, index: int
): tuple[attachment: TextAttachment, range: TextRange] =
  if index < 0 or index >= textView.xTextStorage.len:
    return
  let attributes = textView.xTextStorage.attributesAt(index)
  if attributes.hasAttachment:
    result = (
      attributes.attachment,
      textView.attachmentRangeAtIndex(index, attributes.attachment),
    )

proc attachmentAtPoint*(
    textView: TextView, point: Point
): tuple[attachment: TextAttachment, range: TextRange] =
  textView.attachmentAtIndex(textView.attributeIndexAtPoint(point))

proc openLinkAtIndex*(textView: TextView, index: int): bool =
  let link = textView.linkAtIndex(index)
  if link.link.len == 0:
    return false
  if textView.xDelegate.isNil:
    return true

  textView.xDelegate
    .trySendLocal(
      tvClickedLink(), (textView: textView, link: link.link, range: link.range)
    )
    .get(true)

proc openLinkAtPoint*(textView: TextView, point: Point): bool =
  textView.openLinkAtIndex(textView.attributeIndexAtPoint(point))

proc activeLinkForCommand(textView: TextView): tuple[link: string, range: TextRange] =
  let selected = textView.textViewSelectedRange()
  if selected.length > 0:
    result = textView.linkAtIndex(int(selected.location))
    if result.link.len > 0:
      return
  let insertionPoint = textView.textViewInsertionPoint()
  result = textView.linkAtIndex(insertionPoint)
  if result.link.len == 0 and insertionPoint > 0:
    result = textView.linkAtIndex(insertionPoint - 1)

proc clickTextAtPoint*(textView: TextView, point: Point): bool =
  let index = textView.attributeIndexAtPoint(point)
  if index < 0 or index >= textView.xTextStorage.len:
    return false
  let attributes = textView.xTextStorage.attributesAt(index)
  if attributes.hasLink:
    return textView.openLinkAtIndex(index)
  if attributes.hasAttachment:
    let range = textView.attachmentRangeAtIndex(index, attributes.attachment)
    if textView.xDelegate.isNil:
      return true
    return textView.xDelegate
      .trySendLocal(
        tvClickedAttachment(),
        (textView: textView, attachment: attributes.attachment, range: range),
      )
      .get(true)

proc paragraphStyleAt*(textView: TextView, index: int): TextParagraphStyle =
  if textView.xTextStorage.len == 0:
    return textView.defaultParagraphStyle()
  textView.xTextStorage.attributesAt(index).paragraphStyle

proc setParagraphStyle*(
    textView: TextView, range: TextRange, style: TextParagraphStyle
) =
  if textView.xTextStorage.isNil:
    return
  let paragraphRange = textView.xTextStorage.paragraphRangeForRange(range)
  if paragraphRange.length == 0:
    textView.xDefaultParagraphStyle = style
    textView.xTypingAttributes.paragraphStyle = style
    return
  textView.xTextStorage.beginEditing()
  textView.xTextStorage.setParagraphStyle(paragraphRange, style)
  textView.xTextStorage.endEditing()
  textView.xDefaultParagraphStyle = style
  textView.xTypingAttributes.paragraphStyle = style
  textView.syncLayout()
  textView.invalidateTextViewIntrinsicContentSize()
  textView.needsDisplay = true

proc setTabStops*(
    textView: TextView, range: TextRange, tabStops: openArray[TextTabStop]
) =
  var style = textView.paragraphStyleAt(int(range.location))
  style.tabStops = @tabStops
  textView.setParagraphStyle(range, style)

proc displayTextStorage(textView: TextView): TextStorage =
  let shouldApplyPlainTextColor = (not textView.richText) or textView.isFieldEditor
  let hasMarkedOverlay = textView.xHasMarkedText and textView.xMarkedRange.length > 0
  var hasSelectedOverlay = false
  if textView.xHasSelectedTextAttributes:
    for range in textView.selectedRanges():
      if range.length > 0:
        hasSelectedOverlay = true
        break
  if shouldApplyPlainTextColor or hasMarkedOverlay or hasSelectedOverlay:
    result = textView.xTextStorage.copyTextStorage()
  else:
    result = textView.xTextStorage
  if shouldApplyPlainTextColor and result.len > 0:
    let style = textView.textStyle()
    result.setAttributes(
      initTextRange(0, result.len),
      defaultTextAttributes(style.color, style.fontSize, style.fontName, style.language),
    )
  if hasMarkedOverlay:
    if textView.xHasMarkedTextAttributes:
      result.setAttributes(textView.xMarkedRange, textView.xMarkedTextAttributes)
    else:
      var index = int(textView.xMarkedRange.location)
      let finish = min(result.len, textView.xMarkedRange.maxIndex)
      while index < finish:
        let run = result.attributeRunAt(index)
        let stop = min(finish, run.range.maxIndex)
        var attributes = run.attributes
        attributes.underline = true
        attributes.underlineStyle = tldsSingle
        result.setAttributes(initTextRange(index, stop - index), attributes)
        index = stop
  if hasSelectedOverlay:
    for range in textView.selectedRanges():
      if range.length > 0:
        result.setAttributes(range, textView.xSelectedTextAttributes)

when defined(merendaTests):
  proc displayedTextAttributesForTesting*(
      textView: TextView, index: int
  ): TextAttributes =
    textView.displayTextStorage().attributesAt(index)

proc syncLayout(textView: TextView) =
  if textView.xLayoutManager.isNil:
    return
  textView.xLayoutManager.textStorage = textView.xTextStorage
  textView.xLayoutManager.textContainer = textView.xTextContainer
  textView.xLayoutManager.textStyle = textView.textStyle()
  textView.xLayoutManager.alignment = textView.xAlignment

proc setCursor*(textView: TextView, index: int, extending = false) =
  let previousRanges = textView.selectedRanges()
  let cursor = clampIndex(textView.xTextStorage.len, index)
  textView.xInsertionPoint = cursor
  if not extending:
    textView.xSelectionAnchor = cursor
  let
    start = min(textView.xSelectionAnchor, textView.xInsertionPoint)
    stop = max(textView.xSelectionAnchor, textView.xInsertionPoint)
  textView.xSelectedRanges = @[initTextRange(start, stop - start)]
  textView.updateTypingAttributesForSelection()
  textView.showInsertionPoint()
  textView.invalidateTextSelectionDrawing()
  textView.dispatchSelectionChanged(previousRanges)

proc selectAllText*(textView: TextView) =
  let previousRanges = textView.selectedRanges()
  textView.xSelectionAnchor = 0
  textView.xInsertionPoint = textView.xTextStorage.len
  textView.xSelectedRanges = @[initTextRange(0, textView.xTextStorage.len)]
  textView.updateTypingAttributesForSelection()
  textView.showInsertionPoint()
  textView.invalidateTextSelectionDrawing()
  textView.dispatchSelectionChanged(previousRanges)

proc replaceSelectedText*(textView: TextView, insertion: string) =
  if not textView.editable:
    return
  let selected =
    if textView.xHasMarkedText:
      textView.xMarkedRange
    else:
      textView.textViewSelectedRange()
  textView.replaceRange(
    selected,
    textView.preparedInsertion(selected, insertion),
    textView.xTypingAttributes,
  )

proc insertTextValue*(textView: TextView, insertion: string) =
  if not textView.editable:
    return
  if textView.xHasMarkedText:
    let
      before = textView.xMarkedUndoStorage
      beforeSelection = textView.xMarkedUndoSelection
      selected = textView.xMarkedRange
      value = textView.preparedInsertion(selected, insertion)
    textView.replaceRange(selected, value, textView.xTypingAttributes, record = false)
    if not before.isNil:
      textView.recordUndo(before, beforeSelection, textView.textViewSelectedRange())
  else:
    textView.replaceSelectedText(insertion)

proc setMarkedTextValue*(
    textView: TextView, text: string, selectedRange, replacementRange: TextRange
) =
  if not textView.editable:
    return
  let target =
    if textView.xHasMarkedText:
      textView.xMarkedRange
    elif replacementRange.length > 0:
      replacementRange
    else:
      textView.textViewSelectedRange()
  let clamped = textView.clampedRange(target)
  let firstMark = not textView.xHasMarkedText
  let edit = textView.replaceRange(
    clamped,
    text,
    textView.xTypingAttributes,
    record = false,
    clearMark = false,
    captureMarkedUndo = firstMark,
  )
  if not edit.accepted:
    return
  let
    markedStart = int(clamped.location)
    markedLength = text.runeLen
    selectedStart = markedStart + max(0, min(int(selectedRange.location), markedLength))
    selectedLength = max(0, min(int(selectedRange.length), markedLength))
  textView.xHasMarkedText = true
  textView.xMarkedRange = initTextRange(markedStart, markedLength)
  textView.setSelection(initTextRange(selectedStart, selectedLength))
  textView.needsDisplay = true

proc unmarkMarkedText*(textView: TextView) =
  textView.clearMarkedText()
  textView.needsDisplay = true

proc copyText*(textView: TextView): bool =
  if not textView.selectable:
    return false
  textView.writeSelectionToPasteboard(
    generalPasteboard(),
    [ttfAttributedText, ttfPlainText, ttfRTF, ttfHTML, ttfURL, ttfFilePromise],
  )

proc cutText*(textView: TextView): bool =
  if not textView.editable or not textView.copyText():
    return false
  textView.replaceSelectedText("")
  true

proc pasteText*(textView: TextView): bool =
  if not textView.editable:
    return false
  textView.insertTextFromPasteboard(generalPasteboard())

proc applyUndoRecord(textView: TextView, storage: TextStorage, selection: TextRange) =
  textView.xApplyingUndo = true
  let changedRange = initTextRange(0, textView.xTextStorage.len)
  textView.xTextStorage = storage.copyTextStorage()
  textView.clearMarkedText()
  textView.setSelection(selection)
  textView.finishTextMutation(changedRange)
  textView.xApplyingUndo = false

proc undoText*(textView: TextView): bool =
  if textView.xUndoStack.len == 0:
    return false
  let record = textView.xUndoStack.pop()
  let before =
    if record.isDelta:
      textView.xUndoHead.undoDeltaStorage(record, true)
    else:
      record.storageBefore
  textView.applyUndoRecord(before, record.selectionBefore)
  textView.xUndoHead = before
  textView.xRedoStack.add record
  true

proc redoText*(textView: TextView): bool =
  if textView.xRedoStack.len == 0:
    return false
  let record = textView.xRedoStack.pop()
  let after =
    if record.isDelta:
      textView.xUndoHead.undoDeltaStorage(record, false)
    else:
      record.storageAfter
  textView.applyUndoRecord(after, record.selectionAfter)
  textView.xUndoHead = after
  textView.xUndoStack.add record
  true

proc deleteBackwardText*(textView: TextView) =
  if not textView.editable:
    return
  let selected = textView.currentSelection()
  if selected.stop > selected.start:
    textView.replaceSelectedText("")
  elif selected.start > 0:
    textView.replaceRange(
      initTextRange(selected.start - 1, 1), "", textView.xTypingAttributes
    )

proc deleteForwardText*(textView: TextView) =
  if not textView.editable:
    return
  let
    selected = textView.currentSelection()
    total = textView.xTextStorage.len
  if selected.stop > selected.start:
    textView.replaceSelectedText("")
  elif selected.start < total:
    textView.replaceRange(
      initTextRange(selected.start, 1), "", textView.xTypingAttributes
    )

proc deleteWordBackwardText*(textView: TextView) =
  if not textView.editable:
    return
  let selected = textView.currentSelection()
  if selected.stop > selected.start:
    textView.replaceSelectedText("")
  else:
    let cursor = textView.textViewStringValue().previousWordBoundary(selected.start)
    if cursor != selected.start:
      textView.replaceRange(
        initTextRange(cursor, selected.start - cursor), "", textView.xTypingAttributes
      )

proc deleteWordForwardText*(textView: TextView) =
  if not textView.editable:
    return
  let selected = textView.currentSelection()
  if selected.stop > selected.start:
    textView.replaceSelectedText("")
  else:
    let cursor = textView.textViewStringValue().nextWordBoundary(selected.start)
    if cursor != selected.start:
      textView.replaceRange(
        initTextRange(selected.start, cursor - selected.start),
        "",
        textView.xTypingAttributes,
      )

proc deleteToBeginningOfLineText*(textView: TextView) =
  if not textView.editable:
    return
  let selected = textView.currentSelection()
  if selected.stop > selected.start:
    textView.replaceSelectedText("")
    return
  let first = textView.currentVisualLineBounds().first
  if first < selected.start:
    textView.replaceRange(
      initTextRange(first, selected.start - first), "", textView.xTypingAttributes
    )

proc deleteToEndOfLineText*(textView: TextView) =
  if not textView.editable:
    return
  let selected = textView.currentSelection()
  if selected.stop > selected.start:
    textView.replaceSelectedText("")
    return
  let last = textView.currentVisualLineBounds().last
  if last > selected.start:
    textView.replaceRange(
      initTextRange(selected.start, last - selected.start),
      "",
      textView.xTypingAttributes,
    )

proc insertLineBreakText*(textView: TextView) =
  textView.insertTextValue("\n")

proc insertParagraphSeparatorText*(textView: TextView) =
  textView.insertTextValue("\n")

proc moveLeftText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  let selected = textView.currentSelection()
  if selected.stop > selected.start and not extending:
    textView.setCursor(selected.start)
  else:
    textView.setCursor(textView.xInsertionPoint - 1, extending)

proc moveRightText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  let selected = textView.currentSelection()
  if selected.stop > selected.start and not extending:
    textView.setCursor(selected.stop)
  else:
    textView.setCursor(textView.xInsertionPoint + 1, extending)

proc moveVerticalText(textView: TextView, direction: int, extending = false) =
  if (not textView.editable and not textView.selectable):
    return

  let selected = textView.currentSelection()
  if selected.stop > selected.start and not extending:
    textView.setCursor(if direction < 0: selected.start else: selected.stop)
    return

  textView.updateTextContainer()
  let
    caret = textView.xLayoutManager.caretRect(textView.xInsertionPoint)
    lineHeight = max(caret.size.height, defaultFontSize())
    target = initPoint(
      caret.origin.x,
      caret.origin.y + caret.size.height * 0.5'f32 + float32(direction) * lineHeight,
    )
    index = textView.xLayoutManager.textIndexAtPoint(target)
  textView.setCursor(index, extending)

proc moveUpText*(textView: TextView, extending = false) =
  textView.moveVerticalText(-1, extending)

proc moveDownText*(textView: TextView, extending = false) =
  textView.moveVerticalText(1, extending)

proc moveWordLeftText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  textView.setCursor(
    textView.textViewStringValue().previousWordBoundary(textView.xInsertionPoint),
    extending,
  )

proc moveWordRightText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  textView.setCursor(
    textView.textViewStringValue().nextWordBoundary(textView.xInsertionPoint), extending
  )

proc currentVisualLineBounds(textView: TextView): tuple[first, last: int] =
  result = (first: textView.xInsertionPoint, last: textView.xInsertionPoint)
  textView.updateTextContainer()
  let fragment =
    textView.xLayoutManager.lineFragmentForTextIndex(textView.xInsertionPoint)
  if fragment.isNone:
    return

  let
    line = fragment.get()
    runes = textView.xLayoutManager.sourceRunes()
  result.first = int(line.textRange.location)
  result.last = line.textRange.maxIndex
  if line.hardBreak and result.last > result.first and result.last - 1 < runes.len and
      runes[result.last - 1] == Rune('\n'):
    dec result.last
  result.last = max(result.first, result.last)

proc moveToBeginningOfLineText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  textView.setCursor(textView.currentVisualLineBounds().first, extending)

proc moveToEndOfLineText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  textView.setCursor(textView.currentVisualLineBounds().last, extending)

proc currentParagraphBounds(textView: TextView): tuple[first, last: int] =
  let
    storage = textView.xTextStorage
    paragraph =
      storage.paragraphRangeForRange(initTextRange(textView.xInsertionPoint, 0))
  result = (first: int(paragraph.location), last: paragraph.maxIndex)
  if result.last > result.first and
      storage.substring(initTextRange(result.last - 1, 1)) == "\n":
    dec result.last
    if result.last > result.first and
        storage.substring(initTextRange(result.last - 1, 1)) == "\r":
      dec result.last

proc moveToBeginningOfParagraphText*(textView: TextView) =
  if textView.editable or textView.selectable:
    textView.setCursor(textView.currentParagraphBounds().first)

proc moveToEndOfParagraphText*(textView: TextView) =
  if textView.editable or textView.selectable:
    textView.setCursor(textView.currentParagraphBounds().last)

proc moveToBeginningOfDocumentText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  textView.setCursor(0, extending)

proc moveToEndOfDocumentText*(textView: TextView, extending = false) =
  if (not textView.editable and not textView.selectable):
    return
  textView.setCursor(textView.xTextStorage.len, extending)

proc updateFieldEditorInsets(textView: TextView) =
  if not textView.isFieldEditor:
    return
  let
    lineHeight = textNaturalSize("", textView.textStyle()).height
    extraHeight = max(textView.bounds.size.height - lineHeight, 0.0'f32)
    topInset = extraHeight / 2.0'f32
  textView.xTextContainer.insets.top = topInset
  textView.xTextContainer.insets.bottom = extraHeight - topInset

proc updateTextContainer(textView: TextView) =
  if textView.xTextContainer.widthTracksTextView:
    textView.xTextContainer.size.width = textView.bounds.size.width
  if textView.xTextContainer.heightTracksTextView:
    textView.xTextContainer.size.height = textView.bounds.size.height
  textView.updateFieldEditorInsets()
  textView.syncLayout()

proc textIndexAtPoint*(textView: TextView, point: Point): int =
  textView.updateTextContainer()
  textView.xLayoutManager.textIndexAtPoint(point)

proc selectionRects*(textView: TextView, range: TextRange): seq[Rect] =
  textView.updateTextContainer()
  textView.xLayoutManager.selectionRects(range)

proc characterRect*(textView: TextView, index: int): Rect =
  textView.updateTextContainer()
  textView.xLayoutManager.characterRect(index)

proc lineRange*(textView: TextView, line: int): TextRange =
  textView.updateTextContainer()
  textView.xLayoutManager.lineRange(line)

proc lineForIndex*(textView: TextView, index: int): int =
  textView.updateTextContainer()
  textView.xLayoutManager.lineForIndex(index)

proc lineBounds*(textView: TextView, line: int): Rect =
  textView.updateTextContainer()
  textView.xLayoutManager.lineBounds(line)

proc initTextPageLayoutOptions*(
    pageSize = initSize(612.0, 792.0),
    contentInsets = insets(72.0),
    firstPageNumber = 1,
    displayScale = 1.0'f32,
): TextPageLayoutOptions =
  TextPageLayoutOptions(
    pageSize: initSize(max(pageSize.width, 1.0'f32), max(pageSize.height, 1.0'f32)),
    contentInsets: contentInsets,
    firstPageNumber: max(firstPageNumber, 0).Natural,
    displayScale: max(displayScale, 0.0'f32),
  )

proc normalizedPageOptions(
    textView: TextView, options: TextPageLayoutOptions
): TextPageLayoutOptions =
  result = options
  if result.pageSize.width <= 0.0'f32 or result.pageSize.width.isAutoMetric:
    result.pageSize.width = max(textView.bounds.size.width, 1.0'f32)
  if result.pageSize.height <= 0.0'f32 or result.pageSize.height.isAutoMetric:
    result.pageSize.height = max(textView.bounds.size.height, 1.0'f32)
  if result.firstPageNumber == 0:
    result.firstPageNumber = 1
  if result.displayScale <= 0.0'f32:
    result.displayScale = 1.0'f32

proc pageContentRect(options: TextPageLayoutOptions, pageIndex: int): Rect =
  rect(
    0.0'f32,
    float32(pageIndex) * options.pageSize.height,
    options.pageSize.width,
    options.pageSize.height,
  )
    .inset(options.contentInsets)

proc addLineToPage(
    pages: var seq[TextPageFragment],
    pageIndex: int,
    options: TextPageLayoutOptions,
    fragment: TextLineFragment,
) =
  while pages.len <= pageIndex:
    let next = pages.len
    let
      pageRect = rect(
        0.0'f32,
        float32(next) * options.pageSize.height,
        options.pageSize.width,
        options.pageSize.height,
      )
      contentRect = options.pageContentRect(next)
    pages.add TextPageFragment(
      pageIndex: next.Natural,
      pageNumber: options.firstPageNumber + next.Natural,
      containerIndex: fragment.containerIndex,
      pageRect: pageRect.roundRectToScale(options.displayScale),
      contentRect: contentRect.roundRectToScale(options.displayScale),
    )
  var page = pages[pageIndex]
  let rounded = fragment.roundLineFragmentToScale(options.displayScale)
  page.lineFragments.add rounded
  page.textRange = page.textRange.unionRange(rounded.textRange)
  if page.usedRect.isEmpty:
    page.usedRect = rounded.usedRect
  else:
    page.usedRect = page.usedRect.union(rounded.usedRect)
  page.usedRect = page.usedRect.roundRectToScale(options.displayScale)
  pages[pageIndex] = page

proc paginateLineFragments(
    fragments: openArray[TextLineFragment],
    originY: float32,
    options: TextPageLayoutOptions,
): seq[TextPageFragment] =
  let contentHeight =
    max(options.pageSize.height - options.contentInsets.vertical, 1.0'f32)
  for fragment in fragments:
    let pageIndex =
      max(0, int(floor((fragment.fragmentRect.origin.y - originY) / contentHeight)))
    result.addLineToPage(pageIndex, options, fragment)

proc paginateTextView*(
    textView: TextView, options = initTextPageLayoutOptions()
): seq[TextPageFragment] =
  textView.updateTextContainer()
  let
    resolved = textView.normalizedPageOptions(options)
    snapshot = textView.xLayoutManager.layoutSnapshot()
  result = paginateLineFragments(
    snapshot.lineFragments, snapshot.containerRect.origin.y, resolved
  )
  if result.len == 0:
    let emptyFragment = textView.xLayoutManager.extraLineFragment()
    result.addLineToPage(0, resolved, emptyFragment)

proc rulerMetrics*(textView: TextView, range: TextRange): TextRulerMetrics =
  let
    clamped = textView.clampedRange(range)
    style = textView.paragraphStyleAt(int(clamped.location))
    rulerHeight = max(defaultFontSize() * 1.5'f32, 18.0'f32)
  TextRulerMetrics(
    range: clamped,
    paragraphStyle: style,
    rulerRect: rect(
      textView.bounds.origin.x, textView.bounds.origin.y, textView.bounds.size.width,
      rulerHeight,
    ),
    firstLineHeadIndent: style.firstLineHeadIndent,
    headIndent: style.headIndent,
    tailIndent: style.tailIndent,
    tabStops: style.tabStops,
  )

proc visibleCharacterRange*(textView: TextView): TextRange =
  if textView.xTextStorage.isNil:
    return initTextRange(0, 0)
  textView.updateTextContainer()
  let visible = textView.bounds
  var hasVisible = false
  for fragment in textView.xLayoutManager.lineFragments():
    if fragment.fragmentRect.intersection(visible).isEmpty:
      continue
    if hasVisible:
      result = result.unionRange(fragment.textRange)
    else:
      result = fragment.textRange
      hasVisible = true
  if not hasVisible:
    result = initTextRange(0, textView.xTextStorage.len)

proc copyStorageForSnapshot(storage: TextStorage, fontSize: float32): TextStorage =
  result = storage.copyTextStorage()
  if fontSize <= 0.0'f32:
    return
  let runs = result.attributeRuns()
  result.beginEditing()
  for run in runs:
    var attributes = run.attributes
    attributes.fontSize = fontSize
    result.setAttributes(run.range, attributes)
  result.endEditing()

proc layoutStabilitySnapshot*(
    textView: TextView, options: TextLayoutStabilityOptions
): TextLayoutStabilitySnapshot =
  textView.updateTextContainer()
  let
    scale =
      if options.displayScale > 0.0'f32:
        options.displayScale
      elif options.pageOptions.displayScale > 0.0'f32:
        options.pageOptions.displayScale
      else:
        1.0'f32
    storage = textView.xTextStorage.copyStorageForSnapshot(options.fontSize)
    container = textView.xTextContainer
    manager = newTextLayoutManager(storage, container)
  var style = textView.textStyle()
  if options.fontSize > 0.0'f32:
    style.fontSize = options.fontSize
  manager.textStyle = style
  manager.alignment = textView.xAlignment
  let
    snapshot = manager.layoutSnapshot()
    pageOptions = textView.normalizedPageOptions(
      TextPageLayoutOptions(
        pageSize: options.pageOptions.pageSize,
        contentInsets: options.pageOptions.contentInsets,
        firstPageNumber: options.pageOptions.firstPageNumber,
        displayScale: scale,
      )
    )
  result = TextLayoutStabilitySnapshot(
    textHash: int(snapshot.textHash),
    layoutHash: int(snapshot.layoutHash),
    displayScale: scale,
    fontSize: style.fontSize,
    containerRect: snapshot.containerRect.roundRectToScale(scale),
    usedRect: snapshot.usedRect.roundRectToScale(scale),
    contentSize: initSize(
      snapshot.contentSize.width.roundToScale(scale),
      snapshot.contentSize.height.roundToScale(scale),
    ),
    pageFragments: paginateLineFragments(
      snapshot.lineFragments, snapshot.containerRect.origin.y, pageOptions
    ),
  )
  for fragment in snapshot.lineFragments:
    result.lineFragments.add fragment.roundLineFragmentToScale(scale)

proc nonzeroRevision(value: Hash): uint64 =
  result = uint64(cast[uint](value))
  if result == 0:
    result = 1

proc glyphLineRevision(
    layout: GlyphArrangement,
    glyphRange: Slice[int],
    storage: TextStorage,
    tint: TextTint,
): uint64 =
  var value: Hash
  value = value !& hash(glyphRange.b - glyphRange.a + 1)
  if layout.arrangedGlyphs.len > 0:
    for glyphIndex in glyphRange:
      let glyph = layout.arrangedGlyphs[glyphIndex]
      value = value !& hash(glyph.fontId)
      value = value !& hash(uint32(glyph.glyphId))
      value = value !& hash(glyph.isWhitespace)
      value = value !& hash(glyph.hinting.ord)
      value = value !& hash(glyph.lightHinted)
      value = value !& hash(glyph.pos.x)
      value = value !& hash(glyph.pos.y)
      value = value !& hash(glyph.imageOffset.x)
      value = value !& hash(glyph.imageOffset.y)
      value = value !& hash(glyph.rect.x)
      value = value !& hash(glyph.rect.y)
      value = value !& hash(glyph.rect.w)
      value = value !& hash(glyph.rect.h)
  else:
    for glyphIndex in glyphRange:
      value = value !& hash(layout.runes[glyphIndex])
      let position = layout.positions[glyphIndex]
      value = value !& hash(position.x)
      value = value !& hash(position.y)
      value = value !& hash(layout.selectionRects[glyphIndex].x)
      value = value !& hash(layout.selectionRects[glyphIndex].y)
      value = value !& hash(layout.selectionRects[glyphIndex].w)
      value = value !& hash(layout.selectionRects[glyphIndex].h)
  # Index the spans: `for` over a boxed field copies the whole seq per line.
  for spanIndex in 0 ..< layout.spans.len:
    let
      span = layout.spans[spanIndex]
      first = max(span.a, glyphRange.a)
      last = min(span.b, glyphRange.b)
    if first <= last:
      let font = layout.fonts[spanIndex]
      value = value !& hash(font.fontId)
      value = value !& hash(font.size)
      value = value !& hash(font.lineHeight)
      value = value !& hash(font.descentAdj)
      value = value !& hash(font.underline)
      value = value !& hash(font.strikethrough)
      if storage.isNil and spanIndex < layout.spanColors.len:
        value = value !& hash(repr(layout.spanColors[spanIndex]))
  if not storage.isNil:
    var run: TextAttributeRun
    for glyphIndex in glyphRange:
      let fg = layout.glyphForeground(glyphIndex, storage, run, tint)
      value = value !& hash((fg.r, fg.g, fg.b, fg.a))
  nonzeroRevision(!$value)

proc drawGlyphLine(
    context: DrawContext,
    owner: Box[GlyphArrangement],
    textRect: Rect,
    storage: TextStorage,
    tint: TextTint,
    lineIndex: int,
    glyphRange: Slice[int],
    reuseRevision = false,
) =
  let slot = textLineRenderSlotId(lineIndex)
  var revision = (if reuseRevision: context.cachedRenderSlotRevision(slot)
  else: 0'u64)
  if revision == 0:
    revision = owner.unsafeGet().glyphLineRevision(glyphRange, storage, tint)
  if context.beginRenderSlot(slot, revision):
    var line = owner.glyphArrangementView(glyphRange)
    line.applyTextColors(storage, glyphRange.a, tint)
    line.contentHash = cast[Hash](revision)
    discard context.addText(textRect, move line)

func firstFragmentEndingAfter(
  fragments: openArray[TextLineFragment], minimumY: float32
): int

proc drawLineBackgrounds(textView: TextView, context: DrawContext, visible: Rect) =
  let
    snapshot = textView.xLayoutManager.layoutSnapshot()
    storage = textView.displayTextStorage()
    textRect = textView.textDrawRect()
  var index = snapshot.lineFragments.firstFragmentEndingAfter(visible.minY)
  while index < snapshot.lineFragments.len and
      snapshot.lineFragments[index].fragmentRect.minY <= visible.maxY:
    let fragment = snapshot.lineFragments[index]
    if fragment.textRange.length > 0 and
        not fragment.fragmentRect.intersection(visible).isEmpty:
      let
        attributes = storage.attributesAt(int(fragment.textRange.location))
        tint = attributes.lineBackgroundColor
      if tint.a > 0:
        let horizontalBounds =
          (if attributes.lineBackgroundUsesTextWidth: fragment.usedRect else: textRect)
        discard context.addRectangle(
          rect(
            horizontalBounds.minX, fragment.fragmentRect.minY,
            horizontalBounds.size.width, fragment.fragmentRect.size.height,
          ),
          tint,
        )
    inc index

proc drawSelection(
    textView: TextView,
    context: DrawContext,
    selected: TextRange,
    visible: Rect,
    drawsSelectionRect: proc(rect: Rect): bool {.closure.} = nil,
) =
  ## Paint one selected range where it meets `visible`, highlighted or as a
  ## bar in the margin left of the text that spans its lines.
  if selected.length <= 0:
    return
  let rects = textView.xLayoutManager.selectionRects(selected)
  case textView.xSelectionDisplay
  of tsdHighlight:
    for selectionRect in rects:
      if not selectionRect.intersection(visible).isEmpty and
          (drawsSelectionRect.isNil or drawsSelectionRect(selectionRect)):
        discard context.addRectangle(selectionRect, textView.selectionColor())
  of tsdMarginBar:
    var lines: Rect
    for selectionRect in rects:
      lines = (if lines.isEmpty: selectionRect
      else: lines.union(selectionRect))
    if lines.isEmpty:
      return
    let
      left = max(
        textView.textDrawRect().minX - SelectionMarginBarGap - SelectionMarginBarWidth,
        0.0'f32,
      )
      bar = rect(left, lines.minY, SelectionMarginBarWidth, lines.size.height)
    if not bar.intersection(visible).isEmpty:
      var barColor = textView.selectionColor()
      barColor.a = 1.0'f32
      discard context.addRenderRectangle(
        context.renderRectFor(bar),
        fill(barColor),
        cornerRadius = SelectionMarginBarWidth / 2.0'f32,
      )

proc drawTextViewUnderlay*(textView: TextView, context: DrawContext) =
  let revision = textView.renderSlotRevision(TextUnderlayRenderSlot)
  if not context.beginRenderSlot(TextUnderlayRenderSlot, revision):
    return
  textView.updateTextContainer()
  textView.drawLineBackgrounds(context, textView.bounds)
  for indicator in textView.xFindIndicators:
    if indicator.visible:
      let rects =
        if indicator.rects.len > 0:
          indicator.rects
        else:
          textView.xLayoutManager.selectionRects(indicator.range)
      for rect in rects:
        discard context.addRectangle(rect, indicator.color)
  for selected in textView.selectedRanges():
    textView.drawSelection(context, selected, textView.bounds)

proc drawTextViewUnderlayWithSelectionFilter*(
    textView: TextView,
    context: DrawContext,
    verticalBufferScreens: float32,
    drawsSelectionRect: proc(rect: Rect): bool {.closure.},
) =
  ## Draws find and selection decorations only near the clipped viewport.
  let revision = textView.renderSlotRevision(TextUnderlayRenderSlot)
  if not context.beginRenderSlot(TextUnderlayRenderSlot, revision):
    return
  let visible = context.bufferedVisibleRect(verticalBufferScreens)
  textView.updateTextContainer()
  textView.drawLineBackgrounds(context, visible)
  for indicator in textView.xFindIndicators:
    if indicator.visible:
      let rects =
        if indicator.rects.len > 0:
          indicator.rects
        else:
          textView.xLayoutManager.selectionRects(indicator.range)
      for indicatorRect in rects:
        if not indicatorRect.intersection(visible).isEmpty:
          discard context.addRectangle(indicatorRect, indicator.color)
  for selected in textView.selectedRanges():
    textView.drawSelection(context, selected, visible, drawsSelectionRect)

proc drawTextViewUnderlayInViewport*(
    textView: TextView, context: DrawContext, verticalBufferScreens = 1.0'f32
) =
  textView.drawTextViewUnderlayWithSelectionFilter(context, verticalBufferScreens, nil)

proc drawTextViewText*(textView: TextView, context: DrawContext) =
  textView.updateTextContainer()
  let
    textRect = textView.textDrawRect()
    displayStorage = textView.displayTextStorage()
  let owner =
    if displayStorage == textView.xTextStorage:
      textView.xLayoutManager.glyphArrangementResource()
    else:
      shareGlyphArrangement(
        textLayout(
          textRect,
          displayStorage,
          textView.textStyle(),
          textView.alignment(),
          textView.xTextContainer.wraps,
        )
      )
  if owner.isEmpty:
    discard context.beginRenderSlot(textLineRenderSlotId(0), 0)
    return
  let
    layout = owner.unsafeGet()
    lineRanges = layout.lineGlyphRanges()
  if lineRanges.len == 0:
    let slot = textLineRenderSlotId(0)
    discard context.beginRenderSlot(slot, 0x9e3779b97f4a7c15'u64)
  else:
    for lineIndex, glyphRange in lineRanges:
      context.drawGlyphLine(
        owner, textRect, displayStorage, textView.xTextTint, lineIndex, glyphRange
      )

func firstFragmentEndingAfter(
    fragments: openArray[TextLineFragment], minimumY: float32
): int =
  var
    low = 0
    high = fragments.len
  while low < high:
    let middle = low + (high - low) div 2
    if fragments[middle].fragmentRect.maxY < minimumY:
      low = middle + 1
    else:
      high = middle
  low

proc drawTextViewTextInViewport*(
    textView: TextView,
    context: DrawContext,
    verticalBufferScreens = 1.0'f32,
    drawsRange: proc(range: TextRange): bool {.closure.} = nil,
) =
  ## Draws only visual lines near the clipped viewport while retaining full layout.
  ## The viewport slot causes scrolling to reconcile entering and leaving line slots.
  textView.updateTextContainer()
  let displayStorage = textView.displayTextStorage()
  if displayStorage != textView.xTextStorage:
    textView.drawTextViewText(context)
    return

  let
    textRect = textView.textDrawRect()
    manager = textView.xLayoutManager
    owner = manager.glyphArrangementResource()
  if owner.isEmpty:
    return
  let
    layout = owner.unsafeGet()
    fragments = manager.layoutSnapshot().lineFragments
    viewportRevision = textView.renderSlotRevision(TextViewportRenderSlot)
    # Layout and display edits invalidate this revision. Scrolling only changes
    # which lines to visit, so overlapping slots already have their content hashes.
    reuseLineRevisions =
      context.cachedRenderSlotRevision(TextViewportRenderSlot) == viewportRevision
    glyphCount =
      if layout.arrangedGlyphs.len > 0: layout.arrangedGlyphs.len else: layout.runes.len
  discard context.beginRenderSlot(TextViewportRenderSlot, viewportRevision)
  let visible = context.bufferedVisibleRect(verticalBufferScreens)
  var index = fragments.firstFragmentEndingAfter(visible.minY)
  while index < fragments.len and fragments[index].fragmentRect.minY <= visible.maxY:
    let fragment = fragments[index]
    if fragment.glyphRange.length > 0 and
        (drawsRange.isNil or drawsRange(fragment.textRange)):
      let
        start = fragment.glyphRange.location.toInt
        stop = min(fragment.glyphRange.maxIndex, glyphCount)
      if start < stop:
        context.drawGlyphLine(
          owner,
          textRect,
          displayStorage,
          textView.xTextTint,
          fragment.lineIndex.toInt,
          start .. stop - 1,
          reuseLineRevisions,
        )
    inc index

proc drawTextViewOverlay*(textView: TextView, context: DrawContext) =
  let revision = textView.renderSlotRevision(TextOverlayRenderSlot)
  if not context.beginRenderSlot(TextOverlayRenderSlot, revision, rspAfterSubviews):
    return
  textView.updateTextContainer()
  let selected = textView.textViewSelectedRange()
  if textView.editable and selected.length == 0 and textView.isFocused and
      textView.xInsertionPointVisible:
    context.addRectangle(
      textView.xLayoutManager.caretRect(textView.textViewInsertionPoint()),
      textView.insertionPointColor(),
    )

proc drawTextViewContents*(textView: TextView, context: DrawContext) =
  ## Draws all text stages for callers outside normal view-scene traversal.
  textView.drawTextViewUnderlay(context)
  textView.drawTextViewText(context)
  textView.drawTextViewOverlay(context)

proc hasSelectedText(textView: TextView): bool =
  for range in textView.selectedRanges():
    if range.length > 0:
      return true

proc validateTextCommand*(textView: TextView, action: ActionSelector): bool =
  let actionName = $action.name
  if actionName.len == 0:
    return false
  if not textView.xDelegate.isNil:
    let validation = textView.xDelegate.trySendLocal(
      tvValidateCommand(), (textView: textView, action: action)
    )
    if validation.isSome:
      return validation.get()
  case actionName
  of "copy":
    textView.selectable and textView.hasSelectedText()
  of "cut":
    textView.editable and textView.hasSelectedText()
  of "paste":
    textView.editable
  of "undo":
    textView.allowsUndo and textView.xUndoStack.len > 0
  of "redo":
    textView.allowsUndo and textView.xRedoStack.len > 0
  of "deleteBackward", "deleteForward", "deleteWordBackward", "deleteWordForward",
      "deleteToBeginningOfLine", "deleteToEndOfLine", "insertText", "insertLineBreak",
      "insertParagraphSeparator", "insertNewlineIgnoringFieldEditor",
      "insertTabIgnoringFieldEditor":
    textView.editable
  of "insertNewline", "insertTab", "insertBacktab":
    textView.editable or textView.isFieldEditor
  of "selectText", "selectAll", "moveLeft", "moveRight", "moveUp", "moveDown",
      "moveWordLeft", "moveWordRight", "moveWordBackward", "moveWordForward",
      "moveToBeginningOfLine", "moveToEndOfLine", "moveToBeginningOfParagraph",
      "moveToEndOfParagraph", "moveToBeginningOfDocument", "moveToEndOfDocument",
      "moveLeftAndModifySelection", "moveRightAndModifySelection",
      "moveUpAndModifySelection", "moveDownAndModifySelection",
      "moveWordLeftAndModifySelection", "moveWordRightAndModifySelection",
      "moveWordBackwardAndModifySelection", "moveWordForwardAndModifySelection",
      "moveToBeginningOfLineAndModifySelection", "moveToEndOfLineAndModifySelection",
      "moveToBeginningOfDocumentAndModifySelection",
      "moveToEndOfDocumentAndModifySelection":
    textView.editable or textView.selectable
  of "complete":
    textView.editable
  of "openLink":
    textView.activeLinkForCommand().link.len > 0
  else:
    textView.respondsTo(action.name)

proc performTextInputCommand*(
    textView: TextView, selector: CommandSelector, sender: DynamicAgent = nil
): bool =
  let effectiveSender =
    if sender.isNil:
      DynamicAgent(textView)
    else:
      sender
  if textView.validateTextCommand(selector):
    result = textView.sendLocalIfHandled(selector, ActionArgs(sender: effectiveSender))
  emit textView.textCommandDispatched(selector, result)

protocol DefaultTextViewValidation of UserInterfaceValidations:
  method validateUserInterfaceItem(textView: TextView, args: ValidationArgs): bool =
    textView.validateTextCommand(args.action)

protocol DefaultTextViewCommandDispatch of ResponderCommandDispatchProtocol:
  method dispatchCommand(textView: TextView, args: TryToPerformArgs): bool =
    textView.performTextInputCommand(args.selector, args.sender)

protocol DefaultTextViewScrollNavigation of ScrollNavigationProtocol:
  method wantsScrollNavigation(textView: TextView, event: KeyEvent): bool =
    not textView.editable() and event.modifiers == {} and event.key in KeyboardScrollKeys

protocol DefaultTextViewDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(textView: TextView): bool =
    true

  method drawUnderlay(textView: TextView, context: DrawContext) =
    textView.updateTextContainer()
    if textView.displayTextStorage() == textView.xTextStorage and
        textView.xLayoutManager.layoutSnapshot().lineFragments.len > 256:
      textView.drawTextViewUnderlayInViewport(context)
    else:
      textView.drawTextViewUnderlay(context)

  method draw(textView: TextView, context: DrawContext) =
    textView.updateTextContainer()
    if textView.displayTextStorage() == textView.xTextStorage and
        textView.xLayoutManager.layoutSnapshot().lineFragments.len > 256:
      textView.drawTextViewTextInViewport(context)
    else:
      textView.drawTextViewText(context)

  method drawOverlay(textView: TextView, context: DrawContext) =
    textView.drawTextViewOverlay(context)

protocol DefaultTextViewMouseEvents of ResponderEventProtocol:
  method mouseDown(textView: TextView, event: MouseEvent): bool =
    if event.button == mbPrimary and (textView.editable or textView.selectable):
      if event.clickCount < 2 and textView.clickTextAtPoint(event.location):
        return true
      textView.xSelectingWithMouse = true
      let index = textView.textIndexAtPoint(event.location)
      textView.xMouseSelectionGranularity = (
        if event.clickCount >= 3: tsgParagraph
        elif event.clickCount == 2: tsgWord
        else: textView.xSelectionGranularity
      )
      if textView.xMouseSelectionGranularity == tsgCharacter:
        textView.setCursor(index)
      else:
        textView.selectRange(index, textView.xMouseSelectionGranularity)
      textView.xMouseSelectionAnchorRange = textView.selectedRange()
      return true

  method mouseDragged(textView: TextView, event: MouseEvent): bool =
    if event.button == mbPrimary and textView.xSelectingWithMouse and
        (textView.editable or textView.selectable):
      let index = textView.textIndexAtPoint(event.location)
      if textView.xMouseSelectionGranularity == tsgCharacter:
        textView.setCursor(index, extending = true)
      else:
        let
          anchor = textView.xMouseSelectionAnchorRange
          selected = textView.selectionRangeForGranularity(
            index, textView.xMouseSelectionGranularity
          )
        if index < int(anchor.location):
          textView.xSelectionAnchor = anchor.maxIndex
          textView.setCursor(int(selected.location), extending = true)
        else:
          textView.xSelectionAnchor = int(anchor.location)
          textView.setCursor(max(anchor.maxIndex, selected.maxIndex), extending = true)
      return true

  method mouseUp(textView: TextView, event: MouseEvent): bool =
    if event.button == mbPrimary and textView.xSelectingWithMouse:
      textView.xSelectingWithMouse = false
      return true

protocol DefaultTextViewEvents of ResponderEventProtocol:
  method keyDown(textView: TextView, event: KeyEvent): bool =
    if textView.editable and event.shouldInsertText():
      textView.insertTextValue(event.text)
      return true

protocol DefaultTextViewDraggingSource of DraggingSourceProtocol:
  method draggingSourceOperationMask(
      textView: TextView, info: DraggingInfo
  ): DragOperations =
    info.allowedOperations * {dgoCopy, dgoMove}

  method draggingSessionEnded(textView: TextView, info: DraggingInfo) =
    if textView.xDraggingSession == info.session:
      textView.xDraggingSession = nil

  method writePromisedFile(
      textView: TextView, request: DraggingPromisedFileRequest
  ): bool =
    discard textView
    if request.item.pasteboardItem.kind != pikNone:
      return request.session.pasteboard().setItem(
          PasteboardTypePromisedFile, request.item.pasteboardItem
        )
    false

protocol DefaultTextViewDraggingDestination of DraggingDestinationProtocol:
  method draggingEntered(textView: TextView, info: DraggingInfo): DragOperations =
    textView.acceptsTextDrop(info)

  method draggingUpdated(textView: TextView, info: DraggingInfo): DragOperations =
    textView.acceptsTextDrop(info)

  method prepareForDragOperation(textView: TextView, info: DraggingInfo): bool =
    textView.acceptsTextDrop(info) != NoDragOperations

  method performDragOperation(textView: TextView, info: DraggingInfo): bool =
    textView.performTextDrop(info)

method textViewInputHasMarkedText(textView: TextView): bool {.selector.} =
  textView.xHasMarkedText

method textViewInputMarkedRange(textView: TextView): TextRange {.selector.} =
  if textView.xHasMarkedText:
    textView.xMarkedRange
  else:
    initTextRange(0, 0)

method textViewInputSelectedRange(textView: TextView): TextRange {.selector.} =
  textView.textViewSelectedRange()

method textViewInputAttributedSubstringForRange(
    textView: TextView, range: TextRange
): AttributedString {.selector.} =
  if textView.xTextStorage.isNil:
    return newTextStorage()
  textView.xTextStorage.sliceTextStorage(textView.clampedRange(range))

method textViewInputValidAttributesForMarkedText(
    textView: TextView
): seq[string] {.selector.} =
  discard textView
  @ValidMarkedTextAttributes

method textViewInputFirstRectForCharacterRange(
    textView: TextView, range: TextRange
): Rect {.selector.} =
  let clamped = textView.clampedRange(range)
  if clamped.length > 0:
    let rects = textView.selectionRects(clamped)
    if rects.len > 0:
      return textView.rectToWindow(rects[0])
  textView.rectToWindow(textView.characterRect(int(clamped.location)))

method textViewInputCharacterIndexForPoint(
    textView: TextView, point: Point
): int {.selector.} =
  textView.textIndexAtPoint(textView.pointFromWindow(point))

method textViewOpenLinkCommand(textView: TextView, args: ActionArgs) {.selector.} =
  discard args
  let link = textView.activeLinkForCommand()
  if link.link.len > 0:
    discard textView.openLinkAtIndex(int(link.range.location))

proc installTextInputClientMethods(textView: TextView) =
  discard
    textView.addMethod(selectors.textInputHasMarkedText, textViewInputHasMarkedText)
  discard textView.addMethod(selectors.textInputMarkedRange, textViewInputMarkedRange)
  discard
    textView.addMethod(selectors.textInputSelectedRange, textViewInputSelectedRange)
  discard textView.addMethod(
    selectors.textInputAttributedSubstringForRange,
    textViewInputAttributedSubstringForRange,
  )
  discard textView.addMethod(
    selectors.textInputValidAttributesForMarkedText,
    textViewInputValidAttributesForMarkedText,
  )
  discard textView.addMethod(
    selectors.textInputFirstRectForCharacterRange,
    textViewInputFirstRectForCharacterRange,
  )
  discard textView.addMethod(
    selectors.textInputCharacterIndexForPoint, textViewInputCharacterIndexForPoint
  )
  discard textView.addMethod(selectors.openLink, textViewOpenLinkCommand)

protocol DefaultTextViewInput of TextInputProtocol:
  method wantsSoftwareKeyboard(textView: TextView): bool =
    textView.editable()

  method insertText(textView: TextView, text: string) =
    if text.isInsertableText():
      textView.insertTextValue(text)

  method setMarkedText(
      textView: TextView, text: string, selectedRange, replacementRange: TextRange
  ) =
    textView.setMarkedTextValue(text, selectedRange, replacementRange)

  method unmarkText(textView: TextView) =
    textView.unmarkMarkedText()

protocol DefaultTextViewCommands of TextEditingCommandProtocol:
  method selectText(textView: TextView, args: ActionArgs) =
    textView.selectAllText()

  method selectAll(textView: TextView, args: ActionArgs) =
    textView.selectAllText()

  method copy(textView: TextView, args: ActionArgs) =
    discard textView.copyText()

  method cut(textView: TextView, args: ActionArgs) =
    discard textView.cutText()

  method paste(textView: TextView, args: ActionArgs) =
    discard textView.pasteText()

  method undo(textView: TextView, args: ActionArgs) =
    discard textView.undoText()

  method redo(textView: TextView, args: ActionArgs) =
    discard textView.redoText()

  method deleteBackward(textView: TextView, args: ActionArgs) =
    textView.deleteBackwardText()

  method deleteForward(textView: TextView, args: ActionArgs) =
    textView.deleteForwardText()

  method deleteWordBackward(textView: TextView, args: ActionArgs) =
    textView.deleteWordBackwardText()

  method deleteWordForward(textView: TextView, args: ActionArgs) =
    textView.deleteWordForwardText()

  method deleteToBeginningOfLine(textView: TextView, args: ActionArgs) =
    textView.deleteToBeginningOfLineText()

  method deleteToEndOfLine(textView: TextView, args: ActionArgs) =
    textView.deleteToEndOfLineText()

  method insertLineBreak(textView: TextView, args: ActionArgs) =
    textView.insertLineBreakText()

  method insertParagraphSeparator(textView: TextView, args: ActionArgs) =
    textView.insertParagraphSeparatorText()

  method moveLeft(textView: TextView, args: ActionArgs) =
    textView.moveLeftText()

  method moveRight(textView: TextView, args: ActionArgs) =
    textView.moveRightText()

  method moveUp(textView: TextView, args: ActionArgs) =
    textView.moveUpText()

  method moveDown(textView: TextView, args: ActionArgs) =
    textView.moveDownText()

  method moveWordLeft(textView: TextView, args: ActionArgs) =
    textView.moveWordLeftText()

  method moveWordRight(textView: TextView, args: ActionArgs) =
    textView.moveWordRightText()

  method moveWordBackward(textView: TextView, args: ActionArgs) =
    textView.moveWordLeftText()

  method moveWordForward(textView: TextView, args: ActionArgs) =
    textView.moveWordRightText()

  method moveToBeginningOfLine(textView: TextView, args: ActionArgs) =
    textView.moveToBeginningOfLineText()

  method moveToEndOfLine(textView: TextView, args: ActionArgs) =
    textView.moveToEndOfLineText()

  method moveToBeginningOfParagraph(textView: TextView, args: ActionArgs) =
    textView.moveToBeginningOfParagraphText()

  method moveToEndOfParagraph(textView: TextView, args: ActionArgs) =
    textView.moveToEndOfParagraphText()

  method moveToBeginningOfDocument(textView: TextView, args: ActionArgs) =
    textView.moveToBeginningOfDocumentText()

  method moveToEndOfDocument(textView: TextView, args: ActionArgs) =
    textView.moveToEndOfDocumentText()

  method moveLeftAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveLeftText(extending = true)

  method moveRightAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveRightText(extending = true)

  method moveUpAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveUpText(extending = true)

  method moveDownAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveDownText(extending = true)

  method moveWordLeftAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveWordLeftText(extending = true)

  method moveWordRightAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveWordRightText(extending = true)

  method moveWordBackwardAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveWordLeftText(extending = true)

  method moveWordForwardAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveWordRightText(extending = true)

  method moveToBeginningOfLineAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveToBeginningOfLineText(extending = true)

  method moveToEndOfLineAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveToEndOfLineText(extending = true)

  method moveToBeginningOfDocumentAndModifySelection(
      textView: TextView, args: ActionArgs
  ) =
    textView.moveToBeginningOfDocumentText(extending = true)

  method moveToEndOfDocumentAndModifySelection(textView: TextView, args: ActionArgs) =
    textView.moveToEndOfDocumentText(extending = true)

protocol DefaultTextViewKeyCommands of KeyViewCommandProtocol:
  method insertNewline(textView: TextView, args: ActionArgs) =
    textView.insertTextValue("\n")

  method insertTab(textView: TextView, args: ActionArgs) =
    textView.insertTextValue("\t")

  method insertBacktab(textView: TextView, args: ActionArgs) =
    textView.insertTextValue("\t")

  method insertNewlineIgnoringFieldEditor(textView: TextView, args: ActionArgs) =
    textView.insertTextValue("\n")

  method insertTabIgnoringFieldEditor(textView: TextView, args: ActionArgs) =
    textView.insertTextValue("\t")

protocol DefaultTextViewMenuCommands of MenuCommandProtocol:
  method openLink(textView: TextView, args: ActionArgs) =
    discard args
    let link = textView.activeLinkForCommand()
    if link.link.len > 0:
      discard textView.openLinkAtIndex(int(link.range.location))

  method complete(textView: TextView, args: ActionArgs) =
    discard args
    let panel = textView.completeText()
    if panel.visible and panel.completions.len == 1:
      discard textView.acceptCompletion(0)

protocol DefaultTextViewLayoutClient of TextLayoutClientProtocol:
  method textLayoutStorage(
      textView: TextView, manager: TextLayoutManager
  ): TextStorage =
    discard manager
    textView.xTextStorage

  method textLayoutContainer(
      textView: TextView, manager: TextLayoutManager
  ): TextContainer =
    discard manager
    textView.xTextContainer

  method textLayoutStyle(textView: TextView, manager: TextLayoutManager): TextStyle =
    discard manager
    textView.textStyle()

  method textLayoutAlignment(
      textView: TextView, manager: TextLayoutManager
  ): TextAlignment =
    discard manager
    textView.xAlignment

protocol DefaultTextViewLayoutEventSlots of TextLayoutEvents:
  proc textLayoutDidInvalidate(
      textView: TextView, invalidations: seq[TextLayoutInvalidation]
  ) {.slot.} =
    for invalidation in invalidations:
      if invalidation.kind == tlikDisplay:
        textView.needsDisplay = true
        break

  proc layoutDidInvalidate(textView: TextView, ranges: seq[TextRange]) {.slot.} =
    discard ranges
    textView.needsDisplay = true

  proc layoutDidComplete(textView: TextView, snapshot: TextLayoutSnapshot) {.slot.} =
    ## A completed background layout can keep the same geometry while replacing
    ## the glyph arrangement used by a retained render.
    discard snapshot
    textView.needsDisplay = true

  proc layoutDidLayoutPrefix(
      textView: TextView, snapshot: TextLayoutSnapshot
  ) {.slot.} =
    discard snapshot
    textView.needsDisplay = true

  proc containersDidChange(
      textView: TextView, containers: seq[TextContainer]
  ) {.slot.} =
    discard containers
    textView.invalidateTextViewIntrinsicContentSize()
    textView.needsDisplay = true

  proc containerDidInvalidate(
      textView: TextView, index: TextContainerIndex, container: TextContainer
  ) {.slot.} =
    discard index
    discard container
    textView.invalidateTextViewIntrinsicContentSize()
    textView.needsDisplay = true

  proc layoutGeometryDidChange(
      textView: TextView,
      oldUsedRect: Rect,
      oldContentSize: Size,
      snapshot: TextLayoutSnapshot,
  ) {.slot.} =
    discard oldUsedRect
    discard oldContentSize
    discard snapshot
    textView.invalidateTextViewIntrinsicContentSize()
    textView.needsDisplay = true

func accessibilityColorValue(color: Color): string =
  $color.r & "," & $color.g & "," & $color.b & "," & $color.a

func accessibilityAttributesFor(
    attributes: TextAttributes
): seq[AccessibilityTextAttribute] =
  result.add initAccessibilityTextAttribute(
    "foregroundColor", attributes.foregroundColor.accessibilityColorValue()
  )
  result.add initAccessibilityTextAttribute("fontSize", $attributes.fontSize)
  if attributes.fontName.len > 0:
    result.add initAccessibilityTextAttribute("fontName", attributes.fontName)
  if not attributes.language.isAutomatic:
    result.add initAccessibilityTextAttribute("language", $attributes.language)
  if attributes.hasBackgroundColor:
    result.add initAccessibilityTextAttribute(
      "backgroundColor", attributes.backgroundColor.accessibilityColorValue()
    )
  if attributes.hasLink:
    result.add initAccessibilityTextAttribute("link", attributes.link)
  if attributes.hasAttachment:
    if attributes.attachment.identifier.len > 0:
      result.add initAccessibilityTextAttribute(
        "attachmentIdentifier", attributes.attachment.identifier
      )
    if attributes.attachment.fileName.len > 0:
      result.add initAccessibilityTextAttribute(
        "attachmentFileName", attributes.attachment.fileName
      )
    if attributes.attachment.contentType.len > 0:
      result.add initAccessibilityTextAttribute(
        "attachmentContentType", attributes.attachment.contentType
      )
  if attributes.hasUnderline:
    result.add initAccessibilityTextAttribute("underline", $attributes.underlineStyle)
  if attributes.hasStrikethrough:
    result.add initAccessibilityTextAttribute(
      "strikethrough", $attributes.strikethroughStyle
    )

proc accessibilityAttributedText(
    storage: TextStorage, range: TextRange
): AccessibilityAttributedString =
  let
    start = max(0, min(int(range.location), storage.len))
    clamped = initTextRange(start, max(0, min(int(range.length), storage.len - start)))
    slice = storage.sliceTextStorage(clamped)
  var runs: seq[AccessibilityTextAttributeRun]
  for run in slice.runs:
    runs.add initAccessibilityTextAttributeRun(
      run.range.toAccessibilityTextRange(), accessibilityAttributesFor(run.attributes)
    )
  initAccessibilityAttributedString(slice.stringValue(), runs)

protocol DefaultTextViewAccessibility of AccessibilityProtocol:
  method accessibilityRole(textView: TextView): AccessibilityRole =
    arTextArea

  method accessibilityLabel(textView: TextView): string =
    if textView.xAccessibilityLabel.len > 0:
      textView.xAccessibilityLabel
    else:
      textView.identifier()

  method accessibilityValue(textView: TextView): string =
    textView.stringValue()

  method accessibilityTraits(textView: TextView): AccessibilityTraits =
    result = textView.xAccessibilityTraits
    if textView.focused():
      result.incl atFocused
    if textView.editable():
      result.incl atEditable
    if textView.selectable():
      result.incl atSelectable

  method isAccessibilityElement(textView: TextView): bool =
    true

  method accessibilityTextLength(textView: TextView): int =
    if textView.xTextStorage.isNil: 0 else: textView.xTextStorage.len

  method accessibilitySelectedTextRange(textView: TextView): AccessibilityTextRange =
    textView.textViewSelectedRange().toAccessibilityTextRange()

  method accessibilitySelectedTextRanges(
      textView: TextView
  ): seq[AccessibilityTextRange] =
    for range in textView.selectedRanges():
      result.add range.toAccessibilityTextRange()

  method accessibilityVisibleCharacterRange(
      textView: TextView
  ): AccessibilityTextRange =
    textView.visibleCharacterRange().toAccessibilityTextRange()

  method setAccessibilitySelectedTextRange(
      textView: TextView, range: AccessibilityTextRange
  ): bool =
    if (not textView.editable() and not textView.selectable()):
      return false
    textView.setTextViewSelectedRange(range.toTextRange())
    true

  method accessibilityInsertionPoint(textView: TextView): int =
    textView.textViewInsertionPoint()

  method accessibilityInsertionPointLine(textView: TextView): int =
    textView.lineForIndex(textView.textViewInsertionPoint())

  method setAccessibilityInsertionPoint(textView: TextView, index: int): bool =
    if (not textView.editable() and not textView.selectable()):
      return false
    textView.setCursor(index)
    true

  method accessibilityAttributedStringForRange(
      textView: TextView, range: AccessibilityTextRange
  ): AccessibilityAttributedString =
    textView.xTextStorage.accessibilityAttributedText(range.toTextRange())

  method accessibilityBoundsForTextRange(
      textView: TextView, range: AccessibilityTextRange
  ): seq[Rect] =
    for rect in textView.selectionRects(range.toTextRange()):
      result.add textView.rectToWindow(rect)

  method accessibilityBoundsForCharacter(textView: TextView, index: int): Rect =
    textView.rectToWindow(textView.characterRect(index))

  method accessibilityCharacterIndexAtPoint(textView: TextView, point: Point): int =
    int(
      textView
        .layoutManager()
        .textRangeAtPoint(textView.pointFromWindow(point)).location
    )

  method accessibilityLineRange(textView: TextView, line: int): AccessibilityTextRange =
    textView.lineRange(line).toAccessibilityTextRange()

  method accessibilityLineForCharacter(textView: TextView, index: int): int =
    textView.lineForIndex(index)

  method accessibilityBoundsForLine(textView: TextView, line: int): Rect =
    textView.rectToWindow(textView.lineBounds(line))

protocol DefaultTextViewStyleLayout of ViewLayoutProtocol:
  method layoutStyleContext(textView: TextView): StyleContext =
    controlStyle(
      if textView.isFieldEditor: srTextField else: srTextView,
      textView.widgetStateSet(),
      id = textView.styleId,
      classes = textView.styleClasses,
    )

proc initTextViewFields*(
    textView: TextView,
    value = "",
    frame: Rect = AutoRect,
    installDefaultProtocols = true,
) =
  initViewFields(textView, frame)
  textView.xTextStorage = newTextStorage(value)
  textView.xOwnsUndoStorage = true
  textView.xTextContainer =
    initTextContainer(widthTracksTextView = true, heightTracksTextView = true)
  textView.xLayoutManager =
    newTextLayoutManager(textView.xTextStorage, textView.xTextContainer)
  textView.xPropagatesIntrinsicContentSizeChanges = true
  textView.xFlags = {tvEditable, tvSelectable, tvRichText, tvAllowsUndo}
  textView.xAlignment = taLeft
  textView.xInsertionPoint = textView.xTextStorage.len
  textView.xSelectionAnchor = textView.xInsertionPoint
  textView.xSelectionAffinity = taDownstream
  textView.xSelectionGranularity = tsgCharacter
  textView.xSelectedRanges = @[initTextRange(textView.xInsertionPoint, 0)]
  textView.xTextColor = color(0.0, 0.0, 0.0, 0.0)
  textView.xSelectionColor = color(0.24, 0.56, 1.0, 0.34)
  textView.xTypingAttributes = defaultTextAttributes()
  textView.xSelectedTextAttributes = defaultTextAttributes(color(1.0, 1.0, 1.0, 1.0))
  textView.xInsertionPointVisible = true
  # Eleven frames keeps the caret close to one second and out of lockstep
  # with the terminal's six-frame blink.
  textView.xInsertionPointBlinkPeriod = 11.0'f32 / SharedAnimationRate.float32
  textView.xMarkedTextAttributes = defaultTextAttributes()
  textView.xMarkedTextAttributes.underline = true
  textView.xMarkedTextAttributes.underlineStyle = tldsSingle
  textView.xDefaultParagraphStyle = initTextParagraphStyle()
  textView.xCompletionPanel = TextCompletionPanel(selectedIndex: -1)
  textView.focusable = true
  discard textView.withProtocol(DefaultTextViewStyleLayout)
  discard textView.withProtocol(DefaultTextViewLayoutClient)
  discard textView.withProtocol(DefaultTextViewLayoutEventSlots)
  discard textView.withProtocol(DefaultTextViewAccessibility)
  discard textView.withProtocol(DefaultTextViewCommandDispatch)
  discard textView.withProtocol(DefaultTextViewScrollNavigation)
  discard textView.withProtocol(DefaultTextViewMouseEvents)
  discard textView.withProtocol(DefaultTextViewDraggingSource)
  discard textView.withProtocol(DefaultTextViewDraggingDestination)
  textView.installTextInputClientMethods()
  textView.registerForDraggedTypes(
    [
      PasteboardTypeTextStorage, PasteboardTypeAttributedText, PasteboardTypeString,
      PasteboardTypePlainText,
    ]
  )
  textView.observeProtocol(textView.xLayoutManager, TextLayoutEvents)
  textView.xLayoutManager.layoutClient = DynamicAgent(textView)
  if installDefaultProtocols:
    discard textView.withProtocol(DefaultTextViewDrawing)
    discard textView.withProtocol(DefaultTextViewEvents)
    discard textView.withProtocol(DefaultTextViewInput)
    discard textView.withProtocol(DefaultTextViewCommands)
    discard textView.withProtocol(DefaultTextViewKeyCommands)
    discard textView.withProtocol(DefaultTextViewMenuCommands)
    discard textView.withProtocol(DefaultTextViewValidation)
  textView.applyInitialFrame(frame)

proc newTextView*(value = "", frame: Rect = AutoRect): TextView =
  result = TextView()
  initTextViewFields(result, value, frame)
