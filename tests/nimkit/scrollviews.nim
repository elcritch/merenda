import std/[strutils, times, unittest]

import figdraw/debugtools
import figdraw
import ./fixtures/rendergeometry

import merenda/foundation/backrefs
import merenda/nimkit
import merenda/nimkit/core as nimkitSelectors
import merenda/nimkit/core/types as nimkitTypes

type ScrollResizeFixture = object
  root: View
  title: View
  status: View
  scrollView: ScrollView
  controls: View

type NestedScrollFixture = object
  window: Window
  root: View
  parent: ScrollView
  document: View

type OverlayDrawView = ref object of View

type SingleColumnTableSource = ref object of Responder
  rows: seq[string]

protocol SingleColumnTableSourceMethods of TableViewDataSource:
  method numberOfRows(source: SingleColumnTableSource, tableView: TableView): int =
    source.rows.len

  method textForCell(
      source: SingleColumnTableSource,
      tableView: TableView,
      row: int,
      column: TableColumn,
  ): string =
    if row < 0 or row >= source.rows.len:
      ""
    else:
      source.rows[row]

func newSingleColumnTableSource(rows: openArray[string] = []): SingleColumnTableSource =
  SingleColumnTableSource(rows: @rows)

proc newSingleColumnTableView(
    rows: openArray[string] = [], frame: nimkitTypes.Rect = AutoRect
): TableView =
  result = newTableView(frame = frame)
  let source = newSingleColumnTableSource(rows)
  result.showsHeader = false
  result.rowCount = rows.len
  initResponder(source)
  discard source.withProtocol(SingleColumnTableSourceMethods)
  result.dataSource = source

  let column = newTableColumn("singleColumn", "Item", width = 110.0)
  result.addColumn(column)

const GeometryTolerance = 0.01'f32
const OverlayDrawLevel = 75.ZLevel

protocol OverlayDrawing of ViewDrawingProtocol:
  method drawLevel(view: OverlayDrawView): ZLevel =
    OverlayDrawLevel

proc newOverlayDrawView(frame: nimkitTypes.Rect): OverlayDrawView =
  result = OverlayDrawView()
  initViewFields(result, frame)
  discard result.withProtocol(OverlayDrawing)

func nearlyEqual(a, b: float32): bool =
  abs(a - b) <= GeometryTolerance

func insideAxis(track, bounds: nimkitTypes.Rect, axis: LayoutAxis): bool =
  track.axisOrigin(axis) >= bounds.axisOrigin(axis) - GeometryTolerance and
    track.axisMax(axis) <= bounds.axisMax(axis) + GeometryTolerance

proc checkRectNearlyEqual(actual, expected: nimkitTypes.Rect) =
  check actual.origin.x.nearlyEqual(expected.origin.x)
  check actual.origin.y.nearlyEqual(expected.origin.y)
  check actual.size.width.nearlyEqual(expected.size.width)
  check actual.size.height.nearlyEqual(expected.size.height)

proc hasAncestor(list: RenderList, nodeIndex, ancestorIndex: int): bool =
  var current = list.resolvedNodes()[nodeIndex].parent.int
  while current >= 0:
    if current == ancestorIndex:
      return true
    current = list.resolvedNodes()[current].parent.int

proc renderedRect(node: Fig): nimkitTypes.Rect =
  rect(
    node.screenBox.x.float32, node.screenBox.y.float32, node.screenBox.w.float32,
    node.screenBox.h.float32,
  )

proc rectsClose(left, right: nimkitTypes.Rect): bool =
  left.origin.x.nearlyEqual(right.origin.x) and left.origin.y.nearlyEqual(
    right.origin.y
  ) and left.size.width.nearlyEqual(right.size.width) and
    left.size.height.nearlyEqual(right.size.height)

proc childIndexOf(list: RenderList, parentIndex, childIndex: int): int =
  if parentIndex < 0 or childIndex < 0:
    return -1
  result = -1
  var order = 0
  for idx in descendantIndex(list.resolvedNodes(), parentIndex.FigIdx):
    if idx.int == childIndex:
      return order
    inc order

proc findClippedNode(list: RenderList, rect: nimkitTypes.Rect): int =
  result = -1
  for idx, node in list.resolvedNodes():
    if node.kind == nkRectangle and NfClipContent in node.flags and
        node.renderedRect().rectsClose(rect):
      return idx

proc findChildRectNode(
    list: RenderList, parentIndex: int, rect: nimkitTypes.Rect
): int =
  if parentIndex < 0:
    return -1
  result = -1
  for idx, node in list.resolvedNodes():
    if list.isDescendant(idx, parentIndex) and node.kind == nkRectangle and
        node.renderedRect().rectsClose(rect):
      return idx

proc findRectNode(list: RenderList, rect: nimkitTypes.Rect, fillValue: Fill): int =
  result = -1
  for idx, node in list.resolvedNodes():
    if node.kind == nkRectangle and node.fill == fillValue and
        node.renderedRect().rectsClose(rect):
      return idx

proc checkScrollerRectInside(scrollView: ScrollView, rect: nimkitTypes.Rect) =
  check not rect.isEmpty
  check rect.insideAxis(scrollView.bounds(), laHorizontal)
  check rect.insideAxis(scrollView.bounds(), laVertical)

proc scrollViewScrollerKnobRect(
    scrollView: ScrollView, axis: LayoutAxis
): nimkitTypes.Rect =
  let
    track =
      case axis
      of laHorizontal:
        scrollView.horizontalScrollerRect()
      of laVertical:
        scrollView.verticalScrollerRect()
    viewport = scrollView.viewportSize()
    document = scrollView.documentSize()
    offset = scrollView.contentOffset()
  if track.isEmpty:
    return track
  case axis
  of laHorizontal:
    scrollerKnobRect(
      track, axis, initScrollViewport(offset.x, viewport.width, document.width)
    )
  of laVertical:
    scrollerKnobRect(
      track, axis, initScrollViewport(offset.y, viewport.height, document.height)
    )

proc tableViewScrollerKnobRect(tableView: TableView): nimkitTypes.Rect =
  let scrollView = tableView.scrollView()
  if scrollView.isNil:
    return rect(0.0, 0.0, 0.0, 0.0)
  scrollerKnobRect(
    scrollView.verticalScrollerRect(),
    laVertical,
    initScrollViewport(
      scrollView.contentOffset().y,
      scrollView.viewportSize().height,
      scrollView.documentSize().height,
    ),
  )

