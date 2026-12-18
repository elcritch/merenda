## Summarize benchmark_input_latency_native JSONL traces in milliseconds.

import std/[algorithm, json, math, options, os, strutils, tables]

type
  TraceEvent = object
    stage: string
    ticks: int64
    thread, identity, detail: uint64

  Dispatch = tuple[start, finish: int64]
  TraceKey = tuple[identity, detail: uint64]

  Drawable = object
    started, ready, unavailable, displayed: Option[int64]
    dropped: bool

  Frame = object
    submitted, started, presented: Option[int64]
    drawables: seq[TraceKey]

  RenderTrace = object
    frames: OrderedTable[TraceKey, Frame]
    drawables: Table[TraceKey, Drawable]

const
  StallThreshold = 30_000_000'i64
  InputAssociationLimit = 100_000_000'i64

proc milliseconds(ticks: int64): float =
  # Decimal formatting rounds the binary float as Python's round(x, 2) does.
  parseFloat(formatFloat(ticks.float / 1_000_000, ffDecimal, 2))

proc summarize(values: sink seq[int64]): JsonNode =
  if values.len == 0:
    return newJNull()
  values.sort()
  let count = values.len
  %*{
    "count": count,
    "p50": milliseconds(values[count div 2]),
    "p90": milliseconds(values[count * 90 div 100]),
    "p99": milliseconds(values[count * 99 div 100]),
    "max": milliseconds(values[^1]),
  }

proc gaps(timestamps: sink seq[int64]): JsonNode =
  timestamps.sort()
  var intervals: seq[int64]
  for i in 1 ..< timestamps.len:
    intervals.add timestamps[i] - timestamps[i - 1]
  summarize(move intervals)

proc roundToEven(value: float): float =
  # Match Python's rounding when an input coordinate is halfway between indices.
  let lower = floor(value)
  let half = lower / 2
  let fraction = value - lower
  lower + float(fraction > 0.5 or (fraction == 0.5 and floor(half) != half))

proc matchDispatches(
    events: openArray[TraceEvent],
    posts: Table[uint64, int64],
    window, baseX: uint64,
    scrolling: bool,
): Table[uint64, Dispatch] =
  ## Match posts to dispatches, ignoring physical input and other windows.
  var scale = 1.0
  if not scrolling:
    var hoverX: Option[uint64]
    for event in events:
      if event.stage == "input-move-start" and event.identity == window:
        hoverX = some(min(hoverX.get(uint64.high), event.detail))
    if baseX == 0:
      raise newException(ValueError, "the hover workload needs a nonzero base x")
    scale = max(1.0, roundToEven(hoverX.get(baseX).float / baseX.float))

  type PendingDispatch = tuple[index: uint64, started: int64]
  var
    dispatch: Option[PendingDispatch]
    scrollDelivery: Option[uint64]
  for event in events:
    case event.stage
    of "input-scroll-delivery-start":
      scrollDelivery = some(event.identity)
    of "input-scroll-delivery-end":
      scrollDelivery = none(uint64)
    else:
      if event.identity != window:
        continue
      case event.stage
      of "input-scroll-start":
        if scrollDelivery.isSome:
          dispatch = some((scrollDelivery.get, event.ticks))
      of "input-move-start":
        if not scrolling:
          let index = roundToEven((event.detail.float / scale - baseX.float) / 10)
          dispatch = (
            if index < 0: none(PendingDispatch)
            else: some((index.uint64, event.ticks))
          )
      of "input-scroll-end", "input-move-end":
        if dispatch.isSome:
          let (index, started) = dispatch.get
          if index in posts and posts[index] <= started and index notin result:
            result[index] = (started, event.ticks)
          dispatch = none(PendingDispatch)
      else:
        discard

