import std/math

from bumpy import nil
from figdraw/fignodes import
  DrawableOp, RenderStroke, drawableArc, drawableCircle, scButt, scRound, sjBevel, vec2,
  `strokeBounds=`

import ../app/animations
import ../accessibility/accessibility
import ../drawing
import ../core/selectors
import ../core/types
import ../themes
import ./controls

export controls

const
  SpinnerSteps = 12
  RingStrokeRatio = 0.14'f32 ## Ring stroke width as a fraction of its diameter.
  RingMinStrokeWidth = 1.5'f32
  RingIndeterminateSweep = 0.25'f32 ## Turn fraction of the moving indeterminate arc.
  RingTopAngle = -0.5'f32 * PI.float32
    ## Screen coordinates grow downward, so this is 12 o'clock and positive
    ## sweeps run clockwise.

func spinnerCadence*(): AnimationCadence =
  ## A one-second looping spinner changes only when the leading dot moves.
  static:
    doAssert SharedAnimationRate mod SpinnerSteps == 0
  sharedFrameCadence(every = SharedAnimationRate div SpinnerSteps)

type
  ProgressIndicatorStyle* = enum
    pisBar
    pisSpinning
    pisRing
      ## A circular meter: a faint track ring with a progress arc that starts
      ## at 12 o'clock and runs clockwise.

  ProgressIndicator* = ref object of Control
    xMinValue: float32
    xMaxValue: float32
    xValue: float32
    xIndeterminate: bool
    xAnimating: bool
    xDisplayedWhenStopped: bool
    xAnimationPhase: float32
    xStyle: ProgressIndicatorStyle
    xProgressColor: Color

  ProgressIndicatorCell* = ref object of Cell

proc normalizedRange(indicator: ProgressIndicator): tuple[minValue, maxValue: float32] =
  if indicator.xMaxValue > indicator.xMinValue:
    (indicator.xMinValue, indicator.xMaxValue)
  else:
    (indicator.xMaxValue, indicator.xMinValue)

proc normalizedValue(indicator: ProgressIndicator, value: float32): float32 =
  let range = indicator.normalizedRange()
  min(max(value, range.minValue), range.maxValue)

proc progressFraction(indicator: ProgressIndicator): float32 =
  let range = indicator.normalizedRange()
  if range.maxValue <= range.minValue:
    return 0.0'f32
  (indicator.xValue - range.minValue) / (range.maxValue - range.minValue)

proc setProgressValue(indicator: ProgressIndicator, value: float32) =
  let nextValue = indicator.normalizedValue(value)
  if indicator.xValue == nextValue:
    return
  indicator.xValue = nextValue
  indicator.needsDisplay = true
  indicator.postAccessibilityNotification(anValueChanged)

proc progressStyleContext(indicator: ProgressIndicator): StyleContext =
  controlStyle(
    srProgressIndicator,
    indicator.widgetStateSet(),
    id = indicator.styleId,
    classes = indicator.styleClasses,
  )

proc progressStyle(cell: ProgressIndicatorCell): SliderStyle =
  let view = cell.controlView()
  if view of ProgressIndicator:
    return view.effectiveAppearance().resolveProgressIndicatorStyle(
        ProgressIndicator(view).progressStyleContext()
      )
  initAppearance().resolveProgressIndicatorStyle(controlStyle(srProgressIndicator))

proc progressStyle(
    indicator: ProgressIndicator, context: DrawContext = nil
): SliderStyle =
  if not context.isNil:
    return
      context.appearance.resolveProgressIndicatorStyle(indicator.progressStyleContext())
  indicator.effectiveAppearance().resolveProgressIndicatorStyle(
    indicator.progressStyleContext()
  )

