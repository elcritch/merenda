## A reusable terminal-emulator view backed by Terminex.

import std/[math, monotimes, options, os, strutils, times, unicode]

import sigils/core
import terminex/[compactscrollback, terminput, termscreen, termsessions]

import ../app/[animations, pasteboards]
import ../app/windows except performKeyEquivalent
import ../../foundation/[backrefs, urls]
import ../core/[events, selectors, types]
import ./terminaltrace
import ../../foundation/mainthreadwork
import ../responder/responders
from ../text/textviews import isInsertableText
from ../text/textruneutils import isSelectionWordRune
import ../text/monotextviews
import ../themes/contentthemepalettes
import ../view/views
import ./[terminalfilelinks, terminalpalettes, terminalsessions, terminalwatch]

import ./terminaloptions
export terminalfilelinks, terminaloptions, terminalpalettes, terminalsessions

const TerminalFrameInterval = initDuration(milliseconds = 8)

type
  TerminalSelection* = object
    anchor*, extent*: TerminexPosition

  TerminalMouseSelection = enum
    tmsCell
    tmsWord
    tmsParagraph

  TerminalLinkSpan = object
    row, firstColumn, lastColumn: int

  TerminalLink = object
    target: string
    fileLocation: TerminalFileLocation
    spans: seq[TerminalLinkSpan]

  TerminalLinkLine = object
    cells: TerminexLine
    positions: seq[TerminexPosition]
    hovered: int

  TerminalView* = ref object of MonoTextView
    ## An externally driven session feeds processOutput and owns its grid size.
    xInputWriter: proc(bytes: string): bool {.closure.}
    xViewportResized: proc(columns, rows: int) {.closure.}
    xSession: TerminalViewSession
    xPalette: TerminalPalette
    xSelection: TerminalSelection
    xSelectionOrigin: TerminexPosition
    xMouseSelectionAnchor: TerminalSelection
    xMouseSelection: TerminalMouseSelection
    xHasSelection: bool
    xSearchSelection: bool
    xSelecting: bool
    xScrollPosition: float32
    xLastScrollbackCount: int
    xLastScrollbackLinesAdded, xLastScrollbackResetCount: uint64
    xLastGeneration: uint64
    xRenderedStart, xRenderedRows, xRenderedColumns: int
    xCachedLineHeight, xCachedFontSize: float32
    xCachedFontName: string
    xLastTitle, xLastDirectory: string
    xWorkingDirectory: string
    xLastBellCount: uint64
    xExitNotified: bool
    xAllowsClipboardWrites: bool
    xAllowsLinkActivation: bool
    xOptionAsMeta: bool
    xSuppressOptionTextInput: bool
    xHasHoverPosition: bool
    xLinkModifierHeld: bool
    xHoverRow, xHoverColumn: int
    xHoveredLink: TerminalLink
    xLastInputError: string
    xHeartbeatStep: int64
    xTextBlinkVisible, xCursorBlinkVisible, xBlinkActive, xHasBlinkingText: bool
    xOutputWatch: TerminalOutputWatch
    xHeartbeat: Animation
    xOutputFrame: Animation
    xLastOutputFrame: MonoTime
    xReadScheduled, xOutputClosed: bool
    xOutputEpoch: uint64
    xPollingWindow: BackRef[Window]

protocol TerminalViewEvents:
  proc terminalTitleDidChange*(view: TerminalView, title: string) {.signal.}
  proc terminalDirectoryDidChange*(view: TerminalView, directory: string) {.signal.}
  proc terminalBellDidRing*(view: TerminalView) {.signal.}
  proc terminalProcessDidExit*(view: TerminalView, exitCode: int) {.signal.}
  proc terminalHyperlinkWasActivated*(view: TerminalView, link: string) {.signal.}
  proc terminalFileWasActivated*(
    view: TerminalView, location: TerminalFileLocation
  ) {.signal.}

func colorByte(value: int): float32 =
  clamp(value, 0, 255).float32 / 255.0'f32

func indexedColor(palette: TerminalPalette, index: uint8): Color =
  let value = index.int
  if value < 16:
    return palette.colors[value]
  if value < 232:
    let
      cube = value - 16
      red = cube div 36
      green = (cube div 6) mod 6
      blue = cube mod 6
    func component(level: int): int =
      if level == 0:
        0
      else:
        55 + level * 40
    return color(
      component(red).colorByte(),
      component(green).colorByte(),
      component(blue).colorByte(),
      1.0,
    )
  let gray = 8 + (value - 232) * 10
  color(gray.colorByte(), gray.colorByte(), gray.colorByte(), 1.0)

func resolvedColor(
    palette: TerminalPalette, value: TerminexColor, fallback: Color
): Color =
  case value.kind
  of tckDefault:
    fallback
  of tckIndexed:
    palette.indexedColor(value.index)
  of tckRgb:
    color(
      value.red.int.colorByte(),
      value.green.int.colorByte(),
      value.blue.int.colorByte(),
      1.0,
    )

func positionLess(left, right: TerminexPosition): bool =
  left.row < right.row or (left.row == right.row and left.column < right.column)

func orderedSelection(
    selection: TerminalSelection
): tuple[first, last: TerminexPosition] =
  if selection.extent.positionLess(selection.anchor):
    (selection.extent, selection.anchor)
  else:
    (selection.anchor, selection.extent)

func contains(selection: TerminalSelection, row, column: int): bool =
  let
    bounds = selection.orderedSelection()
    position = initTerminalPosition(row, column)
  not position.positionLess(bounds.first) and position.positionLess(bounds.last)

func terminalCellToMonoTextStyle*(
    cell: TerminexCell, palette: TerminalPalette, selected = false, blinkVisible = true
): MonoTextCellStyle =
  ## Resolve a terminal cell's visual style without retaining its text.
  var
    foreground = palette.resolvedColor(cell.style.foreground, palette.foreground)
    background = palette.resolvedColor(cell.style.background, palette.background)
    traits: set[MonoTextTrait]
    decorations: set[MonoTextDecoration]
  if taInverse in cell.style.attributes:
    swap foreground, background
  if taBold in cell.style.attributes:
    traits.incl mttBold
  if taFaint in cell.style.attributes:
    traits.incl mttFaint
  if taItalic in cell.style.attributes:
    traits.incl mttItalic
  if taHidden in cell.style.attributes or
      (taBlink in cell.style.attributes and not blinkVisible):
    traits.incl mttHidden
  if taUnderline in cell.style.attributes:
    decorations.incl mtdUnderline
  if taDoubleUnderline in cell.style.attributes:
    decorations.incl mtdDoubleUnderline
  if taStrikethrough in cell.style.attributes:
    decorations.incl mtdStrikethrough
  if taOverline in cell.style.attributes:
    decorations.incl mtdOverline
  let decorationColor = palette.resolvedColor(cell.style.underlineColor, foreground)
  MonoTextCellStyle(
    foregroundColor: foreground,
    backgroundColor: if selected: palette.selection else: background,
    hasForegroundColor: true,
    hasBackgroundColor: true,
    traits: traits,
    decorations: decorations,
    decorationColor: decorationColor,
    hasDecorationColor: cell.style.underlineColor.kind != tckDefault,
  )

func terminalCellToMonoTextCell*(
    cell: TerminexCell, palette: TerminalPalette, selected = false, blinkVisible = true
): MonoTextCell =
  let style = cell.terminalCellToMonoTextStyle(palette, selected, blinkVisible)
  initMonoTextCell(
    if cell.continuation or cell.text.len == 0: " " else: cell.text,
    style.foregroundColor,
    style.backgroundColor,
    style.hasForegroundColor,
    style.hasBackgroundColor,
    style.traits,
    style.decorations,
    style.decorationColor,
    style.hasDecorationColor,
  )

