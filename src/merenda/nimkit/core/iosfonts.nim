## Keep UIKit calls on the main thread. Layout workers can read the same size
## without retaining a UIFont or consulting UIKit for every styled control.
import std/atomics
from figdraw/extras/systemfonts import preferredBodyFontSize

var bodySize: Atomic[float32]
bodySize.store(preferredBodyFontSize(), moRelaxed)

func bodyFontSize*(): float32 =
  # Like the environment override, reading the cached size does no work on
  # the application thread and never changes the setting.
  {.cast(noSideEffect).}:
    result = bodySize.load(moRelaxed)

proc refreshBodyFontSize*(): bool =
  let size = preferredBodyFontSize()
  if size != bodyFontSize():
    bodySize.store(size, moRelaxed)
    return true
