import std/[options, random, strutils, times]

import merenda/foundation/mainthreadwork
import merenda/nimkit

import sigils/selectors

import ./simulation/board

const GenerationInterval = initDuration(milliseconds = 125)

type LifeView = ref object of View
  board: Board
  generation: int
  status: Label
  lastCell: Option[CellPosition]
  brush: bool
  cancelTick: proc() {.closure, gcsafe.}

proc refreshBoard(view: LifeView) =
  view.status.text =
    "Generation " & $view.generation & "  ·  Population " & $view.board.population()
  view.needsDisplay = true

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

func gridFrame(board: Board, bounds: Rect): tuple[area: Rect, pitch: float32] =
  let
    pitch = min(bounds.w / board.columns.float32, bounds.h / board.rows.float32)
    width = pitch * board.columns.float32
    height = pitch * board.rows.float32
  (
    rect(
      bounds.x + (bounds.w - width) / 2,
      bounds.y + (bounds.h - height) / 2,
      width,
      height,
    ),
    pitch,
  )

proc cellAt(view: LifeView, point: Point): Option[CellPosition] =
  let
    (area, pitch) = view.board.gridFrame(view.bounds())
    x = point.x - area.x
    y = point.y - area.y
  if pitch > 0 and x >= 0 and y >= 0 and x < area.w and y < area.h:
    some(
      (
        min(int(x / pitch), view.board.columns - 1),
        min(int(y / pitch), view.board.rows - 1),
      )
    )
  else:
    none(CellPosition)

protocol LifeDrawing of ViewDrawingProtocol:
  method draw(view: LifeView, context: DrawContext) =
    let (area, pitch) = view.board.gridFrame(context.bounds())
    if pitch <= 0:
      return

    let
      background = fill(color(0.06, 0.10, 0.12))
      grid = fill(color(0.14, 0.21, 0.23))
      live = fill(color(0.40, 0.88, 0.63))
      lineWidth = min(1.0'f32, pitch / 4)
    context.addRenderRectangle(context.renderRectFor(area), background)
    for x in 1 ..< view.board.columns.int:
      let line = rect(area.x + x.float32 * pitch, area.y, lineWidth, area.h)
      context.addRenderRectangle(context.renderRectFor(line), grid)
    for y in 1 ..< view.board.rows.int:
      let line = rect(area.x, area.y + y.float32 * pitch, area.w, lineWidth)
      context.addRenderRectangle(context.renderRectFor(line), grid)
    for y in 0 ..< view.board.rows.int:
      for x in 0 ..< view.board.columns.int:
        if view.board[x, y]:
          let cell = rect(
            area.x + x.float32 * pitch + lineWidth,
            area.y + y.float32 * pitch + lineWidth,
            pitch - lineWidth,
            pitch - lineWidth,
          )
          context.addRenderRectangle(context.renderRectFor(cell), live)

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

proc runLife() =
  let
    app = sharedApplication()
    window = newWindow("Conway's Game of Life", frame = rect(140, 140, 768, 626))
    root = newView()
    toolbar = newStackView(laHorizontal)
    play = newButton("Play")
    step = newButton("Step")
    loadGlider = newButton("Glider")
    randomizeBoard = newButton("Randomize")
    clear = newButton("Clear")
    sizeRow = newStackView(laHorizontal)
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

  initViewFields(view)
  discard view.withProtocol(LifeDrawing)
  discard view.withProtocol(LifeInput)
  view.accessibilityLabel = "Life board"
  columns.accessibilityLabel = "Columns"
  rows.accessibilityLabel = "Rows"
  window.minSize = initSize(540, 420)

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
    try:
      let
        width = parseInt(columns.stringValue.strip())
        height = parseInt(rows.stringValue.strip())
      if width notin MinBoardSize .. MaxBoardSize or
          height notin MinBoardSize .. MaxBoardSize:
        raise newException(ValueError, "Board size out of range")
      replaceBoard(view.board.resized(BoardSize(width), BoardSize(height)))
      columns.text = $width
      rows.text = $height
      sizeError.text = ""
    except ValueError:
      sizeError.text =
        "Enter whole numbers from " & $MinBoardSize & " to " & $MaxBoardSize & "."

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

  toolbar.spacing = 8
  toolbar.alignment = svaFill
  toolbar.distribution = svdFillEqually
  toolbar.addArrangedSubview(play, step, loadGlider, randomizeBoard, clear)
  sizeRow.spacing = 8
  sizeRow.alignment = svaFill
  sizeRow.addArrangedSubview(
    columnsLabel,
    (columns, svspFillAvailableWidth),
    rowsLabel,
    (rows, svspFillAvailableWidth),
    resize,
  )
  hint.alignment = taRight
  root.addSubviews(autoNames(toolbar, sizeRow, sizeError, view, status, hint))

  activateConstraints:
    toolbar[atLeft] == root[atLeft] + 24
    toolbar[atRight] == root[atRight] - 24
    toolbar[atTop] == root[atTop] + 18
    toolbar[atHeight] == 34
    view[atLeft] == toolbar[atLeft]
    view[atRight] == toolbar[atRight]
    sizeRow[atLeft] == toolbar[atLeft]
    sizeRow[atTop] == toolbar[atBottom] + 8
    sizeRow[atWidth] == 292
    sizeRow[atHeight] == 30
    sizeError[atLeft] == sizeRow[atRight] + 8
    sizeError[atRight] == toolbar[atRight]
    sizeError[atTop] == sizeRow[atTop]
    sizeError[atBottom] == sizeRow[atBottom]
    view[atTop] == sizeRow[atBottom] + 12
    view[atBottom] == status[atTop] - 8
    status[atLeft] == view[atLeft]
    status[atRight] == root[atCenterX]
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