proc checkScrollViewResizeInvariants(scrollView: ScrollView) =
  let
    viewport = scrollView.viewportRect()
    contentView = scrollView.contentView()
    bounds = scrollView.bounds()
    offset = scrollView.contentOffset()
    maximumOffset = scrollView.maximumContentOffset()

  checkRectNearlyEqual(contentView.frame(), viewport)
  checkRectNearlyEqual(contentView.bounds(), rect(offset, viewport.size))
  check offset.x >= 0.0'f32
  check offset.y >= 0.0'f32
  check offset.x <= maximumOffset.x + GeometryTolerance
  check offset.y <= maximumOffset.y + GeometryTolerance
  check viewport.size.width >= 0.0'f32
  check viewport.size.height >= 0.0'f32
  check viewport.insideAxis(bounds, laHorizontal)
  check viewport.insideAxis(bounds, laVertical)

  let horizontalScroller = scrollView.horizontalScrollerRect()
  if not horizontalScroller.isEmpty:
    checkScrollerRectInside(scrollView, horizontalScroller)
    checkScrollerRectInside(
      scrollView, scrollView.scrollViewScrollerKnobRect(laHorizontal)
    )
  else:
    check horizontalScroller.isEmpty
    check scrollView.scrollViewScrollerKnobRect(laHorizontal).isEmpty

  let verticalScroller = scrollView.verticalScrollerRect()
  if not verticalScroller.isEmpty:
    checkScrollerRectInside(scrollView, verticalScroller)
    checkScrollerRectInside(
      scrollView, scrollView.scrollViewScrollerKnobRect(laVertical)
    )
  else:
    check verticalScroller.isEmpty
    check scrollView.scrollViewScrollerKnobRect(laVertical).isEmpty

proc checkSettledScrollLayout(scrollView: ScrollView) =
  check not scrollView.needsUpdateConstraints
  check not scrollView.needsLayout
  check not scrollView.clipView().needsUpdateConstraints
  check not scrollView.clipView().needsLayout
  check not scrollView.horizontalScroller().needsUpdateConstraints
  check not scrollView.horizontalScroller().needsLayout
  check not scrollView.verticalScroller().needsUpdateConstraints
  check not scrollView.verticalScroller().needsLayout
  check scrollView.layoutFeedbackCycles() == 0

proc newScrollResizeFixture(frame: nimkitTypes.Rect): ScrollResizeFixture =
  result.root = newView(frame = frame)
  result.title = newTitleLabel("Scroll View")
  result.status = newStatusLabel("")
  result.scrollView =
    newScrollView(documentView = newView(frame = rect(0, 0, 620, 620)))
  result.controls = newStackView(laHorizontal)

  let
    guide = result.root.contentLayoutGuide(insets(22.0, 24.0, 22.0, 24.0))
    topButton = newButton("Top")
    middleButton = newButton("Middle")
    bottomButton = newButton("Bottom")

  result.scrollView.hasHorizontalScroller = true
  result.scrollView.hasVerticalScroller = true
  result.scrollView.autohidesScrollers = true

  StackView(result.controls).spacing = 8.0
  StackView(result.controls).alignment = svaCenter
  StackView(result.controls).distribution = svdFill
  StackView(result.controls).addArrangedSubview(topButton, middleButton, bottomButton)
  result.root.addSubviews(
    autoNames(result.title, result.status, result.scrollView, result.controls)
  )

  result.title.pinEdges(toGuide = guide, edges = {leLeft, leTop, leRight})
  activate(
    result.status[atTop].equalTo(result.title[atBottom], constant = 8.0),
    result.status[atLeft].equalTo(result.title[atLeft]),
    result.status[atRight].equalTo(result.title[atRight]),
    result.scrollView[atTop].equalTo(result.status[atBottom], constant = 12.0),
    result.scrollView[atLeft].equalTo(result.title[atLeft]),
    result.scrollView[atRight].equalTo(result.title[atRight]),
    result.controls[atTop].equalTo(result.scrollView[atBottom], constant = 12.0),
    result.controls[atLeft].equalTo(result.title[atLeft]),
    result.controls[atRight].equalTo(result.title[atRight]),
    result.controls[atBottom].equalTo(guide[atBottom]),
  )

proc checkHeaderVisible(fixture: ScrollResizeFixture) =
  let
    rootBounds = fixture.root.bounds()
    titleFrame = fixture.title.frame()
    statusFrame = fixture.status.frame()
    scrollFrame = fixture.scrollView.frame()
    controlsFrame = fixture.controls.frame()

  check titleFrame.origin.x >= 0.0'f32
  check titleFrame.origin.y >= 0.0'f32
  check titleFrame.maxX <= rootBounds.size.width + GeometryTolerance
  check titleFrame.maxY <= rootBounds.size.height + GeometryTolerance
  check statusFrame.origin.y >= titleFrame.maxY - GeometryTolerance
  check scrollFrame.origin.y >= statusFrame.maxY - GeometryTolerance
  check controlsFrame.origin.y >= scrollFrame.maxY - GeometryTolerance
  check controlsFrame.maxY <= rootBounds.size.height + GeometryTolerance
  check scrollFrame.size.width > 0.0'f32
  check scrollFrame.size.height > 0.0'f32

proc checkDemoScrollerVisibility(fixture: ScrollResizeFixture) =
  let
    rootSize = fixture.root.bounds().size
    documentSize = fixture.scrollView.documentSize()
    maxViewportWidth = max(rootSize.width - 48.0'f32, 0.0'f32)
    maxViewportHeight = max(rootSize.height - 44.0'f32, 0.0'f32)

  if documentSize.width > maxViewportWidth + GeometryTolerance:
    check not fixture.scrollView.horizontalScrollerRect().isEmpty
  if documentSize.height > maxViewportHeight + GeometryTolerance:
    check not fixture.scrollView.verticalScrollerRect().isEmpty

proc newNestedScrollFixture(child: View): NestedScrollFixture =
  result.window = newWindow("Nested scroll", frame = rect(0, 0, 260, 200))
  result.root = newView(frame = rect(0, 0, 260, 200))
  result.document = newView(frame = rect(0, 0, 420, 420))
  result.parent =
    newScrollView(frame = rect(10, 10, 160, 120), documentView = result.document)

  result.parent.hasVerticalScroller = true
  result.parent.autohidesScrollers = true
  result.parent.lineScroll = 10.0
  result.document.addSubview(child)
  result.root.addSubview(result.parent)
  result.window.setContentView(result.root)
  result.root.layoutSubtreeIfNeeded()

proc windowPointForDocumentChild(fixture: NestedScrollFixture, child: View): Point =
  initPoint(
    fixture.parent.frame().origin.x + child.frame().origin.x + 10.0'f32,
    fixture.parent.frame().origin.y + child.frame().origin.y + 10.0'f32,
  )

