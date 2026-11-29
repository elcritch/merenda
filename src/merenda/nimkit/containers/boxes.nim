import std/options

import sigils/core

import ../accessibility/accessibility
import ../drawing
import ../core/selectors
import ../themes
import ../core/types
from ../view/viewgeometry import applyLayoutFrame
import ../view/views

export views

type
  BoxKind* = enum
    bkGroup
    bkSeparator

  Box* = ref object of View
    xTitle: string
    xKind: BoxKind
    xSeparatorAxis: LayoutAxis
    xContentView: View
    xBackdropBlurRadius, xBackdropTintOpacity: float32

proc invalidateBoxMetrics(box: Box) =
  box.invalidateContainerMetrics()
  box.setNeedsLayout()
  box.needsDisplay = true

proc boxStyleContext(box: Box): StyleContext =
  controlStyle(
    srBox, box.widgetStateSet(), id = box.styleId, classes = box.styleClasses
  )

proc resolvedBoxStyle(box: Box): BoxStyle =
  box.effectiveAppearance().resolveBoxStyle(box.boxStyleContext())

proc boxTitleSize(box: Box): Size =
  if box.xKind == bkSeparator or box.xTitle.len == 0:
    initSize(0.0, 0.0)
  else:
    let style = box.resolvedBoxStyle()
    textNaturalSize(box.xTitle, style.text)

proc boxHasTitle(box: Box): bool =
  box.xKind == bkGroup and box.xTitle.len > 0