static:
  doAssert ord(keyF15) - ord(keyA) == ord(tkF15) - ord(tkA)
  doAssert ord(keyBackspace) - ord(keyLeftBracket) ==
    ord(tkBackspace) - ord(tkLeftBracket)
  doAssert ord(keyDivide) - ord(keySlash) == ord(tkDivide) - ord(tkSlash)

func toTerminexKey(key: Key): TerminexKey =
  case key
  of keyA .. keyF15:
    TerminexKey(ord(tkA) + ord(key) - ord(keyA))
  of keyLeftBracket .. keyBackspace:
    TerminexKey(ord(tkLeftBracket) + ord(key) - ord(keyLeftBracket))
  of keySlash .. keyDivide:
    TerminexKey(ord(tkSlash) + ord(key) - ord(keySlash))
  else:
    tkUnknown

func toTerminexModifiers(modifiers: set[KeyModifier]): set[TerminexModifier] =
  if kmShift in modifiers:
    result.incl tmShift
  if kmControl in modifiers:
    result.incl tmControl
  if kmOption in modifiers:
    result.incl tmAlt
  if kmCommand in modifiers:
    result.incl tmSuper

func toTerminexKeyEvent(event: KeyEvent): TerminexKeyEvent =
  TerminexKeyEvent(
    key: event.key.toTerminexKey(),
    text: event.text,
    modifiers: event.modifiers.toTerminexModifiers(),
  )

func isPrintableTerminalKey(key: Key): bool =
  key in keyA .. keyEqual or key in keyLeftBracket .. keySpace or
    key in keySlash .. keyBackslash or key in keyNumpad0 .. keyDivide

func terminalKeyInput*(
    event: KeyEvent, modes: TerminexModes, optionAsMeta = true
): string =
  ## Translate a NimKit key event into xterm-compatible input bytes.
  terminput.terminalKeyInput(event.toTerminexKeyEvent(), modes, optionAsMeta)

func terminalShortcutModifiers*(): set[KeyModifier] =
  ## Modifiers for terminal-local clipboard and scrollback shortcuts.
  ##
  ## Ctrl is terminal input on Linux and Windows, so use Ctrl-Shift there.
  when defined(macosx) or defined(macos):
    {kmCommand}
  else:
    {kmControl, kmShift}

func terminalLinkModifiers*(): set[KeyModifier] =
  ## Modifier that reveals and activates links in a terminal.
  when defined(macosx) or defined(macos):
    {kmCommand}
  else:
    {kmControl}

func hasTerminalLinkModifier(modifiers: set[KeyModifier]): bool =
  terminalLinkModifiers() <= modifiers

func toTerminexMouseButton(button: MouseButton): TerminexMouseButton =
  case button
  of mbPrimary: tmbPrimary
  of mbOther: tmbMiddle
  of mbSecondary: tmbSecondary

func encodeMouseInput(
    session: TerminalViewSession,
    row, column: int,
    button: TerminexMouseButton,
    release, motion: bool,
    modifiers: set[KeyModifier],
): string =
  let info = session.screenInfo()
  terminput.encodeTerminalMouseInput(
    info.modes,
    info.columns,
    info.rows,
    row,
    column,
    button,
    modifiers.toTerminexModifiers(),
    release,
    motion,
  )

func inputWriter*(view: TerminalView): proc(bytes: string): bool {.closure.} =
  view.xInputWriter

proc `inputWriter=`*(
    view: TerminalView, writer: proc(bytes: string): bool {.closure.}
) =
  view.xInputWriter = writer

func viewportResized*(view: TerminalView): proc(columns, rows: int) {.closure.} =
  view.xViewportResized

proc `viewportResized=`*(
    view: TerminalView, handler: proc(columns, rows: int) {.closure.}
) =
  view.xViewportResized = handler

func session*(view: TerminalView): TerminalViewSession =
  view.xSession

proc syncTerminalScreen(view: TerminalView)
proc refreshHoveredLink(view: TerminalView): bool
proc startTerminalPolling(view: TerminalView)
proc stopTerminalPolling(view: TerminalView)
proc scheduleTerminalFrame(view: TerminalView)

proc `session=`*(view: TerminalView, session: TerminalViewSession) =
  registerTerminalWorkerShutdown()
  let next =
    if session.isNil:
      newTerminalViewSession()
    else:
      session
  if view.xSession == next:
    return
  view.stopTerminalPolling()
  view.xSession = next
  view.xLastGeneration = high(uint64)
  view.xLastScrollbackCount = next.screenInfo().scrollbackCount
  view.xLastScrollbackLinesAdded = next.screenInfo().scrollbackLinesAdded
  view.xLastScrollbackResetCount = next.screenInfo().scrollbackResetCount
  view.xExitNotified = false
  view.xScrollPosition = 0.0'f32
  view.xHasSelection = false
  view.syncTerminalScreen()
  view.startTerminalPolling()

func palette*(view: TerminalView): TerminalPalette =
  view.xPalette

proc `palette=`*(view: TerminalView, palette: TerminalPalette) =
  if view.xPalette == palette:
    return
  view.xPalette = palette
  view.textColor = palette.foreground
  view.cursorColor = palette.cursor
  view.backgroundColor = palette.background
  view.xLastGeneration = high(uint64)
  view.syncTerminalScreen()

proc `contentTheme=`*(view: TerminalView, theme: ContentTheme) =
  view.palette = theme.toTerminalPalette()

func allowsClipboardWrites*(view: TerminalView): bool =
  view.xAllowsClipboardWrites

proc `allowsClipboardWrites=`*(view: TerminalView, value: bool) =
  view.xAllowsClipboardWrites = value

func allowsLinkActivation*(view: TerminalView): bool =
  ## Whether modifier-hover and modifier-click reveal and activate terminal links.
  not view.isNil and view.xAllowsLinkActivation

proc `allowsLinkActivation=`*(view: TerminalView, value: bool) =
  ## Enable or disable modifier-hover and modifier-click terminal links.
  if view.isNil or view.xAllowsLinkActivation == value:
    return
  view.xAllowsLinkActivation = value
  if view.refreshHoveredLink():
    view.xLastGeneration = high(uint64)
    view.syncTerminalScreen()

func optionAsMeta*(view: TerminalView): bool =
  ## Whether Option/Alt prefixes terminal input with Escape (Meta).
  view.xOptionAsMeta

proc `optionAsMeta=`*(view: TerminalView, value: bool) =
  ## Configure Option/Alt to behave as the terminal Meta modifier.
  view.xOptionAsMeta = value
  if not value:
    view.xSuppressOptionTextInput = false

func lastInputError*(view: TerminalView): string =
  view.xLastInputError

func scrollPosition*(view: TerminalView): float32 =
  view.xScrollPosition

func hasSelection*(view: TerminalView): bool =
  view.xHasSelection

func selection*(view: TerminalView): TerminalSelection =
  view.xSelection

proc clearSelection*(view: TerminalView) =
  view.xSearchSelection = false
  if not view.xHasSelection:
    return
  view.xHasSelection = false
  view.xSelecting = false
  view.xLastGeneration = high(uint64)
  view.syncTerminalScreen()

proc clearScrollback*(view: TerminalView) =
  ## Remove saved history and return the viewport to the live screen.
  if view.isNil or view.xSession.isNil:
    return
  view.xSession.clearScrollback()
  view.xScrollPosition = 0.0'f32
  view.xLastScrollbackCount = 0
  view.xHasSelection = false
  view.xSelecting = false
  view.xLastGeneration = high(uint64)
  view.syncTerminalScreen()

