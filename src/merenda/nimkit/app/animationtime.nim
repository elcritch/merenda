## Animation values shared by the toolkit and apps that load it as a library.

from std/times import Duration, initDuration
from sigils/selectors import Selector

const SharedAnimationRate* = 12

type AnimationSetterSelector*[T] = Selector[T, tuple[]]
  ## Selects the property setter a property animation drives.

func ms*(milliseconds: SomeInteger): Duration =
  initDuration(milliseconds = milliseconds.int64)
