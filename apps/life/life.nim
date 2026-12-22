import std/[math, options, random, strutils, times]

from figdraw import newImage

import merenda/foundation/mainthreadwork
import merenda/nimkit

import sigils/selectors

import ./simulation/board

const
  GenerationInterval = initDuration(milliseconds = 125)
  MaxVectorCells = 8192
  BoardBackground = color(0.06, 0.10, 0.12)
  LiveCellColor = color(0.40, 0.88, 0.63)

type LifeView = ref object of CanvasView
  board: Board
  generation: int
  status: Label
  lastCell: Option[CellPosition]
  brush: bool
  cancelTick: proc() {.closure, gcsafe.}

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

  if min(cellWidth, cellHeight) < 3 or columns * rows > MaxVectorCells:
    # Sample cells at backing-pixel centers before handing the image to the canvas.
    let
      width = int(round(area.w * scale))
      height = int(round(area.h * scale))
      pixels = newImage(width, height)
      live = LiveCellColor.rgbx()
      dead = BoardBackground.rgbx()
    var columnAt = newSeq[int](width)
    for x in 0 ..< width:
      columnAt[x] = ((2 * x + 1) * columns) div (2 * width)
    for y in 0 ..< height:
      let row = ((2 * y + 1) * rows) div (2 * height)
      for x, column in columnAt:
        pixels.data[y * width + x] = (if view.board[column, row]: live else: dead)
    context.drawImage(
      newImageResourceFromPixels(pixels), area.x, area.y, area.w, area.h
    )
    return

  let lineWidth = max(1.0'f32, round(scale)) / scale
  context.fillStyle = BoardBackground
  context.fillRect(area.x, area.y, area.w, area.h)
  context.fillStyle = color(0.14, 0.21, 0.23)
  for x in 1 ..< columns:
    let left = snap(area.x + x.float32 * cellWidth, scale)
    context.fillRect(left, area.y, lineWidth, area.h)
  for y in 1 ..< rows:
    let top = snap(area.y + y.float32 * cellHeight, scale)
    context.fillRect(area.x, top, area.w, lineWidth)
  context.fillStyle = LiveCellColor
  for y in 0 ..< rows:
    let
      top = snap(area.y + y.float32 * cellHeight, scale) + lineWidth
      bottom = snap(area.y + (y + 1).float32 * cellHeight, scale)
    for x in 0 ..< columns:
      if view.board[x, y]:
        let
          left = snap(area.x + x.float32 * cellWidth, scale) + lineWidth
          right = snap(area.x + (x + 1).float32 * cellWidth, scale)
        context.fillRect(left, top, right - left, bottom - top)

protocol LifeLayout of ViewLayoutProtocol:
  method layoutSubviews(view: LifeView) =
    view.drawBoard()

proc refreshBoard(view: LifeView) =
  view.status.text =
    "Generation " & $view.generation & "  ·  Population " & $view.board.population()
  view.drawBoard()

proc advance(view: LifeView) =
  view.board = view.board.nextGeneration()
  inc view.generation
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
    if event.button != mbPrimary or view.cancelTick != nil:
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

proc bindAction(button: Button, name: string, handler: proc() {.closure.}) =
  let action = actionSelector(name)
  button.target = newActionTarget(
    action,
    proc(sender: DynamicAgent) =
      handler(),
  )
  button.action = action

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
    columnsLabel = newStatusLabel("Columns")
    rowsLabel = newStatusLabel("Rows")
    columns = newTextField($DefaultColumns)
    rows = newTextField($DefaultRows)
    resize = newButton("Resize")
    sizeError = newStatusLabel("")
    status = newStatusLabel("")
    hint = newStatusLabel("")
    view = LifeView(board: glider(), status: status)
  var rng = initRand()

  view.initCanvasViewFields()
  view.backgroundColor = color(0, 0, 0, 0)
  discard view.withProtocol(LifeLayout)
  discard view.withProtocol(LifeInput)
  view.accessibilityLabel = "Life board"
  columns.accessibilityLabel = "Columns"
  rows.accessibilityLabel = "Rows"
  window.minSize = initSize(680, 420)

  proc updateControls() =
    let playing = view.cancelTick != nil
    play.title = (if playing: "Pause" else: "Play")
    step.enabled = not playing
    hint.text = (
      if playing: "Pause to edit · Edges wrap"
      else: "Click or drag to edit · Edges wrap"
    )

  proc replaceBoard(board: sink Board) =
    view.pause()
    view.lastCell = none(CellPosition)
    view.board = move board
    view.refreshBoard()
    updateControls()

  proc load(board: sink Board) =
    view.generation = 0
    replaceBoard(move board)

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
    replaceBoard(view.board.resized(BoardColumns(width), BoardRows(height)))
    columns.text = $width
    rows.text = $height
    sizeError.text = ""

  play.bindAction(
    "lifeTogglePlayback",
    proc() =
      if view.cancelTick == nil:
        view.lastCell = none(CellPosition)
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
          board[x, y] = rng.rand(3) == 0
      load(move board),
  )
  resize.bindAction("lifeResize", resizeBoard)

  buttons.spacing = 6
  buttons.alignment = svaFill
  buttons.distribution = svdFillEqually
  buttons.addArrangedSubview(play, step, loadGlider, randomizeBoard, clear)
  sizeForm.labelAlignment = flaLeading
  sizeForm.addRow(columnsLabel, columns)
  sizeForm.addRow(rowsLabel, rows)
  hint.alignment = taRight
  root.addSubviews(autoNames(buttons, sizeForm, resize, sizeError, view, status, hint))

  activateConstraints:
    buttons[atLeft] == root[atLeft] + 20
    buttons[atTop] == root[atTop] + 20
    buttons[atWidth] == 168
    buttons[atHeight] == 184
    sizeForm[atLeft] == buttons[atLeft]
    sizeForm[atRight] == buttons[atRight]
    sizeForm[atTop] == buttons[atBottom] + 20
    sizeForm[atHeight] == 68
    resize[atLeft] == buttons[atLeft]
    resize[atRight] == buttons[atRight]
    resize[atTop] == sizeForm[atBottom] + 6
    resize[atHeight] == 32
    sizeError[atLeft] == resize[atLeft]
    sizeError[atRight] == resize[atRight]
    sizeError[atTop] == resize[atBottom] + 4
    sizeError[atHeight] == 26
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
    for button in [play, step, loadGlider, randomizeBoard, clear, resize]:
      button.target = nil
  app.runWindow(window, root)

when isMainModule:
  runLife()