suite "nimkit scroll views":
  test "Control wheel acceleration is opt-in and applies to both axes":
    let view = newScrollView()
    let plain = ScrollEvent(deltaX: 0.5, deltaY: -0.25)
    var control = plain
    control.modifiers = {nimkit.kmControl}
    check view.controlScrollMultiplier == 1.0'f32
    check view.scrollWheelDelta(control) == view.scrollWheelDelta(plain)
    view.controlScrollMultiplier = 3.0'f32
    let normal = view.scrollWheelDelta(plain)
    let fast = view.scrollWheelDelta(control)
    check fast.x == normal.x * 3
    check fast.y == normal.y * 3
    control.modifiers = {nimkit.kmControl, nimkit.kmShift}
    var shifted = plain
    shifted.modifiers = {nimkit.kmShift}
    check view.scrollWheelDelta(control).x == view.scrollWheelDelta(shifted).x * 3
    expect ValueError:
      view.controlScrollMultiplier = 0

  test "scroll views ring the visible keyboard focus of the view they scroll":
    let
      window = newWindow("Focus ring", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      document = newView(frame = rect(0, 0, 320, 220))
      scrollView =
        newScrollView(frame = rect(20, 20, 160, 100), documentView = document)
    document.focusable = true
    root.addSubview(scrollView)
    window.setContentView(root)

    proc rings(): int =
      for node in buildRenders(root)[DefaultDrawLevel].nodes:
        if node.kind == nkRectangle and node.stroke.weight == 2.0 and
            node.stroke.fill.kind == flColor and node.stroke.fill.color.a > 0 and
            node.fill.kind == flColor and node.fill.color.a == 0:
          inc result

    check rings() == 0
    require window.makeFirstResponder(document, focusVisible = true)
    check ssFocusWithin in scrollView.widgetStateSet()
    check rings() == 1
    # A click focuses without showing it.
    require window.makeFirstResponder(document, focusVisible = false)
    check rings() == 0
    require window.makeFirstResponder(nil)
    check ssFocusWithin notin scrollView.widgetStateSet()

  test "scroll view owns a clipped content view and document view":
    let
      document = newView(frame = rect(0, 0, 320, 220))
      scrollView = newScrollView(frame = rect(10, 12, 120, 80), documentView = document)

    check scrollView.contentView() != nil
    check View(scrollView.clipView()) == scrollView.contentView()
    check scrollView.contentView().clipsToBounds
    check not scrollView.contentView().autoresizingMaskConstraints
    check scrollView.documentView() == document
    check document.superview == scrollView.contentView()
    check not document.autoresizingMaskConstraints
    check scrollView.horizontalScroller() != nil
    check scrollView.horizontalScroller().superview == scrollView
    check not scrollView.horizontalScroller().autoresizingMaskConstraints
    check scrollView.horizontalScroller().hidden
    check scrollView.verticalScroller() != nil
    check scrollView.verticalScroller().superview == scrollView
    check not scrollView.verticalScroller().autoresizingMaskConstraints
    check scrollView.verticalScroller().hidden
    check scrollView.viewportSize() == initSize(120, 80)
    check scrollView.contentOffset() == initPoint(0, 0)

  test "axis scroller API mirrors horizontal and vertical wrappers":
    let scrollView = newScrollView(frame = rect(0, 0, 120, 80))

    check not scrollView.hasScroller(laHorizontal)
    check not scrollView.hasScroller(laVertical)

    scrollView.setHasScroller(laHorizontal, true)
    scrollView.setHasScroller(laVertical, true)

    check scrollView.hasHorizontalScroller
    check scrollView.hasVerticalScroller
    check scrollView.hasScroller(laHorizontal)
    check scrollView.hasScroller(laVertical)

    scrollView.hasHorizontalScroller = false
    scrollView.hasVerticalScroller = false

    check not scrollView.hasScroller(laHorizontal)
    check not scrollView.hasScroller(laVertical)

  test "content offset clamps to document and viewport bounds":
    let
      document = newView(frame = rect(0, 0, 300, 210))
      scrollView = newScrollView(frame = rect(0, 0, 100, 70), documentView = document)

    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = false
    scrollView.scrollerThickness = 10.0

    check scrollView.viewportSize() == initSize(90, 60)
    check scrollView.maximumContentOffset() == initPoint(210, 150)

    scrollView.contentOffset = initPoint(250, 200)
    check scrollView.contentOffset() == initPoint(210, 150)
    check scrollView.clipView().bounds.origin == initPoint(210, 150)
    check scrollView.contentView().bounds.origin == initPoint(210, 150)

    scrollView.contentOffset = initPoint(-10, -20)
    check scrollView.contentOffset() == initPoint(0, 0)
    scrollView.clipView().bounds = rect(initPoint(50, 20), scrollView.viewportSize())
    check scrollView.contentOffset() == initPoint(50, 20)

  test "fraction scrolling is stable from top and bottom":
    let
      document = newView(frame = rect(0, 0, 300, 210))
      scrollView = newScrollView(frame = rect(0, 0, 100, 70), documentView = document)

    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = false
    scrollView.scrollerThickness = 10.0

    let expected = initPoint(105.0, 75.0)
    check scrollView.contentOffsetForFraction(initPoint(0.5, 0.5)) == expected
    check scrollView.contentOffsetForFraction(initPoint(-1.0, 2.0)) ==
      initPoint(0.0, 150.0)

    scrollView.scrollTo(initPoint(20.0, 40.0))
    check scrollView.contentOffsetForFraction(x = 0.5) == initPoint(105.0, 40.0)
    check scrollView.contentOffsetForFraction(y = 0.5) == initPoint(20.0, 75.0)

    scrollView.scrollTo(initPoint(0, 0))
    scrollView.scrollToFraction(0.5, 0.5)
    check scrollView.contentOffset() == expected

    scrollView.scrollTo(scrollView.maximumContentOffset())
    scrollView.scrollToFraction(initPoint(0.5, 0.5))
    check scrollView.contentOffset() == expected

    scrollView.scrollTo(initPoint(20.0, 40.0))
    scrollView.scrollToFraction(x = 0.5)
    check scrollView.contentOffset() == initPoint(105.0, 40.0)
    scrollView.scrollToFraction(y = 0.5)
    check scrollView.contentOffset() == expected

  test "scroll wheel and scroll rect update content offset":
    let
      window = newWindow("ScrollView", frame = rect(0, 0, 220, 160))
      root = newView(frame = rect(0, 0, 220, 160))
      document = newView(frame = rect(0, 0, 300, 260))
      scrollView = newScrollView(frame = rect(10, 10, 100, 80), documentView = document)

    scrollView.lineScroll = 10.0
    root.addSubview(scrollView)
    window.setContentView(root)

    check window.scrollWheelAt(initPoint(20, 20), deltaY = -2.0)
    check scrollView.contentOffset() == initPoint(0, 20)

    check scrollView.scrollRectToVisible(rect(160, 150, 40, 40))
    check scrollView.contentOffset().x > 0.0
    check scrollView.contentOffset().y > 20.0

    let visible = rect(scrollView.contentOffset(), scrollView.viewportSize())
    check visible.contains(initPoint(160, 150))
    check visible.contains(initPoint(199.99, 189.99))

  test "generic scroll containers handle arrows with accumulated bounded animation":
    let
      window = newWindow("Keyboard scroll container", frame = rect(0, 0, 140, 100))
      document = newView(frame = rect(0, 0, 600, 600))
      scroll = newScrollView(documentView = document)
    defer:
      window.close()
    window.setContentView(scroll)
    document.focusable = true
    require window.makeFirstResponder(document)
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check scroll.contentOffset().y == 0
    check window.animationScheduler().tick(70.ms) == 1
    check scroll.contentOffset().y > 0 and scroll.contentOffset().y < 64
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown, repeated: true))
    check window.animationScheduler().tick(140.ms) == 1
    check scroll.contentOffset().y == 128
    require window.dispatchKeyDown(KeyEvent(key: keyArrowUp))
    check window.animationScheduler().tick(140.ms) == 1
    check scroll.contentOffset().y == 64
    require window.dispatchKeyDown(KeyEvent(key: keyArrowRight))
    check window.animationScheduler().tick(140.ms) == 1
    check scroll.contentOffset().x == 64
    scroll.scrollTo(scroll.maximumContentOffset())
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check scroll.contentOffset() == scroll.maximumContentOffset()
    check not scroll.handleScrollNavigationKey(
      KeyEvent(key: keyArrowDown, modifiers: {kmShift})
    )

  test "keyboard scrolling resumes safely after its scheduler clears animations":
    let
      window = newWindow("Cleared keyboard animation", frame = rect(0, 0, 140, 100))
      scroll = newScrollView(documentView = newView(frame = rect(0, 0, 600, 600)))
    defer:
      window.close()
    window.setContentView(scroll)
    require scroll.handleScrollNavigationKey(KeyEvent(key: keyArrowDown))
    window.animationScheduler().clearAnimations()
    require scroll.handleScrollNavigationKey(KeyEvent(key: keyArrowDown))
    check window.animationScheduler().tick(140.ms) == 1
    check scroll.contentOffset().y == 64

  test "closing a window during keyboard scrolling releases its scroll container":
    var weakScroll: BackRef[Responder]
    block:
      let
        window = newWindow("Keyboard scroll lifetime", frame = rect(0, 0, 140, 100))
        scroll = newScrollView(documentView = newView(frame = rect(0, 0, 600, 600)))
      weakScroll.target = Responder(scroll)
      window.setContentView(scroll)
      require scroll.handleScrollNavigationKey(KeyEvent(key: keyArrowDown))
      window.close()
    check weakScroll.isNil

  test "retained scroll children safely outlive their container":
    var
      weakScroll: BackRef[Responder]
      clip: ClipView
      scroller: Scroller
    block:
      let scroll = newScrollView(documentView = newView(frame = rect(0, 0, 600, 600)))
      weakScroll.target = Responder(scroll)
      clip = scroll.clipView()
      scroller = scroll.verticalScroller()
    require weakScroll.isNil
    let point = initPoint(0, 32)
    check clip.constrainScrollPoint(point) == point
    clip.scrollToPoint(point)
    check clip.bounds().origin == point
    check not clip.autoscroll(MouseEvent(location: point))
    check scroller.scrollerKnobRect().isEmpty

  test "multiline edits scroll only when the insertion point leaves the viewport":
    let
      window = newWindow("Typing in a scrolled editor", frame = rect(0, 0, 220, 100))
      editor = newTextEditor(richText = false)
      text = editor.textView()
      scroll = editor.scrollView()
    defer:
      window.close()
    window.setContentView(editor)
    editor.layoutSubtreeIfNeeded()
    require window.makeFirstResponder(text)
    editor.minimumDocumentSize = initSize(0, 0)
    editor.textInsets = insets(10, 12)
    scroll.reservesVerticalScrollerSpace = true
    text.insertTextValue("row text\n".repeat(60) & "last")
    require scroll.contentOffset().y > 0
    text.setCursor(0)
    let top = scroll.contentOffset()
    require window.dispatchTextInput("first")
    for target in [Responder(text), Responder(editor)]:
      require window.makeFirstResponder(target)
      # Native backends deliver the physical key and text commit separately.
      discard window.dispatchKeyDown(KeyEvent(key: keySpace, keyCode: keySpace.ord))
      discard window.animationScheduler().tick(70.ms)
      check scroll.contentOffset() == top
      require window.dispatchTextInput(" ")
      require window.dispatchTextInput("a")
      discard window.animationScheduler().tick(140.ms)
      check scroll.contentOffset() == top
    require window.makeFirstResponder(text)
    let newline = KeyEvent(key: keyEnter, keyCode: keyEnter.ord)
    require window.dispatchKeyDown(newline)
    discard window.animationScheduler().tick(140.ms)
    check scroll.contentOffset() == top
    check editor.stringValue().startsWith("first a a\nrow text")

    text.moveToEndOfDocumentText()
    let bottom = scroll.contentOffset().y
    require bottom > top.y
    require window.dispatchKeyDown(newline)
    check scroll.contentOffset().y > bottom
    check text.layoutManager().caretRect(text.insertionPoint()).maxY <=
      scroll.clipView().documentVisibleRect().maxY + 1

    text.setCursor(0)
    editor.editable = false
    require window.dispatchKeyDown(KeyEvent(key: keySpace, keyCode: keySpace.ord))
    discard window.animationScheduler().tick(140.ms)
    check scroll.contentOffset().y > top.y

  test "editing interrupts an in-flight keyboard scroll":
    let
      window = newWindow("Interrupt keyboard scroll", frame = rect(0, 0, 220, 100))
      editor = newTextEditor("row text\n".repeat(60))
      text = editor.textView()
      scroll = editor.scrollView()
    defer:
      window.close()
    window.setContentView(editor)
    editor.layoutSubtreeIfNeeded()
    require window.makeFirstResponder(text)
    text.setCursor(3)
    let top = scroll.contentOffset()
    require window.dispatchKeyDown(KeyEvent(key: keyPageDown))
    discard window.animationScheduler().tick(70.ms)
    require scroll.contentOffset().y > top.y
    require window.dispatchTextInput("a")
    let afterEdit = scroll.contentOffset()
    check afterEdit.y <= text.layoutManager().caretRect(text.insertionPoint()).minY
    discard window.animationScheduler().tick(140.ms)
    check scroll.contentOffset() == afterEdit

  test "reading arrows preserve selection and editable text keeps cursor movement":
    let
      window = newWindow("Reading and editing arrows", frame = rect(0, 0, 220, 100))
      editor = newTextEditor("row text\n".repeat(60))
    defer:
      window.close()
    window.setContentView(editor)
    editor.layoutSubtreeIfNeeded()
    editor.editable = false
    editor.selectedRange = initTextRange(1, 3)
    for target in [Responder(editor), Responder(editor.textView())]:
      editor.scrollView().scrollTo(initPoint(0, 0))
      require window.makeFirstResponder(target)
      require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
      check window.animationScheduler().tick(140.ms) == 1
      check editor.scrollView().contentOffset().y == 64
      check editor.selectedRange() == initTextRange(1, 3)
    editor.editable = true
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check editor.selectedRange() != initTextRange(1, 3)
    check window.animationScheduler().animationCount() == 0
    editor.editable = false
    editor.stringValue = "short text"
    editor.minimumDocumentSize = initSize(0, 0)
    editor.layoutSubtreeIfNeeded()
    editor.selectedRange = initTextRange(1, 3)
    require editor.scrollView().maximumContentOffset().y == 0
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check editor.selectedRange() == initTextRange(1, 3)

  test "reading arrows pass through a horizontal embedded scroller to its outer container":
    let
      text = newTextView("wide line", frame = rect(0, 0, 500, 40))
      child = newScrollView(frame = rect(20, 20, 100, 80), documentView = text)
      fixture = newNestedScrollFixture(child)
    defer:
      fixture.window.close()
    text.editable = false
    text.selectedRange = initTextRange(0, 4)
    require child.maximumContentOffset().y == 0
    require fixture.window.makeFirstResponder(text)
    require fixture.window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check fixture.window.animationScheduler().tick(140.ms) == 1
    check fixture.parent.contentOffset().y > 0
    check child.contentOffset().y == 0
    check text.selectedRange() == initTextRange(0, 4)

  test "reading scroll fallback preserves host key-equivalent priority":
    let
      window = newWindow("Host before reading scroll", frame = rect(0, 0, 220, 100))
      host = newView(frame = rect(0, 0, 220, 100))
      text = newTextView("row", frame = rect(0, 0, 220, 600))
      scroll = newScrollView(frame = rect(0, 0, 220, 100), documentView = text)
    defer:
      window.close()
    host.addSubview(scroll)
    window.setContentView(host)
    text.editable = false
    var claimsArrow = true
    var handlerCalls: int
    let handler: DynamicMethod = proc(self: DynamicAgent, invocation: var Invocation) =
      let event = invocation.argsAs(KeyEvent)
      inc handlerCalls
      invocation.setResult(claimsArrow and event.key == keyArrowDown)
    discard host.replaceMethod(nimkitSelectors.performKeyEquivalent(), handler)
    require window.makeFirstResponder(text)
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check handlerCalls == 1
    check scroll.contentOffset().y == 0
    check window.animationScheduler().animationCount() == 0
    claimsArrow = false
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check handlerCalls == 2
    check window.animationScheduler().tick(140.ms) == 1
    check scroll.contentOffset().y == 64

  test "generic scroll fallback preserves widget key-down priority":
    let
      window = newWindow("Widget before scroll fallback", frame = rect(0, 0, 220, 100))
      host = newView(frame = rect(0, 0, 220, 100))
      document = newView(frame = rect(0, 0, 220, 600))
      scroll = newScrollView(frame = rect(0, 0, 220, 100), documentView = document)
    defer:
      window.close()
    host.addSubview(scroll)
    window.setContentView(host)
    document.focusable = true
    var claimsArrow = true
    let handler: DynamicMethod = proc(self: DynamicAgent, invocation: var Invocation) =
      invocation.setResult(
        claimsArrow and invocation.argsAs(KeyEvent).key == keyArrowDown
      )
    discard host.replaceMethod(nimkitSelectors.keyDown(), handler)
    require window.makeFirstResponder(document)
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check scroll.contentOffset().y == 0
    claimsArrow = false
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    check window.animationScheduler().tick(140.ms) == 1
    check scroll.contentOffset().y == 64

  test "window inversion reverses wheel movement on both axes":
    let
      window = newWindow("Inverted scroll", frame = rect(0, 0, 220, 160))
      root = newView(frame = rect(0, 0, 220, 160))
      document = newView(frame = rect(0, 0, 300, 260))
      scrollView = newScrollView(frame = rect(10, 10, 100, 80), documentView = document)

    scrollView.lineScroll = 10.0
    root.addSubview(scrollView)
    window.setContentView(root)
    scrollView.scrollTo(initPoint(80, 80))
    window.invertScrolling = true

    check window.scrollWheelAt(initPoint(20, 20), deltaX = 2.0, deltaY = -2.0)
    check scrollView.contentOffset() == initPoint(60, 60)

    window.invertScrolling = false
    check window.scrollWheelAt(initPoint(20, 20), deltaX = 2.0, deltaY = -2.0)
    check scrollView.contentOffset() == initPoint(80, 80)

  test "scroll rect ignores axes with empty viewport":
    let
      document = newView(frame = rect(0, 0, 300, 260))
      scrollView = newScrollView(frame = rect(0, 0, 0, 100), documentView = document)

    check scrollView.viewportSize().width == 0.0'f32
    check scrollView.viewportSize().height > 0.0'f32
    check scrollView.scrollRectToVisible(rect(160, 150, 40, 40))
    check scrollView.contentOffset().x == 0.0'f32
    check scrollView.contentOffset().y > 0.0'f32

  test "scroll rect aligns the leading edge when larger than the viewport":
    let
      document = newView(frame = rect(0, 0, 300, 260))
      scrollView = newScrollView(frame = rect(0, 0, 100, 80), documentView = document)

    check not scrollView.scrollRectToVisible(rect(0, 0, 150, 20))
    check scrollView.contentOffset().x == 0.0'f32

    check scrollView.scrollRectToVisible(rect(120, 0, 150, 20))
    check scrollView.contentOffset().x == 120.0'f32

  test "shift scroll wheel maps vertical wheel movement to horizontal scroll":
    let
      window = newWindow("Shift ScrollView", frame = rect(0, 0, 220, 160))
      root = newView(frame = rect(0, 0, 220, 160))
      document = newView(frame = rect(0, 0, 300, 260))
      scrollView = newScrollView(frame = rect(10, 10, 100, 80), documentView = document)

    scrollView.horizontalLineScroll = 12.0
    scrollView.verticalLineScroll = 10.0
    root.addSubview(scrollView)
    window.setContentView(root)

    check window.scrollWheelAt(initPoint(20, 20), deltaY = -2.0, modifiers = {kmShift})
    check scrollView.contentOffset() == initPoint(24, 0)

    scrollView.contentOffset = initPoint(0, 0)
    check window.scrollWheelAt(initPoint(20, 20), deltaY = -2.0)
    check scrollView.contentOffset() == initPoint(0, 20)

  test "scroller gutter clicks page content along axis":
    let
      window = newWindow("Scroller gutter", frame = rect(0, 0, 260, 220))
      root = newView(frame = rect(0, 0, 260, 220))
      verticalDocument = newView(frame = rect(0, 0, 80, 260))
      vertical =
        newScrollView(frame = rect(10, 10, 100, 80), documentView = verticalDocument)
      horizontalDocument = newView(frame = rect(0, 0, 320, 70))
      horizontal =
        newScrollView(frame = rect(10, 120, 100, 80), documentView = horizontalDocument)

    vertical.hasVerticalScroller = true
    vertical.autohidesScrollers = false
    vertical.scrollerThickness = 10.0
    horizontal.hasHorizontalScroller = true
    horizontal.autohidesScrollers = false
    horizontal.scrollerThickness = 10.0
    root.addSubviews(autoNames(vertical, horizontal))
    window.setContentView(root)

    let
      verticalTrack = vertical.verticalScrollerRect()
      verticalKnob = vertical.scrollViewScrollerKnobRect(laVertical)
      verticalDownPoint = vertical.frame().origin.offset(
          verticalTrack.origin.x + verticalTrack.size.width / 2.0'f32,
          verticalKnob.maxY + 8.0'f32,
        )

    check window.mouseDownAt(verticalDownPoint)
    check window.mouseUpAt(verticalDownPoint)
    check vertical.contentOffset().y.nearlyEqual(vertical.viewportSize().height)

    let verticalUpPoint = vertical.frame().origin.offset(
        verticalTrack.origin.x + verticalTrack.size.width / 2.0'f32,
        verticalKnob.origin.y + 2.0'f32,
      )

    check window.mouseDownAt(verticalUpPoint)
    check window.mouseUpAt(verticalUpPoint)
    check vertical.contentOffset().y.nearlyEqual(0.0'f32)

    let
      horizontalTrack = horizontal.horizontalScrollerRect()
      horizontalKnob = horizontal.scrollViewScrollerKnobRect(laHorizontal)
      horizontalRightPoint = horizontal.frame().origin.offset(
          horizontalKnob.maxX + 8.0'f32,
          horizontalTrack.origin.y + horizontalTrack.size.height / 2.0'f32,
        )

    check window.mouseDownAt(horizontalRightPoint)
    check window.mouseUpAt(horizontalRightPoint)
    check horizontal.contentOffset().x.nearlyEqual(horizontal.viewportSize().width)

  test "scroller knob drag maps track movement to content offset":
    let
      window = newWindow("Scroller drag", frame = rect(0, 0, 220, 160))
      root = newView(frame = rect(0, 0, 220, 160))
      document = newView(frame = rect(0, 0, 80, 260))
      scrollView = newScrollView(frame = rect(10, 10, 100, 80), documentView = document)

    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = false
    scrollView.scrollerThickness = 10.0
    root.addSubview(scrollView)
    window.setContentView(root)

    let
      track = scrollView.verticalScrollerRect()
      knob = scrollView.scrollViewScrollerKnobRect(laVertical)
      grip = 5.0'f32
      dragY = 45.0'f32
      startPoint = scrollView.frame().origin.offset(
          knob.origin.x + knob.size.width / 2.0'f32, knob.origin.y + grip
        )
      dragPoint = scrollView.frame().origin.offset(
          knob.origin.x + knob.size.width / 2.0'f32, dragY
        )
      travel = track.size.height - knob.size.height
      expectedOffset = (dragY - grip) / travel * scrollView.maximumContentOffset().y

    check window.mouseDownAt(startPoint)
    check window.mouseDraggedAt(dragPoint)
    check scrollView.contentOffset().y.nearlyEqual(expectedOffset)

    let endPoint = scrollView.frame().origin.offset(
        knob.origin.x + knob.size.width / 2.0'f32, track.maxY + 120.0'f32
      )
    check window.mouseDraggedAt(endPoint)
    check scrollView.contentOffset().y.nearlyEqual(scrollView.maximumContentOffset().y)
    check window.mouseUpAt(endPoint)

  test "wheel over scrollable nested scroll view stays with child":
    let
      childDocument = newView(frame = rect(0, 0, 100, 260))
      child = newScrollView(frame = rect(20, 20, 100, 80), documentView = childDocument)
      fixture = newNestedScrollFixture(child)

    child.hasVerticalScroller = true
    child.autohidesScrollers = true
    child.lineScroll = 10.0

    check child.maximumContentOffset().y > 0.0'f32
    check fixture.parent.contentOffset() == initPoint(0, 0)
    check fixture.window.scrollWheelAt(
      fixture.windowPointForDocumentChild(child), deltaY = -2.0
    )
    check child.contentOffset().y > 0.0'f32
    check fixture.parent.contentOffset() == initPoint(0, 0)

  test "wheel over non-scrollable nested scroll view bubbles to parent":
    let
      childDocument = newView(frame = rect(0, 0, 60, 40))
      child = newScrollView(frame = rect(20, 20, 100, 80), documentView = childDocument)
      fixture = newNestedScrollFixture(child)

    child.hasVerticalScroller = true
    child.autohidesScrollers = true
    child.lineScroll = 10.0

    check child.maximumContentOffset() == initPoint(0, 0)
    check fixture.parent.contentOffset() == initPoint(0, 0)
    check fixture.window.scrollWheelAt(
      fixture.windowPointForDocumentChild(child), deltaY = -2.0
    )
    check child.contentOffset() == initPoint(0, 0)
    check fixture.parent.contentOffset().y > 0.0'f32

  test "wheel past nested scroll view end bubbles to parent":
    let
      childDocument = newView(frame = rect(0, 0, 100, 260))
      child = newScrollView(frame = rect(20, 20, 100, 80), documentView = childDocument)
      fixture = newNestedScrollFixture(child)

    child.hasVerticalScroller = true
    child.autohidesScrollers = true
    child.lineScroll = 10.0
    child.scrollTo(child.maximumContentOffset())
    let childOffset = child.contentOffset()

    check childOffset.y > 0.0'f32
    check fixture.parent.contentOffset() == initPoint(0, 0)
    check fixture.window.scrollWheelAt(
      fixture.windowPointForDocumentChild(child), deltaY = -2.0
    )
    check child.contentOffset() == childOffset
    check fixture.parent.contentOffset().y > 0.0'f32

  test "wheel over scrollable table view stays with table scroll view":
    let
      tableView = newSingleColumnTableView(
        ["One", "Two", "Three", "Four", "Five", "Six"], frame = rect(20, 20, 120, 68)
      )
      fixture = newNestedScrollFixture(tableView)

    tableView.rowHeight = 20.0

    check tableView.scrollView().maximumContentOffset().y > 0.0'f32
    check fixture.parent.contentOffset() == initPoint(0, 0)
    check fixture.window.scrollWheelAt(
      fixture.windowPointForDocumentChild(tableView), deltaY = -2.0
    )
    check tableView.scrollView().contentOffset().y > 0.0'f32
    check fixture.parent.contentOffset() == initPoint(0, 0)

  test "wheel over non-scrollable table view bubbles to parent scroll view":
    let
      tableView =
        newSingleColumnTableView(["One", "Two"], frame = rect(20, 20, 120, 68))
      fixture = newNestedScrollFixture(tableView)

    tableView.rowHeight = 20.0

    check tableView.visibleItemCount() == tableView.len()
    check tableViewScrollerKnobRect(tableView).isEmpty
    check fixture.parent.contentOffset() == initPoint(0, 0)
    check fixture.window.scrollWheelAt(
      fixture.windowPointForDocumentChild(tableView), deltaY = -2.0
    )
    check tableView.firstVisibleIndex() == 0
    check fixture.parent.contentOffset().y > 0.0'f32

  test "autohide scroller policy follows document size":
    let
      document = newView(frame = rect(0, 0, 80, 60))
      scrollView = newScrollView(frame = rect(0, 0, 100, 80), documentView = document)

    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true

    check scrollView.horizontalScrollerRect().isEmpty
    check scrollView.verticalScrollerRect().isEmpty

    document.frame = rect(0, 0, 160, 120)
    scrollView.tile()

    check not scrollView.horizontalScrollerRect().isEmpty
    check not scrollView.verticalScrollerRect().isEmpty

  test "scrollers follow document resizes in the next layout pass":
    let
      document = newView(frame = rect(0, 0, 80, 60))
      scrollView = newScrollView(frame = rect(0, 0, 100, 80), documentView = document)
      vertical = scrollView.verticalScroller()

    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.layoutSubtreeIfNeeded()
    check vertical.isHidden()

    # Frames set directly, as text views size themselves to their text. The
    # resize asks only for layout; the scroll view retiles once, then.
    document.frame = rect(0, 0, 80, 300)
    document.frame = rect(0, 0, 80, 400)
    check scrollView.needsLayout()
    scrollView.layoutSubtreeIfNeeded()
    check not vertical.isHidden()
    check scrollView.clipView().frame().size.width < 100.0'f32

    # A visible scroller redraws, so its knob shrinks with the longer document.
    vertical.clearNeedsDisplayTree()
    document.frame = rect(0, 0, 80, 800)
    scrollView.layoutSubtreeIfNeeded()
    check vertical.needsDisplay()

    # Constraint layout resizes the document too.
    activate(document[atWidth].equalTo(80), document[atHeight].equalTo(40))
    scrollView.layoutSubtreeIfNeeded()
    scrollView.layoutSubtreeIfNeeded()
    check document.frame().size.height == 40.0'f32
    check vertical.isHidden()

    # A replaced document no longer drives the scrollers.
    scrollView.documentView = newView(frame = rect(0, 0, 80, 60))
    scrollView.layoutSubtreeIfNeeded()
    document.frame = rect(0, 0, 80, 900)
    check not scrollView.needsLayout()

  test "direct frame resize retiles viewport and scroller geometry":
    let
      document = newView(frame = rect(0, 0, 620, 620))
      scrollView = newScrollView(frame = rect(0, 0, 240, 160), documentView = document)

    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true

    scrollView.layoutSubtreeIfNeeded()
    scrollView.scrollTo(scrollView.maximumContentOffset())
    checkScrollViewResizeInvariants(scrollView)
    checkSettledScrollLayout(scrollView)
    check not scrollView.horizontalScrollerRect().isEmpty
    check not scrollView.verticalScrollerRect().isEmpty

    scrollView.frame = rect(0, 0, 760, 680)
    scrollView.layoutSubtreeIfNeeded()
    checkScrollViewResizeInvariants(scrollView)
    checkSettledScrollLayout(scrollView)
    check scrollView.contentOffset() == initPoint(0, 0)
    check scrollView.horizontalScrollerRect().isEmpty
    check scrollView.verticalScrollerRect().isEmpty

    scrollView.frame = rect(0, 0, 260, 180)
    scrollView.layoutSubtreeIfNeeded()
    checkScrollViewResizeInvariants(scrollView)
    checkSettledScrollLayout(scrollView)
    check not scrollView.horizontalScrollerRect().isEmpty
    check not scrollView.verticalScrollerRect().isEmpty

  test "scroll view resizes with constraint layout":
    let
      root = newView(frame = rect(0, 0, 260, 180))
      guide = root.contentLayoutGuide(insets(12.0))
      document = newView(frame = rect(0, 0, 420, 360))
      scrollView = newScrollView(documentView = document)
      footer = newButton("Done")

    root.addSubviews(autoNames(scrollView, footer))
    activate(
      scrollView[atTop].equalTo(guide[atTop]),
      scrollView[atLeft].equalTo(guide[atLeft]),
      scrollView[atRight].equalTo(guide[atRight]),
      footer[atTop].equalTo(scrollView[atBottom], constant = 8.0),
      footer[atLeft].equalTo(guide[atLeft]),
      footer[atRight].equalTo(guide[atRight]),
      footer[atBottom].equalTo(guide[atBottom]),
    )

    root.layoutSubtreeIfNeeded()
    let firstFrame = scrollView.frame()

    root.frame = rect(0, 0, 340, 260)
    root.layoutSubtreeIfNeeded()

    check scrollView.frame().size.width > firstFrame.size.width
    check scrollView.frame().size.height > firstFrame.size.height

  test "scroll view viewport remains coherent across repeated grow shrink layout":
    let fixture = newScrollResizeFixture(rect(0, 0, 520, 380))

    fixture.root.layoutSubtreeIfNeeded()
    fixture.scrollView.scrollTo(fixture.scrollView.maximumContentOffset())
    checkScrollViewResizeInvariants(fixture.scrollView)
    checkDemoScrollerVisibility(fixture)
    check fixture.scrollView.contentOffset().x > 0.0'f32
    check fixture.scrollView.contentOffset().y > 0.0'f32

    for size in [
      initSize(760, 620),
      initSize(360, 260),
      initSize(680, 560),
      initSize(300, 220),
      initSize(520, 380),
    ]:
      fixture.root.frame = rect(0, 0, size.width, size.height)
      fixture.root.layoutSubtreeIfNeeded()
      checkHeaderVisible(fixture)
      checkScrollViewResizeInvariants(fixture.scrollView)
      checkDemoScrollerVisibility(fixture)

  test "large scroll document does not push header out of constrained viewport":
    let fixture = newScrollResizeFixture(rect(0, 0, 520, 380))

    fixture.root.layoutSubtreeIfNeeded()
    checkHeaderVisible(fixture)
    checkScrollViewResizeInvariants(fixture.scrollView)
    checkDemoScrollerVisibility(fixture)

    fixture.root.frame = rect(0, 0, 360, 260)
    fixture.root.layoutSubtreeIfNeeded()
    checkHeaderVisible(fixture)
    checkScrollViewResizeInvariants(fixture.scrollView)
    checkDemoScrollerVisibility(fixture)

  test "buildRenders clips scroll content and offsets document rendering":
    let
      root = newView(frame = rect(0, 0, 180, 140))
      document = newView(frame = rect(0, 0, 240, 180))
      child = newView(frame = rect(60, 50, 30, 20))
      scrollView = newScrollView(frame = rect(20, 30, 100, 70), documentView = document)

    child.background = color(0.2, 0.4, 0.7, 1.0)
    document.addSubview(child)
    root.addSubview(scrollView)
    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = true

    scrollView.contentOffset = initPoint(40, 30)
    let renders = buildRenders(root)
    let nodes = renders[DefaultDrawLevel]

    var
      scrollViewNodeIndex = -1
      clipViewNodeIndex = -1
      childNodeFound = false
      childNodeIndex = -1
      verticalScrollerIndex = -1
      horizontalScrollerIndex = -1

    for idx, node in nodes.resolvedNodes():
      if node.kind == nkRectangle and NfClipContent in node.flags and
          node.screenBox.x == 20.0 and node.screenBox.y == 30.0 and
          node.screenBox.w == 100.0 and node.screenBox.h == 70.0:
        scrollViewNodeIndex = idx
      if node.kind == nkRectangle and NfClipContent in node.flags and
          node.screenBox.x == 20.0 and node.screenBox.y == 30.0 and
          node.screenBox.w == 88.0 and node.screenBox.h == 58.0:
        clipViewNodeIndex = idx
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == color(0.2, 0.4, 0.7, 1.0).rgba:
        childNodeFound = true
        childNodeIndex = idx
        check node.screenBox.x == 40.0
        check node.screenBox.y == 50.0
        check node.screenBox.w == 30.0
        check node.screenBox.h == 20.0
      if verticalScrollerIndex < 0 and node.kind == nkRectangle and
          node.screenBox.x == 108.0 and node.screenBox.y == 30.0 and
          node.screenBox.w == 12.0 and node.screenBox.h == 58.0:
        verticalScrollerIndex = idx
      if horizontalScrollerIndex < 0 and node.kind == nkRectangle and
          node.screenBox.x == 20.0 and node.screenBox.y == 88.0 and
          node.screenBox.w == 88.0 and node.screenBox.h == 12.0:
        horizontalScrollerIndex = idx

    check scrollViewNodeIndex >= 0
    check clipViewNodeIndex >= 0
    check childNodeFound
    check verticalScrollerIndex >= 0
    check horizontalScrollerIndex >= 0
    check nodes.isDescendant(clipViewNodeIndex, scrollViewNodeIndex)
    check nodes.isDescendant(verticalScrollerIndex, scrollViewNodeIndex)
    check nodes.isDescendant(horizontalScrollerIndex, scrollViewNodeIndex)
    check nodes.hasAncestor(childNodeIndex, clipViewNodeIndex)

    let childVisibility = renders.figVisibility(DefaultDrawLevel, childNodeIndex.FigIdx)
    check childVisibility.visible
    check childVisibility.bounds.x == 40.0
    check childVisibility.bounds.y == 50.0
    check childVisibility.bounds.w == 30.0
    check childVisibility.bounds.h == 20.0

  test "scrolled document controls draw chrome in render space":
    let
      root = newView(frame = rect(0, 0, 220, 160))
      document = newView(frame = rect(0, 0, 260, 220))
      heading = newHeadingLabel("Heading", frame = rect(60, 50, 100, 20))
      button = newButton("Press", frame = rect(60, 90, 100, 26))
      scrollView = newScrollView(frame = rect(20, 30, 120, 80), documentView = document)

    document.addSubviews(autoNames(heading, button))
    root.addSubview(scrollView)
    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = true
    scrollView.contentOffset = initPoint(40, 30)

    let
      headingStyle = heading.effectiveAppearance().resolveTextFieldStyle(
          controlStyle(
            srTextField, id = heading.styleId, classes = heading.styleClasses
          ),
          heading.textColor(),
        )
      buttonStyle = button.effectiveAppearance().resolveButtonStyle(
          controlStyle(srButton, id = button.styleId, classes = button.styleClasses)
        )
      renders = buildRenders(root)
      nodes = renders[DefaultDrawLevel]
      scrollWindowOffset = scrollView.contentOffset()
      expectedHeadingRenderRect = rect(40, 50, 100, 20)
      expectedButtonRenderRect = rect(40, 90, 100, 26)
      headingScrolledWindowRect = heading.rectToWindow(heading.bounds())
      buttonScrolledWindowRect = button.rectToWindow(button.bounds())
      headingChromeIndex =
        nodes.findRectNode(expectedHeadingRenderRect, headingStyle.box.fill)
      buttonChromeIndex =
        nodes.findRectNode(expectedButtonRenderRect, buttonStyle.box.fill)

    check scrollWindowOffset == initPoint(40, 30)
    checkRectNearlyEqual(headingScrolledWindowRect, rect(40, 50, 100, 20))
    checkRectNearlyEqual(buttonScrolledWindowRect, rect(40, 90, 100, 26))
    check headingChromeIndex >= 0
    check buttonChromeIndex >= 0

  test "scrolled non-default draw level descendant uses render-space coordinates":
    let
      root = newView(frame = rect(0, 0, 220, 160))
      document = newView(frame = rect(0, 0, 260, 220))
      overlay = newOverlayDrawView(rect(60, 50, 30, 20))
      scrollView = newScrollView(frame = rect(20, 30, 120, 80), documentView = document)

    overlay.background = color(0.6, 0.2, 0.8, 1.0)
    document.addSubview(overlay)
    root.addSubview(scrollView)
    scrollView.hasHorizontalScroller = true
    scrollView.hasVerticalScroller = true
    scrollView.contentOffset = initPoint(40, 30)

    let
      renders = buildRenders(root)
      defaultNodes = renders[DefaultDrawLevel]
      overlayNodes = renders[OverlayDrawLevel]
      expectedOverlayRenderRect = rect(40, 50, 30, 20)
      expectedOverlayVisibleRect = rect(40, 50, 30, 20)
      overlayIndex = overlayNodes.findRectNode(
        expectedOverlayRenderRect, fill(color(0.6, 0.2, 0.8, 1.0).rgba)
      )

    discard defaultNodes
    check OverlayDrawLevel in renders
    check overlayIndex >= 0
    if overlayIndex >= 0:
      check overlayNodes.isDescendant(overlayIndex, overlayNodes.rootIds[0].int)

      let overlayVisibility =
        renders.figVisibility(OverlayDrawLevel, overlayIndex.FigIdx)
      check overlayVisibility.visible
      check overlayVisibility.bounds.x.nearlyEqual(expectedOverlayVisibleRect.origin.x)
      check overlayVisibility.bounds.y.nearlyEqual(expectedOverlayVisibleRect.origin.y)
      check overlayVisibility.bounds.w.nearlyEqual(
        expectedOverlayVisibleRect.size.width
      )
      check overlayVisibility.bounds.h.nearlyEqual(
        expectedOverlayVisibleRect.size.height
      )

  test "horizontal scroll renders scrollers above demo document content":
    let
      window = newWindow("Scroll render", frame = rect(0, 0, 420, 340))
      fixture = newScrollResizeFixture(rect(0, 0, 420, 340))
      document = fixture.scrollView.documentView()
      row = newView(frame = rect(22, 22, 540, 56))
      headingLabel = newHeadingLabel("Document Header", frame = rect(12, 7, 220, 20))
      bodyLabel = newStatusLabel(
        "The document is larger than the viewport.", frame = rect(12, 30, 500, 18)
      )

    row.background = color(0.92, 0.95, 0.99, 1.0)
    row.addSubviews(autoNames(headingLabel, bodyLabel))
    document.addSubview(row)
    window.setContentView(fixture.root)
    fixture.root.layoutSubtreeIfNeeded()

    let scrollPoint = fixture.scrollView.frame().origin.offset(30.0, 30.0)
    check window.scrollWheelAt(scrollPoint, deltaX = 3.0)
    check fixture.scrollView.contentOffset().x > 0.0'f32
    check not fixture.scrollView.horizontalScrollerRect().isEmpty
    check not fixture.scrollView.verticalScrollerRect().isEmpty

    let
      renders = buildRenders(fixture.root)
      nodes = renders[DefaultDrawLevel]
      scrollViewNodeIndex = nodes.findClippedNode(
        fixture.scrollView.rectToWindow(fixture.scrollView.bounds())
      )
      clipViewNodeIndex = nodes.findClippedNode(
        fixture.scrollView.clipView().rectToWindow(
          fixture.scrollView.clipView().bounds()
        )
      )
      horizontalScrollerIndex = nodes.findChildRectNode(
        scrollViewNodeIndex,
        fixture.scrollView.rectToWindow(fixture.scrollView.horizontalScrollerRect()),
      )
      verticalScrollerIndex = nodes.findChildRectNode(
        scrollViewNodeIndex,
        fixture.scrollView.rectToWindow(fixture.scrollView.verticalScrollerRect()),
      )
      clipViewOrder = nodes.childIndexOf(scrollViewNodeIndex, clipViewNodeIndex)
      horizontalScrollerOrder =
        nodes.childIndexOf(scrollViewNodeIndex, horizontalScrollerIndex)
      verticalScrollerOrder =
        nodes.childIndexOf(scrollViewNodeIndex, verticalScrollerIndex)

    check scrollViewNodeIndex >= 0
    check clipViewNodeIndex >= 0
    check horizontalScrollerIndex >= 0
    check verticalScrollerIndex >= 0
    check horizontalScrollerOrder > clipViewOrder
    check verticalScrollerOrder > clipViewOrder
