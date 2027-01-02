## A title bar that an app draws itself, for a window without `wsmTitled`.
##
## The bar shows a title and an optional subtitle in its middle, the app's own
## views at its start and end, and the window buttons in the desktop's layout
## (`systemDecorationLayout`). Pressing and dragging its empty space moves the
## window; a double click maximizes or restores it.
##
## Themes style it through the `header-bar` role: its background, corner radii,
## padding, `-nimkit-minimum-size` (height), `-nimkit-item-gap` (space between
## items), `-nimkit-indicator-size` (window button size) and a bottom line of
## `-nimkit-separator-thickness` in `border-color`. The title and subtitle are
## labels with the `header-bar-title` and `header-bar-subtitle` classes; the
## window buttons are buttons with the `window-button` class.

import sigils/core
import sigils/selectors

import ../accessibility/accessibility
import ../app/[decorationlayouts, windows]
import ../controls/buttons
import ../core/[events, selectors, types]
import ../drawing
import ../text/textfields
import ../themes
from ../view/viewgeometry import applyLayoutFrame
import ../view/views

export decorationlayouts, views

type
  HeaderBar* = ref object of View
    xTitleLabel, xSubtitleLabel: Label
    xStartViews, xEndViews: seq[View]
    xStartButtons, xEndButtons: seq[Button]
    xDecorationLayout: string
    xShowsWindowButtons: bool
    xPressed: bool

  HeaderMetrics = object
    style: BoxStyle
    gap, buttonSize: float32

const
  DefaultItemGap = 6.0'f32
  DefaultWindowButtonSize = 24.0'f32
  WindowButtonClass* = "window-button"
  HeaderBarTitleClass* = "header-bar-title"
  HeaderBarSubtitleClass* = "header-bar-subtitle"

proc headerStyleContext(bar: HeaderBar): StyleContext =
  controlStyle(
    srHeaderBar, bar.widgetStateSet(), id = bar.styleId, classes = bar.styleClasses
  )

proc metrics(bar: HeaderBar): HeaderMetrics =
  let
    appearance = bar.effectiveAppearance()
    context = bar.headerStyleContext()
  HeaderMetrics(
    style: appearance.resolveBoxStyle(context),
    gap: appearance.resolveLength(context, StyleItemGap, DefaultItemGap),
    buttonSize:
      appearance.resolveLength(context, StyleIndicatorSize, DefaultWindowButtonSize),
  )

protocol HeaderBarLifecycleSlots of ViewLifecycleProtocol:
  proc removeHeaderItem(bar: HeaderBar, child: View) {.slotFor: willRemoveSubview.} =
    let start = bar.xStartViews.find(child)
    if start >= 0:
      bar.xStartViews.delete(start)
    let finish = bar.xEndViews.find(child)
    if finish >= 0:
      bar.xEndViews.delete(finish)

proc startItems(bar: HeaderBar): seq[View] =
  for button in bar.xStartButtons:
    result.add button
  result.add bar.xStartViews

proc endItems(bar: HeaderBar): seq[View] =
  result = bar.xEndViews
  for button in bar.xEndButtons:
    result.add button

proc isWindowButton(view: View): bool =
  view.hasStyleClass(WindowButtonClass)

proc itemSize(view: View, metrics: HeaderMetrics): Size =
  if view.isWindowButton():
    initSize(metrics.buttonSize, metrics.buttonSize)
  else:
    let fitted = view.sizeThatFits()
    # Views without a natural size, such as pop-up buttons, keep their frame's.
    if fitted.width > 0.0'f32 and fitted.height > 0.0'f32:
      fitted
    else:
      view.frame().size

proc itemSpacing(a, b: View, metrics: HeaderMetrics): float32 =
  ## The item gap inside a group, twice that between window buttons and views.
  (if a.isWindowButton() == b.isWindowButton(): metrics.gap
  else: metrics.gap * 2)

proc titleSize(bar: HeaderBar): Size =
  let title = bar.xTitleLabel.sizeThatFits()
  result = title
  if not bar.xSubtitleLabel.hidden:
    let subtitle = bar.xSubtitleLabel.sizeThatFits()
    result = initSize(max(title.width, subtitle.width), title.height + subtitle.height)

proc barHeight(bar: HeaderBar): float32 =
  let metrics = bar.metrics()
  result = bar.titleSize().height
  for item in bar.startItems() & bar.endItems():
    result = max(result, item.itemSize(metrics).height)
  result =
    max(metrics.style.minSize.height, result + metrics.style.contentInsets.vertical)

