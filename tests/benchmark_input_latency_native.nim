## Measure native input through Metal presentation in Kosmo. Run from the
## repository root. See docs/input-latency.md for build flags and workloads.
## The probe brings its window to the front and leaves the cursor in place.

when not defined(nimkitTerminalTrace):
  {.error: "compile with -d:nimkitTerminalTrace".}
when not defined(macosx):
  {.error: "the input latency probe posts AppKit events".}

{.compile: "benchmarks/inputinjection.m".}
{.passL: "-framework AppKit".}
{.passL: "-framework Metal -framework QuartzCore".}

import std/[json, monotimes, os, strutils, times]
import sigils/core
import merenda/nimkit
import merenda/nimkit/app/[animations, application, windows]
import merenda/nimkit/terminal/terminaltrace
import merenda/kosmo/application as kosmo
import figdraw/windowing as siwinshim except parseSomePaint

proc prepareInjector(): cint {.importc: "merendaPrepareInjector".}
proc waitForInputDeadline(ticks: uint64) {.importc: "merendaWaitForInputDeadline".}
proc postMouseMove(
  windowNumber: clong, x, y: cdouble, index: cint
) {.importc: "merendaPostMouseMove".}

proc postScroll(
  windowNumber: clong, x, y: cdouble, pixels, index: cint
) {.importc: "merendaPostScroll".}

proc prepareInputWindow(
  window, companion: pointer
): clong {.importc: "merendaPrepareInputWindow".}

proc coverWindow(window: pointer, covered: cint) {.importc: "merendaCoverWindow".}
proc resizeWindow(
  window: pointer, deltaWidth: cdouble, index: cint
) {.importc: "merendaResizeWindow".}

proc setApplicationActive(
  window: pointer, active: cint
) {.importc: "merendaSetApplicationActive".}

type
  NativeProbeEvent {.bycopy.} = object
    stage: cstring
    ticks, thread, identity, detail: uint64

  Workload = enum
    wHover = "hover"
    wScroll = "scroll"
    wSwitch = "switch"
    wSwitchScroll = "switch-scroll"
    wCoverScroll = "cover-scroll"
    wResize = "resize"

  Injection = object
    workload: Workload
    window: pointer
    windowNumber: clong
    windowIdentity: uint64
    x, top, bottom: float
    count, intervalMicros: int

  InputLatencyProbe = ref object of Agent
    app: Application
    frontend: KosmoApplication
    background: KosmoApplication
    companion: windows.Window
    indicator: ProgressIndicator
    timer: Animation
    injection: Injection
    injector: Thread[Injection]
    stage: int

proc traceMetalDrawables(drawableCount: cuint) {.importc: "merendaTraceMetalDrawables".}
proc finishInputProbe(
  count: var csize_t
): ptr UncheckedArray[NativeProbeEvent] {.importc: "merendaFinishInputProbe".}

proc inject(injection: Injection) {.thread.} =
  doAssert prepareInjector() == 0, "could not set input injector QoS"
  let
    start = getMonoTime()
    span = max(injection.bottom - injection.top, 1.0)
  for index in 0 ..< injection.count:
    let due = start + initDuration(microseconds = index * injection.intervalMicros)
    while getMonoTime() < due:
      waitForInputDeadline(due.ticks.uint64)
    if injection.workload in {wSwitch, wSwitchScroll} and index mod 150 in [0, 40]:
      let active = index mod 150 == 40
      recordTerminalTrace("input-activation", index.uint64, active.uint64)
      setApplicationActive(injection.window, active.cint)
    if injection.workload == wResize and index mod 50 == 25:
      let delta = (if index mod 100 == 25: 24.0 else: -24.0)
      recordTerminalTrace("input-resize", index.uint64)
      resizeWindow(injection.window, delta, index.cint)
    if injection.workload == wCoverScroll and index in [75, 110, 325, 490]:
      coverWindow(injection.window, (index in [75, 325]).cint)
    case injection.workload
    of wHover, wSwitch, wResize:
      # Sweep down and back up so most moves cross a row boundary.
      let
        phase = (index mod 120).float / 60.0
        offset = (if phase <= 1.0: phase else: 2.0 - phase) * span
      # The sub-pixel x offset identifies this post in the dispatch trace.
      postMouseMove(
        injection.windowNumber,
        injection.x + index.float * 0.01,
        injection.bottom - offset,
        index.cint,
      )
    of wScroll, wSwitchScroll, wCoverScroll:
      let pixels = (if (index div 150) mod 2 == 0: -24 else: 24)
      postScroll(
        injection.windowNumber, injection.x, injection.top, pixels.cint, index.cint
      )

proc advance(probe: InputLatencyProbe) {.slot.}

proc updateCompanion(probe: InputLatencyProbe, progress: float32) {.slot.} =
  recordTerminalTrace("companion-update")
  probe.indicator.value = progress

proc schedule(probe: InputLatencyProbe, milliseconds: int) =
  probe.timer = newAnimation(duration = initDuration(milliseconds = milliseconds))
  if probe.companion.isNil or probe.injection.window.isNil:
    probe.timer.cadence = eventCadence()
  else:
    probe.timer.cadence = intervalCadence(initDuration(milliseconds = 32))
    probe.timer.connect(progressChanged, probe, updateCompanion)
  probe.timer.connect(finished, probe, advance)
  discard probe.app.startAnimation(probe.timer)

