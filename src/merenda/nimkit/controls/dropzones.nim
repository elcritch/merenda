## A marked place to drop files: a dashed outline around an icon, a title and
## a hint, which lights up while files are dragged over it.
##
## Dropping files calls `onDrop` with their paths. A click sends the control's
## action, so an app can open a file chooser from the same place. Apps that get
## drops another way can show the same highlight through `targeted=`.
##
## Themes style it through the `drop-zone` role: `background`, the dashes'
## `border-color` and `border-width`, `border-radius`, `padding`, the title's
## `color` and font, `-nimkit-mark-color` for the icon, `-nimkit-indicator-size`
## for the icon's size and `-nimkit-minimum-size`. The hint resolves with the
## `drop-zone-hint` class added. `:highlighted` matches while files are over it
## and `:pressed` while it is clicked.

import sigils/core
import sigils/selectors

import ../accessibility/accessibility
import ../app/[dragging, pasteboardnames, pasteboards]
import ../core/[events, selectors, types]
import ../drawing
import ../themes
import ./controls

export controls, dragging

type
  DropZone* = ref object of Control
    xTitle, xTargetedTitle, xHint: string
    xIcon: SvgMtsdfResource
    xTargeted, xPressed: bool
    xDroppedFiles: seq[string]
    xOnDrop: DropZoneHandler

  DropZoneHandler* = proc(zone: DropZone, files: seq[string]) {.closure.}

  DropZoneMetrics = object
    style: BoxStyle
    hint: TextStyle
    icon: Color
    iconSize, gap: float32

const
  DropZoneHintClass* = "drop-zone-hint"
  DefaultIconSize = 40.0'f32
  ContentGap = 8.0'f32
  HintGap = 2.0'f32
  DashLength = 6.0'f32
  DashGap = 4.0'f32
  DropZoneFileSvg = """<svg width="32" height="32" viewBox="0 0 32 32">
    <path d="M8 3H19L25 9V29H8Z M9.5 4.5V27.5H23.5V10.5H17.5V4.5Z
             M15.25 12h1.5v7.4l2.7-2.7 1.06 1.06L16 22.26l-4.5-4.5 1.06-1.06 2.7 2.7Z
             M19 4.6L23.4 9H19Z"/>
  </svg>"""

var dropFileResource {.threadvar.}: SvgMtsdfResource

proc dropFileIcon*(): SvgMtsdfResource =
  ## Return the tintable page-with-arrow icon a drop zone shows by default.
  if dropFileResource.len == 0:
    dropFileResource = newSvgMtsdfResource(DropZoneFileSvg, "nimkit-drop-file")
  dropFileResource

proc zoneStyleContext(zone: DropZone, extraClass = ""): StyleContext =
  var classes = zone.styleClasses
  if extraClass.len > 0:
    classes.add extraClass
  controlStyle(srDropZone, zone.widgetStateSet(), id = zone.styleId, classes = classes)

proc metrics(zone: DropZone, appearance: Appearance): DropZoneMetrics =
  let
    context = zone.zoneStyleContext()
    style = appearance.resolveBoxStyle(context)
  DropZoneMetrics(
    style: style,
    hint: appearance.resolveBoxStyle(zone.zoneStyleContext(DropZoneHintClass)).text,
    icon: appearance.resolveColor(context, StyleMarkColor, style.text.color),
    iconSize: appearance.resolveLength(context, StyleIndicatorSize, DefaultIconSize),
    gap: ContentGap,
  )

proc shownTitle(zone: DropZone): string =
  if zone.xTargeted and zone.xTargetedTitle.len > 0:
    zone.xTargetedTitle
  else:
    zone.xTitle

proc contentSize(zone: DropZone, metrics: DropZoneMetrics): Size =
  ## The icon, title and hint stacked, without the padding.
  var width, height: float32
  if zone.xIcon.len > 0:
    width = metrics.iconSize
    height = metrics.iconSize
  let title = zone.shownTitle()
  if title.len > 0:
    let size = textNaturalSize(title, metrics.style.text)
    if height > 0.0'f32:
      height += metrics.gap
    width = max(width, size.width)
    height += size.height
  if zone.xHint.len > 0:
    let size = textNaturalSize(zone.xHint, metrics.hint)
    if height > 0.0'f32:
      height += HintGap
    width = max(width, size.width)
    height += size.height
  initSize(width, height)

