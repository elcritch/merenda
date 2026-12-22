## Conway's rules on a board whose opposite edges are connected.

const
  DefaultColumns* = 48
  DefaultRows* = 32
  MinBoardSize* = 8
  MaxColumns* = 1024
  MaxRows* = 1024

type
  BoardColumns* = range[MinBoardSize .. MaxColumns]
  BoardRows* = range[MinBoardSize .. MaxRows]
  Board* = object
    columns: BoardColumns
    rows: BoardRows
    cells: seq[bool]

  CellPosition* = tuple[x, y: int]

func initBoard*(
    columns: BoardColumns = DefaultColumns, rows: BoardRows = DefaultRows
): Board =
  Board(columns: columns, rows: rows, cells: newSeq[bool](columns.int * rows.int))

func columns*(board: Board): BoardColumns =
  board.columns
func rows*(board: Board): BoardRows =
  board.rows

func `[]`*(board: Board, x, y: int): bool =
  board.cells[y * board.columns + x]

func `[]=`*(board: var Board, x, y: int, live: bool) =
  board.cells[y * board.columns + x] = live

func resized*(board: Board, columns: BoardColumns, rows: BoardRows): Board =
  result = initBoard(columns, rows)
  for y in 0 ..< min(board.rows, rows):
    for x in 0 ..< min(board.columns, columns):
      result[x, y] = board[x, y]

func paintLine*(board: var Board, start, finish: CellPosition, live: bool) =
  ## Fill the cells between two in-bounds pointer samples.
  let steps = max(abs(finish.x - start.x), abs(finish.y - start.y))
  board[start.x, start.y] = live
  for i in 1 .. steps:
    let
      remaining = steps - i
      x = (start.x * remaining + finish.x * i + steps div 2) div steps
      y = (start.y * remaining + finish.y * i + steps div 2) div steps
    board[x, y] = live

func nextGeneration*(board: Board): Board =
  result = initBoard(board.columns, board.rows)
  let (columns, rows) = (board.columns.int, board.rows.int)
  for y in 0 ..< rows:
    for x in 0 ..< columns:
      var neighbors = 0
      for dy in -1 .. 1:
        for dx in -1 .. 1:
          if dx != 0 or dy != 0:
            let
              column = (x + dx + columns) mod columns
              row = (y + dy + rows) mod rows
            neighbors += ord(board[column, row])
      result[x, y] = neighbors == 3 or (board[x, y] and neighbors == 2)

func population*(board: Board): int =
  for live in board.cells:
    result += ord(live)

func glider*(
    columns: BoardColumns = DefaultColumns, rows: BoardRows = DefaultRows
): Board =
  result = initBoard(columns, rows)
  let
    x = columns.int div 2 - 1
    y = rows.int div 2 - 1
  for (dx, dy) in [(1, 0), (2, 1), (0, 2), (1, 2), (2, 2)]:
    result[x + dx, y + dy] = true