proc writeTerminalInput(view: TerminalView, input: string, followOutput: bool): bool =
  if view.isNil or view.xSession.isNil or input.len == 0:
    return false
  try:
    if view.xInputWriter.isNil:
      view.xSession.write(input)
    elif not view.xInputWriter(input):
      view.xLastInputError = "Terminal transport declined input"
      return false
    view.xLastInputError.setLen(0)
    if followOutput:
      view.xScrollPosition = 0.0'f32
      view.clearSelection()
      view.syncTerminalScreen()
    true
  except TerminexSessionError as error:
    view.xLastInputError = error.msg
    false

proc sendInput*(view: TerminalView, input: string): bool {.discardable.} =
  view.writeTerminalInput(input, followOutput = true)

proc pasteText*(view: TerminalView, text: string): bool {.discardable.} =
  if text.len == 0:
    return false
  let input = terminput.terminalPasteInput(text, view.xSession.screenInfo().modes)
  view.sendInput(input)

proc selectionText*(view: TerminalView): string =
  if not view.xHasSelection:
    return
  let
    bounds = view.xSelection.orderedSelection()
    totalLineCount = view.xSession.screenInfo().totalLineCount
  var
    selectedLineCount = 0
    previousLineWrapped = false
  for row in bounds.first.row .. bounds.last.row:
    if row < 0 or row >= totalLineCount:
      continue
    let
      line = view.xSession.lineAtAbsolute(row)
      firstColumn = if row == bounds.first.row: bounds.first.column else: 0
      wrapWidth = view.xSession.lineWrapWidthAtAbsolute(row)
      wraps = row < bounds.last.row and wrapWidth >= 0
      lastColumn = (
        if row == bounds.last.row: bounds.last.column
        elif wraps: min(wrapWidth, line.len)
        else: line.len
      )
    var text = ""
    for column in clamp(firstColumn, 0, line.len) ..< clamp(lastColumn, 0, line.len):
      if not line[column].continuation:
        if line[column].text.len > 0:
          text.add line[column].text
        else:
          text.add ' '
    if not wraps:
      text = text.strip(leading = false, trailing = true, chars = {' '})
    if selectedLineCount > 0 and not previousLineWrapped:
      result.add '\n'
    result.add text
    inc selectedLineCount
    previousLineWrapped = wraps

proc viewportOffset(view: TerminalView): int =
  int(ceil(view.xScrollPosition.float64))

proc viewportStart(view: TerminalView): int =
  let info = view.xSession.screenInfo()
  max(info.totalLineCount - info.rows - view.viewportOffset(), 0)

proc selectTerminalRange*(
    view: TerminalView,
    selection: TerminalSelection,
    reveal = true,
    centered = false,
    searchHighlight = false,
) =
  ## Select an absolute range in the terminal buffer and optionally reveal it.
  ## Centering clamps at the history boundaries, keeping the latest output at
  ## the bottom when there are too few following lines to center the match.
  if view.isNil or view.xSession.isNil:
    return
  # Account for new output before assigning positions in the current history.
  view.syncTerminalScreen()
  let info = view.xSession.screenInfo()
  if info.totalLineCount <= 0:
    view.clearSelection()
    return
  let
    firstRow = clamp(selection.anchor.row, 0, info.totalLineCount - 1)
    lastRow = clamp(selection.extent.row, 0, info.totalLineCount - 1)
    firstColumn = clamp(selection.anchor.column, 0, info.columns)
    lastColumn = clamp(selection.extent.column, 0, info.columns)
    normalized = TerminalSelection(
      anchor: initTerminalPosition(firstRow, firstColumn),
      extent: initTerminalPosition(lastRow, lastColumn),
    )
  if normalized.anchor == normalized.extent:
    view.clearSelection()
  else:
    view.xSelection = normalized
    view.xHasSelection = true
    view.xSelecting = false
    view.xSearchSelection = searchHighlight
  if reveal:
    let
      bounds = normalized.orderedSelection()
      maximumStart = max(info.totalLineCount - info.rows, 0)
      currentStart = maximumStart - view.viewportOffset()
      targetRow = bounds.first.row
      nextStart =
        if centered:
          targetRow - info.rows div 2
        elif targetRow < currentStart:
          targetRow
        elif targetRow >= currentStart + info.rows:
          targetRow - info.rows + 1
        else:
          currentStart
    view.xScrollPosition =
      clamp(maximumStart - nextStart, 0, info.scrollbackCount).float32
  view.xLastGeneration = high(uint64)
  view.syncTerminalScreen()

func isTerminalLinkSeparator(cell: TerminexCell): bool =
  not cell.continuation and (cell.text.len == 0 or cell.text.strip().len == 0)

func terminalLinkText(line: TerminexLine, firstColumn, lastColumn: int): string =
  for column in firstColumn ..< lastColumn:
    if not line[column].continuation:
      result.add line[column].text

func contains(link: TerminalLink, row, column: int): bool =
  if link.target.len == 0:
    return false
  for span in link.spans:
    if span.row > row:
      break
    if span.row == row and column in span.firstColumn ..< span.lastColumn:
      return true

proc linkLine(
    view: TerminalView, row, column: int, includeExplicit = true
): TerminalLinkLine =
  ## Join soft-wrapped rows and retain their original cell coordinates.
  result.hovered = -1
  let
    session = view.xSession
    initial = session.lineAtAbsolute(row)
    target = (if includeExplicit: initial[column].style.hyperlink else: "")
  var
    first = row
    last = row
    current = initial
  while first > 0:
    let
      previous = session.lineAtAbsolute(first - 1)
      wraps = session.lineWrapWidthAtAbsolute(first - 1) >= 0
      explicitContinuation =
        target.len > 0 and previous.len > 0 and current.len > 0 and
        previous[^1].style.hyperlink == target and current[0].style.hyperlink == target
    if not wraps and not explicitContinuation:
      break
    dec first
    current = previous
  current = initial
  while last + 1 < session.screenInfo().totalLineCount:
    let
      next = session.lineAtAbsolute(last + 1)
      wraps = session.lineWrapWidthAtAbsolute(last) >= 0
      explicitContinuation =
        target.len > 0 and current.len > 0 and next.len > 0 and
        current[^1].style.hyperlink == target and next[0].style.hyperlink == target
    if not wraps and not explicitContinuation:
      break
    inc last
    current = next
  for lineIndex in first .. last:
    let
      cells = session.lineAtAbsolute(lineIndex)
      wrapWidth = session.lineWrapWidthAtAbsolute(lineIndex)
      limit = (
        if lineIndex < last and wrapWidth >= 0: min(wrapWidth, cells.len)
        else: cells.len
      )
    for index in 0 ..< limit:
      if lineIndex == row and index == column:
        result.hovered = result.cells.len
      result.cells.add cells[index]
      result.positions.add initTerminalPosition(lineIndex, index)

proc terminalLink(
    line: TerminalLinkLine,
    first, last: int,
    target: string,
    fileLocation = TerminalFileLocation(),
): TerminalLink =
  result.target = target
  result.fileLocation = fileLocation
  for index in first ..< last:
    let position = line.positions[index]
    if result.spans.len == 0 or result.spans[^1].row != position.row or
        result.spans[^1].lastColumn != position.column:
      result.spans.add TerminalLinkSpan(
        row: position.row, firstColumn: position.column, lastColumn: position.column + 1
      )
    else:
      inc result.spans[^1].lastColumn

