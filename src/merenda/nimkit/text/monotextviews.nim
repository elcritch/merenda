import std/[hashes, math, tables, unicode]

from figdraw import
  FigFont, GlyphArrangement, GlyphTopLeft, Vec2, figUiScale, fill, font, fs, glyphCount,
  glyphFont, glyphRect, hash, placeGlyphs, rect, selectedTextBackend, typeset, vec2

import ../../foundation/backrefs
import ../accessibility/accessibilityprotocols
from ../app/windows import Window, makeFirstResponder
import ../drawing
import ../core/events
import ../core/selectors
import ../core/types as nimkitTypes
import ../themes
import ../view/views
import ./texttypes

export views
export texttypes

const
  DefaultMonoFontName* = DefaultMonospaceFontName
  DefaultMonoTabWidth* = 2
  DefaultMonoPadding* = 6.0'f32
  MonoTextSurfaceRenderSlot* = initRenderSlotId(0x4d4f4e4f'u32, 1)
  MonoTextViewportRenderSlot* = initRenderSlotId(0x4d4f4e4f'u32, 2)
  MonoTextCursorRenderSlot* = initRenderSlotId(0x4d4f4e4f'u32, 3)
  MonoTextRowRenderSlotNamespace = 0x4d524f57'u32

func monoTextRowRenderSlotId*(row: int): RenderSlotId =
  ## Returns the stable retained-render slot for one grid row.
  initRenderSlotId(MonoTextRowRenderSlotNamespace, max(row, 0).uint32)

type
  MonoTextTrait* = enum
    mttBold
    mttFaint
    mttItalic
    mttHidden

  MonoTextDecoration* = enum
    mtdUnderline
    mtdDoubleUnderline
    mtdStrikethrough
    mtdOverline

  MonoTextCell* = object
    text*: string
    foregroundColor*: nimkitTypes.Color
    backgroundColor*: nimkitTypes.Color
    decorationColor*: nimkitTypes.Color
    hasForegroundColor*: bool
    hasBackgroundColor*: bool
    hasDecorationColor*: bool
    traits*: set[MonoTextTrait]
    decorations*: set[MonoTextDecoration]

  MonoTextMetrics* = object
    cellWidth*: float32
    lineHeight*: float32

  MonoTextCursorStyle* = enum
    mtcBlock
    mtcVertical
    mtcUnderline

  MonoTextRawEventKind* = enum
    mtreMouseDown
    mtreMouseDragged
    mtreMouseUp
    mtreScrollWheel
    mtreKeyDown
    mtreFlagsChanged

  MonoTextRawEventKinds* = set[MonoTextRawEventKind]

  MonoTextRawEvent* = object
    row*: int
    column*: int
    input*: string
    case kind*: MonoTextRawEventKind
    of mtreMouseDown, mtreMouseDragged, mtreMouseUp:
      mouseEvent*: MouseEvent
    of mtreScrollWheel:
      scrollEvent*: ScrollEvent
    of mtreKeyDown, mtreFlagsChanged:
      keyEvent*: KeyEvent

  MonoTextRawEventHandler* = proc(event: MonoTextRawEvent): bool {.closure.}

  MonoTextRawAction* =
    proc(view: MonoTextView, event: MonoTextRawEvent): bool {.nimcall.}

  MonoTextRawEventPolicy* = object
    forwardedEvents*: MonoTextRawEventKinds
    capturedEvents*: MonoTextRawEventKinds

  MonoTextCellStyle* = object
    ## Cell colors and decorations without an owned text string.
    foregroundColor*: nimkitTypes.Color
    backgroundColor*: nimkitTypes.Color
    decorationColor*: nimkitTypes.Color
    hasForegroundColor*: bool
    hasBackgroundColor*: bool
    hasDecorationColor*: bool
    traits*: set[MonoTextTrait]
    decorations*: set[MonoTextDecoration]

  MonoTextLine = object
    text: string
    cellEndBytes: seq[uint32]
    cellEndRunes: seq[uint32]
    styleIds: seq[uint32]
    styles: seq[MonoTextCellStyle]
    runeLength: int
    revision: uint64

  MonoTextRowRun = object
    firstColumn, stopColumn: int
    style: MonoTextCellStyle

  MonoTextRowDrawing = object
    firstColumn, stopColumn: int
    lastDraw: uint64
    backgrounds: seq[tuple[firstColumn, stopColumn: int, color: nimkitTypes.Color]]
    decorations: seq[MonoTextRowRun]
    glyphs: seq[tuple[layout: GlyphArrangement, bold: bool]]
    resources: RenderResourceManifest

  MonoTextView* = ref object of View
    xLines: seq[MonoTextLine]
    xNextRowRevision: uint64
    xRowDrawings: Table[uint64, MonoTextRowDrawing]
    xRowDrawingStyle: Hash
    xRowDrawingGeneration: uint64
    xMaxColumns: int
    xEditable: bool
    xForwardedRawEvents: MonoTextRawEventKinds
    xCapturedRawEvents: MonoTextRawEventKinds
    xRawEventAction: MonoTextRawAction
    xRawEventHandler: MonoTextRawEventHandler
    xSuppressNextTextInput: bool
    xCursorRow: int
    xCursorColumn: int
    xCursorVisible: bool
    xCursorStyle: MonoTextCursorStyle
    xTabWidth: int
    xPadding: float32
    xFontName: string
    xFontSize: float32
    xTextColor: nimkitTypes.Color
    xCursorColor: nimkitTypes.Color
    xGridOffset: nimkitTypes.Point

  MonoTextRowBuilder* = object
    ## Receives one row's cells during `replaceGrid` or `scrollGridRows`.
    xView: MonoTextView
    xRow: int
    xExpectedColumns: int
    xColumn: int
    xChanged: bool
    xLine: MonoTextLine

  MonoTextRowProvider* = proc(row: int, builder: var MonoTextRowBuilder) {.closure.}
    ## Supplies one row at a time. Each call must append the declared column count.

func toAccessibilityTextRange(range: TextRange): AccessibilityTextRange =
  initAccessibilityTextRange(int(range.location), int(range.length))

func toTextRange(range: AccessibilityTextRange): TextRange =
  initTextRange(int(range.location), int(range.length))

const AllMonoTextRawEvents* = {
  mtreMouseDown, mtreMouseDragged, mtreMouseUp, mtreScrollWheel, mtreKeyDown,
  mtreFlagsChanged,
}

func initMonoTextRawEventPolicy*(
    forwardedEvents: MonoTextRawEventKinds = AllMonoTextRawEvents,
    capturedEvents: MonoTextRawEventKinds = {},
): MonoTextRawEventPolicy =
  MonoTextRawEventPolicy(
    forwardedEvents: forwardedEvents + capturedEvents, capturedEvents: capturedEvents
  )

func initMonoTextCell*(
    text = " ",
    foregroundColor = color(0.0, 0.0, 0.0, 1.0),
    backgroundColor = color(0.0, 0.0, 0.0, 0.0),
    hasForegroundColor = false,
    hasBackgroundColor = false,
    traits: set[MonoTextTrait] = {},
    decorations: set[MonoTextDecoration] = {},
    decorationColor = color(0.0, 0.0, 0.0, 0.0),
    hasDecorationColor = false,
): MonoTextCell =
  MonoTextCell(
    text: if text.len == 0: " " else: text,
    foregroundColor: foregroundColor,
    backgroundColor: backgroundColor,
    hasForegroundColor: hasForegroundColor,
    hasBackgroundColor: hasBackgroundColor,
    traits: traits,
    decorations: decorations,
    decorationColor: decorationColor,
    hasDecorationColor: hasDecorationColor,
  )

func initMonoTextCell*(
    rune: Rune,
    foregroundColor = color(0.0, 0.0, 0.0, 1.0),
    backgroundColor = color(0.0, 0.0, 0.0, 0.0),
    hasForegroundColor = false,
    hasBackgroundColor = false,
    traits: set[MonoTextTrait] = {},
    decorations: set[MonoTextDecoration] = {},
    decorationColor = color(0.0, 0.0, 0.0, 0.0),
    hasDecorationColor = false,
): MonoTextCell =
  initMonoTextCell(
    $rune,
    foregroundColor,
    backgroundColor,
    hasForegroundColor,
    hasBackgroundColor,
    traits,
    decorations,
    decorationColor,
    hasDecorationColor,
  )

func styledMonoTextCell*(
    text: string,
    foregroundColor: nimkitTypes.Color,
    backgroundColor = color(0.0, 0.0, 0.0, 0.0),
    hasBackgroundColor = false,
): MonoTextCell =
  initMonoTextCell(
    text,
    foregroundColor = foregroundColor,
    backgroundColor = backgroundColor,
    hasForegroundColor = true,
    hasBackgroundColor = hasBackgroundColor,
  )

template cellStyle(cell: MonoTextCell): MonoTextCellStyle =
  MonoTextCellStyle(
    foregroundColor: cell.foregroundColor,
    backgroundColor: cell.backgroundColor,
    decorationColor: cell.decorationColor,
    hasForegroundColor: cell.hasForegroundColor,
    hasBackgroundColor: cell.hasBackgroundColor,
    hasDecorationColor: cell.hasDecorationColor,
    traits: cell.traits,
    decorations: cell.decorations,
  )

func initMonoTextCellStyle*(
    foregroundColor = color(0.0, 0.0, 0.0, 1.0),
    backgroundColor = color(0.0, 0.0, 0.0, 0.0),
    hasForegroundColor = false,
    hasBackgroundColor = false,
    traits: set[MonoTextTrait] = {},
    decorations: set[MonoTextDecoration] = {},
    decorationColor = color(0.0, 0.0, 0.0, 0.0),
    hasDecorationColor = false,
): MonoTextCellStyle =
  ## Return the default cell style, optionally overriding its colors and flags.
  MonoTextCellStyle(
    foregroundColor: foregroundColor,
    backgroundColor: backgroundColor,
    decorationColor: decorationColor,
    hasForegroundColor: hasForegroundColor,
    hasBackgroundColor: hasBackgroundColor,
    hasDecorationColor: hasDecorationColor,
    traits: traits,
    decorations: decorations,
  )

func foreground(
    style: MonoTextCellStyle, fallback: nimkitTypes.Color
): nimkitTypes.Color =
  if style.hasForegroundColor: style.foregroundColor else: fallback

func sameRunStyle(
    left, right: MonoTextCellStyle, defaultTextColor: nimkitTypes.Color
): bool =
  left.foreground(defaultTextColor) == right.foreground(defaultTextColor) and
    left.hasBackgroundColor == right.hasBackgroundColor and
    (not left.hasBackgroundColor or left.backgroundColor == right.backgroundColor) and
    left.traits == right.traits and left.decorations == right.decorations and
    left.hasDecorationColor == right.hasDecorationColor and
    (not left.hasDecorationColor or left.decorationColor == right.decorationColor)

proc initMonoTextLine(capacity = 0): MonoTextLine =
  result.text = newStringOfCap(max(capacity, 0))
  result.cellEndBytes = newSeqOfCap[uint32](max(capacity, 0))
  result.cellEndRunes = newSeqOfCap[uint32](max(capacity, 0))
  result.styleIds = newSeqOfCap[uint32](max(capacity, 0))
  result.styles.add initMonoTextCellStyle()

func len(line: MonoTextLine): int =
  line.cellEndBytes.len

func cellStartByte(line: MonoTextLine, column: int): int =
  if column == 0:
    0
  else:
    int(line.cellEndBytes[column - 1])

func cellStartRune(line: MonoTextLine, column: int): int =
  if column == 0:
    0
  else:
    int(line.cellEndRunes[column - 1])

func styleAt(line: MonoTextLine, column: int): MonoTextCellStyle =
  line.styles[int(line.styleIds[column])]

proc cellAt(line: MonoTextLine, column: int): MonoTextCell =
  let
    style = line.styleAt(column)
    startByte = line.cellStartByte(column)
    stopByte = int(line.cellEndBytes[column])
  MonoTextCell(
    text: line.text[startByte ..< stopByte],
    foregroundColor: style.foregroundColor,
    backgroundColor: style.backgroundColor,
    decorationColor: style.decorationColor,
    hasForegroundColor: style.hasForegroundColor,
    hasBackgroundColor: style.hasBackgroundColor,
    hasDecorationColor: style.hasDecorationColor,
    traits: style.traits,
    decorations: style.decorations,
  )

func sameCell(
    line: MonoTextLine, column: int, text: string, style: MonoTextCellStyle
): bool =
  if line.styleAt(column) != style:
    return false
  let
    startByte = line.cellStartByte(column)
    byteLength = int(line.cellEndBytes[column]) - startByte
  if byteLength != text.len:
    return false
  for index in 0 ..< byteLength:
    if line.text[startByte + index] != text[index]:
      return false
  true

proc firstRune(line: MonoTextLine, column: int): Rune =
  let startByte = line.cellStartByte(column)
  if startByte == int(line.cellEndBytes[column]):
    Rune(' ')
  else:
    line.text.runeAt(startByte)

proc addCell(line: var MonoTextLine, text: string, style: MonoTextCellStyle) =
  var styleId = -1
  for index, existing in line.styles:
    if existing == style:
      styleId = index
      break
  if styleId < 0:
    styleId = line.styles.len
    line.styles.add style
  line.text.add text
  if line.text.len > high(uint32).int:
    raise newException(ValueError, "mono text row exceeds 4 GiB")
  line.runeLength += text.runeLen
  line.styleIds.add styleId.uint32
  line.cellEndBytes.add line.text.len.uint32
  line.cellEndRunes.add line.runeLength.uint32

proc copyPrefix(destination: var MonoTextLine, source: MonoTextLine, cellCount: int) =
  if cellCount == 0:
    return
  let stopByte = int(source.cellEndBytes[cellCount - 1])
  var styleRemap = newSeq[int](source.styles.len)
  for styleId in 0 ..< styleRemap.len:
    styleRemap[styleId] = -1
  for index in 0 ..< stopByte:
    destination.text.add source.text[index]
  for index in 0 ..< cellCount:
    let sourceStyleId = int(source.styleIds[index])
    if styleRemap[sourceStyleId] < 0:
      for styleId, style in destination.styles:
        if style == source.styles[sourceStyleId]:
          styleRemap[sourceStyleId] = styleId
          break
      if styleRemap[sourceStyleId] < 0:
        styleRemap[sourceStyleId] = destination.styles.len
        destination.styles.add source.styles[sourceStyleId]
    destination.styleIds.add styleRemap[sourceStyleId].uint32
    destination.cellEndBytes.add source.cellEndBytes[index]
    destination.cellEndRunes.add source.cellEndRunes[index]
  destination.runeLength = int(source.cellEndRunes[cellCount - 1])

proc initMonoTextRowBuilder(
    view: MonoTextView, row, columns: int, compareExisting: bool
): MonoTextRowBuilder =
  result.xView = view
  result.xRow = row
  result.xExpectedColumns = columns
  result.xChanged = not compareExisting
  if result.xChanged:
    result.xLine = initMonoTextLine(columns)

proc addCell*(builder: var MonoTextRowBuilder, text: string, style: MonoTextCellStyle) =
  ## Append borrowed UTF-8 text with a value style. Identical retained cells
  ## require no row allocation.
  if builder.xColumn >= builder.xExpectedColumns:
    raise newException(ValueError, "mono text row has too many cells")
  if not builder.xChanged:
    if builder.xView.xLines[builder.xRow].sameCell(builder.xColumn, text, style):
      inc builder.xColumn
      return
    builder.xLine = initMonoTextLine(builder.xExpectedColumns)
    builder.xLine.copyPrefix(builder.xView.xLines[builder.xRow], builder.xColumn)
    builder.xChanged = true
  builder.xLine.addCell(text, style)
  inc builder.xColumn

proc addCell*(builder: var MonoTextRowBuilder, cell: MonoTextCell) =
  ## Append a public cell to a streamed row.
  builder.addCell(cell.text, cell.cellStyle())

func len*(builder: MonoTextRowBuilder): int =
  builder.xColumn

proc lineFromCells(cells: openArray[MonoTextCell]): MonoTextLine =
  result = initMonoTextLine(cells.len)
  for cell in cells:
    result.addCell(cell.text, cell.cellStyle())

proc unpackCells(line: MonoTextLine): seq[MonoTextCell] =
  result = newSeqOfCap[MonoTextCell](line.len)
  for column in 0 ..< line.len:
    result.add line.cellAt(column)

func sameContent(left, right: MonoTextLine): bool =
  left.text == right.text and left.cellEndBytes == right.cellEndBytes and
    left.cellEndRunes == right.cellEndRunes and left.styleIds == right.styleIds and
    left.styles == right.styles

proc touchLine(view: MonoTextView, row: int) =
  inc view.xNextRowRevision
  view.xLines[row].revision = view.xNextRowRevision

proc storeLine(view: MonoTextView, row: int, line: sink MonoTextLine): bool =
  if view.xLines[row].sameContent(line):
    return
  view.xLines[row] = line
  view.touchLine(row)
  true

proc splitMonoLines(value: string): seq[string] =
  var start = 0
  for index, ch in value:
    if ch == '\n':
      var stop = index
      if stop > start and value[stop - 1] == '\r':
        dec stop
      result.add value[start ..< stop]
      start = index + 1
  if start <= value.len:
    var tail = value[start ..< value.len]
    if tail.len > 0 and tail[^1] == '\r':
      tail.setLen(tail.len - 1)
    result.add tail
  if result.len == 0:
    result.add ""

proc textToLine(text: string): MonoTextLine =
  result = initMonoTextLine(text.runeLen)
  result.text = newStringOfCap(text.len)
  var offset = 0
  while offset < text.len:
    let stop = min(text.len, offset + max(1, text.runeLenAt(offset)))
    for index in offset ..< stop:
      result.text.add text[index]
    result.cellEndBytes.add result.text.len.uint32
    inc result.runeLength
    result.cellEndRunes.add result.runeLength.uint32
    result.styleIds.add 0'u32
    offset = stop

proc lineToString(line: MonoTextLine): string =
  line.text

proc recomputeMaxColumns(view: MonoTextView) =
  view.xMaxColumns = 0
  for line in view.xLines:
    view.xMaxColumns = max(view.xMaxColumns, line.len)

proc invalidateTextGeometry(view: MonoTextView) =
  view.recomputeMaxColumns()
  view.invalidateIntrinsicContentSize()
  view.setNeedsDisplayInRenderSlot(MonoTextViewportRenderSlot)
  view.setNeedsDisplayInRenderSlot(MonoTextCursorRenderSlot)

proc invalidateCursorDrawing(view: MonoTextView) =
  view.setNeedsDisplayInRenderSlot(MonoTextCursorRenderSlot)

proc ensureLine(view: MonoTextView, row: int) =
  if row < 0:
    return
  while view.xLines.len <= row:
    view.xLines.add initMonoTextLine()

proc ensureColumn(view: MonoTextView, row, column: int) =
  if row < 0 or column < 0:
    return
  view.ensureLine(row)
  while view.xLines[row].len <= column:
    let blank = initMonoTextCell()
    view.xLines[row].addCell(blank.text, blank.cellStyle())
    view.touchLine(row)

func clampIndex(value, low, high: int): int =
  min(max(value, low), high)

proc clampCursor(view: MonoTextView) =
  if view.xLines.len == 0:
    view.xLines.add initMonoTextLine()
  view.xCursorRow = view.xCursorRow.clampIndex(0, view.xLines.high)
  view.xCursorColumn =
    view.xCursorColumn.clampIndex(0, view.xLines[view.xCursorRow].len)

proc textLength(view: MonoTextView): int =
  for row, line in view.xLines:
    result += line.runeLength
    if row + 1 < view.xLines.len:
      inc result

proc textIndexForRowColumn(view: MonoTextView, row, column: int): int =
  if view.xLines.len == 0:
    return 0
  let targetRow = row.clampIndex(0, view.xLines.high)
  for currentRow in 0 ..< targetRow:
    result += view.xLines[currentRow].runeLength
    if currentRow + 1 < view.xLines.len:
      inc result
  let targetColumn = column.clampIndex(0, view.xLines[targetRow].len)
  if targetColumn > 0:
    result += int(view.xLines[targetRow].cellEndRunes[targetColumn - 1])

proc rowColumnForTextIndex(view: MonoTextView, index: int): tuple[row, column: int] =
  if view.xLines.len == 0:
    return (row: 0, column: 0)
  var remaining = index.clampIndex(0, view.textLength())
  for row, line in view.xLines:
    let lineLength = line.runeLength
    if remaining <= lineLength:
      var consumed = 0
      for column in 0 ..< line.len:
        let cellLength =
          max(int(line.cellEndRunes[column]) - line.cellStartRune(column), 1)
        if remaining < consumed + cellLength:
          return (row: row, column: column)
        consumed += cellLength
      return (row: row, column: line.len)
    remaining -= lineLength
    if row + 1 < view.xLines.len:
      if remaining == 0:
        return (row: row, column: line.len)
      dec remaining
  (row: view.xLines.high, column: view.xLines[^1].len)

proc cursorTextIndex(view: MonoTextView): int =
  view.textIndexForRowColumn(view.xCursorRow, view.xCursorColumn)

proc postCursorSelectionChanged(view: MonoTextView, before: int) =
  if view.cursorTextIndex() != before:
    view.postAccessibilityNotification(anSelectionChanged)

proc monoFont(view: MonoTextView, italic = false): FigFont =
  var style =
    if view.isNil:
      initAppearance().resolveTextStyle(
        controlStyle(srMonoTextView), color(0.08, 0.09, 0.11), insets(0.0)
      )
    else:
      view.effectiveAppearance().resolveTextStyle(
        controlStyle(
          srMonoTextView,
          view.widgetStateSet(),
          id = view.styleId,
          classes = view.styleClasses,
        ),
        color(0.08, 0.09, 0.11),
        insets(0.0),
      )
  if not view.isNil:
    if view.xFontName.len > 0:
      style.fontName = view.xFontName
      style.fontFace = default(typeof(style.fontFace))
    style.fontSize = view.xFontSize
  if italic:
    style.fontSlant = fsItalic
  style.textFont(frMonospace).font

proc monoTextMetrics*(view: MonoTextView): MonoTextMetrics =
  let font = view.monoFont()
  let layout = typeset(
    rect(0, 0, font.size * 4.0'f32, font.size * 4.0'f32),
    [(fs(font), "M")],
    minContent = false,
    wrap = false,
  )
  if layout.glyphCount() > 0:
    let
      glyph = layout.glyphRect(0)
      glyphMetrics = layout.glyphFont(0)
    return MonoTextMetrics(
      cellWidth: max(glyph.w, 1.0'f32),
      lineHeight: max(glyphMetrics.lineHeight, font.size),
    )
  MonoTextMetrics(cellWidth: max(font.size * 0.6'f32, 1.0'f32), lineHeight: font.size)

proc monoTextStyleContext(view: MonoTextView): StyleContext =
  controlStyle(
    srMonoTextView,
    view.widgetStateSet(),
    id = view.styleId,
    classes = view.styleClasses,
  )

proc monoTextStyle(view: MonoTextView): MonoTextStyle =
  view.effectiveAppearance().resolveMonoTextStyle(view.monoTextStyleContext())

proc monoTextInsets(view: MonoTextView, style: MonoTextStyle): EdgeInsets =
  if view.xPadding >= 0.0'f32:
    return insets(view.xPadding)
  style.text.insets

proc monoTextGridInsets(view: MonoTextView, style: MonoTextStyle): EdgeInsets =
  result = view.monoTextInsets(style)
  result.left += view.xGridOffset.x
  result.top += view.xGridOffset.y

proc resolvedTextColor(view: MonoTextView, style: MonoTextStyle): nimkitTypes.Color =
  if view.xTextColor.a > 0.0'f32: view.xTextColor else: style.text.color

proc resolvedCursorColor(view: MonoTextView, style: MonoTextStyle): nimkitTypes.Color =
  if view.xCursorColor.a > 0.0'f32: view.xCursorColor else: style.cursorColor

proc rowColumnAtPoint*(
    view: MonoTextView, point: nimkitTypes.Point
): tuple[row, column: int] =
  let
    metrics = view.monoTextMetrics()
    style = view.monoTextStyle()
    textInsets = view.monoTextGridInsets(style)
  result.row = int(floor(max(point.y - textInsets.top, 0.0'f32) / metrics.lineHeight))
  result.column =
    int(floor(max(point.x - textInsets.left, 0.0'f32) / metrics.cellWidth))
  if view.xLines.len > 0:
    result.row = result.row.clampIndex(0, view.xLines.high)
    result.column = result.column.clampIndex(0, view.xLines[result.row].len)
  else:
    result.row = 0
    result.column = 0

proc stringValue*(view: MonoTextView): string =
  for index, line in view.xLines:
    if index > 0:
      result.add '\n'
    result.add line.lineToString()

proc `stringValue=`*(view: MonoTextView, value: string) =
  if view.stringValue() == value:
    return
  let previousCursor = view.cursorTextIndex()
  view.xLines.setLen(0)
  for lineText in value.splitMonoLines():
    view.xLines.add lineText.textToLine()
    view.touchLine(view.xLines.high)
  if view.xLines.len == 0:
    view.xLines.add initMonoTextLine()
  view.xCursorRow = 0
  view.xCursorColumn = 0
  view.clampCursor()
  view.invalidateTextGeometry()
  view.postAccessibilityNotification(anValueChanged)
  view.postCursorSelectionChanged(previousCursor)

proc lines*(view: MonoTextView): seq[string] =
  for line in view.xLines:
    result.add line.lineToString()

proc setLines*(view: MonoTextView, lines: openArray[string]) =
  let previousValue = view.stringValue()
  let previousCursor = view.cursorTextIndex()
  view.xLines.setLen(0)
  for line in lines:
    view.xLines.add line.textToLine()
    view.touchLine(view.xLines.high)
  if view.xLines.len == 0:
    view.xLines.add initMonoTextLine()
  view.clampCursor()
  view.invalidateTextGeometry()
  if view.stringValue() != previousValue:
    view.postAccessibilityNotification(anValueChanged)
  view.postCursorSelectionChanged(previousCursor)

proc lineCount*(view: MonoTextView): int =
  view.xLines.len

proc maxColumnCount*(view: MonoTextView): int =
  view.xMaxColumns

proc columnCount*(view: MonoTextView, row: int): int =
  if row < 0 or row >= view.xLines.len:
    0
  else:
    view.xLines[row].len

proc cellAt*(view: MonoTextView, row, column: int): MonoTextCell =
  if row < 0 or row >= view.xLines.len or column < 0 or column >= view.xLines[row].len:
    initMonoTextCell()
  else:
    view.xLines[row].cellAt(column)

proc setCell*(view: MonoTextView, row, column: int, cell: MonoTextCell) =
  if row < 0 or column < 0:
    return
  let previousCursor = view.cursorTextIndex()
  let oldLength =
    if row < view.xLines.len:
      view.xLines[row].len
    else:
      0
  view.ensureColumn(row, column)
  if oldLength > column and view.xLines[row].cellAt(column) == cell:
    return
  var cells = view.xLines[row].unpackCells()
  cells[column] = cell
  discard view.storeLine(row, lineFromCells(cells))
  view.clampCursor()
  view.invalidateTextGeometry()
  view.postAccessibilityNotification(anValueChanged)
  view.postCursorSelectionChanged(previousCursor)

proc setGridSize*(view: MonoTextView, rows, columns: int) =
  let previousValue = view.stringValue()
  let previousCursor = view.cursorTextIndex()
  let
    nextRows = max(rows, 0)
    nextColumns = max(columns, 0)
  view.xLines.setLen(nextRows)
  for row in 0 ..< nextRows:
    var cells = view.xLines[row].unpackCells()
    cells.setLen(nextColumns)
    for col in 0 ..< nextColumns:
      if cells[col].text.len == 0:
        cells[col] = initMonoTextCell()
    discard view.storeLine(row, lineFromCells(cells))
  if view.xLines.len == 0:
    view.xLines.add initMonoTextLine()
  view.clampCursor()
  view.invalidateTextGeometry()
  if view.stringValue() != previousValue:
    view.postAccessibilityNotification(anValueChanged)
  view.postCursorSelectionChanged(previousCursor)

proc replaceGrid*(
    view: MonoTextView, rows, columns: int, provider: MonoTextRowProvider, rowOffset = 0
) =
  ## Stream rectangular rows into compact storage. `provider` must append
  ## exactly `columns` cells to each row builder. A nonzero `rowOffset` reuses
  ## overlapping retained rows before comparing newly rendered rows.
  let
    nextRows = max(rows, 0)
    nextColumns = max(columns, 0)
    storedRows = max(nextRows, 1)
  var dimensionsChanged = view.xLines.len != storedRows
  if not dimensionsChanged:
    for row in 0 ..< nextRows:
      if view.xLines[row].len != nextColumns:
        dimensionsChanged = true
        break
    if nextRows == 0 and view.xLines[0].len != 0:
      dimensionsChanged = true
  let previousCursor = view.cursorTextIndex()
  let shifted =
    not dimensionsChanged and rowOffset != 0 and
    (if rowOffset > 0: rowOffset < nextRows else: rowOffset > -nextRows)
  if shifted:
    let amount = abs(rowOffset)
    if rowOffset > 0:
      for row in 0 ..< nextRows - amount:
        view.xLines[row] = move(view.xLines[row + amount])
    else:
      for row in countdown(nextRows - 1, amount):
        view.xLines[row] = move(view.xLines[row - amount])
  if dimensionsChanged:
    view.xLines.setLen(storedRows)
    if nextRows == 0:
      discard view.storeLine(0, initMonoTextLine())
  var contentsChanged = dimensionsChanged or shifted
  for row in 0 ..< nextRows:
    var builder = initMonoTextRowBuilder(
      view, row, nextColumns, compareExisting = view.xLines[row].len == nextColumns
    )
    provider(row, builder)
    if builder.len != nextColumns:
      raise newException(
        ValueError,
        "mono text row " & $row & " needs " & $nextColumns & " cells, got " &
          $builder.len,
      )
    if builder.xChanged and view.storeLine(row, move(builder.xLine)):
      contentsChanged = true
  if not contentsChanged:
    return

  view.clampCursor()
  if dimensionsChanged:
    view.invalidateTextGeometry()
  else:
    view.setNeedsDisplayInRenderSlot(MonoTextViewportRenderSlot)
  view.postAccessibilityNotification(anValueChanged)
  view.postCursorSelectionChanged(previousCursor)

proc replaceCells*(
    view: MonoTextView, row, column: int, cells: openArray[MonoTextCell]
) =
  if row < 0 or column < 0 or cells.len == 0:
    return
  let previousCursor = view.cursorTextIndex()
  let oldLength =
    if row < view.xLines.len:
      view.xLines[row].len
    else:
      0
  view.ensureColumn(row, column + cells.len - 1)
  var
    changed = oldLength < column + cells.len
    updated = view.xLines[row].unpackCells()
  for index, cell in cells:
    let target = column + index
    if updated[target] != cell:
      updated[target] = cell
      changed = true
  if not changed:
    return
  discard view.storeLine(row, lineFromCells(updated))
  view.clampCursor()
  view.invalidateTextGeometry()
  view.postAccessibilityNotification(anValueChanged)
  view.postCursorSelectionChanged(previousCursor)

proc rectangularGridColumnCount(view: MonoTextView): int =
  if view.xLines.len == 0:
    return
  result = view.xLines[0].len
  for row in 1 ..< view.xLines.len:
    if view.xLines[row].len != result:
      raise newException(ValueError, "scrolling grid rows requires a rectangular grid")

proc scrollGridRows*(
    view: MonoTextView, rowOffset: int, provider: MonoTextRowProvider
) =
  ## Shift retained rows and stream only newly exposed rows through `provider`.
  if rowOffset == 0:
    return
  let
    rowCount = view.xLines.len
    columnCount = view.rectangularGridColumnCount()
    amount =
      if rowOffset > 0:
        min(rowOffset, rowCount)
      elif rowOffset < -rowCount:
        rowCount
      else:
        -rowOffset
  var replacements = newSeqOfCap[MonoTextLine](amount)
  for replacementRow in 0 ..< amount:
    var builder =
      initMonoTextRowBuilder(view, replacementRow, columnCount, compareExisting = false)
    provider(replacementRow, builder)
    if builder.len != columnCount:
      raise newException(
        ValueError,
        "mono text row needs " & $columnCount & " cells, got " & $builder.len,
      )
    replacements.add move(builder.xLine)

  if rowOffset > 0:
    for row in 0 ..< rowCount - amount:
      view.xLines[row] = move(view.xLines[row + amount])
  else:
    for row in countdown(rowCount - 1, amount):
      view.xLines[row] = move(view.xLines[row - amount])

  let firstReplacementRow =
    if rowOffset > 0:
      rowCount - amount
    else:
      0
  for replacementRow in 0 ..< amount:
    view.xLines[firstReplacementRow + replacementRow] =
      move(replacements[replacementRow])
    view.touchLine(firstReplacementRow + replacementRow)

  view.setNeedsDisplayInRenderSlot(MonoTextViewportRenderSlot)
  view.postAccessibilityNotification(anValueChanged)

proc setLine*(view: MonoTextView, row: int, text: string) =
  if row < 0:
    return
  let previousCursor = view.cursorTextIndex()
  view.ensureLine(row)
  if view.xLines[row].lineToString() == text:
    return
  discard view.storeLine(row, text.textToLine())
  view.clampCursor()
  view.invalidateTextGeometry()
  view.postAccessibilityNotification(anValueChanged)
  view.postCursorSelectionChanged(previousCursor)

proc scrollCells*(view: MonoTextView, top, bottom, left, right, rows, columns: int) =
  if rows == 0 and columns == 0:
    return
  let
    topRow = max(top, 0)
    bottomRow = min(max(bottom, topRow), view.xLines.len)
    leftCol = max(left, 0)
    rightCol = max(right, leftCol)
  var changed = false
  var nextLines: seq[MonoTextLine]
  for row in topRow ..< bottomRow:
    view.ensureColumn(row, max(rightCol - 1, 0))
    var nextCells = view.xLines[row].unpackCells()
    for column in leftCol ..< rightCol:
      let
        srcRow = row + rows
        srcColumn = column + columns
      let nextCell =
        if srcRow >= topRow and srcRow < bottomRow and srcRow >= 0 and
            srcRow < view.xLines.len and srcColumn >= leftCol and srcColumn < rightCol and
            srcColumn < view.xLines[srcRow].len:
          view.xLines[srcRow].cellAt(srcColumn)
        else:
          initMonoTextCell()
      if nextCells[column] != nextCell:
        nextCells[column] = nextCell
        changed = true
    nextLines.add lineFromCells(nextCells)
  if changed:
    for index in 0 ..< nextLines.len:
      discard view.storeLine(topRow + index, move(nextLines[index]))
    view.invalidateTextGeometry()
    view.postAccessibilityNotification(anValueChanged)

proc editable*(view: MonoTextView): bool =
  view.xEditable

proc `editable=`*(view: MonoTextView, editable: bool) =
  if view.xEditable == editable:
    return
  view.xEditable = editable
  view.focusable = editable or view.xForwardedRawEvents != {}

proc forwardsRawEvents*(view: MonoTextView): bool =
  view.xForwardedRawEvents != {}

proc `forwardsRawEvents=`*(view: MonoTextView, value: bool) =
  if value:
    if view.xForwardedRawEvents == AllMonoTextRawEvents:
      return
    view.xForwardedRawEvents = AllMonoTextRawEvents
  else:
    if view.xForwardedRawEvents == {} and view.xCapturedRawEvents == {}:
      return
    view.xForwardedRawEvents = {}
    view.xCapturedRawEvents = {}
  view.focusable = view.xEditable or view.xForwardedRawEvents != {}

proc rawEventPolicy*(view: MonoTextView): MonoTextRawEventPolicy =
  MonoTextRawEventPolicy(
    forwardedEvents: view.xForwardedRawEvents, capturedEvents: view.xCapturedRawEvents
  )

proc `rawEventPolicy=`*(view: MonoTextView, policy: MonoTextRawEventPolicy) =
  view.xForwardedRawEvents = policy.forwardedEvents + policy.capturedEvents
  view.xCapturedRawEvents = policy.capturedEvents
  view.focusable = view.xEditable or view.xForwardedRawEvents != {}

proc forwardedRawEvents*(view: MonoTextView): MonoTextRawEventKinds =
  view.xForwardedRawEvents

proc `forwardedRawEvents=`*(view: MonoTextView, events: MonoTextRawEventKinds) =
  view.xForwardedRawEvents = events
  view.xCapturedRawEvents = view.xCapturedRawEvents * events
  view.focusable = view.xEditable or view.xForwardedRawEvents != {}

proc capturedRawEvents*(view: MonoTextView): MonoTextRawEventKinds =
  view.xCapturedRawEvents

proc `capturedRawEvents=`*(view: MonoTextView, events: MonoTextRawEventKinds) =
  view.xCapturedRawEvents = events
  view.xForwardedRawEvents = view.xForwardedRawEvents + events
  view.focusable = view.xEditable or view.xForwardedRawEvents != {}

proc rawEventHandler*(view: MonoTextView): MonoTextRawEventHandler =
  ## Return the installed handler, or a weak snapshot of the installed action.
  let action = view.xRawEventAction
  if action.isNil:
    return view.xRawEventHandler
  var owner: BackRef[MonoTextView]
  owner.target = view
  result = proc(event: MonoTextRawEvent): bool =
    let target = owner.target
    if not target.isNil:
      result = action(target, event)

proc `rawEventHandler=`*(view: MonoTextView, handler: MonoTextRawEventHandler) =
  view.xRawEventAction = nil
  view.xRawEventHandler = handler
  if not handler.isNil and view.xForwardedRawEvents == {}:
    view.forwardedRawEvents = AllMonoTextRawEvents

proc rawEventAction*(view: MonoTextView): MonoTextRawAction =
  view.xRawEventAction

proc `rawEventAction=`*(view: MonoTextView, action: MonoTextRawAction) =
  ## Install a noncapturing receiver action in place of the previous callback.
  view.xRawEventAction = action
  view.xRawEventHandler = nil
  if not action.isNil and view.xForwardedRawEvents == {}:
    view.forwardedRawEvents = AllMonoTextRawEvents

proc cursorRow*(view: MonoTextView): int =
  view.xCursorRow

proc cursorColumn*(view: MonoTextView): int =
  view.xCursorColumn

proc setCursorPosition*(view: MonoTextView, row, column: int) =
  let previousCursor = view.cursorTextIndex()
  view.xCursorRow = row
  view.xCursorColumn = column
  view.clampCursor()
  view.invalidateCursorDrawing()
  view.postCursorSelectionChanged(previousCursor)

proc cursorVisible*(view: MonoTextView): bool =
  view.xCursorVisible

proc `cursorVisible=`*(view: MonoTextView, value: bool) =
  if view.xCursorVisible == value:
    return
  view.xCursorVisible = value
  view.invalidateCursorDrawing()

proc cursorStyle*(view: MonoTextView): MonoTextCursorStyle =
  view.xCursorStyle

proc `cursorStyle=`*(view: MonoTextView, style: MonoTextCursorStyle) =
  if view.xCursorStyle == style:
    return
  view.xCursorStyle = style
  view.invalidateCursorDrawing()

proc tabWidth*(view: MonoTextView): int =
  view.xTabWidth

proc `tabWidth=`*(view: MonoTextView, width: int) =
  view.xTabWidth = max(width, 1)

proc textColor*(view: MonoTextView): nimkitTypes.Color =
  if view.xTextColor.a > 0.0'f32:
    view.xTextColor
  else:
    view.monoTextStyle().text.color

proc `textColor=`*(view: MonoTextView, color: nimkitTypes.Color) =
  if view.xTextColor == color:
    return
  view.xTextColor = color
  view.setNeedsDisplayInRenderSlot(MonoTextViewportRenderSlot)

proc cursorColor*(view: MonoTextView): nimkitTypes.Color =
  if view.xCursorColor.a > 0.0'f32:
    view.xCursorColor
  else:
    view.monoTextStyle().cursorColor

proc `cursorColor=`*(view: MonoTextView, color: nimkitTypes.Color) =
  if view.xCursorColor == color:
    return
  view.xCursorColor = color
  view.invalidateCursorDrawing()

proc gridOffset*(view: MonoTextView): nimkitTypes.Point =
  ## Return the visual translation applied to the cell grid and cursor.
  view.xGridOffset

proc `gridOffset=`*(view: MonoTextView, offset: nimkitTypes.Point) =
  ## Translate grid content without moving the view's themed surface.
  if view.xGridOffset == offset:
    return
  view.xGridOffset = offset
  view.setNeedsDisplayInRenderSlot(MonoTextViewportRenderSlot)
  view.invalidateCursorDrawing()

proc fontName*(view: MonoTextView): string =
  if view.xFontName.len > 0:
    view.xFontName
  else:
    view.monoTextStyle().text.fontName

proc `fontName=`*(view: MonoTextView, name: string) =
  if view.xFontName == name:
    return
  view.xFontName = name
  view.invalidateTextGeometry()

proc fontSize*(view: MonoTextView): float32 =
  view.xFontSize

proc `fontSize=`*(view: MonoTextView, size: float32) =
  let normalized = max(size, 1.0'f32)
  if view.xFontSize == normalized:
    return
  view.xFontSize = normalized
  view.invalidateTextGeometry()

proc padding*(view: MonoTextView): float32 =
  if view.xPadding >= 0.0'f32:
    view.xPadding
  else:
    view.monoTextInsets(view.monoTextStyle()).left

proc `padding=`*(view: MonoTextView, padding: float32) =
  let normalized = if padding < 0.0'f32: -1.0'f32 else: padding
  if view.xPadding == normalized:
    return
  view.xPadding = normalized
  view.invalidateTextGeometry()

func withAltModifier(input: string): string =
  if input.len == 0:
    return ""
  if input.len >= 2 and input[0] == '<' and input[^1] == '>':
    return "<A-" & input[1 .. ^2] & ">"
  "<A-" & input & ">"

func ctrlKeyInput(key: Key): string =
  case key
  of keyA: "<C-a>"
  of keyB: "<C-b>"
  of keyC: "<C-c>"
  of keyD: "<C-d>"
  of keyE: "<C-e>"
  of keyF: "<C-f>"
  of keyG: "<C-g>"
  of keyH: "<C-h>"
  of keyI: "<C-i>"
  of keyJ: "<C-j>"
  of keyK: "<C-k>"
  of keyL: "<C-l>"
  of keyM: "<C-m>"
  of keyN: "<C-n>"
  of keyO: "<C-o>"
  of keyP: "<C-p>"
  of keyQ: "<C-q>"
  of keyR: "<C-r>"
  of keyS: "<C-s>"
  of keyT: "<C-t>"
  of keyU: "<C-u>"
  of keyV: "<C-v>"
  of keyW: "<C-w>"
  of keyX: "<C-x>"
  of keyY: "<C-y>"
  of keyZ: "<C-z>"
  else: ""

func specialKeyInput(key: Key): string =
  case key
  of keyEnter: "<CR>"
  of keyBackspace: "<BS>"
  of keyTab: "<Tab>"
  of keyEscape: "<Esc>"
  of keyArrowUp: "<Up>"
  of keyArrowDown: "<Down>"
  of keyArrowLeft: "<Left>"
  of keyArrowRight: "<Right>"
  of keyDelete: "<Del>"
  of keyHome: "<Home>"
  of keyEnd: "<End>"
  of keyPageUp: "<PageUp>"
  of keyPageDown: "<PageDown>"
  else: ""

proc monoKeyInput*(event: KeyEvent): string =
  let
    ctrlDown = kmControl in event.modifiers
    altDown = kmOption in event.modifiers
  if ctrlDown:
    let input = ctrlKeyInput(event.key)
    if input.len > 0:
      return
        if altDown:
          input.withAltModifier()
        else:
          input
  result = specialKeyInput(event.key)
  if result.len == 0 and event.text.len > 0:
    result = event.text
  if altDown and result.len > 0:
    result = result.withAltModifier()

func mouseButtonName(button: MouseButton): string =
  case button
  of mbPrimary: "Left"
  of mbSecondary: "Right"
  of mbOther: "Middle"

func mouseInput(
    kind: MonoTextRawEventKind, event: MouseEvent, row, column: int
): string =
  let button = event.button.mouseButtonName()
  case kind
  of mtreMouseDown:
    let prefix =
      if event.clickCount >= 2 and event.clickCount <= 4:
        $event.clickCount & "-"
      else:
        ""
    "<" & prefix & button & "Mouse><" & $column & "," & $row & ">"
  of mtreMouseDragged:
    "<" & button & "Drag><" & $column & "," & $row & ">"
  of mtreMouseUp:
    "<" & button & "Release><" & $column & "," & $row & ">"
  else:
    ""

func scrollInput(event: ScrollEvent, row, column: int): string =
  let direction =
    if abs(event.deltaY) >= abs(event.deltaX):
      if event.deltaY > 0.0'f32: "Up" else: "Down"
    else:
      if event.deltaX > 0.0'f32: "Left" else: "Right"
  "<ScrollWheel" & direction & "><" & $column & "," & $row & ">"

proc makeRawEvent(
    view: MonoTextView, kind: MonoTextRawEventKind, event: MouseEvent
): MonoTextRawEvent =
  let pos = view.rowColumnAtPoint(event.location)
  case kind
  of mtreMouseDown:
    MonoTextRawEvent(
      kind: mtreMouseDown,
      row: pos.row,
      column: pos.column,
      input: mouseInput(kind, event, pos.row, pos.column),
      mouseEvent: event,
    )
  of mtreMouseDragged:
    MonoTextRawEvent(
      kind: mtreMouseDragged,
      row: pos.row,
      column: pos.column,
      input: mouseInput(kind, event, pos.row, pos.column),
      mouseEvent: event,
    )
  of mtreMouseUp:
    MonoTextRawEvent(
      kind: mtreMouseUp,
      row: pos.row,
      column: pos.column,
      input: mouseInput(kind, event, pos.row, pos.column),
      mouseEvent: event,
    )
  else:
    MonoTextRawEvent(
      kind: mtreMouseDown,
      row: pos.row,
      column: pos.column,
      input: mouseInput(mtreMouseDown, event, pos.row, pos.column),
      mouseEvent: event,
    )

proc makeRawEvent(view: MonoTextView, event: ScrollEvent): MonoTextRawEvent =
  let pos = view.rowColumnAtPoint(event.location)
  MonoTextRawEvent(
    kind: mtreScrollWheel,
    row: pos.row,
    column: pos.column,
    input: scrollInput(event, pos.row, pos.column),
    scrollEvent: event,
  )

proc makeRawEvent(
    view: MonoTextView, kind: MonoTextRawEventKind, event: KeyEvent
): MonoTextRawEvent =
  case kind
  of mtreKeyDown:
    MonoTextRawEvent(
      kind: mtreKeyDown,
      row: view.xCursorRow,
      column: view.xCursorColumn,
      input: event.monoKeyInput(),
      keyEvent: event,
    )
  of mtreFlagsChanged:
    MonoTextRawEvent(
      kind: mtreFlagsChanged,
      row: view.xCursorRow,
      column: view.xCursorColumn,
      input: event.monoKeyInput(),
      keyEvent: event,
    )
  else:
    MonoTextRawEvent(
      kind: mtreKeyDown,
      row: view.xCursorRow,
      column: view.xCursorColumn,
      input: event.monoKeyInput(),
      keyEvent: event,
    )

proc forwardRawEvent(view: MonoTextView, event: MonoTextRawEvent): bool =
  if event.kind notin view.xForwardedRawEvents:
    return false
  if not view.xRawEventAction.isNil:
    if view.xRawEventAction(view, event):
      return true
  elif not view.xRawEventHandler.isNil and view.xRawEventHandler(event):
    return true
  event.kind in view.xCapturedRawEvents

func isControlInput(rune: Rune): bool =
  let code = rune.int
  code < 32 or (code >= 127 and code <= 159)

proc insertRune(view: MonoTextView, rune: Rune): bool =
  if rune == Rune('\n'):
    let
      row = view.xCursorRow
      column = view.xCursorColumn
    var cells = view.xLines[row].unpackCells()
    let tail = cells[column .. ^1]
    cells.setLen(column)
    discard view.storeLine(row, lineFromCells(cells))
    view.xLines.insert(lineFromCells(tail), row + 1)
    view.touchLine(row + 1)
    view.xCursorRow = row + 1
    view.xCursorColumn = 0
    return true

  if rune == Rune('\t'):
    let spaces = view.xTabWidth - (view.xCursorColumn mod view.xTabWidth)
    for _ in 0 ..< max(spaces, 1):
      result = view.insertRune(Rune(' ')) or result
    return

  if rune.isControlInput():
    return false

  let row = view.xCursorRow
  var cells = view.xLines[row].unpackCells()
  cells.insert(initMonoTextCell(rune), view.xCursorColumn)
  discard view.storeLine(row, lineFromCells(cells))
  inc view.xCursorColumn
  true

proc insertTextAtCursor(view: MonoTextView, text: string) =
  let previousCursor = view.cursorTextIndex()
  var changed = false
  for rune in text.runes:
    changed = view.insertRune(rune) or changed
  if changed:
    view.invalidateTextGeometry()
    view.postAccessibilityNotification(anValueChanged)
    view.postCursorSelectionChanged(previousCursor)

proc deleteBackward(view: MonoTextView): bool =
  let previousCursor = view.cursorTextIndex()
  if view.xCursorColumn > 0:
    var cells = view.xLines[view.xCursorRow].unpackCells()
    cells.delete(view.xCursorColumn - 1)
    discard view.storeLine(view.xCursorRow, lineFromCells(cells))
    dec view.xCursorColumn
    result = true
  elif view.xCursorRow > 0:
    let
      row = view.xCursorRow
      previousLen = view.xLines[row - 1].len
      current = view.xLines[row].unpackCells()
    var previous = view.xLines[row - 1].unpackCells()
    previous.add current
    discard view.storeLine(row - 1, lineFromCells(previous))
    view.xLines.delete(row)
    view.xCursorRow = row - 1
    view.xCursorColumn = previousLen
    result = true
  if result:
    view.invalidateTextGeometry()
    view.postAccessibilityNotification(anValueChanged)
    view.postCursorSelectionChanged(previousCursor)

proc deleteForward(view: MonoTextView): bool =
  let previousCursor = view.cursorTextIndex()
  let row = view.xCursorRow
  if view.xCursorColumn < view.xLines[row].len:
    var cells = view.xLines[row].unpackCells()
    cells.delete(view.xCursorColumn)
    discard view.storeLine(row, lineFromCells(cells))
    result = true
  elif row + 1 < view.xLines.len:
    let next = view.xLines[row + 1].unpackCells()
    var cells = view.xLines[row].unpackCells()
    cells.add next
    discard view.storeLine(row, lineFromCells(cells))
    view.xLines.delete(row + 1)
    result = true
  if result:
    view.invalidateTextGeometry()
    view.postAccessibilityNotification(anValueChanged)
    view.postCursorSelectionChanged(previousCursor)

proc moveCursorHorizontal(view: MonoTextView, delta: int) =
  let previousCursor = view.cursorTextIndex()
  if delta < 0:
    if view.xCursorColumn > 0:
      dec view.xCursorColumn
    elif view.xCursorRow > 0:
      dec view.xCursorRow
      view.xCursorColumn = view.xLines[view.xCursorRow].len
  elif delta > 0:
    if view.xCursorColumn < view.xLines[view.xCursorRow].len:
      inc view.xCursorColumn
    elif view.xCursorRow + 1 < view.xLines.len:
      inc view.xCursorRow
      view.xCursorColumn = 0
  view.invalidateCursorDrawing()
  view.postCursorSelectionChanged(previousCursor)

proc moveCursorVertical(view: MonoTextView, delta: int) =
  let previousCursor = view.cursorTextIndex()
  view.xCursorRow = (view.xCursorRow + delta).clampIndex(0, view.xLines.high)
  view.xCursorColumn =
    view.xCursorColumn.clampIndex(0, view.xLines[view.xCursorRow].len)
  view.invalidateCursorDrawing()
  view.postCursorSelectionChanged(previousCursor)

proc handleEditorKey(view: MonoTextView, event: KeyEvent): bool =
  case event.key
  of keyArrowLeft:
    view.moveCursorHorizontal(-1)
    true
  of keyArrowRight:
    view.moveCursorHorizontal(1)
    true
  of keyArrowUp:
    view.moveCursorVertical(-1)
    true
  of keyArrowDown:
    view.moveCursorVertical(1)
    true
  of keyHome:
    let previousCursor = view.cursorTextIndex()
    view.xCursorColumn = 0
    view.invalidateCursorDrawing()
    view.postCursorSelectionChanged(previousCursor)
    true
  of keyEnd:
    let previousCursor = view.cursorTextIndex()
    view.xCursorColumn = view.xLines[view.xCursorRow].len
    view.invalidateCursorDrawing()
    view.postCursorSelectionChanged(previousCursor)
    true
  of keyBackspace:
    discard view.deleteBackward()
    true
  of keyDelete:
    discard view.deleteForward()
    true
  of keyEnter:
    view.insertTextAtCursor("\n")
    true
  of keyTab:
    view.insertTextAtCursor("\t")
    true
  else:
    if event.modifiers - {kmShift} == {} and event.text.len > 0:
      view.insertTextAtCursor(event.text)
      true
    else:
      false

proc cellRect(
    view: MonoTextView,
    row, column: int,
    metrics: MonoTextMetrics,
    textInsets: EdgeInsets,
): nimkitTypes.Rect =
  rect(
    textInsets.left + column.float32 * metrics.cellWidth,
    textInsets.top + row.float32 * metrics.lineHeight,
    metrics.cellWidth,
    metrics.lineHeight,
  )

proc cursorRect(
    view: MonoTextView, metrics: MonoTextMetrics, textInsets: EdgeInsets
): nimkitTypes.Rect =
  result = view.cellRect(view.xCursorRow, view.xCursorColumn, metrics, textInsets)
  case view.xCursorStyle
  of mtcBlock:
    discard
  of mtcVertical:
    result.w = max(1.0'f32, metrics.cellWidth * 0.12'f32)
  of mtcUnderline:
    let height = max(1.0'f32, metrics.lineHeight * 0.12'f32)
    result.y += metrics.lineHeight - height
    result.h = height

proc selectedRange*(view: MonoTextView): TextRange =
  initTextRange(view.cursorTextIndex(), 0)

proc insertionPoint*(view: MonoTextView): int =
  view.cursorTextIndex()

proc characterRect*(view: MonoTextView, index: int): nimkitTypes.Rect =
  if index < 0 or index >= view.textLength():
    return rect(0, 0, 0, 0)
  let
    position = view.rowColumnForTextIndex(index)
    metrics = view.monoTextMetrics()
    style = view.monoTextStyle()
    textInsets = view.monoTextGridInsets(style)
  view.cellRect(position.row, position.column, metrics, textInsets)

proc selectionRects*(view: MonoTextView, range: TextRange): seq[nimkitTypes.Rect] =
  if range.length == 0:
    return
  let
    start = max(0, min(int(range.location), view.textLength()))
    stop = max(start, min(range.maxIndex, view.textLength()))
  var
    activeRow = -1
    activeRect = rect(0, 0, 0, 0)
  for index in start ..< stop:
    let
      position = view.rowColumnForTextIndex(index)
      rect = view.characterRect(index)
    if not rect.isEmpty:
      if position.row == activeRow:
        activeRect = activeRect.union(rect)
      else:
        if activeRow >= 0:
          result.add activeRect
        activeRow = position.row
        activeRect = rect
  if activeRow >= 0:
    result.add activeRect

proc textIndexAtPoint*(view: MonoTextView, point: nimkitTypes.Point): int =
  let position = view.rowColumnAtPoint(point)
  view.textIndexForRowColumn(position.row, position.column)

proc lineRange*(view: MonoTextView, line: int): TextRange =
  if line < 0 or line >= view.xLines.len:
    return initTextRange(0, 0)
  initTextRange(view.textIndexForRowColumn(line, 0), view.xLines[line].runeLength)

proc lineForIndex*(view: MonoTextView, index: int): int =
  view.rowColumnForTextIndex(index).row

proc lineBounds*(view: MonoTextView, line: int): nimkitTypes.Rect =
  if line < 0 or line >= view.xLines.len:
    return rect(0, 0, 0, 0)
  let
    metrics = view.monoTextMetrics()
    style = view.monoTextStyle()
    textInsets = view.monoTextGridInsets(style)
    width = max(view.xLines[line].len, 1).float32 * metrics.cellWidth
  rect(
    textInsets.left,
    textInsets.top + line.float32 * metrics.lineHeight,
    width,
    metrics.lineHeight,
  )

proc drawRunDecoration(
    context: DrawContext,
    run: MonoTextRowRun,
    row: int,
    metrics: MonoTextMetrics,
    textInsets: EdgeInsets,
    defaultTextColor: nimkitTypes.Color,
) =
  let
    firstCell = run.style
    baseForegroundColor = firstCell.foreground(defaultTextColor)
    foregroundColor =
      if mttFaint in firstCell.traits:
        color(
          baseForegroundColor.r,
          baseForegroundColor.g,
          baseForegroundColor.b,
          baseForegroundColor.a * 0.55'f32,
        )
      else:
        baseForegroundColor
    runRect = rect(
      textInsets.left + run.firstColumn.float32 * metrics.cellWidth,
      textInsets.top + row.float32 * metrics.lineHeight,
      (run.stopColumn - run.firstColumn).float32 * metrics.cellWidth,
      metrics.lineHeight,
    )

  let decorationColor =
    if firstCell.hasDecorationColor: firstCell.decorationColor else: foregroundColor
  let decorationHeight = max(1.0'f32, metrics.lineHeight * 0.055'f32)
  if mtdOverline in firstCell.decorations:
    discard context.addRectangle(
      rect(runRect.x, runRect.y, runRect.w, decorationHeight),
      fill(decorationColor.rgba),
    )
  if mtdStrikethrough in firstCell.decorations:
    discard context.addRectangle(
      rect(
        runRect.x,
        runRect.y + metrics.lineHeight * 0.52'f32,
        runRect.w,
        decorationHeight,
      ),
      fill(decorationColor.rgba),
    )
  if mtdUnderline in firstCell.decorations or mtdDoubleUnderline in firstCell.decorations:
    let underlineY = runRect.maxY - decorationHeight * 1.5'f32
    discard context.addRectangle(
      rect(runRect.x, underlineY, runRect.w, decorationHeight),
      fill(decorationColor.rgba),
    )
    if mtdDoubleUnderline in firstCell.decorations:
      discard context.addRectangle(
        rect(
          runRect.x,
          underlineY - decorationHeight * 2.0'f32,
          runRect.w,
          decorationHeight,
        ),
        fill(decorationColor.rgba),
      )

type MonoTextGlyphBatch = object
  color: nimkitTypes.Color
  bold, italic: bool
  glyphs: seq[(Rune, Vec2)]

proc buildMonoTextRow(
    line: MonoTextLine,
    font, italicFont: FigFont,
    firstColumn, lastColumn: int,
    cellWidth: float32,
    textColor: nimkitTypes.Color,
): MonoTextRowDrawing =
  # A row commonly alternates the same few colors (terminal animations in
  # particular). Batch those glyphs even when their cells are not adjacent.
  # Blank/hidden cells still paint backgrounds and decorations, but need no glyph.
  result.firstColumn = firstColumn
  result.stopColumn = lastColumn
  var batches: seq[MonoTextGlyphBatch]
  var column = firstColumn
  while column < lastColumn:
    let
      startColumn = column
      style = line.styleAt(column)
    inc column
    while column < lastColumn and style.sameRunStyle(line.styleAt(column), textColor):
      inc column
    # A terminal row often changes foreground every cell while its background
    # stays solid. Keep the fill independent of glyph and decoration boundaries.
    if style.hasBackgroundColor:
      if result.backgrounds.len > 0 and result.backgrounds[^1].stopColumn == startColumn and
          result.backgrounds[^1].color == style.backgroundColor:
        result.backgrounds[^1].stopColumn = column
      else:
        result.backgrounds.add (startColumn, column, style.backgroundColor)
    if style.decorations != {}:
      result.decorations.add MonoTextRowRun(
        firstColumn: startColumn, stopColumn: column, style: style
      )
    if mttHidden notin style.traits:
      var foregroundColor = style.foreground(textColor)
      if mttFaint in style.traits:
        foregroundColor.a *= 0.55'f32
      let
        bold = mttBold in style.traits
        italic = mttItalic in style.traits
      var batchIndex = -1
      for index, batch in batches:
        if batch.color == foregroundColor and batch.bold == bold and
            batch.italic == italic:
          batchIndex = index
          break
      for glyphColumn in startColumn ..< column:
        let rune = line.firstRune(glyphColumn)
        if rune != Rune(' '):
          if batchIndex < 0:
            batchIndex = batches.len
            batches.add MonoTextGlyphBatch(
              color: foregroundColor, bold: bold, italic: italic
            )
          batches[batchIndex].glyphs.add (
            rune, vec2((glyphColumn - firstColumn).float32 * cellWidth, 0.0'f32)
          )
  for batch in batches:
    let runFont = if batch.italic: italicFont else: font
    var layout =
      placeGlyphs(fs(runFont, fill(batch.color.rgba)), batch.glyphs, GlyphTopLeft)
    result.resources.addFonts(layout)
    result.glyphs.add (move layout, batch.bold)

proc drawMonoTextRow(
    context: DrawContext,
    drawing: MonoTextRowDrawing,
    row: int,
    metrics: MonoTextMetrics,
    textInsets: EdgeInsets,
    textColor: nimkitTypes.Color,
) =
  let y = textInsets.top + row.float32 * metrics.lineHeight
  for run in drawing.backgrounds:
    discard context.addRectangle(
      rect(
        textInsets.left + run.firstColumn.float32 * metrics.cellWidth,
        y,
        (run.stopColumn - run.firstColumn).float32 * metrics.cellWidth,
        metrics.lineHeight,
      ),
      fill(run.color.rgba),
    )
  let rowRect = rect(
    textInsets.left + drawing.firstColumn.float32 * metrics.cellWidth,
    y,
    (drawing.stopColumn - drawing.firstColumn).float32 * metrics.cellWidth,
    metrics.lineHeight,
  )
  for batch in drawing.glyphs:
    discard context.addText(rowRect, batch.layout)
    if batch.bold:
      var boldRect = rowRect
      boldRect.x += min(metrics.cellWidth * 0.06'f32, 0.75'f32)
      discard context.addText(boldRect, batch.layout)
  for run in drawing.decorations:
    context.drawRunDecoration(run, row, metrics, textInsets, textColor)

proc drawMonoTextSurface(
    view: MonoTextView, context: DrawContext, style: MonoTextStyle
) =
  if context.bounds().isEmpty:
    return
  let
    states = view.widgetStateSet()
    frame = context.renderRectFor(context.bounds())
    backgroundColor = view.backgroundColor()
    surfaceFill =
      if backgroundColor.a > 0.0'f32:
        fill(backgroundColor.rgba)
      else:
        style.box.fill
    chromeName = if backgroundColor.a > 0.0'f32: DefaultChromeName else: style.chrome
    chrome = chromeContext(chromeName, crPopupList, cpFace, surfaceFill, states)
    surfaceRoot = context.addRenderRectangle(
      frame,
      context.appearance.chromeFill(chrome),
      style.box.borderColor,
      style.box.borderWidth,
      style.box.cornerRadius,
      style.box.shadows,
      maskContent = true,
      cornerRadii = style.box.cornerRadii,
    )
  context.drawChromeExtras(
    chrome,
    initChromeExtras(
      surfaceRoot,
      frame,
      cornerRadius = style.box.cornerRadius,
      cornerRadii = style.box.cornerRadii,
    ),
  )
  if view.isFocusVisible() and view.focusRingType() != frtNone:
    context.addFocusRing(frame, style.box)

func monoTextRowRevision(
    row, firstColumn, lastColumn: int, lineRevision: uint64, appearanceHash: Hash
): uint64 =
  var value = appearanceHash !& hash(row)
  value = value !& hash(lineRevision)
  value = value !& hash(firstColumn)
  value = value !& hash(lastColumn)
  result = uint64(cast[uint](!$value))
  if result == 0:
    result = 1

proc drawMonoText(view: MonoTextView, context: DrawContext) =
  if view.xLines.len == 0:
    return
  let
    style = context.appearance.resolveMonoTextStyle(view.monoTextStyleContext())
    textInsets = view.monoTextGridInsets(style)
    textColor = view.resolvedTextColor(style)
    metrics = view.monoTextMetrics()
    font = view.monoFont()
    italicFont = view.monoFont(italic = true)
    glyphStyle = hash(
      (
        font,
        italicFont,
        metrics.cellWidth,
        figUiScale(),
        selectedTextBackend(),
        currentTextHintingRevision(),
        textColor.r,
        textColor.g,
        textColor.b,
        textColor.a,
      )
    )
    appearanceHash =
      hash((glyphStyle, metrics.lineHeight, textInsets.left, textInsets.top))
  if view.xRowDrawingStyle != glyphStyle:
    view.xRowDrawingStyle = glyphStyle
    view.xRowDrawings.clear()
  inc view.xRowDrawingGeneration

  let surfaceRevision = view.renderSlotRevision(MonoTextSurfaceRenderSlot)
  if context.beginRenderSlot(MonoTextSurfaceRenderSlot, surfaceRevision):
    view.drawMonoTextSurface(context, style)

  let viewportRevision = view.renderSlotRevision(MonoTextViewportRenderSlot)
  discard context.beginRenderSlot(MonoTextViewportRenderSlot, viewportRevision)
  let
    visible = context.visibleRect()
    rowStart = max(
      int(floor(max(visible.origin.y - textInsets.top, 0.0'f32) / metrics.lineHeight)),
      0,
    )
    rowStop = min(
      int(ceil(max(visible.maxY - textInsets.top, 0.0'f32) / metrics.lineHeight)),
      view.xLines.len,
    )
    colStart = max(
      int(floor(max(visible.origin.x - textInsets.left, 0.0'f32) / metrics.cellWidth)),
      0,
    )
    colStop = max(
      int(ceil(max(visible.maxX - textInsets.left, 0.0'f32) / metrics.cellWidth)),
      colStart,
    )

  for row in rowStart ..< rowStop:
    let
      slot = monoTextRowRenderSlotId(row)
      firstColumn = min(colStart, view.xLines[row].len)
      lastColumn = min(colStop, view.xLines[row].len)
      lineRevision = view.xLines[row].revision
    if context.beginRenderSlot(
      slot,
      monoTextRowRevision(row, firstColumn, lastColumn, lineRevision, appearanceHash),
    ):
      let drawing = addr view.xRowDrawings.mgetOrPut(lineRevision, MonoTextRowDrawing())
      if drawing[].lastDraw == 0 or drawing[].firstColumn != firstColumn or
          drawing[].stopColumn != lastColumn:
        drawing[] = buildMonoTextRow(
          view.xLines[row],
          font,
          italicFont,
          firstColumn,
          lastColumn,
          metrics.cellWidth,
          textColor,
        )
      context.drawMonoTextRow(drawing[], row, metrics, textInsets, textColor)
    view.xRowDrawings.withValue(lineRevision, drawing):
      drawing[].lastDraw = view.xRowDrawingGeneration

  # Row revisions follow their contents through grid shifts. Keep only the
  # drawn viewport's layouts so scrolling a long grid doesn't grow the cache.
  var expired: seq[uint64]
  for revision, drawing in view.xRowDrawings.pairs:
    if drawing.lastDraw != view.xRowDrawingGeneration:
      expired.add revision
  for revision in expired:
    view.xRowDrawings.del(revision)

proc drawMonoTextCursor(view: MonoTextView, context: DrawContext) =
  let revision = view.renderSlotRevision(MonoTextCursorRenderSlot)
  if not context.beginRenderSlot(MonoTextCursorRenderSlot, revision, rspAfterSubviews):
    return
  if view.xCursorVisible and view.isFocused():
    let
      style = context.appearance.resolveMonoTextStyle(view.monoTextStyleContext())
      textInsets = view.monoTextGridInsets(style)
      cursorColor = view.resolvedCursorColor(style)
      metrics = view.monoTextMetrics()
    discard
      context.addRectangle(view.cursorRect(metrics, textInsets), fill(cursorColor.rgba))

proc monoTextIntrinsicSize(view: MonoTextView): IntrinsicSize =
  let
    style = view.monoTextStyle()
    textInsets = view.monoTextInsets(style)
    metrics = view.monoTextMetrics()
    contentSize = initSize(
      max(view.xMaxColumns, 1).float32 * metrics.cellWidth,
      max(view.xLines.len, 1).float32 * metrics.lineHeight,
    )
  initIntrinsicSize(
    max(style.minSize.width, textInsets.horizontal + contentSize.width),
    max(style.minSize.height, textInsets.vertical + contentSize.height),
  )

protocol DefaultMonoTextViewDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(view: View): bool =
    true

  method draw(view: MonoTextView, context: DrawContext) =
    view.drawMonoText(context)

  method drawOverlay(view: MonoTextView, context: DrawContext) =
    view.drawMonoTextCursor(context)

protocol DefaultMonoTextViewLayout of ViewLayoutProtocol:
  method layoutStyleContext(view: MonoTextView): StyleContext =
    view.monoTextStyleContext()

  method layoutIntrinsicContentSize(view: MonoTextView): IntrinsicSize =
    view.monoTextIntrinsicSize()

protocol DefaultMonoTextViewEvents of ResponderEventProtocol:
  method mouseDown(view: MonoTextView, event: MouseEvent): bool =
    if view.forwardRawEvent(view.makeRawEvent(mtreMouseDown, event)):
      return true
    if event.button == mbPrimary and view.xEditable:
      let owner = view.window()
      if owner of Window:
        discard Window(owner).makeFirstResponder(view)
      let pos = view.rowColumnAtPoint(event.location)
      view.setCursorPosition(pos.row, pos.column)
      return true
    false

  method mouseDragged(view: MonoTextView, event: MouseEvent): bool =
    view.forwardRawEvent(view.makeRawEvent(mtreMouseDragged, event))

  method mouseUp(view: MonoTextView, event: MouseEvent): bool =
    view.forwardRawEvent(view.makeRawEvent(mtreMouseUp, event))

  method scrollWheel(view: MonoTextView, event: ScrollEvent): bool =
    view.forwardRawEvent(view.makeRawEvent(event))

  method keyDown(view: MonoTextView, event: KeyEvent): bool =
    view.xSuppressNextTextInput = false
    if view.forwardRawEvent(view.makeRawEvent(mtreKeyDown, event)):
      view.xSuppressNextTextInput = true
      return true
    result = view.xEditable and view.handleEditorKey(event)
    if result and event.text.len > 0:
      view.xSuppressNextTextInput = true

  method flagsChanged(view: MonoTextView, event: KeyEvent): bool =
    view.forwardRawEvent(view.makeRawEvent(mtreFlagsChanged, event))

protocol DefaultMonoTextViewKeyEquivalents of ResponderCommandDispatchProtocol:
  method performKeyEquivalent(view: MonoTextView, event: KeyEvent): bool =
    if mtreKeyDown notin view.xCapturedRawEvents:
      return false
    view.xSuppressNextTextInput = false
    if view.forwardRawEvent(view.makeRawEvent(mtreKeyDown, event)):
      view.xSuppressNextTextInput = true
      return true
    false

protocol DefaultMonoTextViewInput of TextInputProtocol:
  method wantsSoftwareKeyboard(view: MonoTextView): bool =
    view.editable()

  method insertText(view: MonoTextView, text: string) =
    if view.xSuppressNextTextInput or mtreKeyDown in view.xCapturedRawEvents:
      view.xSuppressNextTextInput = false
      return
    if view.xEditable and text.len > 0:
      view.insertTextAtCursor(text)

protocol DefaultMonoTextViewAccessibility of AccessibilityProtocol:
  method accessibilityRole(view: MonoTextView): AccessibilityRole =
    if view.xEditable: arTextArea else: arStaticText

  method accessibilityValue(view: MonoTextView): string =
    view.stringValue()

  method accessibilityTraits(view: MonoTextView): AccessibilityTraits =
    result = view.xAccessibilityTraits
    if view.isFocused():
      result.incl atFocused
    if view.xEditable:
      result.incl atEditable
      result.incl atSelectable

  method isAccessibilityElement(view: MonoTextView): bool =
    true

  method accessibilityTextLength(view: MonoTextView): int =
    view.textLength()

  method accessibilitySelectedTextRange(view: MonoTextView): AccessibilityTextRange =
    view.selectedRange().toAccessibilityTextRange()

  method setAccessibilitySelectedTextRange(
      view: MonoTextView, range: AccessibilityTextRange
  ): bool =
    if not view.xEditable:
      return false
    let position = view.rowColumnForTextIndex(int(range.location) + int(range.length))
    view.setCursorPosition(position.row, position.column)
    true

  method accessibilityInsertionPoint(view: MonoTextView): int =
    view.insertionPoint()

  method setAccessibilityInsertionPoint(view: MonoTextView, index: int): bool =
    if not view.xEditable:
      return false
    let position = view.rowColumnForTextIndex(index)
    view.setCursorPosition(position.row, position.column)
    true

  method accessibilityBoundsForTextRange(
      view: MonoTextView, range: AccessibilityTextRange
  ): seq[nimkitTypes.Rect] =
    for rect in view.selectionRects(range.toTextRange()):
      result.add view.rectToWindow(rect)

  method accessibilityBoundsForCharacter(
      view: MonoTextView, index: int
  ): nimkitTypes.Rect =
    if index < 0 or index >= view.textLength():
      return rect(0, 0, 0, 0)
    view.rectToWindow(view.characterRect(index))

  method accessibilityCharacterIndexAtPoint(
      view: MonoTextView, point: nimkitTypes.Point
  ): int =
    view.textIndexAtPoint(view.pointFromWindow(point))

  method accessibilityLineRange(view: MonoTextView, line: int): AccessibilityTextRange =
    if line < 0 or line >= view.xLines.len:
      return initAccessibilityTextRange(0, 0)
    view.lineRange(line).toAccessibilityTextRange()

  method accessibilityLineForCharacter(view: MonoTextView, index: int): int =
    view.lineForIndex(index)

  method accessibilityBoundsForLine(view: MonoTextView, line: int): nimkitTypes.Rect =
    if line < 0 or line >= view.xLines.len:
      return rect(0, 0, 0, 0)
    view.rectToWindow(view.lineBounds(line))

proc initMonoTextViewFields*(
    view: MonoTextView, value = "", frame: nimkitTypes.Rect = AutoRect, editable = false
) =
  initViewFields(view, frame)
  view.xEditable = editable
  view.xCursorVisible = true
  view.xCursorStyle = mtcBlock
  view.xTabWidth = DefaultMonoTabWidth
  view.xPadding = -1.0'f32
  view.xFontName = ""
  view.xFontSize = defaultFontSize()
  view.xTextColor = color(0.0, 0.0, 0.0, 0.0)
  view.xCursorColor = color(0.0, 0.0, 0.0, 0.0)
  view.backgroundColor = color(0.0, 0.0, 0.0, 0.0)
  discard view.withProtocol(DefaultMonoTextViewDrawing)
  discard view.withProtocol(DefaultMonoTextViewLayout)
  discard view.withProtocol(DefaultMonoTextViewEvents)
  discard view.withProtocol(DefaultMonoTextViewKeyEquivalents)
  discard view.withProtocol(DefaultMonoTextViewInput)
  discard view.withProtocol(DefaultMonoTextViewAccessibility)
  view.focusable = editable
  view.stringValue = value
  view.applyInitialFrame(frame)

proc newMonoTextView*(
    value = "", frame: nimkitTypes.Rect = AutoRect, editable = false
): MonoTextView =
  result = MonoTextView()
  initMonoTextViewFields(result, value, frame, editable)

proc newMonoTextEditor*(value = "", frame: nimkitTypes.Rect = AutoRect): MonoTextView =
  newMonoTextView(value, frame, editable = true)

proc newMonoTextViewer*(value = "", frame: nimkitTypes.Rect = AutoRect): MonoTextView =
  newMonoTextView(value, frame, editable = false)
