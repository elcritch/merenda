## Prepare document media on a worker before its view installs the handles.

import std/[isolation, math]
from pkg/pixie import Image, resize
from figdraw import readPixieImage
from figdraw/svgs/svgimages import PreparedSvgMtsdfResource, prepareSvgMtsdfResource
import threading/smartptrs
import sigils/[core, threadProxies, threads]

import ../../foundation/backgroundworkers
import ../../services/imagefiles
import ../core/types
import ./markdownmermaid

type
  MarkdownMediaWorker* = ref object of AgentActor

  MarkdownMediaResult* = object
    pixels*: Image
    svg*: PreparedSvgMtsdfResource
    isSvg*: bool
    failed*: bool

func scaledDown*(size, maximumSize: Size): Size =
  if size.width <= 0.0'f32 or size.height <= 0.0'f32:
    return
  var scale = 1.0'f32
  if maximumSize.width > 0.0'f32:
    scale = min(scale, maximumSize.width / size.width)
  if maximumSize.height > 0.0'f32:
    scale = min(scale, maximumSize.height / size.height)
  initSize(size.width * scale, size.height * scale)

proc prepareMarkdownMedia*(
  worker: AgentProxy[MarkdownMediaWorker],
  path, svg, mediaType: string,
  maximumImageSize: Size,
  mermaid: bool,
) {.signal.}

proc markdownMediaPrepared*(
  worker: MarkdownMediaWorker, prepared: SharedPtr[MarkdownMediaResult]
) {.signal.}

proc fittedPixels(pixels: Image, maximumImageSize: Size): Image =
  let size = initSize(pixels.width.float32, pixels.height.float32)
  let fitted = size.scaledDown(maximumImageSize)
  let width = max(1, ceil(fitted.width).int)
  let height = max(1, ceil(fitted.height).int)
  if width < pixels.width or height < pixels.height:
    return pixels.resize(width, height)
  pixels

proc prepareMarkdownMedia(
    worker: MarkdownMediaWorker,
    path, svg, mediaType: string,
    maximumImageSize: Size,
    mermaid: bool,
) {.slot.} =
  var prepared: MarkdownMediaResult
  try:
    if mermaid:
      when MarkdownMermaidEnabled:
        let markup = renderDiagramSvg(svg)
        if markup.len > 0:
          prepared.svg = prepareSvgMtsdfResource(markup)
          prepared.isSvg = true
        else:
          prepared.failed = true
      else:
        prepared.failed = true
    elif svg.len > 0:
      prepared.svg = prepareSvgMtsdfResource(svg)
      prepared.isSvg = true
    elif mediaType == "image/svg+xml":
      try:
        prepared.svg = prepareSvgMtsdfResource(readFile(path))
        prepared.isSvg = true
      except CatchableError:
        prepared.pixels = readPixieImage(path).fittedPixels(maximumImageSize)
    else:
      let decoded = readRasterImage(path)
      if decoded.pixels.isNil:
        prepared.failed = true
      else:
        prepared.pixels = decoded.pixels.fittedPixels(maximumImageSize)
  except CatchableError:
    prepared.failed = true
  # The worker created these buffers and no longer retains them.
  emit worker.markdownMediaPrepared(newSharedPtr(unsafeIsolate(move prepared)))

proc newMarkdownMediaWorker*(): AgentProxy[MarkdownMediaWorker] =
  var worker = MarkdownMediaWorker()
  result = worker.moveToThread(backgroundWorkerPool())
  connectThreaded(result, prepareMarkdownMedia, result, prepareMarkdownMedia)

var markdownMediaWorkerLifetime {.used.}: BackgroundWorkerLifetime
