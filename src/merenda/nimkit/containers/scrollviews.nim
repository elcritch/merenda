import std/times

import sigils/core

import ../../foundation/backrefs
import ../app/animations
from ../app/windows import
  Window, publishCompositorScroll, startAnimation, stopAnimation
import ../accessibility/accessibilityprotocols
import ../drawing
import ./scrollergeometry
import ../core/selectors
import ../themes
import ../core/events
import ../core/types
from ../view/viewgeometry import setFrameFromLayout, solvedFrameDidChange
import ../view/views

export views

type
  ScrollViewBorderType* = enum
    svbNoBorder
    svbLineBorder
    svbBezelBorder

  ScrollerAutohidePolicy* = enum
    sapNever
    sapWhenNeeded
    sapAlways

  RulerPlaceholder* = object
    visible*: bool
    thickness*: float32

  ClipView* = ref object of View
    xScrollView: BackRef[ScrollView]
    xDocumentView: View
    xDocumentCursor: string
    xDrawsBackground: bool

  Scroller* = ref object of View
    xScrollView: BackRef[ScrollView]
    xAxis: LayoutAxis
    xTracking: ScrollerTrackingState

  ScrollView* = ref object of View
    xClipView: ClipView
    xDocumentView: View
    xScroller: array[LayoutAxis, Scroller]
    xHasScroller: array[LayoutAxis, bool]
    xAutohidePolicy: ScrollerAutohidePolicy
    xReservesVerticalScrollerSpace: bool
    xScrollerThickness: float32
    xLineScroll: array[LayoutAxis, float32]
    xControlScrollMultiplier: float32
    xPageScroll: array[LayoutAxis, float32]
    xBorderType: ScrollViewBorderType
    xDrawsBackground: bool
    xScrollViewRole: StyleRole
    xScrollerRole: StyleRole
    xScrollerInsets: EdgeInsets
    xHeaderView: array[LayoutAxis, View]
    xCornerView: View
    xRuler: array[LayoutAxis, RulerPlaceholder]
    xDynamicScrolling: bool
    xKeyboardScrollAnimation: BackRef[KeyboardScrollAnimation]
    xKeyboardScrollTarget: Point
    xReflectedDocumentSize: Size ## Document size the scrollers last showed.

  KeyboardScrollAnimation = ref object of PropertyAnimation[Point]
    backRefs: BackRefSet[KeyboardScrollAnimation]

  ScrollViewLayout = object
    visibleAxes: set[LayoutAxis]
    clipFrame: Rect
    horizontalHeaderFrame: Rect
    verticalHeaderFrame: Rect
    cornerFrame: Rect
    horizontalScrollerFrame: Rect
    verticalScrollerFrame: Rect

const
  KeyboardScrollDuration = initDuration(milliseconds = 140)
  KeyboardScrollRows = 4.0'f32
  KeyboardScrollPageFraction = 0.25'f32

