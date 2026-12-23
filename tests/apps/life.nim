import std/[math, random, unittest]

import ../../apps/life/simulation/[board, radiation]

suite "Conway's Game of Life":
  test "the chance of a nearby flip halves per cell and stops after three":
    var rng = initRand(42)
    var flips: array[8, int]
    for i in 0 ..< 4096:
      var board = initBoard(MinBoardSize, MinBoardSize)
      board.applyHit((0, 0), rng)
      for x in 0 ..< flips.len:
        flips[x] += ord(board[x, 0])
    check flips[0] == 4096
    check abs(flips[1] - 1024) < 128
    check abs(flips[2] - 512) < 96
    check abs(flips[3] - 256) < 72
    check flips[4 .. 7] == @[0, 0, 0, 0]

  test "falloff controls the outer rings independently of the adjacent ring":
    var rng = initRand(4)
    var flatFlips = 0
    for i in 0 ..< 256:
      var flat = initBoard()
      var steep = initBoard()
      var sameRng = rng
      flat.applyHit((4, 4), rng, 1.0)
      steep.applyHit((4, 4), sameRng, 0.0)
      check flat[5, 4] == steep[5, 4]
      check not steep[6, 4]
      check not steep[7, 4]
      flatFlips += ord(flat[7, 4])
    check flatFlips in 40 .. 90

  test "a ray flips its cells as it travels over multiple generations":
    var rng = initRand(13)
    var board = initBoard(MinBoardSize, MinBoardSize)
    var ray = board.launchRay(rng)
    var fastRay = ray
    var fastRng = rng
    var fastBoard = board
    check fastRay.advance(fastBoard, MinBoardSize, fastRng, 100)
    check not ray.advance(board, 2, rng, 100)
    check board.population() > 0
    check board != fastBoard
    check not ray.advance(board, 3, rng, 100)
    check ray.advance(board, 3, rng, 100)
    check board == fastBoard

  test "zero hit rate leaves the board alone and full rate flips the entire path":
    var rng = initRand(61)
    for (columns, rows) in [(MaxColumns, MinBoardSize), (MinBoardSize, MaxRows)]:
      for i in 0 ..< 8:
        var board = initBoard(BoardColumns(columns), BoardRows(rows))
        var ray = board.launchRay(rng)
        var inactive = ray
        let
          dx = ray.finish.x - ray.start.x
          dy = ray.finish.y - ray.start.y
          length = max(abs(dx), abs(dy))
        check inactive.advance(board, length + 1, rng, 0)
        check board.population() == 0
        check ray.advance(board, length + 1, rng, 100)
        for offset in 0 .. length:
          let
            fraction = offset.float / length.float
            x = int(round(ray.start.x.float + dx.float * fraction))
            y = int(round(ray.start.y.float + dy.float * fraction))
          check board[x, y]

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
