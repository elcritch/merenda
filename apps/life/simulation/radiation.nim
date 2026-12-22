import std/random

import ./board

type
  RayInteractions* = range[1 .. MinBoardSize]
  Ray* = object
    start*, finish*: CellPosition
    length, travelled, nextHit: int
    hitOffsets: array[MinBoardSize, int]
    hits: RayInteractions

proc launchRay*(board: Board, rng: var Rand, hits: RayInteractions): Ray =
  result = Ray(hits: hits)
  let
    right = board.columns.int - 1
    bottom = board.rows.int - 1
  if rng.rand(1) == 0:
    result.start = (0, rng.rand(bottom))
    result.finish = (right, rng.rand(bottom))
  else:
    result.start = (rng.rand(right), 0)
    result.finish = (rng.rand(right), bottom)

  let
    dx = result.finish.x - result.start.x
    dy = result.finish.y - result.start.y
  result.length = max(abs(dx), abs(dy))
  let samples = result.length + 1
  # Pick one cell from each segment so a particle cannot flip a cell twice.
  for i in 0 ..< hits:
    result.hitOffsets[i] = rng.rand(i * samples div hits ..< (i + 1) * samples div hits)

proc advance*(ray: var Ray, board: var Board, speed: Positive): bool =
  ## Flip the cells reached this generation and return whether the ray has exited.
  let
    dx = ray.finish.x - ray.start.x
    dy = ray.finish.y - ray.start.y
    length = ray.length
  ray.travelled += speed
  while ray.nextHit < ray.hits and ray.hitOffsets[ray.nextHit] < ray.travelled:
    let
      offset = ray.hitOffsets[ray.nextHit]
      x = (ray.start.x * length + dx * offset + length div 2) div length
      y = (ray.start.y * length + dy * offset + length div 2) div length
    board[x, y] = not board[x, y]
    inc ray.nextHit
  ray.travelled > length
