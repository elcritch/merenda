## An SVG viewport with zoom and panning.

import std/math
from pkg/vmath import x, y

import ../accessibility/accessibility
import ../controls/buttons
import ../core/[events, selectors, types]
import ./[drawing, svgimages]
import ../responder
from ../view/viewgeometry import setFrameFromLayout
import ../view/views

type
  SvgCanvas = ref object of View
    svg: SvgMtsdfResource
    zoom: float32
    offset, dragPoint: Point
    dragging: bool

  SvgView* = ref object of View
    canvas: SvgCanvas
    zoomOut, zoomIn, fit: Button

  SvgZoomAction = enum
    szaZoomOut
    szaFit
    szaZoomIn

const
  SvgToolbarHeight = 26.0'f32
  SvgControlWidth = 30.0'f32
  SvgZoomStep = 1.25'f32
  SvgMaximumZoom = 8.0'f32
  SvgWheelStep = 24.0'f32

proc svgPreviewSize*(diagramSize: Size): Size =
  initSize(
    max(diagramSize.width, 3 * SvgControlWidth), diagramSize.height + SvgToolbarHeight
  )

proc fittedSvgPreviewSize*(size, available: Size): Size =
  if available.width > 0 and available.height > SvgToolbarHeight:
    let width = min(size.width, available.width)
    let height =
      SvgToolbarHeight + (size.height - SvgToolbarHeight) * width / size.width
    result = initSize(width, min(height, available.height))

proc layerStorageBytes*(preview: SvgView): int =
  preview.canvas.svg.layers.len * sizeof(SvgLayer)

proc contentSize(canvas: SvgCanvas, zoom: float32): Size =
  let bounds = canvas.bounds()
  let size = canvas.svg.size
  let scale = min(bounds.size.width / size.x, bounds.size.height / size.y) * zoom
  initSize(size.x * scale, size.y * scale)

func centeredOrigin(bounds: Rect, content: Size): Point =
  initPoint(
    bounds.origin.x + max(0.0'f32, (bounds.size.width - content.width) / 2),
    bounds.origin.y + max(0.0'f32, (bounds.size.height - content.height) / 2),
  )

proc setDiagramOffset(canvas: SvgCanvas, offset: Point): bool =
  let bounds = canvas.bounds()
  let size = canvas.contentSize(canvas.zoom)
  let next = initPoint(
    clamp(offset.x, 0.0'f32, max(size.width - bounds.size.width, 0.0'f32)),
    clamp(offset.y, 0.0'f32, max(size.height - bounds.size.height, 0.0'f32)),
  )
  if next != canvas.offset:
    canvas.offset = next
    canvas.needsDisplay = true
    return true

