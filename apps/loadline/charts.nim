import std/[strutils, sequtils, monotimes]
import loadline/[sysinfo, traytext, tuiview, appinfo]
import merenda/nimkit
import merenda/nimkit/[plots, transitions]
import ./branding

const
  blue = color(0.35, 0.35, 1)
  pink = color(0.96, 0.23, 0.49)
  purple = color(0.63, 0.26, 0.99)
  mint = color(0.0, 0.67, 0.61)
  amber = color(0.94, 0.64, 0.02)
  gap = 14'f32

type
  Sample = object
    time: float
    user, total, memory, download, upload: float32
    gpu: Option[float]

  Charts* = ref object of View
    info: SystemInfo
    current: Snapshot
    history: seq[Sample]
    redraw: Animation
    userBar, totalBar, memoryRing, gpuBar: FloatTransition
    coreBars, diskBars: seq[FloatTransition]
    fahrenheit, animates: bool

  Palette = object
    paper, tile, ink, muted, rule: Color

func palette(dark: bool): Palette =
  if dark:
    Palette(
      paper: color(0.14, 0.15, 0.19),
      tile: color(0.19, 0.2, 0.25),
      ink: color(0.95, 0.96, 1),
      muted: color(0.68, 0.72, 0.8),
      rule: color(0.26, 0.28, 0.34),
    )
  else:
    Palette(
      paper: color(1, 1, 1),
      tile: color(0.96, 0.967, 0.98),
      ink: color(0.07, 0.1, 0.18),
      muted: color(0.39, 0.45, 0.55),
      rule: color(0.88, 0.9, 0.93),
    )

