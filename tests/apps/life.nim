import std/[random, unittest]

import ../../apps/life/simulation/[board, radiation]

suite "Conway's Game of Life":
  test "a cosmic ray flips the selected number of distinct cells along its track":
    var rng = initRand(42)
    for hits in RayInteractions.low .. RayInteractions.high:
      var board = initBoard(MinBoardSize, MinBoardSize)
      var ray = board.launchRay(rng, hits)
      let (start, finish) = (ray.start, ray.finish)
      check ray.advance(board, MinBoardSize)
      check (start.x == 0 and finish.x == board.columns - 1) or
        (start.y == 0 and finish.y == board.rows - 1)
      check board.population() == hits.int
      for y in 0 ..< board.rows.int:
        for x in 0 ..< board.columns.int:
          if board[x, y]:
            let dx = finish.x - start.x
            let dy = finish.y - start.y
            check 2 * abs((x - start.x) * dy - (y - start.y) * dx) <=
              max(abs(dx), abs(dy))

  test "a ray flips its cells as it travels over multiple generations":
    var rng = initRand(13)
    var board = initBoard(MinBoardSize, MinBoardSize)
    var ray = board.launchRay(rng, RayInteractions.high)
    check not ray.advance(board, 2)
    check board.population() == 2
    check not ray.advance(board, 3)
    check board.population() == 5
    check ray.advance(board, 3)
    check board.population() == 8

  test "a drag fills skipped cells and retracing it can erase the stroke":
    var board = initBoard()
    var expected = initBoard()
    for (x, y) in [(1, 1), (2, 2), (3, 2), (4, 3), (5, 3)]:
      expected[x, y] = true

    board.paintLine((1, 1), (5, 3), true)
    check board == expected

    board.paintLine((5, 3), (1, 1), false)
    check board == initBoard()

  test "a blinker alternates between horizontal and vertical generations":
    var horizontal = initBoard()
    var vertical = initBoard()
    for i in 2 .. 4:
      horizontal[i, 3] = true
      vertical[3, i] = true

    check horizontal.nextGeneration() == vertical
    check vertical.nextGeneration() == horizontal

  test "a block across all four corners stays alive at the maximum board size":
    var board = initBoard(MaxColumns, MaxRows)
    board[0, 0] = true
    board[board.columns - 1, 0] = true
    board[0, board.rows - 1] = true
    board[board.columns - 1, board.rows - 1] = true

    check board.nextGeneration() == board

  test "resizing preserves the cells that fit and discards cropped cells":
    var original = initBoard(12, 10)
    original[1, 2] = true
    original[11, 0] = true
    original[0, 9] = true

    var cropped = initBoard(8, 8)
    cropped[1, 2] = true
    check original.resized(8, 8) == cropped

    var grown = initBoard(20, 15)
    grown[1, 2] = true
    check cropped.resized(20, 15) == grown

  test "a glider moves one cell diagonally in four generations":
    let start = glider()
    var board = start
    for i in 1 .. 4:
      board = board.nextGeneration()

    var shifted = initBoard()
    for y in 0 ..< start.rows - 1:
      for x in 0 ..< start.columns - 1:
        shifted[x + 1, y + 1] = start[x, y]
    check start.population() == 5
    check board == shifted
