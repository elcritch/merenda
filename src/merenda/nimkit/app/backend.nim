import
  std/[
    atomics, deques, isolation, locks, math, monotimes, options, os, strutils, tables,
    times,
  ]

import ./devcontrolsupport
import thetos/sharedptr
import sigils/rchannels
import pkg/chronicles
import pkg/vmath

when not compileOption("threads") and not defined(nimdoc):
  {.error: "NimKit's split renderer runtime requires --threads:on".}

import figdraw as figrender except parseSomePaint
from figdraw import clearColor, figUiScale, setFigUiScale, Renders, encodePng
import figdraw/windowing as siwinshim except parseSomePaint
when defined(merenda.softwareRenderer) or defined(windows):
  import figdraw/software/siwin as softwareSiwin except parseSomePaint
when defined(windows):
  from std/widestrs import newWideCString
  from std/winlean import shellExecuteW, SW_SHOWNORMAL
  import siwin/platforms/winapi/window as siwinWinapi
  from siwin/platforms/winapi/winapi as siwinWin32 import nil
when defined(linux) or defined(bsd):
  import siwin/platforms/wayland/siwinGlobals as siwinWaylandGlobals
  import siwin/platforms/x11/window as siwinX11
  from siwin/platforms/x11/x11api as siwinXlib import nil
  from x11/x import nil
  from x11/xatom import nil
  import ./waylandresize

type
  SiwinWindow = siwinshim.Window
  SiwinScrollEvent = siwinshim.ScrollEvent
  SiwinKeyEvent = siwinshim.KeyEvent

import siwin/colorutils as siwinColors
import siwin/clipboards as siwinClipboards
import sigils/selectors
from sigils/threadBase import SigilThreadPtr
import sigils/threadExtras

when defined(ios):
  import ./uikit
elif defined(macosx):
  import
    darwin/app_kit/[
      nscolor, nsopengl, nsopenglview, nspasteboard, nsrunningapplication, nswindow,
      nsworkspace,
    ]
  import darwin/foundation/[nsarray, nsstring, nsurl]
  import darwin/objc/runtime
elif not defined(windows):
  import std/osproc

import ../drawing/images
import ../drawing/renderresources
import ../drawing/renderscenes
import ../drawing/textrendering
import ../core/types
import ../core/events
import ../../foundation/backrefs
import ../responder/responders
from sigils/hom import get
import ../terminal/terminaltrace
import ./pasteboards
import ./backgroundpresentation
import ./workspaces
import ./windoweffects

when defined(macosx) and not defined(ios):
  proc setOpaque(window: NSWindow, opaque: BOOL) {.objc: "setOpaque:".}
  proc setView(context: NSOpenGLContext, view: NSOpenGLView) {.objc: "setView:".}

var nativeEventLoopSigilThread {.threadvar.}: SigilThreadPtr
var nativeEventLoopClientSigilThread {.threadvar.}: SigilThreadPtr
var nativeEventLoopWakerInstalled {.threadvar.}: bool

proc nativeGlobals(): siwinshim.SiwinGlobals =
  ## Creating the globals launches the native application, so a background
  ## request has to be in place first.
  when defined(macosx) and not defined(ios):
    if backgroundPresentation():
      keepApplicationInBackground()
  siwinshim.sharedSiwinGlobals()

proc wakeNativeEventLoop*() =
  nativeGlobals().wakeEventLoop()

var
  anyThreadWaker: siwinshim.EventLoopWaker
  anyThreadWakerReady: bool

proc prepareAnyThreadWake*() =
  ## Capture the event loop's waker for `wakeFromAnyThread`. Call it on the
  ## application thread before another thread may wake the loop.
  if not anyThreadWakerReady:
    anyThreadWaker = nativeGlobals().eventLoopWaker()
    anyThreadWakerReady = true

proc wakeFromAnyThread*() {.nimcall, gcsafe, raises: [].} =
  ## Wake the application's event loop from any thread, once
  ## `prepareAnyThreadWake` has run.
  {.cast(gcsafe).}:
    if anyThreadWakerReady:
      anyThreadWaker.wake()

proc installNativeEventLoopWaker*(thread: SigilThreadPtr) =
  if not thread.isNil and thread != nativeEventLoopSigilThread:
    thread.installSiwinEventLoopWaker(nativeGlobals())
    nativeEventLoopSigilThread = thread
    nativeEventLoopWakerInstalled = true

proc installClientNativeEventLoopWaker*(thread: SigilThreadPtr) =
  if not thread.isNil and thread != nativeEventLoopSigilThread and
      thread != nativeEventLoopClientSigilThread:
    thread.installSiwinEventLoopWaker(nativeGlobals())
    nativeEventLoopClientSigilThread = thread
    nativeEventLoopWakerInstalled = true

proc acknowledgeNativeEventLoopWake*() =
  ## AppKit may consume Siwin's posted event inside menu or panel tracking.
  ## Rearm before draining application work: a racing send is either consumed
  ## by that drain or posts a fresh notification for the next frame.
  when defined(macosx) and not defined(ios):
    if nativeEventLoopWakerInstalled:
      nativeGlobals().consumeEventLoopWake()

proc waitForNativeEvents*(): bool =
  result = nativeGlobals().waitEvents(Duration.high) == siwinshim.eventActivity

proc waitForNativeEvents*(timeout: Duration): bool =
  result = nativeGlobals().waitEvents(timeout) == siwinshim.eventActivity

proc pollNativeEvents*(): bool =
  result = nativeGlobals().pollEvents()

type RenderExecutionMode* = enum
  remAutomatic
  remMainThread
  remDedicatedThread

when defined(linux) or defined(bsd):
  type
    LayerSurfaceLayer* = enum
      lslBackground
      lslBottom
      lslTop
      lslOverlay

    LayerSurfaceAnchor* = enum
      lsaTop
      lsaBottom
      lsaLeft
      lsaRight

    LayerSurfaceKeyboardMode* = enum
      lskNone
      lskExclusive
      lskOnDemand

    LayerSurfaceMargins* = object
      top*: int32
      right*: int32
      bottom*: int32
      left*: int32

    LayerSurfaceConfig* = object
      layer*: LayerSurfaceLayer
      anchors*: set[LayerSurfaceAnchor]
      margins*: LayerSurfaceMargins
      exclusiveZone*: int32
      keyboardMode*: LayerSurfaceKeyboardMode
      output*: int32
      namespace*: string

when devControlAvailable:
  type RenderCapture* = object
    ## Owned readback result transferred from the renderer to the GUI thread.
    id*, renderId*: uint64
    png*: string
    width*, height*: int
    scale*: float32
    error*: string

type
  HostKeyEvent* = object
    event*: events.KeyEvent
    pressed*: bool
    isEscape*: bool
    isModifierChange*: bool

  HostTextComposition* = object
    text*: string
    selectedStart*, selectedLength*: int
    replacementStart*, replacementLength*: int

  HostTextInputState* = object
    valid*: bool
    text*: string
    selectedStart*, selectedLength*, markedStart*, markedLength*: int
    caret*: Rect

  HostWindowCallbacks* = object
    onCloseRequest*: proc(): bool {.closure.}
      ## The user asked the host window to close through the window manager
      ## (close button, alt+f4). Return false to keep the window open; without
      ## the hook, or returning true, the window closes.
    onClose*: proc() {.closure.}
    onResize*: proc() {.closure.}
    onMove*: proc(pos: Point) {.closure.}
    onMouseButton*: proc(event: events.MouseEvent, pressed: bool) {.closure.}
    onMouseCancelled*: proc() {.closure.}
    onMouseMove*: proc(event: events.MouseEvent, dragging: bool) {.closure.}
    onScroll*: proc(event: events.ScrollEvent) {.closure.}
    onKey*: proc(event: HostKeyEvent) {.closure.}
    onTextInput*: proc(text: string) {.closure.}
    onTextComposition*: proc(event: HostTextComposition) {.closure.}
    onTextUnmark*: proc() {.closure.}
    onTextInputState*: proc(): HostTextInputState {.closure.}
    onRender*: proc() {.closure.}
    onFocusChanged*: proc(focused: bool) {.closure.}
    onPopupDone*: proc() {.closure.}

  ThreadHostId* = uint64

  ThreadHostEventKind* = enum
    theRendered
    theRenderUpdateRejected
    theRenderTargetReleased

  ThreadHostEvent* = object
    kind*: ThreadHostEventKind
    renderCount*: Natural
    renderId*: uint64
    resizeCompletionExpired*: bool
    deferredScrollPresentation*: bool
      ## The scene lease is acknowledged and the newest retained scene needs
      ## an idle presentation if input stops.
    when devControlAvailable:
      capture*: RenderCapture

  ThreadHostEventQueueObj = object
    lock: Lock
    pending: Deque[ThreadHostEvent]
    lockReady: bool
    eventLoopWaker: siwinshim.EventLoopWaker

  ThreadHostEventQueue* = object
    raw: SharedPtr[ThreadHostEventQueueObj]

  PendingFrame = object
    token: siwinshim.Frame

  ThreadRenderSnapshot* = object
    renders*: Renders
    logicalSize*: Size
    pixelScale*: float32
      ## The window's device pixels per point when the frame was submitted.
    renderId*: uint64
    targetGeneration*: uint64
    frame: PendingFrame
    usesFragments*: bool
    sceneUpdate*: RenderSceneUpdate
    scrollSerial: uint64
    when devControlAvailable:
      captureNextFrame*: uint64
      captureFirstRenderId: uint64

  ThreadRenderSnapshotStatus* = enum
    trssAccepted
    trssStaleTarget
    trssStaleRender
    trssSceneGap

  ThreadScrollUpdate = object
    position: RenderScrollPosition
    serial, targetGeneration, sceneIdentity, sceneGeneration: uint64

  ThreadHostChannels* = object
    events*: ThreadHostEventQueue
    renders*: RChan[ThreadRenderSnapshot]
    scrolls: RChan[ThreadScrollUpdate]

  ThreadRendererCommandKind* = enum
    trcAttachRenderHost
    trcDetachRenderHost
    trcQuit

  ThreadRendererCommand* = object
    kind*: ThreadRendererCommandKind
    renderHost*: ThreadRendererHost
    hostId*: ThreadHostId

  ThreadRendererClient* = ref object
    commands: RChan[ThreadRendererCommand]
    wakeups: RChan[bool]
    threadId: Atomic[int]
    running: Atomic[bool]
    finished: Atomic[bool]

  ThreadRenderResourceLease = object
    renderId: uint64
    resources: RenderResourceManifest
    scene: RenderScene
    sceneIdentity: uint64
    sceneGeneration: uint64

  ThreadHostClient* = ref object
    id*: ThreadHostId
    channels*: ThreadHostChannels
    renderRequested*: bool
    renderCount*: Natural
    nextRenderId: uint64
    renderTargetAttached: bool
    renderTargetReleasePending: bool
    targetGeneration: uint64
    scrollSerial: uint64
    acknowledgedSceneIdentity: uint64
    acknowledgedSceneGeneration: uint64
    forceFullSceneUpdate: bool
    activeResources: RenderResourceManifest
    pendingResources: Deque[ThreadRenderResourceLease]
    rendererWakeups: RChan[bool]
    when devControlAvailable:
      captureNextFrame: uint64
      captureFirstRenderId: uint64

  HostWindow* = ref object
    xNativeWindow: SiwinWindow
    xRenderer: figrender.FigRenderer[siwinshim.SiwinRenderBackend]
    xPresentationTarget: siwinshim.SiwinPresentationTarget
    xAutoScale: bool
    xCallbacks: HostWindowCallbacks
    xEventDelegate: BackRef[Responder]
    xReady: bool
    xOwnerKey: pointer
    xRenderRequested: bool
    xRenderCount: Natural
    xHasUiScaleOverride: bool
    xPopupWindowsUnavailable: bool
      ## Set when the platform refused a native popup parented to this window.
    xUiScaleOverride: float32
    xTransparent: bool
    xSoftwareRendering: bool
    xRenderEvent: siwinshim.RenderEvent
    xResources: RenderResourceManager
    when devControlAvailable:
      captureNextFrame: uint64
      capturedFrame: RenderCapture

  ThreadRendererHost = ref object
    id: ThreadHostId
    renderer: figrender.FigRenderer[siwinshim.SiwinRenderBackend]
    resources: RenderResourceManager
    channels: ThreadHostChannels
    lastRenders: Renders
    lastRenderId: uint64
    targetGeneration: uint64
    logicalSize: Size
    pixelScale: float32
    transparent: bool
    renderCount: Natural
    lastScene: RenderScene
    lastSceneIdentity: uint64
    lastSceneGeneration: uint64
    sceneScrollSerial: uint64
    scrollOverrides: Table[RenderViewId, ThreadScrollUpdate]
    lastPresentedScroll: ThreadScrollUpdate
    lastScrollPresentation: MonoTime
    lastFragmentResources: RenderResourceSnapshot
    when devControlAvailable:
      captureNextFrame: uint64
      lastCaptureFirstRenderId: uint64

  ThreadRenderer* = ref object
    commands: RChan[ThreadRendererCommand]
    wakeups: RChan[bool]
    hosts: Table[ThreadHostId, ThreadRendererHost]
    running: bool

  ThreadRendererStart = object
    renderer: ThreadRenderer
    threadId: ptr Atomic[int]
    finished: ptr Atomic[bool]

  ThreadRendererRuntime* = object
    renderer: ThreadRenderer
    client*: ThreadRendererClient
    worker: Thread[ThreadRendererStart]
    started: bool

  NativePasteboardProvider = ref object of DynamicAgent
    xHost: HostWindow
    xTypes: seq[string]
    xItems: Table[string, PasteboardItem]
    xItemsReady: bool
    xChangeCount: int
    xHostChangeCount: int
    xObservedHostChangeCount: int
    xHasObservedHostChangeCount: bool
    xHostFingerprint: string
    xHasHostFingerprint: bool

  NativeWorkspaceProvider = ref object of DynamicAgent

  NativePasteboardPayload = ref object of RootObj
    items: Table[string, PasteboardItem]

proc `=copy`(dest: var PendingFrame, source: PendingFrame) {.error.}

proc `=destroy`(frame: PendingFrame) {.raises: [].} =
  # The queue can replace a snapshot before the worker sees it. Cancelling a
  # finished frame is harmless, and dropping an unfinished one releases Siwin.
  frame.token.cancel()
  `=destroy`(frame.token)

proc `=destroy`(queue: ThreadHostEventQueueObj) {.raises: [].} =
  let queuePtr = addr(queue)
  if queuePtr.lockReady:
    deinitLock(queuePtr.lock)
  `=destroy`(queuePtr.pending)
  `=destroy`(queuePtr.eventLoopWaker)

