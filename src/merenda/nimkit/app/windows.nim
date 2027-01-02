import ./devcontrolsupport
import std/[math, monotimes, options, os, tables, times, unicode]
from std/strutils import toLowerAscii

import pkg/chronicles
import pkg/vmath as vmath

import figdraw as figrender except parseSomePaint
from figdraw import Renders, ZLevel
import figdraw/windowing as siwinshim except parseSomePaint
import sigils/core
from sigils/hom import findFirst, findFirstReply, get, isSome

from ../../config import merendaConfig, MerendaConfig
import ../../foundation/backrefs
from ../../foundation/mainthreadwork import
  MainThreadWork, scheduleMainThreadTimer, scheduleMainThreadWork
import ../accessibility/accessibility
import ./backend as nimkitBackend
when defined(ios):
  import ./uikit
import ./animations
import ./diagnostics
import ../responder/keybindings
import ../drawing/drawing
import ../drawing/images
import ../drawing/rendering as nimkitRendering
import ../drawing/renderscenes
import ../core/events
import ../terminal/terminaltrace
import ./notifications
import ../text/fieldeditors
import ../text/texttypes
from ../text/textstorage import
  AttributedString, TextStorage, newTextStorage, stringValue
from ../text/textviews import
  TextView, editable, insertionPointBlinkPeriod, insertionPointVisible,
  isInsertableText, `insertionPointVisible=`
import ../core/selectors
import ../themes
import ../core/types
import ./undonotifications
import ../view/views
from ../view/viewgeometry import setFrameFromLayout, solvedFrameDidChange
import ./windoweffects

export windoweffects

type
  WindowStyleMask* = enum
    wsmTitled
    wsmClosable
    wsmMiniaturizable
    wsmResizable
    wsmUtilityWindow
    wsmDocModalWindow
    wsmNonactivatingPanel

  WindowLevel* = enum
    wlNormal
    wlFloating
    wlModalPanel
    wlMainMenu
    wlStatus

  Panel* = Window

  AlertStyle* = enum
    asInformational
    asWarning
    asCritical

  Alert* = ref object of Responder
    messageText*: string
    informativeText*: string
    style*: AlertStyle
    buttons*: seq[string]
    buttonResponses*: seq[int]
    buttonViews*: seq[View]
    accessoryView*: View
    contentView*: View
    response*: int
    responseHandler*: proc(response: int) {.closure.}
    window*: Window

  OpenPanel* = ref object of Responder
    window*: Window
    directoryUrl*: string
    message*: string
    prompt*: string
    allowedFileTypes*: seq[string]
    selectedUrls*: seq[string]
    allowsMultipleSelection*: bool
    canChooseFiles*: bool
    canChooseDirectories*: bool
    accessoryView*: View
    contentView*: View
    browserView*: View
    urlField*: View
    buttonViews*: seq[View]
    response*: int
    responseHandler*: proc(response: int) {.closure.}

  SavePanel* = ref object of Responder
    window*: Window
    directoryUrl*: string
    message*: string
    prompt*: string
    nameFieldStringValue*: string
    allowedFileTypes*: seq[string]
    accessoryView*: View
    contentView*: View
    browserView*: View
    nameField*: View
    buttonViews*: seq[View]
    response*: int
    responseHandler*: proc(response: int) {.closure.}

  DismissReason* = enum
    tdrProgrammatic
    tdrOutsideClick
    tdrEscape
    tdrFocusChange
    tdrOwnerClosed
    tdrNativeDone

  TransientDismissHandler* = proc(reason: DismissReason) {.closure.}
  TransientKeyDownHandler* = proc(event: events.KeyEvent): bool {.closure.}

  TooltipOverlayView = ref object of View
    xText: string
    xRichText: TextStorage
    xAnchor: Point

  TooltipLayout = object
    bubbleRect: Rect
    textRect: Rect
    glyphs: GlyphArrangement

  WindowRenderWorker* = ref object
    # Nim passes the address of Thread to its worker. Keep each runtime at a
    # stable address even as windows open, close and leave the application.
    runtime: ThreadRendererRuntime
    closingHost: HostWindow

  WindowRenderThreads* = ref object
    workers: seq[WindowRenderWorker]

  Window* = ref object of Responder
    xFrame: Rect
    xTitle: string
    xIcon: ImageResource
    xStyleMask: set[WindowStyleMask]
    xLevel: WindowLevel
    xDelegate: DynamicAgent
    xContentView: View
    xAppearance: Appearance
    xHasAppearance: bool
    xInvertScrolling: bool
    xInheritedAppearance: Appearance
    xHasInheritedAppearance: bool
    xPopupPresentation: PopupPresentation
    xFirstResponder: Responder
    xFieldEditor: FieldEditor
    xInitialFirstResponder: View
    xFutureFirstResponder: Responder
    xAutorecalculatesKeyViewLoop: bool
    xIsKeyWindow: bool
    xIsMainWindow: bool
    xMiniaturized: bool
    xZoomed: bool
    xMinSize: Size
    xContentMinSize: Size
    xAutomaticContentMinSize: Size
    xAutomaticallyAdjustsContentMinSize: bool
    xAutomaticContentMinSizeNeedsUpdate: bool
    xUpdatingAutomaticContentMinSize: bool
    xMaxSize: Size
    xResizeIncrements: Size
    xFrameAutosaveName: string
    xKeyBindings: KeyBindingTable
    xPendingKeySequence: seq[events.KeyEvent]
    xSuppressShortcutText: bool
    xSuppressedShortcutText: string
    xUiScaleOverride: Option[float32]
    xHostWindow: HostWindow
    xHostFocused: bool
    when defined(ios):
      xKeyboardActive: bool
      xContentInsets: EdgeInsets
    when defined(linux) or defined(bsd):
      xLayerSurface: Option[nimkitBackend.LayerSurfaceConfig]
    xRenderThreads: WindowRenderThreads
    xRenderWorker: WindowRenderWorker
    xThreadRenderer: ThreadRendererClient
    xThreadHost: ThreadHostClient
    xDeferredNativeRender: bool
    when defined(macosx) and not defined(ios):
      xLastCompositorScroll: MonoTime
      xCompositorRefreshPending: bool
      xCompositorRefreshNeeded: bool
    xAfterRenderWork: seq[MainThreadWork]
    xInitialRepaintPending: bool
    when devControlAvailable:
      xDevCapture: proc(capture: RenderCapture) {.closure.}
      xDevCaptureSubmitted: bool
      xDevCaptureId: uint64
    xAnimationScheduler: AnimationScheduler
    xAnimationClock: AnimationSchedulerClock
    xInsertionPointBlinkAnimation: Animation
    xInsertionPointBlinkTarget: TextView
    xOwnerWindow: Window
    xAuxiliaryWindows: seq[Window]
    xParentWindow: Window
    xChildWindows: seq[Window]
    xSheet: Window
    xSheetParent: Window
    xIsPopup: bool
    xPopupPlacement: siwinshim.PopupPlacement
    xPopupFocusContent: bool
    xPanelOwner: BackRef[Responder]
    xPopupDelegate: BackRef[Responder]
    xTransientSession: TransientSession
    xLastTransientDismissReason: DismissReason
    xMouseCaptureView: View
    xMouseActiveView: View
    xMouseHoverView: View
    xToolTipTarget: View
    xToolTipText: string
    xToolTipPoint: Point
    xToolTipOverlay: TooltipOverlayView
    xToolTipDelayAnimation: Animation
    xMousePolicyStopResponder: Responder
    xMouseTrackingEvent: MouseEvent
    xHasMouseTrackingEvent: bool
    xMomentumScrollTarget: View
    xMomentumScrollContentPoint: Point
    xMouseClickCount: int
    xLastClickPoint: Point
    xLastClickButton: events.MouseButton
    xLastClickView: View
    xLastClickCount: int
    xLastClickTime: float
    xHasLastClick: bool
    xVisibleRequested: bool
    xClosed: bool
    xTransparent: bool
    xBackdrop: WindowBackdropEffect
    xBackdropActive: bool
    xUndoManager: UndoManager

  TransientSession = object
    active: bool
    ownerResponder: Responder
    transientWindow: Window
    popupHost: PopupHost
    restoreResponder: Responder
    restoresFocus: bool
    onDismiss: TransientDismissHandler
    onKeyDown: TransientKeyDownHandler

  ## Presents a view as either an inline popover or a transient native window.
  ##
  ## PopupHost owns the presentation lifecycle while the caller owns the
  ## content view and decides what the content does when it is dismissed.
  PopupHost* = ref object of Responder
    xOwner: BackRef[Window]
    xAnchor: BackRef[View]
    xContent: View
    xInlineParent: BackRef[View]
    xInlineFrame: Rect
    xUsesInlineFrame: bool
    xPopupWindow: Window
    xPopupSize: Size
    xTitle: string
    xPopupPresentation: PopupPresentation
    xRestoreResponder: BackRef[Responder]
    xRequestedTransientOwner: BackRef[Responder]
    xManagesTransientSession: bool
    xFocusContent: bool
    xBehaviorDelegate: BackRef[Responder]
    xOnDismiss: PopupHostDismissHandler
    xOnKeyDown: TransientKeyDownHandler
    xPlaceAbove: bool
    xRestoreCurrentResponderIfNil: bool
    xRestoresFocus: bool
    xPopupOpen: bool
    xAnchorChain: seq[BackRef[View]]
    xRepositionPending: bool

  PopoverPresenter* = PopupHost

  PopupHostDismissHandler* = proc(host: PopupHost, reason: DismissReason) {.closure.}

when defined(linux) or defined(bsd):
  type
    LayerSurfaceLayer* = nimkitBackend.LayerSurfaceLayer
    LayerSurfaceAnchor* = nimkitBackend.LayerSurfaceAnchor
    LayerSurfaceKeyboardMode* = nimkitBackend.LayerSurfaceKeyboardMode
    LayerSurfaceMargins* = nimkitBackend.LayerSurfaceMargins
    LayerSurfaceConfig* = nimkitBackend.LayerSurfaceConfig

  const
    lslBackground* = nimkitBackend.lslBackground
    lslBottom* = nimkitBackend.lslBottom
    lslTop* = nimkitBackend.lslTop
    lslOverlay* = nimkitBackend.lslOverlay
    lsaTop* = nimkitBackend.lsaTop
    lsaBottom* = nimkitBackend.lsaBottom
    lsaLeft* = nimkitBackend.lsaLeft
    lsaRight* = nimkitBackend.lsaRight
    lskNone* = nimkitBackend.lskNone
    lskExclusive* = nimkitBackend.lskExclusive
    lskOnDemand* = nimkitBackend.lskOnDemand

type EventDispatchResult = object
  handled: bool
  responder: Responder

type KeyCommandDispatchResult = object
  recognized: bool
  dispatch: EventDispatchResult
  unmatchedEvents: seq[events.KeyEvent]

type CaretBlinkAnimation = ref object of Animation
  textView: TextView

var
  savedWindowFrames: Table[string, Rect]
  savedWindowFramesReady: bool

protocol WindowLifecycleProtocol {.selectorScope: protocol.}:
  method shouldSetContentView*(v: View): bool {.optional.}

protocol WindowLifecycleEvents:
  proc willSetContentView*(w: Window, v: View) {.signal.}
  proc didSetContentView*(w: Window, oldView: View) {.signal.}
  proc willClose*(w: Window) {.signal.}
  proc didClose*(w: Window) {.signal.}

protocol WindowFocusProtocol {.selectorScope: protocol.}:
  method shouldMakeFirstResponder*(r: Responder): bool {.optional.}

protocol WindowFocusEvents:
  proc didChangeFirstResponder*(w: Window, previous: Responder) {.signal.}
  proc didBecomeKeyWindow*(w: Window) {.signal.}
  proc didResignKeyWindow*(w: Window) {.signal.}
  proc didBecomeMainWindow*(w: Window) {.signal.}
  proc didResignMainWindow*(w: Window) {.signal.}

protocol WindowDelegateProtocol:
  method windowShouldClose*(w: Window): bool {.optional.}
  method windowWillClose*(w: Window) {.optional.}
  method windowDidClose*(w: Window) {.optional.}
  method windowDidBecomeKey*(w: Window) {.optional.}
  method windowDidResignKey*(w: Window) {.optional.}
  method windowDidBecomeMain*(w: Window) {.optional.}
  method windowDidResignMain*(w: Window) {.optional.}
  method windowWillBeginSheet*(sheet: Window) {.optional.}
  method windowDidEndSheet*(sheet: Window) {.optional.}

protocol WindowAppearanceEvents:
  proc didChangeEffectiveAppearance*(w: Window, appearance: Appearance) {.signal.}

protocol WindowPopupProtocol {.selectorScope: protocol.}:
  method shouldDismiss*(reason: DismissReason): bool {.optional.}

protocol PopupWindowDelegateProtocol:
  method popupWindowDidClose*(window: Window) {.optional.}

protocol PopupHostBehavior:
  method popupHostDismissed*(host: PopupHost, reason: DismissReason) {.optional.}
  method handlePopupHostKey*(event: events.KeyEvent): bool {.optional.}

protocol WindowPopupEvents:
  proc didDismissTransientSession*(w: Window, reason: DismissReason) {.signal.}
  proc didChangePopupPresentation*(w: Window, present: PopupPresentation) {.signal.}

const ClickSlop = 4.0'f32
const FramelessResizeBorder = 6.0'f32
  ## The band along a frameless window's edges that resizes it.
const ClickInterval = 0.5
const WindowDidOrderFrontSelector = "_nimkitWindowDidOrderFront"
const WindowDidOrderBackSelector = "_nimkitWindowDidOrderBack"
const WindowDidOrderOutSelector = "_nimkitWindowDidOrderOut"
const WindowDidCloseSelector = "_nimkitWindowDidClose"

proc ensureWindowFrameStore() =
  if not savedWindowFramesReady:
    savedWindowFrames = initTable[string, Rect]()
    savedWindowFramesReady = true

func defaultWindowFrame*(): Rect =
  rect(100.0'f32, 100.0'f32, 640.0'f32, 480.0'f32)

proc makeFirstResponder*(window: Window, responder: Responder): bool
proc makeFirstResponder*(window: Window, responder: Responder, focusVisible: bool): bool
proc fieldEditor*(window: Window): FieldEditor
proc fieldEditorClient*(window: Window): Responder
proc initialFirstResponder*(window: Window): View
proc setInitialFirstResponder*(window: Window, view: View)
proc autorecalculatesKeyViewLoop*(window: Window): bool
proc setAutorecalculatesKeyViewLoop*(window: Window, value: bool)
proc recalculateKeyViewLoop*(window: Window)
proc selectKeyViewFollowingView*(window: Window, view: View): bool {.discardable.}
proc selectKeyViewPrecedingView*(window: Window, view: View): bool {.discardable.}
proc effectiveAppearance*(window: Window): Appearance
proc effectivePopupPresentation*(window: Window): PopupPresentation
proc resolvedPopupPresentation*(
  window: Window, preference: PopupPresentation
): PopupPresentation

proc supportsNativePopupWindows*(window: Window): bool
when devControlAvailable:
  proc completeDevCapture(window: Window, capture: RenderCapture)

proc close*(window: Window)
proc releaseThreadRenderer(window: Window)
proc setKeyWindow*(window: Window, value: bool)
proc setMainWindow*(window: Window, value: bool)
proc postWindowNotification(window: Window, kind: NotificationKind)
proc postWindowAppearanceNotification(window: Window)
proc canClose*(window: Window): bool
proc canMiniaturize*(window: Window): bool
proc canZoom*(window: Window): bool
proc validateWindowCommand*(window: Window, selector: ActionSelector): Option[bool]
proc undoManagerFor*(window: Window): UndoManager
proc setUndoManager*(window: Window, undoManager: UndoManager)
proc miniaturize*(window: Window)
proc deminiaturize*(window: Window)
proc zoom*(window: Window)
proc endSheet*(window: Window, sheet: Window = nil)
proc closeAuxiliaryWindows(window: Window, notifyDone = true)
proc hasActiveTransientSession*(window: Window): bool
proc transientOwner*(window: Window): Responder
proc beginTransientSession*(
  window: Window,
  owner: Responder,
  transientWindow: Window = nil,
  restoreResponder: Responder = nil,
  onDismiss: TransientDismissHandler = nil,
  restoreCurrentResponderIfNil = true,
  onKeyDown: TransientKeyDownHandler = nil,
  restoresFocus = true,
)

proc dismissTransientSession*(
  window: Window, reason: DismissReason
): bool {.discardable.}

proc endTransientSession*(
  window: Window, reason = tdrProgrammatic
): bool {.discardable.}

proc nativeContentScale*(window: Window): float32
proc useThreadRenderer*(window: Window, renderer: ThreadRendererClient)
proc newPopupWindow*(
  owner: Window,
  anchorFrame: Rect,
  popupSize: Size,
  title = "Popup",
  placeAbove = false,
  focusContent = true,
): Window

proc newPopupHost*(
  owner: Window,
  anchor: View,
  content: View,
  popupSize: Size,
  title = "Popup",
  presentation = ppAutomatic,
  restoreResponder: Responder = nil,
  transientOwner: Responder = nil,
  inlineParent: View = nil,
  inlineFrame: Rect = AutoRect,
  placeAbove = false,
  onDismiss: PopupHostDismissHandler = nil,
  restoreCurrentResponderIfNil = true,
  managesTransientSession = true,
  focusContent = true,
  onKeyDown: TransientKeyDownHandler = nil,
  restoresFocus = true,
  behaviorDelegate: Responder = nil,
): PopupHost

proc popupOpen*(host: PopupHost): bool
proc `popupOpen=`*(host: PopupHost, value: bool)
proc popupWindow*(host: PopupHost): Window
proc popupSize*(host: PopupHost): Size
proc popupPresentation*(host: PopupHost): PopupPresentation
proc `popupPresentation=`*(host: PopupHost, value: PopupPresentation)
proc effectivePopupPresentation*(host: PopupHost): PopupPresentation
proc presentPopup*(host: PopupHost): bool {.discardable.}
proc dismissPopup*(host: PopupHost, reason = tdrProgrammatic): bool {.discardable.}
proc repositionPopup*(host: PopupHost)
proc resizePopup*(host: PopupHost, size: Size)
proc followAnchor(host: PopupHost)
proc stopFollowingAnchor(host: PopupHost)

proc needsDisplayUpdate*(window: Window): bool
proc isVisible*(window: Window): bool
proc ensureNativeWindow*(window: Window)
proc requestNativeDisplayUpdate*(window: Window)
proc requestNativeDisplayUpdateIfNeeded*(window: Window): bool {.discardable.}
proc animationScheduler*(window: Window): AnimationScheduler
proc animationClock*(window: Window): AnimationSchedulerClock
proc startAnimationClock*(window: Window)
proc stopAnimationClock*(window: Window)
proc startAnimation*(window: Window, animation: Animation): bool {.discardable.}
proc stopAnimation*(
  window: Window, animation: Animation, finished = false
): bool {.discardable.}

proc drainAnimations*(window: Window): int {.discardable.}
proc nextAnimationDeadline*(window: Window, now: MonoTime): Option[MonoTime]
proc updateInsertionPointBlink(window: Window)
proc clearToolTip(window: Window)
proc updateToolTip(window: Window, target: View, contentPoint: Point)

