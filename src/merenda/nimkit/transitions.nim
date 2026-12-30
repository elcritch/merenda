## Interruptible transitions for values drawn by custom views.
import std/[monotimes, times]
import sigils/core
import ../nimkit

type FloatTransition* = object
  origin, target: float32
  started: MonoTime
  duration: Duration
  timing: AnimationTiming

proc valueAt*(transition: FloatTransition, now: MonoTime): float32 =
  ## Sample without advancing state. A default transition starts at zero.
  let elapsed = now - transition.started
  if transition.duration <= DurationZero or elapsed >= transition.duration:
    return transition.target
  if elapsed <= DurationZero:
    return transition.origin
  let fraction =
    elapsed.inNanoseconds.float32 / transition.duration.inNanoseconds.float32
  transition.origin +
    (transition.target - transition.origin) * transition.timing.easedProgress(fraction)

proc retarget*(
    transition: var FloatTransition,
    target: float32,
    duration: Duration,
    timing = linearTiming(),
    now = getMonoTime(),
) =
  ## Continue from the current value. Repeated samples do not delay completion.
  ## Use a zero duration to snap to the target, including on first display.
  if target == transition.target and duration > DurationZero:
    return
  transition = FloatTransition(
    origin: transition.valueAt(now),
    target: target,
    started: now,
    duration: duration,
    timing: timing,
  )

proc redrawFrame(view: View, progress: float32) {.slot.} =
  view.needsDisplay = true

proc newRedrawAnimation*(view: View, duration: Duration): Animation =
  ## One finite redraw schedule can drive all transitions in a view.
  result = newAnimation(duration)
  result.connect(progressChanged, view, redrawFrame)
