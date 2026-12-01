## Executable-side support for apps that load NimKit as a shared library.

import bumpy
import sigils/[core, threads]
import ../app/animationtime
import merenda_nimkit_api
from merenda_nimkit_abi import nil

type PropertyAnimation*[T: float32 | Point | Rect] = typeof(
  (
    when T is Rect: default(merenda_nimkit_api.FrameAnimation)
    elif T is Point: default(merenda_nimkit_api.ContentOffsetAnimation)
    else: default(merenda_nimkit_api.AlphaValueAnimation)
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

merenda_nimkit_abi.setClientSigilHooks(clientSigilThread, pollClientSigils)

# The bindings cannot reproduce these defaults yet.
proc newAttributedString*(value = ""): TextStorage =
  merenda_nimkit_api.newAttributedString(value, defaultTextAttributes())

proc newTextStorage*(value = ""): TextStorage =
  merenda_nimkit_api.newTextStorage(value, defaultTextAttributes())

proc newPropertyAnimation*[T: float32](
    target: DynamicAgent,
    setter: AnimationSetterSelector[T],
    startValue, endValue: T,
    duration = 250.ms,
): PropertyAnimation[T] =
  ## Animates a float property through its setter selector.
  let animation = merenda_nimkit_abi.newFloatPropertyAnimation(
    target, setter.name, startValue, endValue, duration
  )
  merenda_nimkit_abi.toOpaque(DynamicAgent(animation), AlphaValueAnimation)
