## Search UI and scrollback matching for Kosmo terminal tabs.

import std/[strutils, unicode]

import sigils/core

import ../foundation/backrefs
import merenda/nimkit/app except performKeyEquivalent
import merenda/nimkit/controls except performKeyEquivalent
import merenda/nimkit/[core as nimkitCore, responder, terminal, text, view]
import ./[hintsmode, panehost, terminalinput]
import ./scrolling

export terminalinput

type
  TerminalSearchException = object
    first, last: int # Half-open rune offsets within the row.
    column, endColumn: int

  TerminalSearchRow = object
    first, last: int # Half-open rune offsets in the search text.
    row, columns: int
    hasNewline: bool
    exceptions: seq[TerminalSearchException]

  TerminalSearchSnapshot = object
    text: string
    rows: seq[TerminalSearchRow]

  TerminalShortcutObserver = ref object of Agent
    owner: BackRef[KosmoTerminalView]

  KosmoTerminalView* = ref object of TerminalView
    search: TextSearchController
    searchSnapshot: TerminalSearchSnapshot
    xInputPolicy: KosmoTerminalInputPolicy
    xShortcutState: TerminalShortcutState
    xPaneCommandHandler: proc(command: KosmoPaneCommand): bool {.closure.}
    xShortcutWindow: backrefs.BackRef[Window]
    xShortcutObserver: TerminalShortcutObserver

proc terminalShortcutFocusLost(observer: TerminalShortcutObserver) {.slot.} =
  let view = observer.owner.target
  if not view.isNil:
    view.xShortcutState.reset()

proc observeShortcutWindow*(view: KosmoTerminalView, window: Window) =
  ## Reset incomplete shortcuts when the owning window loses keyboard focus.
  if view.xShortcutWindow.target == window:
    return
  if not view.xShortcutWindow.isNil:
    view.xShortcutWindow.target.disconnect(
      didResignKeyWindow, view.xShortcutObserver, terminalShortcutFocusLost
    )
  view.xShortcutWindow.target = window
  if not window.isNil:
    if view.xShortcutObserver.isNil:
      # Shortcut tracking and the terminal's polling use independent lifetimes.
      view.xShortcutObserver = TerminalShortcutObserver()
      view.xShortcutObserver.owner.target = view
    window.connect(
      didResignKeyWindow, view.xShortcutObserver, terminalShortcutFocusLost
    )

proc terminalInputPolicy*(view: KosmoTerminalView): KosmoTerminalInputPolicy =
  view.xInputPolicy

proc `terminalInputPolicy=`*(
    view: KosmoTerminalView, policy: KosmoTerminalInputPolicy
) =
  ## Apply shortcut routing and discard an unfinished prefix.
  view.xInputPolicy = policy
  view.xShortcutState.reset()

proc `paneCommandHandler=`*(
    view: KosmoTerminalView, handler: proc(command: KosmoPaneCommand): bool {.closure.}
) =
  ## Attach the owning dock's scoped pane command handler.
  view.xPaneCommandHandler = handler
  view.xShortcutState.reset()

proc interceptTerminalKey(view: KosmoTerminalView, event: KeyEvent): bool =
  let owner = view.window()
  let pane = view.superview()
  let panesEnabled =
    not view.xPaneCommandHandler.isNil or
    (not pane.isNil and pane.respondsTo(handleTerminalPaneCommand()))
  let route = view.xShortcutState.routeTerminalKey(
    event, view.xInputPolicy, panesEnabled = panesEnabled
  )
  case route.kind
  of tkrPass:
    discard
  of tkrConsume:
    result = true
  of tkrPane:
    if not view.xPaneCommandHandler.isNil:
      discard view.xPaneCommandHandler(route.command)
    elif panesEnabled:
      discard pane.handleTerminalPaneCommand(route.command)
    result = true
  of tkrCopy, tkrPaste:
    let selector =
      if route.kind == tkrCopy:
        copy()
      else:
        paste()
    discard view.sendLocalIfHandled(selector, ActionArgs(sender: view))
    result = true
  of tkrRaw:
    for key in route.keys:
      let bytes =
        terminalKeyInput(key, view.session().screenInfo().modes, view.optionAsMeta)
      if bytes.len > 0:
        discard view.sendTerminalKeyInput(key)
    result =
      terminalKeyInput(event, view.session().screenInfo().modes, view.optionAsMeta).len >
      0
  if result and event.modifiers - {kmShift} == {}:
    let textKey =
      event.key in keyA .. keyZ or event.key in {keyEqual, keyMinus, keyComma, keyDot}
    if owner of Window and (event.text.len > 0 or (route.kind == tkrPane and textKey)):
      Window(owner).suppressShortcutText(event.text)

proc dismissSearch*(view: KosmoTerminalView)
proc findPrevious*(view: KosmoTerminalView)
proc findNext*(view: KosmoTerminalView)

