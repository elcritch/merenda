import std/[options, random, times]

import merenda/foundation/mainthreadwork
import merenda/nimkit

import sigils/selectors

import ./board

const GenerationInterval = initDuration(milliseconds = 125)

type LifeView = ref object of View
  board: Board
  generation: int
  status: Label
  lastCell: Option[Cell]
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

func gridFrame(bounds: Rect): tuple[area: Rect, pitch: float32] =
  let
    pitch = min(bounds.w / BoardWidth.float32, bounds.h / BoardHeight.float32)
    width = pitch * BoardWidth.float32
    height = pitch * BoardHeight.float32
  (
    rect(
      bounds.x + (bounds.w - width) / 2,
      bounds.y + (bounds.h - height) / 2,
      width,
      height,
    ),
    pitch,
  )

proc cellAt(view: LifeView, point: Point): Option[Cell] =
  let
    (area, pitch) = gridFrame(view.bounds())
    x = point.x - area.x
    y = point.y - area.y
  if pitch > 0 and x >= 0 and y >= 0 and x < area.w and y < area.h:
    some((min(int(x / pitch), BoardWidth - 1), min(int(y / pitch), BoardHeight - 1)))
  else:
    none(Cell)

protocol LifeDrawing of ViewDrawingProtocol:
  method draw(view: LifeView, context: DrawContext) =
    let (area, pitch) = gridFrame(context.bounds())
    if pitch <= 0:
      return

    let
      background = fill(color(0.06, 0.10, 0.12))
      grid = fill(color(0.14, 0.21, 0.23))
      live = fill(color(0.40, 0.88, 0.63))
      lineWidth = min(1.0'f32, pitch / 4)
    context.addRenderRectangle(context.renderRectFor(area), background)
    for x in 1 ..< BoardWidth:
      let line = rect(area.x + x.float32 * pitch, area.y, lineWidth, area.h)
      context.addRenderRectangle(context.renderRectFor(line), grid)
    for y in 1 ..< BoardHeight:
      let line = rect(area.x, area.y + y.float32 * pitch, area.w, lineWidth)
      context.addRenderRectangle(context.renderRectFor(line), grid)
    for y, row in view.board:
      for x, alive in row:
        if alive:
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
      view.brush = not view.board[y][x]
      view.board[y][x] = view.brush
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
      view.lastCell = none(Cell)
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
    window = newWindow("Conway's Game of Life", frame = rect(140, 140, 768, 588))
    root = newView()
    toolbar = newStackView(laHorizontal)
    play = newButton("Play")
    step = newButton("Step")
    loadGlider = newButton("Glider")
    randomizeBoard = newButton("Randomize")
    clear = newButton("Clear")
    status = newStatusLabel("")
    hint = newStatusLabel("")
    view = LifeView(board: glider(), status: status)
  var rng = initRand()

  initViewFields(view)
  discard view.withProtocol(LifeDrawing)
  discard view.withProtocol(LifeInput)
  view.accessibilityLabel = "Life board"
  window.minSize = initSize(540, 420)

  proc updateControls() =
    let playing = view.cancelTick != nil
    play.title = (if playing: "Pause" else: "Play")
    step.enabled = not playing
    hint.text = (
      if playing: "Pause to edit · Edges wrap"
      else: "Click or drag to edit · Edges wrap"
    )

  proc load(board: Board) =
    view.pause()
    view.lastCell = none(Cell)
    view.board = board
    view.generation = 0
    view.refreshBoard()
    updateControls()

  play.bindAction(
    "lifeTogglePlayback",
    proc() =
      if view.cancelTick == nil:
        view.lastCell = none(Cell)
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
      load(glider()),
  )
  clear.bindAction(
    "lifeClear",
    proc() =
      load(default(Board)),
  )
  randomizeBoard.bindAction(
    "lifeRandomize",
    proc() =
      var board: Board
      for row in board.mitems:
        for cell in row.mitems:
          cell = rng.rand(3) == 0
      load(board),
  )

  toolbar.spacing = 8
  toolbar.alignment = svaFill
  toolbar.distribution = svdFillEqually
  toolbar.addArrangedSubview(play, step, loadGlider, randomizeBoard, clear)
  hint.alignment = taRight
  root.addSubviews(autoNames(toolbar, view, status, hint))

  activateConstraints:
    toolbar[atLeft] == root[atLeft] + 24
    toolbar[atRight] == root[atRight] - 24
    toolbar[atTop] == root[atTop] + 18
    toolbar[atHeight] == 34
    view[atLeft] == toolbar[atLeft]
    view[atRight] == toolbar[atRight]
    view[atTop] == toolbar[atBottom] + 12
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
    for button in [play, step, loadGlider, randomizeBoard, clear]:
      button.target = nil
  app.runWindow(window, root)

when isMainModule:
  runLife()