proc refreshAutomaticContentMinSize(window: Window)
proc syncNativeGeometry(window: Window): Size
proc syncNativeSizeLimits(window: Window)
proc dispatchKeyEventInChain(
  window: Window, target: Responder, event: events.KeyEvent, selector: KeyEventSelector
): EventDispatchResult

proc keyViewCommandStartView(window: Window, sender: DynamicAgent): View

protocol DefaultWindowKeyViewCommands of KeyViewCommandProtocol:
  method insertTab(window: Window, args: ActionArgs) =
    let start = window.keyViewCommandStartView(args.sender)
    discard window.selectKeyViewFollowingView(start)

  method insertBacktab(window: Window, args: ActionArgs) =
    let start = window.keyViewCommandStartView(args.sender)
    discard window.selectKeyViewPrecedingView(start)

  method selectNextKeyView(window: Window, args: ActionArgs) =
    let start = window.keyViewCommandStartView(args.sender)
    discard window.selectKeyViewFollowingView(start)

  method selectPreviousKeyView(window: Window, args: ActionArgs) =
    let start = window.keyViewCommandStartView(args.sender)
    discard window.selectKeyViewPrecedingView(start)

protocol DefaultWindowCommands of MenuCommandProtocol:
  method performClose(window: Window, args: ActionArgs) =
    if window.canClose():
      window.close()

  method performMiniaturize(window: Window, args: ActionArgs) =
    window.miniaturize()

  method performZoom(window: Window, args: ActionArgs) =
    window.zoom()

protocol DefaultWindowUndoManagerProvider of UndoManagerProvider:
  method undoManager(window: Window): Option[UndoManager] =
    some(window.undoManagerFor())

protocol DefaultWindowValidations of UserInterfaceValidations:
  method validateUserInterfaceItem(window: Window, args: ValidationArgs): bool =
    let validation = window.validateWindowCommand(args.action)
    if validation.isSome:
      return validation.get()
    args.action.name.len > 0 and window.respondsTo(args.action.name)

protocol CaretBlinkAnimationProtocol of AnimationProtocol:
  method updateCurrentTime(animation: CaretBlinkAnimation, currentTime: Duration) =
    discard currentTime
    if animation.textView.isNil:
      return
    let visible = animation.progress{} < 0.5'f32
    if animation.textView.insertionPointVisible() != visible:
      animation.textView.insertionPointVisible = visible

const
  ToolTipShowDelayMilliseconds = 500
  ToolTipMaximumWidth = 480.0'f32
  ToolTipRichMaximumWidth = 640.0'f32
  ToolTipWindowMargin = 6.0'f32
  ToolTipPointerOffset = initPoint(12.0'f32, 18.0'f32)
  ToolTipFlippedGap = 10.0'f32

