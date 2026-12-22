## Conway's rules on a board whose opposite edges are connected.

const
  BoardWidth* = 48
  BoardHeight* = 32

type
  Board* = array[BoardHeight, array[BoardWidth, bool]]
  Cell* = tuple[x, y: int]

func paintLine*(board: var Board, start, finish: Cell, live: bool) =
  ## Fill the cells between two in-bounds pointer samples.
  let steps = max(abs(finish.x - start.x), abs(finish.y - start.y))
  board[start.y][start.x] = live
  for i in 1 .. steps:
    let
      remaining = steps - i
      x = (start.x * remaining + finish.x * i + steps div 2) div steps
      y = (start.y * remaining + finish.y * i + steps div 2) div steps
    board[y][x] = live

func nextGeneration*(board: Board): Board =
  for y in 0 ..< BoardHeight:
    for x in 0 ..< BoardWidth:
      var neighbors = 0
      for dy in -1 .. 1:
        for dx in -1 .. 1:
          if dx != 0 or dy != 0:
            let
              column = (x + dx + BoardWidth) mod BoardWidth
              row = (y + dy + BoardHeight) mod BoardHeight
            neighbors += ord(board[row][column])
      result[y][x] = neighbors == 3 or (board[y][x] and neighbors == 2)

func population*(board: Board): int =
  for row in board:
    for live in row:
      result += ord(live)

func glider*(): Board =
  let
    x = BoardWidth div 2 - 1
    y = BoardHeight div 2 - 1
  for (dx, dy) in [(1, 0), (2, 1), (0, 2), (1, 2), (2, 2)]:
    result[y + dy][x + dx] = true