proc zoneSize(zone: DropZone): Size =
  let
    metrics = zone.metrics(zone.effectiveAppearance())
    content = zone.contentSize(metrics)
    insets = metrics.style.contentInsets
  initSize(
    max(metrics.style.minSize.width, content.width + insets.horizontal),
    max(metrics.style.minSize.height, content.height + insets.vertical),
  )

proc title*(zone: DropZone): string =
  zone.xTitle

proc `title=`*(zone: DropZone, title: string) =
  zone.xTitle = title
  zone.invalidateIntrinsicContentSize()
  zone.needsDisplay = true

proc targetedTitle*(zone: DropZone): string =
  zone.xTargetedTitle

proc `targetedTitle=`*(zone: DropZone, title: string) =
  ## The title while files are over the zone; empty keeps `title`.
  zone.xTargetedTitle = title
  if zone.xTargeted:
    zone.invalidateIntrinsicContentSize()
  zone.needsDisplay = true

proc hint*(zone: DropZone): string =
  zone.xHint

proc `hint=`*(zone: DropZone, hint: string) =
  ## A line under the title, such as the kinds of file it takes.
  zone.xHint = hint
  zone.invalidateIntrinsicContentSize()
  zone.needsDisplay = true

proc icon*(zone: DropZone): SvgMtsdfResource =
  zone.xIcon

proc `icon=`*(zone: DropZone, icon: SvgMtsdfResource) =
  ## A filled SVG tinted with the mark colour; an empty resource hides it.
  zone.xIcon = icon
  zone.invalidateIntrinsicContentSize()
  zone.needsDisplay = true

proc targeted*(zone: DropZone): bool =
  ## Whether files are over the zone.
  zone.xTargeted

proc `targeted=`*(zone: DropZone, targeted: bool) =
  ## Shows or clears the highlight, for drops the app receives itself.
  if zone.xTargeted != targeted:
    zone.xTargeted = targeted
    zone.invalidateIntrinsicContentSize()
    zone.setWidgetState(ssHighlighted, targeted)
    zone.needsDisplay = true

proc droppedFiles*(zone: DropZone): seq[string] =
  ## The paths from the last drop.
  zone.xDroppedFiles

proc onDrop*(zone: DropZone): DropZoneHandler =
  zone.xOnDrop

proc `onDrop=`*(zone: DropZone, handler: DropZoneHandler) =
  zone.xOnDrop = handler

proc receiveFiles*(zone: DropZone, files: seq[string]) =
  ## Takes `files` as if they were dropped on the zone: clears the highlight,
  ## keeps them in `droppedFiles` and calls `onDrop`.
  zone.targeted = false
  if files.len > 0:
    zone.xDroppedFiles = files
    let handler = zone.onDrop()
    if not handler.isNil:
      handler(zone, files)

proc draggedFiles(info: DraggingInfo): seq[string] =
  if not info.session.isNil:
    for item in info.session.items():
      let path = item.pasteboardItem.filePath
      if item.pasteboardItem.kind == pikFile and path.len > 0 and path notin result:
        result.add path
  if result.len == 0 and not info.pasteboard.isNil:
    let path = info.pasteboard.fileForType(PasteboardTypeFile)
    if path.len > 0:
      result.add path

proc acceptsDrag(zone: DropZone, info: DraggingInfo): bool =
  zone.isEnabled() and dgoCopy in info.allowedOperations and not info.pasteboard.isNil and
    info.pasteboard.availableTypeFromArray(zone.registeredDraggedTypes()).len > 0

proc dropOperation(zone: DropZone, info: DraggingInfo): DragOperations =
  if zone.acceptsDrag(info):
    result = {dgoCopy}
  zone.targeted = result != NoDragOperations

