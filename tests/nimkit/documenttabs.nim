import std/[strutils, unicode, unittest]

import sigils/core

import figdraw

import merenda/nimkit
import merenda/nimkit/core/types as nimkitTypes
from merenda/nimkit/view/viewgeometry import setFrameFromLayout

type
  DocumentTabDelegateSpy = ref object of Responder
    denySelect: string
    denyClose: string
    onCloseApproval: proc(tabs: DocumentTabs) {.closure.}
    denyMoveTo: int
    shouldSelectCount: int
    didSelectCount: int
    didDoubleClickCount: int
    shouldCloseCount: int
    didCloseCount: int
    shouldMoveCount: int
    didMoveCount: int
    dragBeginCount: int
    dragChangeCount: int
    dragEndCount: int
    lastItem: DocumentTabItem
    lastDragInfo: DocumentTabDragInfo
    lastIndex: int
    lastFromIndex: int
    lastToIndex: int

  DocumentTabSignalSpy = ref object of Responder
    changingCount: int
    changedCount: int
    willCloseCount: int
    didCloseCount: int
    willMoveCount: int
    didMoveCount: int
    scrollCount: int
    dragBeginCount: int
    dragChangeCount: int
    dragEndCount: int
    lastItem: DocumentTabItem
    lastDragInfo: DocumentTabDragInfo
    lastIndex: int
    lastFromIndex: int
    lastToIndex: int
    lastOffset: float32

  DocumentTabModelDataSourceSpy = ref object of Responder
    models: seq[DocumentTabModel]

  DocumentTabChromeSpy = ref object of Chrome

const DocumentTabChromeName = "document-tabs-test-chrome"

let
  DocumentTabChromeFill = fill(color(0.18, 0.62, 0.92, 1.0))
  DocumentTabBarChromeFill = fill(color(0.12, 0.16, 0.24, 1.0))
  DocumentTabButtonChromeFill = fill(color(0.72, 0.20, 0.50, 1.0))
  DocumentTabButtonThemeFill = fill(color(0.22, 0.48, 0.74, 1.0))
  SpecialDocumentTabFill = fill(color(0.92, 0.80, 0.22, 1.0))

protocol DocumentTabDelegateSpyMethods of DocumentTabsDelegate:
  method shouldSelectDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, item: DocumentTabItem
  ): bool =
    discard tabs
    inc spy.shouldSelectCount
    item.identifier != spy.denySelect

  method didSelectDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, item: DocumentTabItem
  ) =
    discard tabs
    inc spy.didSelectCount
    spy.lastItem = item

  method didDoubleClickDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, item: DocumentTabItem
  ) =
    discard tabs
    inc spy.didDoubleClickCount
    spy.lastItem = item

  method shouldCloseDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, item: DocumentTabItem, index: int
  ): bool =
    discard index
    inc spy.shouldCloseCount
    if not spy.onCloseApproval.isNil:
      spy.onCloseApproval(tabs)
    item.identifier != spy.denyClose

  method didCloseDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, item: DocumentTabItem, index: int
  ) =
    discard tabs
    inc spy.didCloseCount
    spy.lastItem = item
    spy.lastIndex = index

  method shouldMoveDocumentTab(
      spy: DocumentTabDelegateSpy,
      tabs: DocumentTabs,
      item: DocumentTabItem,
      fromIndex: int,
      toIndex: int,
  ): bool =
    discard tabs
    discard item
    discard fromIndex
    inc spy.shouldMoveCount
    toIndex != spy.denyMoveTo

  method didMoveDocumentTab(
      spy: DocumentTabDelegateSpy,
      tabs: DocumentTabs,
      item: DocumentTabItem,
      fromIndex: int,
      toIndex: int,
  ) =
    discard tabs
    inc spy.didMoveCount
    spy.lastItem = item
    spy.lastFromIndex = fromIndex
    spy.lastToIndex = toIndex

  method didBeginDraggingDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, info: DocumentTabDragInfo
  ) =
    discard tabs
    inc spy.dragBeginCount
    spy.lastDragInfo = info

  method didDragDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, info: DocumentTabDragInfo
  ) =
    discard tabs
    inc spy.dragChangeCount
    spy.lastDragInfo = info

  method didEndDraggingDocumentTab(
      spy: DocumentTabDelegateSpy, tabs: DocumentTabs, info: DocumentTabDragInfo
  ) =
    discard tabs
    inc spy.dragEndCount
    spy.lastDragInfo = info

protocol DocumentTabModelDataSourceSpyMethods of DocumentTabsDataSource:
  method documentTabCount(spy: DocumentTabModelDataSourceSpy, tabs: DocumentTabs): int =
    discard tabs
    spy.models.len

  method documentTabModelAtIndex(
      spy: DocumentTabModelDataSourceSpy, tabs: DocumentTabs, index: int
  ): DocumentTabModel =
    discard tabs
    spy.models[index]

