import std/[tables, unicode, unittest]

import figdraw
import figdraw/debugtools
from pkg/chroma import rgba
import sigils/core

import merenda/nimkit

type
  CascadingSourceSpy = ref object of Responder
    items: seq[CascadingItem]
    numberOfChildrenCalls: int
    childIdentifierCalls: int
    itemCalls: int

  CascadingDelegateSpy = ref object of Responder
    denied: seq[string]
    selected: seq[string]
    activated: seq[string]
    heights: seq[float32]

  CascadingSignalSpy = ref object of Responder
    changing: int
    changed: int
    activated: int
    updates: seq[CascadingTreeUpdate]
    lastSender: DynamicAgent

  CascadingNotificationSpy = ref object of Responder
    notifications: seq[Notification]

  CascadingLayoutSpy = ref object of Agent
    reasons: seq[LayoutInvalidationReason]

proc containsValue(values: openArray[string], value: string): bool =
  for item in values:
    if item == value:
      return true
  false

proc pressKey(window: Window, key: Key, modifiers: set[KeyModifier] = {}): bool =
  window.dispatchKeyDown(KeyEvent(key: key, keyCode: key.ord, modifiers: modifiers))

func nearlyEqual(a, b: float32): bool =
  abs(a - b) <= 0.01'f32

func screenBoxClose(node: FigHit, rect: Rect): bool =
  abs(node.bounds.x.float32 - rect.origin.x) <= 0.01'f32 and
    abs(node.bounds.y.float32 - rect.origin.y) <= 0.01'f32 and
    abs(node.bounds.w.float32 - rect.size.width) <= 0.01'f32 and
    abs(node.bounds.h.float32 - rect.size.height) <= 0.01'f32

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

proc clippedRectX(list: RenderList, rect: Rect): float32 =
  result = -1.0'f32
  for hit in list.collectDebugFigs():
    let node = hit.node
    if node.kind == nkRectangle and NfClipContent in node.flags and
        hit.screenBoxClose(rect):
      return hit.bounds.x.float32

proc textNodeX(list: RenderList, text: string): float32 =
  result = -1.0'f32
  for hit in list.collectDebugFigs():
    let node = hit.node
    if node.kind == nkText and node.renderedText() == text:
      return hit.bounds.x.float32

proc hasFilledRect(list: RenderList, rect: Rect, color: Color): bool =
  for hit in list.collectDebugFigs():
    let node = hit.node
    if node.kind == nkRectangle and node.fill.kind == flColor and
        node.fill.color == color.rgba and hit.screenBoxClose(rect):
      return true
  false

