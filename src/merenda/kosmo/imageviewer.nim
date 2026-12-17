## A read-only raster document. Only the worker opens files or decodes pixels.
import std/[isolation, math, os, strutils]
import sigils/[core, threadProxies, threads]
import threading/smartptrs
import
  merenda/nimkit/
    [accessibility, containers, controls, core, drawing, text, view, viewgeometry]
import ../foundation/backgroundworkers
import ../services/imagefiles
import ./[scrolling, viewerbuttons]

export imagefiles.isRasterImagePath

type
  ImageWorker = ref object of AgentActor

  KosmoImageView* = ref object of View
    path*: string
    imageView*: ImageView
    scrollView*: ScrollView
    info, message: Label
    smaller, larger, actual, fit, reload: Button
    worker: AgentProxy[ImageWorker]
    loading*, closed: bool
    zoom: float32 ## Zero tracks the viewport as the pane resizes.
    scale: float32

const
  ZoomStep = 1.25'f32
  MaxZoom = 16.0'f32
  MinZoom = 0.01'f32

proc readImage(worker: AgentProxy[ImageWorker], path: string) {.signal.}
proc imageLoaded(worker: ImageWorker, data: SharedPtr[DecodedImage]) {.signal.}

proc readImage(worker: ImageWorker, path: string) {.slot.} =
  var data = readRasterImage(path)
  emit worker.imageLoaded(newSharedPtr(unsafeIsolate(move data)))

proc updateControls(panel: KosmoImageView) =
  let loaded = not panel.imageView.image().isNil
  panel.smaller.enabled = loaded and panel.scale > MinZoom
  panel.larger.enabled = loaded and panel.scale < MaxZoom
  panel.actual.enabled = loaded
  panel.fit.enabled = loaded
  panel.reload.enabled = not panel.loading
  panel.actual.title =
    (if loaded: $max(1, round(100 * panel.scale).int) & "%" else: "100%")

