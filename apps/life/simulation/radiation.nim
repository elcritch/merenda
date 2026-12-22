import std/random

import ./board

const
  ScatterRadius = 3
  DefaultFalloff* = 0.5'f32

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
  # Pick one direct hit from each segment.
  for i in 0 ..< hits:
    result.hitOffsets[i] = rng.rand(i * samples div hits ..< (i + 1) * samples div hits)

proc applyHit*(
    board: var Board, center: CellPosition, rng: var Rand, falloff = DefaultFalloff
) =
  ## A direct hit always flips. The first Manhattan ring has a 25% chance.
  let probabilities =
    [1.0'f32, 0.25'f32, 0.25'f32 * falloff, 0.25'f32 * falloff * falloff]
  for y in max(0, center.y - ScatterRadius) ..
      min(board.rows - 1, center.y + ScatterRadius):
    let remaining = ScatterRadius - abs(y - center.y)
    for x in max(0, center.x - remaining) .. min(
      board.columns - 1, center.x + remaining
    ):
      let distance = abs(x - center.x) + abs(y - center.y)
      if distance == 0 or rng.rand(1.0) < probabilities[distance].float:
        board[x, y] = not board[x, y]

proc advance*(
    ray: var Ray,
    board: var Board,
    speed: Positive,
    rng: var Rand,
    falloff = DefaultFalloff,
): bool =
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
    board.applyHit((x, y), rng, falloff)
    inc ray.nextHit
  ray.travelled > length
