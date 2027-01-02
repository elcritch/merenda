## Reusable Reni search controller for document text and selections.

import std/[options, unicode]
import sigils/[core, selectors]
import ../../foundation/backrefs
import ../app/windows
import ../containers/scrollviews
import ../controls/searchbars
import ../core/[events, types]
import ../responder/keybindings
import ./[textfields, textlayout, textviews]
import ../view/views
import ./searchmatching

export searchbars, searchmatching

type
  TextSearchLocation* = object ## A match in an adapter's current text snapshot.
    source*: int ## Index in the adapter's current text sources.
    range*: TextRange ## Match range in Unicode runes, including zero-width matches.

  TextSearchAdapter* = object ## Text source and optional editing callbacks.
    sources*: proc(): seq[string] {.closure.}
    reveal*: proc(match: TextSearchLocation) {.closure.}
    clear*: proc() {.closure.}
    replace*: proc(
      pattern: TextSearchPattern,
      replacement: TextSearchReplacement,
      selected: Option[TextSearchLocation],
      all: bool,
    ): int {.closure.} ## Optional; returns the number of replacements made.

  TextSearchController* = ref object of Agent ## Retained search state and controls.
    bar*: SearchBar
    host: BackRef[View]
    floatingConstraints: seq[LayoutConstraint]
    adapter: TextSearchAdapter ## An empty adapter dispatches through the host protocol.
    caseSensitive: bool
    matches: seq[TextSearchLocation]
    selected: int

protocol TextSearchHostProtocol:
  method textSearchSources*(): seq[string]
    ## Text snapshots in a stable order until the next search reset.

  method revealTextSearchMatch*(match: TextSearchLocation)
    ## Select and bring the match into view.

  method clearTextSearchMatch*()
    ## Remove any selection or pending reveal created by search.

proc plainSearchRanges*(text, query: string): seq[TextRange] =
  ## Case-insensitive literal Reni matches in rune coordinates.
  if query.len == 0:
    return
  initTextSearchPattern(query, caseSensitive = false).searchRanges(text)

proc searchVisible*(search: TextSearchController): bool =
  not search.isNil and not search.bar.hidden

proc clearSearchMatch(search: TextSearchController) =
  if not search.adapter.sources.isNil:
    if not search.adapter.clear.isNil:
      search.adapter.clear()
  else:
    let host = search.host.target
    if not host.isNil:
      host.clearTextSearchMatch()

proc revealSelected(search: TextSearchController) =
  if search.selected notin 0 ..< search.matches.len:
    search.clearSearchMatch()
    return
  let match = search.matches[search.selected]
  if not search.adapter.sources.isNil:
    if not search.adapter.reveal.isNil:
      search.adapter.reveal(match)
  else:
    let host = search.host.target
    if not host.isNil:
      host.revealTextSearchMatch(match)

proc searchSources(search: TextSearchController): seq[string] =
  if not search.adapter.sources.isNil:
    return search.adapter.sources()
  let host = search.host.target
  if not host.isNil:
    result = host.textSearchSources()

proc refreshSearch*(search: TextSearchController, reset = false) =
  ## Rescan the current text snapshots and keep the selected match.
  ## Use reset when sources change order or when starting a different query.
  if not search.searchVisible():
    return
  var previous = TextSearchLocation(source: -1)
  if not reset and search.selected in 0 ..< search.matches.len:
    previous = search.matches[search.selected]
  search.matches.setLen(0)
  search.selected = -1
  search.bar.errorMessage = ""
  let query = search.bar.query()
  if query.len > 0:
    try:
      let pattern =
        initTextSearchPattern(query, search.bar.regularExpression, search.caseSensitive)
      for source, text in search.searchSources():
        for range in pattern.searchRanges(text):
          let match = TextSearchLocation(source: source, range: range)
          if match == previous:
            search.selected = search.matches.len
          search.matches.add match
    except CatchableError as error:
      search.matches.setLen(0)
      search.selected = -1
      search.bar.errorMessage = "Search error: " & error.msg
  if search.selected < 0 and search.matches.len > 0:
    search.selected = if search.bar.backwardsSearch: search.matches.high else: 0
  search.bar.hasMatches = search.matches.len > 0
  search.revealSelected()

proc findNext*(search: TextSearchController, backwards = false) =
  ## Refresh and select the next match, wrapping in either direction.
  search.refreshSearch()
  if search.matches.len > 0:
    let delta = if backwards: -1 else: 1
    search.selected =
      (search.selected + delta + search.matches.len) mod search.matches.len
    search.revealSelected()