protocol DocumentTabSignalSpyEvents from DocumentTabSignalSpy:
  includes DocumentTabsEvents

  proc documentTabSelectionIsChanging(
      spy: DocumentTabSignalSpy, sender: DynamicAgent
  ) {.slot.} =
    discard sender
    inc spy.changingCount

  proc documentTabDraggingDidBegin(
      spy: DocumentTabSignalSpy, info: DocumentTabDragInfo
  ) {.slot.} =
    inc spy.dragBeginCount
    spy.lastDragInfo = info

  proc documentTabDraggingDidChange(
      spy: DocumentTabSignalSpy, info: DocumentTabDragInfo
  ) {.slot.} =
    inc spy.dragChangeCount
    spy.lastDragInfo = info

  proc documentTabDraggingDidEnd(
      spy: DocumentTabSignalSpy, info: DocumentTabDragInfo
  ) {.slot.} =
    inc spy.dragEndCount
    spy.lastDragInfo = info

  proc documentTabSelectionDidChange(
      spy: DocumentTabSignalSpy, sender: DynamicAgent
  ) {.slot.} =
    discard sender
    inc spy.changedCount

  proc documentTabWillClose(
      spy: DocumentTabSignalSpy, item: DocumentTabItem, index: int
  ) {.slot.} =
    inc spy.willCloseCount
    spy.lastItem = item
    spy.lastIndex = index

  proc documentTabDidClose(
      spy: DocumentTabSignalSpy, item: DocumentTabItem, index: int
  ) {.slot.} =
    inc spy.didCloseCount
    spy.lastItem = item
    spy.lastIndex = index

  proc documentTabWillMove(
      spy: DocumentTabSignalSpy, item: DocumentTabItem, fromIndex: int, toIndex: int
  ) {.slot.} =
    inc spy.willMoveCount
    spy.lastItem = item
    spy.lastFromIndex = fromIndex
    spy.lastToIndex = toIndex

  proc documentTabDidMove(
      spy: DocumentTabSignalSpy, item: DocumentTabItem, fromIndex: int, toIndex: int
  ) {.slot.} =
    inc spy.didMoveCount
    spy.lastItem = item
    spy.lastFromIndex = fromIndex
    spy.lastToIndex = toIndex

  proc documentTabsDidScroll(spy: DocumentTabSignalSpy, offset: float32) {.slot.} =
    inc spy.scrollCount
    spy.lastOffset = offset

protocol DocumentTabChromeSpyMethods of ChromeProtocol:
  method chromeFillFor(chrome: DocumentTabChromeSpy, context: ChromeContext): Fill =
    discard chrome
    case context.role
    of crDocumentTab:
      if ssSelected in context.states: DocumentTabChromeFill else: context.baseFill
    of crDocumentTabBar:
      DocumentTabBarChromeFill
    of crDocumentTabButton:
      DocumentTabButtonChromeFill
    else:
      context.baseFill

proc newDelegateSpy(): DocumentTabDelegateSpy =
  result = DocumentTabDelegateSpy(denyMoveTo: -1)
  initResponder(result)
  discard result.withProtocol(DocumentTabDelegateSpyMethods)

proc newSignalSpy(): DocumentTabSignalSpy =
  result = DocumentTabSignalSpy()
  initResponder(result)
  result = result.withProto()

proc newModelDataSourceSpy(
    models: openArray[DocumentTabModel]
): DocumentTabModelDataSourceSpy =
  result = DocumentTabModelDataSourceSpy(models: @models)
  initResponder(result)
  discard result.withProtocol(DocumentTabModelDataSourceSpyMethods)

proc newDocumentTabChromeSpy(): Chrome =
  let chrome = DocumentTabChromeSpy()
  discard chrome.withProtocol(DocumentTabChromeSpyMethods)
  Chrome(chrome)

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

func hasDrawableOp(node: Fig, kind: DrawableKind): bool =
  if node.kind != nkDrawable:
    return
  for op in node.drawOps:
    if op.kind == kind:
      return true

proc renderedRect(node: Fig): nimkitTypes.Rect =
  nimkitTypes.rect(
    node.screenBox.x.float32, node.screenBox.y.float32, node.screenBox.w.float32,
    node.screenBox.h.float32,
  )

proc rectsClose(left, right: nimkitTypes.Rect): bool =
  abs(left.origin.x - right.origin.x) <= 0.01'f32 and
    abs(left.origin.y - right.origin.y) <= 0.01'f32 and
    abs(left.size.width - right.size.width) <= 0.01'f32 and
    abs(left.size.height - right.size.height) <= 0.01'f32

func center(rect: nimkitTypes.Rect): nimkitTypes.Point =
  initPoint(
    rect.origin.x + rect.size.width / 2.0'f32,
    rect.origin.y + rect.size.height / 2.0'f32,
  )