proc collectFrames(events: openArray[TraceEvent]): RenderTrace =
  ## Join renderer spans and drawable acquisition on the owning thread.
  var rendering: Table[uint64, TraceKey]
  for event in events:
    let key = (identity: event.identity, detail: event.detail)
    case event.stage
    of "submit-start":
      result.frames.mgetOrPut(key, Frame()).submitted = some(event.ticks)
    of "render-start":
      result.frames.mgetOrPut(key, Frame()).started = some(event.ticks)
      rendering[event.thread] = key
    of "present":
      result.frames.mgetOrPut(key, Frame()).presented = some(event.ticks)
      rendering.del(event.thread)
    of "drawable-start":
      result.drawables.mgetOrPut(key, Drawable()).started = some(event.ticks)
      if event.thread in rendering:
        result.frames[rendering[event.thread]].drawables.add key
    of "drawable-ready":
      result.drawables.mgetOrPut(key, Drawable()).ready = some(event.ticks)
    of "drawable-unavailable":
      result.drawables.mgetOrPut(key, Drawable()).unavailable = some(event.ticks)
    of "drawable-displayed":
      result.drawables.mgetOrPut(key, Drawable()).displayed = some(event.ticks)
    of "drawable-dropped":
      result.drawables.mgetOrPut(key, Drawable()).dropped = true
    else:
      discard

proc drawableWait(drawable: Drawable): Option[int64] =
  let finished = (if drawable.ready.isSome: drawable.ready else: drawable.unavailable)
  if finished.isSome:
    some(finished.get - drawable.started.get)
  else:
    none(int64)

proc summarizeStalls(stalls: sink seq[JsonNode], durationKey: string): JsonNode =
  stalls.sort(
    proc(a, b: JsonNode): int =
      cmp(b[durationKey].getFloat, a[durationKey].getFloat)
  )
  %*{"count": stalls.len, "longest": stalls[0 ..< min(stalls.len, 10)]}

proc slowFrames(trace: RenderTrace, workloadStart: int64, host: uint64): JsonNode =
  ## Include startup and other windows so each stall can be attributed.
  var stalls: seq[JsonNode]
  for key, frame in trace.frames:
    if frame.presented.isNone or frame.started.isNone:
      continue
    let elapsed = frame.presented.get - frame.started.get
    if elapsed > StallThreshold:
      var waiting: int64
      var unavailable = 0
      for drawableKey in frame.drawables:
        let drawable = trace.drawables[drawableKey]
        waiting += drawable.drawableWait.get(0)
        if drawable.unavailable.isSome:
          inc unavailable
      let window = (if key.identity == host: %"target"
      else: %key.identity)
      stalls.add %*{
        "window": window,
        "frame": key.detail,
        "start_ms": milliseconds(frame.started.get - workloadStart),
        "render_ms": milliseconds(elapsed),
        "drawable_wait_ms": milliseconds(waiting),
        "drawable_unavailable": unavailable,
      }
  summarizeStalls(move stalls, "render_ms")

proc slowApplicationTurns(
    events: openArray[TraceEvent], start, finish: int64
): JsonNode =
  ## Break down slow turns, excluding the native wait.
  type Turn = object
    name: string
    began: int64
    marks: seq[tuple[phase: string, ticks: int64]]

  var pending: Table[uint64, seq[Turn]]
  var stalls: seq[JsonNode]
  for event in events:
    if event.stage in ["application-frame-start", "native-poll-start"]:
      let name = event.stage[0 ..< event.stage.len - "-start".len]
      pending.mgetOrPut(event.thread, @[]).add Turn(name: name, began: event.ticks)
    elif event.thread in pending and pending[event.thread].len > 0:
      let phase =
        case event.stage
        of "application-signals-end": "signals"
        of "application-work-end": "main-thread work"
        of "application-animations-end": "animations"
        else: ""
      if phase.len > 0:
        pending[event.thread][^1].marks.add (phase, event.ticks)
      elif event.stage in ["application-frame-end", "native-poll-end"]:
        let turn = pending[event.thread].pop()
        let elapsed = event.ticks - turn.began
        if elapsed <= StallThreshold or turn.began > finish or event.ticks < start:
          continue
        var
          durations = newJObject()
          previous = turn.began
        for mark in turn.marks:
          durations[mark.phase] = %milliseconds(mark.ticks - previous)
          previous = mark.ticks
        let finalPhase = (if turn.marks.len > 0: "window updates" else: turn.name)
        durations[finalPhase] = %milliseconds(event.ticks - previous)
        stalls.add %*{
          "stage": turn.name,
          "start_ms": milliseconds(turn.began - start),
          "duration_ms": milliseconds(elapsed),
          "phases_ms": durations,
        }
  summarizeStalls(move stalls, "duration_ms")