func lineEndsAtRightMargin(line: TerminexLine): bool =
  line.len > 0 and (line[^1].text.len > 0 or line[^1].continuation)

proc terminalSearchSnapshot(session: TerminalViewSession): TerminalSearchSnapshot =
  let info = session.screenInfo()
  var offset = 0
  for row in 0 ..< info.totalLineCount:
    let line = session.lineAtAbsolute(row)
    var mapping = TerminalSearchRow(first: offset, row: row, columns: line.len)
    var expectedColumn = 0
    for column, cell in line:
      if not cell.continuation:
        var lastColumn = column + 1
        while lastColumn < line.len and line[lastColumn].continuation:
          inc lastColumn
        let count = if cell.text.len == 0: 1 else: cell.text.runeLen
        if count != 1 or lastColumn != column + 1 or column != expectedColumn:
          mapping.exceptions.add TerminalSearchException(
            first: offset - mapping.first,
            last: offset - mapping.first + count,
            column: column,
            endColumn: lastColumn,
          )
        if cell.text.len == 0:
          result.text.add ' '
        else:
          result.text.add cell.text
        offset += count
        expectedColumn = lastColumn
    if not line.lineEndsAtRightMargin():
      result.text.add '\n'
      mapping.hasNewline = true
      inc offset
    mapping.last = offset
    if mapping.last > mapping.first:
      result.rows.add move(mapping)

proc terminalPosition(
    snapshot: TerminalSearchSnapshot, index: int, endPosition: bool
): TerminexPosition =
  if snapshot.rows.len == 0:
    return initTerminalPosition(0, 0)
  let target = min(index, snapshot.rows[^1].last - 1)
  var low = 0
  var high = snapshot.rows.len
  while low < high:
    let middle = (low + high) div 2
    if snapshot.rows[middle].last <= target:
      low = middle + 1
    else:
      high = middle
  let row = snapshot.rows[low]
  let local = target - row.first
  if row.hasNewline and target == row.last - 1:
    return initTerminalPosition(row.row, row.columns)
  var column = local
  for exception in row.exceptions:
    if local < exception.first:
      break
    if local < exception.last:
      return initTerminalPosition(
        row.row,
        if endPosition or index > target: exception.endColumn else: exception.column,
      )
    column = exception.endColumn + local - exception.last
  if endPosition or index > target:
    inc column
  initTerminalPosition(row.row, column)

proc terminalSelection(
    snapshot: TerminalSearchSnapshot, range: TextRange
): TerminalSelection =
  let anchor = snapshot.terminalPosition(int(range.location), false)
  let extent =
    if range.length > 0:
      snapshot.terminalPosition(range.maxIndex - 1, true)
    else:
      anchor
  TerminalSelection(anchor: anchor, extent: extent)

proc terminalSearchMatches*(
    session: TerminalViewSession, query: string, regularExpression = false
): seq[TerminalSelection] =
  ## Search screen and scrollback with Reni, retaining terminal cell positions.
  ## Invalid expressions raise TextSearchError; empty queries have no matches.
  if not session.isNil and query.len > 0:
    let snapshot = session.terminalSearchSnapshot()
    let pattern = initTextSearchPattern(query, regularExpression, caseSensitive = false)
    for range in pattern.searchRanges(snapshot.text):
      result.add snapshot.terminalSelection(range)

proc findPrevious*(view: KosmoTerminalView) =
  ## Select and reveal the previous terminal match, wrapping at the beginning.
  if not view.isNil:
    view.search.findNext(backwards = true)

proc findNext*(view: KosmoTerminalView) =
  ## Select and reveal the next terminal match, wrapping at the end.
  if not view.isNil:
    view.search.findNext()

proc dismissSearch*(view: KosmoTerminalView) =
  ## Hide terminal search, clear its selection, and return focus to the terminal.
  if not view.isNil:
    view.search.dismissSearch()

proc showSearch*(view: KosmoTerminalView): bool {.discardable.} =
  ## Show the terminal search widget and focus its query field.
  if view.isNil or view.search.isNil:
    return
  if not view.search.searchVisible():
    view.search.bar.query = ""
  view.search.showSearch()

protocol KosmoTerminalKeyEquivalents of ResponderCommandDispatchProtocol:
  method interceptKeyEquivalent(view: KosmoTerminalView, event: KeyEvent): bool =
    view.interceptTerminalKey(event)

  method performKeyEquivalent(view: KosmoTerminalView, event: KeyEvent): bool =
    if event.key == keyF and event.modifiers == terminalShortcutModifiers():
      return view.showSearch()
    if not view.search.bar.hidden() and event.key == keyG:
      if event.modifiers == shortcutModifiers():
        view.findPrevious()
        return true
      if event.modifiers == shortcutModifiers() + {kmShift}:
        view.findNext()
        return true
    let owner = view.window()
    if owner of Window:
      let binding = Window(owner).keyBindings().match([event])
      let terminalInputShortcut =
        event.key in {keyA, keyC, keyX, keyV} and (
          event.modifiers == terminalShortcutModifiers() or
          event.modifiers == {kmControl}
        )
      # Clipboard shortcuts and bare Ctrl input belong to the focused terminal.
      # Other Kosmo commands still route through the window's bindings.
      if not terminalInputShortcut and binding.kind == kbmCommand and
          binding.selector.name.startsWith("kosmo."):
        return false
    performTerminalKeyEquivalent(TerminalView(view), event)