proc toolTipLayout(overlay: TooltipOverlayView, style: TooltipStyle): TooltipLayout =
  let
    bounds = overlay.bounds()
    maximumBubbleWidth = min(
      (if overlay.xRichText.isNil: ToolTipMaximumWidth else: ToolTipRichMaximumWidth),
      max(bounds.size.width - ToolTipWindowMargin * 2.0'f32, 0.0'f32),
    )
    maximumTextWidth = max(maximumBubbleWidth - style.padding.horizontal(), 0.0'f32)
  if overlay.xText.len == 0 or maximumTextWidth <= 0.0'f32:
    return

  let
    maximumTextHeight = max(
      bounds.size.height - ToolTipWindowMargin * 2.0'f32 - style.padding.vertical(),
      0.0'f32,
    )
    storage = block:
      if overlay.xRichText.isNil:
        var attributes = defaultTextAttributes(style.text.color, style.text.fontSize)
        attributes.paragraphStyle.lineBreakMode = tlbmCharWrapping
        newTextStorage(overlay.xText, attributes)
      else:
        overlay.xRichText
  result.glyphs = textLayout(
    rect(0, 0, maximumTextWidth, maximumTextHeight), storage, style.text, wrap = true
  )
  let
    naturalSize = initSize(
      min(maximumTextWidth, result.glyphs.bounding.w),
      min(maximumTextHeight, result.glyphs.bounding.h),
    )
    bubbleSize = initSize(
      min(naturalSize.width + style.padding.horizontal(), maximumBubbleWidth),
      naturalSize.height + style.padding.vertical(),
    )
    minimumX = bounds.origin.x + ToolTipWindowMargin
    minimumY = bounds.origin.y + ToolTipWindowMargin
    maximumX = max(minimumX, bounds.maxX - ToolTipWindowMargin - bubbleSize.width)
    maximumY = max(minimumY, bounds.maxY - ToolTipWindowMargin - bubbleSize.height)

  var
    x = overlay.xAnchor.x + ToolTipPointerOffset.x
    y = overlay.xAnchor.y + ToolTipPointerOffset.y
  if y + bubbleSize.height > bounds.maxY - ToolTipWindowMargin:
    y = overlay.xAnchor.y - bubbleSize.height - ToolTipFlippedGap
  x = min(max(x, minimumX), maximumX)
  y = min(max(y, minimumY), maximumY)

  result.bubbleRect = rect(initPoint(x, y), bubbleSize)
  result.textRect = rect(
    x + style.padding.left,
    y + style.padding.top,
    max(bubbleSize.width - style.padding.horizontal(), 0.0'f32),
    max(bubbleSize.height - style.padding.vertical(), 0.0'f32),
  )

protocol TooltipOverlayDrawing of ViewDrawingProtocol:
  method drawLevel(overlay: TooltipOverlayView): ZLevel =
    TooltipDrawLevel

  method draw(overlay: TooltipOverlayView, context: DrawContext) =
    let
      style = context.appearance.resolveTooltipStyle()
      layout = overlay.toolTipLayout(style)
    if layout.bubbleRect.isEmpty:
      return
    let bubble = context.addRenderRectangle(
      TooltipDrawLevel,
      context.renderParent(),
      context.renderRectFor(layout.bubbleRect),
      style.box.fill,
      style.box.borderColor,
      style.box.borderWidth,
      style.box.cornerRadius,
      shadows = style.box.shadows,
      cornerRadii = style.box.cornerRadii,
    )
    discard context.addText(TooltipDrawLevel, bubble, layout.textRect, layout.glyphs)

protocol TooltipOverlayHitTesting of ViewProtocol:
  method pointInside(overlay: TooltipOverlayView, point: Point): bool =
    discard overlay
    discard point
    false

proc newTooltipOverlayView(): TooltipOverlayView =
  result = TooltipOverlayView()
  initViewFields(result, rect(0.0, 0.0, 0.0, 0.0))
  result.usesThemedRootBackground = false
  result.translatesAutoresizingMaskIntoConstraints = false
  result.accessibilityIgnored = true
  discard result.withProtocol(TooltipOverlayDrawing)
  discard result.withProtocol(TooltipOverlayHitTesting)

proc newWindow*(
    title = "KNutella Window", frame: Rect = defaultWindowFrame(), transparent = false
): Window =
  let resolvedFrame = frame.resolveAutoRect(defaultWindowFrame())
  result = Window(
    xFrame: resolvedFrame,
    xTitle: title,
    xStyleMask: {wsmTitled, wsmClosable, wsmMiniaturizable, wsmResizable},
    xLevel: wlNormal,
    xMinSize: initSize(1.0'f32, 1.0'f32),
    xMaxSize: initSize(float32.high, float32.high),
    xResizeIncrements: initSize(1.0'f32, 1.0'f32),
    xAutorecalculatesKeyViewLoop: true,
    xKeyBindings: initDefaultKeyBindings(),
    xHostFocused: true,
    xTransparent: transparent,
  )
  initResponder(result)
  discard result.withProtocol(DefaultWindowKeyViewCommands)
  discard result.withProtocol(DefaultWindowCommands)
  discard result.withProtocol(DefaultWindowUndoManagerProvider)
  discard result.withProtocol(DefaultWindowValidations)

when defined(linux) or defined(bsd):
  proc newLayerSurfaceWindow*(
      title: string, frame: Rect, config: LayerSurfaceConfig, transparent = false
  ): Window =
    result = newWindow(title, frame, transparent)
    result.xLayerSurface = some(config)
    result.xStyleMask = {wsmNonactivatingPanel}
    result.xLevel = wlStatus

proc stopToolTipDelay(window: Window) =
  let animation = window.xToolTipDelayAnimation
  window.xToolTipDelayAnimation = nil
  if not animation.isNil:
    discard window.stopAnimation(animation)

proc clearToolTip(window: Window) =
  window.stopToolTipDelay()
  window.xToolTipTarget = nil
  window.xToolTipText.setLen(0)
  if not window.xToolTipOverlay.isNil:
    window.xToolTipOverlay.xText.setLen(0)
    window.xToolTipOverlay.xRichText = nil
    if not window.xToolTipOverlay.superview().isNil:
      window.xToolTipOverlay.removeFromSuperview()

proc currentToolTipText(window: Window, target: View): string =
  target.toolTipAtPoint(target.pointFromView(window.xToolTipPoint, window.xContentView))

proc finishToolTipDelay(window: Window) {.slot.} =
  window.xToolTipDelayAnimation = nil
  let
    target = window.xToolTipTarget
    content = window.xContentView
  if target.isNil or content.isNil or window.hasActiveTransientSession() or
      not content.containsView(target):
    window.clearToolTip()
    return

  let text = window.currentToolTipText(target)
  if text.len == 0:
    window.clearToolTip()
    return

  if window.xToolTipOverlay.isNil:
    window.xToolTipOverlay = newTooltipOverlayView()
  let
    overlay = window.xToolTipOverlay
    contentBounds = content.bounds()
  window.xToolTipText = text
  overlay.xText = text
  overlay.xAnchor = initPoint(
    window.xToolTipPoint.x - contentBounds.origin.x,
    window.xToolTipPoint.y - contentBounds.origin.y,
  )
  overlay.frame = contentBounds
  if overlay.superview() != content:
    if not overlay.superview().isNil:
      overlay.removeFromSuperview()
    content.addSubview(overlay)
  overlay.needsDisplay = true

proc scheduleToolTip(window: Window) =
  if window.xToolTipTarget.isNil or window.xToolTipDelayAnimation != nil:
    return
  let animation =
    newPauseAnimation(initDuration(milliseconds = ToolTipShowDelayMilliseconds))
  animation.connect(finished, window, finishToolTipDelay)
  window.xToolTipDelayAnimation = animation
  if not window.startAnimation(animation):
    window.xToolTipDelayAnimation = nil

proc toolTipTarget(view, content: View, contentPoint: Point): View =
  var candidate = view
  while not candidate.isNil:
    if candidate.toolTipAtPoint(candidate.pointFromView(contentPoint, content)).len > 0:
      return candidate
    candidate = candidate.superview()

proc updateToolTip(window: Window, target: View, contentPoint: Point) =
  if window.hasActiveTransientSession():
    window.clearToolTip()
    return

  let
    candidate = target.toolTipTarget(window.xContentView, contentPoint)
    text =
      if candidate.isNil:
        ""
      else:
        candidate.toolTipAtPoint(
          candidate.pointFromView(contentPoint, window.xContentView)
        )
  if candidate == window.xToolTipTarget and text == window.xToolTipText:
    if candidate.isNil:
      return
    if window.xToolTipOverlay.isNil or window.xToolTipOverlay.superview().isNil:
      window.xToolTipPoint = contentPoint
      window.scheduleToolTip()
    return

  window.clearToolTip()
  if candidate.isNil:
    return
  window.xToolTipTarget = candidate
  window.xToolTipText = text
  window.xToolTipPoint = contentPoint
  window.scheduleToolTip()

proc showToolTipAtPoint*(
    window: Window, target: View, point: Point, richText: TextStorage = nil
) =
  ## Present asynchronously obtained tooltip text for the currently hovered view.
  if window.isNil or target.isNil or window.xContentView.isNil or
      window.xMouseHoverView != target or not window.xContentView.containsView(target):
    return
  let contentPoint = target.pointToView(point, window.xContentView)
  window.updateToolTip(target, contentPoint)
  if window.xToolTipTarget == target:
    window.stopToolTipDelay()
    window.finishToolTipDelay()
    if not window.xToolTipOverlay.isNil:
      window.xToolTipOverlay.xRichText = richText
      window.xToolTipOverlay.needsDisplay = true

proc hideToolTipForView*(window: Window, target: View) =
  ## Dismiss a tooltip only when it belongs to this view.
  if not window.isNil and window.xToolTipTarget == target:
    window.clearToolTip()

proc prepareToolTipForDisplay(window: Window) =
  let
    target = window.xToolTipTarget
    content = window.xContentView
  if target.isNil:
    return
  if content.isNil or window.hasActiveTransientSession() or
      not content.containsView(target):
    window.clearToolTip()
    return
  let text = window.currentToolTipText(target)
  if text.len == 0:
    window.clearToolTip()
    return
  if window.xToolTipOverlay.isNil or window.xToolTipOverlay.superview() != content:
    return

  let contentBounds = content.bounds()
  window.xToolTipText = text
  if window.xToolTipOverlay.xText != text:
    window.xToolTipOverlay.xText = text
    window.xToolTipOverlay.needsDisplay = true
  window.xToolTipOverlay.xAnchor = initPoint(
    window.xToolTipPoint.x - contentBounds.origin.x,
    window.xToolTipPoint.y - contentBounds.origin.y,
  )
  window.xToolTipOverlay.frame = contentBounds

proc newPanel*(title = "Panel", frame: Rect = defaultWindowFrame()): Panel =
  result = newWindow(title, frame)
  result.xLevel = wlFloating
  result.xStyleMask = {wsmTitled, wsmClosable, wsmUtilityWindow}

proc panelOwner*(window: Window): Responder =
  ## The dialog whose controls should stay live for a modal session.
  window.xPanelOwner.target

proc newAlert*(
    messageText: string,
    informativeText = "",
    style = asInformational,
    buttons: openArray[string] = ["OK"],
): Alert =
  result = Alert(
    messageText: messageText,
    informativeText: informativeText,
    style: style,
    window: newPanel(messageText, rect(100, 100, 360, 160)),
  )
  initResponder(result)
  result.window.xPanelOwner.target = Responder(result)
  for index, button in buttons:
    result.buttons.add button
    result.buttonResponses.add(
      if index == 0:
        1
      else:
        index + 1
    )

proc newOpenPanel*(): OpenPanel =
  result = OpenPanel(
    window: newPanel("Open", rect(100, 100, 760, 540)),
    prompt: "Open",
    canChooseFiles: true,
  )
  initResponder(result)
  result.window.xPanelOwner.target = Responder(result)

proc newSavePanel*(): SavePanel =
  result = SavePanel(window: newPanel("Save", rect(100, 100, 760, 580)), prompt: "Save")
  initResponder(result)
  result.window.xPanelOwner.target = Responder(result)

proc popupPixels(value: float32, scale: float32, minimum: int32): int32 {.inline.} =
  max((value * scale).round().int32, minimum)

proc popupPlacement(
    anchorFrame: Rect, popupSize: Size, scale: float32, placeAbove: bool
): siwinshim.PopupPlacement =
  siwinshim.PopupPlacement(
    anchorRectPos: vmath.ivec2(
      popupPixels(anchorFrame.origin.x, scale, 0),
      popupPixels(anchorFrame.origin.y, scale, 0),
    ),
    anchorRectSize: vmath.ivec2(
      popupPixels(anchorFrame.size.width, scale, 1),
      popupPixels(anchorFrame.size.height, scale, 1),
    ),
    size: vmath.ivec2(
      popupPixels(popupSize.width, scale, 1), popupPixels(popupSize.height, scale, 1)
    ),
    anchor: if placeAbove: siwinshim.Edge.topLeft else: siwinshim.Edge.bottomLeft,
    gravity: if placeAbove: siwinshim.Edge.bottomLeft else: siwinshim.Edge.topLeft,
    offset: vmath.ivec2(0, 0),
    constraintAdjustment: {
      siwinshim.PopupConstraintAdjustment.pcaFlipY,
      siwinshim.PopupConstraintAdjustment.pcaSlideX,
      siwinshim.PopupConstraintAdjustment.pcaResizeY,
    },
    reactive: true,
  )

proc frame*(window: Window): Rect =
  window.xFrame

func componentMaximum(a, b: Size): Size =
  initSize(max(a.width, b.width), max(a.height, b.height))

func normalizedMinimumSize(size: Size): Size =
  initSize(max(size.width, 0.0'f32), max(size.height, 0.0'f32))

proc contentMinSize*(window: Window): Size =
  window.refreshAutomaticContentMinSize()
  window.xContentMinSize.componentMaximum(window.xAutomaticContentMinSize)

proc effectiveMinimumSize(window: Window): Size =
  window.xMinSize.componentMaximum(window.contentMinSize())

proc effectiveMaximumSize(window: Window): Size =
  window.xMaxSize.componentMaximum(window.effectiveMinimumSize())

proc boundedWindowSize(window: Window, size: Size): Size =
  let
    minimum = window.effectiveMinimumSize()
    maximum = window.effectiveMaximumSize()
  initSize(
    min(max(size.width, minimum.width), maximum.width),
    min(max(size.height, minimum.height), maximum.height),
  )

proc contentFrame(window: Window): Rect =
  result = rect(initPoint(0, 0), window.xFrame.size)
  when defined(ios):
    result = result.inset(window.xContentInsets)

proc setFrame*(window: Window, frame: Rect) =
  when defined(ios):
    if window.xHostWindow.isReady:
      # The scene fixes the size and position, even for desktop apps with
      # minimum or maximum window sizes.
      return
  let boundedFrame = rect(frame.origin, window.boundedWindowSize(frame.size))
  if window.xFrame == boundedFrame:
    return
  window.xFrame = boundedFrame
  if not window.xContentView.isNil:
    window.xContentView.frame = window.contentFrame()
  if not window.xHostWindow.isNil:
    window.xHostWindow.setLogicalSize(boundedFrame.size)
    window.xHostWindow.updatePresentationTarget()
    window.requestNativeDisplayUpdate()

proc `frame=`*(window: Window, frame: Rect) =
  window.setFrame(frame)

proc title*(window: Window): string =
  window.xTitle

proc icon*(window: Window): ImageResource =
  window.xIcon

proc `icon=`*(window: Window, icon: ImageResource) =
  window.xIcon = icon
  if not window.xHostWindow.isNil:
    window.xHostWindow.setIcon(icon)

proc styleMask*(window: Window): set[WindowStyleMask] =
  window.xStyleMask

proc applyDecorations(window: Window) =
  ## Without `wsmTitled` the window has no system title bar or border: the app
  ## draws its own, and a resizable window keeps a band along its edges.
  let
    frameless = wsmTitled notin window.xStyleMask
    border =
      if frameless and wsmResizable in window.xStyleMask:
        FramelessResizeBorder
      else:
        0.0'f32
  window.xHostWindow.setFrameless(frameless)
  window.xHostWindow.setResizeBorder(border)

proc `styleMask=`*(window: Window, mask: set[WindowStyleMask]) =
  let wasFrameless = wsmTitled notin window.xStyleMask
  window.xStyleMask = mask
  # Titled windows that stay titled keep the system's decorations untouched.
  if not window.xHostWindow.isNil and (wasFrameless or wsmTitled notin mask):
    window.applyDecorations()

proc level*(window: Window): WindowLevel =
  window.xLevel

proc `level=`*(window: Window, level: WindowLevel) =
  window.xLevel = level

proc delegate*(window: Window): DynamicAgent =
  window.xDelegate

proc `delegate=`*(window: Window, delegate: DynamicAgent) =
  window.xDelegate = delegate

proc `delegate=`*(window: Window, delegate: Responder) =
  window.delegate = DynamicAgent(delegate)

proc undoManagerFor*(window: Window): UndoManager =
  if window.xUndoManager.isNil:
    window.xUndoManager = newUndoManager()
  window.xUndoManager

proc setUndoManager*(window: Window, undoManager: UndoManager) =
  window.xUndoManager = undoManager

proc `undoManager=`*(window: Window, undoManager: UndoManager) =
  window.setUndoManager(undoManager)

proc contentView*(window: Window): View =
  window.xContentView

proc invertScrolling*(window: Window): bool =
  ## Whether wheel scrolling is inverted for this window.
  window.xInvertScrolling

proc `invertScrolling=`*(window: Window, inverted: bool) =
  ## Set whether wheel scrolling is inverted for this window.
  window.xInvertScrolling = inverted

proc isKeyWindow*(window: Window): bool =
  window.xIsKeyWindow

proc isMainWindow*(window: Window): bool =
  window.xIsMainWindow

proc isMiniaturized*(window: Window): bool =
  window.xMiniaturized

proc isZoomed*(window: Window): bool =
  window.xZoomed

proc minSize*(window: Window): Size =
  window.xMinSize

proc `minSize=`*(window: Window, size: Size) =
  window.xMinSize = size.normalizedMinimumSize()
  window.syncNativeSizeLimits()
  window.setFrame(window.xFrame)

proc `contentMinSize=`*(window: Window, size: Size) =
  window.xContentMinSize = size.normalizedMinimumSize()
  window.syncNativeSizeLimits()
  window.setFrame(window.xFrame)

proc automaticallyAdjustsContentMinSize*(window: Window): bool =
  window.xAutomaticallyAdjustsContentMinSize

proc `automaticallyAdjustsContentMinSize=`*(window: Window, value: bool) =
  if window.xAutomaticallyAdjustsContentMinSize == value:
    return
  window.xAutomaticallyAdjustsContentMinSize = value
  window.xAutomaticContentMinSizeNeedsUpdate = true
  window.refreshAutomaticContentMinSize()

proc maxSize*(window: Window): Size =
  window.xMaxSize

proc `maxSize=`*(window: Window, size: Size) =
  window.xMaxSize = size
  window.syncNativeSizeLimits()
  window.setFrame(window.xFrame)

proc resizeIncrements*(window: Window): Size =
  window.xResizeIncrements

proc `resizeIncrements=`*(window: Window, size: Size) =
  window.xResizeIncrements = size

proc frameAutosaveName*(window: Window): string =
  window.xFrameAutosaveName

proc savedFrameForName*(name: string): Option[Rect] =
  if name.len == 0:
    return none(Rect)
  ensureWindowFrameStore()
  if name in savedWindowFrames:
    return some(savedWindowFrames[name])
  none(Rect)

proc saveFrameUsingName*(window: Window, name: string): bool {.discardable.} =
  if name.len == 0:
    return false
  ensureWindowFrameStore()
  savedWindowFrames[name] = window.frame()
  true

proc saveFrameUsingName*(window: Window): bool {.discardable.} =
  window.saveFrameUsingName(window.xFrameAutosaveName)

proc setFrameUsingName*(window: Window, name: string): bool {.discardable.} =
  if name.len == 0:
    return false
  window.xFrameAutosaveName = name
  let saved = savedFrameForName(name)
  if saved.isSome:
    window.frame = saved.get()
    return true
  false

proc removeSavedFrameForName*(name: string): bool {.discardable.} =
  if name.len == 0:
    return false
  ensureWindowFrameStore()
  if name notin savedWindowFrames:
    return false
  savedWindowFrames.del(name)
  true

proc `frameAutosaveName=`*(window: Window, name: string) =
  discard window.setFrameUsingName(name)

proc keyBindings*(window: Window): KeyBindingTable =
  window.xKeyBindings

proc cancelKeySequence*(window: Window) =
  window.xPendingKeySequence.setLen(0)

proc setKeyBindings*(window: Window, bindings: KeyBindingTable) =
  window.xKeyBindings = bindings
  window.cancelKeySequence()

proc setKeyBindingProfile*(window: Window, profile: KeyBindingProfile) =
  window.xKeyBindings = initDefaultKeyBindings(profile)
  window.cancelKeySequence()

proc addKeyBinding*(window: Window, stroke: KeyStroke, selector: CommandSelector) =
  window.xKeyBindings.add(stroke, selector)
  window.cancelKeySequence()

proc addKeyBinding*(window: Window, sequence: KeySequence, selector: CommandSelector) =
  window.xKeyBindings.add(sequence, selector)
  window.cancelKeySequence()

proc removeKeyBinding*(window: Window, stroke: KeyStroke): bool {.discardable.} =
  result = window.xKeyBindings.remove(stroke)
  if result:
    window.cancelKeySequence()

proc removeKeyBinding*(window: Window, sequence: KeySequence): bool {.discardable.} =
  result = window.xKeyBindings.remove(sequence)
  if result:
    window.cancelKeySequence()

proc clearKeyBindings*(window: Window) =
  window.xKeyBindings.clear()
  window.cancelKeySequence()

proc bindKey*(
    window: Window, text: string, modifiers: set[KeyModifier], selector: CommandSelector
) =
  window.addKeyBinding(initKeyStroke(text, modifiers), selector)

proc bindKey*(
    window: Window,
    key: events.Key,
    modifiers: set[KeyModifier],
    selector: CommandSelector,
) =
  window.addKeyBinding(initKeyStroke(key, modifiers), selector)

proc bindKey*(
    window: Window, keyCode: int, modifiers: set[KeyModifier], selector: CommandSelector
) =
  window.addKeyBinding(initKeyStroke(keyCode, modifiers), selector)

proc bindSequence*(
    window: Window, strokes: openArray[KeyStroke], selector: CommandSelector
) =
  window.xKeyBindings.bindSequence(strokes, selector)
  window.cancelKeySequence()

proc bindSequence*(window: Window, description: string, selector: CommandSelector) =
  window.addKeyBinding(parseKeySequence(description), selector)

proc bindShortcut*(
    window: Window,
    text: string,
    modifiers: set[ShortcutModifier],
    selector: CommandSelector,
) =
  window.bindKey(text, modifiers.toKeyModifiers(), selector)

proc bindShortcut*(
    window: Window,
    key: events.Key,
    modifiers: set[ShortcutModifier],
    selector: CommandSelector,
) =
  window.bindKey(key, modifiers.toKeyModifiers(), selector)

proc bindShortcuts*(
    window: Window,
    text: string,
    modifiers: set[ShortcutModifier],
    selector: CommandSelector,
) =
  window.bindShortcut(text, modifiers, selector)

proc bindShortcuts*(
    window: Window,
    key: events.Key,
    modifiers: set[ShortcutModifier],
    selector: CommandSelector,
) =
  window.bindShortcut(key, modifiers, selector)

proc propagateAppearance(window: Window) =
  if window.xContentView.isNil:
    return
  window.xContentView.setInheritedAppearance(window.effectiveAppearance())

proc shouldSetContentView(window: Window, view: View): bool =
  window.trySendLocal(shouldSetContentView(), view).get(true)

proc shouldMakeFirstResponder(window: Window, responder: Responder): bool =
  window.trySendLocal(shouldMakeFirstResponder(), responder).get(true)

proc shouldDismissTransientSession(window: Window, reason: DismissReason): bool =
  window.trySendLocal(shouldDismiss(), reason).get(true)

proc hasAppearance*(window: Window): bool =
  window.xHasAppearance

proc appearance*(window: Window): Appearance =
  if not window.xHasAppearance:
    return initAppearance()
  window.xAppearance

proc effectiveAppearance*(window: Window): Appearance =
  if window.xHasAppearance:
    return window.xAppearance
  if window.xHasInheritedAppearance:
    return window.xInheritedAppearance
  if not window.xInheritedAppearance.theme.isInitialized:
    window.xInheritedAppearance = initAppearance()
  window.xInheritedAppearance

proc popupPresentation*(window: Window): PopupPresentation =
  window.xPopupPresentation

proc supportsNativePopupWindows*(window: Window): bool =
  not window.isNil and not window.xHostWindow.isNil and
    window.xHostWindow.supportsPopupWindows()

const NimKitPopupPresentationEnv = "NIMKIT_POPUP_PRESENTATION"

proc configuredPopupPresentation(): PopupPresentation =
  let overrideName =
    if envOverrideAllowed(NimKitPopupPresentationEnv):
      getEnv(NimKitPopupPresentationEnv).strip()
    else:
      ""
  let name =
    if overrideName.len > 0:
      overrideName
    else:
      merendaConfig().popupPresentation.strip()
  case name.toLowerAscii()
  of "inline":
    ppInline
  of "window":
    ppWindow
  else:
    when defined(nimkitInlinePopups): ppInline else: ppWindow

proc resolvedPopupPresentation*(
    window: Window, preference: PopupPresentation
): PopupPresentation =
  var preferred = preference
  if preferred == ppAutomatic:
    if window.isNil:
      return ppInline
    preferred = window.xPopupPresentation
    if preferred == ppAutomatic:
      preferred = configuredPopupPresentation()
  if preferred == ppWindow and window.supportsNativePopupWindows():
    ppWindow
  else:
    ppInline

proc effectivePopupPresentation*(window: Window): PopupPresentation =
  window.resolvedPopupPresentation(ppAutomatic)

proc setPopupPresentation*(window: Window, presentation: PopupPresentation) =
  if window.xPopupPresentation == presentation:
    return
  window.xPopupPresentation = presentation
  emit window.didChangePopupPresentation(window.xPopupPresentation)
  if window.hasActiveTransientSession():
    discard window.dismissTransientSession(tdrProgrammatic)
  else:
    window.closeAuxiliaryWindows()
  if not window.xContentView.isNil:
    window.xContentView.needsDisplay = true

proc setAppearance*(window: Window, appearance: Appearance) =
  window.xAppearance = appearance
  window.xHasAppearance = true
  window.propagateAppearance()
  emit window.didChangeEffectiveAppearance(window.effectiveAppearance())
  window.postWindowAppearanceNotification()

proc clearAppearance*(window: Window) =
  if not window.xHasAppearance:
    return
  window.xAppearance = Appearance()
  window.xHasAppearance = false
  window.propagateAppearance()
  emit window.didChangeEffectiveAppearance(window.effectiveAppearance())
  window.postWindowAppearanceNotification()

proc setInheritedAppearance*(window: Window, appearance: Appearance) =
  window.xInheritedAppearance = appearance
  window.xHasInheritedAppearance = true
  if not window.xHasAppearance:
    window.propagateAppearance()
    emit window.didChangeEffectiveAppearance(window.effectiveAppearance())
    window.postWindowAppearanceNotification()

proc clearInheritedAppearance*(window: Window) =
  window.xInheritedAppearance = Appearance()
  window.xHasInheritedAppearance = false
  if not window.xHasAppearance:
    window.propagateAppearance()
    emit window.didChangeEffectiveAppearance(window.effectiveAppearance())
    window.postWindowAppearanceNotification()

proc clearMouseState(window: Window) =
  if not window.xMouseCaptureView.isNil:
    discard window.xMouseCaptureView.sendLocalIfHandled(mouseCancelled())
  window.clearToolTip()
  if not window.xMouseActiveView.isNil:
    window.xMouseActiveView.active = false
  if not window.xMouseHoverView.isNil:
    window.xMouseHoverView.hovered = false
  window.xMouseCaptureView = nil
  window.xMousePolicyStopResponder = nil
  window.xMouseActiveView = nil
  window.xMouseHoverView = nil
  window.xMouseTrackingEvent = MouseEvent()
  window.xHasMouseTrackingEvent = false
  window.xMouseClickCount = 0
  window.xLastClickView = nil
  window.xHasLastClick = false
  window.xLastClickCount = 0

proc releaseMouseCapture*(window: Window, view: View) =
  ## Releases tracking only when `view` still owns it. No cancellation is sent
  ## back to the owner; callers use this after completing their own cleanup.
  if window.xMouseCaptureView == view:
    window.xMouseCaptureView = nil
    window.xMousePolicyStopResponder = nil
    window.xHasMouseTrackingEvent = false
    if not window.xMouseActiveView.isNil:
      window.xMouseActiveView.active = false
    window.xMouseActiveView = nil

proc setMouseActiveView(window: Window, view: View) =
  if window.xMouseActiveView == view:
    return
  if not window.xMouseActiveView.isNil:
    window.xMouseActiveView.active = false
  window.xMouseActiveView = view
  if not view.isNil:
    view.active = true

proc syncNativeSizeLimits(window: Window) =
  if not window.xHostWindow.isNil:
    window.xHostWindow.setMinimumSize(window.effectiveMinimumSize())
    window.xHostWindow.setMaximumSize(window.effectiveMaximumSize())

proc refreshAutomaticContentMinSize(window: Window) =
  if not window.xAutomaticContentMinSizeNeedsUpdate or
      window.xUpdatingAutomaticContentMinSize:
    return
  window.xAutomaticContentMinSizeNeedsUpdate = false
  window.xUpdatingAutomaticContentMinSize = true
  defer:
    window.xUpdatingAutomaticContentMinSize = false
  let nextSize =
    if window.xAutomaticallyAdjustsContentMinSize and not window.xContentView.isNil:
      window.xContentView.layoutSubtreeIfNeeded()
      window.xContentView.fittingSize()
    else:
      initSize()
  if window.xAutomaticContentMinSize == nextSize:
    return
  window.xAutomaticContentMinSize = nextSize
  window.syncNativeSizeLimits()
  window.setFrame(window.xFrame)

protocol WindowContentLayoutSlots of ViewLayoutInputEvents:
  proc handleWindowContentLayoutChange(
      window: Window, reason: LayoutInvalidationReason
  ) {.slotFor: layoutInputChanged.} =
    if window.xAutomaticallyAdjustsContentMinSize and
        reason in {
          lirSubviews, lirHierarchy, lirDescendantIntrinsic, lirHidden, lirConstraints,
          lirIntrinsic, lirAppearanceMetrics, lirContainerMetrics,
        }:
      window.xAutomaticContentMinSizeNeedsUpdate = true

proc setContentView*(window: Window, view: View) =
  if not window.shouldSetContentView(view):
    return
  if window.xContentView == view:
    window.clearMouseState()
    window.xAutomaticContentMinSizeNeedsUpdate = true
    window.refreshAutomaticContentMinSize()
    return

  let oldContent = window.xContentView
  emit window.willSetContentView(view)
  if not oldContent.isNil:
    window.unobserveProtocol(oldContent, WindowContentLayoutSlots)
    window.clearMouseState()
    if not window.xFirstResponder.isNil and window.xFirstResponder of View:
      let firstResponderView = View(window.xFirstResponder)
      if oldContent.containsView(firstResponderView):
        if not window.makeFirstResponder(nil):
          window.xFirstResponder = nil
    oldContent.moveToWindowOwner(nil)
    oldContent.clearSuperviewForWindowOwner()
    oldContent.clearInheritedAppearance()

  if not view.isNil:
    if not view.superview.isNil:
      view.removeFromSuperview()
    view.clearSuperviewForWindowOwner()
    view.setNextResponder(window)
    view.moveToWindowOwner(window)
    view.setInheritedAppearance(window.effectiveAppearance())

  window.xContentView = view
  window.clearMouseState()
  if not view.isNil:
    view.frame = window.contentFrame()
    window.observeProtocol(view, WindowContentLayoutSlots)
    view.setNeedsLayout()
    view.setNeedsDisplaySubtree()
  if window.xAutorecalculatesKeyViewLoop:
    window.recalculateKeyViewLoop()
  emit window.didSetContentView(oldContent)
  window.xAutomaticContentMinSizeNeedsUpdate = true
  window.refreshAutomaticContentMinSize()
  if not window.xThreadHost.isNil or not window.xHostWindow.isNil:
    window.requestNativeDisplayUpdate()

proc setTitle*(window: Window, title: string) =
  window.xTitle = title
  if not window.xHostWindow.isNil:
    window.xHostWindow.setTitle(title)

proc `title=`*(window: Window, title: string) =
  window.setTitle(title)

proc convertPointToScreen*(window: Window, point: Point): Point =
  point.offset(window.xFrame.origin.x, window.xFrame.origin.y)

proc convertPointFromScreen*(window: Window, point: Point): Point =
  point.offset(-window.xFrame.origin.x, -window.xFrame.origin.y)

proc convertRectToScreen*(window: Window, rect: Rect): Rect =
  rect(window.convertPointToScreen(rect.origin), rect.size)

proc convertRectFromScreen*(window: Window, rect: Rect): Rect =
  rect(window.convertPointFromScreen(rect.origin), rect.size)

proc convertPointToContent*(window: Window, point: Point): Point =
  if window.xContentView.isNil:
    return point
  window.xContentView.pointFromWindow(point)

proc convertPointFromContent*(window: Window, point: Point): Point =
  if window.xContentView.isNil:
    return point
  window.xContentView.pointToWindow(point)

proc convertRectToContent*(window: Window, rect: Rect): Rect =
  if window.xContentView.isNil:
    return rect
  window.xContentView.rectFromWindow(rect)

proc convertRectFromContent*(window: Window, rect: Rect): Rect =
  if window.xContentView.isNil:
    return rect
  window.xContentView.rectToWindow(rect)

proc firstResponder*(window: Window): Responder =
  window.xFirstResponder

proc isAvailableKeyView(window: Window, responder: Responder): bool =
  if not (responder of View):
    return true
  let view = View(responder)
  if view.isHiddenOrHasHiddenAncestor():
    return false
  let owner = view.window()
  if owner == window:
    return true
  owner.isNil and (window.xContentView.isNil or view.responderChainContains(window))

proc canReceiveKeyboardInput*(window: Window, responder: Responder): bool =
  ## A view and any field-editor client must be available in this window.
  if responder.isNil:
    return false
  if responder of FieldEditor:
    let client = FieldEditor(responder).client()
    if not window.isAvailableKeyView(client):
      return false
  window.isAvailableKeyView(responder)

proc fieldEditor*(window: Window): FieldEditor =
  if window.xFieldEditor.isNil:
    window.xFieldEditor = newFieldEditor()
    window.xFieldEditor.setNextResponder(window)
  window.xFieldEditor

proc fieldEditorClient*(window: Window): Responder =
  if window.xFirstResponder of FieldEditor:
    return FieldEditor(window.xFirstResponder).client()
  if not window.xFieldEditor.isNil:
    return window.xFieldEditor.client()

proc insertionPointBlinkTarget(window: Window): TextView =
  if window.xFirstResponder of TextView:
    result = TextView(window.xFirstResponder)

proc shouldBlinkInsertionPoint(window: Window, textView: TextView): bool =
  window.xHostFocused and textView.editable() and textView.isFocused() and
    textView.insertionPointBlinkPeriod() > 0.0'f32

proc insertionPointBlinkDuration(textView: TextView): Duration =
  let
    period = textView.insertionPointBlinkPeriod()
    frames = period * SharedAnimationRate.float32
  if frames >= 1 and frames <= high(uint16).float32 and frames == floor(frames):
    # Avoid truncating fractional frame lengths to whole milliseconds.
    return sharedFrameCadence(every = frames.uint16).interval * 2
  initDuration(milliseconds = int64(max(1.0'f32, period * 2000.0'f32)))

proc newCaretBlinkAnimation(textView: TextView): CaretBlinkAnimation =
  result = CaretBlinkAnimation(textView: textView)
  initAnimationFields(result, textView.insertionPointBlinkDuration(), loopCount = -1)
  # Preserve precise deadlines for periods shorter than one shared frame.
  let period = result.duration div 2
  result.cadence = (
    if period >= sharedFrameCadence().interval: sharedEventCadence()
    else: eventCadence()
  )
  result.progressMarks = [0.5'f32]
  discard result.withProtocol(CaretBlinkAnimationProtocol)

proc stopInsertionPointBlink(window: Window) =
  let
    animation = window.xInsertionPointBlinkAnimation
    target = window.xInsertionPointBlinkTarget
  window.xInsertionPointBlinkAnimation = nil
  window.xInsertionPointBlinkTarget = nil
  if not animation.isNil:
    discard window.stopAnimation(animation)
  if not target.isNil and not target.insertionPointVisible():
    target.insertionPointVisible = true

proc updateInsertionPointBlink(window: Window) =
  let target = window.insertionPointBlinkTarget()
  if target.isNil or not window.shouldBlinkInsertionPoint(target):
    window.stopInsertionPointBlink()
    return

  window.stopInsertionPointBlink()
  target.insertionPointVisible = true
  let animation = newCaretBlinkAnimation(target)
  window.xInsertionPointBlinkTarget = target
  window.xInsertionPointBlinkAnimation = animation
  discard window.startAnimation(animation)

proc resolvedFirstResponder(window: Window, responder: Responder): Responder =
  if responder.isNil:
    return responder
  let defaultEditor = window.fieldEditor()
  if responder.wantsFieldEditor(defaultEditor):
    let editor = responder.fieldEditorForResponder(defaultEditor)
    if not editor.isNil:
      if editor.superview().isNil:
        editor.setNextResponder(window)
      return editor
  responder

proc setFirstResponder(window: Window, responder: Responder, focusVisible: bool): bool =
  let nextResponder = window.resolvedFirstResponder(responder)
  if window.xFirstResponder == nextResponder:
    let changingFieldEditorClient =
      nextResponder of FieldEditor and responder != nextResponder and
      FieldEditor(nextResponder).client() != responder
    if not changingFieldEditorClient:
      if not nextResponder.isNil:
        nextResponder.setFirstResponderFocusState(true, focusVisible)
      window.updateInsertionPointBlink()
      return true

  if not responder.isNil:
    if not responder.focusable():
      return false
    if not responder.shouldBecomeFirstResponder():
      return false
  if not window.shouldMakeFirstResponder(responder):
    return false
  let previousResponder = window.xFirstResponder
  if not previousResponder.isNil and (
    not previousResponder.shouldResignFirstResponder() or
    not previousResponder.resignFirstResponder()
  ):
    if not (previousResponder of FieldEditor) or
        window.canReceiveKeyboardInput(previousResponder):
      return false
    # A field that is no longer available cannot correct its invalid edit.
    discard FieldEditor(previousResponder).cancelEditing()
  if not responder.isNil and nextResponder of FieldEditor:
    if not FieldEditor(nextResponder).beginEditing(responder, focusVisible):
      return false
  if not nextResponder.isNil and not nextResponder.becomeFirstResponder():
    return false

  window.cancelKeySequence()
  if not previousResponder.isNil:
    previousResponder.setFirstResponderFocusState(false, false)
  if not nextResponder.isNil:
    nextResponder.setFirstResponderFocusState(true, focusVisible)
  window.xFirstResponder = nextResponder
  if not previousResponder.isNil:
    previousResponder.didResignFirstResponder()
  if not nextResponder.isNil:
    nextResponder.didBecomeFirstResponder()
  if responder of View:
    View(responder).postAccessibilityNotification(anFocusedUIElementChanged)
  emit window.didChangeFirstResponder(previousResponder)
  window.updateInsertionPointBlink()
  true

proc makeFirstResponder*(window: Window, responder: Responder): bool =
  window.setFirstResponder(responder, focusVisible = true)

proc makeFirstResponder*(
    window: Window, responder: Responder, focusVisible: bool
): bool =
  window.setFirstResponder(responder, focusVisible)

proc initialFirstResponder*(window: Window): View =
  window.xInitialFirstResponder

proc setInitialFirstResponder*(window: Window, view: View) =
  window.xInitialFirstResponder = view

proc futureFirstResponder*(window: Window): Responder =
  window.xFutureFirstResponder

proc setFutureFirstResponder*(window: Window, responder: Responder) =
  window.xFutureFirstResponder = responder

proc autorecalculatesKeyViewLoop*(window: Window): bool =
  window.xAutorecalculatesKeyViewLoop

proc setAutorecalculatesKeyViewLoop*(window: Window, value: bool) =
  window.xAutorecalculatesKeyViewLoop = value

proc collectKeyViews(view: View, views: var seq[View]) =
  views.add view
  for child in view.subviews:
    child.collectKeyViews(views)

proc recalculateKeyViewLoop*(window: Window) =
  if window.xContentView.isNil:
    window.xInitialFirstResponder = nil
    return

  var views: seq[View]
  window.xContentView.collectKeyViews(views)
  for view in views:
    view.nextKeyView = nil
    view.previousKeyView = nil

  if views.len == 0:
    window.xInitialFirstResponder = nil
    return

  for idx, view in views:
    view.nextKeyView = views[(idx + 1) mod views.len]

  window.xInitialFirstResponder = window.xContentView.nextValidKeyView()

proc firstKeyViewCandidate(window: Window, forward: bool): View =
  let initial = window.xInitialFirstResponder
  if not initial.isNil:
    if initial.canBecomeKeyView():
      return initial
    if forward:
      return initial.nextValidKeyView()
    return initial.previousValidKeyView()
  if window.xContentView.isNil:
    return nil
  if forward:
    window.xContentView.nextValidKeyView()
  else:
    window.xContentView.previousValidKeyView()

proc selectKeyView(window: Window, view: View): bool =
  if view.isNil:
    return false
  if not window.makeFirstResponder(view):
    return false
  discard
    view.sendLocalIfHandled(selectText(), ActionArgs(sender: DynamicAgent(window)))
  true

proc keyViewCommandStartView(window: Window, sender: DynamicAgent): View =
  if sender of View and window.canReceiveKeyboardInput(Responder(sender)):
    return View(sender)
  let focused = window.firstResponder()
  if focused of View and window.canReceiveKeyboardInput(focused):
    return View(focused)

proc prepareKeyViewLoop(window: Window) =
  if window.xAutorecalculatesKeyViewLoop:
    window.recalculateKeyViewLoop()

proc selectKeyViewFollowingView*(window: Window, view: View): bool {.discardable.} =
  window.prepareKeyViewLoop()
  var candidate: View
  if not view.isNil:
    candidate = view.nextValidKeyView()
  if candidate.isNil:
    candidate = window.firstKeyViewCandidate(forward = true)
  window.selectKeyView(candidate)

proc selectKeyViewPrecedingView*(window: Window, view: View): bool {.discardable.} =
  window.prepareKeyViewLoop()
  var candidate: View
  if not view.isNil:
    candidate = view.previousValidKeyView()
  if candidate.isNil:
    candidate = window.firstKeyViewCandidate(forward = false)
  window.selectKeyView(candidate)

proc selectNextKeyView*(window: Window): bool {.discardable.} =
  window.selectKeyViewFollowingView(window.keyViewCommandStartView(nil))

proc selectPreviousKeyView*(window: Window): bool {.discardable.} =
  window.selectKeyViewPrecedingView(window.keyViewCommandStartView(nil))

proc buildRenders*(window: Window): Renders =
  window.prepareToolTipForDisplay()
  window.refreshAutomaticContentMinSize()
  nimkitRendering.buildRenders(window.xContentView, window.effectiveAppearance())

proc buildRenders*(window: Window, appearance: Appearance): Renders =
  window.prepareToolTipForDisplay()
  window.refreshAutomaticContentMinSize()
  nimkitRendering.buildRenders(window.xContentView, appearance)

proc buildRenders*(window: Window, theme: Theme): Renders =
  window.prepareToolTipForDisplay()
  window.refreshAutomaticContentMinSize()
  nimkitRendering.buildRenders(window.xContentView, theme)

proc buildRenderScene*(window: Window): RenderScene =
  window.prepareToolTipForDisplay()
  window.refreshAutomaticContentMinSize()
  nimkitRendering.buildRenderScene(window.xContentView, window.effectiveAppearance())

proc buildRenderScene*(window: Window, appearance: Appearance): RenderScene =
  window.prepareToolTipForDisplay()
  window.refreshAutomaticContentMinSize()
  nimkitRendering.buildRenderScene(window.xContentView, appearance)

proc buildRenderScene*(window: Window, theme: Theme): RenderScene =
  window.prepareToolTipForDisplay()
  window.refreshAutomaticContentMinSize()
  nimkitRendering.buildRenderScene(window.xContentView, theme)

proc nativeWindowOrNil*(window: Window): siwinshim.Window =
  if window.xHostWindow.isNil:
    return nil
  window.xHostWindow.nativeWindowOrNil()

proc closeNativeWindow*(window: Window) =
  ## Close through Siwin and deliver the native close event to NimKit.
  let native = window.nativeWindowOrNil()
  if not native.isNil:
    native.close()

when defined(macosx) and not defined(ios):
  proc nativeWindowHandleOrNil*(window: Window): pointer =
    ## Borrow the Cocoa window handle from the native backend.
    let native = window.nativeWindowOrNil()
    if native of siwinshim.WindowCocoa:
      result = siwinshim.WindowCocoa(native).nativeWindowHandle()

proc rendererOrNil*(
    window: Window
): figrender.FigRenderer[siwinshim.SiwinRenderBackend] =
  if not window.xThreadHost.isNil:
    return nil
  if window.xHostWindow.isNil:
    return nil
  window.xHostWindow.rendererOrNil()

proc nativeReady*(window: Window): bool =
  not window.xHostWindow.isNil and window.xHostWindow.isReady

proc transparent*(window: Window): bool =
  ## Returns whether the native window uses an alpha-capable presentation surface.
  window.xTransparent

proc setTransparent*(window: Window, value: bool): bool {.discardable.} =
  ## Configures transparency before native realization.
  ## Disabling it also requires any staged backdrop to be cleared first.
  if window.nativeReady() and window.xTransparent != value:
    return false
  if not value and window.xBackdrop.kind != wbekNone:
    return false
  window.xTransparent = value
  true

proc `transparent=`*(window: Window, value: bool) =
  if not window.setTransparent(value):
    raise WindowEffectError.newException(
      "window transparency cannot change after native realization or while a backdrop " &
        "is staged"
    )

proc backdrop*(window: Window): WindowBackdropEffect =
  ## Returns the requested backdrop, including one staged before realization.
  window.xBackdrop

proc backdropActive*(window: Window): bool =
  ## Returns whether the realized backend accepted a nonempty backdrop request.
  window.xBackdropActive

proc visualCapabilities*(window: Window): set[WindowEffectCapability] =
  ## Returns native effect capabilities after the window has been realized.
  if not window.xHostWindow.isNil:
    result = window.xHostWindow.visualCapabilities()

proc supports*(window: Window, capability: WindowEffectCapability): bool =
  capability in window.visualCapabilities()

proc trySetBackdrop*(window: Window, effect: WindowBackdropEffect): bool =
  ## Stages or applies an effect, returning false for an unsupported request.
  if not effect.isValid():
    return false
  if effect.kind != wbekNone and not window.xTransparent:
    return false
  if window.xHostWindow.isNil:
    window.xBackdrop = effect
    window.xBackdropActive = false
    return true
  if not window.xHostWindow.trySetBackdrop(effect):
    return false
  window.xBackdrop = effect
  window.xBackdropActive = effect.kind != wbekNone
  true

proc setBackdrop*(window: Window, effect: WindowBackdropEffect) =
  ## Stages or applies an effect, raising WindowEffectError on failure.
  if not window.trySetBackdrop(effect):
    raise WindowEffectError.newException(
      "window backdrop is invalid, unavailable, or requires transparency"
    )

proc clearBackdrop*(window: Window) =
  ## Removes an active or staged backdrop request.
  discard window.trySetBackdrop(noWindowBackdropEffect())

proc nativeContentScale*(window: Window): float32 =
  if window.xHostWindow.isNil:
    return 1.0'f32
  window.xHostWindow.contentScale()

proc uiScale*(window: Window): float32 =
  if window.xUiScaleOverride.isSome:
    return window.xUiScaleOverride.get()
  if not window.xHostWindow.isNil:
    return window.xHostWindow.contentScale()
  nimkitBackend.currentUiScale()

proc `uiScale=`*(window: Window, scale: float32) =
  let normalizedScale = nimkitBackend.validatedUiScale(scale)
  window.xUiScaleOverride = some(normalizedScale)
  if not window.xHostWindow.isNil:
    window.xHostWindow.setUiScaleOverride(normalizedScale)
    discard window.syncNativeGeometry()
    window.syncNativeSizeLimits()
    window.xHostWindow.updatePresentationTarget()
    window.requestNativeDisplayUpdate()
  for auxiliary in window.xAuxiliaryWindows:
    if not auxiliary.isNil:
      auxiliary.uiScale = normalizedScale

proc refreshTextRendering*(window: Window) =
  ## Redraw the window and its auxiliary windows with the published text rendering.
  if window.isNil or window.xClosed:
    return
  if not window.xContentView.isNil:
    window.xContentView.needsDisplay = true
  window.requestNativeDisplayUpdate()
  for auxiliary in window.xAuxiliaryWindows:
    auxiliary.refreshTextRendering()

proc nativeRenderCount*(window: Window): Natural =
  if not window.xThreadHost.isNil:
    return window.xThreadHost.renderCount
  if window.xHostWindow.isNil:
    return 0
  window.xHostWindow.renderCount()

proc nativeRenderRequested*(window: Window): bool =
  if not window.xThreadHost.isNil:
    return window.xThreadHost.renderRequested
  (not window.xHostWindow.isNil) and window.xHostWindow.renderRequested()

proc needsDisplayUpdate*(window: Window): bool =
  (not window.xContentView.isNil) and window.xContentView.needsDisplayUpdateInSubtree()

proc requestNativeDisplayUpdate*(window: Window) =
  if not window.xThreadHost.isNil and window.xThreadHost.renderRequested:
    window.xDeferredNativeRender = true
    return
  if not window.xHostWindow.isNil:
    window.xHostWindow.requestRender()

proc requestNativeDisplayUpdateIfNeeded*(window: Window): bool {.discardable.} =
  if window.needsDisplayUpdate():
    window.requestNativeDisplayUpdate()
    return true
  false

proc animationScheduler*(window: Window): AnimationScheduler =
  if window.xAnimationScheduler.isNil:
    window.xAnimationScheduler = newAnimationScheduler()
  window.xAnimationScheduler

proc animationClock*(window: Window): AnimationSchedulerClock =
  if window.xAnimationClock.isNil:
    window.xAnimationClock = newAnimationSchedulerClock()
  window.xAnimationClock

proc startAnimationClock*(window: Window) =
  let clock = window.animationClock()
  if not clock.isNil and not clock.isRunning:
    clock.start()

proc stopAnimationClock*(window: Window) =
  if window.xAnimationClock.isNil:
    return
  window.xAnimationClock.stop()

proc releaseWindowAnimations(window: Window) =
  window.stopAnimationClock()
  # A scheduled animation can retain its window. Drop the scheduler without
  # changing its queue while a callback from it may be closing the window.
  window.xAnimationScheduler = nil

proc startAnimation*(window: Window, animation: Animation): bool {.discardable.} =
  if window.xClosed:
    return
  let scheduler = window.animationScheduler()
  if scheduler.isNil:
    return false
  if not window.xAnimationClock.isNil:
    scheduler.frameInterval = window.xAnimationClock.frameInterval
  result = scheduler.startAnimation(animation)

proc stopAnimation*(
    window: Window, animation: Animation, finished = false
): bool {.discardable.} =
  let scheduler = window.xAnimationScheduler
  if scheduler.isNil:
    return false
  result = scheduler.stopAnimation(animation, finished)

proc drainAnimationsAt(window: Window, now: MonoTime): int =
  let scheduler = window.xAnimationScheduler
  if scheduler.isNil:
    return 0
  if not window.xAnimationClock.isNil:
    scheduler.frameInterval = window.xAnimationClock.frameInterval
  scheduler.advance(now)

proc drainAnimations*(window: Window): int {.discardable.} =
  window.drainAnimationsAt(getMonoTime())

proc nextAnimationDeadline*(window: Window, now: MonoTime): Option[MonoTime] =
  let scheduler = window.xAnimationScheduler
  if not scheduler.isNil:
    if not window.xAnimationClock.isNil:
      scheduler.frameInterval = window.xAnimationClock.frameInterval
    result = scheduler.nextDeadline(now)
  for auxiliary in window.xAuxiliaryWindows:
    if auxiliary.isNil or not auxiliary.isVisible:
      continue
    let candidate = auxiliary.nextAnimationDeadline(now)
    if candidate.isSome and (result.isNone or candidate.get() < result.get()):
      result = candidate

proc isClosed*(window: Window): bool =
  window.xClosed

proc isVisible*(window: Window): bool =
  window.xVisibleRequested and not window.xClosed and not window.xMiniaturized

proc sendWindowDelegate[A](
    window: Window, selector: Selector[A, EmptyArgs], args: sink A
) =
  # A close callback can detach the delegate that is still handling this message.
  let delegate = window.delegate()
  if not delegate.isNil:
    discard delegate.sendLocalIfHandled(selector, ensureMove args)

proc windowNotificationPayload(window: Window): NotificationPayload =
  initWindowNotificationPayload(
    keyWindow = window.xIsKeyWindow,
    mainWindow = window.xIsMainWindow,
    visible = window.xVisibleRequested,
    closed = window.xClosed,
  )

proc postWindowNotification(window: Window, kind: NotificationKind) =
  emit sharedNotificationCenter().notificationReceived(
    initNotification(
      kind, sender = DynamicAgent(window), payload = window.windowNotificationPayload()
    )
  )

proc postWindowAppearanceNotification(window: Window) =
  emit sharedNotificationCenter().notificationReceived(
    initNotification(
      nkWindowAppearanceDidChange,
      sender = DynamicAgent(window),
      payload = initAppearanceNotificationPayload(
        atkWindow, window.effectiveAppearance(), window.xHasAppearance
      ),
    )
  )

proc notifyApplication(window: Window, selectorName: string) =
  let owner = window.nextResponder()
  if owner.isNil:
    return
  discard owner.sendLocalIfHandled(
    actionSelector(selectorName), ActionArgs(sender: DynamicAgent(window))
  )

proc setKeyWindow*(window: Window, value: bool) =
  if window.xIsKeyWindow == value:
    return
  window.xIsKeyWindow = value
  if value:
    window.sendWindowDelegate(windowDidBecomeKey(), window)
    emit window.didBecomeKeyWindow()
    window.postWindowNotification(nkWindowDidBecomeKey)
  else:
    window.clearToolTip()
    window.sendWindowDelegate(windowDidResignKey(), window)
    emit window.didResignKeyWindow()
    window.postWindowNotification(nkWindowDidResignKey)

proc setMainWindow*(window: Window, value: bool) =
  if window.xIsMainWindow == value:
    return
  window.xIsMainWindow = value
  if value:
    window.sendWindowDelegate(windowDidBecomeMain(), window)
    emit window.didBecomeMainWindow()
    window.postWindowNotification(nkWindowDidBecomeMain)
  else:
    window.sendWindowDelegate(windowDidResignMain(), window)
    emit window.didResignMainWindow()
    window.postWindowNotification(nkWindowDidResignMain)

proc canClose*(window: Window): bool =
  not window.xClosed and wsmClosable in window.xStyleMask

proc canMiniaturize*(window: Window): bool =
  not window.xClosed and wsmMiniaturizable in window.xStyleMask and
    not window.xMiniaturized

proc canZoom*(window: Window): bool =
  not window.xClosed and wsmResizable in window.xStyleMask

proc validateWindowCommand*(window: Window, selector: ActionSelector): Option[bool] =
  if selector.name == "performClose":
    some(window.canClose())
  elif selector.name == "performMiniaturize":
    some(window.canMiniaturize())
  elif selector.name == "performZoom":
    some(window.canZoom())
  else:
    none(bool)

proc orderFrontImpl(window: Window, makeKeyMain: bool) =
  window.xClosed = false
  window.xMiniaturized = false
  window.xVisibleRequested = true
  if makeKeyMain:
    window.setKeyWindow(true)
    window.setMainWindow(true)
  if not window.xHostWindow.isNil:
    window.xHostWindow.setVisible(true)
  window.notifyApplication(WindowDidOrderFrontSelector)

proc makeKeyAndOrderFront*(window: Window) =
  window.orderFrontImpl(makeKeyMain = true)

proc orderFront*(window: Window) =
  window.orderFrontImpl(makeKeyMain = false)

proc orderBack*(window: Window) =
  if window.xClosed:
    return
  window.xMiniaturized = false
  window.xVisibleRequested = true
  if not window.xHostWindow.isNil:
    window.xHostWindow.setVisible(true)
  window.notifyApplication(WindowDidOrderBackSelector)

proc releaseAfterRenderWork(window: Window) =
  for work in window.xAfterRenderWork.mitems:
    scheduleMainThreadWork(move work)
  window.xAfterRenderWork.setLen(0)

proc scheduleAfterNextRender*(window: Window, work: sink MainThreadWork) =
  ## Defer optional work until the current view changes have been submitted.
  ## A hidden or unrealized window has no native frame to wait for.
  if work.isNil:
    raise newException(ValueError, "after-render work must not be nil")
  if window.isVisible and window.nativeReady:
    window.xAfterRenderWork.add move work
    window.requestNativeDisplayUpdate()
  else:
    scheduleMainThreadWork(move work)

proc orderOut*(window: Window) =
  window.clearToolTip()
  window.xVisibleRequested = false
  window.releaseAfterRenderWork()
  if not window.xHostWindow.isNil:
    window.xHostWindow.setVisible(false)
  window.notifyApplication(WindowDidOrderOutSelector)

proc miniaturize*(window: Window) =
  if not window.canMiniaturize():
    return
  window.clearToolTip()
  window.xMiniaturized = true
  window.xVisibleRequested = false
  window.releaseAfterRenderWork()
  if not window.xHostWindow.isNil:
    window.xHostWindow.setVisible(false)
  window.notifyApplication(WindowDidOrderOutSelector)

proc deminiaturize*(window: Window) =
  if window.xClosed or not window.xMiniaturized:
    return
  window.orderFront()

proc zoom*(window: Window) =
  if not window.canZoom():
    return
  window.xZoomed = not window.xZoomed
  if not window.xHostWindow.isNil:
    window.xHostWindow.setMaximized(window.xZoomed)
  if not window.xContentView.isNil:
    window.xContentView.needsDisplay = true

proc performMinimize*(window: Window) =
  ## Minimise the window through the window system, for a minimise button in a
  ## title bar the app draws itself.
  if not window.xClosed and not window.xHostWindow.isNil:
    window.xHostWindow.minimize()

proc performWindowDrag*(window: Window) =
  ## Move the window with the pointer. Call it from `mouseDown` or
  ## `mouseDragged` in a title bar the app draws itself (a window without
  ## `wsmTitled`), while the primary button is down.
  if not window.xClosed and not window.xHostWindow.isNil:
    window.xHostWindow.startMove()

proc detachAuxiliaryWindow(owner, auxiliary: Window) =
  if owner.isNil:
    return
  let idx = owner.xAuxiliaryWindows.find(auxiliary)
  if idx >= 0:
    owner.xAuxiliaryWindows.delete(idx)

proc attachAuxiliaryWindow(owner, auxiliary: Window) =
  if owner.isNil:
    return
  auxiliary.xOwnerWindow = owner
  if auxiliary notin owner.xAuxiliaryWindows:
    owner.xAuxiliaryWindows.add auxiliary
  if not owner.xThreadRenderer.isNil and auxiliary.xThreadHost.isNil:
    auxiliary.useThreadRenderer(owner.xThreadRenderer)

proc detachChildWindow(parent, child: Window) =
  if parent.isNil:
    return
  let idx = parent.xChildWindows.find(child)
  if idx >= 0:
    parent.xChildWindows.delete(idx)

proc attachChildWindow(parent, child: Window) =
  if parent.isNil:
    return
  child.xParentWindow = parent
  if child notin parent.xChildWindows:
    parent.xChildWindows.add child

proc addChildWindow*(window: Window, child: Window) =
  ## Makes `child` close together with `window`. Dialogs and utility panels
  ## attach themselves this way so they can never outlive the window they were
  ## opened from; closing the child on its own only detaches it. Adding an
  ## already owned child re-parents it to `window`.
  ##
  ## Child windows own only a lifetime, not a presentation: they stay open when
  ## a transient session on `window` is dismissed, and they receive keyboard
  ## routing like ordinary windows instead of routing Escape to `window`.
  if child.isNil or window.isNil or child == window:
    return
  if not child.xParentWindow.isNil and child.xParentWindow != window:
    detachChildWindow(child.xParentWindow, child)
  attachChildWindow(window, child)

proc closeChildWindows(window: Window) =
  let children = window.xChildWindows
  window.xChildWindows.setLen(0)
  for child in children:
    if not child.isNil:
      child.xParentWindow = nil
      child.close()

proc beginSheet*(window: Window, sheet: Window) =
  if sheet.isNil:
    return
  if not window.xSheet.isNil and window.xSheet != sheet:
    window.endSheet(window.xSheet)
  window.xSheet = sheet
  sheet.xSheetParent = window
  window.attachAuxiliaryWindow(sheet)
  window.sendWindowDelegate(windowWillBeginSheet(), sheet)
  sheet.makeKeyAndOrderFront()

proc endSheet*(window: Window, sheet: Window = nil) =
  let activeSheet = if sheet.isNil: window.xSheet else: sheet
  if activeSheet.isNil:
    return
  if window.xSheet == activeSheet:
    window.xSheet = nil
  activeSheet.xSheetParent = nil
  window.detachAuxiliaryWindow(activeSheet)
  activeSheet.orderOut()
  window.sendWindowDelegate(windowDidEndSheet(), activeSheet)

proc attachedSheet*(window: Window): Window =
  window.xSheet

proc sheetParent*(window: Window): Window =
  window.xSheetParent

proc closeAuxiliaryWindows(window: Window, notifyDone = true) =
  ## Closes the transient presentation windows of `window`: native popups,
  ## sheets, and windows attached by a transient session. Lifetime-owned child
  ## windows from `addChildWindow` are not part of the transient presentation
  ## and stay open; they only close together with `window` itself.
  let auxiliaries = window.xAuxiliaryWindows
  window.xAuxiliaryWindows.setLen(0)
  for auxiliary in auxiliaries:
    if not auxiliary.isNil:
      if not notifyDone:
        auxiliary.xPopupDelegate.clear()
      auxiliary.xOwnerWindow = nil
      auxiliary.close()

proc hasActiveTransientSession*(window: Window): bool =
  window.xTransientSession.active

proc transientOwner*(window: Window): Responder =
  if window.xTransientSession.active:
    result = window.xTransientSession.ownerResponder

proc transientDismissReason*(window: Window): DismissReason =
  window.xLastTransientDismissReason

proc transientWindow*(window: Window): Window =
  if window.xTransientSession.active:
    result = window.xTransientSession.transientWindow

proc popupHostDidDismiss(host: PopupHost, reason: DismissReason)

proc restoreTransientFocus(window: Window, session: TransientSession) =
  if window.isClosed:
    return
  if window.isVisible:
    window.makeKeyAndOrderFront()
  discard window.makeFirstResponder(session.restoreResponder)

proc finishTransientSession(
    window: Window, reason: DismissReason, notifyDismiss: bool
): bool =
  if not window.xTransientSession.active:
    return false
  if reason != tdrOwnerClosed and not window.shouldDismissTransientSession(reason):
    return false

  let session = window.xTransientSession
  window.xTransientSession = TransientSession()
  window.xLastTransientDismissReason = reason
  # Only the transient presentation closes here; child windows added with
  # addChildWindow outlive popup dismissal and close with the window itself.
  window.closeAuxiliaryWindows(notifyDone = false)

  if notifyDismiss:
    if not session.popupHost.isNil:
      session.popupHost.popupHostDidDismiss(reason)
    elif not session.onDismiss.isNil:
      session.onDismiss(reason)
  emit window.didDismissTransientSession(reason)
  if session.restoresFocus and reason != tdrOwnerClosed:
    window.restoreTransientFocus(session)
  if not window.xContentView.isNil:
    window.xContentView.needsDisplay = true
  true

proc beginTransientSession*(
    window: Window,
    owner: Responder,
    transientWindow: Window = nil,
    restoreResponder: Responder = nil,
    onDismiss: TransientDismissHandler = nil,
    restoreCurrentResponderIfNil = true,
    onKeyDown: TransientKeyDownHandler = nil,
    restoresFocus = true,
) =
  window.clearToolTip()
  if window.xTransientSession.active:
    let session = window.xTransientSession
    if session.ownerResponder != owner or session.transientWindow != transientWindow:
      discard window.dismissTransientSession(tdrProgrammatic)

  let resolvedRestore =
    if restoreCurrentResponderIfNil and restoreResponder.isNil:
      window.xFirstResponder
    else:
      restoreResponder
  if not transientWindow.isNil:
    window.attachAuxiliaryWindow(transientWindow)
  window.xTransientSession = TransientSession(
    active: true,
    ownerResponder: owner,
    transientWindow: transientWindow,
    restoreResponder: resolvedRestore,
    restoresFocus: restoresFocus,
    onDismiss: onDismiss,
    onKeyDown: onKeyDown,
  )

proc dismissTransientSession*(
    window: Window, reason: DismissReason
): bool {.discardable.} =
  window.finishTransientSession(reason, notifyDismiss = true)

proc endTransientSession*(
    window: Window, reason = tdrProgrammatic
): bool {.discardable.} =
  window.finishTransientSession(reason, notifyDismiss = false)

proc delegatePermitsClose(window: Window): bool =
  ## Whether the window delegate allows the window to close. The same review
  ## backs window.close() and window-manager close requests.
  window.xDelegate.isNil or
    window.xDelegate.trySendLocal(windowShouldClose(), window).get(true)

proc notifyPopupDone(window: Window) =
  let delegate = window.xPopupDelegate.target
  window.xPopupDelegate.clear()
  if window.xIsPopup and not delegate.isNil:
    discard delegate.sendLocalIfHandled(popupWindowDidClose(), window)

proc close*(window: Window) =
  if window.xClosed:
    return
  if not window.delegatePermitsClose():
    return
  when devControlAvailable:
    if not window.isNil:
      window.completeDevCapture(
        RenderCapture(id: window.xDevCaptureId, error: "Window closed during capture")
      )
  window.sendWindowDelegate(windowWillClose(), window)
  emit window.willClose()
  window.postWindowNotification(nkWindowWillClose)
  if window.xFirstResponder of FieldEditor and not window.makeFirstResponder(nil):
    # A validation veto must not leave the closing window's editor attached.
    discard FieldEditor(window.xFirstResponder).cancelEditing()
    window.xFirstResponder = nil
  window.xContentView.releaseGeneratedLayoutInputs()
  window.stopInsertionPointBlink()
  window.clearToolTip()
  discard window.saveFrameUsingName()
  window.clearMouseState()
  window.xClosed = true
  window.xVisibleRequested = false
  window.releaseWindowAnimations()
  window.releaseAfterRenderWork()
  window.xMiniaturized = false
  window.xIsKeyWindow = false
  window.xIsMainWindow = false
  window.xBackdropActive = false
  if window.xTransientSession.active:
    discard window.dismissTransientSession(tdrOwnerClosed)
  else:
    window.closeAuxiliaryWindows(notifyDone = false)
  window.closeChildWindows()
  if not window.xOwnerWindow.isNil:
    if window.xOwnerWindow.xSheet == window:
      window.xOwnerWindow.xSheet = nil
    window.xOwnerWindow.detachAuxiliaryWindow(window)
    window.xOwnerWindow = nil
  if not window.xParentWindow.isNil:
    detachChildWindow(window.xParentWindow, window)
    window.xParentWindow = nil
  if not window.xSheetParent.isNil and window.xSheetParent.xSheet == window:
    window.xSheetParent.xSheet = nil
    window.xSheetParent = nil
  if not window.xRenderWorker.isNil and not window.xThreadHost.isNil and
      window.xThreadHost.renderRequested:
    # A covered window may still be blocked in drawable acquisition. Keep
    # the surface until worker exit instead of waiting here for the detach.
    window.xHostWindow.detachThreadRenderer(window.xThreadRenderer, window.xThreadHost)
    window.xThreadHost = nil
    window.xHostWindow.retire()
    window.xRenderWorker.closingHost = move window.xHostWindow
  window.useThreadRenderer(nil)
  window.xRenderThreads = nil
  if not window.xHostWindow.isNil:
    window.xHostWindow.close()
    window.xHostWindow = nil
  window.notifyPopupDone()
  emit window.didClose()
  window.postWindowNotification(nkWindowDidClose)
  window.sendWindowDelegate(windowDidClose(), window)
  window.notifyApplication(WindowDidCloseSelector)

proc `popupDelegate=`*(window: Window, delegate: Responder) =
  ## Sets the weak delegate for the popup's next close.
  window.xPopupDelegate.target = delegate

proc newPopupWindow*(
    owner: Window,
    anchorFrame: Rect,
    popupSize: Size,
    title = "Popup",
    placeAbove = false,
    focusContent = true,
): Window =
  let frame = rect(
    anchorFrame.origin.x,
    if placeAbove:
      anchorFrame.origin.y - popupSize.height
    else:
      anchorFrame.origin.y + anchorFrame.size.height,
    max(popupSize.width, 1.0'f32),
    max(popupSize.height, 1.0'f32),
  )
  result = newWindow(title, frame)
  result.xIsPopup = true
  result.xPopupFocusContent = focusContent
  result.xPopupPlacement =
    popupPlacement(anchorFrame, popupSize, owner.nativeContentScale(), placeAbove)
  owner.attachAuxiliaryWindow(result)
  result.xPopupPresentation = owner.popupPresentation()
  result.xUiScaleOverride = owner.xUiScaleOverride
  result.setInheritedAppearance(owner.effectiveAppearance())

proc popupHostInlineParent(host: PopupHost): View =
  result = host.xInlineParent.target
  if result.isNil:
    let owner = host.xOwner.target
    if not owner.isNil:
      result = owner.contentView()

proc popupHostInlineFrame(host: PopupHost): Rect =
  let
    parent = host.popupHostInlineParent()
    anchor = host.xAnchor.target
    size = host.xPopupSize
  if parent.isNil or anchor.isNil:
    return rect(0.0, 0.0, size.width, size.height)
  if host.xUsesInlineFrame:
    return rect(
      host.xInlineFrame.origin.x, host.xInlineFrame.origin.y, size.width, size.height
    )
  let
    anchorFrame = anchor.rectToView(anchor.bounds(), parent)
    bounds = parent.bounds()
    maximumX = max(bounds.maxX - size.width, bounds.origin.x)
    x = min(max(anchorFrame.origin.x, bounds.origin.x), maximumX)
    belowY = anchorFrame.maxY
    aboveY = anchorFrame.origin.y - size.height
    y =
      if host.xPlaceAbove:
        aboveY
      elif belowY + size.height <= bounds.maxY or aboveY < bounds.origin.y:
        belowY
      else:
        aboveY
  let adjustedY = min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
  rect(x, adjustedY, size.width, size.height)

proc popupHostOwnsTransientSession(host: PopupHost): bool =
  let owner = host.xOwner.target
  not owner.isNil and owner.xTransientSession.popupHost == host

proc finishPopupHost(host: PopupHost, reason: DismissReason, notify = true) =
  let
    popupWindow = host.xPopupWindow
    content = host.xContent
    inlineParent = host.popupHostInlineParent()
  host.xPopupOpen = false
  host.stopFollowingAnchor()
  host.xPopupWindow = nil
  if not popupWindow.isNil:
    popupWindow.popupDelegate = nil
  if popupWindow.isNil and not content.isNil:
    let parent = content.superview()
    if not parent.isNil and parent == inlineParent:
      content.removeFromSuperview()
  if not popupWindow.isNil and not popupWindow.isClosed:
    popupWindow.close()
  if notify:
    let delegate = host.xBehaviorDelegate.target
    if not delegate.isNil:
      discard delegate.sendLocalIfHandled(popupHostDismissed(), (host, reason))
    if not host.xOnDismiss.isNil:
      host.xOnDismiss(host, reason)

proc popupHostDidDismiss(host: PopupHost, reason: DismissReason) =
  if host.xPopupOpen:
    host.finishPopupHost(reason)

protocol PopupHostWindowDelegate of PopupWindowDelegateProtocol:
  method popupWindowDidClose(host: PopupHost, window: Window) =
    if host.xPopupWindow != window:
      return
    let owner = host.xOwner.target
    if not owner.isNil and owner.hasActiveTransientSession() and
        owner.transientWindow() == window:
      discard owner.dismissTransientSession(tdrNativeDone)
    else:
      host.popupHostDidDismiss(tdrNativeDone)

proc newPopupHost*(
    owner: Window,
    anchor: View,
    content: View,
    popupSize: Size,
    title = "Popup",
    presentation = ppAutomatic,
    restoreResponder: Responder = nil,
    transientOwner: Responder = nil,
    inlineParent: View = nil,
    inlineFrame: Rect = AutoRect,
    placeAbove = false,
    onDismiss: PopupHostDismissHandler = nil,
    restoreCurrentResponderIfNil = true,
    managesTransientSession = true,
    focusContent = true,
    onKeyDown: TransientKeyDownHandler = nil,
    restoresFocus = true,
    behaviorDelegate: Responder = nil,
): PopupHost =
  result = PopupHost(
    xContent: content,
    xInlineFrame: inlineFrame,
    xUsesInlineFrame: not inlineFrame.hasAutoMetric,
    xPopupSize: popupSize,
    xTitle: title,
    xPopupPresentation: presentation,
    xManagesTransientSession: managesTransientSession,
    xFocusContent: focusContent,
    xOnDismiss: onDismiss,
    xOnKeyDown: onKeyDown,
    xPlaceAbove: placeAbove,
    xRestoreCurrentResponderIfNil: restoreCurrentResponderIfNil,
    xRestoresFocus: restoresFocus,
  )
  result.xOwner.target = owner
  result.xAnchor.target = anchor
  result.xInlineParent.target = inlineParent
  result.xRestoreResponder.target = restoreResponder
  result.xRequestedTransientOwner.target = transientOwner
  result.xBehaviorDelegate.target = behaviorDelegate
  initResponder(result)
  discard result.withProtocol(PopupHostWindowDelegate)

proc popupOpen*(host: PopupHost): bool =
  not host.isNil and host.xPopupOpen

proc `popupOpen=`*(host: PopupHost, value: bool) =
  if value:
    discard host.presentPopup()
  else:
    discard host.dismissPopup()

proc popupWindow*(host: PopupHost): Window =
  if not host.isNil:
    return host.xPopupWindow

proc popupSize*(host: PopupHost): Size =
  if not host.isNil:
    return host.xPopupSize

proc popupPresentation*(host: PopupHost): PopupPresentation =
  host.xPopupPresentation

proc `popupPresentation=`*(host: PopupHost, value: PopupPresentation) =
  if host.xPopupPresentation == value:
    return
  let wasOpen = host.popupOpen()
  if wasOpen:
    discard host.dismissPopup()
  host.xPopupPresentation = value
  if wasOpen:
    discard host.presentPopup()

proc effectivePopupPresentation*(host: PopupHost): PopupPresentation =
  let owner = host.xOwner.target
  if owner.isNil:
    return ppInline
  owner.resolvedPopupPresentation(host.xPopupPresentation)

proc presentPopup*(host: PopupHost): bool =
  if host.isNil or host.xPopupOpen:
    return not host.isNil
  let
    owner = host.xOwner.target
    anchor = host.xAnchor.target
  if owner.isNil or anchor.isNil or host.xContent.isNil:
    return false

  # Ending a session closes the owner's auxiliary windows. Do this before
  # creating the replacement, and leave the current popup intact on a veto.
  if host.xManagesTransientSession and owner.hasActiveTransientSession():
    if not owner.dismissTransientSession(tdrProgrammatic):
      return false

  let size =
    initSize(max(host.xPopupSize.width, 1.0'f32), max(host.xPopupSize.height, 1.0'f32))
  host.xContent.frame = rect(0.0, 0.0, size.width, size.height)
  var popupWindow: Window
  if host.effectivePopupPresentation() == ppWindow and owner.nativeReady:
    popupWindow = owner.newPopupWindow(
      anchor.rectToWindow(anchor.bounds()),
      size,
      host.xTitle,
      host.xPlaceAbove,
      focusContent = host.xFocusContent,
    )
    popupWindow.setContentView(host.xContent)
    if host.xFocusContent:
      popupWindow.setInitialFirstResponder(host.xContent)
      popupWindow.makeKeyAndOrderFront()
    else:
      # Keep typing in the owner, as a text field's completion list does.
      popupWindow.orderFront()
    popupWindow.ensureNativeWindow()
    if not popupWindow.nativeReady:
      popupWindow.close()
      popupWindow = nil
  if popupWindow.isNil:
    let parent = host.popupHostInlineParent()
    if parent.isNil:
      return false
    host.xContent.frame = host.popupHostInlineFrame()
    parent.addSubview(host.xContent)
    host.xContent.needsDisplay = true

  host.xPopupSize = size
  host.xPopupWindow = popupWindow
  host.xPopupOpen = true
  host.followAnchor()
  if not popupWindow.isNil:
    popupWindow.popupDelegate = host
  if host.xManagesTransientSession:
    let requestedOwner = host.xRequestedTransientOwner.target
    owner.beginTransientSession(
      owner = (if requestedOwner.isNil: Responder(host.xContent)
      else: requestedOwner),
      transientWindow = popupWindow,
      restoreResponder = host.xRestoreResponder.target,
      restoreCurrentResponderIfNil = host.xRestoreCurrentResponderIfNil,
      restoresFocus = host.xRestoresFocus,
    )
    owner.xTransientSession.popupHost = host
    if host.xFocusContent:
      if popupWindow.isNil:
        discard owner.makeFirstResponder(host.xContent)
      else:
        discard popupWindow.makeFirstResponder(host.xContent)
  true

proc dismissPopup*(host: PopupHost, reason = tdrProgrammatic): bool =
  if host.isNil or not host.xPopupOpen and host.xPopupWindow.isNil:
    return false
  let owner = host.xOwner.target
  if host.popupHostOwnsTransientSession() and not owner.endTransientSession(reason):
    return false
  host.finishPopupHost(reason)
  true

proc repositionPopup*(host: PopupHost) =
  if host.isNil or not host.xPopupOpen:
    return
  let popup = host.xPopupWindow
  if popup.isNil:
    let parent = host.popupHostInlineParent()
    if not parent.isNil and host.xContent.superview() == parent:
      # The host places its overlay like a container, so moving it does not
      # make the window lay out again.
      host.xContent.setFrameFromLayout(host.popupHostInlineFrame())
      host.xContent.layoutSubtreeIfNeeded()
  else:
    let
      anchorView = host.xAnchor.target
      owner = host.xOwner.target
    if anchorView.isNil or owner.isNil:
      return
    let
      anchor = anchorView.rectToWindow(anchorView.bounds())
      size = host.xPopupSize
      placement =
        popupPlacement(anchor, size, owner.nativeContentScale(), host.xPlaceAbove)
    if popup.xPopupPlacement != placement:
      popup.xPopupPlacement = placement
      let y =
        if host.xPlaceAbove:
          anchor.minY - size.height
        else:
          anchor.maxY
      popup.setFrame(rect(anchor.minX, y, size.width, size.height))
      if not popup.xHostWindow.isNil:
        popup.xHostWindow.repositionNativePopup(placement)

proc resizePopup*(host: PopupHost, size: Size) =
  ## Resize the popup in place. An open popup keeps its session, window and focus.
  if not host.isNil:
    host.xPopupSize = initSize(max(size.width, 1.0'f32), max(size.height, 1.0'f32))
    host.repositionPopup()

proc popupAnchorMoved(host: PopupHost) {.slot.} =
  # Layout can move the anchor several times in one pass. Follow it once the
  # pass is done, from where it settled.
  if not host.xPopupOpen or host.xRepositionPending:
    return
  host.xRepositionPending = true
  var weakHost: BackRef[PopupHost]
  weakHost.target = host
  performAfterLayout(
    proc() =
      let host = weakHost.target
      if not host.isNil:
        host.xRepositionPending = false
        host.repositionPopup()
  )

proc followAnchor(host: PopupHost) =
  ## Keep the popup beside its anchor while the anchor or an ancestor moves.
  host.stopFollowingAnchor()
  var view = host.xAnchor.target
  while not view.isNil:
    view.connect(geometryDidChange, host, popupAnchorMoved)
    view.connect(solvedFrameDidChange, host, popupAnchorMoved)
    var link: BackRef[View]
    link.target = view
    host.xAnchorChain.add link
    view = view.superview()

proc stopFollowingAnchor(host: PopupHost) =
  for link in host.xAnchorChain:
    let view = link.target
    if not view.isNil:
      view.disconnect(geometryDidChange, host, popupAnchorMoved)
      view.disconnect(solvedFrameDidChange, host, popupAnchorMoved)
  host.xAnchorChain.setLen(0)

proc mouseDownAt*(
  window: Window,
  point: Point,
  button = mbPrimary,
  clickCount = 0,
  modifiers: set[KeyModifier] = {},
  timestamp = 0.0,
): bool

proc mouseUpAt*(
  window: Window,
  point: Point,
  button = mbPrimary,
  clickCount = 0,
  modifiers: set[KeyModifier] = {},
  timestamp = 0.0,
): bool

proc clickAt*(window: Window, point: Point): bool =
  if not window.mouseDownAt(point):
    return false
  window.mouseUpAt(point)

proc keyDispatchTarget*(window: Window, fallback: Responder = nil): Responder =
  ## Start at the active responder, then the supplied fallback, content, or window.
  let focused = window.firstResponder()
  if window.canReceiveKeyboardInput(focused):
    return focused
  if window.canReceiveKeyboardInput(fallback):
    return fallback
  let content = window.xContentView
  if not content.isNil and window.isAvailableKeyView(content):
    return content
  Responder(window)

proc dispatchCommandInChain(
    target: Responder, selector: CommandSelector, sender: DynamicAgent
): EventDispatchResult =
  let args = TryToPerformArgs(selector: selector, sender: sender)
  result.responder = target.performCommandInChain(args)
  result.handled = not result.responder.isNil

proc dispatchActionInChain*(
    window: Window, selector: ActionSelector, sender: DynamicAgent
): EventDispatchResult =
  dispatchCommandInChain(window.keyDispatchTarget(), selector, sender)

proc sendAction*(
    window: Window,
    selector: ActionSelector,
    sender: DynamicAgent = nil,
    target: DynamicAgent = nil,
): bool =
  if not target.isNil:
    return target.sendLocalIfHandled(selector, ActionArgs(sender: sender))
  window.dispatchActionInChain(selector, sender).handled

proc dispatchKeyCommand(
    window: Window, target: Responder, event: events.KeyEvent
): KeyCommandDispatchResult =
  window.xPendingKeySequence.add event
  let bindingMatch = window.xKeyBindings.match(window.xPendingKeySequence)
  case bindingMatch.kind
  of kbmNone:
    result.unmatchedEvents = window.xPendingKeySequence
    window.cancelKeySequence()
  of kbmPrefix:
    result.recognized = true
    result.dispatch.handled = true
  of kbmCommand:
    window.cancelKeySequence()
    result.recognized = true
    result.dispatch =
      dispatchCommandInChain(target, bindingMatch.selector, DynamicAgent(target))

proc replayUnmatchedKeySequence(window: Window, sequence: openArray[events.KeyEvent]) =
  ## Give a responder every stroke after a window-level sequence rejects it.
  ## Replaying directly avoids matching the same window shortcut prefix again.
  for event in sequence:
    let target = window.keyDispatchTarget()
    if not target.isNil:
      discard window.dispatchKeyEventInChain(target, event, keyDown())

func shouldDispatchTextKeyDownFirst(event: events.KeyEvent): bool =
  event.modifiers - {kmShift} == {} and event.text.isInsertableText()

proc performKeyEquivalent*(window: Window, event: events.KeyEvent): bool =
  let target = window.keyDispatchTarget()
  if target.isNil:
    return false
  if target.trySendLocal(interceptKeyEquivalent(), event).get(false):
    window.cancelKeySequence()
    return true
  if window.xPendingKeySequence.len > 0:
    if event.key == keyEscape:
      window.cancelKeySequence()
    else:
      let pendingResult = window.dispatchKeyCommand(target, event)
      if pendingResult.recognized:
        return pendingResult.dispatch.handled
      if pendingResult.unmatchedEvents.len > 0:
        window.replayUnmatchedKeySequence(pendingResult.unmatchedEvents)
        return true
  if window.xKeyBindings.match([event]).kind == kbmPrefix:
    return window.dispatchKeyCommand(target, event).dispatch.handled
  if target.performKeyEquivalentInChain(event):
    return true
  if target.trySendLocal(wantsScrollNavigation(), event).get(false) and
      target.performScrollKeyInChain(event, consumeIfOffered = true):
    return true
  window.dispatchKeyCommand(target, event).dispatch.handled

proc dispatchKeyDown*(window: Window, event: events.KeyEvent): bool =
  window.xSuppressShortcutText = false
  window.xSuppressedShortcutText.setLen(0)
  window.clearToolTip()
  let owner = if window.xOwnerWindow.isNil: window else: window.xOwnerWindow
  if owner.xTransientSession.active:
    let
      popupHost = owner.xTransientSession.popupHost
      onKeyDown = owner.xTransientSession.onKeyDown
    var handled = false
    if not popupHost.isNil:
      let delegate = popupHost.xBehaviorDelegate.target
      if not delegate.isNil:
        handled = delegate.trySendLocal(handlePopupHostKey(), event).get(false)
      if not handled and not popupHost.xOnKeyDown.isNil:
        handled = popupHost.xOnKeyDown(event)
    elif not onKeyDown.isNil:
      handled = onKeyDown(event)
    if handled:
      window.cancelKeySequence()
      return true
  let target = window.keyDispatchTarget()
  let dispatchTextFirst =
    window.xPendingKeySequence.len == 0 and event.shouldDispatchTextKeyDownFirst()
  if not target.isNil and dispatchTextFirst:
    if window.dispatchKeyEventInChain(target, event, keyDown()).handled:
      return true
  if not target.isNil and window.performKeyEquivalent(event):
    return true
  if event.key == keyEscape:
    if not window.xOwnerWindow.isNil:
      return window.xOwnerWindow.dismissTransientSession(tdrEscape)
    if window.hasActiveTransientSession():
      return window.dismissTransientSession(tdrEscape)
  if target.isNil:
    return false
  if not dispatchTextFirst and
      window.dispatchKeyEventInChain(target, event, keyDown()).handled:
    return true
  # Native input delivers Space separately from its text commit. Readers
  # already had a chance to scroll in performKeyEquivalent.
  if event.key == keySpace and target.respondsTo(insertText()):
    return false
  target.performScrollKeyInChain(event)

proc dispatchKeyUp*(window: Window, event: events.KeyEvent): bool =
  let target = window.keyDispatchTarget()
  if target.isNil:
    return false
  window.dispatchKeyEventInChain(target, event, keyUp()).handled

proc dispatchFlagsChanged*(window: Window, event: events.KeyEvent): bool =
  let target = window.keyDispatchTarget()
  if target.isNil:
    return false
  window.dispatchKeyEventInChain(target, event, flagsChanged()).handled

proc syncNativeGeometry(window: Window): Size =
  let nativeSize = window.xHostWindow.logicalSize(window.xFrame.size)
  when defined(ios):
    result = nativeSize
    window.xFrame = rect(initPoint(0, 0), result)
    let native = siwinshim.WindowUIKit(window.nativeWindowOrNil())
    window.xContentInsets = contentInsets(
      native.nativeMetalLayer(), native.contentScale() / window.nativeContentScale()
    )
    if not window.xContentView.isNil and
        window.xContentView.frame != window.contentFrame():
      window.xContentView.frame = window.contentFrame()
  else:
    result = window.boundedWindowSize(nativeSize)
    if nativeSize != result:
      window.xHostWindow.setLogicalSize(result)
      window.xHostWindow.updatePresentationTarget()
    if window.xFrame.size != result:
      window.xFrame.size = result
      if not window.xContentView.isNil:
        window.xContentView.frame = window.contentFrame()
      discard window.saveFrameUsingName()

when devControlAvailable:
  proc requestScreenshot*(
      window: Window, complete: proc(capture: RenderCapture) {.closure.}
  ): bool =
    ## Requests a fresh rendered frame without showing or focusing the window.
    ## False means another capture is pending or the native surface is unavailable.
    if window.isNil or not window.nativeReady or not window.isVisible or window.isClosed or
        not window.xDevCapture.isNil:
      return
    inc window.xDevCaptureId
    window.xDevCapture = complete
    window.xDevCaptureSubmitted = false
    window.requestNativeDisplayUpdate()
    true

  proc cancelScreenshot*(window: Window) =
    ## Cancels a pending development capture without accepting stale render results.
    window.xDevCapture = nil
    window.xDevCaptureSubmitted = false
    inc window.xDevCaptureId
    if not window.xThreadHost.isNil:
      window.xThreadHost.requestFrameCapture(0)

  proc completeDevCapture(window: Window, capture: RenderCapture) =
    if window.xDevCapture.isNil or capture.id != window.xDevCaptureId:
      return
    let complete = move window.xDevCapture
    window.xDevCaptureSubmitted = false
    if not window.xThreadHost.isNil:
      window.xThreadHost.requestFrameCapture(0)
    complete(capture)

  proc auxiliaryWindows*(window: Window): seq[Window] =
    ## Includes popup hosts so development clients can inspect their render surfaces.
    window.xAuxiliaryWindows

proc publishCompositorScroll*(window: Window, clip, document: View, immediate: bool) =
  when defined(macosx) and not defined(ios):
    if window.xThreadHost.isNil or window.xContentView.isNil:
      return
    let position = RenderScrollPosition(
      clipId: clip.renderViewId(),
      documentId: (if document.isNil: 0.RenderViewId
      else: document.renderViewId()),
      bounds: clip.bounds(),
    )
    if immediate:
      window.xLastCompositorScroll = getMonoTime()
    window.xThreadHost.publishScrollPosition(
      window.xContentView.xCachedRenderScene,
      position,
      immediate and not window.xHostWindow.renderingResize(),
    )

when defined(macosx) and not defined(ios):
  proc scheduleCompositorRefresh(window: Window) =
    if window.xCompositorRefreshPending:
      return
    window.xCompositorRefreshPending = true
    var owner: BackRef[Window]
    owner.target = window
    let remaining = max(
      initDuration(milliseconds = 16) - (getMonoTime() - window.xLastCompositorScroll),
      initDuration(),
    )
    discard scheduleMainThreadTimer(
      remaining,
      proc() =
        let window = owner.target
        if window.isNil:
          return
        window.xCompositorRefreshPending = false
        if window.xCompositorRefreshNeeded and window.nativeReady and window.isVisible:
          if getMonoTime() - window.xLastCompositorScroll <
              initDuration(milliseconds = 16):
            window.scheduleCompositorRefresh()
          else:
            window.xCompositorRefreshNeeded = false
            window.requestNativeDisplayUpdate()
      ,
    )

proc renderNativeWindow*(window: Window) =
  if not window.nativeReady:
    return

  if not window.xThreadHost.isNil and window.xThreadHost.renderRequested and
      not window.xHostWindow.renderingResize():
    window.xDeferredNativeRender = true
    return
  window.xDeferredNativeRender = false
  recordTerminalTrace("frame-start", cast[uint64](window))
  defer:
    recordTerminalTrace("frame-end", cast[uint64](window))

  window.xHostWindow.refreshContentScale()
  let logicalSize = window.syncNativeGeometry()
  if window.xThreadHost.isNil:
    let renderScene = window.buildRenderScene()
    let needsFollowUpRender = window.needsDisplayUpdate()
    when devControlAvailable:
      if not window.xDevCapture.isNil:
        window.xHostWindow.requestFrameCapture(window.xDevCaptureId)
    when defined(ios):
      window.xHostWindow.render(
        renderScene, logicalSize, window.xContentView.rootBackgroundColor()
      )
    else:
      window.xHostWindow.render(renderScene, logicalSize)
    when devControlAvailable:
      if not window.xDevCapture.isNil:
        window.completeDevCapture(window.xHostWindow.takeCapturedFrame())
    renderScene.acknowledgeRenderGeneration(renderScene.frameGeneration())
    if needsFollowUpRender:
      window.requestNativeDisplayUpdate()
  else:
    let scrollSerial = window.xThreadHost.scrollSerial()
    let renderScene = window.buildRenderScene()
    let needsFollowUpRender = window.needsDisplayUpdate()
    when devControlAvailable:
      if not window.xDevCapture.isNil and not window.xDevCaptureSubmitted:
        window.xThreadHost.requestFrameCapture(window.xDevCaptureId)
        window.xDevCaptureSubmitted = true
    window.xThreadHost.submitRenderScene(
      renderScene,
      logicalSize,
      frame = window.xHostWindow.currentRenderFrame(),
      scrollSerial = scrollSerial,
    )
    window.xHostWindow.renderSubmitted()
    if needsFollowUpRender:
      window.requestNativeDisplayUpdate()
  window.releaseAfterRenderWork()

proc contentPoint(window: Window, windowPoint: Point): Point =
  window.xContentView.pointFromWindow(windowPoint)

proc contentHitTest(window: Window, contentPoint: Point): View =
  if window.xContentView.isNil or not window.xContentView.pointInside(contentPoint):
    return nil
  window.xContentView.hitTest(contentPoint)

proc localMouseEvent(
    target, contentView: View, contentPoint: Point, event: MouseEvent
): MouseEvent =
  result = MouseEvent(
    location: target.pointFromView(contentPoint, contentView),
    button: event.button,
    clickCount: event.clickCount,
    modifiers: event.modifiers,
    timestamp: event.timestamp,
  )

proc localScrollEvent(
    target, contentView: View, contentPoint: Point, event: events.ScrollEvent
): events.ScrollEvent =
  result = events.ScrollEvent(
    location: target.pointFromView(contentPoint, contentView),
    deltaX: event.deltaX,
    deltaY: event.deltaY,
    phase: event.phase,
    momentumPhase: event.momentumPhase,
    modifiers: event.modifiers,
    timestamp: event.timestamp,
  )

proc localKeyEvent(
    target, contentView: View, contentPoint: Point, event: events.KeyEvent
): events.KeyEvent =
  event

proc eventTimestamp(timestamp: float): float =
  if timestamp > 0.0:
    timestamp
  else:
    epochTime()

proc isRepeatClick(window: Window, target: View, event: MouseEvent, now: float): bool =
  if not window.xHasLastClick or window.xLastClickView != target or
      window.xLastClickButton != event.button:
    return false
  if now - window.xLastClickTime > ClickInterval:
    return false
  abs(window.xLastClickPoint.x - event.location.x) <= ClickSlop and
    abs(window.xLastClickPoint.y - event.location.y) <= ClickSlop

proc nextClickCount(window: Window, target: View, event: MouseEvent): int =
  let now = eventTimestamp(event.timestamp)
  if event.clickCount > 0:
    result = event.clickCount
  elif window.isRepeatClick(target, event, now):
    result = window.xLastClickCount + 1
  else:
    result = 1

  window.xLastClickPoint = event.location
  window.xLastClickButton = event.button
  window.xLastClickView = target
  window.xLastClickCount = result
  window.xLastClickTime = now
  window.xHasLastClick = true
  window.xMouseClickCount = result

proc dispatchEventInChain[A](
    window: Window,
    target: Responder,
    contentPoint: Point,
    event: A,
    selector: Selector[A, bool],
    localize: proc(target, contentView: View, contentPoint: Point, event: A): A,
    stopBefore: Responder = nil,
): EventDispatchResult =
  let handlesEvent = proc(responder: Responder): bool =
    var localEvent = event
    if responder of View:
      localEvent = localize(View(responder), window.xContentView, contentPoint, event)
    var handled = false
    responder.performLocal(selector, localEvent, handled) and handled
  result.responder = target.responderChain(stopBefore).findFirst(handlesEvent).get(nil)
  result.handled = not result.responder.isNil

proc dispatchMouseEventInChain(
    window: Window,
    target: View,
    contentPoint: Point,
    event: MouseEvent,
    selector: MouseEventSelector,
    stopBefore: Responder = nil,
): EventDispatchResult =
  window.dispatchEventInChain(
    Responder(target), contentPoint, event, selector, localMouseEvent, stopBefore
  )

proc mouseHitPolicyInChain(
    window: Window, target: View, contentPoint: Point, event: MouseEvent
): tuple[policy: CellHitPolicy, responder: Responder] =
  result.policy = chpDefault
  var responder = Responder(target)
  while not responder.isNil:
    var localEvent = event
    if responder of View:
      localEvent =
        localMouseEvent(View(responder), window.xContentView, contentPoint, event)
    let policy = responder.trySendLocal(
      mouseHitPolicy(),
      MouseHitPolicyArgs(target: DynamicAgent(target), event: localEvent),
    )
    if policy.isSome and policy.get() != chpDefault:
      result.policy = policy.get()
      result.responder = responder
      return
    responder = responder.nextResponder()

proc applyMouseHitPolicy(
    window: Window,
    responder: Responder,
    target: View,
    contentPoint: Point,
    event: MouseEvent,
): bool =
  if responder.isNil:
    return false
  var localEvent = event
  if responder of View:
    localEvent =
      localMouseEvent(View(responder), window.xContentView, contentPoint, event)
  responder.sendLocalIfHandled(
    applyMouseHitPolicy(),
    MouseHitPolicyArgs(target: DynamicAgent(target), event: localEvent),
  )

proc dispatchScrollEventInChain(
    window: Window, target: View, contentPoint: Point, event: events.ScrollEvent
): EventDispatchResult =
  let match = target.responderChain().findFirst do(responder: Responder) -> bool:
    var localEvent = event
    if responder of View:
      localEvent =
        localScrollEvent(View(responder), window.xContentView, contentPoint, event)
    let wantsForwarded =
      responder.trySendLocal(wantsForwardedScrollEvents(), localEvent).get(false)
    not wantsForwarded and responder.sendLocalIfHandled(scrollWheel(), localEvent)
  result.responder = match.get(nil)
  result.handled = not result.responder.isNil

proc dispatchKeyEventInChain(
    window: Window,
    target: Responder,
    event: events.KeyEvent,
    selector: KeyEventSelector,
): EventDispatchResult =
  window.dispatchEventInChain(
    target, initPoint(0.0, 0.0), event, selector, localKeyEvent
  )

proc suppressShortcutText*(window: Window, text = "") =
  ## Consume a shortcut's next text commit even if the action changes focus.
  ## A nonempty text restricts suppression to that exact commit.
  ## Another physical key or a different text commit cancels this suppression.
  window.xSuppressShortcutText = true
  window.xSuppressedShortcutText = text

proc dispatchTextInput*(window: Window, text: string): bool =
  if text.len == 0:
    return false
  let suppress = window.xSuppressShortcutText
  let suppressed = window.xSuppressedShortcutText
  window.xSuppressShortcutText = false
  window.xSuppressedShortcutText.setLen(0)
  if suppress and (suppressed.len == 0 or suppressed == text):
    return true
  window.keyDispatchTarget().sendToFirstHandlerInChain(insertText(), text)

func utf16RuneIndex(text: string, offset: int): int =
  var units = 0
  for rune in text.runes:
    let width = if rune.int > 0xffff: 2 else: 1
    if units + width > max(offset, 0):
      break
    units += width
    inc result

func runeUtf16Index(text: string, offset: int): int =
  var index = 0
  for rune in text.runes:
    if index >= max(offset, 0):
      break
    result += (if rune.int > 0xffff: 2 else: 1)
    inc index

func utf16TextRange(text: string, start, length: int): TextRange =
  let first = text.utf16RuneIndex(start)
  let endOffset =
    if length > high(int) - max(start, 0):
      high(int)
    else:
      max(start, 0) + max(length, 0)
  initTextRange(first, text.utf16RuneIndex(endOffset) - first)

proc dispatchTextComposition*(window: Window, event: HostTextComposition): bool =
  ## Native marked-text ranges use UTF-16; text input protocols use runes.
  let target = window.keyDispatchTarget()
  let match = target.responderChain().findFirst do(responder: Responder) -> bool:
    var replacement = initTextRange(0, 0)
    if event.replacementStart >= 0:
      let text = responder.trySendLocal(
        textInputAttributedSubstringForRange(), initTextRange(0, high(int))
      )
      if text.isSome and not text.get().isNil:
        replacement = text.get().stringValue().utf16TextRange(
            event.replacementStart, event.replacementLength
          )
    responder.sendLocalIfHandled(
      setMarkedText(),
      (
        text: event.text,
        selectedRange:
          event.text.utf16TextRange(event.selectedStart, event.selectedLength),
        replacementRange: replacement,
      ),
    )
  match.isSome

proc dispatchTextUnmark*(window: Window): bool =
  window.keyDispatchTarget().sendToFirstHandlerInChain(unmarkText(), ())

proc textInputState*(window: Window): HostTextInputState =
  type TextInputReply = tuple[selection: TextRange, content: AttributedString]
  let
    queryClient = proc(responder: Responder): TextInputReply =
      let selected = responder.trySendLocal(textInputSelectedRange())
      let content = responder.trySendLocal(
        textInputAttributedSubstringForRange(), initTextRange(0, high(int))
      )
      if selected.isSome:
        result = (selection: selected.get(), content: content.get(nil))
    hasText = proc(reply: TextInputReply): bool =
      not reply.content.isNil
    match =
      window.keyDispatchTarget().responderChain().findFirstReply(queryClient, hasText)
  if match.isSome:
    let
      client = match.get()
      responder = client.receiver
      text = client.reply.content.stringValue()
      selection = client.reply.selection
      start = text.runeUtf16Index(int(selection.location))
      stop = text.runeUtf16Index(int(selection.location + selection.length))
    result.valid = true
    result.text = text
    result.selectedStart = start
    result.selectedLength = stop - start
    result.markedStart = -1
    if responder.trySendLocal(textInputHasMarkedText()).get(false):
      let marked = responder.trySendLocal(textInputMarkedRange())
      if marked.isSome:
        let range = marked.get()
        result.markedStart = text.runeUtf16Index(int(range.location))
        result.markedLength =
          text.runeUtf16Index(int(range.location + range.length)) - result.markedStart
    result.caret = responder
      .trySendLocal(
        textInputFirstRectForCharacterRange(), initTextRange(int(selection.location), 0)
      )
      .get(rect(0, 0, 0, 0))

proc updateHoverView(
    window: Window, target: View, contentPoint: Point, event: MouseEvent
): bool =
  if window.xMouseHoverView == target:
    return false

  let previous = window.xMouseHoverView
  if not previous.isNil:
    previous.hovered = false
    let localEvent = previous.localMouseEvent(window.xContentView, contentPoint, event)
    result = previous.handleMouse(mouseExited(), localEvent)

  window.xMouseHoverView = target
  if not target.isNil:
    target.hovered = true
    let localEvent = target.localMouseEvent(window.xContentView, contentPoint, event)
    result = target.handleMouse(mouseEntered(), localEvent) or result

proc shouldDismissTransientForMouse(window: Window, target: View): bool =
  if not window.xTransientSession.active:
    return false
  let session = window.xTransientSession
  if not session.transientWindow.isNil:
    return true
  if target.isNil:
    return true
  not target.responderChainContains(session.ownerResponder)

proc dispatchMouseButton(window: Window, event: MouseEvent, pressed: bool): bool =
  if pressed and event.button == mbSecondary and not window.xIsPopup:
    # Native backends can deliver a secondary click before their focus
    # notification. Activate the receiving window before hit testing or
    # assigning a first responder, so context-menu focus cannot use a stale
    # application key window.
    window.makeKeyAndOrderFront()
  if pressed:
    window.clearToolTip()
  if pressed and window.hasActiveTransientSession() and window.xContentView.isNil:
    discard window.dismissTransientSession(tdrOutsideClick)
    return true
  if window.xContentView.isNil:
    return false
  let contentPoint = window.contentPoint(event.location)
  var dispatchEvent = event
  var target: View
  var stopBefore: Responder
  if pressed:
    target = window.contentHitTest(contentPoint)
    if window.shouldDismissTransientForMouse(target):
      discard window.dismissTransientSession(tdrOutsideClick)
      return true
    if target.isNil:
      return false
    dispatchEvent.clickCount = window.nextClickCount(target, event)
    if not window.xMouseCaptureView.isNil:
      discard window.xMouseCaptureView.sendLocalIfHandled(mouseCancelled())
    let hitPolicy = window.mouseHitPolicyInChain(target, contentPoint, dispatchEvent)
    case hitPolicy.policy
    of chpDefault:
      discard
    of chpIgnore:
      return true
    of chpSelectRow:
      if hitPolicy.responder of View:
        target = View(hitPolicy.responder)
    of chpTrackCell:
      window.xMousePolicyStopResponder = hitPolicy.responder
    of chpSelectAndTrack:
      discard window.applyMouseHitPolicy(
        hitPolicy.responder, target, contentPoint, dispatchEvent
      )
      window.xMousePolicyStopResponder = hitPolicy.responder
    window.xMouseCaptureView = target
    if target.focusable():
      discard window.setFirstResponder(target, focusVisible = false)
    else:
      when defined(ios):
        if window.xKeyboardActive:
          discard window.makeFirstResponder(nil)
  else:
    target = window.xMouseCaptureView
    if target.isNil:
      target = window.contentHitTest(contentPoint)
    window.xMouseCaptureView = nil
    stopBefore = window.xMousePolicyStopResponder
    window.xMousePolicyStopResponder = nil
    if target.isNil:
      window.setMouseActiveView(nil)
      return false
    if dispatchEvent.clickCount <= 0:
      dispatchEvent.clickCount = max(window.xMouseClickCount, 1)

  let selector =
    case event.button
    of mbPrimary:
      if pressed:
        mouseDown()
      else:
        mouseUp()
    of mbSecondary:
      if pressed:
        rightMouseDown()
      else:
        rightMouseUp()
    of mbOther:
      if pressed:
        otherMouseDown()
      else:
        otherMouseUp()

  if pressed:
    let dispatch = window.dispatchMouseEventInChain(
      target, contentPoint, dispatchEvent, selector, window.xMousePolicyStopResponder
    )
    result = dispatch.handled
    if dispatch.handled and dispatch.responder of View:
      window.setMouseActiveView(View(dispatch.responder))
      window.xMouseTrackingEvent = dispatchEvent
      window.xHasMouseTrackingEvent = true
    else:
      window.setMouseActiveView(nil)
      window.xHasMouseTrackingEvent = false
  else:
    let dispatch = window.dispatchMouseEventInChain(
      target, contentPoint, dispatchEvent, selector, stopBefore
    )
    result = dispatch.handled
    window.setMouseActiveView(nil)
    window.xMouseTrackingEvent = MouseEvent()
    window.xHasMouseTrackingEvent = false
    window.xMouseClickCount = 0

proc dispatchMouseMove(window: Window, event: MouseEvent, dragging: bool): bool =
  if window.xContentView.isNil:
    return false
  let contentPoint = window.contentPoint(event.location)
  var target: View
  if dragging:
    target = window.xMouseCaptureView
    if target.isNil:
      target = window.contentHitTest(contentPoint)
  else:
    target = window.contentHitTest(contentPoint)

  if not dragging:
    result = window.updateHoverView(target, contentPoint, event)
    window.updateToolTip(target, contentPoint)
  else:
    window.clearToolTip()

  if target.isNil:
    return result

  if dragging:
    let selector =
      case event.button
      of mbPrimary:
        mouseDragged()
      of mbSecondary:
        rightMouseDragged()
      of mbOther:
        otherMouseDragged()
    result = window.dispatchMouseEventInChain(
      target, contentPoint, event, selector, window.xMousePolicyStopResponder
    ).handled
    if result:
      window.xMouseTrackingEvent = event
      window.xHasMouseTrackingEvent = true
  else:
    result =
      window.dispatchMouseEventInChain(target, contentPoint, event, mouseMoved()).handled or
      result

proc dispatchHelpRequested*(window: Window, event: MouseEvent): bool =
  if window.xContentView.isNil:
    return false
  let contentPoint = window.contentPoint(event.location)
  let target = window.contentHitTest(contentPoint)
  if target.isNil:
    return false
  window.dispatchMouseEventInChain(target, contentPoint, event, helpRequested()).handled

proc dispatchCursorUpdate*(window: Window, event: MouseEvent): bool =
  if window.xContentView.isNil:
    return false
  let contentPoint = window.contentPoint(event.location)
  let target = window.contentHitTest(contentPoint)
  if target.isNil:
    return false
  window.dispatchMouseEventInChain(target, contentPoint, event, cursorUpdate()).handled

proc dispatchUpdateTrackingAreas*(window: Window, event: MouseEvent): bool =
  if window.xContentView.isNil:
    return false
  let contentPoint = window.contentPoint(event.location)
  let target = window.contentHitTest(contentPoint)
  if target.isNil:
    return false

  window.dispatchMouseEventInChain(target, contentPoint, event, updateTrackingAreas()).handled

proc dispatchScrollWheel*(window: Window, event: events.ScrollEvent): bool =
  window.clearToolTip()
  if window.xContentView.isNil:
    return false
  var scrollEvent = event
  if window.xInvertScrolling:
    scrollEvent.deltaX = -scrollEvent.deltaX
    scrollEvent.deltaY = -scrollEvent.deltaY
  var contentPoint = window.contentPoint(scrollEvent.location)
  var target = window.contentHitTest(contentPoint)
  if scrollEvent.momentumPhase == sepBegan:
    window.xMomentumScrollTarget = target
    window.xMomentumScrollContentPoint = contentPoint
  elif scrollEvent.momentumPhase != sepNone and not window.xMomentumScrollTarget.isNil:
    target = window.xMomentumScrollTarget
    contentPoint = window.xMomentumScrollContentPoint
  elif scrollEvent.momentumPhase == sepNone:
    window.xMomentumScrollTarget = nil
  if target.isNil:
    return false
  result = window.dispatchScrollEventInChain(target, contentPoint, scrollEvent).handled
  if scrollEvent.momentumPhase in {sepEnded, sepCancelled}:
    window.xMomentumScrollTarget = nil

proc mouseDownAt*(
    window: Window,
    point: Point,
    button = mbPrimary,
    clickCount = 0,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.dispatchMouseButton(
    MouseEvent(
      location: point,
      button: button,
      clickCount: clickCount,
      modifiers: modifiers,
      timestamp: eventTimestamp(timestamp),
    ),
    true,
  )

proc mouseUpAt*(
    window: Window,
    point: Point,
    button = mbPrimary,
    clickCount = 0,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.dispatchMouseButton(
    MouseEvent(
      location: point,
      button: button,
      clickCount: clickCount,
      modifiers: modifiers,
      timestamp: eventTimestamp(timestamp),
    ),
    false,
  )

proc rightMouseDownAt*(
    window: Window,
    point: Point,
    clickCount = 0,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.mouseDownAt(point, mbSecondary, clickCount, modifiers, timestamp)

proc rightMouseUpAt*(
    window: Window,
    point: Point,
    clickCount = 0,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.mouseUpAt(point, mbSecondary, clickCount, modifiers, timestamp)

proc otherMouseDownAt*(
    window: Window,
    point: Point,
    clickCount = 0,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.mouseDownAt(point, mbOther, clickCount, modifiers, timestamp)

proc otherMouseUpAt*(
    window: Window,
    point: Point,
    clickCount = 0,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.mouseUpAt(point, mbOther, clickCount, modifiers, timestamp)

proc scrollWheelAt*(
    window: Window,
    point: Point,
    deltaX = 0.0'f32,
    deltaY = 0.0'f32,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.dispatchScrollWheel(
    events.ScrollEvent(
      location: point,
      deltaX: deltaX,
      deltaY: deltaY,
      phase: sepChanged,
      modifiers: modifiers,
      timestamp: eventTimestamp(timestamp),
    )
  )

proc mouseMovedAt*(
    window: Window, point: Point, modifiers: set[KeyModifier] = {}, timestamp = 0.0
): bool =
  window.dispatchMouseMove(
    MouseEvent(
      location: point,
      button: mbPrimary,
      clickCount: 0,
      modifiers: modifiers,
      timestamp: eventTimestamp(timestamp),
    ),
    dragging = false,
  )

proc mouseDraggedAt*(
    window: Window,
    point: Point,
    button = mbPrimary,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  window.dispatchMouseMove(
    MouseEvent(
      location: point,
      button: button,
      clickCount: 0,
      modifiers: modifiers,
      timestamp: eventTimestamp(timestamp),
    ),
    dragging = true,
  )

proc dispatchMouseTrackingTick(window: Window, timestamp = 0.0): bool =
  if window.xContentView.isNil or window.xMouseCaptureView.isNil or
      window.xMouseActiveView.isNil or not window.xHasMouseTrackingEvent:
    return false
  var event = window.xMouseTrackingEvent
  event.timestamp = eventTimestamp(timestamp)
  let contentPoint = window.contentPoint(event.location)

  window.dispatchMouseEventInChain(
    window.xMouseCaptureView,
    contentPoint,
    event,
    mouseTrackingTick(),
    window.xMousePolicyStopResponder,
  ).handled

proc mouseTrackingTickAt*(
    window: Window,
    point: Point,
    button = mbPrimary,
    modifiers: set[KeyModifier] = {},
    timestamp = 0.0,
): bool =
  if window.xMouseCaptureView.isNil:
    return false
  window.xMouseTrackingEvent = MouseEvent(
    location: point,
    button: button,
    clickCount: max(window.xMouseClickCount, 1),
    modifiers: modifiers,
    timestamp: eventTimestamp(timestamp),
  )
  window.xHasMouseTrackingEvent = true
  window.dispatchMouseTrackingTick(timestamp)

proc dispatchHostMouseButton(window: Window, event: MouseEvent, pressed: bool) =
  discard window.dispatchMouseButton(event, pressed)
  discard window.requestNativeDisplayUpdateIfNeeded()

proc dispatchHostMouseMove(window: Window, event: MouseEvent, dragging: bool) =
  when defined(ios):
    # Siwin sets the pressed bit before reporting a touch's initial position.
    # Only moves after mouseDown belong to a drag.
    if window.xMouseCaptureView.isNil:
      return
  discard window.dispatchMouseMove(event, dragging)
  discard window.requestNativeDisplayUpdateIfNeeded()

proc dispatchHostScroll(window: Window, event: events.ScrollEvent) =
  discard window.dispatchScrollWheel(event)
  discard window.requestNativeDisplayUpdateIfNeeded()

proc dispatchHostKey(window: Window, event: HostKeyEvent) =
  if event.pressed and event.isEscape:
    if window.dispatchKeyDown(event.event):
      discard
    elif not window.xOwnerWindow.isNil:
      discard window.xOwnerWindow.dismissTransientSession(tdrEscape)
    elif window.hasActiveTransientSession():
      discard window.dismissTransientSession(tdrEscape)
    discard window.requestNativeDisplayUpdateIfNeeded()
    return
  if event.isModifierChange:
    discard window.dispatchFlagsChanged(event.event)
  elif event.pressed:
    discard window.dispatchKeyDown(event.event)
  else:
    discard window.dispatchKeyUp(event.event)
  discard window.requestNativeDisplayUpdateIfNeeded()

proc dispatchHostTextInput(window: Window, text: string) =
  discard window.dispatchTextInput(text)
  discard window.requestNativeDisplayUpdateIfNeeded()

proc dispatchHostFocusChanged*(window: Window, focused: bool) =
  ## Route a native or synthetic host-focus change into window and application state.
  window.xHostFocused = focused
  if not focused:
    window.clearMouseState()
  if focused:
    if not window.xIsPopup:
      window.setKeyWindow(true)
      window.setMainWindow(true)
      window.notifyApplication(WindowDidOrderFrontSelector)
    window.updateInsertionPointBlink()
  else:
    window.cancelKeySequence()
    window.stopInsertionPointBlink()
    window.clearToolTip()
  if focused and not window.xIsPopup and window.hasActiveTransientSession():
    discard window.dismissTransientSession(tdrFocusChange)
  discard window.requestNativeDisplayUpdateIfNeeded()

proc markHostClosed(window: Window) =
  if window.xClosed:
    return
  when devControlAvailable:
    if not window.isNil:
      window.completeDevCapture(
        RenderCapture(id: window.xDevCaptureId, error: "Window closed during capture")
      )
  window.sendWindowDelegate(windowWillClose(), window)
  emit window.willClose()
  window.postWindowNotification(nkWindowWillClose)
  window.clearToolTip()
  window.useThreadRenderer(nil)
  window.xRenderThreads = nil
  window.stopInsertionPointBlink()
  discard window.saveFrameUsingName()
  window.clearMouseState()
  window.xClosed = true
  window.xVisibleRequested = false
  window.releaseWindowAnimations()
  window.releaseAfterRenderWork()
  window.xMiniaturized = false
  window.xIsKeyWindow = false
  window.xIsMainWindow = false
  window.xBackdropActive = false
  if window.xTransientSession.active:
    discard window.dismissTransientSession(tdrOwnerClosed)
  else:
    window.closeAuxiliaryWindows(notifyDone = false)
  window.closeChildWindows()
  if not window.xOwnerWindow.isNil:
    window.xOwnerWindow.detachAuxiliaryWindow(window)
    window.xOwnerWindow = nil
  if not window.xParentWindow.isNil:
    detachChildWindow(window.xParentWindow, window)
    window.xParentWindow = nil
  if not window.xSheetParent.isNil and window.xSheetParent.xSheet == window:
    window.xSheetParent.xSheet = nil
    window.xSheetParent = nil
  # The native host has already closed. Its callbacks capture the window.
  window.xHostWindow = nil
  emit window.didClose()
  window.postWindowNotification(nkWindowDidClose)
  window.sendWindowDelegate(windowDidClose(), window)
  window.notifyApplication(WindowDidCloseSelector)
  window.notifyPopupDone()

proc useThreadRenderer*(window: Window, renderer: ThreadRendererClient) =
  if window.isNil or window.xThreadRenderer == renderer:
    return
  window.releaseThreadRenderer()
  window.xThreadRenderer = renderer
  for auxiliary in window.xAuxiliaryWindows:
    if not auxiliary.isNil:
      auxiliary.useThreadRenderer(renderer)
  if not window.xRenderWorker.isNil:
    window.xRenderWorker.runtime.stop()
    window.xRenderWorker = nil

proc useRenderThreads*(window: Window, threads: WindowRenderThreads) =
  if threads.isNil or window.xOwnerWindow.isNil:
    window.xRenderThreads = threads

proc join(worker: WindowRenderWorker) =
  worker.runtime.join()
  if not worker.closingHost.isNil:
    worker.closingHost.close()
    worker.closingHost = nil

proc hasStoppingThreads*(threads: WindowRenderThreads): bool =
  if not threads.isNil:
    for worker in threads.workers:
      if not worker.runtime.client.isRunning():
        return true

proc reapFinishedThreads*(threads: WindowRenderThreads) =
  if not threads.isNil:
    for i in countdown(threads.workers.high, 0):
      let worker = threads.workers[i]
      if worker.runtime.client.hasFinished():
        worker.join()
        threads.workers.del(i)

proc shutdown*(threads: WindowRenderThreads) =
  if not threads.isNil:
    for worker in threads.workers:
      worker.runtime.stop()
    for worker in threads.workers:
      worker.join()
    threads.workers.setLen(0)

proc isThreaded*(window: Window): bool =
  not window.xThreadHost.isNil and window.xThreadRenderer.isRunning()

proc rendererThreadId*(window: Window): int =
  window.xThreadRenderer.rendererThreadId()

proc ensureThreadHost(window: Window) =
  if window.xHostWindow.isNil or not window.xThreadHost.isNil:
    return
  if window.xThreadRenderer.isNil:
    if window.xRenderThreads.isNil or
        not window.xHostWindow.rendererOrNil().supportsDedicatedRenderThread():
      return
    let worker = WindowRenderWorker(runtime: newThreadRendererRuntime())
    worker.runtime.start()
    window.xRenderThreads.workers.add worker
    window.useThreadRenderer(worker.runtime.client)
    window.xRenderWorker = worker
  window.xThreadHost =
    window.xHostWindow.attachThreadRenderer(window.xThreadRenderer, window.xFrame.size)
  window.xThreadHost.installNativeEventLoopWaker()

proc logNativeWindowState(window: Window, message: static string) =
  if not window.nativeReady:
    return
  let
    host = window.xHostWindow
    nativeWindow = host.nativeWindowOrNil()
    renderer = host.rendererOrNil()
    nativePosition = nativeWindow.pos()
    nativeSize = nativeWindow.size()
    backingSize = nativeWindow.backingSize()
    logicalSize = nativeWindow.logicalSize()
    nativeMinSize = nativeWindow.minSize()
    nativeMaxSize = nativeWindow.maxSize()
  info message,
    title = window.xTitle,
    popup = window.xIsPopup,
    transparent = window.xTransparent,
    rendererBackend = renderer.backendName(),
    requestedX = window.xFrame.origin.x,
    requestedY = window.xFrame.origin.y,
    requestedWidth = window.xFrame.size.width,
    requestedHeight = window.xFrame.size.height,
    nativeX = nativePosition.x,
    nativeY = nativePosition.y,
    nativeWidth = nativeSize.x,
    nativeHeight = nativeSize.y,
    backingWidth = backingSize.x,
    backingHeight = backingSize.y,
    logicalWidth = logicalSize.x,
    logicalHeight = logicalSize.y,
    contentScale = host.contentScale(),
    minimumWidth = window.xMinSize.width,
    minimumHeight = window.xMinSize.height,
    maximumWidth = window.xMaxSize.width,
    maximumHeight = window.xMaxSize.height,
    nativeMinimumWidth = nativeMinSize.x,
    nativeMinimumHeight = nativeMinSize.y,
    nativeMaximumWidth = nativeMaxSize.x,
    nativeMaximumHeight = nativeMaxSize.y

proc logNativeResize(window: Window) =
  if not window.nativeReady:
    return
  let
    nativeWindow = window.xHostWindow.nativeWindowOrNil()
    nativeSize = nativeWindow.size()
    logicalSize = nativeWindow.logicalSize()
  if nativeSize.x <= 1 or nativeSize.y <= 1:
    warn "Merenda window received suspicious native resize",
      title = window.xTitle,
      nativeWidth = nativeSize.x,
      nativeHeight = nativeSize.y,
      logicalWidth = logicalSize.x,
      logicalHeight = logicalSize.y
  else:
    debug "Merenda native window resized",
      title = window.xTitle,
      nativeWidth = nativeSize.x,
      nativeHeight = nativeSize.y,
      logicalWidth = logicalSize.x,
      logicalHeight = logicalSize.y

proc drainThreadHostEvents(window: Window): int =
  if window.xThreadHost.isNil:
    return
  var event: ThreadHostEvent
  while window.xThreadHost.pollEvent(event):
    inc result
    case event.kind
    of theRendered:
      window.xThreadHost.acknowledgeRender(event.renderId)
      window.xThreadHost.renderCount = event.renderCount
      if event.resizeCompletionExpired and not window.xThreadHost.renderRequested:
        window.requestNativeDisplayUpdate()
      when defined(macosx) and not defined(ios):
        window.xCompositorRefreshNeeded = event.deferredScrollPresentation
        if event.deferredScrollPresentation:
          window.scheduleCompositorRefresh()
      when devControlAvailable:
        if event.capture.png.len > 0 or event.capture.error.len > 0:
          window.completeDevCapture(event.capture)
    of theRenderUpdateRejected:
      window.xThreadHost.rejectRenderUpdate(event.renderId)
      when devControlAvailable:
        if window.xDevCaptureSubmitted:
          window.completeDevCapture(
            RenderCapture(
              id: window.xDevCaptureId, error: "Render target changed during capture"
            )
          )
      window.requestNativeDisplayUpdate()
    of theRenderTargetReleased:
      window.xThreadHost.clearRenderResources()
      window.xThreadHost.acknowledgeRenderTargetRelease()

proc releaseThreadRenderer(window: Window) =
  let client = window.xThreadHost
  if client.isNil:
    return
  if not window.xHostWindow.isNil:
    window.xHostWindow.detachThreadRenderer(window.xThreadRenderer, client)
  while client.renderTargetReleasePending() and not window.xThreadRenderer.hasFinished():
    discard window.drainThreadHostEvents()
    if client.renderTargetReleasePending():
      sleep(1)
  window.xThreadHost = nil

protocol WindowNativeHostDelegate of HostWindowEventDelegate:
  method hostShouldClose(window: Window): bool =
    window.delegatePermitsClose()

  method hostDidClose(window: Window) =
    when defined(ios):
      # UIKit can reconnect the same application with a fresh view and layer.
      window.xKeyboardActive = false
      window.xHostWindow = nil
    else:
      window.markHostClosed()

  method hostDidResize(window: Window) =
    discard window.syncNativeGeometry()
    window.logNativeResize()

  method hostDidMove(window: Window, pos: Point) =
    window.xFrame.origin = pos
    discard window.saveFrameUsingName()

  method hostMouseButton(window: Window, event: MouseEvent, pressed: bool) =
    window.dispatchHostMouseButton(event, pressed)

  method hostMouseCancelled(window: Window) =
    window.clearMouseState()
    discard window.requestNativeDisplayUpdateIfNeeded()

  method hostMouseMove(window: Window, event: MouseEvent, dragging: bool) =
    window.dispatchHostMouseMove(event, dragging)

  method hostScroll(window: Window, event: events.ScrollEvent) =
    window.dispatchHostScroll(event)

  method hostKey(window: Window, event: HostKeyEvent) =
    window.dispatchHostKey(event)

  method hostTextInput(window: Window, text: string) =
    window.dispatchHostTextInput(text)

  method hostTextComposition(window: Window, event: HostTextComposition) =
    discard window.dispatchTextComposition(event)
    discard window.requestNativeDisplayUpdateIfNeeded()

  method hostTextUnmark(window: Window) =
    discard window.dispatchTextUnmark()
    discard window.requestNativeDisplayUpdateIfNeeded()

  method hostTextInputState(window: Window): HostTextInputState =
    window.textInputState()

  method hostRender(window: Window) =
    window.renderNativeWindow()

  method hostFocusChanged(window: Window, focused: bool) =
    window.dispatchHostFocusChanged(focused)

  method hostPopupDone(window: Window) =
    window.markHostClosed()

proc ensureNativeWindow*(window: Window) =
  if window.nativeReady:
    window.ensureThreadHost()
    return

  logRuntimeEnvironment()
  discard window.withProtocol(WindowNativeHostDelegate)
  if window.xIsPopup:
    if window.xOwnerWindow.isNil:
      return
    window.xOwnerWindow.ensureNativeWindow()
    if not window.xOwnerWindow.nativeReady:
      return
    window.xHostWindow = createPopupHostWindow(
      window.xOwnerWindow.xHostWindow,
      window.xPopupPlacement,
      focusContent = window.xPopupFocusContent,
      eventDelegate = window,
    )
    if window.xHostWindow.isNil:
      return
  else:
    when defined(linux) or defined(bsd):
      if window.xLayerSurface.isSome:
        window.xHostWindow = createLayerSurfaceHostWindow(
          window.xFrame,
          window.xTitle,
          callbacks = HostWindowCallbacks(),
          config = window.xLayerSurface.get(),
          transparent = window.xTransparent,
          uiScaleOverride = window.xUiScaleOverride,
          eventDelegate = window,
        )
      else:
        window.xHostWindow = createHostWindow(
          window.xFrame,
          window.xTitle,
          transparent = window.xTransparent,
          uiScaleOverride = window.xUiScaleOverride,
          eventDelegate = window,
        )
    else:
      window.xHostWindow = createHostWindow(
        window.xFrame,
        window.xTitle,
        transparent = window.xTransparent,
        uiScaleOverride = window.xUiScaleOverride,
        eventDelegate = window,
      )
  if wsmTitled notin window.xStyleMask:
    window.applyDecorations()
  window.xHostFocused = window.xHostWindow.isFocused()
  if not window.xHostFocused:
    window.stopInsertionPointBlink()
  window.xHostWindow.setIcon(window.xIcon)
  window.syncNativeSizeLimits()
  window.xBackdropActive = false
  if window.xBackdrop.kind != wbekNone:
    window.xBackdropActive = window.xHostWindow.trySetBackdrop(window.xBackdrop)
  window.logNativeWindowState("Initialized Merenda native window")
  window.ensureThreadHost()
  if window.xVisibleRequested:
    window.xHostWindow.setVisible(true)
  if not window.xIsPopup:
    window.xInitialRepaintPending = true
    window.requestNativeDisplayUpdate()

proc pumpNativeWindowFrameAt(window: Window, now: MonoTime) =
  if window.xClosed:
    return
  if not window.xVisibleRequested:
    if not window.xHostWindow.isNil:
      window.xHostWindow.pump()
    return
  window.ensureNativeWindow()
  when defined(ios):
    # The keyboard can move without resizing the Metal drawable.
    let target = window.firstResponder()
    let wantsKeyboard =
      window.xHostFocused and window.canReceiveKeyboardInput(target) and
      target.trySendLocal(wantsSoftwareKeyboard()).get(false)
    if wantsKeyboard != window.xKeyboardActive and
        window.nativeWindowOrNil().setTextInputActive(wantsKeyboard):
      window.xKeyboardActive = wantsKeyboard
    discard window.syncNativeGeometry()
  discard window.drainThreadHostEvents()
  if window.xDeferredNativeRender and
      (window.xThreadHost.isNil or not window.xThreadHost.renderRequested):
    window.xDeferredNativeRender = false
    window.requestNativeDisplayUpdate()
  discard window.drainAnimationsAt(now)
  discard window.requestNativeDisplayUpdateIfNeeded()
  if window.nativeReady:
    window.xHostWindow.pump()
  if window.xInitialRepaintPending and window.nativeRenderCount() > 0:
    window.xInitialRepaintPending = false
    # A render completion doesn't guarantee presentation. Let the compositor
    # finish showing the new window before requesting its one startup retry.
    var owner: BackRef[Window]
    owner.target = window
    discard scheduleMainThreadTimer(
      initDuration(milliseconds = 120),
      proc() =
        let window = owner{}
        if not window.isNil and window.isVisible and window.nativeReady:
          window.requestNativeDisplayUpdate()
      ,
    )
  if window.dispatchMouseTrackingTick():
    discard window.requestNativeDisplayUpdateIfNeeded()
  var idx = 0
  while idx < window.xAuxiliaryWindows.len:
    let auxiliary = window.xAuxiliaryWindows[idx]
    if auxiliary.isNil or auxiliary.isClosed:
      window.xAuxiliaryWindows.delete(idx)
      continue
    if auxiliary.isVisible:
      auxiliary.pumpNativeWindowFrameAt(now)
    inc idx

proc pumpNativeWindowFrame*(window: Window) =
  window.pumpNativeWindowFrameAt(getMonoTime())

proc rawInputToLogical*(
    rawPos: siwinshim.Vec2, inputSize: siwinshim.IVec2, logicalSize: siwinshim.Vec2
): siwinshim.Vec2 =
  nimkitBackend.rawInputToLogical(rawPos, inputSize, logicalSize)
