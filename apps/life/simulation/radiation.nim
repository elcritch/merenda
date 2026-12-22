import std/random

import ./board

type RayTrack* = tuple[start, finish: CellPosition]

proc strike*(board: var Board, rng: var Rand): RayTrack =
  let
    right = board.columns.int - 1
    bottom = board.rows.int - 1
  if rng.rand(1) == 0:
    result = ((0, rng.rand(bottom)), (right, rng.rand(bottom)))
  else:
    result = ((rng.rand(right), 0), (rng.rand(right), bottom))

  let
    (start, finish) = result
    dx = finish.x - start.x
    dy = finish.y - start.y
    length = max(abs(dx), abs(dy))
    hits = rng.rand(1 .. 3)
  # Pick one cell from each segment so a particle cannot flip a cell twice.
  for i in 0 ..< hits:
    let
      offset = rng.rand(i * length div hits ..< (i + 1) * length div hits)
      x = (start.x * length + dx * offset + length div 2) div length
      y = (start.y * length + dy * offset + length div 2) div length
    board[x, y] = not board[x, y]
