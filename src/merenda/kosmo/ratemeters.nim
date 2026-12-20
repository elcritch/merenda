## Small ring meters for an agent account's remaining five-hour and weekly capacity.
import std/[math, times]
import merenda/nimkit/core as nimkitCore
import merenda/nimkit/[accessibility, controls, drawing, text, view, viewgeometry]
import ../services/agentsessions/ratelimits

type RateMeter* = ref object of View
  ring: ProgressIndicator
  label*: Label

const
  RateMeterWidth* = 70.0'f32
  RingSide = 14.0'f32
  LowCapacity = color(0.93, 0.60, 0.18, 1.0)
  ExhaustedCapacity = color(0.86, 0.26, 0.22, 1.0)

protocol RateMeterLayout of ViewLayoutProtocol:
  method layoutSubviews(meter: RateMeter) =
    let size = meter.bounds().size
    meter.ring.setFrameFromLayout(
      rect(0, (size.height - RingSide) / 2, RingSide, RingSide)
    )
    meter.label.setFrameFromLayout(
      rect(RingSide + 5, 0, max(0.0'f32, size.width - RingSide - 5), size.height)
    )

proc newRateMeter*(identifier: string): RateMeter =
  result = RateMeter(ring: newProgressIndicator(), label: newLabel())
  result.initViewFields()
  discard result.withProtocol(RateMeterLayout)
  result.ring.progressIndicatorStyle = pisRing
  result.accessibilityIdentifier = identifier
  result.addSubview(result.ring)
  result.addSubview(result.label)
  result.hidden = true

proc resetDescription(resetsAt, now: int64): string =
  if resetsAt <= now:
    return
  let at = fromUnix(resetsAt).local()
  result = (
    if resetsAt - now < 24 * 60 * 60: "resets at " & at.format("HH:mm")
    else: "resets " & at.format("ddd HH:mm")
  )

proc remaining*(meter: RateMeter): float32 =
  ## The capacity the ring shows, as a fraction from 0 to 1.
  meter.ring.value

proc showWindow*(
    meter: RateMeter, caption, name: string, window: AgentRateWindow, now: int64
) =
  ## Show the capacity left in `window` as a ring and a percent label, such
  ## as "5h 82%". Hide the meter until a client reports the window.
  meter.hidden = not window.isKnown(now)
  if meter.isHidden:
    return
  let
    left = window.remainingPercent(now)
    percent = $int(round(left)) & "%"
  meter.ring.value = left / 100
  meter.ring.progressColor = (
    if left <= 10: ExhaustedCapacity
    elif left <= 25: LowCapacity
    else: color(0, 0, 0, 0)
  )
  meter.label.text = caption & " " & percent
  var description = name & ": " & percent & " left"
  let reset = resetDescription(window.resetsAt, now)
  if reset.len > 0:
    description.add ", " & reset
  meter.toolTip = description
  meter.accessibilityLabel = description