proc terminalDiagnosticLink(
    line: TerminalLinkLine, workingDirectory: string
): TerminalLink =
  # A filename can contain spaces, so several starts may precede the same
  # location suffix. Bound synchronous filesystem probes on the pointer path.
  const
    MaxDiagnosticCells = 4096
    MaxDiagnosticCandidates = 64
  let
    column = line.hovered
    stop = min(line.cells.len, column + MaxDiagnosticCells)
  var candidates = 0
  for closing in column ..< stop:
    if line.cells[closing].text == ")":
      let earliest = max(0, closing + 1 - MaxDiagnosticCells)
      var opening = closing - 1
      while opening >= earliest and line.cells[opening].text.len == 1 and
          line.cells[opening].text[0] in {'0' .. '9', ',', ' ', '\t', '-', '+'}:
        dec opening
      if opening > earliest and line.cells[opening].text == "(":
        # Try nearby starts first and prefer the longest existing path for this
        # suffix, as with filenames that contain spaces.
        for first in countdown(min(column, opening - 1), earliest):
          if not line.cells[first].isTerminalLinkSeparator() and (
            first == 0 or line.cells[first - 1].isTerminalLinkSeparator() or
            line.cells[first - 1].text in ["(", "[", "{", "<", "\"", "'"]
          ):
            let
              target = line.cells.terminalLinkText(first, closing + 1)
              location = resolveTerminalFileLocation(target, workingDirectory)
            if location.isSome:
              result = line.terminalLink(first, closing + 1, target, location.get())
            inc candidates
            if candidates == MaxDiagnosticCandidates:
              return
        if result.target.len > 0:
          return

proc terminalLinkAt(view: TerminalView, row, column: int): TerminalLink =
  if view.isNil or view.xSession.isNil:
    return
  let info = view.xSession.screenInfo()
  if row notin 0 ..< info.totalLineCount:
    return
  let rowCells = view.xSession.lineAtAbsolute(row)
  if column notin 0 ..< rowCells.len:
    return
  let
    workingDirectory =
      if info.currentDirectory.len > 0:
        info.currentDirectory
      else:
        view.xWorkingDirectory
    line = view.linkLine(row, column)
    cells = line.cells
    index = line.hovered
  if index < 0:
    return

  let explicitTarget = cells[index].style.hyperlink
  if explicitTarget.len > 0:
    var
      first = index
      last = index + 1
    while first > 0 and cells[first - 1].style.hyperlink == explicitTarget:
      dec first
    while last < cells.len and cells[last].style.hyperlink == explicitTarget:
      inc last
    result = line.terminalLink(first, last, explicitTarget)
    let location = resolveTerminalFileLocation(explicitTarget, workingDirectory)
    if location.isSome:
      result.fileLocation = location.get()
    return
  let diagnostic = line.terminalDiagnosticLink(workingDirectory)
  if diagnostic.target.len > 0:
    return diagnostic
  if cells[index].isTerminalLinkSeparator():
    return

  var
    tokenFirst = index
    tokenLast = index + 1
  while tokenFirst > 0 and not cells[tokenFirst - 1].isTerminalLinkSeparator():
    dec tokenFirst
  while tokenLast < cells.len and not cells[tokenLast].isTerminalLinkSeparator():
    inc tokenLast
  const
    LeadingLinkPunctuation = {'(', '[', '{', '<', '"', '\''}
    TrailingLinkPunctuation =
      {'.', ',', ';', ':', '!', '?', ')', ']', '}', '>', '"', '\''}
  while tokenFirst < tokenLast and cells[tokenFirst].text.len == 1 and
      cells[tokenFirst].text[0] in LeadingLinkPunctuation:
    inc tokenFirst
  while tokenLast > tokenFirst and cells[tokenLast - 1].text.len == 1 and
      cells[tokenLast - 1].text[0] in TrailingLinkPunctuation:
    dec tokenLast
  if index notin tokenFirst ..< tokenLast:
    return
  let token = cells.terminalLinkText(tokenFirst, tokenLast)
  var offset = 0
  for first in tokenFirst .. index:
    let schemeLength =
      if token.continuesWith("http://", offset):
        7
      elif token.continuesWith("https://", offset):
        8
      else:
        0
    if schemeLength > 0:
      var authorityEnd = offset + schemeLength
      while authorityEnd < token.len and token[authorityEnd] notin {'/', '?', '#'}:
        inc authorityEnd
      if token[offset ..< authorityEnd].initUrl().isHttpUrl():
        return line.terminalLink(first, tokenLast, token[offset .. ^1])
    if not cells[first].continuation:
      offset += cells[first].text.len
  let location = resolveTerminalFileLocation(token, workingDirectory)
  if location.isSome:
    return line.terminalLink(tokenFirst, tokenLast, token, location.get())

proc refreshHoveredLink(view: TerminalView): bool =
  let next =
    if view.xAllowsLinkActivation and view.xHasHoverPosition and view.xLinkModifierHeld:
      view.terminalLinkAt(view.viewportStart() + view.xHoverRow, view.xHoverColumn)
    else:
      TerminalLink()
  if view.xHoveredLink == next:
    return
  view.xHoveredLink = next
  true

proc updateHoveredLink(
    view: TerminalView, row, column: int, modifiers: set[KeyModifier]
) =
  view.xHasHoverPosition = true
  view.xHoverRow = row
  view.xHoverColumn = column
  view.xLinkModifierHeld = modifiers.hasTerminalLinkModifier()
  if view.refreshHoveredLink():
    view.xLastGeneration = high(uint64)
    view.syncTerminalScreen()

proc clearHoveredLink(view: TerminalView) =
  view.xHasHoverPosition = false
  view.xLinkModifierHeld = false
  if view.refreshHoveredLink():
    view.xLastGeneration = high(uint64)
    view.syncTerminalScreen()

proc appendTerminalRow(
    view: TerminalView,
    line: TerminexLine,
    columns, absoluteRow: int,
    builder: var MonoTextRowBuilder,
) =
  for column in 0 ..< columns:
    let cell =
      if column < line.len:
        line[column]
      else:
        initTerminalCell()
    var style = terminalCellToMonoTextStyle(
      cell,
      view.xPalette,
      selected = view.xHasSelection and view.xSelection.contains(absoluteRow, column),
      blinkVisible = view.xTextBlinkVisible,
    )
    if view.xSearchSelection and view.xHasSelection and
        view.xSelection.contains(absoluteRow, column):
      style.backgroundColor = color(1.0, 0.82, 0.16, 1.0)
      style.foregroundColor = color(0.08, 0.08, 0.08, 1.0)
    if taBlink in cell.style.attributes:
      view.xHasBlinkingText = true
    if view.xHoveredLink.contains(absoluteRow, column):
      style.decorations.incl mtdUnderline
    builder.addCell(
      if cell.continuation or cell.text.len == 0: " " else: cell.text, style
    )

proc renderedGridDimensionsMatch(view: TerminalView, rows, columns: int): bool =
  if view.xRenderedRows != rows or view.xRenderedColumns != columns or
      view.lineCount() != rows:
    return false
  for row in 0 ..< rows:
    if view.columnCount(row) != columns:
      return false
  true

proc synchronizeTerminalGrid(view: TerminalView, snapshot: TerminalViewportSnapshot) =
  let
    info = snapshot.info
    start = snapshot.start
    rows = info.rows
    columns = info.columns
    rowOffset = start - view.xRenderedStart
    dimensionsMatch = view.renderedGridDimensionsMatch(rows, columns)
    unchangedGeneration = view.xLastGeneration == info.generation
  if dimensionsMatch and unchangedGeneration and rowOffset != 0 and abs(rowOffset) < rows:
    let
      replacementCount = abs(rowOffset)
      firstReplacementRow =
        if rowOffset > 0:
          start + rows - replacementCount
        else:
          start
    let provider: MonoTextRowProvider = proc(
        row: int, builder: var MonoTextRowBuilder
    ) =
      let absoluteRow = firstReplacementRow + row
      view.appendTerminalRow(
        view.xSession.lineAtAbsolute(absoluteRow), columns, absoluteRow, builder
      )
    view.scrollGridRows(rowOffset, provider)
  elif not dimensionsMatch or not unchangedGeneration or rowOffset != 0:
    view.xHasBlinkingText = false
    let provider: MonoTextRowProvider = proc(
        row: int, builder: var MonoTextRowBuilder
    ) =
      let absoluteRow = start + row
      view.appendTerminalRow(
        view.xSession.lineAtAbsolute(absoluteRow), columns, absoluteRow, builder
      )
    view.replaceGrid(
      rows, columns, provider, rowOffset = if dimensionsMatch: rowOffset else: 0
    )
  view.xRenderedStart = start
  view.xRenderedRows = rows
  view.xRenderedColumns = columns