suite "nimkit document tabs":
  test "mutable tab item changes intrinsic size without a reload":
    let tabs = newDocumentTabs(frame = rect(0, 0, 1200, 48))
    let item = newDocumentTabItem("Short", "doc")
    discard tabs.add(item)
    let before = tabs.resolvedIntrinsicContentSize()
    item.title = "A considerably longer document tab title for intrinsic measurement"
    check tabs.resolvedIntrinsicContentSize().width > before.width

  test "document tab models back metadata identity selection and ordering":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 420, 34))
      represented = newResponder()
      accent = color(0.80, 0.12, 0.36, 1.0)

    tabs.models = [
      initDocumentTabModel(
        "doc-a",
        "Alpha",
        objectValue = toObj("alpha"),
        modified = true,
        style = dtsUnderline,
        accentColor = accent,
        tooltip = "Alpha document",
        representedObject = DynamicAgent(represented),
      ),
      initDocumentTabModel("hidden", "Hidden", hidden = true),
      initDocumentTabModel("doc-b", "Beta", enabled = false, closeable = false),
    ]

    check tabs.len == 2
    check tabs.models.len == 3
    check tabs.identifiers() == @["doc-a", "doc-b"]
    check tabs[0.Natural].identifier == "doc-a"
    check tabs[0.Natural].objectValue.requireString() == "alpha"
    check tabs[0.Natural].modified
    check tabs[0.Natural].style == dtsUnderline
    check tabs[0.Natural].accentColor == accent
    check tabs[0.Natural].toolTip == "Alpha document"
    check tabs[0.Natural].representedObject == DynamicAgent(represented)
    check tabs["hidden"].isNil
    check tabs.find("doc-b") == 1
    check tabs.selectedIdentifier == "doc-a"
    tabs.selectedIdentifier = "doc-b"
    check tabs.selectedIdentifier == "doc-a"

    discard tabs.add(initDocumentTabModel("doc-c", "Gamma"))
    tabs.selectedItem = tabs["doc-c"]
    let state = tabs.snapshot()
    check state.selectedIdentifier == "doc-c"
    check state.orderedIdentifiers == @["doc-a", "doc-b", "doc-c"]

    check tabs.move(2, 0)
    check tabs.identifiers() == @["doc-c", "doc-a", "doc-b"]
    check tabs.models[0].identifier == "doc-c"

    tabs.restoreState(state)
    check tabs.identifiers() == @["doc-a", "doc-b", "doc-c"]
    check tabs.selectedIdentifier == "doc-c"

    check tabs.delete(tabs.find("doc-a"))
    check tabs["doc-a"].isNil
    for model in tabs.models:
      check model.identifier != "doc-a"

  test "document tab style classes can select an italic typeface":
    let tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
    var builder = initThemeBuilder(initTheme())
    let previewSelector = initStyleSelector(srDocumentTab, classes = @["preview"])
    builder[previewSelector, StyleFontSlant] = styleKeyword(fsItalic)
    let appearance = initAppearance(builder.finish())
    tabs.appearance = appearance
    tabs.models =
      [initDocumentTabModel("preview", "Preview", styleClasses = ["preview"])]

    let textStyle = appearance.resolveTextStyle(
      controlStyle(srDocumentTab, classes = @["preview"]),
      color(0.0, 0.0, 0.0, 1.0),
      insets(0.0),
    )

    check tabs[0.Natural].styleClasses == @["preview"]
    check tabs.models[0].styleClasses == @["preview"]
    check textStyle.fontSlant == fsItalic
    let typefaceInfo = getTypefaceInfo(textStyle.textFont.font.typefaceId)
    check typefaceInfo.italic or typefaceInfo.oblique

  test "document tab data sources reload and preserve selected identifiers":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 420, 34))
      source = newModelDataSourceSpy(
        [
          initDocumentTabModel("draft", "Draft"),
          initDocumentTabModel("published", "Published"),
          initDocumentTabModel("archived", "Archived", hidden = true),
        ]
      )

    tabs.dataSource = source
    check tabs.len == 2
    check tabs.identifiers() == @["draft", "published"]
    check tabs.find("published") == 1
    tabs.selectedIdentifier = "published"
    check tabs.selectedIdentifier == "published"

    source.models = @[
      initDocumentTabModel("published", "Published Updated"),
      initDocumentTabModel("archived", "Archived", hidden = true),
      initDocumentTabModel("draft", "Draft"),
    ]
    check tabs.find("published") == 1
    tabs.reloadData()

    check tabs.len == 2
    check tabs.find("published") == 0
    check tabs.find("archived") == -1
    check tabs.find("draft") == 1
    check tabs.find(tabs[1]) == 1
    check tabs[0.Natural].title == "Published Updated"
    check tabs.selectedIdentifier == "published"
    check tabs.selectedIndex == 0

  test "document tabs expose dynamic items and selectable styles":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      item = newDocumentTabItem(
        "A very long document title that needs clipping", "long", style = dtsRounded
      )

    discard tabs.add(item)
    let roundedWidth = tabs.tabRect(0).size.width

    item.style = dtsCompact
    item.modified = true
    item.title = "Compact changed title"
    tabs.refreshLayout()

    check tabs.len == 1
    check tabs[0] == item
    check tabs.selectedItem == item
    check tabs.tabRect(0).size.width < roundedWidth
    check item.modified

    discard tabs.add(newDocumentTabItem("Underline", "underline", style = dtsUnderline))
    check tabs.contentWidth() > tabs.tabRect(0).size.width

  test "tab tooltips follow the item under the pointer":
    let tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
    let item = newDocumentTabItem("notes.nim", "notes")
    item.toolTip = "/tmp/notes.nim"
    discard tabs.add(item)
    let frame = tabs.tabRect(0)
    check tabs.toolTipAtPoint(initPoint(frame.x + 4, frame.y + 4)) == "/tmp/notes.nim"

  test "document tabs reserve width for titles and stateful font sizes":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 1200, 48))
      short = newDocumentTabItem("Log", "log")
      long = newDocumentTabItem("sam_inference_server", "server")

    var builder = initThemeBuilder(initTheme())
    builder[srDocumentTab, StyleFontSize] = DefaultFontSize
    builder[srDocumentTab, {ssSelected}, StyleFontSize] = 32.0
    let
      appearance = initAppearance(builder.finish())
      selectedContext = controlStyle(srDocumentTab, {ssSelected})
      selectedTextStyle = appearance.resolveTextStyle(
        selectedContext, color(0.0, 0.0, 0.0, 1.0), insets(0.0)
      )
      selectedTitleWidth = textNaturalSize(long.title, selectedTextStyle).width

    tabs.appearance = appearance
    discard tabs.add(short)
    discard tabs.add(long)

    check tabs.tabRect(1).size.width > tabs.tabRect(0).size.width
    check tabs.tabRect(1).size.width > selectedTitleWidth

  test "document tab rendering ellipsizes titles constrained by theme width":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      title = "A document title much longer than the themed maximum width"

    discard tabs.add(newDocumentTabItem(title, "long-title"))

    let renders = buildRenders(tabs)
    var renderedTitle = ""
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkText:
        let text = node.renderedText()
        if text.startsWith("A document"):
          renderedTitle = text
          break

    check renderedTitle.len > 0
    check renderedTitle != title
    check renderedTitle.endsWith("…")

  test "document tabs can move an item all the way to the front":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 420, 34))
      first = newDocumentTabItem("First", "first")
      second = newDocumentTabItem("Second", "second")
      third = newDocumentTabItem("Third", "third")

    discard tabs.add(first)
    discard tabs.add(second)
    discard tabs.add(third)
    tabs.selectedItem = third

    check tabs.move(2, 0)
    check tabs[0] == third
    check tabs[1] == first
    check tabs.selectedItem == third
    check tabs.selectedIndex() == 0

  test "document tab selection accent stays inside the tab":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      selectedAccent = color(0.84, 0.12, 0.28, 1.0)
      modifiedAccent = color(0.12, 0.68, 0.34, 1.0)
      selected = newDocumentTabItem("Selected", "selected")
      modified = newDocumentTabItem("Modified", "modified")

    selected.accentColor = selectedAccent
    modified.accentColor = modifiedAccent
    modified.modified = true
    discard tabs.add(selected)
    discard tabs.add(modified)

    let
      renders = buildRenders(tabs)
      selectedRect = tabs.tabRect(0)
      selectedAccentFill =
        fill(color(selectedAccent.r, selectedAccent.g, selectedAccent.b, 0.72))
    var
      selectedAccentRect: nimkitTypes.Rect
      modifiedDotFound = false
      modifiedAccentRectFound = false

    for node in renders[DefaultDrawLevel].nodes:
      if node.fill == selectedAccentFill and node.kind == nkRectangle:
        selectedAccentRect = node.renderedRect()
      elif node.fill == fill(modifiedAccent):
        if node.kind == nkRectangle:
          modifiedAccentRectFound = true
        elif node.kind == nkDrawable:
          for op in node.drawOps:
            if op.kind == dkCircle:
              modifiedDotFound = true

    check not selectedAccentRect.isEmpty
    check selectedAccentRect.minX > selectedRect.minX
    check selectedAccentRect.minY > selectedRect.minY
    check selectedAccentRect.maxX < selectedRect.maxX
    check selectedAccentRect.maxY < selectedRect.maxY
    check selectedAccentRect.size.width > selectedAccentRect.size.height
    check selectedAccentRect.size.width < selectedRect.size.width
    check selectedAccentRect.size.height == 2.0'f32
    check modifiedDotFound
    check not modifiedAccentRectFound

    tabs.selectedItem = modified
    check tabs.selectedItem == modified
    let
      modifiedRenders = buildRenders(tabs)
      softenedModifiedAccent =
        fill(color(modifiedAccent.r, modifiedAccent.g, modifiedAccent.b, 0.52))
    var softenedModifiedAccentFound = false
    for node in modifiedRenders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill == softenedModifiedAccent:
        softenedModifiedAccentFound = true
        break
    check softenedModifiedAccentFound

  test "document tab default accents resolve from the theme palette":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      selected = newDocumentTabItem("Selected", "selected")
      modified = newDocumentTabItem("Modified", "modified")
      themeAccent = color(0.90, 0.28, 0.54, 0.94)

    modified.modified = true
    discard tabs.add(selected)
    discard tabs.add(modified)

    var builder = initThemeBuilder(initTheme())
    builder["accent"] = themeAccent
    let
      renders = buildRenders(tabs, initAppearance(builder.finish()))
      selectedAccentFill = fill(
        color(themeAccent.r, themeAccent.g, themeAccent.b, themeAccent.a * 0.72'f32)
      )
      modifiedDotFill = fill(themeAccent)
    var
      selectedAccentFound = false
      modifiedDotFound = false

    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill == selectedAccentFill:
        selectedAccentFound = true
      elif node.kind == nkDrawable and node.fill == modifiedDotFill:
        for op in node.drawOps:
          if op.kind == dkCircle:
            modifiedDotFound = true

    check selected.accentColor.a == 0.0'f32
    check modified.accentColor.a == 0.0'f32
    check selectedAccentFound
    check modifiedDotFound

  test "document tab themes control every selection indicator edge":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      selected = newDocumentTabItem("Selected", "selected")
      indicatorFill = fill(color(0.76, 0.16, 0.58, 1.0))
      indicatorInsets = insets(4.0, 9.0, 5.0, 11.0)
      indicatorSize = 3.0'f32

    discard tabs.add(selected)

    for position in [dtipTop, dtipBottom, dtipLeft, dtipRight, dtipNone]:
      var builder = initThemeBuilder(initTheme())
      builder[srDocumentTab, StyleSelectionIndicatorPosition] = styleKeyword(position)
      builder[srDocumentTab, StyleSelectionIndicatorFill] = indicatorFill
      builder[srDocumentTab, StyleSelectionIndicatorInsets] = indicatorInsets
      builder[srDocumentTab, StyleSelectionIndicatorSize] = indicatorSize
      builder[srDocumentTab, StyleSelectionIndicatorCornerRadius] = 0.5

      let
        renders = buildRenders(tabs, initAppearance(builder.finish()))
        tabRect = tabs.tabRect(0)
        available = tabRect.inset(indicatorInsets)
      var indicatorRect: nimkitTypes.Rect
      for node in renders[DefaultDrawLevel].nodes:
        if node.kind == nkRectangle and node.fill == indicatorFill:
          indicatorRect = node.renderedRect()
          break

      case position
      of dtipNone:
        check indicatorRect.isEmpty
      of dtipTop:
        check indicatorRect.rectsClose(
          rect(available.minX, available.minY, available.size.width, indicatorSize)
        )
      of dtipBottom:
        check indicatorRect.rectsClose(
          rect(
            available.minX,
            available.maxY - indicatorSize,
            available.size.width,
            indicatorSize,
          )
        )
      of dtipLeft:
        check indicatorRect.rectsClose(
          rect(available.minX, available.minY, indicatorSize, available.size.height)
        )
      of dtipRight:
        check indicatorRect.rectsClose(
          rect(
            available.maxX - indicatorSize,
            available.minY,
            indicatorSize,
            available.size.height,
          )
        )

  test "document tab themes control the close button side":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      selected = newDocumentTabItem("Selected", "selected")

    discard tabs.add(selected)

    proc closeMarkRect(theme: Theme): nimkitTypes.Rect =
      let renders = buildRenders(tabs, initAppearance(theme))
      for node in renders[DefaultDrawLevel].nodes:
        if node.hasDrawableOp(dkLine):
          return node.renderedRect()

    let tabRect = tabs.tabRect(0)
    for side in [dtcbLeft, dtcbRight]:
      var builder = initThemeBuilder(initTheme())
      builder[srDocumentTab, StyleCloseButtonPosition] = styleKeyword(side)
      let mark = closeMarkRect(builder.finish())
      require mark.size.width > 0
      require mark.size.height > 0
      if side == dtcbLeft:
        check mark.center().x < tabRect.center().x
      else:
        check mark.center().x > tabRect.center().x

  test "document tab close marks use centered vector lines":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      selected = newDocumentTabItem("Selected", "selected")
    discard tabs.add(selected)

    let
      renders = buildRenders(tabs)
      tabCenter = tabs.tabRect(0).center()
    var
      markRects: seq[nimkitTypes.Rect]
      closeTextFound = false
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkText and node.renderedText() in ["x", "×"]:
        closeTextFound = true
      elif node.hasDrawableOp(dkLine):
        markRects.add node.renderedRect()
        check node.drawStroke.weight > 0.0'f32

    require markRects.len == 2
    check not closeTextFound
    for markRect in markRects:
      check abs(markRect.center().y - tabCenter.y) <= 0.01'f32
    check abs(markRects[0].center().x - markRects[1].center().x) <= 0.01'f32
    check abs(markRects[0].center().y - markRects[1].center().y) <= 0.01'f32

  test "delegates can veto selection closing and moving while signals fire":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 420, 34))
      first = newDocumentTabItem("First", "first")
      second = newDocumentTabItem("Second", "second")
      third = newDocumentTabItem("Third", "third")
      delegate = newDelegateSpy()
      signals = newSignalSpy()

    tabs.delegate = delegate
    signals.observeProtocol(tabs, DocumentTabsEvents)
    discard tabs.add(first)
    discard tabs.add(second)
    discard tabs.add(third)

    delegate.denySelect = "second"
    tabs.selectedItem = second
    check tabs.selectedItem == first
    check delegate.shouldSelectCount == 1
    check signals.changedCount == 0

    delegate.denySelect = ""
    tabs.selectedItem = second
    check tabs.selectedItem == second
    check delegate.didSelectCount == 1
    check signals.changingCount == 1
    check signals.changedCount == 1

    delegate.denyMoveTo = 0
    check not tabs.move(1, 0)
    check delegate.shouldMoveCount == 1
    check signals.didMoveCount == 0

    delegate.denyMoveTo = -1
    check tabs.move(1, 2)
    check tabs[2] == second
    check delegate.didMoveCount == 1
    check signals.willMoveCount == 1
    check signals.didMoveCount == 1
    check signals.lastFromIndex == 1
    check signals.lastToIndex == 2

    delegate.denyClose = "second"
    check not tabs.closeTab(second)
    check tabs.len == 3
    check signals.didCloseCount == 0

    delegate.denyClose = ""
    check tabs.closeTab(second)
    check tabs.len == 2
    check delegate.didCloseCount == 1
    check signals.willCloseCount == 1
    check signals.didCloseCount == 1
    check signals.lastItem == second

  test "close resolves the same tab after delegate reload and reorder":
    let
      tabs = newDocumentTabs()
      first = initDocumentTabModel("first", "First")
      second = initDocumentTabModel("second", "Second")
      delegate = newDelegateSpy()
      signals = newSignalSpy()
    tabs.models = [first, second]
    tabs.delegate = delegate
    signals.observeProtocol(tabs, DocumentTabsEvents)
    delegate.onCloseApproval = proc(strip: DocumentTabs) =
      strip.models = [second, first]

    check tabs.closeTab(tabs[1])
    check tabs.identifiers() == @["first"]
    check signals.lastIndex == 0
    check signals.lastItem.identifier == "second"
    check signals.willCloseCount == 1
    check signals.didCloseCount == 1

  test "deferred completion closes by identifier without requesting approval again":
    let
      tabs = newDocumentTabs()
      delegate = newDelegateSpy()
      signals = newSignalSpy()
    discard tabs.add(newDocumentTabItem("First", "first"))
    discard tabs.add(newDocumentTabItem("Second", "second"))
    tabs.delegate = delegate
    signals.observeProtocol(tabs, DocumentTabsEvents)
    delegate.denyClose = "first"
    check not tabs.closeTab("first")
    check tabs.move(0, 1)
    check tabs.completeClose("first")
    check not tabs.completeClose("first")
    check tabs.identifiers() == @["second"]
    check delegate.shouldCloseCount == 1
    check delegate.didCloseCount == 1
    check signals.willCloseCount == 1
    check signals.didCloseCount == 1

  test "relative selection honors edges and reports a delegate veto":
    let
      tabs = newDocumentTabs()
      delegate = newDelegateSpy()
    discard tabs.add(newDocumentTabItem("First", "first"))
    discard tabs.add(newDocumentTabItem("Second", "second"))
    tabs.delegate = delegate
    check not tabs.selectRelative(-1)
    check tabs.selectRelative(-1, wrap = true)
    check tabs.selectedIdentifier() == "second"
    check not tabs.selectRelative(1)
    delegate.denySelect = "first"
    check not tabs.selectRelative(1, wrap = true)
    check tabs.selectedIdentifier() == "second"
    delegate.denySelect = ""
    check tabs.selectRelative(1, wrap = true)
    check tabs.selectedIdentifier() == "first"

  test "document tab dragging reports a stable item outside the tab bar":
    let
      window = newWindow("Document tab dragging", frame = rect(0, 0, 420, 120))
      root = newView(frame = rect(0, 0, 420, 120))
      tabs = newDocumentTabs(frame = rect(0, 0, 420, 34))
      first = newDocumentTabItem("First", "first")
      delegate = newDelegateSpy()
      signals = newSignalSpy()
    window.setContentView(root)
    root.addSubview(tabs)
    tabs.delegate = delegate
    signals.observeProtocol(tabs, DocumentTabsEvents)
    discard tabs.add(first)
    discard tabs.add(newDocumentTabItem("Second", "second"))

    let
      tabRect = tabs.tabRect(0)
      start = tabs.pointToWindow(tabRect.center())
      outside = tabs.pointToWindow(initPoint(tabRect.center().x + 8.0'f32, 72))
    check window.mouseDownAt(start)
    check window.mouseDraggedAt(outside)
    check window.mouseUpAt(outside)
    check delegate.dragBeginCount == 1
    check delegate.dragChangeCount == 1
    check delegate.dragEndCount == 1
    check delegate.lastDragInfo.item == first
    check delegate.lastDragInfo.initialIndex == 0
    check delegate.lastDragInfo.currentIndex == 0
    check delegate.lastDragInfo.location.y == 72.0'f32
    check signals.dragBeginCount == 1
    check signals.dragChangeCount == 1
    check signals.dragEndCount == 1
    check signals.lastDragInfo.item == first

  test "double clicking a tab selects and notifies its delegate":
    let
      window = newWindow("Document tab double click", frame = rect(0, 0, 420, 120))
      root = newView(frame = rect(0, 0, 420, 120))
      tabs = newDocumentTabs(frame = rect(0, 0, 420, 34))
      delegate = newDelegateSpy()
      first = newDocumentTabItem("First", "first")
      second = newDocumentTabItem("Second", "second")
    window.setContentView(root)
    root.addSubview(tabs)
    tabs.delegate = delegate
    discard tabs.add(first)
    discard tabs.add(second)

    let point = tabs.pointToWindow(tabs.tabRect(1).center())
    check window.mouseDownAt(point, clickCount = 2)
    check window.mouseUpAt(point, clickCount = 2)
    check tabs.selectedItem == second
    check delegate.didSelectCount == 1
    check delegate.didDoubleClickCount == 1
    check delegate.lastItem == second

  test "overflow tabs scroll with buttons and mouse wheel without visible scrollbar":
    let
      window = newWindow("Document tabs overflow", frame = rect(0, 0, 260, 80))
      root = newView(frame = rect(0, 0, 260, 80))
      tabs = newDocumentTabs(frame = rect(10, 10, 220, 34))
      signals = newSignalSpy()

    for index in 0 .. 7:
      discard tabs.add(newDocumentTabItem("Document " & $index, "doc-" & $index))
    signals.observeProtocol(tabs, DocumentTabsEvents)
    root.addSubview(tabs)
    window.setContentView(root)

    check tabs.hasOverflow()
    check not tabs.showsHorizontalScroller()
    check not tabs.scrollButtonRect(dtsbNext).isEmpty

    let nextPoint = tabs.pointToWindow(tabs.scrollButtonRect(dtsbNext).center())
    check window.clickAt(nextPoint)
    check tabs.scrollOffset() > 0.0'f32
    check signals.scrollCount == 1

    let beforeWheel = tabs.scrollOffset()
    check window.scrollWheelAt(tabs.pointToWindow(initPoint(100, 16)), deltaX = 3.0)
    check tabs.scrollOffset() > beforeWheel
    check signals.lastOffset == tabs.scrollOffset()

    tabs.scrollToEnd()
    let maxOffset = tabs.maximumScrollOffset()
    check tabs.scrollOffset() == maxOffset

    let previousPoint = tabs.pointToWindow(tabs.scrollButtonRect(dtsbPrevious).center())
    check window.clickAt(previousPoint)
    check tabs.scrollOffset() < maxOffset

  test "document tabs reset stale scrolling when a pane widens":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 100, 34))
      signals = newSignalSpy()
      title = "native_abi.nim"
    discard tabs.add(newDocumentTabItem(title, "native"))
    discard buildRenders(tabs)
    require tabs.hasOverflow()
    tabs.scrollToEnd()
    discard buildRenders(tabs)
    require tabs.scrollOffset() > 0.0'f32
    signals.observeProtocol(tabs, DocumentTabsEvents)

    tabs.setFrameFromLayout(rect(0, 0, 600, 34))
    let renders = buildRenders(tabs)
    check not tabs.hasOverflow()
    check tabs.scrollOffset() == 0.0'f32
    check tabs.tabRect(0).minX == tabs.viewportRect().minX
    check tabs.tabIndexAtPoint(tabs.tabRect(0).center()) == 0
    check signals.scrollCount == 1
    check signals.lastOffset == 0.0'f32

    var titleFound: bool
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkText and node.renderedText() == title:
        titleFound = true
    check titleFound
    discard buildRenders(tabs)
    check signals.scrollCount == 1

  test "document tabs keep selected headers visible when a pane narrows":
    let tabs = newDocumentTabs(frame = rect(0, 0, 640, 34))
    for index in 0 .. 7:
      discard tabs.add(newDocumentTabItem("Document " & $index, "doc-" & $index))
    tabs.selectedIndex = 7
    require tabs.selectedIndex == 7
    discard buildRenders(tabs)

    tabs.setFrameFromLayout(rect(0, 0, 260, 34))
    discard buildRenders(tabs)
    let
      selectedRect = tabs.tabRect(tabs.selectedIndex())
      viewport = tabs.viewportRect()
    check rectsClose(selectedRect.intersection(viewport), selectedRect)
    check tabs.tabIndexAtPoint(selectedRect.center()) == 7

  test "document tab layout preserves deliberate scrolling at unchanged width":
    let tabs = newDocumentTabs(frame = rect(0, 0, 260, 34))
    for index in 0 .. 7:
      discard tabs.add(newDocumentTabItem("Document " & $index, "doc-" & $index))
    discard buildRenders(tabs)
    tabs.scrollToEnd()
    let offset = tabs.scrollOffset()
    require offset > 0.0'f32

    tabs.setNeedsLayout()
    discard buildRenders(tabs)
    check tabs.selectedIndex() == 0
    check tabs.scrollOffset() == offset

  test "underline tabs mark the selection in themes that hide the indicator":
    proc rectangles(theme: Theme, style: DocumentTabStyle): int =
      let tabs = newDocumentTabs(frame = rect(0, 0, 210, 34))
      tabs.appearance = initAppearance(theme)
      discard tabs.add(newDocumentTabItem("Plan", "plan", style = style))
      for node in buildRenders(tabs)[DefaultDrawLevel].nodes:
        if node.kind == nkRectangle:
          inc result

    # macOS draws the line for both styles; GTK4 only where nothing else shows it.
    let (macos, gtk4) = (initMacOSTheme(), initGtk4Theme())
    check rectangles(gtk4, dtsUnderline) == rectangles(macos, dtsUnderline)
    check rectangles(gtk4, dtsRounded) == rectangles(macos, dtsRounded) - 1

  test "document tab rendering includes visible labels and clipped overflow":
    let tabs = newDocumentTabs(frame = rect(0, 0, 210, 34))
    discard tabs.add(newDocumentTabItem("Plan", "plan", style = dtsRounded))
    discard tabs.add(newDocumentTabItem("Budget", "budget", style = dtsPill))
    discard
      tabs.add(newDocumentTabItem("Long Research Notes", "notes", style = dtsUnderline))

    let renders = buildRenders(tabs)
    var
      planFound = false
      budgetFound = false
      nextFound = false
      closeMarkFound = false
      closeTextFound = false

    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkText:
        let text = node.renderedText()
        if text == "Plan":
          planFound = true
        elif text == "Budget":
          budgetFound = true
        elif text == ">":
          nextFound = true
        elif text in ["x", "×"]:
          closeTextFound = true
      elif node.hasDrawableOp(dkLine):
        closeMarkFound = true

    check planFound
    check budgetFound
    check nextFound
    check closeMarkFound
    check not closeTextFound

  test "document tab scroll buttons resolve document tab button theme fill":
    let tabs = newDocumentTabs(frame = rect(0, 0, 210, 34))
    for index in 0 .. 4:
      discard tabs.add(newDocumentTabItem("Document " & $index))
    tabs.scrollOffset = 10.0'f32

    var builder = initThemeBuilder(initTheme())
    builder[srDocumentTabButton, StyleChrome] = styleKeyword(DefaultChromeName)
    builder[srDocumentTabButton, StyleFill] = DocumentTabButtonThemeFill

    let
      renders = buildRenders(tabs, initAppearance(builder.finish()))
      previousRect = tabs.scrollButtonRect(dtsbPrevious)
      nextRect = tabs.scrollButtonRect(dtsbNext)
    var
      previousButtonFound = false
      nextButtonFound = false

    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill == DocumentTabButtonThemeFill:
        if node.renderedRect().rectsClose(previousRect):
          previousButtonFound = true
        elif node.renderedRect().rectsClose(nextRect):
          nextButtonFound = true

    check previousButtonFound
    check nextButtonFound

  test "document tabs resolve document tab theme roles and chrome":
    let
      tabs = newDocumentTabs(frame = rect(0, 0, 360, 34))
      first = newDocumentTabItem("Primary", "primary")
      special = newDocumentTabItem("Special", "special")

    special.styleId = "special-doc"
    discard tabs.add(first)
    discard tabs.add(special)

    var builder = initThemeBuilder(initAquaTheme())
    builder.installChrome(DocumentTabChromeName, newDocumentTabChromeSpy())
    builder[srDocumentTab, StyleChrome] = styleKeyword(DocumentTabChromeName)
    builder[srDocumentTabBar, StyleChrome] = styleKeyword(DocumentTabChromeName)
    builder[srDocumentTabButton, StyleChrome] = styleKeyword(DocumentTabChromeName)
    builder[initStyleSelector(srDocumentTab, id = "special-doc"), StyleFill] =
      SpecialDocumentTabFill

    let renders = buildRenders(tabs, initAppearance(builder.finish()))
    var
      selectedChromeFound = false
      specialFillFound = false
      barChromeFound = false
      buttonChromeFound = false

    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle:
        if node.fill == DocumentTabChromeFill:
          selectedChromeFound = true
        elif node.fill == SpecialDocumentTabFill:
          specialFillFound = true
        elif node.fill == DocumentTabBarChromeFill:
          barChromeFound = true
        elif node.fill == DocumentTabButtonChromeFill:
          buttonChromeFound = true

    check selectedChromeFound
    check specialFillFound
    check barChromeFound
    check buttonChromeFound