proc barTrackRect(indicator: ProgressIndicator, style: SliderStyle): Rect =
  let
    bounds = indicator.bounds()
    height = min(bounds.size.height, max(style.trackHeight, 1.0'f32))
  rect(
    bounds.origin.x,
    bounds.origin.y + (bounds.size.height - height) * 0.5'f32,
    bounds.size.width,
    height,
  )

proc spinnerRect(indicator: ProgressIndicator, style: SliderStyle): Rect =
  let
    bounds = indicator.bounds()
    side = min(
      min(bounds.size.width, bounds.size.height),
      max(style.minSize.height, style.knobSize),
    )
  rect(
    bounds.origin.x + (bounds.size.width - side) * 0.5'f32,
    bounds.origin.y + (bounds.size.height - side) * 0.5'f32,
    side,
    side,
  )

proc ringRect(indicator: ProgressIndicator): Rect =
  ## The largest square centred in the bounds.
  let
    bounds = indicator.bounds()
    side = max(min(bounds.size.width, bounds.size.height), 0.0'f32)
  rect(
    bounds.origin.x + (bounds.size.width - side) * 0.5'f32,
    bounds.origin.y + (bounds.size.height - side) * 0.5'f32,
    side,
    side,
  )

func ringStrokeWidth(side: float32): float32 =
  min(max(side * RingStrokeRatio, RingMinStrokeWidth), side * 0.5'f32)

proc progressCellSize(cell: ProgressIndicatorCell, style: SliderStyle): Size =
  let view = cell.controlView()
  if view of ProgressIndicator:
    case ProgressIndicator(view).xStyle
    of pisBar:
      discard
    of pisSpinning:
      let side = max(style.minSize.height, style.knobSize)
      return initSize(side, side)
    of pisRing:
      # A ring meter sits beside text, so it takes the smaller knob size.
      let side = max(style.knobSize, RingMinStrokeWidth * 2.0'f32)
      return initSize(side, side)
  style.minSize

proc progressIndicatorCell*(indicator: ProgressIndicator): ProgressIndicatorCell =
  let controlCell = indicator.cell()
  if controlCell of ProgressIndicatorCell:
    return ProgressIndicatorCell(controlCell)

protocol ProgressProtocol {.selectorScope: protocol, setterStyle: nim.} from
  ProgressIndicator:
  property value -> float32
  property minValue -> float32
  property maxValue -> float32
  property indeterminate -> bool
  property displayedWhenStopped -> bool
  property progressIndicatorStyle -> ProgressIndicatorStyle
  property progressColor -> Color
  property animationPhase -> float32

  method value(indicator: ProgressIndicator): float32 =
    indicator.xValue

  method `value=`(indicator: ProgressIndicator, value: float32) =
    let nextValue = indicator.normalizedValue(value)
    if indicator.xValue == nextValue:
      return
    discard recordPropertyAnimation(
      DynamicAgent(indicator), `value=`(), indicator.xValue, nextValue
    )
    indicator.setProgressValue(nextValue)

  method minValue(indicator: ProgressIndicator): float32 =
    indicator.xMinValue

  method `minValue=`(indicator: ProgressIndicator, value: float32) =
    if indicator.xMinValue == value:
      return
    indicator.xMinValue = value
    indicator.setProgressValue(indicator.xValue)
    indicator.needsDisplay = true

  method maxValue(indicator: ProgressIndicator): float32 =
    indicator.xMaxValue

  method `maxValue=`(indicator: ProgressIndicator, value: float32) =
    if indicator.xMaxValue == value:
      return
    indicator.xMaxValue = value
    indicator.setProgressValue(indicator.xValue)
    indicator.needsDisplay = true

  method indeterminate(indicator: ProgressIndicator): bool =
    indicator.xIndeterminate

  method `indeterminate=`(indicator: ProgressIndicator, value: bool) =
    if indicator.xIndeterminate == value:
      return
    indicator.xIndeterminate = value
    indicator.needsDisplay = true
    indicator.postAccessibilityNotification(anValueChanged)

  method animating*(indicator: ProgressIndicator): bool =
    indicator.xAnimating

  method displayedWhenStopped(indicator: ProgressIndicator): bool =
    indicator.xDisplayedWhenStopped

  method `displayedWhenStopped=`(indicator: ProgressIndicator, value: bool) =
    if indicator.xDisplayedWhenStopped == value:
      return
    indicator.xDisplayedWhenStopped = value
    indicator.needsDisplay = true

  method progressIndicatorStyle(indicator: ProgressIndicator): ProgressIndicatorStyle =
    indicator.xStyle

  method `progressIndicatorStyle=`(
      indicator: ProgressIndicator, style: ProgressIndicatorStyle
  ) =
    if indicator.xStyle == style:
      return
    indicator.xStyle = style
    indicator.invalidateIntrinsicContentSize()
    indicator.needsDisplay = true

  method progressColor(indicator: ProgressIndicator): Color =
    ## The colour of the filled bar, ring arc or spinner dots. A colour with
    ## zero alpha, the default, uses the theme's highlight colour.
    indicator.xProgressColor

  method `progressColor=`(indicator: ProgressIndicator, value: Color) =
    if indicator.xProgressColor == value:
      return
    indicator.xProgressColor = value
    indicator.needsDisplay = true

  method animationPhase(indicator: ProgressIndicator): float32 =
    indicator.xAnimationPhase

  method `animationPhase=`(indicator: ProgressIndicator, phase: float32) =
    let nextPhase = phase - floor(phase)
    if indicator.xAnimationPhase == nextPhase:
      return
    indicator.xAnimationPhase = nextPhase
    indicator.needsDisplay = true

  method startAnimation*(indicator: ProgressIndicator) =
    if indicator.xAnimating:
      return
    indicator.xAnimating = true
    indicator.setWidgetState(ssActive, true)
    indicator.needsDisplay = true

  method stopAnimation*(indicator: ProgressIndicator) =
    if not indicator.xAnimating:
      return
    indicator.xAnimating = false
    indicator.setWidgetState(ssActive, false)
    indicator.needsDisplay = true

  method stepAnimation*(indicator: ProgressIndicator) =
    indicator.animationPhase = indicator.animationPhase + 1.0'f32 / SpinnerSteps.float32

  method incrementBy*(indicator: ProgressIndicator, amount: float32) =
    indicator.value = indicator.value + amount

proc stepAnimation*(indicator: ProgressIndicator, delta: float32) =
  indicator.animationPhase = indicator.animationPhase + delta

protocol DefaultProgressIndicatorCellMeasurement of CellMeasurementProtocol:
  method cellSize(cell: ProgressIndicatorCell): IntrinsicSize =
    initIntrinsicSize(cell.progressCellSize(cell.progressStyle()))

  method cellSizeForBounds(cell: ProgressIndicatorCell, bounds: Rect): Size =
    let size = cell.progressCellSize(cell.progressStyle())
    initSize(max(bounds.size.width, size.width), size.height)

proc initProgressIndicatorCellFields*(cell: ProgressIndicatorCell) =
  initCellFields(cell)
  discard cell.withProtocol(DefaultProgressIndicatorCellMeasurement)

proc newProgressIndicatorCell*(): ProgressIndicatorCell =
  result = ProgressIndicatorCell()
  initProgressIndicatorCellFields(result)

proc progressChromeStates(indicator: ProgressIndicator): set[WidgetState] =
  result = indicator.widgetStateSet()
  if indicator.animating:
    result.incl ssActive

proc drawProgressTrack(
    indicator: ProgressIndicator,
    context: DrawContext,
    rect: Rect,
    part: ChromePart,
    box: ControlBoxStyle,
    style: SliderStyle,
) =
  if rect.isEmpty:
    return
  let
    frame = context.renderRectFor(rect)
    radius = rect.size.height * 0.5'f32
    chrome = chromeContext(
      style.chrome, crSliderTrack, part, box.fill, indicator.progressChromeStates()
    )
    trackRoot = context.addRenderRectangle(
      frame,
      context.appearance.chromeFill(chrome),
      box.borderColor,
      box.borderWidth,
      radius,
      box.shadows,
      lightMaskContent = true,
    )
  context.drawChromeExtras(
    chrome, initChromeExtras(trackRoot, frame, cornerRadius = radius)
  )

proc hasProgressColor(indicator: ProgressIndicator): bool =
  indicator.xProgressColor.a > 0.0'f32

proc progressFill(indicator: ProgressIndicator, style: SliderStyle): Fill =
  (
    if indicator.hasProgressColor(): fill(indicator.xProgressColor)
    else: style.activeTrack.fill
  )

proc progressBox(indicator: ProgressIndicator, style: SliderStyle): ControlBoxStyle =
  result = style.activeTrack
  result.fill = indicator.progressFill(style)

proc drawDeterminateBar(
    indicator: ProgressIndicator, context: DrawContext, track: Rect, style: SliderStyle
) =
  let fillRect = rect(
    track.origin.x,
    track.origin.y,
    track.size.width * indicator.progressFraction(),
    track.size.height,
  )
  indicator.drawProgressTrack(context, track, cpFace, style.track, style)
  if fillRect.size.width > 0.0'f32:
    indicator.drawProgressTrack(
      context, fillRect, cpHighlight, indicator.progressBox(style), style
    )

proc drawIndeterminateBar(
    indicator: ProgressIndicator, context: DrawContext, track: Rect, style: SliderStyle
) =
  indicator.drawProgressTrack(context, track, cpFace, style.track, style)
  if not indicator.animating:
    return
  let
    phase = indicator.animationPhase
    segmentWidth = max(track.size.width * 0.35'f32, track.size.height * 2.0'f32)
    travel = track.size.width + segmentWidth
    rawX = track.origin.x + phase * travel - segmentWidth
    x1 = max(track.origin.x, rawX)
    x2 = min(track.maxX, rawX + segmentWidth)
  if x2 > x1:
    indicator.drawProgressTrack(
      context,
      rect(x1, track.origin.y, x2 - x1, track.size.height),
      cpHighlight,
      indicator.progressBox(style),
      style,
    )

proc spinnerColor(
    indicator: ProgressIndicator, style: SliderStyle, alpha: float32
): Color =
  let color = (
    if indicator.hasProgressColor(): indicator.xProgressColor
    else: style.activeTrack.borderColor
  )
  color(color.r, color.g, color.b, color.a * alpha)

proc drawSpinner(
    indicator: ProgressIndicator, context: DrawContext, rect: Rect, style: SliderStyle
) =
  if rect.isEmpty or (not indicator.animating and not indicator.displayedWhenStopped):
    return
  let
    center = initPoint(
      rect.origin.x + rect.size.width * 0.5'f32,
      rect.origin.y + rect.size.height * 0.5'f32,
    )
    orbit = rect.size.width * 0.34'f32
    dotRadius = max(rect.size.width * 0.055'f32, 1.0'f32)
    phaseOffset =
      int(floor(indicator.animationPhase * SpinnerSteps.float32)) mod SpinnerSteps
  for index in 0 ..< SpinnerSteps:
    let
      dotIndex = (index + SpinnerSteps - phaseOffset) mod SpinnerSteps
      angle = (float32(index) / SpinnerSteps.float32) * 2.0'f32 * PI.float32
      alpha = 0.18'f32 + 0.82'f32 * (float32(dotIndex + 1) / SpinnerSteps.float32)
      point = initPoint(center.x + cos(angle) * orbit, center.y + sin(angle) * orbit)
    discard context.addRenderCircle(
      point, fill(indicator.spinnerColor(style, alpha)), dotRadius
    )

proc drawRing(
    indicator: ProgressIndicator, context: DrawContext, rect: Rect, style: SliderStyle
) =
  if rect.isEmpty:
    return
  let
    side = rect.size.width
    weight = ringStrokeWidth(side)
    center = vec2(side * 0.5'f32, side * 0.5'f32)
    radius = (side - weight) * 0.5'f32
    noFill = fill(color(0.0, 0.0, 0.0, 0.0))
  # One centred circle stroke paints the whole track, so translucent theme
  # colours stay even where arc segments would overlap.
  var track = drawableCircle(center, radius)
  track.centeredStroke = true
  track.strokeBounds = bumpy.rect(0.0'f32, 0.0'f32, side, side)
  context.addRenderDrawable(
    rect, [track], noFill, RenderStroke(weight: weight, fill: style.track.fill)
  )
  var
    startAngle = RingTopAngle
    turns: float32
  if indicator.indeterminate:
    if not indicator.animating:
      return
    startAngle += indicator.animationPhase * 2.0'f32 * PI.float32
    turns = RingIndeterminateSweep
  else:
    turns = indicator.progressFraction()
  if turns <= 0.0'f32:
    return
  context.addRenderDrawable(
    rect,
    [drawableArc(center, radius, startAngle, turns * 2.0'f32 * PI.float32)],
    noFill,
    RenderStroke(
      weight: weight,
      fill: indicator.progressFill(style),
      # Round ends would overlap where a full ring closes.
      cap: (if turns < 1.0'f32: scRound else: scButt),
      join: sjBevel,
    ),
  )

protocol DefaultProgressIndicatorDrawing of ViewDrawingProtocol:
  method draw(indicator: ProgressIndicator, context: DrawContext) =
    if not indicator.displayedWhenStopped and not indicator.animating:
      return
    let style = indicator.progressStyle(context)
    case indicator.progressIndicatorStyle
    of pisBar:
      let track = indicator.barTrackRect(style)
      if indicator.indeterminate:
        indicator.drawIndeterminateBar(context, track, style)
      else:
        indicator.drawDeterminateBar(context, track, style)
    of pisSpinning:
      indicator.drawSpinner(context, indicator.spinnerRect(style), style)
    of pisRing:
      indicator.drawRing(context, indicator.ringRect(), style)

protocol DefaultProgressIndicatorAccessibility of AccessibilityProtocol:
  method accessibilityRole(indicator: ProgressIndicator): AccessibilityRole =
    arProgressIndicator

  method accessibilityLabel(indicator: ProgressIndicator): string =
    if indicator.xAccessibilityLabel.len > 0:
      indicator.xAccessibilityLabel
    else:
      "progress"

  method accessibilityValue(indicator: ProgressIndicator): string =
    if indicator.indeterminate:
      "indeterminate"
    else:
      $indicator.value

  method accessibilityTraits(indicator: ProgressIndicator): AccessibilityTraits =
    result = indicator.xAccessibilityTraits
    if not indicator.isEnabled():
      result.incl atDisabled

  method isAccessibilityElement(indicator: ProgressIndicator): bool =
    true

protocol DefaultProgressStyleLayout of ViewLayoutProtocol:
  method layoutStyleContext(indicator: ProgressIndicator): StyleContext =
    indicator.progressStyleContext()

proc initProgressIndicatorFields*(
    indicator: ProgressIndicator,
    minValue = 0.0'f32,
    maxValue = 1.0'f32,
    value = 0.0'f32,
    frame: Rect = AutoRect,
) =
  initControlFields(indicator, frame, newProgressIndicatorCell())
  indicator.xMinValue = minValue
  indicator.xMaxValue = maxValue
  indicator.xValue = indicator.normalizedValue(value)
  indicator.xDisplayedWhenStopped = true
  indicator.xStyle = pisBar
  indicator.setHuggingPriority(LayoutPriorityLow, laHorizontal)
  indicator.setCompressionPriority(LayoutPriorityHigh, laHorizontal)
  discard indicator.withProto()
  discard indicator.withProtocol(DefaultProgressStyleLayout)
  discard indicator.withProtocol(DefaultProgressIndicatorDrawing)
  discard indicator.withProtocol(DefaultProgressIndicatorAccessibility)
  indicator.applyInitialFrame(frame)

proc newProgressIndicator*(
    minValue = 0.0'f32, maxValue = 1.0'f32, value = 0.0'f32, frame: Rect = AutoRect
): ProgressIndicator =
  result = ProgressIndicator()
  initProgressIndicatorFields(result, minValue, maxValue, value, frame)