proc terminalLineHeight(view: TerminalView): float32 =
  let
    fontName = view.fontName()
    fontSize = view.fontSize()
  if view.xCachedLineHeight <= 0.0'f32 or view.xCachedFontName != fontName or
      view.xCachedFontSize != fontSize:
    view.xCachedLineHeight = view.monoTextMetrics().lineHeight
    view.xCachedFontName = fontName
    view.xCachedFontSize = fontSize
  view.xCachedLineHeight

proc syncTerminalScreen(view: TerminalView) =
  if view.isNil or view.xSession.isNil:
    return
  recordTerminalTrace("grid-start", cast[uint64](view))
  defer:
    recordTerminalTrace("grid-end", cast[uint64](view))
  let
    snapshot = view.xSession.viewportSnapshot(
      view.xScrollPosition,
      view.xLastScrollbackLinesAdded,
      view.xLastScrollbackResetCount,
      includeLines = false,
    )
    info = snapshot.info
    nextScrollbackCount = info.scrollbackCount
  recordTerminalTrace("grid-snapshot", snapshot.workerToken, snapshot.readSerial)
  let added = info.scrollbackLinesAdded - view.xLastScrollbackLinesAdded
  if info.scrollbackResetCount != view.xLastScrollbackResetCount:
    view.xScrollPosition = 0.0'f32
    view.xHasSelection = false
    view.xSelecting = false
  else:
    if view.xScrollPosition > 0.0'f32:
      view.xScrollPosition =
        min(view.xScrollPosition + added.float32, nextScrollbackCount.float32)
    let evicted = max(added.int - (nextScrollbackCount - view.xLastScrollbackCount), 0)
    if view.xHasSelection and evicted > 0:
      if min(view.xSelection.anchor.row, view.xSelection.extent.row) < evicted:
        view.xHasSelection = false
        view.xSelecting = false
      else:
        view.xSelection.anchor.row -= evicted
        view.xSelection.extent.row -= evicted
        view.xSelectionOrigin.row = max(view.xSelectionOrigin.row - evicted, 0)
  view.xLastScrollbackLinesAdded = info.scrollbackLinesAdded
  view.xLastScrollbackResetCount = info.scrollbackResetCount
  view.xLastScrollbackCount = nextScrollbackCount
  view.xScrollPosition = snapshot.scrollPosition
  if view.refreshHoveredLink():
    view.xLastGeneration = high(uint64)

  let
    offset = view.viewportOffset().float32
    cursor = info.cursor
  view.synchronizeTerminalGrid(snapshot)
  view.gridOffset =
    initPoint(0.0'f32, -(offset - view.xScrollPosition) * view.terminalLineHeight())
  if view.cursorRow() != cursor.position.row or
      view.cursorColumn() != cursor.position.column:
    view.setCursorPosition(cursor.position.row, cursor.position.column)
  view.cursorVisible =
    view.xScrollPosition == 0.0'f32 and cursor.visible and
    (not cursor.blinking or not view.xBlinkActive or view.xCursorBlinkVisible)
  view.cursorStyle =
    case cursor.shape
    of tcsBlock: mtcBlock
    of tcsBar: mtcVertical
    of tcsUnderline: mtcUnderline
  view.xLastGeneration = info.generation

proc synchronizeMetadata(view: TerminalView) =
  let info = view.xSession.screenInfo()
  if info.title != view.xLastTitle:
    view.xLastTitle = info.title
    emit view.terminalTitleDidChange(info.title)
  if info.currentDirectory != view.xLastDirectory:
    view.xLastDirectory = info.currentDirectory
    emit view.terminalDirectoryDidChange(info.currentDirectory)
  if info.bellCount != view.xLastBellCount:
    view.xLastBellCount = info.bellCount
    emit view.terminalBellDidRing()
  if view.xAllowsClipboardWrites and info.clipboardRequestPending:
    let text = view.xSession.takeClipboardRequest()
    discard generalPasteboard().replaceWithPlainText(text)

proc pollTerminal(view: TerminalView, synchronize = true): TerminexPollResult =
  if view.isNil or view.xSession.isNil:
    return
  recordTerminalTrace("poll-start", cast[uint64](view))
  let
    session = view.xSession
    epoch = view.xOutputEpoch
  result = session.poll()
  view.xOutputClosed = result.outputClosed
  recordTerminalTrace("poll-end", cast[uint64](view), result.bytesRead.uint64)
  let generation = view.xSession.screenInfo().generation
  if result.bytesRead > 0 or result.screenChanged or view.xLastGeneration != generation:
    if synchronize or result.processExited:
      view.syncTerminalScreen()
    else:
      view.scheduleTerminalFrame()
  view.synchronizeMetadata()
  if view.xSession != session or view.xOutputEpoch != epoch:
    return
  if result.processExited and not view.xExitNotified:
    view.xExitNotified = true
    view.stopTerminalPolling()
    emit view.terminalProcessDidExit(session.exitCode())

proc poll*(view: TerminalView): TerminexPollResult =
  ## Consume available worker snapshots and synchronize the rendered grid.
  ## This does not wait for queued commands or PTY reads.
  view.pollTerminal()

proc resizeToFit*(view: TerminalView) =
  if view.isNil or view.xSession.isNil:
    return
  let
    metrics = view.monoTextMetrics()
    bounds = view.bounds()
    availableWidth = max(bounds.w - view.padding() * 2.0'f32, metrics.cellWidth)
    availableHeight = max(bounds.h - view.padding() * 2.0'f32, metrics.lineHeight)
    columns = max(int(floor(availableWidth / metrics.cellWidth)), 1)
    rows = max(int(floor(availableHeight / metrics.lineHeight)), 1)
    info = view.xSession.screenInfo()
  if not view.xViewportResized.isNil:
    view.xViewportResized(columns, rows)
  elif columns != info.columns or rows != info.rows:
    view.xSession.resize(columns, rows)
    view.xLastGeneration = high(uint64)
    view.syncTerminalScreen()

proc start*(view: TerminalView, options = initTerminalSpawnOptions()) =
  view.xSession.start(options)
  view.xWorkingDirectory =
    if options.workingDirectory.len > 0:
      absolutePath(options.workingDirectory)
    else:
      getCurrentDir()
  view.stopTerminalPolling()
  view.xExitNotified = false
  view.xLastInputError.setLen(0)
  view.startTerminalPolling()

proc close*(view: TerminalView) =
  if view.isNil:
    return
  view.stopTerminalPolling()
  if not view.xSession.isNil:
    view.xSession.close()

proc absolutePosition(view: TerminalView, row, column: int): TerminexPosition =
  let info = view.xSession.screenInfo()
  initTerminalPosition(
    clamp(view.viewportStart() + row, 0, info.totalLineCount - 1),
    clamp(column, 0, info.columns),
  )

func isWordCell(cells: TerminexLine, index: int): bool =
  var first = index
  while first > 0 and cells[first].continuation:
    dec first
  for rune in cells[first].text.runes:
    return rune.isSelectionWordRune

proc selectWord(view: TerminalView, position: TerminexPosition): bool =
  let row = view.xSession.lineAtAbsolute(position.row)
  if row.len == 0:
    return false
  let line = view.linkLine(position.row, clamp(position.column, 0, row.high), false)
  if line.hovered < 0:
    return false
  var
    first = line.hovered
    last = first + 1
  let word = line.cells.isWordCell(first)
  while first > 0 and line.cells.isWordCell(first - 1) == word:
    dec first
  while last < line.cells.len and line.cells.isWordCell(last) == word:
    inc last
  let finalCell = line.positions[last - 1]
  view.xSelection = TerminalSelection(
    anchor: line.positions[first],
    extent: initTerminalPosition(finalCell.row, finalCell.column + 1),
  )
  view.xHasSelection = true
  true

proc selectParagraph(view: TerminalView, position: TerminexPosition): bool =
  let row = view.xSession.lineAtAbsolute(position.row)
  if row.len == 0:
    return false
  let line = view.linkLine(position.row, clamp(position.column, 0, row.high), false)
  if line.positions.len == 0:
    return false
  let finalCell = line.positions[^1]
  view.xSelection = TerminalSelection(
    anchor: line.positions[0],
    extent: initTerminalPosition(finalCell.row, finalCell.column + 1),
  )
  view.xHasSelection = true
  true

proc handleLocalMouse(view: TerminalView, event: MonoTextRawEvent): bool =
  let mouse = event.mouseEvent
  case event.kind
  of mtreMouseDown:
    if mouse.button != mbPrimary:
      return false
    view.xSearchSelection = false
    let owner = view.window()
    if owner of Window:
      discard Window(owner).makeFirstResponder(view, focusVisible = false)
    let position = view.absolutePosition(event.row, event.column)
    if view.xAllowsLinkActivation and mouse.modifiers.hasTerminalLinkModifier():
      let link = view.terminalLinkAt(position.row, position.column)
      if link.target.len > 0:
        if link.fileLocation.path.len > 0:
          emit view.terminalFileWasActivated(link.fileLocation)
        else:
          emit view.terminalHyperlinkWasActivated(link.target)
        return true
    if mouse.clickCount >= 3:
      view.xMouseSelection = tmsParagraph
      view.xSelecting = view.selectParagraph(position)
      view.xMouseSelectionAnchor = view.xSelection
    elif mouse.clickCount == 2:
      view.xMouseSelection = tmsWord
      view.xSelecting = view.selectWord(position)
      view.xMouseSelectionAnchor = view.xSelection
    else:
      view.xMouseSelection = tmsCell
      view.xSelectionOrigin = position
      view.xSelection = TerminalSelection(
        anchor: position,
        extent: initTerminalPosition(position.row, position.column + 1),
      )
      view.xHasSelection = false
      view.xSelecting = true
    view.xLastGeneration = high(uint64)
    view.syncTerminalScreen()
    true
  of mtreMouseDragged:
    if mouse.button != mbPrimary or not view.xSelecting:
      return false
    let position = view.absolutePosition(event.row, event.column)
    if view.xMouseSelection == tmsCell:
      if position.positionLess(view.xSelectionOrigin):
        view.xSelection = TerminalSelection(
          anchor: initTerminalPosition(
            view.xSelectionOrigin.row, view.xSelectionOrigin.column + 1
          ),
          extent: position,
        )
      else:
        view.xSelection = TerminalSelection(
          anchor: view.xSelectionOrigin,
          extent: initTerminalPosition(position.row, position.column + 1),
        )
    else:
      let selected =
        if view.xMouseSelection == tmsWord:
          view.selectWord(position)
        else:
          view.selectParagraph(position)
      if not selected:
        return false
      let
        anchor = view.xMouseSelectionAnchor.orderedSelection()
        target = view.xSelection.orderedSelection()
      if target.first.positionLess(anchor.first):
        view.xSelection = TerminalSelection(anchor: anchor.last, extent: target.first)
      else:
        view.xSelection = TerminalSelection(
          anchor: anchor.first,
          extent:
            (if anchor.last.positionLess(target.last): target.last else: anchor.last),
        )
    view.xHasSelection = true
    view.xLastGeneration = high(uint64)
    view.syncTerminalScreen()
    true
  of mtreMouseUp:
    if mouse.button != mbPrimary:
      return false
    view.xSelecting = false
    true
  else:
    false

proc mouseTrackingAccepts(modes: TerminexModes, kind: MonoTextRawEventKind): bool =
  case kind
  of mtreMouseDown:
    terminput.mouseTrackingAccepts(modes, tmekPress)
  of mtreMouseDragged:
    terminput.mouseTrackingAccepts(modes, tmekMotion)
  of mtreMouseUp:
    terminput.mouseTrackingAccepts(modes, tmekRelease)
  else:
    false

proc handleTrackedMouse(view: TerminalView, event: MonoTextRawEvent): bool =
  if view.xScrollPosition > 0.0'f32:
    return false
  let position = view.absolutePosition(event.row, event.column)
  if kmShift in event.mouseEvent.modifiers or (
    view.xAllowsLinkActivation and event.mouseEvent.modifiers.hasTerminalLinkModifier() and
    view.terminalLinkAt(position.row, position.column).target.len > 0
  ) or not view.xSession.screenInfo().modes.mouseTrackingAccepts(event.kind):
    return false
  let input = view.xSession.encodeMouseInput(
    event.row,
    event.column,
    event.mouseEvent.button.toTerminexMouseButton(),
    release = event.kind == mtreMouseUp,
    motion = event.kind == mtreMouseDragged,
    modifiers = event.mouseEvent.modifiers,
  )
  view.sendInput(input)

proc scrollLocally(view: TerminalView, event: ScrollEvent): bool =
  if event.deltaY == 0.0'f32:
    return false
  let maxScroll = view.xSession.screenInfo().scrollbackCount.float32
  view.xScrollPosition = clamp(view.xScrollPosition + event.deltaY, 0.0'f32, maxScroll)
  view.syncTerminalScreen()
  true

func shouldScrollLocally(
    view: TerminalView, event: ScrollEvent, screenInfo: TerminexScreenInfo
): bool =
  ## Keep terminal history reachable after a TUI enables mouse reporting.
  ## Applications still receive wheel input when no local history exists.
  kmShift in event.modifiers or screenInfo.scrollbackCount > 0 or
    view.xScrollPosition > 0.0'f32

proc handleTerminalShortcut(view: TerminalView, event: KeyEvent): bool =
  if event.modifiers != terminalShortcutModifiers():
    return false
  case event.key
  of keyK:
    view.clearScrollback()
    true
  of keyA:
    view.sendLocalIfHandled(selectAll(), ActionArgs(sender: DynamicAgent(view)))
  of keyC:
    view.sendLocalIfHandled(copy(), ActionArgs(sender: DynamicAgent(view)))
  of keyX:
    view.sendLocalIfHandled(cut(), ActionArgs(sender: DynamicAgent(view)))
  of keyV:
    view.sendLocalIfHandled(paste(), ActionArgs(sender: DynamicAgent(view)))
  else:
    false

proc sendTerminalKeyInput*(view: TerminalView, event: KeyEvent): bool =
  ## Encode and send a physical key without executing local terminal shortcuts.
  view.xSuppressOptionTextInput = false
  let input =
    terminalKeyInput(event, view.xSession.screenInfo().modes, view.xOptionAsMeta)
  if input.len == 0:
    return false
  if view.xOptionAsMeta and kmOption in event.modifiers and
      event.key.isPrintableTerminalKey():
    view.xSuppressOptionTextInput = true
  view.sendInput(input)

proc handleTerminalKeyDown(view: TerminalView, event: KeyEvent): bool =
  view.xSuppressOptionTextInput = false
  if view.handleTerminalShortcut(event):
    return true
  if event.key == keyL and event.modifiers == {kmControl}:
    view.clearScrollback()
    discard view.sendInput("\x0c")
    return true
  view.sendTerminalKeyInput(event)

proc performTerminalKeyEquivalent*(view: TerminalView, event: KeyEvent): bool =
  ## Handle a terminal-local shortcut or translate the key into terminal input.
  ## Leave keys offered through a focused child control to that control.
  let owner = view.window()
  if owner of Window:
    let target = Window(owner).firstResponder()
    if not target.isNil and target != Responder(view):
      return
  view.handleTerminalKeyDown(event)

proc handleTerminalRawEvent*(
    receiver: MonoTextView, event: MonoTextRawEvent
): bool {.nimcall.} =
  ## Apply the default raw input action for a TerminalView receiver.
  let view = TerminalView(receiver)
  case event.kind
  of mtreMouseDown, mtreMouseDragged, mtreMouseUp:
    if view.handleTrackedMouse(event):
      return true
    view.handleLocalMouse(event)
  of mtreScrollWheel:
    if event.scrollEvent.deltaY == 0.0'f32:
      return false
    let screenInfo = view.xSession.screenInfo()
    if view.shouldScrollLocally(event.scrollEvent, screenInfo):
      return view.scrollLocally(event.scrollEvent)
    if screenInfo.modes.mouseTracking != tmtNone:
      let button = if event.scrollEvent.deltaY > 0.0'f32: tmbWheelUp else: tmbWheelDown
      return view.sendInput(
        view.xSession.encodeMouseInput(
          event.row,
          event.column,
          button,
          release = false,
          motion = false,
          modifiers = event.scrollEvent.modifiers,
        )
      )
    if screenInfo.alternateScreen and screenInfo.modes.alternateScroll and
        screenInfo.modes.mouseTracking == tmtNone:
      let key = if event.scrollEvent.deltaY > 0.0'f32: keyArrowUp else: keyArrowDown
      return view.sendInput(
        terminalKeyInput(
          KeyEvent(key: key, keyCode: key.ord), screenInfo.modes, view.xOptionAsMeta
        )
      )
    view.scrollLocally(event.scrollEvent)
  of mtreKeyDown:
    view.handleTerminalKeyDown(event.keyEvent)
  of mtreFlagsChanged:
    view.xLinkModifierHeld = event.keyEvent.modifiers.hasTerminalLinkModifier()
    if view.refreshHoveredLink():
      view.xLastGeneration = high(uint64)
      view.syncTerminalScreen()
    true

proc terminalOutputFrameDue(view: TerminalView) {.slot.} =
  # The scheduler removes the completed animation after this slot returns.
  view.xOutputFrame = nil
  if not view.xPollingWindow.isNil and not view.xSession.isNil:
    view.xLastOutputFrame = getMonoTime()
    view.syncTerminalScreen()

proc scheduleTerminalFrame(view: TerminalView) =
  let owner = view.xPollingWindow.target
  if owner.isNil or not view.xOutputFrame.isNil:
    return
  let
    now = getMonoTime()
    interval = min(TerminalFrameInterval, owner.animationScheduler().frameInterval)
    delay = max(initDuration(), view.xLastOutputFrame + interval - now)
  # The first output after idle is immediate. During a burst one fixed deadline
  # follows the window's configured cadence without postponing the final update.
  view.xOutputFrame = newAnimation(duration = delay)
  view.xOutputFrame.cadence = eventCadence()
  view.xOutputFrame.connect(finished, view, terminalOutputFrameDue)
  discard owner.startAnimation(view.xOutputFrame)

proc readTerminalOutput(view: TerminalView): bool =
  let
    owner = view.xPollingWindow.target
    session = view.xSession
    epoch = view.xOutputEpoch
  if owner.isNil or session.isNil:
    return
  discard view.pollTerminal(synchronize = false)
  # Metadata and process-exit callbacks may close, detach, or replace the view.
  if view.xOutputEpoch != epoch or view.xPollingWindow.target != owner or
      view.xSession != session:
    return
  if not session.running() and view.xInputWriter.isNil:
    # Callers may close the session directly while its view remains attached.
    view.stopTerminalPolling()
    return
  view.xReadScheduled = false

proc scheduleTerminalRead(view: TerminalView) =
  if view.xPollingWindow.isNil or view.xReadScheduled:
    return
  view.xReadScheduled = true
  var weakView: BackRef[TerminalView]
  weakView.target = view
  let epoch = view.xOutputEpoch
  scheduleMainThreadWork(
    proc(): bool =
      let current = weakView.target
      if not current.isNil:
        if current.xOutputEpoch == epoch:
          # Consume the newest available snapshot before scheduling its frame.
          return current.readTerminalOutput()
  )

proc terminalOutputAvailable(view: TerminalView, token: uint64) {.slot.} =
  if view.xOutputWatch.isNil or view.xOutputWatch.token != token:
    return
  view.scheduleTerminalRead()

proc terminalWatchStarted(view: TerminalView, token: uint64) {.slot.} =
  if view.xOutputWatch.isNil or view.xOutputWatch.token != token:
    return
  view.xHeartbeat.cadence = sharedFrameCadence(every = SharedAnimationRate div 2)

proc terminalTicked(view: TerminalView, phase: float32) {.slot.} =
  if view.isNil or view.xHeartbeat.isNil:
    return
  # Count half-seconds on this terminal's own timeline. Other animations and
  # incoming output should neither advance the cursor nor reset its deadline.
  let
    step = view.xHeartbeat.currentTime{}.inMilliseconds div 500
    elapsed = step - view.xHeartbeatStep
  if elapsed <= 0:
    return
  view.xHeartbeatStep = step
  if view.xOutputClosed or view.xSession.pendingWriteBytes() > 0 or
      (not view.xSession.running() and view.xInputWriter.isNil):
    # Only consume worker snapshots here; transport maintenance stays on the
    # dispatcher. Direct close must still detach the view subscription.
    view.scheduleTerminalRead()
  if elapsed mod 2 == 0:
    return
  if view.xHasBlinkingText:
    view.xTextBlinkVisible = not view.xTextBlinkVisible
    view.xLastGeneration = high(uint64)
  if view.xBlinkActive:
    view.xCursorBlinkVisible = not view.xCursorBlinkVisible
  if view.xBlinkActive or view.xHasBlinkingText:
    view.syncTerminalScreen()

proc setTerminalBlinkActive(view: TerminalView, active: bool) =
  if view.xBlinkActive == active:
    return
  view.xBlinkActive = active
  if not view.xCursorBlinkVisible:
    view.xCursorBlinkVisible = true
    view.syncTerminalScreen()

proc refreshTerminalBlinkFocus(view: TerminalView) =
  let owner = view.window()
  view.setTerminalBlinkActive(
    view.isFocused() and owner of Window and Window(owner).isKeyWindow()
  )

proc terminalWindowFocusChanged(view: TerminalView) {.slot.} =
  view.refreshTerminalBlinkFocus()

proc stopTerminalPolling(view: TerminalView) =
  if view.isNil:
    return
  view.setTerminalBlinkActive(false)
  if not view.xOutputWatch.isNil:
    view.xOutputWatch.stop()
    view.xOutputWatch = nil
  let owner = view.xPollingWindow.target
  if not owner.isNil:
    owner.disconnect(didBecomeKeyWindow, view, terminalWindowFocusChanged)
    owner.disconnect(didResignKeyWindow, view, terminalWindowFocusChanged)
    if not view.xHeartbeat.isNil:
      view.xHeartbeat.disconnect(progressChanged, view, terminalTicked)
      discard owner.stopAnimation(view.xHeartbeat)
    if not view.xOutputFrame.isNil:
      discard owner.stopAnimation(view.xOutputFrame)
  view.xPollingWindow.clear()
  view.xHeartbeat = nil
  view.xOutputFrame = nil
  view.xLastOutputFrame = default(MonoTime)
  view.xReadScheduled = false
  view.xOutputClosed = false
  inc view.xOutputEpoch

proc startTerminalPolling(view: TerminalView) =
  if view.isNil or view.xSession.isNil or
      (not view.xSession.running() and view.xInputWriter.isNil) or
      not view.xPollingWindow.isNil:
    return
  let responder = view.window()
  if not (responder of Window):
    return
  let owner = Window(responder)
  view.syncTerminalScreen()
  view.xPollingWindow.target = owner
  view.xHeartbeatStep = 0
  owner.connect(didBecomeKeyWindow, view, terminalWindowFocusChanged)
  owner.connect(didResignKeyWindow, view, terminalWindowFocusChanged)
  view.refreshTerminalBlinkFocus()
  view.xHeartbeat = newAnimation(duration = initDuration(seconds = 1))
  view.xHeartbeat.loopCount = -1
  view.xHeartbeat.connect(progressChanged, view, terminalTicked)
  discard owner.startAnimation(view.xHeartbeat)
  view.xOutputWatch = newTerminalOutputWatch(view.xSession)
  if not view.xOutputWatch.isNil:
    view.xOutputWatch.connect(terminalOutputReady, view, terminalOutputAvailable)
    view.xOutputWatch.connect(terminalOutputWatchStarted, view, terminalWatchStarted)
    view.xOutputWatch.start()

protocol TerminalViewKeyEquivalents of ResponderCommandDispatchProtocol:
  method performKeyEquivalent(view: TerminalView, event: KeyEvent): bool =
    view.performTerminalKeyEquivalent(event)

protocol TerminalViewInput of TextInputProtocol:
  method insertText(view: TerminalView, text: string) =
    if view.xSuppressOptionTextInput:
      view.xSuppressOptionTextInput = false
      return
    if text.isInsertableText():
      discard view.sendInput(text)

protocol TerminalViewEditingCommands of TextEditingCommandProtocol:
  method insertNewline(view: TerminalView, args: ActionArgs) =
    discard args
    discard view.sendInput("\r")

  method insertTab(view: TerminalView, args: ActionArgs) =
    discard args
    discard view.sendInput("\t")

  method insertBacktab(view: TerminalView, args: ActionArgs) =
    discard args
    discard view.sendInput("\x1b[Z")

  method deleteBackward(view: TerminalView, args: ActionArgs) =
    discard args
    discard view.sendInput("\x7f")

  method deleteForward(view: TerminalView, args: ActionArgs) =
    discard args
    discard view.sendInput("\x1b[3~")

  method copy(view: TerminalView, args: ActionArgs) =
    discard args
    let text = view.selectionText()
    if text.len > 0:
      discard generalPasteboard().replaceWithPlainText(text)

  method cut(view: TerminalView, args: ActionArgs) =
    discard args
    let text = view.selectionText()
    if text.len > 0:
      discard generalPasteboard().replaceWithPlainText(text)

  method paste(view: TerminalView, args: ActionArgs) =
    discard args
    discard view.pasteText(generalPasteboard().plainText())

  method selectAll(view: TerminalView, args: ActionArgs) =
    discard args
    let info = view.xSession.screenInfo()
    view.xSelection = TerminalSelection(
      anchor: initTerminalPosition(0, 0),
      extent: initTerminalPosition(info.totalLineCount - 1, info.columns),
    )
    view.xSearchSelection = false
    view.xHasSelection = true
    view.xLastGeneration = high(uint64)
    view.syncTerminalScreen()

protocol TerminalViewFocus of ResponderProtocol:
  method didBecomeFirstResponder(view: TerminalView) =
    view.refreshTerminalBlinkFocus()
    discard view.writeTerminalInput(
      terminput.terminalFocusInput(true, view.xSession.screenInfo().modes), false
    )

  method didResignFirstResponder(view: TerminalView) =
    view.refreshTerminalBlinkFocus()
    discard view.writeTerminalInput(
      terminput.terminalFocusInput(false, view.xSession.screenInfo().modes), false
    )

protocol TerminalViewLayout of ViewLayoutProtocol:
  method layoutSubviews(view: TerminalView) =
    view.resizeToFit()

protocol TerminalViewHoverEvents of ResponderEventProtocol:
  method mouseMoved(view: TerminalView, event: MouseEvent): bool =
    let position = view.rowColumnAtPoint(event.location)
    view.updateHoveredLink(position.row, position.column, event.modifiers)
    view.xHoveredLink.target.len > 0

  method mouseExited(view: TerminalView, event: MouseEvent): bool =
    discard event
    let hadLink = view.xHoveredLink.target.len > 0
    view.clearHoveredLink()
    hadLink

protocol TerminalViewLifecycle of ViewLifecycleProtocol:
  proc terminalViewWillMoveToWindow(
      view: TerminalView, window: Responder
  ) {.slotFor: viewWillMoveToWindow.} =
    discard window
    view.stopTerminalPolling()

  proc terminalViewDidMoveToWindow(
      view: TerminalView
  ) {.slotFor: viewDidMoveToWindow.} =
    view.startTerminalPolling()

proc initTerminalViewFields*(
    view: TerminalView,
    session: TerminalViewSession = nil,
    frame: Rect = AutoRect,
    palette = initTerminalPalette(),
) =
  registerTerminalWorkerShutdown()
  initMonoTextViewFields(view, frame = frame)
  view.xSession =
    if session.isNil:
      newTerminalViewSession()
    else:
      session
  view.xPalette = palette
  view.xWorkingDirectory = getCurrentDir()
  view.xAllowsLinkActivation = true
  view.xOptionAsMeta = DefaultTerminalOptionAsMeta
  view.xLastGeneration = high(uint64)
  view.xLastScrollbackCount = view.xSession.screenInfo().scrollbackCount
  view.xLastScrollbackLinesAdded = view.xSession.screenInfo().scrollbackLinesAdded
  view.xLastScrollbackResetCount = view.xSession.screenInfo().scrollbackResetCount
  view.xTextBlinkVisible = true
  view.xCursorBlinkVisible = true
  view.clipsToBounds = true
  view.focusRingType = frtNone
  view.padding = DefaultTerminalPadding
  view.fontSize = DefaultTerminalFontSize
  view.textColor = palette.foreground
  view.cursorColor = palette.cursor
  view.backgroundColor = palette.background
  view.rawEventPolicy = initMonoTextRawEventPolicy(
    forwardedEvents = AllMonoTextRawEvents,
    capturedEvents = AllMonoTextRawEvents - {mtreKeyDown},
  )
  view.rawEventAction = handleTerminalRawEvent
  discard view.withProtocol(TerminalViewKeyEquivalents)
  discard view.withProtocol(TerminalViewInput)
  discard view.withProtocol(TerminalViewEditingCommands)
  discard view.withProtocol(TerminalViewFocus)
  discard view.withProtocol(TerminalViewLayout)
  discard view.withProtocol(TerminalViewHoverEvents)
  view.observeProtocol(view, TerminalViewLifecycle)
  view.syncTerminalScreen()
  view.applyInitialFrame(frame)

proc newTerminalView*(
    session: TerminalViewSession = nil,
    frame: Rect = AutoRect,
    palette = initTerminalPalette(),
): TerminalView =
  result = TerminalView()
  result.initTerminalViewFields(session, frame, palette)

proc newTerminalView*(
    options: TerminexSpawnOptions,
    frame: Rect = AutoRect,
    palette = initTerminalPalette(),
): TerminalView =
  result = newTerminalView(frame = frame, palette = palette)
  result.start(options)