proc rightTriangleBarCount(list: RenderList, rowRect: Rect): int =
  for hit in list.collectDebugFigs():
    let node = hit.node
    if node.kind != nkRectangle:
      continue
    let
      box = hit.bounds
      x = box.x.float32
      y = box.y.float32
      width = box.w.float32
      height = box.h.float32
    if width.nearlyEqual(1.0'f32) and height >= 2.0'f32 and height <= 8.0'f32 and
        x >= rowRect.maxX - 18.0'f32 and x <= rowRect.maxX - 4.0'f32 and
        y >= rowRect.origin.y and y + height <= rowRect.maxY:
      inc result

protocol CascadingSourceSpyMethods of CascadingDataSource:
  method cascadingNumberOfChildren(
      source: CascadingSourceSpy, view: CascadingView, parentIdentifier: string
  ): int =
    inc source.numberOfChildrenCalls
    for item in source.items:
      if item.parentIdentifier == parentIdentifier:
        inc result

  method cascadingChildIdentifier(
      source: CascadingSourceSpy,
      view: CascadingView,
      parentIdentifier: string,
      index: int,
  ): string =
    inc source.childIdentifierCalls
    var current = 0
    for item in source.items:
      if item.parentIdentifier == parentIdentifier:
        if current == index:
          return item.identifier
        inc current

  method cascadingItem(
      source: CascadingSourceSpy, view: CascadingView, identifier: string
  ): CascadingItem =
    inc source.itemCalls
    for item in source.items:
      if item.identifier == identifier:
        return item

protocol CascadingDelegateSpyMethods of CascadingDelegate:
  method shouldSelectCascadingItem(
      delegate: CascadingDelegateSpy,
      view: CascadingView,
      column: int,
      row: int,
      identifier: string,
  ): bool =
    discard view
    discard column
    discard row
    not delegate.denied.containsValue(identifier)

  method didSelectCascadingItem(
      delegate: CascadingDelegateSpy,
      view: CascadingView,
      column: int,
      row: int,
      identifier: string,
  ) =
    discard view
    delegate.selected.add $column & ":" & $row & ":" & identifier

  method didActivateCascadingItem(
      delegate: CascadingDelegateSpy,
      view: CascadingView,
      column: int,
      row: int,
      identifier: string,
  ) =
    discard view
    delegate.activated.add $column & ":" & $row & ":" & identifier

  method rowHeightForCascadingColumn(
      delegate: CascadingDelegateSpy, view: CascadingView, column: int
  ): float32 =
    discard view
    if column in 0 ..< delegate.heights.len:
      delegate.heights[column]
    else:
      18.0'f32

protocol CascadingSignalSpyEvents from CascadingSignalSpy:
  includes CascadingEvents

  proc selectionIsChanging(spy: CascadingSignalSpy, sender: DynamicAgent) {.slot.} =
    inc spy.changing
    spy.lastSender = sender

  proc selectionDidChange(spy: CascadingSignalSpy, sender: DynamicAgent) {.slot.} =
    inc spy.changed
    spy.lastSender = sender

  proc itemWasActivated(spy: CascadingSignalSpy, sender: DynamicAgent) {.slot.} =
    inc spy.activated
    spy.lastSender = sender

  proc cascadingItemsDidUpdate(
      spy: CascadingSignalSpy, sender: DynamicAgent, updates: seq[CascadingTreeUpdate]
  ) {.slot.} =
    spy.updates = updates
    spy.lastSender = sender

proc rememberCascadingNotification(
    spy: CascadingNotificationSpy, notification: Notification
) {.slot.} =
  spy.notifications.add notification

proc recordCascadingLayout(
    spy: CascadingLayoutSpy, reason: LayoutInvalidationReason
) {.slot.} =
  spy.reasons.add reason

proc newCascadingSourceSpy(items: openArray[CascadingItem]): CascadingSourceSpy =
  result = CascadingSourceSpy(items: @items)
  initResponder(result)
  discard result.withProtocol(CascadingSourceSpyMethods)

proc newCascadingDelegateSpy(): CascadingDelegateSpy =
  result = CascadingDelegateSpy()
  initResponder(result)
  discard result.withProtocol(CascadingDelegateSpyMethods)

proc newCascadingSignalSpy(): CascadingSignalSpy =
  result = CascadingSignalSpy()
  initResponder(result)
  result = result.withProto()

proc newCascadingNotificationSpy(): CascadingNotificationSpy =
  result = CascadingNotificationSpy()
  initResponder(result)
  result = result.withProto()

suite "NimKit CascadingView":
  test "bulk items build visible and identifier indexes once":
    let
      view = newCascadingView(frame = rect(0, 0, 360, 160))
      layoutSpy = CascadingLayoutSpy()
    var items: seq[CascadingItem]
    for index in 0 ..< 1_000:
      items.add cascadeItem(
        "item-" & $index, "Item " & $index, leaf = true, hidden = index mod 10 == 0
      )

    view.connect(layoutInputChanged, layoutSpy, recordCascadingLayout)
    view.cascadingItems = items

    var intrinsicInvalidations = 0
    for reason in layoutSpy.reasons:
      if reason == lirIntrinsic:
        inc intrinsicInvalidations
    check intrinsicInvalidations == 1
    check view.tableViewForColumn(0).rowCount == 900
    check view.indexOfChildIdentifier("", "item-1") == 0
    check view.indexOfChildIdentifier("", "item-10") == -1
    check view.indexOfChildIdentifier("", "item-999") == 899
    for discardIndex in 0 ..< 100:
      discard discardIndex
      check view.childrenForParent("").len == 900
      check view.indexOfChildIdentifier("", "item-999") == 899

    view.cascadingItems = [cascadeItem("replacement", "Replacement", leaf = true)]
    check view.tableViewForColumn(0).rowCount == 1
    check view.indexOfChildIdentifier("", "item-999") == -1
    check view.indexOfChildIdentifier("", "replacement") == 0

  test "data source rows and counts stay cached until reload":
    var items: seq[CascadingItem]
    for index in 0 ..< 1_000:
      items.add cascadeItem(
        "item-" & $index, "Item " & $index, leaf = true, hidden = index mod 10 == 0
      )
    let
      view = newCascadingView(frame = rect(0, 0, 360, 160))
      source = newCascadingSourceSpy(items)

    view.dataSource = source
    let tableView = view.tableViewForColumn(0)
    check tableView.rowCount == 900
    check tableView.tableCellText(899, tableView.columnAt(0)) == "Item 999"
    check view.indexOfChildIdentifier("", "item-999") == 899
    let
      numberOfChildrenCalls = source.numberOfChildrenCalls
      childIdentifierCalls = source.childIdentifierCalls
      itemCalls = source.itemCalls

    for discardIndex in 0 ..< 100:
      discard discardIndex
      check tableView.rowCount == 900
      check tableView.tableCellText(899, tableView.columnAt(0)) == "Item 999"
      check view.indexOfChildIdentifier("", "item-999") == 899

    check source.numberOfChildrenCalls == numberOfChildrenCalls
    check source.childIdentifierCalls == childIdentifierCalls
    check source.itemCalls == itemCalls

    source.items.add cascadeItem("last", "Last", leaf = true)
    view.reloadData()
    check tableView.rowCount == 901
    check source.numberOfChildrenCalls == numberOfChildrenCalls + 1
    check source.childIdentifierCalls == childIdentifierCalls + 1_001
    check source.itemCalls == itemCalls + 1_001

  test "view flattens path selections into cascading columns":
    let view = newCascadingView(frame = rect(0, 0, 360, 160))
    view.cascadingItems = [
      cascadeItem("project", "Project"),
      cascadeItem("notes", "Notes", leaf = true),
      cascadeItem("src", "src", parentIdentifier = "project"),
      cascadeItem("tests", "tests", parentIdentifier = "project", leaf = true),
      cascadeItem("main", "main.nim", parentIdentifier = "src", leaf = true),
    ]

    check view.columnCount == 1
    check view.tableViewForColumn(0).rowCount == 2
    check view.tableViewForColumn(0).tableCellText(
      0, view.tableViewForColumn(0).columnAt(0)
    ) == "Project"
    check view.tableViewForColumn(0).scrollView().contentOffset().x == 0.0'f32
    check not view.tableViewForColumn(0).shouldBeginEditingCell(
      0, view.tableViewForColumn(0).columnAt(0)
    )
    check not view.tableViewForColumn(0).beginEditingCell(
      0, view.tableViewForColumn(0).columnAt(0)
    )
    check not view.tableViewForColumn(0).editingState.active

    view.selectItem(0, 0)
    check view.selectedPath == @["project"]
    check view.selectedItem.identifier == "project"
    check view.selectedItem.leaf == false
    check view.columnCount == 2
    check view.tableViewForColumn(1).rowCount == 2
    check view.tableViewForColumn(0).scrollView().contentOffset().x == 0.0'f32

    view.tableViewForColumn(0).selectedIndex = 1
    check view.selectedPath == @["notes"]
    check view.selectedItem.identifier == "notes"
    check view.columnCount == 1
    check view.tableViewForColumn(0).scrollView().contentOffset().x == 0.0'f32

    view.selectItem(0, 0)
    check view.selectedPath == @["project"]
    check view.columnCount == 2

    view.selectItem(1, 0)
    check view.selectedPath == @["project", "src"]
    check view.columnCount == 3
    check view.tableViewForColumn(2).rowCount == 1

    view.selectItem(2, 0)
    check view.selectedPath == @["project", "src", "main"]
    check view.selectedItem.title == "main.nim"
    check view.selectedItem.leaf
    check view.columnCount == 3

  test "view data source delegate events and reload protocols":
    let
      view = newCascadingView(frame = rect(0, 0, 360, 160))
      source = newCascadingSourceSpy(
        [
          cascadeItem("root", "Root"),
          cascadeItem("blocked", "Blocked", leaf = true),
          cascadeItem("child", "Child", parentIdentifier = "root", leaf = true),
        ]
      )
      delegate = newCascadingDelegateSpy()
      signals = newCascadingSignalSpy()

    delegate.denied = @["blocked"]
    delegate.heights = @[22.0'f32, 24.0'f32]
    view.dataSource = source
    view.delegate = delegate
    signals.observeProtocol(view, CascadingEvents)

    check view.conformsTo(CascadingViewProtocol)
    check view.conformsTo(CascadingSelectionProtocol)
    check view.conformsTo(CascadingReloadProtocol)
    check view.childrenForParent("").len == 2
    check view.tableViewForColumn(0).rowHeightForRow(0) == 22.0'f32

    view.selectItem(0, 1)
    check view.selectedPath == newSeq[string]()
    check delegate.selected.len == 0

    view.selectItem(0, 0)
    check view.selectedPath == @["root"]
    check delegate.selected == @["0:0:root"]
    check signals.changing == 1
    check signals.changed == 1
    check signals.lastSender == DynamicAgent(view)

    view.tableViewForColumn(1).activateItemAtIndex(0)
    check view.selectedPath == @["root", "child"]
    check delegate.activated == @["1:0:child"]
    check signals.activated == 1

    source.items.setLen(2)
    view.reloadData()
    check view.selectedPath == @["root"]
    check view.columnCount == 1

    view.selectedPath = @["root", "missing"]
    check view.selectedPath == @["root"]

  test "model items expose object values hidden state notifications and updates":
    let
      view = newCascadingView(frame = rect(0, 0, 360, 160))
      signals = newCascadingSignalSpy()
      notificationSpy = newCascadingNotificationSpy()
      center = sharedNotificationCenter()

    signals.observeProtocol(view, CascadingEvents)
    center.connect(notificationPosted, notificationSpy, rememberCascadingNotification)
    try:
      view.cascadingItems = [
        cascadeItem("root", objectValue = toObj("Root")),
        cascadeItem("hidden", "Hidden", hidden = true),
        cascadeItem(
          "child", parentIdentifier = "root", objectValue = toObj(42), leaf = true
        ),
      ]

      let firstColumn = view.tableViewForColumn(0)
      check firstColumn.rowCount == 1
      check firstColumn.tableCellText(0, firstColumn.columnAt(0)) == "Root"
      check firstColumn.tableCellObjectValue(0, firstColumn.columnAt(0)).requireString() ==
        "Root"
      check view.cascadingItemObjectValue("child").requireInt() == 42

      view.selectItem(0, 0)
      check view.selectedPath == @["root"]
      check view.columnCount == 2
      check notificationSpy.notifications[^1].kind == nkSelectionDidChange
      check notificationSpy.notifications[^1].sender == DynamicAgent(view)
      check notificationSpy.notifications[^1].payload.selection.change == sckCascading
      check notificationSpy.notifications[^1].payload.selection.selectedIdentifiers ==
        @["root"]

      view.insertCascadingItems(
        "root", 1, [cascadeItem("second", objectValue = toObj("Second"), leaf = true)]
      )
      check view.tableViewForColumn(1).rowCount == 2
      check signals.updates.len == 1
      check signals.updates[0].kind == ctukInsert
      check signals.updates[0].parentIdentifier == "root"
      check signals.updates[0].identifiers == @["second"]
      check notificationSpy.notifications[^1].kind == nkModelMutationDidChange
      check notificationSpy.notifications[^1].payload.model.mutation == mmkTreeChanged
      check notificationSpy.notifications[^1].payload.model.identifiers == @["second"]

      view.selectItem(1, 0)
      check view.selectedPath == @["root", "child"]
      check view.removeCascadingItem("child")
      check view.selectedPath == @["root"]
      check view.tableViewForColumn(1).rowCount == 1
      check signals.updates[0].kind == ctukRemove
      check signals.updates[0].identifiers == @["child"]
      check signals.changed >= 3
    finally:
      center.disconnect(
        notificationPosted, notificationSpy, rememberCascadingNotification
      )

  test "tree controller binding refreshes cascading columns by item identity":
    let
      controller = newTreeController(
        [
          modelTreeItem(modelItem("root", objectValue = toObj("Root"))),
          modelTreeItem(
            modelItem("child", objectValue = toObj("Child")),
            parentIdentifier = "root",
            leaf = true,
          ),
        ]
      )
      view = newCascadingView(frame = rect(0, 0, 360, 160))

    bindCascadingView(view, controller)
    view.selectItem(0, 0)
    view.selectItem(1, 0)
    check view.selectedPath == @["root", "child"]
    check view.cascadingItemObjectValue("child").requireString() == "Child"

    controller.addItem(
      modelTreeItem(
        modelItem("second", objectValue = toObj("Second")),
        parentIdentifier = "root",
        leaf = true,
      )
    )
    check view.tableViewForColumn(1).rowCount == 2
    check view.indexOfChildIdentifier("root", "second") == 1
    check view.cascadingItemObjectValue("second").requireString() == "Second"

    check controller.removeItem("child")
    check view.selectedPath == @["root"]
    check view.tableViewForColumn(1).rowCount == 1

  test "columns overflow into horizontal scroll content":
    let
      root = newView(frame = rect(0, 0, 380, 120))
      view = newCascadingView(frame = rect(0, 0, 380, 120))

    view.columnWidth = 170.0
    view.minColumnWidth = 120.0
    view.cascadingItems = [
      cascadeItem("root", "Root"),
      cascadeItem("child", "Child", parentIdentifier = "root"),
      cascadeItem("grandchild", "Grandchild", parentIdentifier = "child", leaf = true),
    ]
    root.addSubview(view)
    view.selectItem(0, 0)
    view.selectItem(1, 0)
    discard buildRenders(root)

    check view.columnCount == 3
    check view.scrollView().hasHorizontalScroller
    check view.scrollView().documentView().frame.size.width > view.bounds().size.width
    check view.scrollView().maximumContentOffset().x > 0.0'f32
    check view.tableViewForColumn(0).frame.size.width == view.columnWidth()
    check view.tableViewForColumn(2).frame().maxX > view.bounds().maxX

    for columnIndex in 0 ..< view.columnCount:
      let
        tableView = view.tableViewForColumn(columnIndex)
        column = tableView.columnAt(0)
        viewportWidth = tableView.scrollView().viewportSize().width

      check column.width() == viewportWidth
      check tableView.contentView().frame.size.width == viewportWidth

  test "columns expand to fit their longest item title":
    let
      root = newView(frame = rect(0, 0, 900, 120))
      view = newCascadingView(frame = rect(0, 0, 900, 120))
      longTitle = "A Particularly Long Font Family Name That Must Remain Visible"

    view.columnWidth = 100.0
    view.cascadingItems = [
      cascadeItem("language", "Language"),
      cascadeItem("family", longTitle, parentIdentifier = "language", leaf = true),
    ]
    root.addSubview(view)
    view.selectItem(0, 0)
    let renders = buildRenders(root)
    let
      firstWidth = view.tableViewForColumn(0).frame.size.width
      secondWidth = view.tableViewForColumn(1).frame.size.width
      fittingWidth = View(view).sizeThatFits().width

    check firstWidth >= view.columnWidth()
    check firstWidth < secondWidth
    check secondWidth > view.columnWidth()
    check fittingWidth.nearlyEqual(firstWidth + view.columnSpacing() + secondWidth)
    var titleFits = false
    for hit in renders[DefaultDrawLevel].collectDebugFigs():
      let node = hit.node
      if node.kind == nkText and node.renderedText() == longTitle:
        titleFits =
          node.textLayout.glyphCount() > 0 and
          node.textLayout.bounding.w <= hit.bounds.w + 1.0'f32
    check titleFits

    view.cascadingItems = [
      cascadeItem("language", "Language"),
      cascadeItem("family", "Short", parentIdentifier = "language", leaf = true),
    ]
    discard buildRenders(root)

    let shortenedWidth = view.tableViewForColumn(1).frame.size.width
    check shortenedWidth >= view.columnWidth()
    check shortenedWidth < secondWidth

  test "columns can fit the viewport instead of scrolling horizontally":
    let
      root = newView(frame = rect(0, 0, 360, 120))
      view = newCascadingView(frame = rect(0, 0, 360, 120))

    view.columnWidth = 170.0
    view.minColumnWidth = 120.0
    view.fitsColumnsToWidth = true
    var items = @[
      cascadeItem("root", "A long root category"),
      cascadeItem("child", "A long font family", parentIdentifier = "root"),
      cascadeItem(
        "grandchild", "A long font face", parentIdentifier = "child", leaf = true
      ),
    ]
    for index in 0 ..< 20:
      items.add cascadeItem(
        "family-" & $index,
        "Additional family " & $index,
        parentIdentifier = "root",
        leaf = true,
      )
    view.cascadingItems = items
    root.addSubview(view)
    let fittedWidth = view.fittingSize().width
    view.selectItem(0, 0)
    view.selectItem(1, 0)
    discard buildRenders(root)

    check view.columnCount == 3
    check view.fittingSize().width == fittedWidth
    check view.scrollView().maximumContentOffset().x == 0.0'f32
    check view.tableViewForColumn(2).frame().maxX <= view.bounds().maxX
    for column in 0 ..< view.columnCount:
      let tableView = view.tableViewForColumn(column)
      check tableView.columnAt(0).width() == tableView.scrollView().viewportSize().width
      check tableView.scrollView().maximumContentOffset().x == 0.0'f32

  test "horizontal scroll moves column chrome and row text together":
    let
      root = newView(frame = rect(0, 0, 300, 120))
      view = newCascadingView(frame = rect(0, 0, 300, 120))

    view.columnWidth = 170.0
    view.cascadingItems = [
      cascadeItem("root", "Root"),
      cascadeItem("child", "Child", parentIdentifier = "root"),
      cascadeItem("grandchild", "Grandchild", parentIdentifier = "child", leaf = true),
    ]
    root.addSubview(view)
    view.selectItem(0, 0)
    view.selectItem(1, 0)
    discard buildRenders(root)

    proc renderPositions(offset: float32): tuple[columnX, textX: float32] =
      view.scrollView().contentOffset = initPoint(offset, 0.0)
      let renders = buildRenders(root)
      let
        list = renders.layers[DefaultDrawLevel]
        tableView = view.tableViewForColumn(0)
        columnRect = tableView.rectToWindow(tableView.bounds())
      result.columnX = list.clippedRectX(columnRect)
      result.textX = list.textNodeX("Root")

    let
      first = renderPositions(40.0)
      second = renderPositions(70.0)

    check first.columnX >= -1000.0'f32
    check first.textX >= -1000.0'f32
    check second.columnX >= -1000.0'f32
    check second.textX >= -1000.0'f32
    check (second.columnX - first.columnX).nearlyEqual(-30.0)
    check (second.textX - first.textX).nearlyEqual(-30.0)
    check (first.textX - first.columnX).nearlyEqual(second.textX - second.columnX)

  test "theming uses cascading roles for surface columns and rows":
    let
      root = newView(frame = rect(0, 0, 260, 120))
      view = newCascadingView(frame = rect(0, 0, 260, 120))
      surfaceFill = color(0.11, 0.02, 0.18, 1.0)
      columnFill = color(0.25, 0.14, 0.34, 1.0)
      scrollerFill = color(0.10, 0.03, 0.14, 1.0)
      selectedFill = color(0.80, 0.10, 0.72, 1.0)
      selectedText = color(0.94, 0.98, 1.0, 1.0)

    var builder = initThemeBuilder(initTheme())

    builder[
      initStyleSelector(srCascadingView, classes = @["project-browser"]), StyleFill
    ] = surfaceFill

    builder[
      initStyleSelector(srCascadingColumn, classes = @["project-browser"]), StyleFill
    ] = columnFill

    builder[
      initStyleSelector(srCascadingScroller, classes = @["project-browser"]), StyleFill
    ] = scrollerFill

    builder[
      initStyleSelector(
        srCascadingRowItem, {ssSelected}, classes = @["project-browser"]
      ),
      StyleFill,
    ] = selectedFill

    builder[
      initStyleSelector(
        srCascadingRowItem, {ssSelected}, classes = @["project-browser"]
      ),
      StyleTextColor,
    ] = selectedText

    view.columnWidth = 120.0
    view.styleClasses = @["project-browser"]
    view.cascadingItems = [
      cascadeItem("parent", "Parent"),
      cascadeItem("leaf", "Leaf", leaf = true),
      cascadeItem("child", "Child", parentIdentifier = "parent", leaf = true),
    ]
    root.addSubview(view)
    view.selectItem(0, 0)
    let firstColumn = view.tableViewForColumn(0)
    firstColumn.scrollView().autohidesScrollers = false

    let
      renders = buildRenders(root, initAppearance(builder.finish()))
      list = renders.layers[DefaultDrawLevel]
      surfaceRect = view.rectToWindow(view.bounds())
      firstColumnRect = firstColumn.rectToWindow(firstColumn.bounds())
      selectedRow = firstColumn.rectToWindow(firstColumn.rowItemRect(0))
      scrollerRect = firstColumn.scrollView().rectToWindow(
          firstColumn.scrollView().verticalScrollerRect()
        )
      transparent = color(0.0, 0.0, 0.0, 0.0)

    check firstColumn.tableRole == srCascadingColumn
    check firstColumn.rowItemRole == srCascadingRowItem
    check firstColumn.scrollView().scrollViewRole == srCascadingScrollView
    check firstColumn.scrollView().scrollerRole == srCascadingScroller
    check view.cascadeScrollView().background() == transparent
    check firstColumn.scrollView().background() == transparent
    check firstColumn.styleClasses() == @["project-browser"]
    check list.hasFilledRect(surfaceRect, surfaceFill)
    check list.hasFilledRect(firstColumnRect, columnFill)
    check list.hasFilledRect(scrollerRect, scrollerFill)
    check list.hasFilledRect(selectedRow, selectedFill)

    var selectedTextFound = false
    for hit in list.collectDebugFigs():
      let node = hit.node
      if node.kind == nkText and node.renderedText() == "Parent" and
          node.textLayout.spanColors.len > 0 and
          node.textLayout.spanColors[0].kind == flColor and
          node.textLayout.spanColors[0].color == selectedText.rgba:
        selectedTextFound = true
    check selectedTextFound

  test "rows with children render right disclosure arrows":
    let
      root = newView(frame = rect(0, 0, 220, 120))
      view = newCascadingView(frame = rect(0, 0, 220, 120))

    view.columnWidth = 180.0
    view.cascadingItems = [
      cascadeItem("parent", "Parent"),
      cascadeItem("leaf", "Leaf", leaf = true),
      cascadeItem("child", "Child", parentIdentifier = "parent", leaf = true),
    ]
    root.addSubview(view)
    discard buildRenders(root)

    let
      renders = buildRenders(root)
      list = renders.layers[DefaultDrawLevel]
      tableView = view.tableViewForColumn(0)
      parentRow = tableView.rectToWindow(tableView.rowItemRect(0))
      leafRow = tableView.rectToWindow(tableView.rowItemRect(1))

    check list.rightTriangleBarCount(parentRow) == 3
    check list.rightTriangleBarCount(leafRow) == 0

  test "left and right arrows move focus between visible columns":
    let
      window = newWindow("Cascading keyboard", frame = rect(0, 0, 360, 160))
      root = newView(frame = rect(0, 0, 360, 160))
      view = newCascadingView(frame = rect(0, 0, 360, 160))

    view.cascadingItems = [
      cascadeItem("project", "Project"),
      cascadeItem("src", "src", parentIdentifier = "project"),
      cascadeItem("main", "main.nim", parentIdentifier = "src", leaf = true),
    ]
    root.addSubview(view)
    window.setContentView(root)

    view.selectItem(0, 0)
    check view.columnCount == 2
    let
      firstColumn = view.tableViewForColumn(0)
      secondColumn = view.tableViewForColumn(1)

    check window.makeFirstResponder(firstColumn)
    check window.firstResponder == firstColumn
    check window.pressKey(keyArrowRight)
    check window.firstResponder == secondColumn
    check secondColumn.selectedIndex == 0
    check view.selectedPath == @["project", "src"]
    check view.columnCount == 3
    check view.scrollView().contentOffset().x > 0.0'f32
    check window.pressKey(keyArrowLeft)
    check window.firstResponder == firstColumn
    check secondColumn.selectedIndex == -1
    check view.selectedPath == @["project"]
    check view.columnCount == 2
    check view.scrollView().contentOffset().x == 0.0'f32
    check not window.pressKey(keyArrowLeft)
    check window.firstResponder == firstColumn