func normalizedScrollerThickness(value: float32): float32 =
  max(value, 0.0'f32)

func normalizedLineScroll(value: float32): float32 =
  max(value, 1.0'f32)

func normalizedPageScroll(value: float32): float32 =
  max(value, 1.0'f32)

func normalizedRulerThickness(value: float32): float32 =
  max(value, 0.0'f32)

func normalizedInsets(insets: EdgeInsets): EdgeInsets =
  insets(
    max(insets.top, 0.0'f32),
    max(insets.left, 0.0'f32),
    max(insets.bottom, 0.0'f32),
    max(insets.right, 0.0'f32),
  )

proc contentOffset*(scrollView: ScrollView): Point
proc `contentOffset=`*(scrollView: ScrollView, offset: Point)
proc horizontalScrollerRect*(scrollView: ScrollView): Rect
proc verticalScrollerRect*(scrollView: ScrollView): Rect
proc drawScroller*(context: DrawContext, track, knob: Rect, style: ScrollViewStyle)
proc scrollViewRole*(scrollView: ScrollView): StyleRole
proc scrollerRole*(scrollView: ScrollView): StyleRole

proc documentRect*(clipView: ClipView): Rect
proc lineScroll*(scrollView: ScrollView, axis: LayoutAxis): float32
proc pageScroll*(scrollView: ScrollView, axis: LayoutAxis): float32
proc reflectScrolledClipView*(scrollView: ScrollView, clipView: ClipView)

proc scrollViewStyleContext(scrollView: ScrollView): StyleContext =
  controlStyle(
    scrollView.scrollViewRole(),
    scrollView.widgetStateSet(),
    id = scrollView.styleId(),
    classes = scrollView.styleClasses(),
  )

proc scrollerStyleContext(scroller: Scroller): StyleContext =
  let owner = scroller.xScrollView.target
  if owner.isNil:
    return controlStyle(srScroller, scroller.widgetStateSet())
  controlStyle(
    owner.scrollerRole(),
    scroller.widgetStateSet(),
    id = owner.styleId(),
    classes = owner.styleClasses(),
  )

protocol ScrollTransactionAnimProtocol:
  method animContentOffset*(offset: Point)

protocol ScrollTransactionAnim of ScrollTransactionAnimProtocol:
  method animContentOffset(scrollView: ScrollView, offset: Point) =
    scrollView.contentOffset = offset

protocol DefaultScrollViewAccessibility of AccessibilityProtocol:
  method accessibilityRole(scrollView: ScrollView): AccessibilityRole =
    arScrollArea

  method accessibilityValue(scrollView: ScrollView): string =
    let offset = scrollView.contentOffset()
    $offset.x & "," & $offset.y

  method accessibilityTraits(scrollView: ScrollView): AccessibilityTraits =
    result = scrollView.xAccessibilityTraits
    if ssDisabled in scrollView.xWidgetStates:
      result.incl atDisabled
    if ssFocused in scrollView.xWidgetStates:
      result.incl atFocused

  method isAccessibilityElement(scrollView: ScrollView): bool =
    true

proc initRulerPlaceholder*(visible = false, thickness = 0.0'f32): RulerPlaceholder =
  RulerPlaceholder(visible: visible, thickness: normalizedRulerThickness(thickness))

proc documentSize*(scrollView: ScrollView): Size =
  scrollView.xClipView.documentRect().size

proc contentSize*(scrollView: ScrollView): Size =
  scrollView.documentSize()

proc headerChromeThickness(scrollView: ScrollView, axis: LayoutAxis): float32 =
  let header = scrollView.xHeaderView[axis]
  if not header.isNil:
    case axis
    of laHorizontal:
      result = max(result, header.frame.size.height)
    of laVertical:
      result = max(result, header.frame.size.width)
  if scrollView.xRuler[axis].visible:
    result = max(result, scrollView.xRuler[axis].thickness)

proc chromeContentSize(scrollView: ScrollView, boundsSize: Size): Size =
  initSize(
    max(
      boundsSize.width - scrollView.xScrollerInsets.left -
        scrollView.xScrollerInsets.right - scrollView.headerChromeThickness(laVertical),
      0.0'f32,
    ),
    max(
      boundsSize.height - scrollView.xScrollerInsets.top -
        scrollView.xScrollerInsets.bottom -
        scrollView.headerChromeThickness(laHorizontal),
      0.0'f32,
    ),
  )

proc resolveViewport(
    scrollView: ScrollView, boundsSize, documentSize: Size
): tuple[visible: set[LayoutAxis], size: Size] =
  # Measurement and tiling must subtract the same gutter, even before a wrapped
  # document has been measured. Each scrollbar can make the other necessary.
  let
    content = scrollView.chromeContentSize(boundsSize)
    policy = scrollView.xAutohidePolicy
    thickness = scrollView.xScrollerThickness
    reserve =
      scrollView.xReservesVerticalScrollerSpace and scrollView.xHasScroller[laVertical] and
      policy != sapAlways
  for _ in 0 ..< 3:
    let
      width = (if reserve or laVertical in result.visible: thickness else: 0.0'f32)
      height = (if laHorizontal in result.visible: thickness else: 0.0'f32)
    result.size =
      initSize(max(content.width - width, 0), max(content.height - height, 0))
    let previous = result.visible
    if policy == sapAlways:
      break
    if scrollView.xHasScroller[laHorizontal] and
        (policy == sapNever or documentSize.width > result.size.width):
      result.visible.incl laHorizontal
    if scrollView.xHasScroller[laVertical] and
        (policy == sapNever or documentSize.height > result.size.height):
      result.visible.incl laVertical
    if result.visible == previous:
      break

proc visibleScrollerAxes(scrollView: ScrollView): set[LayoutAxis] =
  scrollView.resolveViewport(scrollView.bounds().size, scrollView.documentSize()).visible

proc viewportSizeForDocumentSize*(
    scrollView: ScrollView, boundsSize, documentSize: Size
): Size =
  scrollView.resolveViewport(boundsSize, documentSize).size

proc viewportSize*(scrollView: ScrollView): Size =
  scrollView.viewportSizeForDocumentSize(
    scrollView.bounds().size, scrollView.documentSize()
  )

proc viewportRect*(scrollView: ScrollView): Rect =
  rect(
    initPoint(
      scrollView.xScrollerInsets.left + scrollView.headerChromeThickness(laVertical),
      scrollView.xScrollerInsets.top + scrollView.headerChromeThickness(laHorizontal),
    ),
    scrollView.viewportSize(),
  )

proc maximumContentOffset*(scrollView: ScrollView): Point =
  let
    documentSize = scrollView.documentSize()
    viewportSize = scrollView.viewportSize()
  initPoint(
    max(documentSize.width - viewportSize.width, 0.0'f32),
    max(documentSize.height - viewportSize.height, 0.0'f32),
  )

func clampedScrollFraction(value: float32): float32 =
  min(max(value, 0.0'f32), 1.0'f32)

proc contentOffsetForFraction*(
    scrollView: ScrollView, x = AutoMetric, y = AutoMetric
): Point =
  let maximumOffset = scrollView.maximumContentOffset()
  result = scrollView.contentOffset()
  if not x.isAutoMetric:
    result.x = maximumOffset.x * clampedScrollFraction(x)
  if not y.isAutoMetric:
    result.y = maximumOffset.y * clampedScrollFraction(y)

proc contentOffsetForFraction*(scrollView: ScrollView, fraction: Point): Point =
  scrollView.contentOffsetForFraction(fraction.x, fraction.y)

proc clampContentOffset(scrollView: ScrollView, offset: Point): Point =
  let
    viewportSize = scrollView.viewportSize()
    documentSize = scrollView.documentSize()
    horizontal = initScrollViewport(0.0, viewportSize.width, documentSize.width)
    vertical = initScrollViewport(0.0, viewportSize.height, documentSize.height)
  initPoint(
    horizontal.clampScrollOffset(offset.x), vertical.clampScrollOffset(offset.y)
  )

proc documentView*(clipView: ClipView): View =
  clipView.xDocumentView

proc documentRect*(clipView: ClipView): Rect =
  let document = clipView.documentView()
  if document.isNil:
    rect(0.0, 0.0, 0.0, 0.0)
  else:
    document.frame()

proc documentVisibleRect*(clipView: ClipView): Rect =
  clipView.bounds()

proc visibleRect*(clipView: ClipView): Rect =
  clipView.documentVisibleRect()

proc documentCursor*(clipView: ClipView): string =
  clipView.xDocumentCursor

proc `documentCursor=`*(clipView: ClipView, cursor: string) =
  if clipView.xDocumentCursor == cursor:
    return
  clipView.xDocumentCursor = cursor

proc drawsBackground*(clipView: ClipView): bool =
  clipView.xDrawsBackground

proc `drawsBackground=`*(clipView: ClipView, value: bool) =
  if clipView.xDrawsBackground == value:
    return
  clipView.xDrawsBackground = value
  clipView.needsDisplay = true

proc constrainScrollPoint*(clipView: ClipView, point: Point): Point =
  let owner = clipView.xScrollView.target
  if owner.isNil:
    point
  else:
    owner.clampContentOffset(point)

proc publishScrollPosition(clipView: ClipView, immediate: bool) =
  when defined(macosx) and not defined(ios):
    if clipView.xCompositorScrollTarget:
      let owner = clipView.window()
      if owner of Window:
        Window(owner).publishCompositorScroll(
          clipView, clipView.xDocumentView, immediate
        )

proc applyScrollPoint(clipView: ClipView, point: Point, immediate: bool) =
  let
    nextPoint = clipView.constrainScrollPoint(point)
    nextBounds = rect(nextPoint, clipView.bounds().size)
  if clipView.bounds() == nextBounds:
    return
  clipView.setBoundsOriginFromLayout(nextPoint)
  clipView.publishScrollPosition(immediate)
  # Scrolling bypasses the regular bounds setter, so notify observers that
  # depend on the visible region, including lazy content containers.
  emit clipView.geometryDidChange()
  let owner = clipView.xScrollView.target
  if not owner.isNil:
    owner.reflectScrolledClipView(clipView)

proc scrollToPoint*(clipView: ClipView, point: Point) =
  clipView.applyScrollPoint(point, immediate = false)

proc autoscroll*(clipView: ClipView, event: MouseEvent): bool =
  let owner = clipView.xScrollView.target
  if owner.isNil:
    return
  let
    bounds = clipView.bounds()
    edge = min(24.0'f32, min(bounds.size.width, bounds.size.height) / 4.0'f32)
  var delta = initPoint(0.0, 0.0)
  if event.location.x < bounds.minX + edge:
    delta.x = -owner.lineScroll(laHorizontal)
  elif event.location.x >= bounds.maxX - edge:
    delta.x = owner.lineScroll(laHorizontal)
  if event.location.y < bounds.minY + edge:
    delta.y = -owner.lineScroll(laVertical)
  elif event.location.y >= bounds.maxY - edge:
    delta.y = owner.lineScroll(laVertical)
  if delta.x == 0.0'f32 and delta.y == 0.0'f32:
    return false
  let nextPoint = clipView.constrainScrollPoint(bounds.origin.offset(delta.x, delta.y))
  result = nextPoint != bounds.origin
  if result:
    clipView.scrollToPoint(nextPoint)

protocol DefaultClipViewDrawing of ViewDrawingProtocol:
  method draw(clipView: ClipView, context: DrawContext) =
    if clipView.drawsBackground():
      discard context.addRenderRectangle(
        context.renderRectFor(context.bounds),
        fill(clipView.backgroundColor()),
        color(0.0, 0.0, 0.0, 0.0),
        0.0'f32,
        0.0'f32,
      )

protocol DefaultClipViewGeometry of ViewProtocol:
  method `bounds=`(clipView: ClipView, bounds: Rect) =
    let constrained = rect(clipView.constrainScrollPoint(bounds.origin), bounds.size)
    if clipView.xBounds == constrained:
      return
    let previousBounds = clipView.xBounds
    clipView.xBounds = rect(constrained.origin, constrained.size)
    clipView.publishScrollPosition(immediate = false)
    emit clipView.layoutInputChanged(lirBounds)
    emit clipView.geometryDidChange()
    if previousBounds.size == constrained.size:
      clipView.markRenderStructureChanged()
    else:
      clipView.needsDisplay = true
    let owner = clipView.xScrollView.target
    if not owner.isNil:
      owner.reflectScrolledClipView(clipView)

proc horizontalHeaderRect(scrollView: ScrollView): Rect =
  if scrollView.xHeaderView[laHorizontal].isNil:
    return rect(0.0, 0.0, 0.0, 0.0)
  let
    viewport = scrollView.viewportRect()
    height = scrollView.headerChromeThickness(laHorizontal)
  if height <= 0.0'f32:
    return rect(0.0, 0.0, 0.0, 0.0)
  rect(viewport.origin.x, scrollView.xScrollerInsets.top, viewport.size.width, height)

proc verticalHeaderRect(scrollView: ScrollView): Rect =
  if scrollView.xHeaderView[laVertical].isNil:
    return rect(0.0, 0.0, 0.0, 0.0)
  let
    viewport = scrollView.viewportRect()
    width = scrollView.headerChromeThickness(laVertical)
  if width <= 0.0'f32:
    return rect(0.0, 0.0, 0.0, 0.0)
  rect(scrollView.xScrollerInsets.left, viewport.origin.y, width, viewport.size.height)

proc cornerViewRect(scrollView: ScrollView): Rect =
  if scrollView.xCornerView.isNil:
    return rect(0.0, 0.0, 0.0, 0.0)
  let
    visibleAxes = scrollView.visibleScrollerAxes()
    viewport = scrollView.viewportRect()
    horizontalHeaderHeight = scrollView.headerChromeThickness(laHorizontal)
    verticalHeaderWidth = scrollView.headerChromeThickness(laVertical)
    scrollerWidth =
      if laVertical in visibleAxes: scrollView.xScrollerThickness else: 0.0'f32
    scrollerHeight =
      if laHorizontal in visibleAxes: scrollView.xScrollerThickness else: 0.0'f32

  if horizontalHeaderHeight > 0.0'f32 and scrollerWidth > 0.0'f32:
    return rect(
      viewport.origin.x + viewport.size.width,
      scrollView.xScrollerInsets.top,
      scrollerWidth,
      horizontalHeaderHeight,
    )
  if verticalHeaderWidth > 0.0'f32 and scrollerHeight > 0.0'f32:
    return rect(
      scrollView.xScrollerInsets.left,
      viewport.origin.y + viewport.size.height,
      verticalHeaderWidth,
      scrollerHeight,
    )
  if scrollerWidth > 0.0'f32 and scrollerHeight > 0.0'f32:
    return rect(
      viewport.origin.x + viewport.size.width,
      viewport.origin.y + viewport.size.height,
      scrollerWidth,
      scrollerHeight,
    )
  rect(0.0, 0.0, 0.0, 0.0)

proc resolvedScrollViewLayout(scrollView: ScrollView): ScrollViewLayout =
  result.visibleAxes = scrollView.visibleScrollerAxes()
  result.clipFrame = scrollView.viewportRect()
  result.horizontalHeaderFrame = scrollView.horizontalHeaderRect()
  result.verticalHeaderFrame = scrollView.verticalHeaderRect()
  result.cornerFrame = scrollView.cornerViewRect()
  result.horizontalScrollerFrame = scrollView.horizontalScrollerRect()
  result.verticalScrollerFrame = scrollView.verticalScrollerRect()

proc applyChromeFrameFromLayout(view: View, frame: Rect) =
  if view.isNil:
    return
  view.setFrameFromLayout(frame)
  view.setHiddenFromLayout(frame.size.width <= 0.0'f32 or frame.size.height <= 0.0'f32)

proc tile*(scrollView: ScrollView) =
  let
    layout = scrollView.resolvedScrollViewLayout()
    clipBounds = scrollView.xClipView.bounds()
  scrollView.xClipView.setFrameFromLayout(layout.clipFrame)
  scrollView.xClipView.setBoundsOriginFromLayout(
    scrollView.xClipView.constrainScrollPoint(scrollView.contentOffset())
  )
  if clipBounds != scrollView.xClipView.bounds():
    scrollView.xClipView.publishScrollPosition(immediate = false)
  applyChromeFrameFromLayout(
    scrollView.xHeaderView[laHorizontal], layout.horizontalHeaderFrame
  )
  applyChromeFrameFromLayout(
    scrollView.xHeaderView[laVertical], layout.verticalHeaderFrame
  )
  applyChromeFrameFromLayout(scrollView.xCornerView, layout.cornerFrame)
  scrollView.xScroller[laHorizontal].setFrameFromLayout(layout.horizontalScrollerFrame)
  scrollView.xScroller[laHorizontal].setHiddenFromLayout(
    laHorizontal notin layout.visibleAxes
  )
  scrollView.xScroller[laVertical].setFrameFromLayout(layout.verticalScrollerFrame)
  scrollView.xScroller[laVertical].setHiddenFromLayout(
    laVertical notin layout.visibleAxes
  )
  let documentSize = scrollView.documentSize()
  if documentSize != scrollView.xReflectedDocumentSize:
    # The knobs are sized from the document, so redraw the visible scrollers.
    scrollView.xReflectedDocumentSize = documentSize
    for scroller in scrollView.xScroller:
      if not scroller.isHidden():
        scroller.needsDisplay = true

proc clipView*(scrollView: ScrollView): ClipView =
  scrollView.xClipView

proc contentView*(scrollView: ScrollView): View =
  scrollView.clipView()

proc `usesCompositorScrolling=`*(scrollView: ScrollView, enabled: bool) =
  ## Opt a buffered document into the dedicated Cocoa transform path.
  when defined(macosx) and not defined(ios):
    let clip = scrollView.xClipView
    if clip.xCompositorScrollTarget != enabled:
      clip.xCompositorScrollTarget = enabled
      clip.markRenderStructureChanged()

proc horizontalScroller*(scrollView: ScrollView): Scroller =
  scrollView.xScroller[laHorizontal]

proc verticalScroller*(scrollView: ScrollView): Scroller =
  scrollView.xScroller[laVertical]

proc documentView*(scrollView: ScrollView): View =
  scrollView.xDocumentView

proc documentFrameDidChange(scrollView: ScrollView) {.slot.} =
  ## Keep the scrollers in step when the document grows or shrinks on its
  ## own, such as text that lays out to a new height. A move alone costs
  ## nothing. A new size only asks for the scroll view's own layout, so
  ## several resizes retile once, in the next layout pass, rather than inside
  ## the document's frame change.
  let document = scrollView.xDocumentView
  if not document.isNil and document.frame().size != scrollView.xReflectedDocumentSize:
    scrollView.needsLayout = true

proc `documentView=`*(scrollView: ScrollView, documentView: View) =
  if scrollView.xDocumentView == documentView:
    return
  let previous = scrollView.xDocumentView
  if not previous.isNil:
    previous.disconnect(geometryDidChange, scrollView, documentFrameDidChange)
    previous.disconnect(solvedFrameDidChange, scrollView, documentFrameDidChange)
    previous.removeFromSuperview()
  scrollView.xDocumentView = documentView
  scrollView.xClipView.xDocumentView = documentView
  scrollView.xClipView.publishScrollPosition(immediate = false)
  if not documentView.isNil:
    documentView.autoresizingMaskConstraints = false
    scrollView.xClipView.addSubview(documentView)
    # Frames set directly emit `geometryDidChange`; constraint layout emits
    # `solvedFrameDidChange`.
    documentView.connect(geometryDidChange, scrollView, documentFrameDidChange)
    documentView.connect(solvedFrameDidChange, scrollView, documentFrameDidChange)
  scrollView.tile()
  scrollView.invalidateContainerMetrics()
  scrollView.needsDisplay = true

proc contentOffset*(scrollView: ScrollView): Point =
  scrollView.xClipView.constrainScrollPoint(scrollView.xClipView.bounds().origin)

proc applyContentOffset(scrollView: ScrollView, offset: Point, immediate: bool) =
  scrollView.tile()
  let nextOffset = scrollView.clampContentOffset(offset)
  let oldOffset = scrollView.contentOffset()
  if oldOffset == nextOffset:
    return
  discard scrollView.withProtocol(ScrollTransactionAnim)
  discard recordPropertyAnimation(
    DynamicAgent(scrollView), animContentOffset(), oldOffset, nextOffset
  )
  scrollView.xClipView.applyScrollPoint(nextOffset, immediate)

proc `contentOffset=`*(scrollView: ScrollView, offset: Point) =
  scrollView.applyContentOffset(offset, immediate = false)

proc scrollTo*(scrollView: ScrollView, offset: Point) =
  scrollView.contentOffset = offset

proc scrollToFraction*(scrollView: ScrollView, x = AutoMetric, y = AutoMetric) =
  scrollView.scrollTo(scrollView.contentOffsetForFraction(x, y))

proc scrollToFraction*(scrollView: ScrollView, fraction: Point) =
  scrollView.scrollToFraction(fraction.x, fraction.y)

proc scrollBy*(scrollView: ScrollView, delta: Point) =
  let current = scrollView.contentOffset()
  scrollView.contentOffset = initPoint(current.x + delta.x, current.y + delta.y)

proc finishKeyboardScroll(scrollView: ScrollView) {.slot.} =
  scrollView.xKeyboardScrollAnimation.clear()

proc cancelKeyboardScroll*(scrollView: ScrollView) =
  ## Stop an in-flight keyboard scroll before selecting or revealing other content.
  if scrollView.xKeyboardScrollAnimation.isNil:
    return
  let animation = scrollView.xKeyboardScrollAnimation.target
  scrollView.xKeyboardScrollAnimation.clear()
  let owner = scrollView.window()
  if owner of Window:
    discard Window(owner).stopAnimation(animation)
  else:
    animation.stop()

proc scrollByKeyboard(scrollView: ScrollView, delta: Point) =
  let
    current = scrollView.contentOffset()
    start =
      if not scrollView.xKeyboardScrollAnimation.isNil and
          scrollView.xKeyboardScrollAnimation.target.isRunning:
        scrollView.xKeyboardScrollTarget
      else:
        current
    target =
      scrollView.clampContentOffset(initPoint(start.x + delta.x, start.y + delta.y))
  scrollView.cancelKeyboardScroll()
  if target == current:
    return
  discard scrollView.withProtocol(ScrollTransactionAnim)
  let animation = KeyboardScrollAnimation()
  initPropertyAnimationFields[Point](
    PropertyAnimation[Point](animation),
    DynamicAgent(scrollView),
    animContentOffset(),
    current,
    target,
    KeyboardScrollDuration,
  )
  animation.timing = easeOutTiming()
  scrollView.xKeyboardScrollTarget = target
  scrollView.xKeyboardScrollAnimation.set(animation, animation.backRefs)
  animation.connect(finished, scrollView, finishKeyboardScroll)
  let owner = scrollView.window()
  if not (owner of Window) or not Window(owner).startAnimation(animation):
    scrollView.xKeyboardScrollAnimation.clear()
    scrollView.contentOffset = target

proc handleScrollNavigationKey*(scrollView: ScrollView, event: KeyEvent): bool =
  ## Smoothly scroll arrows by four lines, Page Up/Down by a page, and Space
  ## by a quarter viewport. Repeated keys accumulate; offsets stay within bounds.
  ## Return false for modified keys or an axis without overflow, so an enclosing
  ## scroll container can handle it.
  if scrollView.isNil or event.modifiers != {}:
    return
  let delta =
    case event.key
    of keyArrowLeft:
      initPoint(-scrollView.lineScroll(laHorizontal) * KeyboardScrollRows, 0)
    of keyArrowRight:
      initPoint(scrollView.lineScroll(laHorizontal) * KeyboardScrollRows, 0)
    of keyArrowUp:
      initPoint(0, -scrollView.lineScroll(laVertical) * KeyboardScrollRows)
    of keyArrowDown:
      initPoint(0, scrollView.lineScroll(laVertical) * KeyboardScrollRows)
    of keyPageUp:
      initPoint(0, -scrollView.pageScroll(laVertical))
    of keyPageDown:
      initPoint(0, scrollView.pageScroll(laVertical))
    of keySpace:
      initPoint(0, scrollView.viewportSize().height * KeyboardScrollPageFraction)
    else:
      return
  let maximum = scrollView.maximumContentOffset()
  if (delta.x != 0 and maximum.x <= 0) or (delta.y != 0 and maximum.y <= 0):
    return
  scrollView.scrollByKeyboard(delta)
  true

proc scrollRectToVisible*(scrollView: ScrollView, rect: Rect): bool =
  let
    currentOffset = scrollView.contentOffset()
    viewportSize = scrollView.viewportSize()
    viewport = rect(currentOffset, viewportSize)
  var nextOffset = currentOffset

  if viewportSize.width > 0.0'f32:
    if rect.minX < viewport.minX:
      nextOffset.x = rect.minX
    elif rect.maxX > viewport.maxX:
      nextOffset.x =
        if rect.size.width > viewportSize.width:
          rect.minX
        else:
          rect.maxX - viewportSize.width

  if viewportSize.height > 0.0'f32:
    if rect.minY < viewport.minY:
      nextOffset.y = rect.minY
    elif rect.maxY > viewport.maxY:
      nextOffset.y =
        if rect.size.height > viewportSize.height:
          rect.minY
        else:
          rect.maxY - viewportSize.height

  nextOffset = scrollView.clampContentOffset(nextOffset)
  result = nextOffset != currentOffset
  if result:
    scrollView.contentOffset = nextOffset

func controlScrollMultiplier*(scrollView: ScrollView): float32 =
  ## The multiplier applied to wheel movement while Control is held.
  scrollView.xControlScrollMultiplier

proc `controlScrollMultiplier=`*(scrollView: ScrollView, value: float32) =
  ## Set the Control-wheel multiplier. The default is 1; values must be positive.
  if not (value > 0.0'f32 and value < float32.high):
    raise
      newException(ValueError, "Control scroll multiplier must be positive and finite")
  scrollView.xControlScrollMultiplier = value

proc scrollWheelDelta*(scrollView: ScrollView, event: ScrollEvent): Point =
  let multiplier =
    if kmControl in event.modifiers: scrollView.xControlScrollMultiplier else: 1.0'f32
  if kmShift in event.modifiers and event.deltaY != 0.0'f32:
    return initPoint(
      (if event.deltaX != 0.0'f32: event.deltaX
      else: -event.deltaY) * scrollView.xLineScroll[laHorizontal] * multiplier,
      0.0'f32,
    )
  initPoint(
    event.deltaX * scrollView.xLineScroll[laHorizontal] * multiplier,
    -event.deltaY * scrollView.xLineScroll[laVertical] * multiplier,
  )

proc scrollWheelWouldMove(scrollView: ScrollView, event: ScrollEvent): bool =
  let
    delta = scrollView.scrollWheelDelta(event)
    currentOffset = scrollView.contentOffset()
    nextOffset = scrollView.clampContentOffset(
      initPoint(currentOffset.x + delta.x, currentOffset.y + delta.y)
    )
  nextOffset != currentOffset

proc scrollerMetricsChanged(scrollView: ScrollView) =
  scrollView.tile()
  scrollView.invalidateContainerMetrics()
  scrollView.needsDisplay = true

proc reflectScrolledClipView*(scrollView: ScrollView, clipView: ClipView) =
  if clipView.isNil or clipView != scrollView.xClipView:
    return
  scrollView.tile()
  for scroller in scrollView.xScroller:
    if not scroller.isNil and not scroller.isHidden():
      scroller.needsDisplay = true

proc hasScroller*(scrollView: ScrollView, axis: LayoutAxis): bool =
  scrollView.xHasScroller[axis]

proc setHasScroller*(scrollView: ScrollView, axis: LayoutAxis, value: bool) =
  if scrollView.xHasScroller[axis] == value:
    return
  scrollView.xHasScroller[axis] = value
  scrollView.scrollerMetricsChanged()

proc hasHorizontalScroller*(scrollView: ScrollView): bool =
  scrollView.hasScroller(laHorizontal)

proc `hasHorizontalScroller=`*(scrollView: ScrollView, value: bool) =
  scrollView.setHasScroller(laHorizontal, value)

proc hasVerticalScroller*(scrollView: ScrollView): bool =
  scrollView.hasScroller(laVertical)

proc `hasVerticalScroller=`*(scrollView: ScrollView, value: bool) =
  scrollView.setHasScroller(laVertical, value)

proc reservesVerticalScrollerSpace*(scrollView: ScrollView): bool =
  scrollView.xReservesVerticalScrollerSpace

proc `reservesVerticalScrollerSpace=`*(scrollView: ScrollView, reserve: bool) =
  ## Keep the viewport width stable when the vertical scroller auto-hides.
  if scrollView.xReservesVerticalScrollerSpace == reserve:
    return
  scrollView.xReservesVerticalScrollerSpace = reserve
  scrollView.scrollerMetricsChanged()

proc autohidesScrollers*(scrollView: ScrollView): bool =
  scrollView.xAutohidePolicy == sapWhenNeeded

proc `autohidesScrollers=`*(scrollView: ScrollView, value: bool) =
  let policy = if value: sapWhenNeeded else: sapNever
  if scrollView.xAutohidePolicy == policy:
    return
  scrollView.xAutohidePolicy = policy
  scrollView.scrollerMetricsChanged()

proc autohidePolicy*(scrollView: ScrollView): ScrollerAutohidePolicy =
  scrollView.xAutohidePolicy

proc `autohidePolicy=`*(scrollView: ScrollView, policy: ScrollerAutohidePolicy) =
  if scrollView.xAutohidePolicy == policy:
    return
  scrollView.xAutohidePolicy = policy
  scrollView.scrollerMetricsChanged()

proc scrollerThickness*(scrollView: ScrollView): float32 =
  scrollView.xScrollerThickness

proc `scrollerThickness=`*(scrollView: ScrollView, value: float32) =
  let nextValue = value.normalizedScrollerThickness()
  if scrollView.xScrollerThickness == nextValue:
    return
  scrollView.xScrollerThickness = nextValue
  scrollView.scrollerMetricsChanged()

proc lineScroll*(scrollView: ScrollView): float32 =
  scrollView.xLineScroll[laVertical]

proc lineScroll*(scrollView: ScrollView, axis: LayoutAxis): float32 =
  scrollView.xLineScroll[axis]

proc `lineScroll=`*(scrollView: ScrollView, value: float32) =
  let normalized = value.normalizedLineScroll()
  scrollView.xLineScroll[laHorizontal] = normalized
  scrollView.xLineScroll[laVertical] = normalized

proc setLineScroll*(scrollView: ScrollView, axis: LayoutAxis, value: float32) =
  scrollView.xLineScroll[axis] = value.normalizedLineScroll()

proc horizontalLineScroll*(scrollView: ScrollView): float32 =
  scrollView.lineScroll(laHorizontal)

proc `horizontalLineScroll=`*(scrollView: ScrollView, value: float32) =
  scrollView.setLineScroll(laHorizontal, value)

proc verticalLineScroll*(scrollView: ScrollView): float32 =
  scrollView.lineScroll(laVertical)

proc `verticalLineScroll=`*(scrollView: ScrollView, value: float32) =
  scrollView.setLineScroll(laVertical, value)

proc pageScroll*(scrollView: ScrollView, axis: LayoutAxis): float32 =
  if scrollView.xPageScroll[axis] <= 0.0'f32:
    return scrollView.viewportSize().axisSize(axis)
  scrollView.xPageScroll[axis]

proc pageScroll*(scrollView: ScrollView): float32 =
  scrollView.pageScroll(laVertical)

proc `pageScroll=`*(scrollView: ScrollView, value: float32) =
  let normalized = value.normalizedPageScroll()
  scrollView.xPageScroll[laHorizontal] = normalized
  scrollView.xPageScroll[laVertical] = normalized

proc setPageScroll*(scrollView: ScrollView, axis: LayoutAxis, value: float32) =
  scrollView.xPageScroll[axis] = value.normalizedPageScroll()

proc horizontalPageScroll*(scrollView: ScrollView): float32 =
  scrollView.pageScroll(laHorizontal)

proc `horizontalPageScroll=`*(scrollView: ScrollView, value: float32) =
  scrollView.setPageScroll(laHorizontal, value)

proc verticalPageScroll*(scrollView: ScrollView): float32 =
  scrollView.pageScroll(laVertical)

proc `verticalPageScroll=`*(scrollView: ScrollView, value: float32) =
  scrollView.setPageScroll(laVertical, value)

proc borderType*(scrollView: ScrollView): ScrollViewBorderType =
  scrollView.xBorderType

proc `borderType=`*(scrollView: ScrollView, borderType: ScrollViewBorderType) =
  if scrollView.xBorderType == borderType:
    return
  scrollView.xBorderType = borderType
  scrollView.needsDisplay = true

proc drawsBackground*(scrollView: ScrollView): bool =
  scrollView.xDrawsBackground

proc `drawsBackground=`*(scrollView: ScrollView, value: bool) =
  if scrollView.xDrawsBackground == value:
    return
  scrollView.xDrawsBackground = value
  scrollView.needsDisplay = true

proc scrollViewRole*(scrollView: ScrollView): StyleRole =
  scrollView.xScrollViewRole

proc `scrollViewRole=`*(scrollView: ScrollView, role: StyleRole) =
  if scrollView.xScrollViewRole == role:
    return
  scrollView.xScrollViewRole = role
  scrollView.invalidateIntrinsicContentSize()
  scrollView.needsDisplay = true

proc scrollerRole*(scrollView: ScrollView): StyleRole =
  scrollView.xScrollerRole

proc `scrollerRole=`*(scrollView: ScrollView, role: StyleRole) =
  if scrollView.xScrollerRole == role:
    return
  scrollView.xScrollerRole = role
  for scroller in scrollView.xScroller:
    if not scroller.isNil:
      scroller.invalidateIntrinsicContentSize()
  scrollView.needsDisplay = true
  for scroller in scrollView.xScroller:
    scroller.needsDisplay = true

proc scrollerInsets*(scrollView: ScrollView): EdgeInsets =
  scrollView.xScrollerInsets

proc `scrollerInsets=`*(scrollView: ScrollView, insets: EdgeInsets) =
  let normalized = insets.normalizedInsets()
  if scrollView.xScrollerInsets == normalized:
    return
  scrollView.xScrollerInsets = normalized
  scrollView.scrollerMetricsChanged()

proc headerView*(scrollView: ScrollView, axis: LayoutAxis): View =
  scrollView.xHeaderView[axis]

proc setHeaderView*(scrollView: ScrollView, axis: LayoutAxis, view: View) =
  if scrollView.xHeaderView[axis] == view:
    return
  if not scrollView.xHeaderView[axis].isNil:
    scrollView.xHeaderView[axis].removeFromSuperview()
  scrollView.xHeaderView[axis] = view
  if not view.isNil:
    view.autoresizingMaskConstraints = false
    scrollView.addSubview(view)
  scrollView.scrollerMetricsChanged()

proc horizontalHeaderView*(scrollView: ScrollView): View =
  scrollView.headerView(laHorizontal)

proc `horizontalHeaderView=`*(scrollView: ScrollView, view: View) =
  scrollView.setHeaderView(laHorizontal, view)

proc verticalHeaderView*(scrollView: ScrollView): View =
  scrollView.headerView(laVertical)

proc `verticalHeaderView=`*(scrollView: ScrollView, view: View) =
  scrollView.setHeaderView(laVertical, view)

proc cornerView*(scrollView: ScrollView): View =
  scrollView.xCornerView

proc `cornerView=`*(scrollView: ScrollView, view: View) =
  if scrollView.xCornerView == view:
    return
  if not scrollView.xCornerView.isNil:
    scrollView.xCornerView.removeFromSuperview()
  scrollView.xCornerView = view
  if not view.isNil:
    view.autoresizingMaskConstraints = false
    scrollView.addSubview(view)
  scrollView.scrollerMetricsChanged()

proc rulerPlaceholder*(scrollView: ScrollView, axis: LayoutAxis): RulerPlaceholder =
  scrollView.xRuler[axis]

proc setRulerPlaceholder*(
    scrollView: ScrollView, axis: LayoutAxis, ruler: RulerPlaceholder
) =
  let normalized = initRulerPlaceholder(ruler.visible, ruler.thickness)
  if scrollView.xRuler[axis] == normalized:
    return
  scrollView.xRuler[axis] = normalized
  scrollView.scrollerMetricsChanged()

proc dynamicScrolling*(scrollView: ScrollView): bool =
  scrollView.xDynamicScrolling

proc `dynamicScrolling=`*(scrollView: ScrollView, value: bool) =
  if scrollView.xDynamicScrolling == value:
    return
  scrollView.xDynamicScrolling = value

proc horizontalScrollerRect*(scrollView: ScrollView): Rect =
  if laHorizontal notin scrollView.visibleScrollerAxes():
    return rect(0.0, 0.0, 0.0, 0.0)
  let viewport = scrollView.viewportRect()
  rect(
    viewport.origin.x,
    viewport.origin.y + viewport.size.height,
    viewport.size.width,
    scrollView.xScrollerThickness,
  )

proc verticalScrollerRect*(scrollView: ScrollView): Rect =
  if laVertical notin scrollView.visibleScrollerAxes():
    return rect(0.0, 0.0, 0.0, 0.0)
  let viewport = scrollView.viewportRect()
  rect(
    viewport.origin.x + viewport.size.width,
    viewport.origin.y,
    scrollView.xScrollerThickness,
    viewport.size.height,
  )

proc scrollerTrackRect*(scroller: Scroller): Rect =
  scroller.bounds()

proc scrollerKnobRect*(scroller: Scroller): Rect =
  let scrollView = scroller.xScrollView.target
  if scrollView.isNil:
    return
  let
    track = scroller.scrollerTrackRect()
    viewport = scrollView.viewportSize()
    document = scrollView.documentSize()
    offset = scrollView.contentOffset()

  case scroller.xAxis
  of laHorizontal:
    scrollerKnobRect(
      track, laHorizontal, initScrollViewport(offset.x, viewport.width, document.width)
    )
  of laVertical:
    scrollerKnobRect(
      track, laVertical, initScrollViewport(offset.y, viewport.height, document.height)
    )

proc drawScroller*(context: DrawContext, track, knob: Rect, style: ScrollViewStyle) =
  if track.isEmpty:
    return
  let trackBox = style.scrollerTrack
  discard context.addRenderRectangle(
    context.renderRectFor(track),
    trackBox.fill,
    trackBox.borderColor,
    trackBox.borderWidth,
    trackBox.cornerRadius,
    trackBox.shadows,
    cornerRadii = trackBox.cornerRadii,
  )
  if not knob.isEmpty:
    let knobBox = style.scrollerKnob
    discard context.addRenderRectangle(
      context.renderRectFor(knob.inset(insets(2.0))),
      knobBox.fill,
      knobBox.borderColor,
      knobBox.borderWidth,
      knobBox.cornerRadius,
      knobBox.shadows,
      cornerRadii = knobBox.cornerRadii.inset(2.0),
    )

proc setContentOffset(scrollView: ScrollView, axis: LayoutAxis, offset: float32) =
  var nextOffset = scrollView.contentOffset()
  case axis
  of laHorizontal:
    nextOffset.x = offset
  of laVertical:
    nextOffset.y = offset
  scrollView.contentOffset = nextOffset

proc scrollKnobTo(scroller: Scroller, point: Point) =
  let scrollView = scroller.xScrollView.target
  if scrollView.isNil:
    return
  let
    knobOrigin = scroller.xTracking.knobOriginForPoint(scroller.xAxis, point)
    track = scroller.scrollerTrackRect()
    knob = scroller.scrollerKnobRect()
    maxOffset = scrollView.maximumContentOffset().axisOffset(scroller.xAxis)
  scrollView.setContentOffset(
    scroller.xAxis,
    contentOffsetForScrollerKnobOrigin(
      track, knob, scroller.xAxis, maxOffset, knobOrigin
    ),
  )

proc scrollPageToward(scroller: Scroller, point: Point) =
  let scrollView = scroller.xScrollView.target
  if scrollView.isNil:
    return
  let
    knob = scroller.scrollerKnobRect()
    pointOnAxis = point.axisOffset(scroller.xAxis)
  if knob.isEmpty or (
    pointOnAxis >= knob.axisOrigin(scroller.xAxis) and
    pointOnAxis < knob.axisMax(scroller.xAxis)
  ):
    return

  let
    direction = if pointOnAxis < knob.axisOrigin(scroller.xAxis): -1.0'f32 else: 1.0'f32
    currentOffset = scrollView.contentOffset().axisOffset(scroller.xAxis)
    page = scrollView.pageScroll(scroller.xAxis)
  scrollView.setContentOffset(scroller.xAxis, currentOffset + direction * page)

protocol DefaultScrollViewLayout of ViewLayoutProtocol:
  method layoutStyleContext(scrollView: ScrollView): StyleContext =
    scrollView.scrollViewStyleContext()

  method managesSubviewLayout(scrollView: ScrollView, child: DynamicAgent): bool =
    if child == scrollView.xClipView or child == scrollView.xCornerView:
      return true
    for axis in LayoutAxis:
      if child == scrollView.xScroller[axis] or child == scrollView.xHeaderView[axis]:
        return true

  method layoutIntrinsicContentSize(scrollView: ScrollView): IntrinsicSize =
    NoIntrinsicContentSize

  method layoutSubviews(scrollView: ScrollView) =
    scrollView.tile()

proc ringsFocus(scrollView: ScrollView): bool =
  ## True while the view it scrolls shows keyboard focus. Like a Cocoa scroll
  ## view, it then draws that view's focus ring around its own frame.
  let document = scrollView.documentView()
  not document.isNil and document.isFocusVisible() and
    document.focusRingType() != frtNone

protocol DefaultScrollViewDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(scrollView: ScrollView): bool =
    true

  method draw(scrollView: ScrollView, context: DrawContext) =
    let
      style =
        context.appearance.resolveScrollViewStyle(scrollView.scrollViewStyleContext())
      borderWidth =
        case scrollView.borderType()
        of svbNoBorder: 0.0'f32
        of svbLineBorder, svbBezelBorder: style.box.borderWidth
      borderColor =
        if borderWidth > 0.0'f32:
          style.box.borderColor
        else:
          color(0.0, 0.0, 0.0, 0.0)
      fillStyle =
        if scrollView.drawsBackground():
          style.box.fill
        else:
          fill(color(0.0, 0.0, 0.0, 0.0))

    if scrollView.drawsBackground() or borderWidth > 0.0'f32:
      discard context.addRenderRectangle(
        context.renderRectFor(context.bounds),
        fillStyle,
        borderColor,
        borderWidth,
        style.box.cornerRadius,
        style.box.shadows,
        cornerRadii = style.box.cornerRadii,
      )
    if scrollView.ringsFocus():
      context.addFocusRing(context.renderRectFor(context.bounds), style.box)

protocol DefaultScrollerDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(scroller: Scroller): bool =
    true

  method draw(scroller: Scroller, context: DrawContext) =
    let style =
      context.appearance.resolveScrollViewStyle(scroller.scrollerStyleContext())
    context.drawScroller(
      scroller.scrollerTrackRect(), scroller.scrollerKnobRect(), style
    )

protocol DefaultScrollerEvents of ResponderEventProtocol:
  method mouseDown(scroller: Scroller, event: MouseEvent): bool =
    if event.button != mbPrimary:
      return false
    let
      track = scroller.scrollerTrackRect()
      knob = scroller.scrollerKnobRect()
    if scroller.xTracking.beginScrollerTracking(
      track, knob, scroller.xAxis, event.location
    ):
      return true
    if track.contains(event.location):
      scroller.scrollPageToward(event.location)
      return true
    false

  method mouseDragged(scroller: Scroller, event: MouseEvent): bool =
    if event.button == mbPrimary and scroller.xTracking.isDraggingKnob():
      scroller.scrollKnobTo(event.location)
      return true
    false

  method mouseUp(scroller: Scroller, event: MouseEvent): bool =
    if event.button != mbPrimary:
      return false
    if scroller.xTracking.isDraggingKnob():
      scroller.scrollKnobTo(event.location)
    scroller.xTracking.endScrollerTracking()
    true

protocol DefaultScrollViewEvents of ResponderEventProtocol:
  method wantsForwardedScrollEvents(scrollView: ScrollView, event: ScrollEvent): bool =
    not scrollView.scrollWheelWouldMove(event)

  method scrollWheel(scrollView: ScrollView, event: ScrollEvent): bool =
    if scrollView.scrollWheelWouldMove(event):
      scrollView.cancelKeyboardScroll()
      let
        current = scrollView.contentOffset()
        delta = scrollView.scrollWheelDelta(event)
      scrollView.applyContentOffset(
        initPoint(current.x + delta.x, current.y + delta.y), immediate = true
      )
      return true

protocol DefaultScrollViewNavigation of ScrollNavigationProtocol:
  method scrollKey(scrollView: ScrollView, event: KeyEvent): bool =
    scrollView.handleScrollNavigationKey(event)

protocol DefaultScrollerStyleLayout of ViewLayoutProtocol:
  method layoutStyleContext(scroller: Scroller): StyleContext =
    scroller.scrollerStyleContext()

proc initScroller(scrollView: ScrollView, axis: LayoutAxis): Scroller =
  result = Scroller()
  initViewFields(result, rect(0.0, 0.0, 0.0, 0.0))
  result.autoresizingMaskConstraints = false
  result.background = color(0.0, 0.0, 0.0, 0.0)
  result.setHiddenFromLayout(true)
  result.xScrollView.target = scrollView
  result.xAxis = axis
  discard result.withProtocol(DefaultScrollerDrawing)
  discard result.withProtocol(DefaultScrollerStyleLayout)
  discard result.withProtocol(DefaultScrollerEvents)

proc initClipView(scrollView: ScrollView, frame: Rect): ClipView =
  result = ClipView()
  initViewFields(result, frame)
  result.autoresizingMaskConstraints = false
  result.background = color(0.0, 0.0, 0.0, 0.0)
  result.clipsToBounds = true
  result.xScrollView.target = scrollView
  result.xDrawsBackground = false
  discard result.withProtocol(DefaultClipViewDrawing)
  discard result.withProtocol(DefaultClipViewGeometry)

proc initScrollViewFields*(scrollView: ScrollView, frame: Rect = AutoRect) =
  initViewFields(scrollView, frame)
  scrollView.background = color(0.0, 0.0, 0.0, 0.0)
  scrollView.clipsToBounds = true
  scrollView.xDrawsBackground = true
  scrollView.xHasScroller[laHorizontal] = false
  scrollView.xHasScroller[laVertical] = false
  scrollView.xAutohidePolicy = sapWhenNeeded
  scrollView.xScrollerThickness = 12.0'f32
  scrollView.xLineScroll[laHorizontal] = 16.0'f32
  scrollView.xLineScroll[laVertical] = 16.0'f32
  scrollView.xControlScrollMultiplier = 1.0'f32
  scrollView.xPageScroll[laHorizontal] = 0.0'f32
  scrollView.xPageScroll[laVertical] = 0.0'f32
  scrollView.xBorderType = svbNoBorder
  scrollView.xScrollViewRole = srScrollView
  scrollView.xScrollerRole = srScroller
  scrollView.xScrollerInsets = insets(0.0)
  scrollView.xDynamicScrolling = true
  scrollView.xClipView = initClipView(scrollView, scrollView.bounds())
  scrollView.xScroller[laHorizontal] = initScroller(scrollView, laHorizontal)
  scrollView.xScroller[laVertical] = initScroller(scrollView, laVertical)
  scrollView.addSubview(scrollView.xClipView)
  scrollView.addSubview(scrollView.xScroller[laHorizontal])
  scrollView.addSubview(scrollView.xScroller[laVertical])
  discard scrollView.withProtocol(DefaultScrollViewLayout)
  discard scrollView.withProtocol(DefaultScrollViewDrawing)
  discard scrollView.withProtocol(DefaultScrollViewEvents)
  discard scrollView.withProtocol(DefaultScrollViewNavigation)
  discard scrollView.withProtocol(DefaultScrollViewAccessibility)

proc newScrollView*(frame: Rect = AutoRect, documentView: View = nil): ScrollView =
  result = ScrollView()
  result.initScrollViewFields(frame)
  result.documentView = documentView
