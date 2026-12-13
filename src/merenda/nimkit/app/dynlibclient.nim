## Executable-side support included by the shared-library application module.

type ApplicationAboutLink* = typeof(default(ApplicationAboutInfo).creditLinks[0])
  ## Binny exposes the underlying link type through the credits field.

type
  SettingsAppearanceProvider* = proc(): Appearance {.closure.}
  SettingsSaveHandler* = proc(settings: MerendaSettings): bool {.closure.}

type PropertyAnimation*[T: float32 | Point | Rect] = typeof(
  (
    when T is Rect: default(FrameAnimation)
    elif T is Point: default(ContentOffsetAnimation)
    else: default(AlphaValueAnimation)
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

setClientSigilHooks(clientSigilThread, pollClientSigils)

proc newPropertyAnimation*[T: float32](
    target: DynamicAgent,
    setter: AnimationSetterSelector[T],
    startValue, endValue: T,
    duration = 250.ms,
): PropertyAnimation[T] =
  ## Animates a float property through its setter selector.
  let animation =
    newFloatPropertyAnimation(target, setter.name, startValue, endValue, duration)
  toOpaque(DynamicAgent(animation), AlphaValueAnimation)