proc boundedRect(rect: Rect): Rect =
  rect(
    rect.origin.x,
    rect.origin.y,
    max(rect.size.width, 0.0'f32),
    max(rect.size.height, 0.0'f32),
  )

proc contentRect*(box: Box): Rect =
  if box.xKind == bkSeparator:
    return rect(0.0, 0.0, 0.0, 0.0)
  let
    style = box.resolvedBoxStyle()
    titleSize = box.boxTitleSize()
  style.boxContentRect(box.bounds(), box.boxHasTitle(), titleSize.height).boundedRect()

proc separatorRect(box: Box, style: BoxStyle): Rect =
  let
    bounds = box.bounds()
    thickness = min(
      max(style.separatorThickness, 1.0'f32), max(bounds.size.width, bounds.size.height)
    )
  case box.xSeparatorAxis
  of laHorizontal:
    rect(
      bounds.origin.x,
      bounds.origin.y + max((bounds.size.height - thickness) / 2.0'f32, 0.0'f32),
      bounds.size.width,
      thickness,
    )
  of laVertical:
    rect(
      bounds.origin.x + max((bounds.size.width - thickness) / 2.0'f32, 0.0'f32),
      bounds.origin.y,
      thickness,
      bounds.size.height,
    )

proc contentFittingSize(box: Box): Size =
  if box.xKind == bkSeparator or box.xContentView.isNil:
    initSize(0.0, 0.0)
  else:
    let
      content = box.xContentView
      intrinsic = content.trySendLocal(layoutIntrinsicContentSize(), ()).get(
          content.intrinsicContentSize()
        )
    intrinsic.resolveIntrinsicSize(content.bounds().size)

proc naturalGroupSize(box: Box): Size =
  let
    style = box.resolvedBoxStyle()
    titleSize = box.boxTitleSize()
  style.boxControlSize(box.contentFittingSize(), titleSize, box.boxHasTitle())

proc naturalSeparatorSize(box: Box): IntrinsicSize =
  let
    style = box.resolvedBoxStyle()
    thickness = max(style.separatorThickness, 1.0'f32)
  case box.xSeparatorAxis
  of laHorizontal:
    initIntrinsicSize(NoIntrinsicMetric, thickness)
  of laVertical:
    initIntrinsicSize(thickness, NoIntrinsicMetric)

protocol BoxProtocol {.selectorScope: protocol, setterStyle: nim.} from Box:
  property boxTitle -> string
  property boxKind -> BoxKind
  property separatorAxis -> LayoutAxis
  property contentView -> View
  property backdropBlurRadius -> float32
  property backdropTintOpacity -> float32

  method backdropBlurRadius(box: Box): float32 =
    ## FigDraw blur of content behind this box, in logical pixels. Zero disables it.
    box.xBackdropBlurRadius

  method `backdropBlurRadius=`(box: Box, radius: float32) =
    let value = max(radius, 0.0'f32)
    if box.xBackdropBlurRadius == value:
      return
    box.xBackdropBlurRadius = value
    box.needsDisplay = true

  method backdropTintOpacity(box: Box): float32 =
    ## Opacity of the themed box fill over a blurred backdrop, from zero to one.
    box.xBackdropTintOpacity

  method `backdropTintOpacity=`(box: Box, opacity: float32) =
    let value = clamp(opacity, 0.0'f32, 1.0'f32)
    if box.xBackdropTintOpacity == value:
      return
    box.xBackdropTintOpacity = value
    box.needsDisplay = true

  method boxTitle(box: Box): string =
    box.xTitle

  method `boxTitle=`(box: Box, title: string) =
    if box.xTitle == title:
      return
    box.xTitle = title
    box.invalidateBoxMetrics()

  method boxKind(box: Box): BoxKind =
    box.xKind

  method `boxKind=`(box: Box, kind: BoxKind) =
    if box.xKind == kind:
      return
    box.xKind = kind
    box.invalidateBoxMetrics()

  method separatorAxis(box: Box): LayoutAxis =
    box.xSeparatorAxis

  method `separatorAxis=`(box: Box, axis: LayoutAxis) =
    if box.xSeparatorAxis == axis:
      return
    box.xSeparatorAxis = axis
    box.invalidateBoxMetrics()

  method contentView(box: Box): View =
    box.xContentView

  method `contentView=`(box: Box, contentView: View) =
    if not contentView.isNil and box.xContentView == contentView:
      return

    let oldContent = box.xContentView
    if not oldContent.isNil and oldContent.superview == box:
      oldContent.removeFromSuperview()

    box.xContentView =
      if contentView.isNil:
        newView(frame = rect(0.0, 0.0, 0.0, 0.0))
      else:
        contentView
    if contentView.isNil:
      box.xContentView.background = color(0.0, 0.0, 0.0, 0.0)
    box.xContentView.autoresizingMaskConstraints = false
    if box.xContentView.superview != box:
      box.addSubview(box.xContentView)
    box.invalidateBoxMetrics()

  method addContentSubview*(box: Box, child: View) =
    if child.isNil:
      return
    if box.xContentView.isNil:
      box.contentView = nil
    box.xContentView.addSubview(child)
    box.invalidateBoxMetrics()

proc title*(box: Box): string =
  box.boxTitle()

proc `title=`*(box: Box, title: string) =
  box.boxTitle = title

proc intrinsicContentSize*(box: Box): IntrinsicSize =
  if box.xKind == bkSeparator:
    box.naturalSeparatorSize()
  else:
    initIntrinsicSize(box.naturalGroupSize())

proc layoutBoxContent(box: Box) =
  if box.xContentView.isNil:
    return
  let frame =
    if box.xKind == bkSeparator:
      rect(0.0, 0.0, 0.0, 0.0)
    else:
      box.contentRect()
  box.xContentView.applyLayoutFrame(frame, lfoContainer)

proc drawSeparator(box: Box, context: DrawContext, style: BoxStyle) =
  let rect = box.separatorRect(style)
  if rect.isEmpty:
    return
  discard context.addRenderRectangle(
    context.renderRectFor(rect), style.box.borderColor, style.box.borderColor, 0.0'f32
  )

proc drawGroupBox(box: Box, context: DrawContext, style: BoxStyle) =
  let
    bounds = box.bounds()
    titleSize = box.boxTitleSize()
    hasTitle = box.boxHasTitle()
    titleBand = style.boxTitleBandHeight(hasTitle, titleSize.height)
    borderRect =
      if hasTitle:
        rect(
          bounds.origin.x,
          bounds.origin.y + titleBand,
          bounds.size.width,
          max(bounds.size.height - titleBand, 0.0'f32),
        )
      else:
        bounds

  if not borderRect.isEmpty:
    var fillValue = style.box.fill
    if box.xBackdropBlurRadius > 0:
      let base = style.box.fill.centerColor()
      context.addRenderBackdropBlur(
        context.renderLayer(),
        context.renderParent(),
        context.renderRectFor(borderRect),
        fill(color(base.r, base.g, base.b, box.xBackdropTintOpacity)),
        box.xBackdropBlurRadius,
        style.box.cornerRadius,
        style.box.cornerRadii,
      )
      fillValue = fill(color(0, 0, 0, 0))
    discard context.addRenderRectangle(
      context.renderRectFor(borderRect),
      fillValue,
      style.box.borderColor,
      style.box.borderWidth,
      style.box.cornerRadius,
      style.box.shadows,
      cornerRadii = style.box.cornerRadii,
    )

  if hasTitle:
    let
      textHeight = max(style.titleHeight, titleSize.height)
      textRect = rect(
        bounds.origin.x + style.contentInsets.left + style.text.insets.left,
        bounds.origin.y,
        max(
          bounds.size.width - style.contentInsets.horizontal -
            style.text.insets.horizontal,
          0.0'f32,
        ),
        textHeight,
      )
      titleText = clippedText(box.xTitle, textRect.size.width, style.text)
    if titleText.len > 0 and not textRect.isEmpty:
      context.addText(textRect, titleText, style.text)

protocol DefaultBoxLayout of ViewLayoutProtocol:
  method layoutStyleContext(box: Box): StyleContext =
    box.boxStyleContext()

  method managesSubviewLayout(box: Box, child: DynamicAgent): bool =
    child == box.xContentView

  method layoutIntrinsicContentSize(box: Box): IntrinsicSize =
    box.intrinsicContentSize()

  method layoutSubviews(box: Box) =
    box.layoutBoxContent()

protocol DefaultBoxDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(box: Box): bool =
    true

  method draw(box: Box, context: DrawContext) =
    if context.isNil or box.bounds().isEmpty:
      return
    let style = context.appearance.resolveBoxStyle(box.boxStyleContext())
    case box.xKind
    of bkGroup:
      box.drawGroupBox(context, style)
    of bkSeparator:
      box.drawSeparator(context, style)

protocol DefaultBoxAccessibility of AccessibilityProtocol:
  method accessibilityRole(box: Box): AccessibilityRole =
    if box.xHasAccessibilityRole:
      box.xAccessibilityRole
    elif box.xKind == bkSeparator:
      arSeparator
    else:
      arGroup

  method accessibilityLabel(box: Box): string =
    if box.xAccessibilityLabel.len > 0:
      box.xAccessibilityLabel
    elif box.xKind == bkGroup:
      box.xTitle
    else:
      box.xIdentifier

  method isAccessibilityElement(box: Box): bool =
    true

  method accessibilityChildren(box: Box): seq[View] =
    if box.xKind == bkSeparator:
      return @[]
    for child in box.subviews():
      if not child.isAccessibilityIgnored():
        if child.isAccessibilityElement():
          result.add child
        else:
          result.add child.accessibilityChildren()

protocol BoxLifecycleSlots of ViewLifecycleProtocol:
  proc removeOwnedSubview(box: Box, child: View) {.slotFor: willRemoveSubview.} =
    if child == box.xContentView:
      box.xContentView = nil
      box.invalidateBoxMetrics()

proc initBoxFields*(
    box: Box,
    title = "",
    frame: Rect = AutoRect,
    kind = bkGroup,
    separatorAxis = laHorizontal,
) =
  initViewFields(box, frame)
  box.background = color(0.0, 0.0, 0.0, 0.0)
  box.xTitle = title
  box.xKind = kind
  box.xSeparatorAxis = separatorAxis
  box.xBackdropTintOpacity = 0.75
  discard box.withProto()
  discard box.withProtocol(DefaultBoxLayout)
  discard box.withProtocol(DefaultBoxDrawing)
  discard box.withProtocol(DefaultBoxAccessibility)
  discard box.withProtocol(BoxLifecycleSlots)
  box.observeProtocol(box, BoxLifecycleSlots)
  box.contentView = nil
  box.applyInitialFrame(frame)

proc newBox*(title = "", frame: Rect = AutoRect): Box =
  result = Box()
  initBoxFields(result, title, frame, bkGroup)

proc newGroupBox*(title = "", frame: Rect = AutoRect): Box =
  newBox(title, frame)

proc newSeparatorBox*(axis = laHorizontal, frame: Rect = AutoRect): Box =
  result = Box()
  initBoxFields(result, frame = frame, kind = bkSeparator, separatorAxis = axis)

proc newHorizontalSeparator*(frame: Rect = AutoRect): Box =
  newSeparatorBox(laHorizontal, frame)

proc newVerticalSeparator*(frame: Rect = AutoRect): Box =
  newSeparatorBox(laVertical, frame)

when defined(binnyNativeDynlibProducer):
  import ../bindings/protocolproperties

  nativeProperty(Box, View, contentView, `contentView=`)