proc box(ctx: DrawContext, r: Rect, ink: Color, radius = 0'f32) =
  discard ctx.addRenderRectangle(ctx.renderRectFor(r), fill(ink), cornerRadius = radius)

proc label(
    ctx: DrawContext,
    r: Rect,
    text: string,
    ink: Color,
    size = 12'f32,
    alignment = taLeft,
) =
  let style = TextStyle(color: ink, fontSize: size)
  discard ctx.addText(r, text, style, alignment)

proc card(ctx: DrawContext, r: Rect, p: Palette, name, caption: string, value = "") =
  discard ctx.addRenderRectangle(ctx.renderRectFor(r), fill(p.paper), p.rule, 1, 13)
  let w = r.w - (if value.len > 0: 120'f32 else: 36'f32)
  ctx.label(rect(r.x + 18, r.y + 12, w, 20), name, p.ink, 14)
  ctx.label(rect(r.x + 18, r.y + 32, w, 17), caption, p.muted, 11)
  ctx.label(rect(r.x + r.w - 100, r.y + 10, 82, 32), value, p.ink, 25, taRight)

proc pair(
    ctx: DrawContext,
    r: Rect,
    p: Palette,
    key, value: string,
    swatch = color(0, 0, 0, 0),
) =
  var left = r.x
  if swatch.a > 0:
    ctx.box(rect(left, r.y + 6, 7, 7), swatch, 2)
    left += 12
  ctx.label(rect(left, r.y, r.w * 0.45, 18), key, p.muted, 11)
  ctx.label(rect(r.x + r.w * 0.4, r.y, r.w * 0.6, 18), value, p.ink, 12, taRight)

func faded(ink: Color, alpha: float32): Color =
  result = ink
  result.a = alpha

type Series = enum
  cpu
  memory
  graphics
  network

proc historyPlot(v: Charts, ctx: DrawContext, r: Rect, p: Palette, series: Series) =
  if r.h <= 0 or r.w <= 0:
    return
  var a, b: seq[Point]
  var peak = 100'f32
  if series == network:
    peak = 1024
  for s in v.history:
    let x = ((s.time - v.current.time) / 1000).float32
    case series
    of cpu:
      a.add initPoint(x, s.user)
      b.add initPoint(x, s.total)
    of memory:
      a.add initPoint(x, s.memory)
    of graphics:
      if s.gpu.isSome:
        a.add initPoint(x, s.gpu.get.float32)
    of network:
      a.add initPoint(x, s.download)
      b.add initPoint(x, s.upload)
      peak = max(peak, max(s.download, s.upload))
  let plot = initPlot2D(r, -60, 0, 0, peak)
  ctx.drawGrid(plot, p.rule, 4)
  if series != memory:
    for i in 1 .. 4:
      let value = peak * i.float32 / 4
      let tick = (if series == network: fmtBytes(value.float)
      else: fmtPct(value.float))
      ctx.label(
        rect(r.x - 57, r.y + r.h * (1 - i.float32 / 4) - 7, 51, 14),
        tick,
        p.muted,
        10,
        taRight,
      )
  if series == cpu:
    for i, tick in ["45s", "30s", "15s", "now"]:
      ctx.label(
        rect(r.x + r.w * (i + 1).float32 / 4 - 31, r.y + r.h + 3, 31, 15),
        tick,
        p.muted,
        10,
        taRight,
      )
    ctx.drawAreaPlot(plot, a, blue.faded(0.29))
    ctx.drawAreaPlot(plot, b, pink.faded(0.23), a)
    ctx.drawLinePlot(plot, a, blue)
    ctx.drawLinePlot(plot, b, pink)
  elif series == network:
    ctx.drawLinePlot(plot, a, mint)
    ctx.drawLinePlot(plot, b, amber)
  else:
    let ink = (if series == memory: purple else: pink)
    ctx.drawAreaPlot(plot, a, ink.faded(0.15))
    ctx.drawLinePlot(plot, a, ink)

proc drawCpu(v: Charts, ctx: DrawContext, r: Rect, p: Palette, now: MonoTime) =
  let
    s = v.current
    c = s.cpu
    x = r.x + 18
    w = r.w - 36
    groups = c.groups.mapIt($it.cores.len & " " & it.name.toLowerAscii)
  ctx.card(
    r, p, "CPU", v.info.cpuModel & "   ·   " & groups.join("   ·   "), fmtPct(c.total)
  )
  ctx.box(rect(x, 58, w, 7), p.rule, 3)
  ctx.box(rect(x, 58, w * v.totalBar.valueAt(now) / 100, 7), pink, 3)
  ctx.box(rect(x, 58, w * v.userBar.valueAt(now) / 100, 7), blue, 3)
  for i, key in ["User", "System", "Idle"]:
    let left = x + i.float32 * min(133'f32, w / 3)
    ctx.box(rect(left, 77, 7, 7), [blue, pink, p.rule][i], 2)
    ctx.label(
      rect(left + 13, 71, 120, 18),
      key & "   " & formatFloat([c.user, c.system, c.idle][i], ffDecimal, 1) & "%",
      p.ink,
      11,
    )
  let
    temp = (if c.temp.isSome: fmtTemp(c.temp.get, v.fahrenheit) else: "—")
    freq = (if c.freqAvg.isSome: fmtFreq(c.freqAvg.get) else: "—")
    avg = (
      if s.load.len > 0: s.load.mapIt(formatFloat(it, ffDecimal, 2)).join("  ")
      else: "—"
    )
    tile = (w - 24) / 4
  for i, key in ["TEMPERATURE", "FREQUENCY", "LOAD AVERAGE", "UPTIME"]:
    let left = x + (tile + 8) * i.float32
    ctx.box(rect(left, 96, tile, 62), p.tile, 8)
    ctx.label(rect(left + 9, 101, tile - 16, 14), key, p.muted, 10)
    ctx.label(
      rect(left + 9, 115, tile - 16, 24),
      [temp, freq, avg, fmtUptime(s.uptime)][i],
      p.ink,
      (if i == 2 or i == 3: 13'f32 else: 17'f32),
    )
    ctx.label(
      rect(left + 9, 138, tile - 16, 14),
      ["CPU die", "Core average", "1 / 5 / 15 min", $s.procCount & " processes"][i],
      p.muted,
      10,
    )
  v.historyPlot(ctx, rect(x + 37, 173, w - 37, r.h - 277), p, cpu)
  let count = max(1, c.cores.len).float32
  let step = w / count
  var index = 0
  for group in c.groups:
    let ink = (if group.kind == "P": amber else: mint)
    let left = x + index.float32 * step
    ctx.box(rect(left, r.h - 70, 7, 7), ink, 2)
    ctx.label(
      rect(left + 12, r.h - 76, step * group.cores.len.float32 - 14, 18),
      group.name & "   " & $group.cores.len & " cores   ·   " & fmtPct(group.load),
      p.ink,
      11,
    )
    for id in group.cores:
      let load = c.cores[id].float32
      let col = x + index.float32 * step
      let bw = max(1'f32, step - 5)
      ctx.box(rect(col, r.h - 53, bw, 28), p.tile, 4)
      let h = v.coreBars[id].valueAt(now) * 0.28
      if h > 0:
        ctx.box(
          rect(col, r.h - 25 - h, bw, h),
          (if load > 90: pink else: ink),
          min(4'f32, h / 2),
        )
      if bw > 21:
        ctx.label(rect(col, r.h - 24, bw, 16), $int(load), p.muted, 10, taCenter)
      inc index

proc drawMemory(v: Charts, ctx: DrawContext, r: Rect, p: Palette, now: MonoTime) =
  let m = v.current.mem
  let w = r.w - 36
  ctx.card(r, p, "Memory", fmtBytes(m.total.float) & " installed")
  let diameter = min(126'f32, r.h - 146)
  let ring = rect(r.x + (r.w - diameter) / 2, 52, diameter, diameter)
  ctx.drawRing(ring, v.memoryRing.valueAt(now) / 100, purple, p.rule, 9)
  ctx.label(
    rect(ring.x, ring.y + diameter / 2 - 18, diameter, 30),
    fmtPct(m.memPct),
    p.ink,
    23,
    taCenter,
  )
  for i, key in ["Used", "Available", "Swap"]:
    ctx.pair(
      rect(r.x + 18, r.h - 91 + 17 * i.float32, w, 18),
      p,
      key,
      fmtBytes([m.used, m.available, m.swapUsed][i].float),
      [purple, p.rule, amber][i],
    )
  v.historyPlot(ctx, rect(r.x + 18, r.h - 32, w, 21), p, memory)

proc drawSystem(v: Charts, ctx: DrawContext, r: Rect, p: Palette) =
  ctx.card(r, p, "System", v.info.os)
  for i, key in ["Kernel", "Architecture", "Processes", "Built with"]:
    ctx.pair(
      rect(r.x + 18, r.y + 48 + i.float32 * (r.h - 55) / 4, r.w - 36, 18),
      p,
      key,
      [
        v.info.kernel,
        v.info.arch,
        $v.current.procCount,
        "Nim " & NimVersion & " · v" & AppVersion,
      ][i],
    )

proc drawLower(v: Charts, ctx: DrawContext, r: Rect, p: Palette, now: MonoTime) =
  let w = (r.w - 2 * gap) / 3
  let y = r.y
  let s = v.current
  let g = (if s.gpus.len > 0: s.gpus[0] else: GpuSnapshot())
  let gpuName = (if g.name.len > 0: g.name else: "No GPU reported")
  ctx.card(
    rect(0, y, w, r.h),
    p,
    "GPU",
    gpuName,
    (if g.util.isSome: fmtPct(g.util.get) else: "—"),
  )
  v.historyPlot(ctx, rect(55, y + 62, w - 73, r.h - 116), p, graphics)
  if g.util.isSome:
    ctx.box(rect(18, y + r.h - 43, w - 36, 5), p.rule, 2)
    ctx.box(rect(18, y + r.h - 43, (w - 36) * v.gpuBar.valueAt(now) / 100, 5), pink, 2)
  ctx.label(
    rect(18, y + r.h - 35, w - 36, 18),
    (if g.memUsed.isSome: fmtBytes(g.memUsed.get.float) & " GPU memory"
    else: g.vendor),
    p.ink,
    11,
  )
  if g.temp.isSome:
    ctx.label(
      rect(18, y + r.h - 35, w - 36, 18),
      fmtTemp(g.temp.get, v.fahrenheit),
      p.ink,
      11,
      taRight,
    )
  let nx = w + gap
  ctx.card(rect(nx, y, w, r.h), p, "Network", "Physical interfaces")
  for i, rate in [s.net.rxRate, s.net.txRate]:
    let left = nx + 18 + i.float32 * (w - 28) / 2
    ctx.box(rect(left, y + 53, (w - 44) / 2, 34), p.tile, 7)
    ctx.label(
      rect(left + 8, y + 59, (w - 44) / 2 - 12, 20),
      ["↓  ", "↑  "][i] & fmtRate(rate),
      [mint, amber][i],
      13,
    )
  v.historyPlot(ctx, rect(nx + 67, y + 101, w - 85, r.h - 119), p, network)
  let sx = 2 * nx
  let caption = (
    if s.systemDisk.isSome: fmtBytes(s.systemDisk.get.used.float) & " used"
    else: "No volumes reported"
  )
  ctx.card(rect(sx, y, w, r.h), p, "Storage", caption)
  let rows = min(s.disks.len, int((r.h - 54) / 32))
  for i in 0 ..< rows:
    let disk = s.disks[i]
    let top = y + 51 + i.float32 * 32
    let pct = disk.usedPct
    ctx.pair(
      rect(sx + 18, top, w - 36, 18), p, disk.mount & "  " & disk.fs, fmtPct(pct)
    )
    ctx.box(rect(sx + 18, top + 20, w - 36, 5), p.rule, 2)
    ctx.box(
      rect(sx + 18, top + 20, (w - 36) * v.diskBars[i].valueAt(now) / 100, 5),
      (if pct >= 90: pink elif pct >= 75: amber else: blue),
      2,
    )

protocol DashboardDrawing of ViewDrawingProtocol:
  method draw(v: Charts, ctx: DrawContext) =
    let b = v.bounds()
    if b.w < 700 or b.h < 450:
      return
    let p =
      palette(ctx.appearance.colorToken("button-text-color", color(0, 0, 0)).r > 0.6)
    let lower = max(163'f32, b.h * 0.31)
    let top = b.h - lower - gap
    let side = (b.w - 2 * gap) / 3
    let x = b.w - side
    let mem = top * 0.62
    let now = getMonoTime()
    v.drawCpu(ctx, rect(0, 0, x - gap, top), p, now)
    v.drawMemory(ctx, rect(x, 0, side, mem), p, now)
    v.drawSystem(ctx, rect(x, mem + gap, side, top - mem - gap), p)
    v.drawLower(ctx, rect(0, top + gap, b.w, lower), p, now)

proc newCharts*(info: SystemInfo): Charts =
  result = Charts(info: info)
  result.initViewFields()
  discard result.withProtocol(DashboardDrawing)
  result.accessibilityRole = arImage
  result.redraw = newRedrawAnimation(result, 700.ms)
  result.redraw.cadence = intervalCadence(33.ms)

proc updateMeters(v: Charts, s: Snapshot) =
  let
    now = getMonoTime()
    ease = cubicBezierTiming(initPoint(0.2, 0.8), initPoint(0.2, 1))
    cpuDuration = (if v.animates: 500.ms else: 0.ms)
    barDuration = (if v.animates: 600.ms else: 0.ms)
    ringDuration = (if v.animates: 700.ms else: 0.ms)
  v.userBar.retarget(s.cpu.user.float32, cpuDuration, ease, now)
  v.totalBar.retarget(s.cpu.total.float32, cpuDuration, ease, now)
  v.memoryRing.retarget(s.mem.memPct.float32, ringDuration, ease, now)
  if s.gpus.len > 0 and s.gpus[0].util.isSome:
    v.gpuBar.retarget(s.gpus[0].util.get.float32, barDuration, ease, now)
  else:
    v.gpuBar = FloatTransition()
  v.coreBars.setLen(s.cpu.cores.len)
  for i, load in s.cpu.cores:
    v.coreBars[i].retarget(load.float32, cpuDuration, ease, now)
  v.diskBars.setLen(s.disks.len)
  for i, disk in s.disks:
    if i < v.current.disks.len and v.current.disks[i].mount != disk.mount:
      v.diskBars[i] = FloatTransition()
    v.diskBars[i].retarget(disk.usedPct.float32, barDuration, ease, now)
  if v.animates:
    let app = sharedApplication()
    app.stopAnimation(v.redraw)
    if v.bounds.h > 0:
      app.startAnimation(v.redraw)

proc `animate=`*(v: Charts, enabled: bool) =
  if v.animates == enabled:
    return
  v.animates = enabled
  if not enabled:
    sharedApplication().stopAnimation(v.redraw)
    v.updateMeters(v.current)
    v.needsDisplay = true

proc update*(v: Charts, s: Snapshot, fahrenheit: bool, append = true) =
  if append:
    v.updateMeters(s)
  v.current = s
  v.fahrenheit = fahrenheit
  if append:
    var point = Sample(
      time: s.time,
      user: s.cpu.user.float32,
      total: s.cpu.total.float32,
      memory: s.mem.memPct.float32,
      download: s.net.rxRate.float32,
      upload: s.net.txRate.float32,
    )
    if s.gpus.len > 0:
      point.gpu = s.gpus[0].util
    # System clock adjustments must not reverse the time axis.
    if v.history.len > 0 and point.time <= v.history[^1].time:
      v.history.setLen(0)
    v.history.add point
    while v.history.len > 1 and v.history[0].time < s.time - 60000:
      v.history.delete(0)
  v.accessibilityLabel =
    "CPU " & fmtPct(s.cpu.total) & ", memory " & fmtPct(s.mem.memPct) & ", download " &
    fmtRate(s.net.rxRate)
  v.needsDisplay = true

type Brand = ref object of View
  icon: ImageResource
  subtitle: string

protocol BrandDrawing of ViewDrawingProtocol:
  method draw(v: Brand, ctx: DrawContext) =
    let p =
      palette(ctx.appearance.colorToken("button-text-color", color(0, 0, 0)).r > 0.6)
    discard ctx.addImage(rect(0, 0, 36, 36), v.icon)
    ctx.label(rect(44, 0, v.bounds.w - 44, 19), displayName, p.ink, 16)
    ctx.label(rect(44, 20, v.bounds.w - 44, 15), v.subtitle, p.muted, 11)

proc newBrand*(icon: ImageResource, info: SystemInfo): View =
  result = Brand(icon: icon, subtitle: info.hostname & "  ·  " & info.os)
  initViewFields(result)
  result.accessibilityLabel = displayName & " " & info.hostname
  discard result.withProtocol(BrandDrawing)