proc dismissSearch*(search: TextSearchController) =
  search.bar.hidden = true
  search.matches.setLen(0)
  search.selected = -1
  search.clearSearchMatch()
  let host = search.host.target
  if not host.isNil:
    let owner = host.window()
    if owner of Window:
      discard Window(owner).makeFirstResponder(host)

proc showSearch*(
    search: TextSearchController, replacing = false
): bool {.discardable.} =
  if search.isNil:
    return
  let host = search.host.target
  if host.isNil:
    return
  let owner = host.window()
  if not (owner of Window):
    return
  search.bar.hidden = false
  search.bar.replacementVisible = replacing
  host.layoutSubtreeIfNeeded()
  search.refreshSearch()
  search.bar.queryField().selectedRange = initTextRange(0, search.bar.query().runeLen)
  Window(owner).makeFirstResponder(search.bar.queryField())

proc handleSearchKey*(search: TextSearchController, event: KeyEvent): bool =
  if event.key == keyF and event.modifiers == shortcutModifiers():
    return search.showSearch()
  if event.key == keyF and event.modifiers == shortcutModifiers() + {kmOption} and
      not search.adapter.replace.isNil:
    return search.showSearch(replacing = true)
  if search.searchVisible() and event.key == keyG:
    if event.modifiers == shortcutModifiers():
      search.findNext(backwards = search.bar.backwardsSearch)
      return true
    if event.modifiers == shortcutModifiers() + {kmShift}:
      search.findNext(backwards = not search.bar.backwardsSearch)
      return true

proc replaceMatch*(search: TextSearchController, all = false): int =
  ## Validate Reni capture templates before calling the adapter's editing hook.
  ## Adapters own undo, read-only checks, and checking for stale source content.
  if search.isNil or search.adapter.replace.isNil or search.bar.query().len == 0:
    return
  search.refreshSearch()
  if search.matches.len == 0:
    return
  try:
    let pattern = initTextSearchPattern(
      search.bar.query(), search.bar.regularExpression, search.caseSensitive
    )
    let replacement =
      pattern.initTextSearchReplacement(search.bar.replacementField().text())
    let selected =
      if search.selected in 0 ..< search.matches.len:
        some(search.matches[search.selected])
      else:
        none(TextSearchLocation)
    result = search.adapter.replace(pattern, replacement, selected, all)
    search.refreshSearch(reset = true)
  except CatchableError as error:
    search.bar.errorMessage = "Replacement error: " & error.msg

proc refreshFromSearchBar(search: TextSearchController, query: string) {.slot.} =
  search.refreshSearch(reset = true)

proc navigateFromSearchBar(search: TextSearchController, backwards: bool) {.slot.} =
  search.findNext(backwards = backwards)

proc dismissFromSearchBar(search: TextSearchController) {.slot.} =
  search.dismissSearch()

proc replaceFromSearchBar(search: TextSearchController, all: bool) {.slot.} =
  discard search.replaceMatch(all = all)

proc initTextSearchController(
    host: View,
    subject: string,
    adapter: TextSearchAdapter,
    caseSensitive, backwardsSearch: bool,
): TextSearchController =
  result =
    TextSearchController(adapter: adapter, caseSensitive: caseSensitive, selected: -1)
  result.host.target = host
  result.bar = newSearchBar(subject)
  result.bar.connect(searchQueryChanged, result, refreshFromSearchBar)
  result.bar.connect(searchNavigate, result, navigateFromSearchBar)
  result.bar.connect(searchDismissRequested, result, dismissFromSearchBar)
  result.bar.enableExpressions()
  result.bar.backwardsSearch = backwardsSearch
  if not adapter.replace.isNil:
    result.bar.enableReplacement()
    result.bar.connect(searchReplaceRequested, result, replaceFromSearchBar)
  host.addSubview(result.bar)
  let
    bar = result.bar
    insetPriority = initLayoutPriority(999)
  result.floatingConstraints = @[
    bar[atLeft].greaterThanOrEqualTo(host[atLeft]),
    bar[atTop].greaterThanOrEqualTo(host[atTop]),
    bar[atRight].lessThanOrEqualTo(host[atRight]),
    bar[atBottom].lessThanOrEqualTo(host[atBottom]),
    bar[atWidth].lessThanOrEqualTo(SearchBarWidth),
    bar[atTop].equalTo(host[atTop], constant = SearchBarInset, priority = insetPriority),
    bar[atRight].equalTo(
      host[atRight], constant = -SearchBarInset, priority = insetPriority
    ),
    bar[atWidth].lessThanOrEqualTo(
      host[atWidth], constant = -2 * SearchBarInset, priority = insetPriority
    ),
  ]
  activate(result.floatingConstraints)