protocol KosmoTerminalViewLayout of ViewLayoutProtocol:
  method layoutSubviews(view: KosmoTerminalView) =
    view.resizeToFit()

proc terminalHintInsertion(
    view: KosmoTerminalView
): proc(text: string): bool {.closure.} =
  var owner: BackRef[KosmoTerminalView]
  owner.target = view
  result = proc(text: string): bool =
    let terminal = owner.target
    if not terminal.isNil:
      result = terminal.pasteText(text)

protocol KosmoTerminalHintSurface of KosmoHintSurfaceProtocol:
  method showKosmoHintMode(view: KosmoTerminalView, args: KosmoHintModeArgs): bool =
    ## Present hint markers over the terminal's visible screen and run the
    ## request's action on the selected snippet. Insertion types the text
    ## into this terminal, so the surface attaches its own insert hook; the
    ## hook holds the view weakly because the overlay is the view's subview
    ## for the session's lifetime.
    if view.isNil or view.session().isNil:
      return false
    let info = view.session().screenInfo()
    var request = args
    request.activation.insertText = view.terminalHintInsertion()
    presentKosmoHints(
      view, view.collectMonoTextHints(request.kind, info.currentDirectory)
    ) do(hint: KosmoHint):
      discard runKosmoHintAction(hint, request.action, request.activation)

proc kosmoTerminalRawAction(
    view: MonoTextView, event: MonoTextRawEvent
): bool {.nimcall.} =
  let terminal = KosmoTerminalView(view)
  if event.kind == mtreKeyDown and terminal.interceptTerminalKey(event.keyEvent):
    return true
  if event.kind == mtreScrollWheel and kmControl in event.scrollEvent.modifiers:
    var accelerated = event
    accelerated.scrollEvent.deltaY *= KosmoControlScrollMultiplier
    return terminal.handleTerminalRawEvent(accelerated)
  terminal.handleTerminalRawEvent(event)

proc newKosmoTerminalView*(
    session: TerminalViewSession = nil,
    frame: Rect = AutoRect,
    palette = initTerminalPalette(),
): KosmoTerminalView =
  ## Create a terminal view with Kosmo's in-buffer search widget.
  result = KosmoTerminalView()
  result.initTerminalViewFields(session, frame, palette)
  var terminalOwner: BackRef[KosmoTerminalView]
  terminalOwner.target = result
  result.rawEventAction = kosmoTerminalRawAction
  let focusHandler = result.localMethod(didResignFirstResponder())
  discard result.replaceMethod(
    didResignFirstResponder(),
    proc(self: DynamicAgent, invocation: var Invocation) =
      KosmoTerminalView(self).xShortcutState.reset()
      if not focusHandler.isNil:
        focusHandler(self, invocation)
    ,
  )
  discard result.withProtocol(KosmoTerminalKeyEquivalents)
  discard result.withProtocol(KosmoTerminalViewLayout)
  discard result.withProtocol(KosmoTerminalHintSurface)

  result.search = newTextSearchController(
    result,
    "terminal output",
    TextSearchAdapter(
      sources: proc(): seq[string] =
        let terminal = terminalOwner.target
        if not terminal.isNil:
          terminal.searchSnapshot = terminal.session().terminalSearchSnapshot()
          result = @[terminal.searchSnapshot.text]
      ,
      reveal: proc(match: TextSearchLocation) =
        let terminal = terminalOwner.target
        if not terminal.isNil:
          terminal.selectTerminalRange(
            terminal.searchSnapshot.terminalSelection(match.range),
            centered = true,
            searchHighlight = true,
          )
      ,
      clear: proc() =
        let terminal = terminalOwner.target
        if not terminal.isNil:
          terminal.clearSelection()
          terminal.searchSnapshot = TerminalSearchSnapshot()
      ,
    ),
    backwardsSearch = true,
  )

func searchField*(view: KosmoTerminalView): TextField =
  if not view.isNil:
    result = view.search.bar.queryField()

proc searchVisible*(view: KosmoTerminalView): bool =
  not view.isNil and view.search.searchVisible()

func searchMatchCount*(view: KosmoTerminalView): int =
  if not view.isNil:
    result = view.search.searchMatchCount()

func selectedSearchMatch*(view: KosmoTerminalView): int =
  if view.isNil:
    -1
  else:
    view.search.selectedSearchMatch()