proc injectionTarget(probe: InputLatencyProbe, workload: Workload): Injection =
  let
    window = probe.frontend.window
    native = siwinshim.WindowCocoa(window.nativeWindowOrNil())
    height = window.contentView.frame.size.height
  result = Injection(
    workload: workload,
    window: native.nativeWindowHandle(),
    windowIdentity: cast[uint64](native),
    count: 600,
    intervalMicros: 8_000,
  )
  case workload
  of wHover, wSwitch, wResize:
    let tree = probe.frontend.fileTree
    doAssert not tree.isNil, "file tree is unavailable"
    let rect = tree.rectToWindow(tree.bounds)
    result.x = rect.origin.x + rect.size.width / 2
    # AppKit window coordinates have their origin at the bottom left.
    result.bottom = height - rect.origin.y - 20
    result.top = max(height - (rect.origin.y + rect.size.height) + 20, 20)
  of wScroll, wSwitchScroll, wCoverScroll:
    let bounds = window.contentView.bounds
    result.x = bounds.size.width * 0.7
    result.top = height / 2

proc recordViewport(probe: InputLatencyProbe) {.slot.} =
  let scroll = probe.frontend.editorPane.markdownView.scrollView()
  recordTerminalTrace(
    "markdown-viewport",
    uint64(max(0, scroll.contentOffset.y) * 1000),
    uint64(max(0, scroll.maximumContentOffset.y) * 1000),
  )

proc advance(probe: InputLatencyProbe) {.slot.} =
  case probe.stage
  of 0:
    probe.injection = probe.injectionTarget(probe.injection.workload)
    var companionHandle: pointer
    if not probe.companion.isNil:
      let native = siwinshim.WindowCocoa(probe.companion.nativeWindowOrNil())
      companionHandle = native.nativeWindowHandle()
    probe.injection.windowNumber =
      prepareInputWindow(probe.injection.window, companionHandle)
    recordTerminalTrace(
      "workload-start", probe.injection.windowIdentity, uint64(probe.injection.x * 1000)
    )
    if not probe.companion.isNil:
      recordTerminalTrace(
        "companion-window", cast[uint64](probe.companion.nativeWindowOrNil())
      )
    let preview = probe.frontend.editorPane.markdownView
    if not preview.isNil and preview.markdown.len > 0:
      preview.scrollView().clipView().connect(geometryDidChange, probe, recordViewport)
      probe.recordViewport()
    createThread(probe.injector, inject, probe.injection)
    probe.schedule(
      probe.injection.count * probe.injection.intervalMicros div 1000 + 750
    )
  else:
    joinThread(probe.injector)
    recordTerminalTrace("workload-end")
    probe.app.stop()
  inc probe.stage

let args = commandLineParams()
doAssert args.len in 3 .. 4,
  "expected: hover|scroll|switch|switch-scroll|cover-scroll|resize none|source|readme|chat|occluded output.jsonl [2|3]"
let workload = parseEnum[Workload](args[0])
let drawableCount = (if args.len == 4: parseInt(args[3]) else: 0)
doAssert args.len == 3 or drawableCount in 2 .. 3, "expected 2 or 3 drawables"
traceMetalDrawables(drawableCount.cuint)
let probe = InputLatencyProbe(app: newApplication("Input latency probe"))
let root = getCurrentDir()
probe.frontend = newKosmoApplication(app = probe.app, filePath = root)
probe.frontend.show()
case args[1]
of "none":
  discard
of "source":
  doAssert probe.frontend.openPath(root / "src/merenda/nimkit/app/windows.nim")
of "readme":
  doAssert probe.frontend.openPath(root / "README.md")
of "chat":
  doAssert probe.frontend.showAgentSessions(root)
of "occluded":
  # A second window of the same application keeps printing terminal output
  # while the window under test covers it completely.
  doAssert probe.frontend.openPath(root / "README.md")
  let background = probe.frontend.openProject(root)
  doAssert not background.isNil
  doAssert background.openTerminal(
    initTerminalSpawnOptions(
      shell = "/bin/sh",
      command =
        "while :; do date; i=0; while [ $i -lt 2000 ]; do i=$((i+1)); done; done",
    )
  )
  background.window.setFrame(probe.frontend.window.frame)
  probe.background = background
else:
  doAssert false, "unknown document: " & args[1]
probe.injection.workload = workload
if workload == wCoverScroll:
  # A separate visible progress bar measures whether a covered window
  # delays presentation in another window.
  let frame = probe.frontend.window.frame
  probe.companion =
    newWindow("Renderer probe", frame = rect(frame.maxX + 16, frame.minY, 220, 48))
  probe.indicator = newProgressIndicator(0.0, 1.0, 0.0)
  discard probe.app.showWindow(probe.companion, probe.indicator)
# Let the window, file tree and first frames settle before posting input.
probe.schedule(2000)
try:
  probe.app.run()
finally:
  if not probe.companion.isNil:
    probe.companion.close()
  if not probe.background.isNil:
    probe.background.close()
  probe.frontend.close()
let trace = takeTerminalTrace()
doAssert trace.dropped == 0, "trace capacity exceeded"
var nativeCount: csize_t
let nativeTrace = finishInputProbe(nativeCount)
doAssert not nativeTrace.isNil, "native trace capacity exceeded"

proc writeEvent(
    output: File, stage: string, ticks: int64, thread, identity, detail: uint64
) =
  output.writeLine $(
    %*{
      "stage": stage,
      "ticks": ticks,
      "thread": thread,
      "identity": identity,
      "detail": detail,
    }
  )

let output = open(args[2], fmWrite)
for event in trace.events:
  output.writeEvent(
    event.stage, event.ticks, event.thread.uint64, event.identity, event.detail
  )
for index in 0 ..< nativeCount.int:
  let event = nativeTrace[index]
  output.writeEvent(
    $event.stage, event.ticks.int64, event.thread, event.identity, event.detail
  )
output.close()
echo "saved ", trace.events.len + nativeCount.int, " events to ", args[2]