proc newTextSearchController*(
    host: View,
    subject: string,
    adapter: TextSearchAdapter,
    caseSensitive = false,
    backwardsSearch = false,
): TextSearchController =
  ## Attach floating search controls to a host. Supply a text snapshot callback;
  ## optional reveal, clear, and replacement hooks adapt other data sources.
  ## Keep source ordering stable until a reset; capture hosts with weak references
  ## when the host owns the controller to avoid a reference cycle.
  ## Retain the controller while its controls are attached; close it before
  ## releasing it if the host view remains alive.
  if host.isNil or adapter.sources.isNil:
    raise newException(ValueError, "Search requires a host and a text source callback")
  initTextSearchController(host, subject, adapter, caseSensitive, backwardsSearch)

proc newTextSearchController*(
    host: View, subject: string, caseSensitive = false, backwardsSearch = false
): TextSearchController =
  ## Attach floating find controls to a view implementing TextSearchHostProtocol.
  ## Retain the controller while its controls are attached.
  if host.isNil or not host.canConformTo(TextSearchHostProtocol):
    raise newException(
      ValueError, "Search requires a host implementing TextSearchHostProtocol"
    )
  initTextSearchController(
    host, subject, TextSearchAdapter(), caseSensitive, backwardsSearch
  )

func searchMatchCount*(search: TextSearchController): int =
  search.matches.len

func selectedSearchMatch*(search: TextSearchController): int =
  search.selected

proc close*(search: TextSearchController) =
  ## Detach controls and release search sources without changing focus.
  if search.isNil:
    return
  search.clearSearchMatch()
  deactivate(search.floatingConstraints)
  search.floatingConstraints.setLen(0)
  search.bar.disconnect(searchQueryChanged, search, refreshFromSearchBar)
  search.bar.disconnect(searchNavigate, search, navigateFromSearchBar)
  search.bar.disconnect(searchDismissRequested, search, dismissFromSearchBar)
  search.bar.disconnect(searchReplaceRequested, search, replaceFromSearchBar)
  search.bar.close()
  search.adapter = TextSearchAdapter()
  search.host.clear()
  search.matches.setLen(0)
  search.selected = -1

proc errorMessage*(search: TextSearchController): string =
  search.bar.errorMessage()

proc revealTextMatch*(
    textView: TextView, scroll: ScrollView, range: TextRange, origin = initPoint(0, 0)
): bool {.discardable.} =
  ## Select the match and center its first row in the owning scroll view.
  textView.selectedRange = range
  let frame = textView.characterRect(range.location)
  if not textView.layoutManager().hasValidLayout() or frame.isEmpty:
    return
  scroll.contentOffset = initPoint(
    max(origin.x + frame.minX - scroll.viewportSize().width * 0.5'f32, 0),
    max(
      origin.y + frame.minY -
        (scroll.viewportSize().height - frame.size.height) * 0.5'f32,
      0,
    ),
  )
  result = true

proc textViewSearchAdapter*(
    textView: TextView, scroll: ScrollView = nil
): TextSearchAdapter =
  ## Adapt a TextView for find, with optional centered scrolling. Replacement is
  ## supplied by an editing adapter so it can preserve its own undo contract.
  if textView.isNil:
    raise newException(ValueError, "Text search requires a text view")
  var viewRef: BackRef[TextView]
  var scrollRef: BackRef[ScrollView]
  viewRef.target = textView
  scrollRef.target = scroll
  TextSearchAdapter(
    sources: proc(): seq[string] =
      let view = viewRef.target
      if not view.isNil:
        result = @[view.stringValue()]
    ,
    reveal: proc(match: TextSearchLocation) =
      let view = viewRef.target
      if not view.isNil:
        let scroller = scrollRef.target
        if scroller.isNil:
          view.selectedRange = match.range
        else:
          discard revealTextMatch(view, scroller, match.range)
    ,
    clear: proc() =
      let view = viewRef.target
      if not view.isNil:
        view.selectedRange = initTextRange(0, 0)
    ,
  )