proc addDashes(
    context: DrawContext, a, b: Point, width: float32, horizontal: bool, color: Color
) =
  ## Dashes from `a` to `b`, centred so both ends look alike.
  let
    length = (if horizontal: b.x - a.x else: b.y - a.y)
    count = max(int((length + DashGap) / (DashLength + DashGap)), 1)
    used = count.float32 * (DashLength + DashGap) - DashGap
    start = (length - used) / 2
  for index in 0 ..< count:
    let offset = start + index.float32 * (DashLength + DashGap)
    let dash =
      if horizontal:
        rect(a.x + max(offset, 0.0'f32), a.y, min(DashLength, length), width)
      else:
        rect(a.x, a.y + max(offset, 0.0'f32), width, min(DashLength, length))
    discard context.addRenderRectangle(context.renderRectFor(dash), fill(color))

proc addDashedOutline(context: DrawContext, bounds: Rect, box: ControlBoxStyle) =
  ## Solid corner arcs joined by dashed edges, with real gaps between dashes so
  ## whatever is behind the zone shows through.
  let
    width = box.borderWidth
    radius = min(box.cornerRadius, min(bounds.size.width, bounds.size.height) / 2)
    corner = max(radius, width)
    outline = context.renderRectFor(bounds)
  if width <= 0.0'f32 or box.borderColor.a <= 0.0'f32:
    return
  for (x, y) in [
    (bounds.minX, bounds.minY),
    (bounds.maxX - corner, bounds.minY),
    (bounds.minX, bounds.maxY - corner),
    (bounds.maxX - corner, bounds.maxY - corner),
  ]:
    let clip = context.addRenderRectangle(
      context.renderRectFor(rect(x, y, corner, corner)),
      fill(color(0.0, 0.0, 0.0, 0.0)),
      clips = true,
    )
    discard context.addRenderRectangle(
      clip, outline, fill(color(0.0, 0.0, 0.0, 0.0)), box.borderColor, width, radius
    )
  let
    left = bounds.minX + corner
    right = bounds.maxX - corner
    top = bounds.minY + corner
    bottom = bounds.maxY - corner
  if right > left:
    context.addDashes(
      initPoint(left, bounds.minY),
      initPoint(right, bounds.minY),
      width,
      true,
      box.borderColor,
    )
    context.addDashes(
      initPoint(left, bounds.maxY - width),
      initPoint(right, bounds.maxY - width),
      width,
      true,
      box.borderColor,
    )
  if bottom > top:
    context.addDashes(
      initPoint(bounds.minX, top),
      initPoint(bounds.minX, bottom),
      width,
      false,
      box.borderColor,
    )
    context.addDashes(
      initPoint(bounds.maxX - width, top),
      initPoint(bounds.maxX - width, bottom),
      width,
      false,
      box.borderColor,
    )

protocol DefaultDropZoneDrawing of ViewDrawingProtocol:
  method drawsStyledBackground(zone: DropZone): bool =
    true

  method draw(zone: DropZone, context: DrawContext) =
    let bounds = zone.bounds()
    if bounds.isEmpty:
      return
    let
      metrics = zone.metrics(context.appearance)
      box = metrics.style.box
      content = zone.contentSize(metrics)
      insets = metrics.style.contentInsets
      inner = rect(
        bounds.minX + insets.left,
        bounds.minY + insets.top,
        max(bounds.size.width - insets.horizontal, 0.0'f32),
        max(bounds.size.height - insets.vertical, 0.0'f32),
      )
    discard context.addRenderRectangle(
      context.renderRectFor(bounds), box.fill, cornerRadius = box.cornerRadius
    )
    context.addDashedOutline(bounds, box)
    var y = inner.minY + max((inner.size.height - content.height) / 2, 0.0'f32)
    if zone.xIcon.len > 0:
      let x = inner.minX + (inner.size.width - metrics.iconSize) / 2
      context.addSvgMtsdf(
        rect(x, y, metrics.iconSize, metrics.iconSize), zone.xIcon, fill(metrics.icon)
      )
      y += metrics.iconSize
    let title = zone.shownTitle()
    if title.len > 0:
      let height = textNaturalSize(title, metrics.style.text).height
      if zone.xIcon.len > 0:
        y += metrics.gap
      discard context.addText(
        rect(inner.minX, y, inner.size.width, height),
        clippedText(title, inner.size.width, metrics.style.text),
        metrics.style.text,
        taCenter,
      )
      y += height
    if zone.xHint.len > 0:
      let height = textNaturalSize(zone.xHint, metrics.hint).height
      if y > inner.minY:
        y += HintGap
      discard context.addText(
        rect(inner.minX, y, inner.size.width, height),
        clippedText(zone.xHint, inner.size.width, metrics.hint),
        metrics.hint,
        taCenter,
      )
    if zone.isFocusVisible():
      context.addFocusRing(context.renderRectFor(bounds), box)

protocol DefaultDropZoneLayout of ViewLayoutProtocol:
  method layoutStyleContext(zone: DropZone): StyleContext =
    zone.zoneStyleContext()

  method layoutIntrinsicContentSize(zone: DropZone): IntrinsicSize =
    initIntrinsicSize(zone.zoneSize())

protocol DefaultDropZoneEvents of ResponderEventProtocol:
  method mouseDown(zone: DropZone, event: MouseEvent): bool =
    if zone.isEnabled() and event.button == mbPrimary:
      zone.xPressed = true
      zone.setWidgetState(ssPressed, true)
      zone.needsDisplay = true
      result = true

  method mouseDragged(zone: DropZone, event: MouseEvent): bool =
    if zone.xPressed:
      zone.setWidgetState(ssPressed, zone.pointInside(event.location))
      zone.needsDisplay = true
      result = true

  method mouseUp(zone: DropZone, event: MouseEvent): bool =
    if zone.xPressed:
      zone.xPressed = false
      zone.setWidgetState(ssPressed, false)
      zone.needsDisplay = true
      if zone.isEnabled() and zone.pointInside(event.location):
        discard zone.sendAction()
      result = true

protocol DefaultDropZoneKeyCommands of KeyViewCommandProtocol:
  method insertNewline(zone: DropZone, args: ActionArgs) =
    if zone.isEnabled():
      discard zone.sendAction()

protocol DefaultDropZoneDragging of DraggingDestinationProtocol:
  method draggingEntered(zone: DropZone, info: DraggingInfo): DragOperations =
    zone.dropOperation(info)

  method draggingUpdated(zone: DropZone, info: DraggingInfo): DragOperations =
    zone.dropOperation(info)

  method draggingExited(zone: DropZone, info: DraggingInfo) =
    zone.targeted = false

  method prepareForDragOperation(zone: DropZone, info: DraggingInfo): bool =
    result =
      zone.acceptsDrag(info) and dgoCopy in info.selectedOperations and
      info.draggedFiles().len > 0
    if not result:
      zone.targeted = false

  method performDragOperation(zone: DropZone, info: DraggingInfo): bool =
    let files = info.draggedFiles()
    zone.receiveFiles(files)
    files.len > 0

  method concludeDragOperation(zone: DropZone, info: DraggingInfo) =
    zone.targeted = false

protocol DefaultDropZoneAccessibility of AccessibilityProtocol:
  method accessibilityRole(zone: DropZone): AccessibilityRole =
    arButton

  method accessibilityLabel(zone: DropZone): string =
    zone.xTitle

  method accessibilityHelp(zone: DropZone): string =
    zone.xHint

proc initDropZoneFields*(
    zone: DropZone, title = "", hint = "", frame: Rect = AutoRect
) =
  initControlFields(zone, frame)
  zone.xTitle = title
  zone.xHint = hint
  zone.xIcon = dropFileIcon()
  zone.focusable = true
  zone.registerForDraggedTypes([PasteboardTypeFile])
  discard zone.withProtocol(DefaultDropZoneDrawing)
  discard zone.withProtocol(DefaultDropZoneLayout)
  discard zone.withProtocol(DefaultDropZoneEvents)
  discard zone.withProtocol(DefaultDropZoneKeyCommands)
  discard zone.withProtocol(DefaultDropZoneDragging)
  discard zone.withProtocol(DefaultDropZoneAccessibility)
  zone.applyInitialFrame(frame)

proc newDropZone*(title = "", hint = "", frame: Rect = AutoRect): DropZone =
  ## Creates a drop zone for files. Set `onDrop` to receive their paths, and
  ## `registerForDraggedTypes` to take other pasteboard types.
  result = DropZone()
  initDropZoneFields(result, title, hint, frame)
