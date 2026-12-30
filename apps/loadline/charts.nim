import std/[strutils, sequtils]
import loadline/[sysinfo, traytext]
import merenda/nimkit

const HistoryLength = 90

type
  Metric = enum
    cpu
    cores
    memory
    gpu
    network
    storage

  Chart = ref object of CanvasView
    metric: Metric
    title, detail: Label
    values: seq[tuple[primary, secondary: float]]

  Charts* = array[Metric, Chart]

const accents: array[Metric, Color] = [
  color(0.13, 0.54, 0.95),
  color(0.10, 0.69, 0.61),
  color(0.62, 0.4, 0.94),
  color(0.93, 0.42, 0.60),
  color(0.1, 0.68, 0.46),
  color(0.95, 0.61, 0.20),
]

proc draw(chart: Chart) =
  let
    ctx = chart.getContext2D()
    box = chart.bounds()
    width = box.w
    height = box.h
    bars = chart.metric in {cores, storage}
  ctx.clear()
  if width <= 0 or height <= 0:
    return
  ctx.fillStyle = color(0.45, 0.53, 0.65, 0.10)
  ctx.fillRect(0, 0, width, height)
  if not bars:
    ctx.fillStyle = color(0.45, 0.53, 0.65, 0.18)
    for i in 1 .. 3:
      ctx.fillRect(0, height * i.float32 / 4, width, 1)
  if chart.values.len == 0:
    return
  var peak = 100.0
  if chart.metric == network:
    peak = 1
    for v in chart.values:
      peak = max(peak, v.primary + v.secondary)
  let count = (if bars: chart.values.len else: HistoryLength)
  let step = (if chart.metric == storage: height else: width) / count.float32
  for i, v in chart.values:
    let x = (count - chart.values.len + i).float32 * step
    let h = height * clamp(v.primary / peak, 0.0, 1.0).float32
    let h2 = height * clamp(v.secondary / peak, 0.0, 1.0).float32
    let w = (if bars: max(1'f32, step - 2) else: step)
    ctx.fillStyle = accents[chart.metric]
    if chart.metric == storage:
      if v.primary >= 90:
        ctx.fillStyle = color(0.92, 0.25, 0.22)
      elif v.primary < 75:
        ctx.fillStyle = accents[cpu]
      let thickness = max(1.0'f32, min(10.0'f32, step - 2))
      let y = x + (step - thickness) / 2
      ctx.fillRect(0, y, width * float32(v.primary / 100), thickness)
      continue
    if h > 0:
      ctx.fillRect(x, height - h, w, h)
    if h2 > 0:
      ctx.fillStyle = color(0.97, 0.60, 0.18)
      ctx.fillRect(x, height - h - h2, w, h2)

protocol ChartLayout of ViewLayoutProtocol:
  method layoutSubviews(chart: Chart) =
    chart.draw()

proc build*(charts: var Charts): StackView =
  result = newStackView(laVertical)
  result.spacing = 14
  result.alignment = svaFill
  result.distribution = svdFillEqually
  var row: StackView
  for m in Metric:
    if m.ord mod 3 == 0:
      row = newStackView(laHorizontal)
      row.spacing = 22
      row.alignment = svaFill
      row.distribution = svdFillEqually
      result.addArrangedSubview(row)
    let
      panel = newView()
      title = newLabel("")
      detail = newStatusLabel("")
      chart = Chart(metric: m, title: title, detail: detail)
    chart.initCanvasViewFields()
    chart.backgroundColor = color(0, 0, 0, 0)
    discard chart.withProtocol(ChartLayout)
    charts[m] = chart
    panel.addSubviews(autoNames(title, chart, detail))
    row.addArrangedSubview(panel)
    activateConstraints:
      title[atTop] == panel[atTop]
      title[atHeight] == 24
      title[atLeft] == panel[atLeft]
      title[atRight] == panel[atRight]
      chart[atTop] == title[atBottom] + 4
      chart[atBottom] == detail[atTop] - 4
      chart[atLeft] == panel[atLeft]
      chart[atRight] == panel[atRight]
      detail[atBottom] == panel[atBottom]
      detail[atHeight] == 20
      detail[atLeft] == panel[atLeft]
      detail[atRight] == panel[atRight]

proc push(chart: Chart, a: float, b = 0.0) =
  if chart.values.len == HistoryLength:
    chart.values.delete(0)
  chart.values.add (a, b)

proc update*(charts: Charts, s: Snapshot, fahrenheit: bool, append = true) =
  let c = s.cpu
  let m = s.mem
  let n = s.net
  charts[cpu].title.text =
    "CPU   " & fmtPct(c.total) &
    (if c.temp.isSome: "    " & fmtTemp(c.temp.get, fahrenheit) else: "") &
    (if c.freqAvg.isSome: "    " & fmtFreq(c.freqAvg.get) else: "")
  charts[cpu].detail.text =
    "User " & fmtPct(c.user) & "    System " & fmtPct(c.system) & "    Idle " &
    fmtPct(c.idle)
  if append:
    charts[cpu].push(c.user, c.system)
  charts[cores].title.text = $c.cores.len & " logical cores"
  charts[cores].detail.text =
    c.groups.mapIt(it.name & " " & fmtPct(it.load)).join("    ")
  charts[cores].values.setLen(0)
  for v in c.cores:
    charts[cores].values.add (v, 0.0)
  charts[memory].title.text = "Memory   " & fmtPct(m.memPct)
  charts[memory].detail.text =
    fmtBytes(m.used.float) & " of " & fmtBytes(m.total.float) & "    Swap " &
    fmtBytes(m.swapUsed.float)
  if append:
    charts[memory].push(m.memPct)
  charts[network].title.text = "Network"
  charts[network].detail.text =
    "Down " & fmtRate(n.rxRate) & "    Up " & fmtRate(n.txRate)
  if append:
    charts[network].push(n.rxRate, n.txRate)
  charts[storage].title.text = "Storage"
  charts[storage].values.setLen(0)
  for d in s.disks:
    charts[storage].values.add (d.usedPct, 0.0)
  if s.systemDisk.isSome:
    let d = s.systemDisk.get
    charts[storage].title.text = "Storage   " & d.mount & "   " & fmtPct(d.usedPct)
    charts[storage].detail.text =
      fmtBytes(d.free.float) & " free of " & fmtBytes(d.total.float)
  else:
    charts[storage].detail.text = "No volumes reported"
  charts[gpu].title.text = "GPU   —"
  charts[gpu].detail.text = "No GPU reported"
  if s.gpus.len > 0:
    let g = s.gpus[0]
    charts[gpu].title.text =
      "GPU   " & (if g.util.isSome: fmtPct(g.util.get) else: "—") &
      (if g.temp.isSome: "    " & fmtTemp(g.temp.get, fahrenheit) else: "")
    charts[gpu].detail.text =
      g.name & (if g.memUsed.isSome: "    " & fmtBytes(g.memUsed.get.float)
      else: "")
    if append:
      charts[gpu].push(g.util.get(0.0))
  for chart in charts:
    chart.accessibilityLabel = chart.title.text & " " & chart.detail.text
    chart.draw()
