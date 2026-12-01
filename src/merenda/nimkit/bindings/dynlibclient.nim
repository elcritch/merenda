## Executable-side support for apps that load NimKit as a shared library.

import sigils/[core, threads]
from sigils/selectors import DynamicAgent
import ../app/animationtime
from ../core/types import Point, Rect
import merenda_nimkit_app as appBindings

type PropertyAnimation*[T: float32 | Point | Rect] = typeof(
  (
    when T is Rect: default(appBindings.FrameAnimation)
    elif T is Point: default(appBindings.ContentOffsetAnimation)
    else: default(appBindings.AlphaValueAnimation)
  )
) ## The library's concrete property animations, by animated value type.

proc clientSigilThread(start: bool): pointer {.nimcall, raises: [].} =
  # The executable has its own Sigils scheduler, separate from the library's.
  try:
    if start and not hasLocalSigilThread():
      startLocalThreadDefault()
    if hasLocalSigilThread():
      result = cast[pointer](getCurrentSigilThread())
  except Exception as error:
    defaultExceptionHandler(error)

proc pollClientSigils() {.nimcall, raises: [].} =
  if hasLocalSigilThread():
    try:
      discard getCurrentSigilThread().pollAll()
    except Exception as error:
      defaultExceptionHandler(error)

appBindings.setClientSigilHooks(clientSigilThread, pollClientSigils)

proc newPropertyAnimation*[T: float32](
    target: DynamicAgent,
    setter: AnimationSetterSelector[T],
    startValue, endValue: T,
    duration = 250.ms,
): PropertyAnimation[T] =
  ## Animates a float property through its setter selector.
  let animation = appBindings.newFloatPropertyAnimation(
    target, setter.name, startValue, endValue, duration
  )
  appBindings.toOpaque(DynamicAgent(animation), AlphaValueAnimation)
