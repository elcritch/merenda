import std/[monotimes, times]
import sigils/[reactive, selectors, threadProxies, threads]
import ../../foundation/timerthreads
import ../core/types

export reactive

type
  AnimationState* = enum
    asStopped
    asPaused
    asRunning

  AnimationDirection* = enum
    adForward
    adBackward

  AnimationCurve* = enum
    acLinear
    acEaseIn
    acEaseOut
    acEaseInOut
    acCubicBezier
    acSpring

  AnimationDeletionPolicy* = enum
    adpKeepWhenStopped
    adpDeleteWhenStopped

  AnimationCadenceKind* = enum
    ackEveryFrame
    ackInterval
    ackEvents

  AnimationCadence* = object
    kind*: AnimationCadenceKind
    interval*: Duration

  AnimationDeadlineKind* = enum
    adkCadence
    adkEvent
    adkCompletion

  AnimationDeadline* = object
    time*: Duration
    kind*: AnimationDeadlineKind

  AnimationTiming* = object
    curve*: AnimationCurve
    controlPoint1*: Point
    controlPoint2*: Point
    springResponse*: float32
    springDampingRatio*: float32

  AnimationSetterSelector*[T] = Selector[T, tuple[]]

  AnimationScheduler* = ref object of DynamicAgent
    xAnimations: seq[Animation]
    xSchedules: seq[AnimationSchedule]
    xElapsed: Duration
    xFrameInterval: Duration
    xLastWallTick: MonoTime
    xHasWallTick: bool

  AnimationSchedule = object
    anchor: MonoTime
    anchorTime: Duration
    observedState: AnimationState

  AnimationClockTicker = ref object of AgentActor
    xFrameInterval: Duration

  AnimationSchedulerClock* = ref object of Agent
    xFrameInterval: Duration
    xThread: NimkitTimerThreadPtr
    xTimer: SigilTimer
    xTicker: AgentProxy[AnimationClockTicker]
    xPendingDeltas: seq[Duration]

  Animation* = ref object of DynamicAgent
    xDuration: Duration
    xLoopCount: int
    xDirection: AnimationDirection
    xDeletionPolicy: AnimationDeletionPolicy
    xTiming: AnimationTiming
    xCadence: AnimationCadence
    xProgressMarks: seq[float32]
    xDeliveredMarks: seq[bool]
    state*: Sigil[AnimationState]
    currentTime*: Sigil[Duration]
    progress*: Sigil[float32]

  ValueAnimation*[T] = ref object of Animation
    startValue*: T
    endValue*: T
    currentValue*: Sigil[T]

  PropertyAnimation*[T] = ref object of ValueAnimation[T]
    target*: DynamicAgent
    setter*: AnimationSetterSelector[T]

  AnimationGroup* = ref object of Animation
    children*: seq[Animation]

  ParallelAnimationGroup* = ref object of AnimationGroup

  SequentialAnimationGroup* = ref object of AnimationGroup

  PauseAnimation* = ref object of Animation

  AnimationTransactionEntry = object
    target: DynamicAgent
    selector: SigilName
    animation: Animation

  AnimationTransaction* = ref object of DynamicAgent
    xDuration: Duration
    xTiming: AnimationTiming
    xGroup: ParallelAnimationGroup
    xEntries: seq[AnimationTransactionEntry]

proc started*(animation: Animation) {.signal.}
proc paused*(animation: Animation) {.signal.}
proc resumed*(animation: Animation) {.signal.}
proc stopped*(animation: Animation, finished: bool) {.signal.}
proc finished*(animation: Animation) {.signal.}
proc stateChanged*(
  animation: Animation, state: AnimationState, oldState: AnimationState
) {.signal.}

proc progressChanged*(animation: Animation, progress: float32) {.signal.}
proc progressMarkReached*(animation: Animation, mark: float32) {.signal.}
proc valueChanged*[T](animation: ValueAnimation[T], value: T) {.signal.}
proc schedulerTicked*(scheduler: AnimationScheduler, delta: Duration) {.signal.}
proc clockTickQueued*(clock: AnimationSchedulerClock, delta: Duration) {.signal.}
proc clockTicked(ticker: AnimationClockTicker, delta: Duration) {.signal.}

func clampProgress(value: float32): float32 =
  min(max(value, 0.0'f32), 1.0'f32)

func initAnimationTiming*(
    curve = acLinear,
    controlPoint1 = initPoint(0.25'f32, 0.1'f32),
    controlPoint2 = initPoint(0.25'f32, 1.0'f32),
    springResponse = 0.45'f32,
    springDampingRatio = 0.75'f32,
): AnimationTiming =
  AnimationTiming(
    curve: curve,
    controlPoint1: controlPoint1,
    controlPoint2: controlPoint2,
    springResponse: max(springResponse, 0.001'f32),
    springDampingRatio: max(springDampingRatio, 0.0'f32),
  )

func linearTiming*(): AnimationTiming =
  initAnimationTiming(
    acLinear, initPoint(0.0'f32, 0.0'f32), initPoint(1.0'f32, 1.0'f32)
  )

func easeInTiming*(): AnimationTiming =
  initAnimationTiming(acEaseIn)

func easeOutTiming*(): AnimationTiming =
  initAnimationTiming(acEaseOut)

func easeInOutTiming*(): AnimationTiming =
  initAnimationTiming(acEaseInOut)

func cubicBezierTiming*(controlPoint1, controlPoint2: Point): AnimationTiming =
  initAnimationTiming(
    acCubicBezier,
    initPoint(controlPoint1.x.clampProgress(), controlPoint1.y),
    initPoint(controlPoint2.x.clampProgress(), controlPoint2.y),
  )

func springTiming*(response = 0.45'f32, dampingRatio = 0.75'f32): AnimationTiming =
  initAnimationTiming(
    acSpring, springResponse = response, springDampingRatio = dampingRatio
  )

func ms*(milliseconds: SomeInteger): Duration =
  initDuration(milliseconds = milliseconds.int64)

when not defined(merendaNimkitDynlib):
  import std/[algorithm, locks, math, options]
  include ./private/animationsimpl
