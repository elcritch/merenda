import std/random

import ./board

const
  ScatterRadius = 3
  DefaultFalloff* = 0.5'f32

type
  RayHitRate* = range[0 .. 100]
  Ray* = object
    start*, finish*: CellPosition
    length, travelled: int

proc launchRay*(board: Board, rng: var Rand): Ray =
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

func cellAt(ray: Ray, offset: int): CellPosition =
  let length = ray.length
  (
    (ray.start.x * (length - offset) + ray.finish.x * offset + length div 2) div length,
    (ray.start.y * (length - offset) + ray.finish.y * offset + length div 2) div length,
  )

func crosses(ray: Ray, cell: CellPosition): bool =
  if ray.length == 0:
    return false
  let
    dx = ray.finish.x - ray.start.x
    dy = ray.finish.y - ray.start.y
    offset =
      if abs(dx) == ray.length:
        (cell.x - ray.start.x) * (dx div ray.length)
      else:
        (cell.y - ray.start.y) * (dy div ray.length)
  offset in 0 .. ray.length and ray.cellAt(offset) == cell

proc applyHit*(
    board: var Board,
    center: CellPosition,
    rng: var Rand,
    falloff = DefaultFalloff,
    ray = Ray(),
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
      if distance == 0 or
          (not ray.crosses((x, y)) and rng.rand(1.0) < probabilities[distance].float):
        board[x, y] = not board[x, y]

proc advance*(
    ray: var Ray,
    board: var Board,
    speed: Positive,
    rng: var Rand,
    hitRate: RayHitRate,
    falloff = DefaultFalloff,
): bool =
  ## Flip the cells reached this generation and return whether the ray has exited.
  let stop = min(ray.travelled + speed, ray.length + 1)
  for offset in ray.travelled ..< stop:
    if hitRate == 100 or (hitRate > 0 and rng.rand(99) < hitRate):
      board.applyHit(ray.cellAt(offset), rng, falloff, ray)
  ray.travelled = stop
  stop > ray.length
