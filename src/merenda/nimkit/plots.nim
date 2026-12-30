## Immediate 2D plotting for NimKit drawing protocols. As in FigDraw's
## siwin_graph_bottom_left example, data coordinates increase up and right.
## Each path is one FigDraw drawable. Text remains in view coordinates.
import std/math
from figdraw import
  DrawableOp, dkLine, dkFilledQuad, vec2, RenderStroke, scRound, sjRound
import ../nimkit

type Plot2D* = object
  frame*: Rect
  xMin*, xMax*, yMin*, yMax*: float32

func initPlot2D*(frame: Rect, xMin, xMax, yMin, yMax: float32): Plot2D =
  ## The frame is in local view coordinates. Domains must increase.
  if not (xMin < xMax and yMin < yMax and frame.w >= 0 and frame.h >= 0):
    raise newException(ValueError, "Invalid plot frame or axis range")
  Plot2D(frame: frame, xMin: xMin, xMax: xMax, yMin: yMin, yMax: yMax)

func project*(plot: Plot2D, sample: Point): Point =
  ## Map a data point to the view, clamping values to the plot boundaries.
  let f = plot.frame
  initPoint(
    f.x + f.w * clamp((sample.x - plot.xMin) / (plot.xMax - plot.xMin), 0'f32, 1'f32),
    f.y + f.h * clamp((plot.yMax - sample.y) / (plot.yMax - plot.yMin), 0'f32, 1'f32),
  )

proc drawGrid*(ctx: DrawContext, plot: Plot2D, ink: Color, rows = 4, columns = 0) =
  ## Set either division count to zero to omit that set of lines.
  let f = plot.frame
  if rows > 0:
    for i in 0 .. rows:
      let y = f.y + f.h * i.float32 / rows.float32
      discard
        ctx.addRenderLine(initPoint(f.x, y), initPoint(f.x + f.w, y), fill(ink), 1)
  if columns > 0:
    for i in 0 .. columns:
      let x = f.x + f.w * i.float32 / columns.float32
      discard
        ctx.addRenderLine(initPoint(x, f.y), initPoint(x, f.y + f.h), fill(ink), 1)

proc path(
    ctx: DrawContext, frame: Rect, points: openArray[Point], ink: Color, width: float32
) =
  if points.len < 2 or frame.w <= 0 or frame.h <= 0:
    return
  var ops = newSeqOfCap[DrawableOp](points.len)
  for i in 1 .. points.high:
    let a = points[i - 1]
    let b = points[i]
    ops.add DrawableOp(
      kind: dkLine,
      a: vec2(a.x - frame.x, a.y - frame.y),
      b: vec2(b.x - frame.x, b.y - frame.y),
    )
  let clear = color(0, 0, 0, 0)
  discard ctx.addRenderDrawable(
    frame,
    ops,
    fill(clear),
    RenderStroke(weight: width, fill: fill(ink), cap: scRound, join: sjRound),
  )

proc drawLinePlot*(
    ctx: DrawContext,
    plot: Plot2D,
    samples: openArray[Point],
    ink: Color,
    width = 1.5'f32,
) =
  var line = newSeqOfCap[Point](samples.len)
  for sample in samples:
    line.add plot.project(sample)
  ctx.path(plot.frame, line, ink, width)

proc drawAreaPlot*(
    ctx: DrawContext,
    plot: Plot2D,
    samples: openArray[Point],
    ink: Color,
    base: openArray[Point] = [],
) =
  ## Fill down to the lower axis or to a second series in the same x order.
  if base.len != 0 and base.len != samples.len:
    raise newException(ValueError, "Area boundaries must have equal sample counts")
  if samples.len < 2:
    return
  let f = plot.frame
  var ops = newSeqOfCap[DrawableOp](samples.len - 1)
  var lastTop, lastBottom: Point
  for i, sample in samples:
    let bottom = (if base.len == 0: initPoint(sample.x, plot.yMin)
    else: base[i])
    if bottom.x != sample.x or (i > 0 and sample.x < samples[i - 1].x):
      raise
        newException(ValueError, "Area boundaries need matching, ordered x coordinates")
    let a = plot.project(sample)
    let b = plot.project(bottom)
    if i > 0 and a.x > lastTop.x:
      ops.add DrawableOp(
        kind: dkFilledQuad,
        quadVertices: [
          vec2(lastTop.x - f.x, lastTop.y - f.y),
          vec2(a.x - f.x, a.y - f.y),
          vec2(b.x - f.x, b.y - f.y),
          vec2(lastBottom.x - f.x, lastBottom.y - f.y),
        ],
      )
    lastTop = a
    lastBottom = b
  if ops.len > 0:
    discard ctx.addRenderDrawable(f, ops, fill(ink), RenderStroke())

proc drawRing*(
    ctx: DrawContext, frame: Rect, fraction: float32, ink, track: Color, width = 8'f32
) =
  ## Draw a clockwise fraction of a turn, starting at twelve o'clock.
  let radius = (min(frame.w, frame.h) - width) / 2
  if radius <= 0:
    return
  for layer in 0 .. 1:
    let sweep = (if layer == 0: 1'f32 else: clamp(fraction, 0'f32, 1'f32))
    let count = ceil(sweep * 96).int
    if count == 0:
      continue
    var line = newSeqOfCap[Point](count + 1)
    for i in 0 .. count:
      let angle = 2 * PI.float32 * sweep * i.float32 / count.float32
      line.add initPoint(
        frame.x + frame.w / 2 + radius * sin(angle),
        frame.y + frame.h / 2 - radius * cos(angle),
      )
    ctx.path(frame, line, (if layer == 0: track else: ink), width)