proc layoutBar(bar: HeaderBar) =
  let
    bounds = bar.bounds()
    metrics = bar.metrics()
    insets = metrics.style.contentInsets
    middle = bounds.minY + insets.top + (bounds.size.height - insets.vertical) / 2
  var
    left = bounds.minX + insets.left
    right = bounds.maxX - insets.right
    previous: View
  for item in bar.startItems():
    let size = item.itemSize(metrics)
    if not previous.isNil:
      left += itemSpacing(previous, item, metrics)
    item.applyLayoutFrame(rect(left, middle - size.height / 2, size.width, size.height))
    left += size.width
    previous = item
  previous = nil
  let ending = bar.endItems()
  for index in countdown(ending.high, 0):
    let
      item = ending[index]
      size = item.itemSize(metrics)
    if not previous.isNil:
      right -= itemSpacing(item, previous, metrics)
    right -= size.width
    item.applyLayoutFrame(
      rect(right, middle - size.height / 2, size.width, size.height)
    )
    previous = item

  # The title is centered on the bar, moved aside only as far as the items
  # at either end need.
  let
    lowest = left + metrics.gap * 2
    highest = right - metrics.gap * 2
    text = bar.titleSize()
    width = max(min(text.width, highest - lowest), 0.0'f32)
    origin = clamp(
      bounds.minX + (bounds.size.width - width) / 2,
      lowest,
      max(highest - width, lowest),
    )
    top = middle - text.height / 2
    titleHeight = bar.xTitleLabel.sizeThatFits().height
  bar.xTitleLabel.applyLayoutFrame(rect(origin, top, width, titleHeight))
  if not bar.xSubtitleLabel.hidden:
    bar.xSubtitleLabel.applyLayoutFrame(
      rect(origin, top + titleHeight, width, text.height - titleHeight)
    )

proc windowAction(bar: HeaderBar, kind: WindowButtonKind) =
  let owner = bar.window()
  if owner of Window:
    let window = Window(owner)
    case kind
    of wbkMinimize:
      window.performMinimize()
    of wbkMaximize:
      window.zoom()
    of wbkClose:
      window.close()

proc newWindowButton(bar: HeaderBar, kind: WindowButtonKind): Button =
  let label =
    case kind
    of wbkMinimize: "Minimize"
    of wbkMaximize: "Maximize"
    of wbkClose: "Close"
  result = newButton("")
  result.autoresizingMaskConstraints = false
  result.addStyleClass(WindowButtonClass)
  result.focusable = false
  result.accessibilityLabel = label
  result.toolTip = label
  result.icon =
    case kind
    of wbkMinimize:
      windowMinimizeIcon()
    of wbkMaximize:
      windowMaximizeIcon()
    of wbkClose:
      windowCloseIcon()
  let action = actionSelector("nimkit.headerBarWindowButton")
  result.action = action
  result.target = newActionTarget(action, bar, kind) do(
    target: HeaderBar, kind: WindowButtonKind, sender: DynamicAgent
  ):
    target.windowAction(kind)

proc rebuildWindowButtons(bar: HeaderBar) =
  for button in bar.xStartButtons & bar.xEndButtons:
    button.removeFromSuperview()
  bar.xStartButtons.setLen(0)
  bar.xEndButtons.setLen(0)
  if bar.xShowsWindowButtons:
    let layout = parseDecorationLayout(bar.xDecorationLayout)
    for kind in layout.start:
      bar.xStartButtons.add bar.newWindowButton(kind)
    for kind in layout.finish:
      bar.xEndButtons.add bar.newWindowButton(kind)
    for button in bar.xStartButtons & bar.xEndButtons:
      bar.addSubview(button)
  bar.needsLayout = true

proc title*(bar: HeaderBar): string =
  bar.xTitleLabel.text

proc `title=`*(bar: HeaderBar, title: string) =
  bar.xTitleLabel.text = title
  bar.needsLayout = true

proc subtitle*(bar: HeaderBar): string =
  bar.xSubtitleLabel.text

proc `subtitle=`*(bar: HeaderBar, subtitle: string) =
  ## An empty subtitle hides the second line.
  bar.xSubtitleLabel.text = subtitle
  bar.xSubtitleLabel.hidden = subtitle.len == 0
  bar.invalidateIntrinsicContentSize()
  bar.needsLayout = true

proc titleLabel*(bar: HeaderBar): Label =
  bar.xTitleLabel

proc subtitleLabel*(bar: HeaderBar): Label =
  bar.xSubtitleLabel

proc decorationLayout*(bar: HeaderBar): string =
  bar.xDecorationLayout

proc `decorationLayout=`*(bar: HeaderBar, layout: string) =
  ## Which window buttons to show and where, in GTK syntax such as
  ## `"close:maximize"`. Defaults to `systemDecorationLayout()`.
  bar.xDecorationLayout = layout
  bar.rebuildWindowButtons()

proc showsWindowButtons*(bar: HeaderBar): bool =
  bar.xShowsWindowButtons

proc `showsWindowButtons=`*(bar: HeaderBar, shows: bool) =
  ## False for a bar inside a window whose system title bar is kept.
  bar.xShowsWindowButtons = shows
  bar.rebuildWindowButtons()

proc windowButtons*(bar: HeaderBar): seq[Button] =
  ## The window buttons, from left to right.
  bar.xStartButtons & bar.xEndButtons

proc startViews*(bar: HeaderBar): seq[View] =
  bar.xStartViews

proc endViews*(bar: HeaderBar): seq[View] =
  bar.xEndViews

proc addStartView*(bar: HeaderBar, view: View) =
  ## Adds `view` at the bar's start, after the window buttons there and the
  ## views added before it. Its size is its fitting size, or its frame's size
  ## for a view without one, such as a pop-up button.
  view.autoresizingMaskConstraints = false
  bar.addSubview(view)
  bar.xStartViews.add view
  bar.needsLayout = true

proc addEndView*(bar: HeaderBar, view: View) =
  ## Adds `view` at the bar's end, before the window buttons there and to the
  ## left of the views added before it.
  view.autoresizingMaskConstraints = false
  bar.addSubview(view)
  bar.xEndViews.insert(view, 0)
  bar.needsLayout = true

proc moveOwnWindow(bar: HeaderBar): bool =
  let owner = bar.window()
  if owner of Window:
    Window(owner).performWindowDrag()
    result = true

protocol DefaultHeaderBarEvents of ResponderEventProtocol:
  # The move starts on the first drag, not on the press: once the window
  # system holds the pointer, the bar would not see a second click.
  method mouseDown(bar: HeaderBar, event: MouseEvent): bool =
    if event.button == mbPrimary:
      if event.clickCount == 2:
        bar.xPressed = false
        bar.windowAction(wbkMaximize)
      else:
        bar.xPressed = true
      result = true

  method mouseDragged(bar: HeaderBar, event: MouseEvent): bool =
    if bar.xPressed:
      bar.xPressed = false
      result = bar.moveOwnWindow()

  method mouseUp(bar: HeaderBar, event: MouseEvent): bool =
    if bar.xPressed:
      bar.xPressed = false
      result = true

protocol DefaultHeaderBarLayout of ViewLayoutProtocol:
  method layoutStyleContext(bar: HeaderBar): StyleContext =
    bar.headerStyleContext()

  method managesSubviewLayout(bar: HeaderBar, child: DynamicAgent): bool =
    true

  method layoutIntrinsicContentSize(bar: HeaderBar): IntrinsicSize =
    initIntrinsicSize(NoIntrinsicMetric, bar.barHeight())

  method layoutSubviews(bar: HeaderBar) =
    bar.layoutBar()

protocol DefaultHeaderBarDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(bar: HeaderBar): bool =
    true

  method draw(bar: HeaderBar, context: DrawContext) =
    let
      bounds = bar.bounds()
      style = context.appearance.resolveBoxStyle(bar.headerStyleContext())
    if bounds.isEmpty:
      return
    discard context.addRenderRectangle(
      context.renderRectFor(bounds),
      style.box.fill,
      cornerRadius = style.box.cornerRadius,
      cornerRadii = style.box.cornerRadii,
    )
    if style.separatorThickness > 0.0'f32:
      discard context.addRenderRectangle(
        context.renderRectFor(
          rect(
            bounds.minX,
            bounds.maxY - style.separatorThickness,
            bounds.size.width,
            style.separatorThickness,
          )
        ),
        fill(style.box.borderColor),
      )

proc initHeaderBarFields*(
    bar: HeaderBar,
    title = "",
    subtitle = "",
    decorationLayout = systemDecorationLayout(),
    frame: Rect = AutoRect,
) =
  initViewFields(bar, frame)
  bar.background = color(0.0, 0.0, 0.0, 0.0)
  bar.setHuggingPriority(LayoutPriorityHigh, laVertical)
  bar.xTitleLabel = newLabel(title)
  bar.xTitleLabel.addStyleClass(HeaderBarTitleClass)
  bar.xSubtitleLabel = newLabel(subtitle)
  bar.xSubtitleLabel.addStyleClass(HeaderBarSubtitleClass)
  bar.xSubtitleLabel.hidden = subtitle.len == 0
  for label in [bar.xTitleLabel, bar.xSubtitleLabel]:
    label.autoresizingMaskConstraints = false
    label.alignment = taCenter
    bar.addSubview(label)
  discard bar.withProtocol(HeaderBarLifecycleSlots)
  bar.observeProtocol(bar, HeaderBarLifecycleSlots)
  discard bar.withProtocol(DefaultHeaderBarEvents)
  discard bar.withProtocol(DefaultHeaderBarLayout)
  discard bar.withProtocol(DefaultHeaderBarDrawing)
  bar.xShowsWindowButtons = true
  bar.xDecorationLayout = decorationLayout
  bar.rebuildWindowButtons()
  bar.applyInitialFrame(frame)

proc newHeaderBar*(
    title = "",
    subtitle = "",
    decorationLayout = systemDecorationLayout(),
    frame: Rect = AutoRect,
): HeaderBar =
  ## Creates a header bar; pin it to the top of a window created without
  ## `wsmTitled` so it replaces the system's title bar.
  result = HeaderBar()
  initHeaderBarFields(result, title, subtitle, decorationLayout, frame)