var
  hostWindows {.threadvar.}: Table[pointer, HostWindow]
  hostWindowsReady {.threadvar.}: bool
  nativePasteboardProvider {.threadvar.}: NativePasteboardProvider

const NativeImagePngType = "image/png"
const
  UiScaleEnv* = "UISCALE"
  NimKitUiScaleEnv* = "NIMKIT_UI_SCALE"
  NimKitCompactUiScaleEnv* = "NIMKIT_UISCALE"
  MerendaUiScaleEnv* = "MERENDA_UISCALE"
  FigDrawLegacyUiScaleEnv* = "HDI"
  UiScaleEnvVars* = [
    NimKitUiScaleEnv, NimKitCompactUiScaleEnv, MerendaUiScaleEnv, UiScaleEnv,
    FigDrawLegacyUiScaleEnv,
  ]

const
  ThreadRendererCommandCapacity = 256
  ThreadRenderCapacity = 2
  ThreadRendererWakeCapacity = 1

proc sendMoved[T](channel: RChan[T], value: sink T) =
  var payload = unsafeIsolate(ensureMove value)
  when compileOption("mm", "orc"):
    # Cyclic-capable refs may still be registered with this thread's ORC
    # collector. Clear those registrations after assembling exclusive ownership
    # and before the receiver can access the payload. Commands are infrequent;
    # acyclic frame snapshots do not need a collection on every submission.
    GC_runOrc()
  channel.send(ensureMove payload)

proc wakeRenderer(channel: RChan[bool]) =
  # Work remains in its owning queue, so one coalesced notification is enough.
  discard channel.trySend(true)

proc sendCommand(renderer: ThreadRendererClient, command: sink ThreadRendererCommand) =
  renderer.commands.sendMoved(ensureMove command)
  renderer.wakeups.wakeRenderer()

proc pushLatest[T](channel: RChan[T], value: sink T) =
  channel.push(unsafeIsolate(ensureMove value))

proc newThreadHostEventQueue*(): ThreadHostEventQueue =
  result.raw = newSharedPtr(ThreadHostEventQueueObj)
  result.raw[].pending = initDeque[ThreadHostEvent]()
  initLock(result.raw[].lock)
  result.raw[].lockReady = true

proc post*(queue: ThreadHostEventQueue, event: sink ThreadHostEvent) =
  if queue.raw.isNil:
    return
  withLock queue.raw[].lock:
    var coalesce =
      event.kind == theRendered and queue.raw[].pending.len > 0 and
      queue.raw[].pending.peekLast().kind == event.kind
    when devControlAvailable:
      if coalesce:
        coalesce =
          event.capture.id == 0 and queue.raw[].pending.peekLast().capture.id == 0
    if coalesce:
      queue.raw[].pending[^1] = ensureMove event
    else:
      queue.raw[].pending.addLast(ensureMove event)
    queue.raw[].eventLoopWaker.wake()

proc installNativeEventLoopWaker*(queue: ThreadHostEventQueue) =
  if queue.raw.isNil:
    return
  let eventLoopWaker = nativeGlobals().eventLoopWaker()
  nativeEventLoopWakerInstalled = true
  withLock queue.raw[].lock:
    queue.raw[].eventLoopWaker = eventLoopWaker

proc installNativeEventLoopWaker*(host: ThreadHostClient) =
  if not host.isNil:
    host.channels.events.installNativeEventLoopWaker()

proc poll*(queue: ThreadHostEventQueue, event: var ThreadHostEvent): bool =
  if queue.raw.isNil:
    return
  withLock queue.raw[].lock:
    if queue.raw[].pending.len > 0:
      event = queue.raw[].pending.popFirst()
      result = true

proc run*(renderer: ThreadRenderer)

proc newThreadRenderer*(): tuple[renderer: ThreadRenderer, client: ThreadRendererClient] =
  let
    commands = newRChan[ThreadRendererCommand](ThreadRendererCommandCapacity)
    wakeups = newRChan[bool](ThreadRendererWakeCapacity)
  result.renderer = ThreadRenderer(
    commands: commands,
    wakeups: wakeups,
    hosts: initTable[ThreadHostId, ThreadRendererHost](),
  )
  result.client = ThreadRendererClient(commands: commands, wakeups: wakeups)
  result.client.threadId.store(-1, moRelaxed)
  result.client.running.store(false, moRelaxed)
  result.client.finished.store(true, moRelaxed)

when defined(macosx) or defined(ios):
  type QosClass {.importc: "qos_class_t", header: "<pthread/qos.h>".} = cuint

  let qosClassUserInteractive {.
    importc: "QOS_CLASS_USER_INTERACTIVE", header: "<pthread/qos.h>"
  .}: QosClass

  proc pthreadSetQosClassSelf(
    qos: QosClass, relativePriority: cint
  ): cint {.importc: "pthread_set_qos_class_self_np", header: "<pthread/qos.h>".}

proc useInteractiveThreadPriority() =
  ## Keep interactive frames responsive when builds compete for CPU time.
  when defined(macosx) or defined(ios):
    discard pthreadSetQosClassSelf(qosClassUserInteractive, 0)

proc runThreadRenderer(start: ThreadRendererStart) {.thread.} =
  useInteractiveThreadPriority()
  {.cast(gcsafe).}:
    start.threadId[].store(getThreadId(), moRelease)
    try:
      start.renderer.run()
    finally:
      figrender.clearThreadTextCaches()
      start.threadId[].store(-1, moRelease)
      start.finished[].store(true, moRelease)

proc newThreadRendererRuntime*(): ThreadRendererRuntime =
  let pair = newThreadRenderer()
  result.renderer = pair.renderer
  result.client = pair.client

proc start*(runtime: var ThreadRendererRuntime) =
  if runtime.started or runtime.renderer.isNil:
    return
  runtime.client.finished.store(false, moRelaxed)
  var start = ThreadRendererStart(
    renderer: move runtime.renderer,
    threadId: addr runtime.client.threadId,
    finished: addr runtime.client.finished,
  )
  createThread(runtime.worker, runThreadRenderer, move start)
  runtime.started = true
  runtime.client.running.store(true, moRelease)

proc stop*(runtime: var ThreadRendererRuntime) =
  if runtime.started and runtime.client.running.load(moAcquire):
    runtime.client.running.store(false, moRelease)
    runtime.client.sendCommand(ThreadRendererCommand(kind: trcQuit))

proc join*(runtime: var ThreadRendererRuntime) =
  if runtime.started:
    runtime.worker.joinThread()
    runtime.started = false

proc rendererThreadId*(client: ThreadRendererClient): int =
  if client.isNil:
    return -1
  client.threadId.load(moAcquire)

proc isRunning*(client: ThreadRendererClient): bool =
  not client.isNil and client.running.load(moAcquire)

proc hasFinished*(client: ThreadRendererClient): bool =
  ## True only after the worker has released all renderer state.
  client.isNil or client.finished.load(moAcquire)

# Frame traces identify hosts across all render threads in the process.
var lastHostId: Atomic[ThreadHostId]

proc newThreadHostClient*(renderer: ThreadRendererClient): ThreadHostClient =
  if renderer.isNil:
    return nil
  result = ThreadHostClient(
    id: lastHostId.fetchAdd(1, moRelaxed) + 1,
    channels: ThreadHostChannels(
      events: newThreadHostEventQueue(),
      renders: newRChan[ThreadRenderSnapshot](ThreadRenderCapacity),
      scrolls: newRChan[ThreadScrollUpdate](1),
    ),
    rendererWakeups: renderer.wakeups,
    pendingResources: initDeque[ThreadRenderResourceLease](),
    targetGeneration: 1,
    forceFullSceneUpdate: true,
  )

proc scrollSerial*(host: ThreadHostClient): uint64 =
  if not host.isNil:
    result = host.scrollSerial

proc publishScrollPosition*(
    host: ThreadHostClient,
    scene: RenderScene,
    position: RenderScrollPosition,
    immediate: bool,
) =
  if host.isNil or not host.renderTargetAttached:
    return
  inc host.scrollSerial
  var update = ThreadScrollUpdate(
    serial: host.scrollSerial,
    targetGeneration: host.targetGeneration,
    position: position,
  )
  if immediate and scene.coversScrollPosition(position):
    update.sceneIdentity = scene.sceneIdentity()
    update.sceneGeneration = scene.frameGeneration()
    recordTerminalTrace("scroll-publish", host.id, update.serial)
  host.channels.scrolls.push(isolate(move update))
  host.rendererWakeups.wakeRenderer()

proc submitRenders*(
    host: ThreadHostClient,
    renders: sink Renders,
    logicalSize: Size,
    resources: sink RenderResourceManifest = nil,
    pixelScale = figUiScale(),
): bool {.discardable.} =
  ## Queues a frame for the render thread. `pixelScale` defaults to the scale
  ## of the window whose geometry was synchronized last.
  if host.isNil or renders.isNil:
    return false
  inc host.nextRenderId
  let renderId = host.nextRenderId
  host.pendingResources.addLast(
    ThreadRenderResourceLease(renderId: renderId, resources: ensureMove resources)
  )
  host.channels.renders.pushLatest(
    ThreadRenderSnapshot(
      renders: ensureMove renders,
      logicalSize: logicalSize,
      pixelScale: pixelScale,
      renderId: renderId,
      targetGeneration: host.targetGeneration,
    )
  )
  host.rendererWakeups.wakeRenderer()
  host.renderRequested = true
  true

proc acknowledgeRender*(host: ThreadHostClient, renderId: uint64) =
  if host.isNil or renderId == 0:
    return
  if renderId >= host.nextRenderId:
    host.renderRequested = false
  while host.pendingResources.len > 0 and
      host.pendingResources.peekFirst().renderId <= renderId:
    var lease = host.pendingResources.popFirst()
    host.activeResources = move lease.resources
    if not lease.scene.isNil:
      lease.scene.acknowledgeRenderGeneration(lease.sceneGeneration)
      host.acknowledgedSceneIdentity = lease.sceneIdentity
      host.acknowledgedSceneGeneration = lease.sceneGeneration
      host.forceFullSceneUpdate = false

proc acknowledgeQueuedRenders(host: ThreadHostClient) =
  # Cocoa can deliver several resize callbacks, and animations several frames,
  # before the application pumps the result queue. Advance the leases now so
  # the next update starts from the newest rendered generation, and leave event
  # delivery to the pump.
  let queue = host.channels.events
  if queue.raw.isNil:
    return
  var renderId: uint64
  withLock queue.raw[].lock:
    for event in queue.raw[].pending:
      # The pump must process rejection and target changes in order.
      if event.kind != theRendered:
        break
      renderId = event.renderId
  host.acknowledgeRender(renderId)

proc submitRenderScene*(
    host: ThreadHostClient,
    scene: RenderScene,
    logicalSize: Size,
    pixelScale = figUiScale(),
    frame: siwinshim.Frame = default(siwinshim.Frame),
    scrollSerial = 0'u64,
): bool {.discardable.} =
  ## Submits a cumulative, independently owned fragment update. `pixelScale`
  ## defaults to the scale of the window whose geometry was synchronized last.
  ## Pass the current Siwin frame to delay presentation until the worker
  ## replies. During a live resize, Siwin then presents the worker's frame
  ## inside the native resize.
  if host.isNil or scene.isNil:
    frame.cancel()
    return false

  host.acknowledgeQueuedRenders()

  inc host.nextRenderId
  let
    renderId = host.nextRenderId
    sceneIdentity = scene.sceneIdentity()
    sceneGeneration = scene.frameGeneration()
  recordTerminalTrace("submit-start", host.id, renderId)
  var update = scene.newRenderSceneUpdate(
    host.acknowledgedSceneIdentity, host.acknowledgedSceneGeneration,
    host.forceFullSceneUpdate,
  )
  host.pendingResources.addLast(
    ThreadRenderResourceLease(
      renderId: renderId,
      resources: scene.renderResources(),
      scene: scene,
      sceneIdentity: sceneIdentity,
      sceneGeneration: sceneGeneration,
    )
  )
  var snapshot = ThreadRenderSnapshot(
    logicalSize: logicalSize,
    pixelScale: pixelScale,
    renderId: renderId,
    targetGeneration: host.targetGeneration,
    frame: PendingFrame(token: frame),
    usesFragments: true,
    sceneUpdate: ensureMove update,
    scrollSerial: scrollSerial,
  )
  when devControlAvailable:
    # A newer resize snapshot can replace this one before it reaches the worker.
    snapshot.captureNextFrame = host.captureNextFrame
    snapshot.captureFirstRenderId = host.captureFirstRenderId
  frame.delay()
  host.channels.renders.pushLatest(ensureMove snapshot)
  host.rendererWakeups.wakeRenderer()
  host.renderRequested = true
  recordTerminalTrace("submit-end", host.id, renderId)
  true

proc rejectRenderUpdate*(host: ThreadHostClient, renderId: uint64) =
  ## Drops rejected leases and forces the next fragment submission to be full.
  if host.isNil:
    return
  while host.pendingResources.len > 0 and
      host.pendingResources.peekFirst().renderId <= renderId:
    discard host.pendingResources.popFirst()
  host.acknowledgedSceneIdentity = 0
  host.acknowledgedSceneGeneration = 0
  host.forceFullSceneUpdate = true
  host.renderRequested = false

proc clearRenderResources*(host: ThreadHostClient) =
  if host.isNil:
    return
  host.activeResources = nil
  host.pendingResources.clear()
  host.acknowledgedSceneIdentity = 0
  host.acknowledgedSceneGeneration = 0
  host.forceFullSceneUpdate = true

proc pollEvent*(host: ThreadHostClient, event: var ThreadHostEvent): bool =
  if host.isNil or not host.channels.events.poll(event):
    return false
  when devControlAvailable:
    if event.kind == theRendered and event.capture.id == host.captureNextFrame and
        event.renderId >= host.captureFirstRenderId:
      host.captureNextFrame = 0
  true

proc pollLatestRender*(
    channels: ThreadHostChannels, snapshot: var ThreadRenderSnapshot
): bool =
  var pending: ThreadRenderSnapshot
  while channels.renders.tryRecv(pending):
    snapshot = move pending
    result = true

func status*(
    snapshot: ThreadRenderSnapshot,
    targetGeneration, lastRenderId, sceneIdentity, sceneGeneration: uint64,
): ThreadRenderSnapshotStatus =
  ## Validates target and scene ordering before a renderer mutates its replica.
  if snapshot.targetGeneration != targetGeneration:
    return trssStaleTarget
  if snapshot.renderId <= lastRenderId:
    return trssStaleRender
  if snapshot.usesFragments and
      not snapshot.sceneUpdate.canApply(sceneIdentity, sceneGeneration):
    return trssSceneGap
  trssAccepted

