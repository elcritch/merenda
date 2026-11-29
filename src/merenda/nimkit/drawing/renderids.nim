## Identifies a view across updates to its retained drawing.
import std/hashes

type RenderViewId* = distinct uint64
  ## Stable application-thread identity for a NimKit view.

func `==`*(a, b: RenderViewId): bool {.borrow.}
func hash*(id: RenderViewId): Hash {.borrow.}
