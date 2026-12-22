import std/unittest

import ../../apps/life/board

suite "Conway's Game of Life":
  test "a drag fills skipped cells and retracing it can erase the stroke":
    var board, expected: Board
    for (x, y) in [(1, 1), (2, 2), (3, 2), (4, 3), (5, 3)]:
      expected[y][x] = true

    board.paintLine((1, 1), (5, 3), true)
    check board == expected

    board.paintLine((5, 3), (1, 1), false)
    check board == default(Board)

  test "a blinker alternates between horizontal and vertical generations":
    var horizontal, vertical: Board
    for i in 2 .. 4:
      horizontal[3][i] = true
      vertical[i][3] = true

    check horizontal.nextGeneration() == vertical
    check vertical.nextGeneration() == horizontal

  test "a block across all four corners stays alive":
    var board: Board
    board[0][0] = true
    board[0][BoardWidth - 1] = true
    board[BoardHeight - 1][0] = true
    board[BoardHeight - 1][BoardWidth - 1] = true

    check board.nextGeneration() == board

  test "a glider moves one cell diagonally in four generations":
    let start = glider()
    var board = start
    for i in 1 .. 4:
      board = board.nextGeneration()

    var shifted: Board
    for y in 0 ..< BoardHeight - 1:
      for x in 0 ..< BoardWidth - 1:
        shifted[y + 1][x + 1] = start[y][x]
    check start.population() == 5
    check board == shifted