type UiScaleOverride* = object
  envName*: string
  scale*: float32

proc ensureHostRegistry() =
  if not hostWindowsReady:
    hostWindows = initTable[pointer, HostWindow]()
    hostWindowsReady = true

proc uiScaleOverrideFromEnv*(): Option[UiScaleOverride] =
  for envName in UiScaleEnvVars:
    if not envOverrideAllowed(envName):
      continue
    let value = getEnv(envName).strip()
    if value.len == 0:
      continue
    let scale = value.parseFloat().float32
    if scale <= 0.0'f32 or scale != scale or scale > float32.high:
      let message = envName & " must be a finite number greater than zero"
      raise newException(ValueError, message)
    return some(UiScaleOverride(envName: envName, scale: scale))
  none(UiScaleOverride)

proc validatedUiScale*(scale: float32): float32 =
  if scale <= 0.0'f32 or scale != scale or scale > float32.high:
    raise newException(ValueError, "UI scale must be a finite number greater than zero")
  scale

proc currentUiScale*(): float32 =
  max(figUiScale(), 0.0001'f32)

proc nativePixels(value: float32, scale: float32): int32 =
  max((max(value, 1.0'f32) * scale).round().int32, 1)

proc nativeWindowSize(frameSize: Size, scale: float32): IVec2 =
  ivec2(nativePixels(frameSize.width, scale), nativePixels(frameSize.height, scale))

when declared(siwinshim.WindowVisualCapability):
  func nativeCoordinate(value, scale: float32): int32 =
    let scaled = value.float64 * scale.float64
    if scaled <= int32.low.float64:
      return int32.low
    if scaled >= int32.high.float64:
      return int32.high
    round(scaled).int32

  func nativeExtent(value, scale: float32): int32 =
    max(nativeCoordinate(value, scale), 1'i32)

  func toNativeMaterial(material: BackdropMaterial): siwinshim.WindowBackdropMaterial =
    case material
    of bmDefault: siwinshim.wbmDefault
    of bmLight: siwinshim.wbmLight
    of bmDark: siwinshim.wbmDark
    of bmTitlebar: siwinshim.wbmTitlebar
    of bmSidebar: siwinshim.wbmSidebar
    of bmHud: siwinshim.wbmHud
    of bmPopover: siwinshim.wbmPopover

  func nativeRegion(
      region: Rect, horizontalScale, verticalScale: float32
  ): siwinshim.WindowVisualRegion =
    siwinshim.WindowVisualRegion(
      pos: ivec2(
        region.origin.x.nativeCoordinate(horizontalScale),
        region.origin.y.nativeCoordinate(verticalScale),
      ),
      size: ivec2(
        region.size.width.nativeExtent(horizontalScale),
        region.size.height.nativeExtent(verticalScale),
      ),
    )

proc nativeWindowLimit(value, scale: float32): int32 =
  let scaled = value * scale
  if scaled <= 0.0'f32 or scaled >= int32.high.float32:
    return 0
  max(scaled.round().int32, 1)

proc overrideScale(override: Option[UiScaleOverride]): float32 =
  if override.isSome:
    override.get().scale
  else:
    1.0'f32

proc configureHostUiScale(host: HostWindow, override: Option[UiScaleOverride]) =
  if override.isSome:
    host.xHasUiScaleOverride = true
    host.xUiScaleOverride = override.get().scale
    host.xAutoScale = false
    setFigUiScale(host.xUiScaleOverride)
  elif not host.xNativeWindow.isNil:
    host.xAutoScale = host.xNativeWindow.configureUiScale()

proc configuredUiScale(host: HostWindow): float32 =
  if host.xHasUiScaleOverride:
    return host.xUiScaleOverride
  if host.xNativeWindow.isNil:
    return 1.0'f32
  max(host.xNativeWindow.contentScale(), 1.0'f32)

proc usesScaledBackingSize(host: HostWindow, window: SiwinWindow): bool =
  if window.isNil:
    return false
  if host.xHasUiScaleOverride:
    return true
  let scale = host.configuredUiScale()
  when defined(windows):
    scale != 1.0'f32
  elif defined(linux) or defined(bsd):
    # X11 size setters use backing pixels. Wayland size setters use logical
    # surface units even though their reported render size is in backing pixels.
    scale != 1.0'f32 and window.siwinDisplayServerName() == "x11"
  else:
    scale != 1.0'f32 and not window.inputUsesBackingPixels()

proc logicalSizeForBacking(host: HostWindow, window: SiwinWindow): Vec2 =
  let
    scale = host.configuredUiScale()
    backing = window.backingSize()
  vec2(backing.x.float32 / scale, backing.y.float32 / scale)

proc nativeWindowKey(nativeWindow: SiwinWindow): pointer =
  cast[pointer](nativeWindow)

proc registerHost(host: HostWindow) =
  if host.xNativeWindow.isNil:
    return
  ensureHostRegistry()
  host.xOwnerKey = host.xNativeWindow.nativeWindowKey
  hostWindows[host.xOwnerKey] = host

proc unregisterHost(host: HostWindow) =
  if host.xOwnerKey.isNil:
    return
  ensureHostRegistry()
  hostWindows.del(host.xOwnerKey)
  host.xOwnerKey = nil

proc hostReady(host: HostWindow): bool =
  not host.isNil and host.xReady and not host.xNativeWindow.isNil

proc firstReadyHost(): HostWindow =
  ensureHostRegistry()
  for host in hostWindows.values:
    if host.hostReady:
      return host

proc clipboardText(clipboard: siwinClipboards.Clipboard): string =
  let content = clipboard.content(siwinClipboards.ClipboardContentKind.text)
  case content.kind
  of siwinClipboards.ClipboardContentKind.text: content.text
  else: ""

proc clipboardFiles(clipboard: siwinClipboards.Clipboard): seq[string] =
  let content = clipboard.content(siwinClipboards.ClipboardContentKind.files)
  case content.kind
  of siwinClipboards.ClipboardContentKind.files:
    content.files
  else:
    @[]

proc clipboardData(clipboard: siwinClipboards.Clipboard, mimeType: string): string =
  let content = clipboard.content(siwinClipboards.ClipboardContentKind.other, mimeType)
  case content.kind
  of siwinClipboards.ClipboardContentKind.other: content.data
  else: ""

proc `clipboardText=`(clipboard: siwinClipboards.Clipboard, value: string) =
  type TextClipboardPayload = ref object of RootObj
    value: string

  var content: siwinClipboards.ClipboardConvertableContent
  content.data = TextClipboardPayload(value: value)
  content.converters.add siwinClipboards.ClipboardContentConverter(
    kind: siwinClipboards.ClipboardContentKind.text,
    f: proc(
        data: ref RootObj, kind: siwinClipboards.ClipboardContentKind, mimeType: string
    ): siwinClipboards.ClipboardContent =
      siwinClipboards.ClipboardContent(
        kind: siwinClipboards.ClipboardContentKind.text,
        text: TextClipboardPayload(data).value,
      ),
  )
  clipboard.content = content

proc readyHost(provider: NativePasteboardProvider): HostWindow =
  if not provider.xHost.hostReady:
    provider.xHost = firstReadyHost()
  provider.xHost

proc ensureItems(provider: NativePasteboardProvider) =
  if provider.xItemsReady:
    return
  provider.xItems = initTable[string, PasteboardItem]()
  provider.xItemsReady = true

proc addType(provider: NativePasteboardProvider, kind: string) =
  if kind.len == 0:
    return
  if kind notin provider.xTypes:
    provider.xTypes.add kind

proc addType(types: var seq[string], kind: string) =
  if kind.len > 0 and kind notin types:
    types.add kind

proc hostReportedChangeCount(provider: NativePasteboardProvider): Option[int] =
  discard provider
  when defined(macosx) and not defined(ios):
    let pasteboard = NSPasteboard.generalPasteboard()
    if pasteboard != nil:
      return some(pasteboard.changeCount().int)
  none(int)

proc hostClipboardFingerprint(provider: NativePasteboardProvider): Option[string] =
  let host = provider.readyHost()
  if not host.hostReady:
    return none(string)
  let clipboard = host.xNativeWindow.clipboard
  var parts: seq[string]

  let text = clipboard.clipboardText
  if text.len > 0:
    parts.add "text=" & text

  for filePath in clipboard.clipboardFiles:
    parts.add "file=" & filePath

  for mimeType in clipboard.availableMimeTypes:
    parts.add "mime=" & mimeType & "=" & clipboard.clipboardData(mimeType)

  some(parts.join("\x1F"))

proc syntheticHostChangeCount(provider: NativePasteboardProvider): Option[int] =
  let fingerprint = provider.hostClipboardFingerprint()
  if fingerprint.isNone:
    return none(int)
  let value = fingerprint.get()
  if not provider.xHasHostFingerprint:
    provider.xHostFingerprint = value
    provider.xHasHostFingerprint = true
  elif value != provider.xHostFingerprint:
    provider.xHostFingerprint = value
    inc provider.xHostChangeCount
  some(provider.xHostChangeCount)

proc currentHostChangeCount(provider: NativePasteboardProvider): Option[int] =
  let reported = provider.hostReportedChangeCount()
  if reported.isSome:
    return reported
  provider.syntheticHostChangeCount()

proc clearHostBackedCache(provider: NativePasteboardProvider) =
  provider.ensureItems()
  provider.xTypes.setLen(0)
  provider.xItems.clear()

proc syncExternalHostChanges(provider: NativePasteboardProvider): Option[int] =
  let count = provider.currentHostChangeCount()
  if count.isNone:
    return none(int)
  let value = count.get()
  if not provider.xHasObservedHostChangeCount:
    provider.xObservedHostChangeCount = value
    provider.xHasObservedHostChangeCount = true
  elif value != provider.xObservedHostChangeCount:
    provider.xObservedHostChangeCount = value
    provider.clearHostBackedCache()
  some(value)

proc observeHostChangeCount(provider: NativePasteboardProvider) =
  let count = provider.currentHostChangeCount()
  if count.isSome:
    provider.xObservedHostChangeCount = count.get()
    provider.xHasObservedHostChangeCount = true

proc hostTypes(provider: NativePasteboardProvider): seq[string] =
  let host = provider.readyHost()
  if not host.hostReady:
    return @[]
  let clipboard = host.xNativeWindow.clipboard
  if clipboard.clipboardText.len > 0:
    result.addType(PasteboardTypeString)
  if clipboard.clipboardFiles.len > 0:
    result.addType(PasteboardTypeFile)
    result.addType(PasteboardTypeUrl)
  for mimeType in clipboard.availableMimeTypes:
    case mimeType
    of NativeImagePngType:
      result.addType(PasteboardTypeImage)
    of "public.utf8-plain-text", "NSStringPboardType", "text/plain":
      result.addType(PasteboardTypeString)
    of "text/uri-list":
      result.addType(PasteboardTypeFile)
      result.addType(PasteboardTypeUrl)
    else:
      result.addType(mimeType)

proc copyItems(provider: NativePasteboardProvider): Table[string, PasteboardItem] =
  provider.ensureItems()
  result = initTable[string, PasteboardItem]()
  for kind, item in provider.xItems:
    result[kind] = item.copyPasteboardItem()

proc itemForPayload(
    data: ref RootObj, kind: string, fallbackKind = ""
): PasteboardItem =
  if data.isNil:
    return PasteboardItem(kind: pikNone)
  let payload = NativePasteboardPayload(data)
  if kind in payload.items:
    return payload.items[kind].copyPasteboardItem()
  if fallbackKind.len > 0 and fallbackKind in payload.items:
    return payload.items[fallbackKind].copyPasteboardItem()
  PasteboardItem(kind: pikNone)

proc payloadFiles(data: ref RootObj): seq[string] =
  if data.isNil:
    return @[]
  let payload = NativePasteboardPayload(data)
  for item in payload.items.values:
    case item.kind
    of pikFile:
      if item.filePath.len > 0:
        result.add item.filePath
    of pikUrl:
      if item.url.startsWith("file://"):
        result.add item.url.substr("file://".len)
    else:
      discard

proc payloadOtherData(data: ref RootObj, mimeType: string): string =
  let item =
    if mimeType == NativeImagePngType:
      itemForPayload(data, PasteboardTypeImage)
    else:
      itemForPayload(data, mimeType, PasteboardTypeData)
  case item.kind
  of pikData:
    item.data
  of pikUrl:
    item.url
  of pikFile:
    item.filePath
  of pikString:
    item.stringValue
  of pikImage:
    let pixels = item.image.pixels()
    if pixels.isNil:
      ""
    else:
      pixels.encodePng()
  else:
    ""

proc addClipboardConverter(
    content: var siwinClipboards.ClipboardConvertableContent,
    kind: siwinClipboards.ClipboardContentKind,
    mimeType = "",
) =
  for entry in content.converters:
    if entry.kind == kind and entry.mimeType == mimeType:
      return
  content.converters.add siwinClipboards.ClipboardContentConverter(
    kind: kind,
    mimeType: mimeType,
    f: proc(
        data: ref RootObj, kind: siwinClipboards.ClipboardContentKind, mimeType: string
    ): siwinClipboards.ClipboardContent =
      case kind
      of siwinClipboards.ClipboardContentKind.text:
        let item = itemForPayload(data, PasteboardTypeString)
        siwinClipboards.ClipboardContent(
          kind: siwinClipboards.ClipboardContentKind.text,
          text: if item.kind == pikString: item.stringValue else: "",
        )
      of siwinClipboards.ClipboardContentKind.files:
        siwinClipboards.ClipboardContent(
          kind: siwinClipboards.ClipboardContentKind.files, files: payloadFiles(data)
        )
      of siwinClipboards.ClipboardContentKind.other:
        siwinClipboards.ClipboardContent(
          kind: siwinClipboards.ClipboardContentKind.other,
          mimeType: mimeType,
          data: payloadOtherData(data, mimeType),
        ),
  )

proc publishHostClipboard(provider: NativePasteboardProvider) =
  let host = provider.readyHost()
  if not host.hostReady:
    return
  provider.ensureItems()
  var content: siwinClipboards.ClipboardConvertableContent
  content.data = NativePasteboardPayload(items: provider.copyItems())
  if PasteboardTypeString in provider.xItems and
      provider.xItems[PasteboardTypeString].kind == pikString:
    content.addClipboardConverter(siwinClipboards.ClipboardContentKind.text)

  var hasFileItem = false
  for item in provider.xItems.values:
    if item.kind == pikFile or item.kind == pikUrl and item.url.startsWith("file://"):
      hasFileItem = true
  if hasFileItem:
    content.addClipboardConverter(siwinClipboards.ClipboardContentKind.files)

  for kind, item in provider.xItems:
    case item.kind
    of pikData:
      content.addClipboardConverter(siwinClipboards.ClipboardContentKind.other, kind)
    of pikUrl:
      content.addClipboardConverter(siwinClipboards.ClipboardContentKind.other, kind)
    of pikImage:
      content.addClipboardConverter(
        siwinClipboards.ClipboardContentKind.other, NativeImagePngType
      )
      content.addClipboardConverter(siwinClipboards.ClipboardContentKind.other, kind)
    else:
      discard

  if content.converters.len > 0:
    host.xNativeWindow.clipboard.content = content
  else:
    host.xNativeWindow.clipboard.clipboardText = ""

proc storeItem(
    provider: NativePasteboardProvider, kind: string, item: PasteboardItem
): bool =
  if kind.len == 0 or item.kind == pikNone:
    return false
  provider.ensureItems()
  provider.addType(kind)
  provider.xItems[kind] = item.copyPasteboardItem()
  inc provider.xChangeCount
  provider.publishHostClipboard()
  provider.observeHostChangeCount()
  true

proc nativeItemForType(
    provider: NativePasteboardProvider, kind: string
): PasteboardItem =
  let host = provider.readyHost()
  if not host.hostReady or kind.len == 0:
    return PasteboardItem(kind: pikNone)
  let clipboard = host.xNativeWindow.clipboard
  case kind
  of PasteboardTypeString:
    let value = clipboard.clipboardText
    if value.len > 0 or kind in clipboard.availableMimeTypes:
      return initPasteboardStringItem(value)
  of PasteboardTypeFile:
    let files = clipboard.clipboardFiles
    if files.len > 0:
      return initPasteboardFileItem(files[0])
  of PasteboardTypeUrl:
    let url = clipboard.clipboardData(PasteboardTypeUrl)
    if url.len > 0 or PasteboardTypeUrl in clipboard.availableMimeTypes:
      return initPasteboardUrlItem(url)
    let files = clipboard.clipboardFiles
    if files.len > 0:
      return initPasteboardUrlItem("file://" & files[0])
  of PasteboardTypeData:
    let data = clipboard.clipboardData(kind)
    if data.len > 0 or kind in clipboard.availableMimeTypes:
      return initPasteboardDataItem(data)
  of PasteboardTypeImage:
    var data = clipboard.clipboardData(NativeImagePngType)
    if data.len == 0:
      data = clipboard.clipboardData(PasteboardTypeImage)
    if data.len > 0:
      try:
        return initPasteboardImageItem(newImageResourceFromData(data))
      except CatchableError:
        discard
  else:
    let data = clipboard.clipboardData(kind)
    if data.len > 0 or kind in clipboard.availableMimeTypes:
      return initPasteboardDataItem(data)
  PasteboardItem(kind: pikNone)

proc clearStoredItems(provider: NativePasteboardProvider) =
  provider.ensureItems()
  provider.xTypes.setLen(0)
  provider.xItems.clear()
  inc provider.xChangeCount
  provider.publishHostClipboard()
  provider.observeHostChangeCount()

protocol NativePasteboardProviderProtocol of PasteboardProviderProtocol:
  method pasteboardTypes(
      provider: NativePasteboardProvider, pasteboard: Pasteboard
  ): seq[string] =
    discard provider.syncExternalHostChanges()
    provider.ensureItems()
    for kind in provider.xTypes:
      result.addType(kind)
    for kind in provider.hostTypes():
      result.addType(kind)

  method pasteboardChangeCount(
      provider: NativePasteboardProvider, pasteboard: Pasteboard
  ): int =
    let hostCount = provider.syncExternalHostChanges()
    if hostCount.isSome:
      max(provider.xChangeCount, hostCount.get())
    else:
      provider.xChangeCount

  method pasteboardItemForType(
      provider: NativePasteboardProvider, request: PasteboardTypeRequest
  ): PasteboardItem =
    discard provider.syncExternalHostChanges()
    let nativeItem = provider.nativeItemForType(request.kind)
    if nativeItem.kind != pikNone:
      return nativeItem
    provider.ensureItems()
    if request.kind in provider.xItems:
      return provider.xItems[request.kind].copyPasteboardItem()

  method stringForPasteboardType(
      provider: NativePasteboardProvider, request: PasteboardTypeRequest
  ): string =
    discard provider.syncExternalHostChanges()
    let host = provider.readyHost()
    if host.hostReady and request.kind == PasteboardTypeString:
      return host.xNativeWindow.clipboard.clipboardText

  method setStringForPasteboardType(
      provider: NativePasteboardProvider, request: PasteboardStringRequest
  ): bool =
    provider.storeItem(request.kind, initPasteboardStringItem(request.value))

  method setPasteboardItemForType(
      provider: NativePasteboardProvider, request: PasteboardItemRequest
  ): bool =
    provider.storeItem(request.kind, request.item)

  method clearPasteboardContents(
      provider: NativePasteboardProvider, pasteboard: Pasteboard
  ): bool =
    provider.clearStoredItems()
    true

  method releasePasteboard(
      provider: NativePasteboardProvider, pasteboard: Pasteboard
  ): bool =
    provider.clearStoredItems()
    true

when not defined(macosx):
  proc openWithSystemHandler(target: string): bool =
    ## Launch the platform's default handler for `target`.
    when defined(windows):
      let url = newWideCString(target)
      shellExecuteW(0, nil, url, nil, nil, SW_SHOWNORMAL) > 32
    else:
      let
        xdgOpen = findExe("xdg-open")
        gio = findExe("gio")
      if xdgOpen.len > 0:
        discard execCmd(
          xdgOpen.quoteShell() & " " & target.quoteShell() & " >/dev/null 2>&1 &"
        )
        true
      elif gio.len > 0:
        discard execCmd(
          gio.quoteShell() & " open " & target.quoteShell() & " >/dev/null 2>&1 &"
        )
        true
      else:
        false

protocol NativeWorkspaceProviderProtocol of WorkspaceProviderProtocol:
  method workspaceFeatures(
      provider: NativeWorkspaceProvider, workspace: Workspace
  ): WorkspaceFeatures =
    result = {wfOpenUrls}
    when defined(macosx) and not defined(ios):
      result.incl {
        wfOpenFiles, wfRevealFiles, wfLaunchApplications, wfActivateApplications
      }
    when defined(merendaTests):
      if backgroundPresentation():
        result.excl wfOpenUrls

  method workspacePerformOperation(
      provider: NativeWorkspaceProvider, request: WorkspaceOperationRequest
  ): WorkspaceOperationResponse =
    when defined(macosx) and not defined(ios):
      result.handled = true
      let nativeWorkspace = NSWorkspace.sharedWorkspace()
      case request.kind
      of wokOpenUrl:
        let url = NSURL.URLWithString(NSString(request.target))
        result.succeeded = not url.isNil and nativeWorkspace.openURL(url)
      of wokOpenFile:
        let url =
          if request.target.startsWith("file://"):
            NSURL.URLWithString(NSString(request.target))
          else:
            NSURL.fileURLWithPath(NSString(request.target))
        result.succeeded = not url.isNil and nativeWorkspace.openURL(url)
      of wokRevealFile:
        result.succeeded =
          nativeWorkspace.selectFile(NSString(request.target), NSString(""))
      of wokLaunchApplication:
        let url = nativeWorkspace.URLForApplicationWithBundleIdentifier(
          NSString(request.applicationIdentifier)
        )
        result.succeeded = not url.isNil and nativeWorkspace.openURL(url)
      of wokActivateApplication:
        let applications = NSRunningApplication.runningApplicationsWithBundleIdentifier(
          NSString(request.applicationIdentifier)
        )
        if not applications.isNil and applications.len > 0:
          result.succeeded =
            applications[0].activateWithOptions(NSApplicationActivateIgnoringOtherApps)
        else:
          let url = nativeWorkspace.URLForApplicationWithBundleIdentifier(
            NSString(request.applicationIdentifier)
          )
          result.succeeded = not url.isNil and nativeWorkspace.openURL(url)
      if not result.succeeded:
        result.message = "The native workspace could not complete the request"
    else:
      if request.kind == wokOpenUrl:
        result.handled = true
        result.succeeded = request.target.openWithSystemHandler()
        if not result.succeeded:
          result.message = "No system URL handler is installed"

proc newNativeWorkspace*(): Workspace =
  let provider = NativeWorkspaceProvider()
  discard provider.withProtocol(NativeWorkspaceProviderProtocol)
  newWorkspace(DynamicAgent(provider))

proc installNativeClipboardBridge(host: HostWindow) =
  if nativePasteboardProvider.isNil:
    nativePasteboardProvider = NativePasteboardProvider()
    nativePasteboardProvider.ensureItems()
    discard nativePasteboardProvider.withProtocol(NativePasteboardProviderProtocol)
  nativePasteboardProvider.xHost = host
  generalPasteboard().provider = nativePasteboardProvider

proc hostForNativeWindow(nativeWindow: SiwinWindow, fallbackKey: pointer): HostWindow =
  ensureHostRegistry()
  let key = if nativeWindow.isNil: fallbackKey else: nativeWindow.nativeWindowKey
  if key.isNil or key notin hostWindows:
    return nil
  hostWindows[key]

proc toNimkitMouseButton(button: siwinshim.MouseButton): events.MouseButton =
  case button
  of siwinshim.MouseButton.left: events.mbPrimary
  of siwinshim.MouseButton.right: events.mbSecondary
  else: events.mbOther

proc toNimkitModifiers*(
    modifiers: set[siwinshim.ModifierKey], pressed: set[siwinshim.Key] = {}
): set[events.KeyModifier] =
  # Cocoa refreshes modifier flags from the system. Cached key presses can retain
  # modifiers whose release events were intercepted by screenshot capture.
  let pressedKeys: set[siwinshim.Key] =
    when defined(macosx):
      {}
    else:
      pressed
  if siwinshim.ModifierKey.shift in modifiers or
      pressedKeys * {siwinshim.Key.lshift, siwinshim.Key.rshift} != {}:
    result.incl events.kmShift
  if siwinshim.ModifierKey.control in modifiers or
      pressedKeys * {siwinshim.Key.lcontrol, siwinshim.Key.rcontrol} != {}:
    result.incl events.kmControl
  if siwinshim.ModifierKey.alt in modifiers or
      pressedKeys * {siwinshim.Key.lalt, siwinshim.Key.ralt} != {}:
    result.incl events.kmOption
  if siwinshim.ModifierKey.system in modifiers or
      pressedKeys * {siwinshim.Key.lsystem, siwinshim.Key.rsystem} != {}:
    result.incl events.kmCommand

proc toNimkitKey(key: siwinshim.Key): events.Key =
  if key.ord < ord(low(events.Key)) or key.ord > ord(high(events.Key)):
    return events.keyUnknown
  events.Key(key.ord)

proc keyText(key: siwinshim.Key): string =
  case key
  of siwinshim.Key.enter: "\n"
  of siwinshim.Key.tab: "\t"
  else: ""

proc isModifierKey(key: events.Key): bool =
  key in {
    events.keyLeftControl, events.keyRightControl, events.keyLeftShift,
    events.keyRightShift, events.keyLeftOption, events.keyRightOption,
    events.keyLeftCommand, events.keyRightCommand,
  }

proc rawInputToLogical*(rawPos: Vec2, inputSize: IVec2, logicalSize: Vec2): Vec2 =
  if inputSize.x <= 0 or inputSize.y <= 0:
    return rawPos
  if logicalSize.x <= 0.0 or logicalSize.y <= 0.0:
    return rawPos
  vec2(
    rawPos.x * logicalSize.x / inputSize.x.float32,
    rawPos.y * logicalSize.y / inputSize.y.float32,
  )

proc hostLogicalSize(host: HostWindow, window: SiwinWindow): Vec2 =
  if window.isNil:
    return vec2(0.0'f32, 0.0'f32)
  if host.usesScaledBackingSize(window):
    return host.logicalSizeForBacking(window)
  window.logicalSize()

proc nativeMousePoint(host: HostWindow, window: SiwinWindow): Point =
  # siwin mouse.pos is reported in window.size coordinates, which may lag
  # backingSize on Cocoa until resize/backing notifications are delivered.
  let pos =
    rawInputToLogical(window.mouse.pos, window.size(), host.hostLogicalSize(window))
  initPoint(pos.x.float32, pos.y.float32)

proc nativeMousePoint(host: HostWindow, window: SiwinWindow, rawPos: Vec2): Point =
  let pos = rawInputToLogical(rawPos, window.size(), host.hostLogicalSize(window))
  initPoint(pos.x.float32, pos.y.float32)

proc nativeModifiers(window: SiwinWindow): set[events.KeyModifier] =
  toNimkitModifiers(window.keyboard.modifiers, window.keyboard.pressed)

proc visualCapabilities*(host: HostWindow): set[WindowEffectCapability] =
  if not host.hostReady():
    return
  when declared(siwinshim.WindowVisualCapability):
    let capabilities = host.xNativeWindow.visualCapabilities()
    if siwinshim.wvcBackdropBlur in capabilities:
      result.incl wecBackdropBlur
    if siwinshim.wvcBackdropBlurRegion in capabilities:
      result.incl wecBackdropBlurRegions
    if siwinshim.wvcBackdropMaterial in capabilities:
      result.incl wecBackdropMaterial

proc supports*(host: HostWindow, capability: WindowEffectCapability): bool =
  capability in host.visualCapabilities()

proc trySetBackdrop*(host: HostWindow, effect: WindowBackdropEffect): bool =
  if not host.hostReady() or not effect.isValid():
    return false
  if effect.kind != wbekNone and not host.xTransparent:
    return false
  when declared(siwinshim.WindowVisualCapability):
    if effect.kind == wbekNone:
      return host.xNativeWindow.trySetBackdrop(
        siwinshim.WindowBackdropConfig(kind: siwinshim.wbkNone)
      )

    let
      logicalSize = host.xNativeWindow.logicalSize()
      nativeSize = host.xNativeWindow.size()
      horizontalScale =
        if logicalSize.x > 0.0'f32:
          nativeSize.x.float32 / logicalSize.x
        else:
          1.0'f32
      verticalScale =
        if logicalSize.y > 0.0'f32:
          nativeSize.y.float32 / logicalSize.y
        else:
          1.0'f32
    var regions: seq[siwinshim.WindowVisualRegion]
    for region in effect.regions:
      regions.add region.nativeRegion(horizontalScale, verticalScale)

    case effect.kind
    of wbekNone:
      discard
    of wbekBlur:
      result = host.xNativeWindow.trySetBackdrop(siwinshim.initWindowBackdrop(regions))
    of wbekMaterial:
      result = host.xNativeWindow.trySetBackdrop(
        siwinshim.initWindowBackdrop(effect.material.toNativeMaterial(), regions)
      )
  else:
    false

proc clearBackdrop*(host: HostWindow) =
  if host.hostReady():
    discard host.trySetBackdrop(noWindowBackdropEffect())

proc activeMouseButton(window: SiwinWindow): events.MouseButton =
  if siwinshim.MouseButton.left in window.mouse.pressed:
    return events.mbPrimary
  if siwinshim.MouseButton.right in window.mouse.pressed:
    return events.mbSecondary
  if window.mouse.pressed.len > 0:
    return events.mbOther
  return events.mbPrimary

proc isReady*(host: HostWindow): bool =
  host.hostReady

proc isFocused*(host: HostWindow): bool =
  if host.isNil or not host.hostReady:
    return
  host.xNativeWindow.focused()

proc supportsPopupWindows*(host: HostWindow): bool =
  if host.isNil or not host.hostReady:
    return
  when defined(ios) or defined(android) or defined(emscripten) or defined(js) or
      defined(wasm):
    false
  else:
    not host.xNativeWindow.isNil and not host.xPopupWindowsUnavailable

proc nativeWindowOrNil*(host: HostWindow): SiwinWindow =
  host.xNativeWindow

proc rendererOrNil*(
    host: HostWindow
): figrender.FigRenderer[siwinshim.SiwinRenderBackend] =
  host.xRenderer

proc renderRequested*(host: HostWindow): bool =
  host.xRenderRequested

proc renderCount*(host: HostWindow): Natural =
  host.xRenderCount

proc resourceMetrics*(host: HostWindow): RenderResourceMetrics =
  if not host.isNil:
    result = host.xResources.metrics()

proc requestRender*(host: HostWindow) =
  if host.xRenderRequested:
    return
  host.xRenderRequested = true
  if host.isReady and not host.xNativeWindow.isNil:
    host.xNativeWindow.redraw()

proc renderSubmitted*(host: HostWindow) =
  if not host.isNil:
    host.xRenderRequested = false

proc renderingResize*(host: HostWindow): bool =
  ## True while the host renders for a native resize. That frame must be
  ## presented before the resize handler returns, so it appears together with
  ## the new window size instead of exposing stale or blank edges.
  not host.isNil and not host.xRenderEvent.window.isNil and
    host.xRenderEvent.window.renderingResize

proc currentRenderFrame*(host: HostWindow): siwinshim.Frame =
  ## The Siwin frame of the render event being handled. Request it only for a
  ## frame whose presentation Siwin must wait for; a frame that is never
  ## requested costs nothing.
  if not host.isNil:
    result = host.xRenderEvent.frame

proc beginWindowFrame(host: HostWindow): siwinshim.Frame =
  ## Starts a frame on the window's thread. A live-resize frame is delayed and
  ## then finished by FigDraw's `endFrame`, so Siwin presents it inside the
  ## native resize, together with the new window size.
  if host.renderingResize():
    result = host.currentRenderFrame()
    result.delay()
  host.xRenderer.beginFrame()
  if result.renderingResize:
    host.xRenderer.synchronizeNextPresent()

proc contentScale*(host: HostWindow): float32 =
  if host.xHasUiScaleOverride:
    return host.xUiScaleOverride
  if not host.isReady:
    return 1.0'f32
  max(host.xNativeWindow.contentScale(), 1.0'f32)

type DisplayDiagnostics* = object
  ## A window's display environment as reported in Merenda's log.
  windowSystem*: string
  xwayland*: bool
  renderer*: string
  nativeScale*: float32
  uiScale*: float32
  uiScaleOverridden*: bool
  resolution*: string
  screenSize*: string
  framebufferSize*: string
  textRendering*: string
  textRenderingSupported*: bool

var lastLoggedDisplay {.threadvar.}: DisplayDiagnostics

func sizeTitle(size: IVec2): string =
  if size.x <= 0 or size.y <= 0:
    "unknown"
  else:
    $size.x & "x" & $size.y

proc windowSystemName(window: SiwinWindow): string =
  when defined(linux) or defined(bsd):
    window.siwinDisplayServerName()
  elif defined(ios):
    "uikit"
  elif defined(macosx):
    "cocoa"
  elif defined(windows):
    "win32"
  else:
    hostOS

func runsUnderXWayland*(windowSystem, waylandDisplay, xdgSessionType: string): bool =
  ## Whether an X11 window belongs to a Wayland session, so XWayland presents it.
  windowSystem == "x11" and
    (waylandDisplay.len > 0 or xdgSessionType.toLowerAscii() == "wayland")

proc displayDiagnostics*(host: HostWindow): DisplayDiagnostics =
  ## Describe the display, scale and renderer used by `host`.
  if host.isNil or host.xNativeWindow.isNil:
    return
  let window = host.xNativeWindow
  result.windowSystem = window.windowSystemName()
  result.xwayland = runsUnderXWayland(
    result.windowSystem, getEnv("WAYLAND_DISPLAY"), getEnv("XDG_SESSION_TYPE")
  )
  if not host.xRenderer.isNil:
    result.renderer = host.xRenderer.backendName()
  result.nativeScale = window.contentScale()
  result.uiScale = currentUiScale()
  result.uiScaleOverridden = host.xHasUiScaleOverride
  result.resolution = result.uiScale.resolutionTitle()
  result.screenSize = "unknown"
  if result.windowSystem != "wayland":
    # Siwin reports a placeholder size for Wayland outputs.
    try:
      result.screenSize = nativeGlobals().defaultScreen().size.sizeTitle()
    except CatchableError:
      discard
  result.framebufferSize = window.backingSize().sizeTitle()
  result.textRendering = currentTextRendering().resolve(result.uiScale).summary()
  result.textRenderingSupported =
    not host.xSoftwareRendering and not host.xRenderer.isNil and
    host.xRenderer.backendKind().supportsTextRendering()

proc logDisplay(host: HostWindow) =
  ## Log the display environment when it differs from the last logged window.
  let display = host.displayDiagnostics()
  if display == lastLoggedDisplay:
    return
  lastLoggedDisplay = display
  info "Merenda window display",
    windowSystem = display.windowSystem,
    xwayland = display.xwayland,
    renderer = display.renderer,
    resolution = display.resolution,
    uiScale = display.uiScale,
    nativeScale = display.nativeScale,
    uiScaleOverridden = display.uiScaleOverridden,
    screenSize = display.screenSize,
    framebufferSize = display.framebufferSize,
    textRendering = display.textRendering,
    textRenderingSupported = display.textRenderingSupported

proc setUiScaleOverride*(host: HostWindow, scale: float32) =
  if host.isNil:
    return
  let normalizedScale = validatedUiScale(scale)
  host.xHasUiScaleOverride = true
  host.xUiScaleOverride = normalizedScale
  host.xAutoScale = false
  setFigUiScale(normalizedScale)

proc refreshContentScale*(host: HostWindow) =
  if host.xHasUiScaleOverride:
    setFigUiScale(host.xUiScaleOverride)
  elif host.isReady:
    host.xNativeWindow.refreshUiScale(host.xAutoScale)

proc releaseDirectRenderer(host: HostWindow) =
  if not host.xResources.isNil:
    host.xResources.clear()
  if not host.xRenderer.isNil:
    if not host.xNativeWindow.isNil and not host.xNativeWindow.closed():
      host.xRenderer.processImageMessages()
      host.xRenderer.finishPendingFrames()
    else:
      # Some platform close notifications arrive after native destruction.
      # Do not reactivate an OpenGL context through an already closed window.
      if host.xRenderer.backendKind() != rbOpenGL:
        host.xRenderer.ctx.finishPendingFrames()
    host.xRenderer = nil

protocol HostWindowEventDelegate:
  method hostShouldClose*(): bool {.optional.}
  method hostDidClose*() {.optional.}
  method hostDidResize*() {.optional.}
  method hostDidMove*(pos: Point) {.optional.}
  method hostMouseButton*(event: events.MouseEvent, pressed: bool) {.optional.}
  method hostMouseCancelled*() {.optional.}
  method hostMouseMove*(event: events.MouseEvent, dragging: bool) {.optional.}
  method hostScroll*(event: events.ScrollEvent) {.optional.}
  method hostKey*(event: HostKeyEvent) {.optional.}
  method hostTextInput*(text: string) {.optional.}
  method hostTextComposition*(event: HostTextComposition) {.optional.}
  method hostTextUnmark*() {.optional.}
  method hostTextInputState*(): HostTextInputState {.optional.}
  method hostRender*() {.optional.}
  method hostFocusChanged*(focused: bool) {.optional.}
  method hostPopupDone*() {.optional.}

template notifyHost(host: HostWindow, selector, args, callback, legacyCall: untyped) =
  block:
    let delegate = host.xEventDelegate.target
    if not delegate.isNil:
      discard delegate.sendLocalIfHandled(selector, args)
    elif not host.xCallbacks.callback.isNil:
      legacyCall

type HostCloseNotification = enum
  hcnSilent
  hcnClosed
  hcnPopupDone

proc markClosed(host: HostWindow, notification: HostCloseNotification) =
  # Direct renderers need the same completion barrier as dedicated renderers.
  # Merenda calls this before native close; OS notification ordering varies.
  host.releaseDirectRenderer()
  let
    callbacks = move host.xCallbacks
    delegate = host.xEventDelegate.target
  host.xEventDelegate.clear()
  host.unregisterHost()
  if not nativePasteboardProvider.isNil and nativePasteboardProvider.xHost == host:
    nativePasteboardProvider.xHost = firstReadyHost()
  host.xReady = false
  host.xRenderRequested = false
  case notification
  of hcnSilent:
    discard
  of hcnClosed:
    if not delegate.isNil:
      discard delegate.sendLocalIfHandled(hostDidClose(), ())
    elif not callbacks.onClose.isNil:
      callbacks.onClose()
  of hcnPopupDone:
    if not delegate.isNil:
      discard delegate.sendLocalIfHandled(hostPopupDone(), ())
    elif not callbacks.onPopupDone.isNil:
      callbacks.onPopupDone()

proc logicalSize*(host: HostWindow, fallback: Size): Size =
  if not host.isReady:
    return initSize(max(fallback.width, 1.0'f32), max(fallback.height, 1.0'f32))

  if host.usesScaledBackingSize(host.xNativeWindow):
    let nativeSize = host.logicalSizeForBacking(host.xNativeWindow)
    return initSize(max(nativeSize.x, 1.0'f32), max(nativeSize.y, 1.0'f32))

  let nativeSize = host.xNativeWindow.logicalSize()
  if nativeSize.x <= 0.0'f32 or nativeSize.y <= 0.0'f32:
    return initSize(max(fallback.width, 1.0'f32), max(fallback.height, 1.0'f32))
  initSize(nativeSize.x, nativeSize.y)

proc nativeSizeScale(host: HostWindow): float32 =
  when defined(linux) or defined(bsd):
    if host.xHasUiScaleOverride and
        host.xNativeWindow.siwinDisplayServerName() == "wayland":
      # Siwin converts Wayland surface units to backing pixels itself.
      return host.configuredUiScale() / max(host.xNativeWindow.contentScale(), 1.0'f32)
  if host.xHasUiScaleOverride or host.usesScaledBackingSize(host.xNativeWindow):
    host.configuredUiScale()
  else:
    1.0'f32

proc setLogicalSize*(host: HostWindow, size: Size) =
  if not host.isReady:
    return
  let nativeSize = nativeWindowSize(size, host.nativeSizeScale())
  when defined(linux) or defined(bsd):
    host.xNativeWindow.resizeNativeWindow(nativeSize)
  else:
    host.xNativeWindow.size = nativeSize

proc repositionNativePopup*(host: HostWindow, placement: siwinshim.PopupPlacement) =
  if host.isReady:
    host.xNativeWindow.reposition(placement)

proc setMinimumSize*(host: HostWindow, size: Size) =
  if not host.isReady:
    return
  let
    scale = host.nativeSizeScale()
    nativeSize =
      ivec2(nativeWindowLimit(size.width, scale), nativeWindowLimit(size.height, scale))
  host.xNativeWindow.minSize = nativeSize

proc setMaximumSize*(host: HostWindow, size: Size) =
  if not host.isReady:
    return
  let
    scale = host.nativeSizeScale()
    nativeSize =
      ivec2(nativeWindowLimit(size.width, scale), nativeWindowLimit(size.height, scale))
  host.xNativeWindow.maxSize = nativeSize

proc setTitle*(host: HostWindow, title: string) =
  if host.isReady:
    host.xNativeWindow.title = title

when defined(macosx) and not defined(ios):
  # Cocoa has one Dock icon for the entire application. Keep its immutable
  # resource identity, as distinct resources can have the same image name.
  var dockIcon {.threadvar.}: ImageResource

proc setIcon*(host: HostWindow, icon: ImageResource) =
  if not host.isReady:
    return
  when defined(macosx) and not defined(ios):
    if dockIcon == icon:
      return
    dockIcon = icon
  if icon.isNil:
    host.xNativeWindow.icon = nil
    return

  var pixels = icon.pixels()
  if pixels.isNil or pixels.data.len == 0:
    host.xNativeWindow.icon = nil
  else:
    host.xNativeWindow.icon = siwinColors.PixelBuffer(
      data: pixels.data[0].addr,
      size: ivec2(pixels.width.int32, pixels.height.int32),
      format: siwinColors.rgbx_32bit,
    )

proc showWithoutActivating(host: HostWindow) =
  ## Shows or raises a window while another application keeps the focus.
  let window = host.xNativeWindow
  when defined(windows):
    if window of siwinWinapi.WindowWinapi:
      # Siwin's `visible` setter always activates.
      discard siwinWin32.ShowWindow(
        siwinWinapi.WindowWinapi(window).handle, siwinWin32.SW_SHOWNA
      )
      return
  elif defined(macosx) and not defined(ios):
    if window of siwinshim.WindowCocoa:
      let native = cast[NSWindow](siwinshim.WindowCocoa(window).nativeWindowHandle())
      native.hideFromUser()
      if window.visible():
        native.orderFront(cast[ID](nil))
        return
  elif defined(linux) or defined(bsd):
    if window of siwinX11.WindowX11:
      # Window managers leave a new window unfocused when its last user
      # interaction is reported as time zero (EWMH `_NET_WM_USER_TIME`).
      let
        native = siwinX11.WindowX11(window)
        display = cast[siwinXlib.PDisplay](native.nativeDisplayHandle())
        property = siwinXlib.XInternAtom(display, "_NET_WM_USER_TIME", 0)
      var userTime: culong
      discard siwinXlib.XChangeProperty(
        display,
        cast[x.Window](native.nativeWindowHandle()),
        property,
        xatom.XA_CARDINAL,
        32,
        x.PropModeReplace,
        cast[siwinXlib.Pcuchar](userTime.addr),
        1,
      )
  window.visible = true

proc showInitially(host: HostWindow) =
  ## Runs the window's first step, honoring a background request.
  if backgroundPresentation():
    host.showWithoutActivating()
    host.xNativeWindow.firstStep(makeVisible = false)
  else:
    host.xNativeWindow.firstStep()

proc setVisible*(host: HostWindow, visible: bool) =
  if not host.isReady:
    return
  if visible and backgroundPresentation():
    host.showWithoutActivating()
    return
  if visible and host.xNativeWindow.visible() and not host.xNativeWindow.focused() and
      host.xNativeWindow.siwinDisplayServerName() != "wayland":
    # Raising an already mapped window needs the unmap+remap below to make the
    # window manager focus it (X11). Remapping applies the window manager's
    # placement again, so re-assert the window's actual position afterwards.
    # Not on Wayland: a client cannot raise itself there, and once siwin
    # unmaps on `visible = false` this would unmap and remap an unfocused
    # window on every call, so it would never be shown.
    let savedPos = host.xNativeWindow.pos
    host.xNativeWindow.visible = false
    host.xNativeWindow.visible = true
    host.xNativeWindow.pos = savedPos
    return
  host.xNativeWindow.visible = visible

when devControlAvailable:
  proc captureFrame(
      renderer: figrender.FigRenderer[siwinshim.SiwinRenderBackend],
      id, renderId: uint64,
      logicalSize: Size,
  ): RenderCapture =
    result.id = id
    result.renderId = renderId
    if logicalSize.width <= 0 or logicalSize.height <= 0:
      result.error = "Render surface has no logical size"
      return
    try:
      let image = renderer.takeOneFrameScreenshot()
      if image.isNil or image.width <= 0 or image.height <= 0:
        result.error = "Renderer returned no pixels"
      elif image.width.int64 * image.height.int64 > 8_000_000:
        result.error = "Capture exceeds 8 million pixels"
      else:
        result.width = image.width
        result.height = image.height
        result.scale = image.width.float32 / logicalSize.width
        result.png = image.encodePng()
    except CatchableError as error:
      result.error = error.msg

  proc requestFrameCapture*(host: HostWindow, id: uint64) =
    host.captureNextFrame = id

  proc requestFrameCapture*(host: ThreadHostClient, id: uint64) =
    host.captureNextFrame = id
    host.captureFirstRenderId = host.nextRenderId + 1

  proc takeCapturedFrame*(host: HostWindow): RenderCapture =
    result = move host.capturedFrame

when defined(merenda.softwareRenderer) or defined(windows):
  proc softwareFrameSize(host: HostWindow): Vec2 =
    let buffer = host.xNativeWindow.pixelBuffer()
    if buffer.data.isNil or buffer.size.x <= 0 or buffer.size.y <= 0:
      return
    let scale = figUiScale()
    result = vec2(buffer.size.x.float32, buffer.size.y.float32) / scale
    for axis in 0 ..< 2:
      let pixels = if axis == 0: buffer.size.x else: buffer.size.y
      if ceil(result[axis] * scale).int > pixels:
        result[axis] = cast[float32](cast[uint32](result[axis]) - 1'u32)

proc render*(host: HostWindow, renders: var Renders, logicalSize: Size) =
  if not host.isReady or host.xRenderer.isNil or not host.xNativeWindow.opened():
    return
  host.xRenderRequested = false
  host.refreshContentScale()
  host.xRenderer.applyTextRendering(figUiScale())
  host.xResources.prepare(host.xRenderer)
  var size = vec2(logicalSize.width, logicalSize.height)
  when defined(merenda.softwareRenderer) or defined(windows):
    if host.xSoftwareRendering:
      size = host.softwareFrameSize()
  if size.x <= 0 or size.y <= 0:
    return
  var frame: siwinshim.Frame
  if not host.xSoftwareRendering:
    frame = host.beginWindowFrame()
  when defined(merenda.softwareRenderer) or defined(windows):
    if host.xSoftwareRendering and host.xTransparent:
      figrender.renderFrame(
        host.xRenderer,
        renders,
        size,
        clearColor = clearColor,
        allowOpenGlFallback = false,
      )
    elif host.xSoftwareRendering:
      figrender.renderFrame(host.xRenderer, renders, size, allowOpenGlFallback = false)
    elif host.xTransparent:
      host.xRenderer.renderFrame(renders, size, clearColor = clearColor)
    else:
      host.xRenderer.renderFrame(renders, size)
  else:
    if host.xTransparent:
      host.xRenderer.renderFrame(renders, size, clearColor = clearColor)
    else:
      host.xRenderer.renderFrame(renders, size)
  when devControlAvailable:
    if host.captureNextFrame != 0:
      host.capturedFrame = captureFrame(
        host.xRenderer, host.captureNextFrame, host.xRenderCount.uint64 + 1, logicalSize
      )
      host.captureNextFrame = 0
  if not host.xSoftwareRendering:
    host.xRenderer.endFrame(frame)
  inc host.xRenderCount

proc render*(
    host: HostWindow,
    scene: RenderScene,
    logicalSize: Size,
    clearFrameColor = color(1.0, 1.0, 1.0, 1.0),
) =
  if not host.isReady or host.xRenderer.isNil or not host.xNativeWindow.opened():
    return
  recordTerminalTrace("render-start", cast[uint64](host), host.xRenderCount.uint64 + 1)
  host.xRenderRequested = false
  host.refreshContentScale()
  host.xRenderer.applyTextRendering(figUiScale())
  host.xResources.prepare(host.xRenderer, scene.renderResources())
  var size = vec2(logicalSize.width, logicalSize.height)
  when defined(merenda.softwareRenderer) or defined(windows):
    if host.xSoftwareRendering:
      size = host.softwareFrameSize()
  if size.x <= 0 or size.y <= 0:
    return
  recordTerminalTrace(
    "render-prepared", cast[uint64](host), host.xRenderCount.uint64 + 1
  )
  var frame: siwinshim.Frame
  if not host.xSoftwareRendering:
    frame = host.beginWindowFrame()
  recordTerminalTrace("render-begun", cast[uint64](host), host.xRenderCount.uint64 + 1)
  if host.xTransparent:
    scene.renderFrame(host.xRenderer, size, clearFrameColor = clearColor)
  else:
    scene.renderFrame(host.xRenderer, size, clearFrameColor = clearFrameColor)
  recordTerminalTrace("render-drawn", cast[uint64](host), host.xRenderCount.uint64 + 1)
  when devControlAvailable:
    if host.captureNextFrame != 0:
      host.capturedFrame = captureFrame(
        host.xRenderer, host.captureNextFrame, host.xRenderCount.uint64 + 1, logicalSize
      )
      host.captureNextFrame = 0
  if not host.xSoftwareRendering:
    host.xRenderer.endFrame(frame)
  inc host.xRenderCount
  recordTerminalTrace("present", cast[uint64](host), host.xRenderCount.uint64)

proc dedicatedRendererSupported*(): bool =
  # Renderer commands retire source-thread ORC registrations before transfer.
  when not defined(ios) and not defined(merenda.softwareRenderer):
    not figrender.runtimeForceOpenGlRequested() and
      siwinshim.backendSupportsDedicatedRenderThread(figrender.PreferredBackendKind)

proc updatePresentationTarget*(host: HostWindow) =
  if not host.isNil and not host.xNativeWindow.isNil:
    host.xPresentationTarget.updatePresentationTarget(host.xNativeWindow)

proc attachThreadRenderer*(
    host: HostWindow, renderer: ThreadRendererClient, logicalSize: Size
): ThreadHostClient =
  ## Transfers FigDraw ownership to the render runtime. Native windows and all
  ## callbacks remain owned by the caller's platform thread.
  if host.isNil or renderer.isNil or host.xRenderer.isNil or not renderer.isRunning() or
      not dedicatedRendererSupported():
    return nil

  if not host.xRenderer.supportsDedicatedRenderThread():
    return nil

  result = newThreadHostClient(renderer)
  recordTerminalTrace(
    "render-host-attached", cast[uint64](host.xNativeWindow), result.id
  )
  host.updatePresentationTarget()
  host.xRenderer.useDedicatedRenderThread()
  let renderHost = ThreadRendererHost(
    id: result.id,
    renderer: move host.xRenderer,
    resources: move host.xResources,
    channels: result.channels,
    targetGeneration: result.targetGeneration,
    logicalSize: logicalSize,
    pixelScale: figUiScale(),
    transparent: host.xTransparent,
  )
  renderer.sendCommand(
    ThreadRendererCommand(kind: trcAttachRenderHost, renderHost: renderHost)
  )
  result.renderTargetAttached = true

proc detachThreadRenderer*(
    host: HostWindow, renderer: ThreadRendererClient, client: ThreadHostClient
) =
  if client.isNil or not client.renderTargetAttached:
    return
  client.renderTargetAttached = false
  client.renderTargetReleasePending = true
  inc client.targetGeneration
  if client.targetGeneration == 0:
    client.targetGeneration = 1
  client.clearRenderResources()
  if not renderer.isNil:
    renderer.sendCommand(
      ThreadRendererCommand(kind: trcDetachRenderHost, hostId: client.id)
    )

proc renderTargetReleasePending*(client: ThreadHostClient): bool =
  not client.isNil and client.renderTargetReleasePending

proc acknowledgeRenderTargetRelease*(client: ThreadHostClient) =
  if not client.isNil:
    client.renderTargetReleasePending = false

proc configureTransparentPresentation(host: HostWindow) =
  if not host.xTransparent or host.xRenderer.isNil:
    return
  when defined(macosx):
    when not defined(ios):
      if host.xNativeWindow of siwinshim.WindowCocoa:
        let nativeWindow =
          cast[NSWindow](siwinshim.WindowCocoa(host.xNativeWindow).nativeWindowHandle())
        if not nativeWindow.isNil:
          nativeWindow.setOpaque(false)
          nativeWindow.setBackgroundColor(NSColor.clearColor())
    when compiles(host.xRenderer.backendState.metalLayer.layer):
      if not host.xRenderer.backendState.metalLayer.layer.isNil:
        host.xRenderer.backendState.metalLayer.setOpaque(false)
    when compiles(host.xRenderer.backendState.vulkanMetalLayer.layer):
      if not host.xRenderer.backendState.vulkanMetalLayer.layer.isNil:
        host.xRenderer.backendState.vulkanMetalLayer.setOpaque(false)

proc retire*(host: HostWindow) =
  ## Stop routing events to a closing window. The platform thread retains
  ## the native surface until the worker has released its presentation target.
  host.markClosed(hcnSilent)
  if not host.xNativeWindow.isNil and not host.xNativeWindow.closed():
    host.xNativeWindow.visible = false

proc close*(host: HostWindow) =
  let nativeWindow = host.xNativeWindow
  let shouldClose = not nativeWindow.isNil and not nativeWindow.closed()
  host.markClosed(hcnSilent)
  if shouldClose:
    siwinshim.close(nativeWindow)
  if not nativeWindow.isNil:
    # Native backends can keep the closed window alive for pending events.
    nativeWindow.eventsHandler = default(siwinshim.WindowEventsHandler)

# -- client-side decorations: a window that draws its own title bar ------------

proc setFrameless*(host: HostWindow, frameless: bool) =
  ## Hide (true) or show the system's title bar and border.
  if host.isReady:
    host.xNativeWindow.frameless = frameless

proc startMove*(host: HostWindow) =
  ## Let the window system move the window with the pointer, from a press on a
  ## title bar the app draws itself.
  if host.isReady:
    host.xNativeWindow.startInteractiveMove()

proc setResizeBorder*(host: HostWindow, width: float32) =
  ## Let a frameless window be resized from a band `width` points wide along
  ## its edges (siwin does the resizing; nothing is drawn).
  if host.isReady:
    host.xNativeWindow.setBorderWidth(width, 0'f32, width * 2'f32)

proc isMaximized*(host: HostWindow): bool =
  if host.isReady:
    result = host.xNativeWindow.maximized()

proc setMaximized*(host: HostWindow, maximized: bool) =
  if host.isReady:
    host.xNativeWindow.maximized = maximized

proc minimize*(host: HostWindow) =
  ## Ask the window system to minimise the window (it works on Wayland, where
  ## a client cannot hide its own window).
  if host.isReady:
    host.xNativeWindow.minimized = true

proc dispatchMouseButton(host: HostWindow, event: siwinshim.MouseButtonEvent) =
  let nativeWindow = if event.window.isNil: host.xNativeWindow else: event.window
  if nativeWindow.isNil:
    return
  when defined(ios):
    # Siwin marks a cancelled primary touch as a generated release. Delivering
    # mouseUp here could submit a button while the app is being suspended.
    if event.generated and not event.pressed:
      host.notifyHost(
        hostMouseCancelled(), (), onMouseCancelled, host.xCallbacks.onMouseCancelled()
      )
      return
  let input = events.MouseEvent(
    location: host.nativeMousePoint(nativeWindow),
    button: event.button.toNimkitMouseButton,
    clickCount: 0,
    modifiers: nativeWindow.nativeModifiers,
    timestamp: epochTime(),
  )
  host.notifyHost(
    hostMouseButton(),
    (input, event.pressed),
    onMouseButton,
    host.xCallbacks.onMouseButton(input, event.pressed),
  )

proc dispatchMouseMove(host: HostWindow, event: siwinshim.MouseMoveEvent) =
  let nativeWindow = if event.window.isNil: host.xNativeWindow else: event.window
  if nativeWindow.isNil:
    return
  let dragging =
    event.kind == siwinshim.MouseMoveKind.moveWhileDragging or
    nativeWindow.mouse.pressed != {}
  when defined(ios):
    if not dragging:
      # Touch input has no hover phase.
      return
  recordTerminalTrace(
    "input-move-start", cast[uint64](nativeWindow), uint64(max(event.pos.x, 0) * 1000)
  )
  let input = events.MouseEvent(
    location: host.nativeMousePoint(nativeWindow, event.pos),
    button: nativeWindow.activeMouseButton,
    clickCount: 0,
    modifiers: nativeWindow.nativeModifiers,
    timestamp: epochTime(),
  )
  host.notifyHost(
    hostMouseMove(),
    (input, dragging),
    onMouseMove,
    host.xCallbacks.onMouseMove(input, dragging),
  )
  recordTerminalTrace("input-move-end", cast[uint64](nativeWindow))

proc dispatchScroll(host: HostWindow, event: SiwinScrollEvent) =
  let nativeWindow = if event.window.isNil: host.xNativeWindow else: event.window
  if nativeWindow.isNil:
    return
  recordTerminalTrace("input-scroll-start", cast[uint64](nativeWindow))
  let input = events.ScrollEvent(
    location: host.nativeMousePoint(nativeWindow),
    deltaX: event.deltaX.float32,
    deltaY: event.delta.float32,
    phase: sepChanged,
    modifiers: nativeWindow.nativeModifiers,
    timestamp: epochTime(),
  )
  host.notifyHost(hostScroll(), input, onScroll, host.xCallbacks.onScroll(input))
  recordTerminalTrace("input-scroll-end", cast[uint64](nativeWindow))

proc dispatchKey(host: HostWindow, event: SiwinKeyEvent) =
  let
    key = event.key.toNimkitKey
    pressedKeys: set[siwinshim.Key] =
      if event.window.isNil:
        {}
      else:
        event.window.keyboard.pressed
  let input = HostKeyEvent(
    event: events.KeyEvent(
      text: event.key.keyText,
      key: key,
      keyCode: event.key.ord,
      modifiers: toNimkitModifiers(event.modifiers, pressedKeys),
      repeated: event.repeated,
    ),
    pressed: event.pressed,
    isEscape: event.key == siwinshim.Key.escape,
    isModifierChange: key.isModifierKey,
  )
  host.notifyHost(hostKey(), input, onKey, host.xCallbacks.onKey(input))

func isNativeTextInput*(text: string): bool =
  ## Physical keys handle single control characters on every native backend.
  if text.len == 0:
    return
  if text.len == 1 and (text[0] < ' ' or text[0] == '\x7f'):
    return
  true

proc dispatchTextInput(host: HostWindow, event: siwinshim.TextInputEvent) =
  when declared(siwinshim.textInputComposition):
    case event.kind
    of siwinshim.textInputComposition:
      let composition = HostTextComposition(
        text: event.text,
        selectedStart: event.selectedStart,
        selectedLength: event.selectedLength,
        replacementStart: event.replacementStart,
        replacementLength: event.replacementLength,
      )
      host.notifyHost(
        hostTextComposition(),
        composition,
        onTextComposition,
        host.xCallbacks.onTextComposition(composition),
      )
      return
    of siwinshim.textInputUnmark:
      host.notifyHost(
        hostTextUnmark(), (), onTextUnmark, host.xCallbacks.onTextUnmark()
      )
      return
    of siwinshim.textInputCommit:
      discard
  if event.text.isNativeTextInput():
    host.notifyHost(
      hostTextInput(), event.text, onTextInput, host.xCallbacks.onTextInput(event.text)
    )

proc installEventHandlers(host: HostWindow) =
  if host.xNativeWindow.isNil:
    return
  let ownerKey = host.xOwnerKey
  host.xNativeWindow.eventsHandler = siwinshim.WindowEventsHandler(
    onCloseRequest: proc(event: siwinshim.CloseRequestEvent): bool =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        let delegate = host.xEventDelegate.target
        if not delegate.isNil:
          return delegate.trySendLocal(hostShouldClose(), ()).get(true)
        if not host.xCallbacks.onCloseRequest.isNil:
          return host.xCallbacks.onCloseRequest()
      true,
    onClose: proc(event: siwinshim.CloseEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        host.markClosed(hcnClosed)
    ,
    onPopupDone: proc(event: siwinshim.PopupEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        host.markClosed(hcnPopupDone)
    ,
    onResize: proc(event: siwinshim.ResizeEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if host.isNil:
        return
      let nativeWindow = if event.window.isNil: host.xNativeWindow else: event.window
      if nativeWindow.isNil:
        return
      host.refreshContentScale()
      host.updatePresentationTarget()
      host.notifyHost(hostDidResize(), (), onResize, host.xCallbacks.onResize())
      # Where siwin renders resizes itself, its render event follows this one.
      if not nativeWindow.rendersResizeSynchronously:
        host.notifyHost(hostRender(), (), onRender, host.xCallbacks.onRender())
        siwinshim.presentNow(nativeWindow)
    ,
    onWindowMove: proc(event: siwinshim.WindowMoveEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        let position = initPoint(event.pos.x.float32, event.pos.y.float32)
        host.notifyHost(
          hostDidMove(), position, onMove, host.xCallbacks.onMove(position)
        )
    ,
    onMouseButton: proc(event: siwinshim.MouseButtonEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        host.dispatchMouseButton(event)
    ,
    onMouseMove: proc(event: siwinshim.MouseMoveEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        host.dispatchMouseMove(event)
    ,
    onScroll: proc(event: SiwinScrollEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        host.dispatchScroll(event)
    ,
    onRender: proc(event: siwinshim.RenderEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if host.isNil:
        return
      host.xRenderEvent = event
      try:
        host.notifyHost(hostRender(), (), onRender, host.xCallbacks.onRender())
      finally:
        host.xRenderEvent = default(siwinshim.RenderEvent),
    onKey: proc(event: SiwinKeyEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        host.dispatchKey(event)
    ,
    onTextInput: proc(event: siwinshim.TextInputEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil:
        host.dispatchTextInput(event)
    ,
    onStateBoolChanged: proc(event: siwinshim.StateBoolChangedEvent) =
      let host = hostForNativeWindow(event.window, ownerKey)
      if not host.isNil and event.kind == siwinshim.StateBoolChangedEventKind.focus:
        host.notifyHost(
          hostFocusChanged(),
          event.value,
          onFocusChanged,
          host.xCallbacks.onFocusChanged(event.value),
        )
    ,
  )
  when declared(siwinshim.TextInputState):
    host.xNativeWindow.eventsHandler.onTextInputState = proc(
        event: siwinshim.AnyWindowEvent
    ): siwinshim.TextInputState =
      let current = hostForNativeWindow(event.window, ownerKey)
      if not current.isNil:
        let
          delegate = current.xEventDelegate.target
          state =
            if not delegate.isNil:
              delegate.trySendLocal(hostTextInputState(), ()).get(
                default(HostTextInputState)
              )
            elif not current.xCallbacks.onTextInputState.isNil:
              current.xCallbacks.onTextInputState()
            else:
              return
        result = siwinshim.TextInputState(
          valid: state.valid,
          text: state.text,
          selectedStart: state.selectedStart,
          selectedLength: state.selectedLength,
          markedStart: state.markedStart,
          markedLength: state.markedLength,
          caretX: state.caret.origin.x,
          caretY: state.caret.origin.y,
          caretWidth: state.caret.size.width,
          caretHeight: state.caret.size.height,
        )

when defined(merenda.softwareRenderer) or defined(windows):
  proc initSoftwareRenderer(host: HostWindow) =
    when defined(windows):
      if host.xNativeWindow of siwinWinapi.WindowWinapiSoftwareRendering:
        siwinWinapi
          .WindowWinapiSoftwareRendering(host.xNativeWindow)
          .setSoftwarePresentEnabled(true)
    host.xRenderer = nil
    host.xRenderer = figrender.newFigRenderer(
      softwareSiwin.newSiwinSoftwareContext(host.xNativeWindow),
      siwinshim.SiwinRenderBackend(window: host.xNativeWindow),
    )
    host.xSoftwareRendering = true

when defined(windows) and figrender.UseVulkanBackend:
  proc initWindowsRenderer(host: HostWindow) =
    try:
      when defined(merendaTestGpuFailure):
        raise newException(ValueError, "Injected graphics initialization failure")
      host.xRenderer = figrender.newFigRenderer(
        atlasSize = 1024, backendState = siwinshim.SiwinRenderBackend()
      )
      host.xRenderer.setupBackend(host.xNativeWindow)
      host.xPresentationTarget = host.xRenderer.presentationTarget()
    except CatchableError as error:
      warn "Graphics initialization failed; using software rendering",
        reason = error.msg
      host.initSoftwareRenderer()

  proc probeWindowsRenderer(host: HostWindow, logicalSize: Size) =
    if host.xSoftwareRendering:
      return
    try:
      var probe = figrender.newRenders()
      host.xRenderer.beginFrame()
      host.xRenderer.renderFrame(
        probe, vec2(max(logicalSize.width, 1), max(logicalSize.height, 1))
      )
      host.xRenderer.endFrame()
      host.xRenderer.finishPendingFrames()
    except CatchableError as error:
      warn "Graphics presentation failed; using software rendering", reason = error.msg
      host.initSoftwareRenderer()

when defined(macosx) and not defined(ios):
  proc showCocoaWindow(host: HostWindow) =
    # Siwin's visible first step raises every window in creation order.
    # Show only this window to preserve the stacking order of the others.
    host.xNativeWindow.firstStep(makeVisible = false)
    if backgroundPresentation():
      host.showWithoutActivating()
    else:
      host.xNativeWindow.visible = true
    if host.xNativeWindow of siwinshim.WindowCocoaOpengl and
        host.xRenderer.backendKind() == rbOpenGL:
      # The first draw can precede AppKit's event that attaches the GL surface.
      let view =
        cast[NSOpenGLView](siwinshim.WindowCocoa(host.xNativeWindow).nativeViewHandle())
      view.openGLContext.setView(view)

proc createHostWindow*(
    frame: Rect,
    title: string,
    callbacks: HostWindowCallbacks = HostWindowCallbacks(),
    transparent = false,
    uiScaleOverride: Option[float32] = none(float32),
    eventDelegate: Responder = nil,
): HostWindow =
  let
    scaleOverride =
      if uiScaleOverride.isSome:
        some(UiScaleOverride(scale: validatedUiScale(uiScaleOverride.get())))
      else:
        uiScaleOverrideFromEnv()
    size = nativeWindowSize(frame.size, scaleOverride.overrideScale())
  result = HostWindow(
    xCallbacks: callbacks,
    xTransparent: transparent,
    xResources: newRenderResourceManager(),
  )
  result.xEventDelegate.target = eventDelegate
  when defined(merenda.softwareRenderer):
    result.xNativeWindow = nativeGlobals().newSoftwareRenderingWindow(
        size = size, title = title, resizable = true, transparent = transparent
      )
    result.initSoftwareRenderer()
  elif defined(windows) and figrender.UseVulkanBackend:
    # Vulkan and its OpenGL fallback can both present through this native
    # window; retain its pixel buffer if neither GPU backend initializes.
    result.xNativeWindow = nativeGlobals().newSoftwareRenderingWindow(
        size = size, title = title, resizable = true, transparent = transparent
      )
    result.initWindowsRenderer()
  else:
    discard nativeGlobals()
    result.xNativeWindow = siwinshim.newSiwinWindow(
      size = size,
      title = title,
      vsync = true,
      resizable = true,
      transparent = transparent,
    )
    when defined(ios):
      # The view already has its final scale when UIKit connects the scene.
      result.configureHostUiScale(scaleOverride)
    result.xRenderer = figrender.newFigRenderer(
      atlasSize = 1024, backendState = siwinshim.SiwinRenderBackend()
    )
    result.xRenderer.setupBackend(result.xNativeWindow)
    result.xPresentationTarget = result.xRenderer.presentationTarget()
  when not defined(ios):
    result.xNativeWindow.pos = ivec2(frame.origin.x.int32, frame.origin.y.int32)
    result.configureHostUiScale(scaleOverride)
    # Win32 creates an outer window rectangle. Its size setter takes client pixels.
    if defined(windows) or
        (scaleOverride.isNone and result.usesScaledBackingSize(result.xNativeWindow)):
      result.xNativeWindow.size =
        nativeWindowSize(frame.size, result.configuredUiScale())
  result.configureTransparentPresentation()
  result.registerHost()
  when defined(ios):
    installUIKitPasteboard()
  else:
    result.installNativeClipboardBridge()
  result.installEventHandlers()
  result.xNativeWindow.rendersResizeSynchronously = true

  when not defined(ios):
    when defined(macosx):
      result.showCocoaWindow()
    else:
      result.showInitially()
    # Re-assert the requested frame origin after mapping: the window manager
    # applies its own placement when a window is mapped and ignores the position
    # an app set before the window became visible.
    result.xNativeWindow.pos = ivec2(frame.origin.x.int32, frame.origin.y.int32)
    result.xNativeWindow.refreshUiScale(result.xAutoScale)
  result.xReady = true
  when defined(linux) or defined(bsd):
    if scaleOverride.isSome and
        result.xNativeWindow.siwinDisplayServerName() == "wayland" and
        result.xNativeWindow.contentScale() != 1.0'f32:
      # Output scale is known after the first Wayland configure.
      result.setLogicalSize(frame.size)
  when defined(windows) and figrender.UseVulkanBackend and
      not defined(merenda.softwareRenderer):
    result.probeWindowsRenderer(frame.size)
  result.logDisplay()

when defined(linux) or defined(bsd):
  proc createLayerSurfaceHostWindow*(
      frame: Rect,
      title: string,
      callbacks: HostWindowCallbacks,
      config: LayerSurfaceConfig,
      transparent = false,
      uiScaleOverride: Option[float32] = none(float32),
      eventDelegate: Responder = nil,
  ): HostWindow =
    when defined(merenda.softwareRenderer):
      raise
        newException(ValueError, "Software rendering does not support layer surfaces")
    let
      scaleOverride =
        if uiScaleOverride.isSome:
          some(UiScaleOverride(scale: validatedUiScale(uiScaleOverride.get())))
        else:
          uiScaleOverrideFromEnv()
      size = nativeWindowSize(frame.size, scaleOverride.overrideScale())
    result = HostWindow(
      xCallbacks: callbacks,
      xTransparent: transparent,
      xResources: newRenderResourceManager(),
    )
    result.xEventDelegate.target = eventDelegate
    result.xRenderer = figrender.newFigRenderer(
      atlasSize = 1024, backendState = siwinshim.SiwinRenderBackend()
    )

    var nativeAnchors: set[siwinshim.LayerSurfaceAnchor]
    for anchor in config.anchors:
      nativeAnchors.incl siwinshim.LayerSurfaceAnchor(anchor.ord)
    let nativeConfig = siwinshim.LayerSurfaceConfig(
      layer: siwinshim.LayerSurfaceLayer(config.layer.ord),
      anchors: nativeAnchors,
      margins: siwinshim.LayerSurfaceMargins(
        top: config.margins.top,
        right: config.margins.right,
        bottom: config.margins.bottom,
        left: config.margins.left,
      ),
      exclusiveZone: config.exclusiveZone,
      keyboardMode: siwinshim.LayerSurfaceKeyboardMode(config.keyboardMode.ord),
      namespace: config.namespace,
    )
    result.xNativeWindow = siwinshim.newSiwinLayerSurfaceWindow(
      result.xRenderer,
      size = size,
      title = title,
      screen = config.output,
      config = nativeConfig,
      transparent = transparent,
    )
    result.xRenderer.setupBackend(result.xNativeWindow)
    result.xPresentationTarget = result.xRenderer.presentationTarget()
    result.configureHostUiScale(scaleOverride)
    result.configureTransparentPresentation()
    result.registerHost()
    result.installNativeClipboardBridge()
    result.installEventHandlers()

    result.xNativeWindow.firstStep()
    result.xNativeWindow.refreshUiScale(result.xAutoScale)
    result.xReady = true
    result.logDisplay()

when defined(linux) or defined(bsd):
  proc waylandSurfaceIds(globals: SiwinGlobalsWayland): seq[uint32] =
    if not globals.isNil:
      for id in globals.associatedWindows.keys:
        result.add id

  proc closeWaylandWindowsAddedSince(
      globals: SiwinGlobalsWayland, surfaceIds: openArray[uint32]
  ) =
    ## Close native windows that a failed constructor registered, so they do not
    ## outlive the failure.
    if globals.isNil:
      return
    var added: seq[SiwinWindow]
    for id, window in globals.associatedWindows:
      if id notin surfaceIds:
        added.add window
    for window in added:
      try:
        siwinshim.close(window)
      except CatchableError:
        discard

proc createPopupHostWindow*(
    owner: HostWindow,
    placement: siwinshim.PopupPlacement,
    callbacks: HostWindowCallbacks = HostWindowCallbacks(),
    focusContent = true,
    eventDelegate: Responder = nil,
): HostWindow =
  if not owner.isReady:
    return nil

  let scaleOverride =
    if owner.xHasUiScaleOverride:
      some(UiScaleOverride(scale: owner.xUiScaleOverride))
    else:
      none(UiScaleOverride)

  result = HostWindow(
    xCallbacks: callbacks, xTransparent: true, xResources: newRenderResourceManager()
  )
  result.xEventDelegate.target = eventDelegate
  let globals = nativeGlobals()
  when defined(linux) or defined(bsd):
    let
      waylandGlobals =
        if globals of SiwinGlobalsWayland:
          SiwinGlobalsWayland(globals)
        else:
          nil
      surfaceIds = waylandGlobals.waylandSurfaceIds()
  try:
    result.xNativeWindow = globals.newPopupWindow(
      owner.xNativeWindow, placement, transparent = true, grab = focusContent
    )
  except CatchableError as error:
    # Some Wayland setups cannot parent a popup to this window, such as older
    # siwin releases with libdecor decorations on GNOME. Popups then draw
    # inside the owner window instead.
    warn "Native popup windows unavailable; presenting popups inline", error = error.msg
    when defined(linux) or defined(bsd):
      # Older siwin registers the popup's surface before rejecting its parent.
      waylandGlobals.closeWaylandWindowsAddedSince(surfaceIds)
    owner.xPopupWindowsUnavailable = true
    return nil
  result.xNativeWindow.canBecomeKeyWindow = focusContent
  result.configureHostUiScale(scaleOverride)
  when defined(merenda.softwareRenderer):
    result.initSoftwareRenderer()
  elif defined(windows) and figrender.UseVulkanBackend:
    if owner.xSoftwareRendering:
      result.initSoftwareRenderer()
    else:
      result.initWindowsRenderer()
  else:
    result.xRenderer = figrender.newFigRenderer(
      atlasSize = 1024, backendState = siwinshim.SiwinRenderBackend()
    )
    result.xRenderer.setupBackend(result.xNativeWindow)
    result.xPresentationTarget = result.xRenderer.presentationTarget()
  result.configureTransparentPresentation()
  result.registerHost()
  result.installEventHandlers()
  when defined(macosx) and not defined(ios):
    result.showCocoaWindow()
  else:
    result.showInitially()
  if result.xNativeWindow.closed():
    # The compositor dismissed the popup before showing it, for example after
    # rejecting its grab. popup_done already marked this host closed.
    siwinshim.close(result.xNativeWindow)
    return nil
  result.xNativeWindow.reposition(placement)
  result.xNativeWindow.refreshUiScale(result.xAutoScale)
  result.xReady = true
  when defined(windows) and figrender.UseVulkanBackend and
      not defined(merenda.softwareRenderer):
    result.probeWindowsRenderer(result.logicalSize(initSize(1, 1)))

proc pump*(host: HostWindow) =
  if not host.isReady:
    return
  let nativeWindow = host.xNativeWindow
  if nativeWindow.isNil or not nativeWindow.opened():
    return
  if not host.xRenderer.isNil:
    host.xRenderer.processImageMessages()
  if host.xRenderRequested:
    nativeWindow.redraw()
  when not defined(ios):
    # UIKit is already servicing this window from its display link.
    nativeWindow.serviceWindow()
  if host.isReady and nativeWindow.closed():
    host.markClosed(hcnClosed)

proc postEvent(state: ThreadRendererHost, event: sink ThreadHostEvent) =
  if not state.isNil:
    state.channels.events.post(ensureMove event)

proc acceptPendingRender(
    state: ThreadRendererHost, snapshot: var ThreadRenderSnapshot
): bool =
  if state.isNil:
    return
  if not state.channels.pollLatestRender(snapshot):
    return
  let snapshotStatus = snapshot.status(
    state.targetGeneration, state.lastRenderId, state.lastSceneIdentity,
    state.lastSceneGeneration,
  )
  if snapshotStatus != trssAccepted:
    state.postEvent(
      ThreadHostEvent(kind: theRenderUpdateRejected, renderId: snapshot.renderId)
    )
    return

  if snapshot.usesFragments:
    var update = move snapshot.sceneUpdate
    let destination =
      if update.fullSnapshot():
        newRenderSceneReplica()
      else:
        state.lastScene
    if destination.isNil:
      state.postEvent(
        ThreadHostEvent(kind: theRenderUpdateRejected, renderId: snapshot.renderId)
      )
      return
    for clipId in state.scrollOverrides.keys:
      destination.resetCompositorScrollPosition(clipId)
    try:
      destination.apply(update)
    except CatchableError:
      state.postEvent(
        ThreadHostEvent(kind: theRenderUpdateRejected, renderId: snapshot.renderId)
      )
      return
    state.lastScene = destination
    state.lastSceneIdentity = update.sceneIdentity()
    state.lastSceneGeneration = update.generation()
    state.lastFragmentResources = update.takeResources()
    state.lastRenders = nil
  else:
    state.lastRenders = move snapshot.renders
    state.lastScene = nil
    state.lastSceneIdentity = 0
    state.lastSceneGeneration = 0
    state.lastFragmentResources = default(RenderResourceSnapshot)
  state.sceneScrollSerial = snapshot.scrollSerial
  when devControlAvailable:
    if snapshot.captureNextFrame != 0 and
        snapshot.captureFirstRenderId > state.lastCaptureFirstRenderId:
      state.captureNextFrame = snapshot.captureNextFrame
      state.lastCaptureFirstRenderId = snapshot.captureFirstRenderId
  state.lastRenderId = snapshot.renderId
  state.logicalSize = snapshot.logicalSize
  state.pixelScale = snapshot.pixelScale
  true

proc renderLatest(state: ThreadRendererHost, frame: siwinshim.Frame): bool =
  if state.isNil or state.renderer.isNil:
    return
  if state.lastScene.isNil and state.lastRenders.isNil:
    return
  recordTerminalTrace("render-start", state.id, state.lastRenderId)
  # Use the submitting window's scale; FigDraw's process-wide scale may
  # already belong to another window.
  state.renderer.applyTextRendering(state.pixelScale)
  if state.lastScene.isNil:
    state.resources.prepare(state.renderer)
  else:
    state.resources.prepare(state.renderer, state.lastFragmentResources)
  let size = vec2(state.logicalSize.width, state.logicalSize.height)
  let resizing = frame.renderingResize
  recordTerminalTrace("render-prepared", state.id, state.lastRenderId)
  state.renderer.beginFrame()
  recordTerminalTrace("render-begun", state.id, state.lastRenderId)
  if resizing:
    state.renderer.synchronizeNextPresent()
  if not state.lastScene.isNil:
    if state.transparent:
      state.lastScene.renderFrame(state.renderer, size, clearFrameColor = clearColor)
    else:
      state.lastScene.renderFrame(state.renderer, size)
  elif state.transparent:
    state.renderer.renderFrame(state.lastRenders, size, clearColor = clearColor)
  else:
    state.renderer.renderFrame(state.lastRenders, size)
  recordTerminalTrace("render-drawn", state.id, state.lastRenderId)
  when devControlAvailable:
    var capture: RenderCapture
    if state.captureNextFrame != 0:
      capture = captureFrame(
        state.renderer, state.captureNextFrame, state.lastRenderId, state.logicalSize
      )
      state.captureNextFrame = 0
  let accepted = state.renderer.endFrame(frame)
  recordTerminalTrace("present", state.id, state.lastRenderId)
  if resizing:
    recordTerminalTrace(
      (if accepted: "resize-frame-completed" else: "resize-frame-expired"),
      state.id,
      state.lastRenderId,
    )
  inc state.renderCount
  var event = ThreadHostEvent(
    kind: theRendered,
    renderCount: state.renderCount,
    renderId: state.lastRenderId,
    resizeCompletionExpired: resizing and not accepted,
  )
  when devControlAvailable:
    event.capture = move capture
  state.postEvent(ensureMove event)
  not resizing or accepted

proc drainHostChannels(state: ThreadRendererHost) =
  let
    previousSize = state.logicalSize
    previousScale = state.pixelScale
  var snapshot: ThreadRenderSnapshot
  let hasSnapshot = state.acceptPendingRender(snapshot)
  var update: ThreadScrollUpdate
  let hasScroll =
    state.channels.scrolls.tryRecv(update) and
    update.targetGeneration == state.targetGeneration and
    update.serial > state.sceneScrollSerial and update.sceneIdentity != 0 and
    update.sceneIdentity == state.lastSceneIdentity and
    update.sceneGeneration <= state.lastSceneGeneration and
    state.lastScene.coversScrollPosition(update.position)
  if hasScroll:
    state.scrollOverrides[update.position.clipId] = update
  if not hasSnapshot and not hasScroll:
    return

  var
    retired: seq[RenderViewId]
    canPresent = true
  for clipId, overlay in state.scrollOverrides:
    if overlay.serial <= state.sceneScrollSerial or
        overlay.sceneIdentity != state.lastSceneIdentity or
        not state.lastScene.containsView(clipId) or
        not state.lastScene.containsView(overlay.position.documentId):
      retired.add clipId
    elif not state.lastScene.setCompositorScrollPosition(overlay.position) and
        not state.lastScene.hasCanonicalScrollPosition(overlay.position):
      # This older snapshot cannot show a position already on screen. Wait
      # for the next snapshot, which will include the later scroll input.
      canPresent = false
  for clipId in retired:
    state.scrollOverrides.del(clipId)

  let
    resizing = snapshot.frame.token.renderingResize
    previousScroll = state.lastPresentedScroll
    recentCatchUp =
      hasSnapshot and not hasScroll and previousScroll.serial != 0 and
      previousScroll.serial == state.sceneScrollSerial and
      previousScroll.sceneIdentity == state.lastSceneIdentity and
      state.lastScene.hasCanonicalScrollPosition(previousScroll.position) and
      previousSize == state.logicalSize and previousScale == state.pixelScale and
      getMonoTime() - state.lastScrollPresentation < initDuration(milliseconds = 8)
  var forcePresent = resizing
  when devControlAvailable:
    forcePresent = forcePresent or state.captureNextFrame != 0
  if forcePresent or (canPresent and not recentCatchUp):
    if state.renderLatest(snapshot.frame.token) and hasScroll:
      state.lastPresentedScroll = update
      state.lastScrollPresentation = getMonoTime()
      recordTerminalTrace("scroll-present", state.id, update.serial)
  elif hasSnapshot:
    # The scene was accepted, so release the normal submission's lease and
    # frame token even though this pass didn't need a second GPU draw.
    snapshot.frame.token.cancel()
    state.postEvent(
      ThreadHostEvent(
        kind: theRendered,
        renderCount: state.renderCount,
        renderId: state.lastRenderId,
        deferredScrollPresentation: true,
      )
    )

proc releaseRenderHost(state: ThreadRendererHost) =
  if state.isNil:
    return
  if not state.resources.isNil:
    state.resources.clear()
  if not state.renderer.isNil:
    state.renderer.processImageMessages()
    state.renderer.finishPendingFrames()
  # The UI may destroy its native window as soon as it receives this event.
  # Release the renderer and presentation handles before publishing it.
  state.lastRenders = nil
  state.lastScene = nil
  state.lastFragmentResources = default(RenderResourceSnapshot)
  state.resources = nil
  state.renderer = nil
  state.postEvent(ThreadHostEvent(kind: theRenderTargetReleased))

proc drainRendererCommands(renderer: ThreadRenderer) =
  var command: ThreadRendererCommand
  while renderer.commands.tryRecv(command):
    case command.kind
    of trcAttachRenderHost:
      let state = move command.renderHost
      if not state.isNil:
        if state.id in renderer.hosts:
          renderer.hosts[state.id].releaseRenderHost()
        renderer.hosts[state.id] = state
    of trcDetachRenderHost:
      if command.hostId in renderer.hosts:
        renderer.hosts[command.hostId].releaseRenderHost()
        renderer.hosts.del(command.hostId)
    of trcQuit:
      renderer.running = false

proc run*(renderer: ThreadRenderer) =
  if renderer.isNil:
    return
  renderer.running = true
  try:
    while renderer.running:
      # Commands and render submissions notify this channel after publishing work.
      discard renderer.wakeups.recv()
      renderer.drainRendererCommands()
      for state in renderer.hosts.values:
        state.drainHostChannels()
  finally:
    try:
      for state in renderer.hosts.values:
        state.releaseRenderHost()
    finally:
      renderer.hosts.clear()