proc zoomTo(canvas: SvgCanvas, zoom: float32, anchor: Point) =
  let next = clamp(zoom, 1.0'f32, SvgMaximumZoom)
  if next == canvas.zoom:
    return
  let bounds = canvas.bounds()
  let oldOrigin = bounds.centeredOrigin(canvas.contentSize(canvas.zoom))
  let newOrigin = bounds.centeredOrigin(canvas.contentSize(next))
  let ratio = next / canvas.zoom
  canvas.zoom = next
  discard canvas.setDiagramOffset(
    initPoint(
      newOrigin.x + (anchor.x - oldOrigin.x + canvas.offset.x) * ratio - anchor.x,
      newOrigin.y + (anchor.y - oldOrigin.y + canvas.offset.y) * ratio - anchor.y,
    )
  )
  canvas.needsDisplay = true

proc zoomFromCenter(canvas: SvgCanvas, zoom: float32) =
  let bounds = canvas.bounds()
  canvas.zoomTo(
    zoom,
    initPoint(
      bounds.origin.x + bounds.size.width / 2, bounds.origin.y + bounds.size.height / 2
    ),
  )

protocol SvgCanvasDrawing of ViewDrawingProtocol:
  method draw(canvas: SvgCanvas, context: DrawContext) =
    let bounds = canvas.bounds()
    let size = canvas.contentSize(canvas.zoom)
    let origin = bounds.centeredOrigin(size)
    discard context.addSvgMtsdf(
      rect(
        origin.x - canvas.offset.x, origin.y - canvas.offset.y, size.width, size.height
      ),
      canvas.svg,
    )

protocol SvgCanvasEvents of ResponderEventProtocol:
  method scrollWheel(canvas: SvgCanvas, event: ScrollEvent): bool =
    if event.deltaY != 0 and {kmControl, kmCommand} * event.modifiers != {}:
      let factor = pow(SvgZoomStep, clamp(event.deltaY, -8.0'f32, 8.0'f32))
      canvas.zoomTo(canvas.zoom * factor, event.location)
      return true
    let horizontal = kmShift in event.modifiers and event.deltaX == 0
    let dx =
      if horizontal:
        -event.deltaY
      else:
        event.deltaX
    let dy =
      if horizontal:
        0.0'f32
      else:
        -event.deltaY
    canvas.setDiagramOffset(
      initPoint(
        canvas.offset.x + dx * SvgWheelStep, canvas.offset.y + dy * SvgWheelStep
      )
    )

  method mouseDown(canvas: SvgCanvas, event: MouseEvent): bool =
    if event.button == mbPrimary and canvas.zoom > 1:
      canvas.dragging = true
      canvas.dragPoint = event.location
      return true

  method mouseDragged(canvas: SvgCanvas, event: MouseEvent): bool =
    if canvas.dragging:
      discard canvas.setDiagramOffset(
        initPoint(
          canvas.offset.x + canvas.dragPoint.x - event.location.x,
          canvas.offset.y + canvas.dragPoint.y - event.location.y,
        )
      )
      canvas.dragPoint = event.location
      return true

  method mouseUp(canvas: SvgCanvas, event: MouseEvent): bool =
    if canvas.dragging and event.button == mbPrimary:
      canvas.dragging = false
      return true

protocol SvgPreviewLayout of ViewLayoutProtocol:
  method layoutSubviews(preview: SvgView) =
    let bounds = preview.bounds()
    let height = max(0.0'f32, bounds.size.height - SvgToolbarHeight)
    preview.canvas.setFrameFromLayout(rect(0, 0, bounds.size.width, height))
    discard preview.canvas.setDiagramOffset(preview.canvas.offset)
    let width = min(SvgControlWidth, bounds.size.width / 3)
    let start = bounds.size.width - 3 * width
    for index, button in [preview.zoomOut, preview.fit, preview.zoomIn]:
      button.setFrameFromLayout(
        rect(start + index.float32 * width, height, width, SvgToolbarHeight)
      )

proc diagramZoomButton(
    title, label: string, canvas: SvgCanvas, command: SvgZoomAction
): Button =
  result = newButton(title)
  result.autoresizingMaskConstraints = false
  result.accessibilityLabel = label
  result.toolTip = label
  let action = actionSelector("nimkit.zoomSvg")
  result.action = action
  result.target = newActionTarget(action, canvas, command) do(
    target: SvgCanvas, zoomAction: SvgZoomAction, sender: DynamicAgent
  ):
    let zoom =
      case zoomAction
      of szaZoomOut:
        target.zoom / SvgZoomStep
      of szaFit:
        1.0'f32
      of szaZoomIn:
        target.zoom * SvgZoomStep
    target.zoomFromCenter(zoom)

proc newSvgView*(
    svg: sink SvgMtsdfResource, frame: Rect = AutoRect, accessibilityLabel = "SVG image"
): SvgView =
  ## Draw `svg` in a clipped viewport with independent zoom and pan.
  let canvas = SvgCanvas(svg: svg, zoom: 1.0'f32)
  initViewFields(canvas)
  canvas.autoresizingMaskConstraints = false
  canvas.clipsToBounds = true
  canvas.accessibilityLabel = accessibilityLabel
  discard canvas.withProtocol(SvgCanvasDrawing)
  discard canvas.withProtocol(SvgCanvasEvents)

  result = SvgView(
    canvas: canvas,
    zoomOut: diagramZoomButton("−", "Zoom out of diagram", canvas, szaZoomOut),
    fit: diagramZoomButton("Fit", "Fit diagram to preview", canvas, szaFit),
    zoomIn: diagramZoomButton("+", "Zoom in on diagram", canvas, szaZoomIn),
  )
  initViewFields(result, frame)
  result.autoresizingMaskConstraints = false
  result.addSubview(canvas)
  result.addSubview(result.zoomOut)
  result.addSubview(result.fit)
  result.addSubview(result.zoomIn)
  discard result.withProtocol(SvgPreviewLayout)