proc layoutImage(panel: KosmoImageView) =
  let
    scroll = panel.scrollView
    image = panel.imageView.image()
    bounds = scroll.bounds().size
  if image.isNil or bounds.width <= 0 or bounds.height <= 0:
    return
  let
    size = image.size()
    old = panel.imageView.frame()
    center = scroll.contentOffset()
    viewport = scroll.viewportSize()
  # Keep the point in the center of the viewport in place across zoom changes.
  func fraction(origin, length, offset, visible: float32): float32 =
    if length <= 0 or length <= visible:
      0.5'f32
    else:
      (offset + visible / 2 - origin) / length
  let
    x = fraction(old.minX, old.size.width, center.x, viewport.width)
    y = fraction(old.minY, old.size.height, center.y, viewport.height)
    fit = min(1.0'f32, min(bounds.width / size.width, bounds.height / size.height))
  panel.scale = (if panel.zoom == 0: fit else: panel.zoom)
  let
    width = round(size.width * panel.scale).max(1)
    height = round(size.height * panel.scale).max(1)
    available = scroll.viewportSizeForDocumentSize(bounds, initSize(width, height))
    left = max(0.0'f32, (available.width - width) / 2)
    top = max(0.0'f32, (available.height - height) / 2)
  scroll.documentView().setFrameFromLayout(
    rect(0, 0, max(available.width, width), max(available.height, height))
  )
  panel.imageView.setFrameFromLayout(rect(left, top, width, height))
  scroll.tile()
  scroll.scrollTo(
    initPoint(
      left + width * x - available.width / 2, top + height * y - available.height / 2
    )
  )
  panel.updateControls()

protocol ImagePanelLayout of ViewLayoutProtocol:
  method layoutSubviews(panel: KosmoImageView) =
    let
      bounds = panel.bounds().size
      bar = min(44.0'f32, bounds.height)
      gap = min(6.0'f32, bounds.width / 52)
      unit = min(42.0'f32, max(0.0'f32, (bounds.width - 8 * gap) / 7))
    var x = bounds.width - 2 * gap
    for control in [panel.reload, panel.fit, panel.larger, panel.actual, panel.smaller]:
      let width =
        (if control == panel.actual or control == panel.fit: 2 * unit
        else: unit)
      x -= width
      control.setFrameFromLayout(rect(x, (bar - 28) / 2, width, 28))
      x -= gap
    panel.info.setFrameFromLayout(rect(2 * gap, 0, max(0.0'f32, x - 3 * gap), bar))
    panel.scrollView.setFrameFromLayout(rect(0, bar, bounds.width, bounds.height - bar))
    panel.message.setFrameFromLayout(
      rect(12, bar, max(0.0'f32, bounds.width - 24), bounds.height - bar)
    )
    panel.layoutImage()

proc imageLoaded(panel: KosmoImageView, data: SharedPtr[DecodedImage]) {.slot.} =
  if panel.closed:
    return
  panel.loading = false
  var loaded = move data[]
  if loaded.pixels.isNil:
    panel.message.text = loaded.error
    panel.message.toolTip = loaded.error
    panel.info.text = panel.path.lastPathPart()
    panel.imageView.image = nil
  else:
    let pixels = newImageResourceFromPixels(move loaded.pixels, cachePolicy = icpNever)
    let size = pixels.size()
    panel.info.text =
      $size.width.int & " × " & $size.height.int & " px   ·   " &
      panel.path.splitFile.ext.strip(chars = {'.'}).toUpperAscii() & "   ·   " &
      formatSize(loaded.fileSize, includeSpace = true)
    panel.imageView.image = pixels
  panel.scrollView.hidden = panel.imageView.image().isNil
  panel.message.hidden = not panel.scrollView.hidden
  panel.updateControls()
  panel.needsLayout = true

proc refresh*(panel: KosmoImageView) =
  if panel.closed or panel.loading:
    return
  panel.loading = true
  panel.message.text = "Loading image…"
  panel.updateControls()
  emit panel.worker.readImage(panel.path)

proc close*(panel: KosmoImageView) =
  if panel.closed:
    return
  panel.closed = true
  panel.loading = false
  panel.worker.disconnect(imageLoaded, panel)
  panel.worker.disconnect(readImage, panel.worker)
  panel.imageView.image = nil

proc newKosmoImageView*(path: string): KosmoImageView =
  startLocalThreadDefault()
  result = KosmoImageView(
    path: path,
    imageView: newImageView(),
    scrollView: newScrollView(documentView = newView()),
    info: newLabel(),
    message: newLabel(),
    smaller: newButton("−"),
    larger: newButton("+"),
    actual: newButton("100%"),
    fit: newButton("Fit"),
    reload: newViewerRefreshButton("Reload image"),
  )
  result.initViewFields()
  result.focusable = true
  result.clipsToBounds = true
  discard result.withProtocol(ImagePanelLayout)
  result.imageView.imageScaling = isScaleAxesIndependently
  result.imageView.accessibilityLabel = path.lastPathPart()
  result.scrollView.hasVerticalScroller = true
  result.scrollView.hasHorizontalScroller = true
  result.scrollView.controlScrollMultiplier = KosmoControlScrollMultiplier
  result.scrollView.documentView().addSubview(result.imageView)
  result.scrollView.hidden = true
  result.message.alignment = taCenter
  result.message.wraps = true
  result.info.toolTip = path
  for child in [
    View(result.scrollView), result.info, result.message, result.smaller, result.larger,
    result.actual, result.fit, result.reload,
  ]:
    result.addSubview(child)
  let weakPanel = result.unsafeWeakRef()
  let action = actionSelector(sig"kosmo.imageAction")
  let target = newActionTarget(action) do(sender: DynamicAgent):
    if weakPanel.isNil or weakPanel[].closed:
      return
    let panel = weakPanel[]
    if sender == panel.reload:
      panel.refresh()
      return
    if sender == panel.fit:
      panel.zoom = 0
    elif sender == panel.actual:
      panel.zoom = 1
    elif sender == panel.larger:
      panel.zoom = min(MaxZoom, panel.scale * ZoomStep)
    elif sender == panel.smaller:
      panel.zoom = max(MinZoom, panel.scale / ZoomStep)
    panel.needsLayout = true
  for (button, label) in [
    (result.smaller, "Zoom out"),
    (result.larger, "Zoom in"),
    (result.actual, "Show at 100%"),
    (result.fit, "Fit image to pane"),
    (result.reload, "Reload image"),
  ]:
    button.accessibilityLabel = label
    button.toolTip = label
    button.action = action
    button.target = target
  var worker = ImageWorker()
  result.worker = worker.moveToThread(backgroundWorkerPool())
  connectThreaded(result.worker, readImage, result.worker, readImage)
  connectThreaded(result.worker, imageLoaded, result, KosmoImageView.imageLoaded())
  result.refresh()
