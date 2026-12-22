import std/[math, monotimes, options, random, strutils, times]

import merenda/foundation/mainthreadwork
import merenda/nimkit

import sigils/selectors

import ./simulation/[board, radiation]

const
  GenerationInterval = initDuration(milliseconds = 125)
  DefaultRayRate = 1.5'f32
  DefaultInteractions = RayInteractions(2)
  DefaultRaySpeed = 100
  BoardBackground = color(0.06, 0.10, 0.12)
  LiveCellColor = color(0.40, 0.88, 0.63)

type LifeView = ref object of CanvasView
  board: Board
  generation: int
  status: Label
  lastCell: Option[CellPosition]
  brush: bool
  cancelTick: proc() {.closure, gcsafe.}
  cosmicRays: bool
  rayRate: float32
  rayInteractions: RayInteractions
  raySpeed: Positive
  rayFalloff: float32
  rays: seq[Ray]
  rng: Rand
  nextRay: MonoTime

func snap(value, scale: float32): float32 =
  round(value * scale) / scale

proc gridFrame(view: LifeView): tuple[area: Rect, scale: float32] =
  let
    bounds = view.bounds()
    board = view.board
    owner = view.window()
    scale = (if owner of Window: Window(owner).uiScale() else: 1.0'f32)
    pitch = min(bounds.w / board.columns.float32, bounds.h / board.rows.float32)
    width = pitch * board.columns.float32
    height = pitch * board.rows.float32
    x = bounds.x + (bounds.w - width) / 2
    y = bounds.y + (bounds.h - height) / 2
    left = snap(x, scale)
    top = snap(y, scale)
  (rect(left, top, snap(x + width, scale) - left, snap(y + height, scale) - top), scale)

proc cellAt(view: LifeView, point: Point): Option[CellPosition] =
  let
    (area, _) = view.gridFrame()
    x = point.x - area.x
    y = point.y - area.y
  if x >= 0 and y >= 0 and x < area.w and y < area.h:
    some(
      (
        min(int(x * view.board.columns.float32 / area.w), view.board.columns - 1),
        min(int(y * view.board.rows.float32 / area.h), view.board.rows - 1),
      )
    )
  else:
    none(CellPosition)

func cellEdges(origin, extent: float32, count: int, scale: float32): seq[float32] =
  result = newSeq[float32](count + 1)
  for i in 0 .. count:
    result[i] = snap(origin + i.float32 * extent / count.float32, scale)

proc drawBoard(view: LifeView) =
  let
    context = view.getContext2D()
    (area, scale) = view.gridFrame()
    columns = view.board.columns.int
    rows = view.board.rows.int
    cellWidth = area.w / columns.float32
    cellHeight = area.h / rows.float32
  context.clear()
  if cellWidth <= 0 or cellHeight <= 0:
    return

  let
    xEdges = cellEdges(area.x, area.w, columns, scale)
    yEdges = cellEdges(area.y, area.h, rows, scale)
    showGrid = min(cellWidth, cellHeight) >= 3
    lineWidth = (if showGrid: max(1.0'f32, round(scale)) / scale else: 0.0'f32)
  context.fillStyle = BoardBackground
  context.fillRect(area.x, area.y, area.w, area.h)
  if showGrid:
    var lines = newSeqOfCap[Rect](columns + rows - 2)
    for x in 1 ..< columns:
      lines.add rect(xEdges[x], area.y, lineWidth, area.h)
    for y in 1 ..< rows:
      lines.add rect(area.x, yEdges[y], area.w, lineWidth)
    context.fillStyle = color(0.14, 0.21, 0.23)
    context.fillRects(lines)

  var liveRects: seq[Rect]
  for y in 0 ..< rows:
    let top = yEdges[y] + lineWidth
    let height = yEdges[y + 1] - top
    if height <= 0:
      continue
    var x = 0
    while x < columns:
      if not view.board[x, y]:
        inc x
        continue
      let left = xEdges[x] + lineWidth
      inc x
      if not showGrid:
        while x < columns and view.board[x, y]:
          inc x
      let width = xEdges[x] - left
      if width > 0:
        liveRects.add rect(left, top, width, height)
  context.fillStyle = LiveCellColor
  context.fillRects(liveRects)

protocol LifeLayout of ViewLayoutProtocol:
  method layoutSubviews(view: LifeView) =
    view.drawBoard()

proc refreshBoard(view: LifeView) =
  view.status.text =
    "Generation " & $view.generation & "  ·  Population " & $view.board.population()
  view.drawBoard()

proc scheduleRay(view: LifeView, now: MonoTime) =
  let milliseconds = round(float32(view.rng.rand(0.6 .. 1.4)) * 1000 / view.rayRate)
  view.nextRay = now + initDuration(milliseconds = milliseconds.int)

proc advance(view: LifeView) =
  view.board = view.board.nextGeneration()
  inc view.generation
  if view.cosmicRays:
    if view.cancelTick != nil:
      let now = getMonoTime()
      # Limit catch-up to one tick after the event loop stalls.
      view.nextRay = max(view.nextRay, now - GenerationInterval)
      while now >= view.nextRay:
        view.rays.add view.board.launchRay(view.rng, view.rayInteractions)
        view.scheduleRay(view.nextRay)
    for i in countdown(view.rays.high, 0):
      if view.rays[i].advance(view.board, view.raySpeed, view.rng, view.rayFalloff):
        view.rays.delete(i)
  view.refreshBoard()

proc scheduleTick(view: LifeView) =
  view.cancelTick = scheduleMainThreadTimer(
    GenerationInterval,
    proc() =
      view.advance()
      view.scheduleTick(),
  )

proc pause(view: LifeView) =
  if view.cancelTick != nil:
    view.cancelTick()
    view.cancelTick = nil

protocol LifeInput of ResponderEventProtocol:
  method mouseDown(view: LifeView, event: MouseEvent): bool =
    if event.button != mbPrimary:
      return false
    view.lastCell = view.cellAt(event.location)
    if view.lastCell.isSome:
      let (x, y) = view.lastCell.get()
      view.brush = not view.board[x, y]
      view.board[x, y] = view.brush
      view.refreshBoard()
      return true

  method mouseDragged(view: LifeView, event: MouseEvent): bool =
    if view.lastCell.isNone:
      return false
    let hit = view.cellAt(event.location)
    if hit.isSome and hit != view.lastCell:
      view.board.paintLine(view.lastCell.get(), hit.get(), view.brush)
      view.lastCell = hit
      view.refreshBoard()
    true

  method mouseUp(view: LifeView, event: MouseEvent): bool =
    if event.button == mbPrimary and view.lastCell.isSome:
      view.lastCell = none(CellPosition)
      return true

proc bindAction(control: Control, name: string, handler: proc() {.closure.}) =
  let action = actionSelector(name)
  control.target = newActionTarget(
    action,
    proc(sender: DynamicAgent) =
      handler(),
  )
  control.action = action

func dimension(text: string): int =
  try:
    result = parseInt(text.strip())
  except ValueError:
    discard

proc runLife() =
  let
    app = sharedApplication()
    window = newWindow("Conway's Game of Life", frame = rect(140, 140, 940, 575))
    root = newView()
    buttons = newStackView(laVertical)
    play = newButton("Play")
    step = newButton("Step")
    loadGlider = newButton("Glider")
    randomizeBoard = newButton("Randomize")
    clear = newButton("Clear")
    sizeForm = newFormView()
    rayHeader = newButton("▾ Cosmic rays")
    rayBox = newBox()
    rayForm = newFormView()
    columnsLabel = newStatusLabel("Columns")
    rowsLabel = newStatusLabel("Rows")
    columns = newTextField($DefaultColumns)
    rows = newTextField($DefaultRows)
    rayLabel = newStatusLabel("Enabled")
    cosmicSwitch = newSwitchButton()
    occurrence = newSlider(0.5, 6, DefaultRayRate)
    occurrenceLabel = newStatusLabel("")
    interaction =
      newSlider(1, RayInteractions.high.float32, DefaultInteractions.float32)
    interactionLabel = newStatusLabel("")
    speed = newSlider(10, 250, DefaultRaySpeed)
    speedLabel = newStatusLabel("")
    falloff = newSlider(0, 100, DefaultFalloff * 100)
    falloffLabel = newStatusLabel("")
    sizeError = newStatusLabel("")
    status = newStatusLabel("")
    hint = newStatusLabel("Click or drag to edit · Edges wrap")
    view = LifeView(
      board: glider(),
      status: status,
      rng: initRand(),
      rayRate: DefaultRayRate,
      rayInteractions: DefaultInteractions,
      raySpeed: DefaultRaySpeed,
      rayFalloff: DefaultFalloff,
    )

  view.initCanvasViewFields()
  view.backgroundColor = color(0, 0, 0, 0)
  discard view.withProtocol(LifeLayout)
  discard view.withProtocol(LifeInput)
  view.accessibilityLabel = "Life board"
  columns.accessibilityLabel = "Columns"
  rows.accessibilityLabel = "Rows"
  cosmicSwitch.accessibilityLabel = "Cosmic rays"
  occurrence.accessibilityLabel = "Occurrence (rays per second)"
  interaction.accessibilityLabel = "Interaction (direct hits per ray)"
  speed.accessibilityLabel = "Travel (cells per generation)"
  falloff.accessibilityLabel = "Falloff (percent of the previous ring's probability)"
  window.minSize = initSize(680, 560)

  proc updateControls() =
    let playing = view.cancelTick != nil
    play.title = (if playing: "Pause" else: "Play")
    step.enabled = not playing

  proc replaceBoard(board: sink Board) =
    view.lastCell = none(CellPosition)
    view.rays.setLen(0)
    view.board = move board
    view.refreshBoard()

  proc load(board: sink Board) =
    view.pause()
    view.generation = 0
    replaceBoard(move board)
    updateControls()

  proc resizeBoard() =
    let
      width = columns.stringValue.dimension()
      height = rows.stringValue.dimension()
    if width notin MinBoardSize .. MaxColumns:
      sizeError.text = "Columns must be " & $MinBoardSize & "–" & $MaxColumns & "."
      return
    if height notin MinBoardSize .. MaxRows:
      sizeError.text = "Rows must be " & $MinBoardSize & "–" & $MaxRows & "."
      return
    if width != view.board.columns or height != view.board.rows:
      replaceBoard(view.board.resized(BoardColumns(width), BoardRows(height)))
    columns.text = $width
    rows.text = $height
    sizeError.text = ""

  play.bindAction(
    "lifeTogglePlayback",
    proc() =
      if view.cancelTick == nil:
        view.scheduleRay(getMonoTime())
        view.scheduleTick()
      else:
        view.pause()
      updateControls(),
  )
  step.bindAction(
    "lifeStep",
    proc() =
      view.advance(),
  )
  loadGlider.bindAction(
    "lifeGlider",
    proc() =
      load(glider(view.board.columns, view.board.rows)),
  )
  clear.bindAction(
    "lifeClear",
    proc() =
      load(initBoard(view.board.columns, view.board.rows)),
  )
  randomizeBoard.bindAction(
    "lifeRandomize",
    proc() =
      var board = initBoard(view.board.columns, view.board.rows)
      for y in 0 ..< board.rows.int:
        for x in 0 ..< board.columns.int:
          board[x, y] = view.rng.rand(3) == 0
      load(move board),
  )
  columns.textFieldCell().sendsActionOnEndEditing = true
  rows.textFieldCell().sendsActionOnEndEditing = true
  columns.bindAction("lifeCommitColumns", resizeBoard)
  rows.bindAction("lifeCommitRows", resizeBoard)
  cosmicSwitch.bindAction(
    "lifeCosmicRays",
    proc() =
      view.cosmicRays = cosmicSwitch.state == bsOn
      if not view.cosmicRays:
        view.rays.setLen(0)
      view.scheduleRay(getMonoTime()),
  )
  proc updateRayLabels() =
    occurrenceLabel.text = "Rays/sec " & formatFloat(view.rayRate, ffDecimal, 1)
    interactionLabel.text = "Hits/ray " & $view.rayInteractions
    speedLabel.text = "Travel " & $view.raySpeed
    falloffLabel.text = "Falloff " & $int(round(view.rayFalloff * 100)) & "%"

  occurrence.bindAction(
    "lifeRayOccurrence",
    proc() =
      let rate = round(occurrence.value * 2) / 2
      occurrence.value = rate
      if rate != view.rayRate:
        view.rayRate = rate
        view.scheduleRay(getMonoTime())
        updateRayLabels()
    ,
  )
  interaction.bindAction(
    "lifeRayInteraction",
    proc() =
      view.rayInteractions = RayInteractions(round(interaction.value).int)
      interaction.value = view.rayInteractions.float32
      updateRayLabels(),
  )
  speed.bindAction(
    "lifeRaySpeed",
    proc() =
      view.raySpeed = Positive(round(speed.value / 10).int * 10)
      speed.value = view.raySpeed.float32
      updateRayLabels(),
  )
  rayHeader.bindAction(
    "lifeRayPanel",
    proc() =
      rayBox.hidden = not rayBox.hidden
      rayHeader.title = (if rayBox.hidden: "▸ Cosmic rays" else: "▾ Cosmic rays"),
  )
  falloff.bindAction(
    "lifeRayFalloff",
    proc() =
      let percent = round(falloff.value / 5) * 5
      falloff.value = percent
      view.rayFalloff = percent / 100
      updateRayLabels(),
  )
  updateRayLabels()

  buttons.spacing = 6
  buttons.alignment = svaFill
  buttons.distribution = svdFillEqually
  buttons.addArrangedSubview(play, step, loadGlider, randomizeBoard, clear)
  sizeForm.labelAlignment = flaLeading
  sizeForm.addRow(columnsLabel, columns)
  sizeForm.addRow(rowsLabel, rows)
  rayForm.labelAlignment = flaLeading
  rayForm.addRow(rayLabel, cosmicSwitch)
  rayForm.addRow(occurrenceLabel, occurrence)
  rayForm.addRow(interactionLabel, interaction)
  rayForm.addRow(speedLabel, speed)
  rayForm.addRow(falloffLabel, falloff)
  rayBox.contentView = rayForm
  hint.alignment = taRight
  root.addSubviews(
    autoNames(buttons, sizeForm, sizeError, rayHeader, rayBox, view, status, hint)
  )

  activateConstraints:
    buttons[atLeft] == root[atLeft] + 20
    buttons[atTop] == root[atTop] + 20
    buttons[atWidth] == 168
    buttons[atHeight] == 184
    sizeForm[atLeft] == buttons[atLeft]
    sizeForm[atRight] == buttons[atRight]
    sizeForm[atTop] == buttons[atBottom] + 20
    sizeForm[atHeight] == 68
    sizeError[atLeft] == sizeForm[atLeft]
    sizeError[atRight] == sizeForm[atRight]
    sizeError[atTop] == sizeForm[atBottom] + 4
    sizeError[atHeight] == 26
    rayHeader[atLeft] == buttons[atLeft]
    rayHeader[atRight] == buttons[atRight]
    rayHeader[atTop] == sizeError[atBottom] + 8
    rayHeader[atHeight] == 32
    rayBox[atLeft] == rayHeader[atLeft]
    rayBox[atRight] == rayHeader[atRight]
    rayBox[atTop] == rayHeader[atBottom] + 6
    rayBox[atHeight] == 176
    view[atLeft] == buttons[atRight] + 20
    view[atRight] == root[atRight] - 20
    view[atTop] == buttons[atTop]
    view[atBottom] == status[atTop] - 8
    status[atLeft] == view[atLeft]
    status[atRight] == view[atCenterX]
    status[atHeight] == 26
    status[atBottom] == root[atBottom] - 10
    hint[atLeft] == status[atRight]
    hint[atRight] == view[atRight]
    hint[atTop] == status[atTop]
    hint[atBottom] == status[atBottom]

  view.refreshBoard()
  updateControls()
  defer:
    view.pause()
    for control in [
      Control(play), step, loadGlider, randomizeBoard, clear, columns, rows,
      cosmicSwitch, occurrence, interaction, speed, falloff, rayHeader,
    ]:
      control.target = nil
  app.runWindow(window, root)

when isMainModule:
  runLife()