proc visibilityChanges(
    events: openArray[TraceEvent], start: int64, displayTicks: openArray[int64]
): JsonNode =
  result = newJArray()
  let displays = displayTicks.sorted()
  for event in events:
    if event.stage notin ["window-visible", "window-covered"]:
      continue
    let visible = event.identity != 0
    var change = %*{
      "stage": event.stage, "value": visible, "at_ms": milliseconds(event.ticks - start)
    }
    if event.stage == "window-visible" and visible:
      let nextDisplay = displays.lowerBound(event.ticks)
      change["next_display_ms"] = (
        if nextDisplay < displays.len:
        %milliseconds(displays[nextDisplay] - event.ticks)
        else: newJNull()
      )
    result.add change

proc hostFor(events: openArray[TraceEvent], window: uint64): Option[uint64] =
  for event in events:
    if event.stage == "render-host-attached" and event.identity == window:
      return some(event.detail)

proc workloadMarker(events: openArray[TraceEvent], stage: string): TraceEvent =
  for event in events:
    if event.stage == stage:
      return event
  raise newException(ValueError, "missing " & stage & " event")

proc analyze*(path: string): JsonNode =
  var events: seq[TraceEvent]
  for line in lines(path):
    events.add parseJson(line).to(TraceEvent)
  events.sort(
    proc(a, b: TraceEvent): int =
      cmp(a.ticks, b.ticks)
  )
  let
    first = events.workloadMarker("workload-start")
    last = events.workloadMarker("workload-end").ticks
    host = events.hostFor(first.identity)
  if host.isNone:
    raise newException(
      ValueError, "the trace needs a target window with a dedicated renderer"
    )

  var
    workload: seq[TraceEvent]
    posts: Table[uint64, int64]
    scrolling = false
  for event in events:
    if event.ticks >= first.ticks and event.ticks <= last:
      workload.add event
      case event.stage
      of "input-post":
        posts[event.identity] = event.ticks
      of "input-scroll-delivery-start":
        scrolling = true
      else:
        discard
  let delivered =
    matchDispatches(workload, posts, first.identity, first.detail, scrolling)
  var byEnd: seq[tuple[finish: int64, index: uint64]]
  var postDelay, dispatchDuration: seq[int64]
  for index, dispatch in delivered:
    byEnd.add (dispatch.finish, index)
    postDelay.add dispatch.start - posts[index]
    dispatchDuration.add dispatch.finish - dispatch.start
  byEnd.sort()

  let trace = collectFrames(events)
  var targetFrames: seq[Frame]
  for key, frame in trace.frames:
    if key.identity == host.get and frame.presented.isSome and
        frame.submitted.get(0) in first.ticks .. last:
      targetFrames.add frame
  targetFrames.sort(
    proc(a, b: Frame): int =
      cmp(a.submitted.get, b.submitted.get)
  )

  var
    returnLatency, displayLatency, displayDelay, dispatchDelay: seq[int64]
    scrollLatency, displayTicks, returns, queueWait, renderTime, drawableWaits:
      seq[int64]
    nextScroll, unavailable, dropped, pending: int
    lastReturnedInput, lastDisplayedInput: Option[uint64]
  for frame in targetFrames:
    let
      submitted = frame.submitted.get
      presented = frame.presented.get
    returns.add presented
    queueWait.add frame.started.get - submitted
    renderTime.add presented - frame.started.get
    var displayed: Option[int64]
    for drawableKey in frame.drawables:
      let drawable = trace.drawables[drawableKey]
      let waiting = drawable.drawableWait
      if waiting.isSome:
        drawableWaits.add waiting.get
      if drawable.displayed.isSome:
        displayed = some(max(displayed.get(int64.low), drawable.displayed.get))
      elif drawable.dropped:
        inc dropped
      elif drawable.unavailable.isSome:
        inc unavailable
      else:
        inc pending
    if displayed.isSome:
      displayTicks.add displayed.get
      displayDelay.add displayed.get - presented

    let position =
      byEnd.upperBound(
        submitted,
        proc(dispatch: tuple[finish: int64, index: uint64], ticks: int64): int =
          cmp(dispatch.finish, ticks),
      ) - 1
    if position < 0:
      continue
    # Account for older scrolls coalesced into this frame, including after a drop.
    if scrolling and displayed.isSome:
      while nextScroll <= position:
        scrollLatency.add displayed.get - posts[byEnd[nextScroll].index]
        inc nextScroll
    let
      index = byEnd[position].index
      post = posts[index]
    # Independent invalidations can also submit a frame shortly after input.
    if submitted - post > InputAssociationLimit:
      continue
    if lastReturnedInput.isNone or index > lastReturnedInput.get:
      returnLatency.add presented - post
      dispatchDelay.add submitted - byEnd[position].finish
      lastReturnedInput = some(index)
    if displayed.isSome and (
      lastDisplayedInput.isNone or index > lastDisplayedInput.get
    ):
      displayLatency.add displayed.get - post
      lastDisplayedInput = some(index)

  var postTicks: seq[int64]
  for ticks in posts.values:
    postTicks.add ticks

  result = %*{
    "posted": posts.len,
    "dispatched": delivered.len,
    "renderer returns": targetFrames.len,
    "displayed": displayTicks.len,
    "drawable unavailable": unavailable,
    "drawable reported dropped": dropped,
    "drawable without display callback": pending,
    "input -> renderer return": summarize(move returnLatency),
    "input -> display": summarize(move displayLatency),
    "post gap": gaps(move postTicks),
    "post -> dispatch": summarize(move postDelay),
    "dispatch": summarize(move dispatchDuration),
    "dispatch-end -> submit": summarize(move dispatchDelay),
    "submit -> render-start": summarize(move queueWait),
    "render-start -> renderer return": summarize(move renderTime),
    "drawable wait": summarize(move drawableWaits),
    "renderer return -> display": summarize(move displayDelay),
    "renderer stalls over 30 ms": slowFrames(trace, first.ticks, host.get),
    "main-thread stalls over 30 ms": slowApplicationTurns(events, first.ticks, last),
    "renderer return gap": gaps(move returns),
    "display gap": gaps(displayTicks),
    "visibility changes": visibilityChanges(workload, first.ticks, displayTicks),
  }

  var viewport, companion: Option[TraceEvent]
  var minimumOffset, maximumOffset: uint64
  for event in workload:
    case event.stage
    of "markdown-viewport":
      if viewport.isNone:
        viewport = some(event)
        minimumOffset = event.identity
      minimumOffset = min(minimumOffset, event.identity)
      maximumOffset = max(maximumOffset, event.identity)
    of "companion-window":
      if companion.isNone:
        companion = some(event)
    else:
      discard
  if viewport.isSome:
    result["Markdown scroll range (points)"] = %*{
      "minimum": minimumOffset.float / 1000,
      "maximum": maximumOffset.float / 1000,
      "limit at start": viewport.get.detail.float / 1000,
    }
  if companion.isSome:
    let companionHost = events.hostFor(companion.get.identity)
    if companionHost.isNone:
      raise newException(
        ValueError, "the trace needs a companion window with a dedicated renderer"
      )
    var companionTicks, updateTicks: seq[int64]
    for key, frame in trace.frames:
      if key.identity == companionHost.get and
          frame.submitted.get(0) in first.ticks .. last:
        for drawableKey in frame.drawables:
          let shown = trace.drawables[drawableKey].displayed
          if shown.isSome:
            companionTicks.add shown.get
    for event in workload:
      if event.stage == "companion-update":
        updateTicks.add event.ticks
    result["companion displayed"] = %companionTicks.len
    result["companion display gap"] = gaps(move companionTicks)
    result["companion update gap"] = gaps(move updateTicks)
  if scrolling:
    result["each scroll -> first display"] = summarize(move scrollLatency)
    result["scrolls without a subsequent display"] = %(delivered.len - nextScroll)

proc reportValue(node: JsonNode): string =
  ## Keep the previous CLI's text representation for existing trace comparisons.
  case node.kind
  of JObject:
    var fields: seq[string]
    for key, value in node:
      fields.add "'" & key & "': " & reportValue(value)
    "{" & fields.join(", ") & "}"
  of JArray:
    var elements: seq[string]
    for value in node:
      elements.add reportValue(value)
    "[" & elements.join(", ") & "]"
  of JNull:
    "None"
  of JBool:
    (if node.getBool: "True" else: "False")
  of JString:
    let encoded = $node
    (if encoded.startsWith('"'): "'" & node.getStr & "'"
    else: encoded)
  else:
    $node

when isMainModule:
  for path in commandLineParams():
    echo path
    try:
      for key, value in analyze(path):
        echo "  ", key, ": ", reportValue(value)
    except CatchableError as error:
      quit(error.msg, QuitFailure)
