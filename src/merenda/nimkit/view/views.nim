import std/tables

import pkg/chronicles
import sigils/core

import ../app/animations
import ../responder/responders
import ../core/selectors
import ../debug/viewprofiling
import ../core/types
# Only the constraint solver needs KiwiBerry's numeric conversions.
import ./viewconstraints except toKiwiScalar
import ../core/events
import ../themes
import ../drawing/renderscenes
import ./viewgeometry
import ./viewprotos
import ./viewbase
import ../accessibility/accessibilityprotocols

export responders
export viewbase except
  AutoresizingState, LayoutInputKind, LayoutTerm, LayoutEquation, LayoutInput,
  LayoutInputCache, LayoutSolveMode, LayoutSolveFailure, LayoutTransactionState,
  PersistentSolverView, PersistentLayoutCache, activeLayoutTransaction,
  markLocalNeedsDisplay, markRenderSlotNeedsDisplay, nextLayoutGeneration,
  noteLayoutInvalidation, hasBlockedLayoutAncestor
export viewconstraints except
  generatedLayoutInputs, solveBlocked, applyConstraintsForSubtree
export viewgeometry except
  resolvedLayoutStyleContext, resetAutoresizingState, refreshAutoresizingReference,
  refreshAutoresizingReferenceIfNeeded, applyLayoutFrame, setFrameFromLayout,
  releaseContainerFrame, ViewSolvedFrameEvents, solvedFrameDidChange,
  initLayoutSignalBus, markConstraintStorageChanged, observeSuperviewGeometry,
  unobserveSuperviewGeometry, invalidateLayoutItemGeometry, ViewLayoutInputSlots,
  ViewSuperviewGeometrySlots
export viewprotos except ViewSuperviewLifecycleSlots

proc name*(view: View): string =
  view.identifier

proc `name=`*(view: View, name: string) =
  view.identifier = name

proc viewWithTag*(view: View, tag: int): View =
  if view.xTag == tag:
    return view
  for child in view.xSubviews:
    let match = child.viewWithTag(tag)
    if not match.isNil:
      return match

proc viewWithIdentifier*(view: View, identifier: string): View =
  if view.xIdentifier == identifier:
    return view
  for child in view.xSubviews:
    let match = child.viewWithIdentifier(identifier)
    if not match.isNil:
      return match

proc viewNamed*(view: View, name: string): View =
  view.viewWithIdentifier(name)

proc isFlipped*(view: View): bool =
  view.flipped()

proc cursorRects*(view: View): seq[ViewCursorRect] =
  view.xCursorRects

proc addCursorRect*(view: View, rect: Rect, cursor: string) =
  view.xCursorRects.add ViewCursorRect(rect: rect, cursor: cursor)

proc discardCursorRects*(view: View) =
  view.xCursorRects.setLen(0)

proc trackingAreas*(view: View): seq[ViewTrackingArea] =
  view.xTrackingAreas

proc addTrackingArea*(view: View, area: ViewTrackingArea) =
  view.xTrackingAreas.add area

proc removeTrackingArea*(view: View, tag: int): bool =
  for idx, area in view.xTrackingAreas:
    if area.tag == tag:
      view.xTrackingAreas.delete(idx)
      return true

proc discardTrackingAreas*(view: View) =
  view.xTrackingAreas.setLen(0)

proc registeredDraggedTypes*(view: View): seq[string] =
  view.xRegisteredDraggedTypes

proc registerForDraggedTypes*(view: View, types: openArray[string]) =
  view.xRegisteredDraggedTypes = @types

proc unregisterDraggedTypes*(view: View) =
  view.xRegisteredDraggedTypes.setLen(0)

proc autoscroll*(view: View, event: MouseEvent): bool =
  discard view
  discard event

proc hasStyleClass*(view: View, className: string): bool =
  view.xStyleClasses.find(className) >= 0

proc addStyleClass*(view: View, className: string) =
  if view.hasStyleClass(className):
    return
  view.xStyleClasses.add className
  view.invalidateIntrinsicContentSize()
  view.needsDisplay = true

proc removeStyleClass*(view: View, className: string) =
  let idx = view.xStyleClasses.find(className)
  if idx < 0:
    return
  view.xStyleClasses.delete(idx)
  view.invalidateIntrinsicContentSize()
  view.needsDisplay = true

proc widgetStateSet*(view: View): set[WidgetState] =
  view.xWidgetStates

proc setWidgetState*(view: View, state: WidgetState, value: bool) =
  if value == (state in view.xWidgetStates):
    return
  if value:
    view.xWidgetStates.incl state
  else:
    view.xWidgetStates.excl state
  if view.effectiveAppearance().theme.metricsChange({state}):
    view.invalidateIntrinsicContentSize()
  view.needsDisplay = true

proc validationMessage*(view: View): string =
  view.xValidationMessage

proc `validationMessage=`*(view: View, message: string) =
  if view.xValidationMessage == message:
    return
  view.xValidationMessage = message
  view.setWidgetState(ssInvalid, message.len > 0)

proc hasValidationError*(view: View): bool =
  ssInvalid in view.xWidgetStates

proc isHovered*(view: View): bool =
  ssHovered in view.xWidgetStates

proc hovered*(view: View): bool =
  view.isHovered()

proc `hovered=`*(view: View, hovered: bool) =
  view.setWidgetState(ssHovered, hovered)

proc isActive*(view: View): bool =
  ssActive in view.xWidgetStates

proc active*(view: View): bool =
  view.isActive()

proc `active=`*(view: View, active: bool) =
  view.setWidgetState(ssActive, active)

proc isFocused*(view: View): bool =
  ssFocused in view.xWidgetStates

proc focused*(view: View): bool =
  view.isFocused()

proc `focused=`*(view: View, focused: bool) =
  view.setWidgetState(ssFocused, focused)

proc isFocusVisible*(view: View): bool =
  ssFocusVisible in view.xWidgetStates

proc focusVisible*(view: View): bool =
  view.isFocusVisible()

proc `focusVisible=`*(view: View, focusVisible: bool) =
  view.setWidgetState(ssFocusVisible, focusVisible)

proc updateFocusWithin(view: View, focused: bool) =
  ## Mark the ancestors of the first responder `view` as holding focus
  ## (`:focus-within`) and redraw them, so one that rings a descendant's
  ## focus, as a scroll view does, can.
  var ancestor = view.superview()
  while not ancestor.isNil:
    ancestor.setWidgetState(ssFocusWithin, focused)
    ancestor.needsDisplay = true
    ancestor = ancestor.superview()

protocol DefaultViewResponder of ResponderProtocol:
  method setFirstResponderFocusState(view: View, focused, focusVisible: bool) =
    var states = view.xWidgetStates
    if focused:
      states.incl ssFocused
    else:
      states.excl ssFocused
    if focusVisible:
      states.incl ssFocusVisible
    else:
      states.excl ssFocusVisible
    if view.xWidgetStates == states:
      return
    let changed = (view.xWidgetStates - states) + (states - view.xWidgetStates)
    view.xWidgetStates = states
    if view.effectiveAppearance().theme.metricsChange(changed):
      view.invalidateIntrinsicContentSize()
    view.needsDisplay = true
    view.updateFocusWithin(focused)

proc needsUpdateConstraints*(view: View): bool =
  vipNeedsUpdateConstraints in view.xPrivProps

proc invalidateLayoutSolveFailures(view: View) =
  var current = view
  while not current.isNil:
    inc current.xLayoutInputRevision
    current = current.superviewBacklink()

proc setNeedsUpdateConstraints*(view: View, value: bool) =
  if not value:
    return
  view.invalidateLayoutSolveFailures()
  view.noteLayoutInvalidation(lirConstraints, affectsConstraints = true)
  view.xPrivProps.incl vipNeedsUpdateConstraints

proc setNeedsUpdateConstraints*(view: View) =
  view.setNeedsUpdateConstraints(true)

proc runUpdateConstraints(view: View) =
  view.xPrivProps.excl vipNeedsUpdateConstraints
  discard view.sendLocalIfHandled(updateConstraints())

proc updateConstraintsForSubtreeIfNeeded*(view: View) =
  for child in view.xSubviews:
    child.updateConstraintsForSubtreeIfNeeded()
  if vipNeedsUpdateConstraints in view.xPrivProps:
    view.runUpdateConstraints()

proc needsLayout*(view: View): bool =
  vipNeedsLayout in view.xPrivProps

proc `needsLayout=`*(view: View, value: bool) =
  if value:
    view.invalidateLayoutSolveFailures()
    view.noteLayoutInvalidation(lirExplicit, affectsConstraints = false)
  view.setViewInternalProperty(vipNeedsLayout, value)

proc setNeedsLayout*(view: View) =
  view.needsLayout = true

proc hasPendingLayoutInSubtree(view: View): bool =
  if view.layoutFeedbackBlocked() or view.solveBlocked(lsmLayout):
    return false
  if vipNeedsUpdateConstraints in view.xPrivProps or vipNeedsLayout in view.xPrivProps:
    return true
  for child in view.xSubviews:
    if child.hasPendingLayoutInSubtree():
      return true

proc firstPendingLayoutView(view: View): View =
  if vipNeedsUpdateConstraints in view.xPrivProps or vipNeedsLayout in view.xPrivProps:
    return view
  for child in view.xSubviews:
    result = child.firstPendingLayoutView()
    if not result.isNil:
      return

proc updateConstraintsForTransaction(
    view: View, transaction: var LayoutTransactionState
) =
  if view.layoutFeedbackBlocked():
    return
  for child in view.xSubviews:
    child.updateConstraintsForTransaction(transaction)
  view.xConstraintVisitGeneration = transaction.generation
  transaction.currentView = view
  if vipNeedsUpdateConstraints in view.xPrivProps:
    view.runUpdateConstraints()

proc hasInternalLayoutConstraints(view: View): bool =
  if view.xConstraints.len > 0:
    return true
  for child in view.xSubviews:
    if child.hasInternalLayoutConstraints():
      return true

proc isStrictLayoutDescendant(item, root: View): bool =
  if item.isNil or item == root:
    return
  var parent = item.superviewBacklink()
  while not parent.isNil:
    if parent == root:
      return true
    parent = parent.superviewBacklink()

proc hasAncestorOwnedDescendantConstraints(view: View): bool =
  var parent = view.superviewBacklink()
  while not parent.isNil:
    for constraint in parent.xConstraints:
      if constraint.isActive and (
        constraint.firstItem.isStrictLayoutDescendant(view) or
        constraint.secondItem.isStrictLayoutDescendant(view)
      ):
        return true
    parent = parent.superviewBacklink()

proc layoutSubtree(view: View, transaction: var LayoutTransactionState) =
  if view.layoutFeedbackBlocked():
    return
  if vipNeedsLocalConstraintLayout in view.xPrivProps:
    view.xPrivProps.excl vipNeedsLocalConstraintLayout
    # A manual container can resize this host after the outer solve. Resolve its
    # internal anchors with that assigned frame fixed before laying out children.
    # Preserve descendant geometry governed by the outer constraint graph.
    if view.xSubviews.len > 0 and not view.hasAncestorOwnedDescendantConstraints() and (
      view.hasInternalLayoutConstraints() or
      view.effectiveAppearance().theme.hasLayoutRules
    ):
      if not view.applyConstraintsForSubtree():
        return
  view.xLayoutVisitGeneration = transaction.generation
  transaction.currentView = view
  if vipNeedsLayout in view.xPrivProps:
    view.xPrivProps.excl vipNeedsLayout
    discard view.sendLocalIfHandled(layoutSubviews())
    discard view.sendLocalIfHandled(layout())
  for child in view.xSubviews:
    child.layoutSubtree(transaction)

proc hasActiveLayoutAncestor(view: View): bool =
  var current = view
  while not current.isNil:
    if vipLayoutSubtreeInProgress in current.xPrivProps:
      return true
    current = current.superviewBacklink()

var afterLayoutWork {.threadvar.}: seq[proc() {.closure.}]

proc performAfterLayout*(work: proc() {.closure.}) =
  ## Run `work` once the running layout transaction finishes, or now when no
  ## layout is running. Use it for changes outside the subtree being laid out,
  ## such as moving a popup to follow its anchor, so they do not schedule
  ## another pass of that transaction.
  ## If deferred work raises a catchable error, finish the queue before raising
  ## the first error to the caller.
  if work.isNil:
    return
  if activeLayoutTransaction.isNil:
    work()
  else:
    afterLayoutWork.add work

proc runAfterLayoutWork() =
  var firstError: ref CatchableError
  while afterLayoutWork.len > 0 and activeLayoutTransaction.isNil:
    let pending = move afterLayoutWork
    afterLayoutWork = @[]
    for work in pending:
      try:
        work()
      except CatchableError as error:
        if firstError.isNil:
          firstError = error
  if not firstError.isNil:
    raise firstError

proc runLayoutTransaction(view: View) =
  profileViewPhase(vppLayoutTransaction)
  if view.hasActiveLayoutAncestor() or view.hasBlockedLayoutAncestor() or
      not view.hasPendingLayoutInSubtree():
    return
  view.xPrivProps.incl vipLayoutSubtreeInProgress
  var transaction = LayoutTransactionState(
    root: view, generation: nextLayoutGeneration(), phase: ltpUpdatingConstraints
  )
  let previousTransaction = activeLayoutTransaction
  activeLayoutTransaction = addr transaction
  view.xLayoutGeneration = transaction.generation
  defer:
    view.xLayoutPhase = ltpIdle
    activeLayoutTransaction = previousTransaction
    view.xPrivProps.excl vipLayoutSubtreeInProgress

  view.xLayoutPhase = transaction.phase
  view.updateConstraintsForTransaction(transaction)

  transaction.currentView = nil
  transaction.phase = ltpSolvingConstraints
  view.xLayoutPhase = transaction.phase
  if not view.applyConstraintsForSubtree():
    return

  transaction.phase = ltpLayingOut
  view.xLayoutPhase = transaction.phase
  view.layoutSubtree(transaction)
  transaction.currentView = nil

  if not view.hasPendingLayoutInSubtree():
    view.xLayoutFeedbackCycles = 0
    view.xLastLayoutInvalidation = LayoutInvalidationDiagnostic()
    return

  inc view.xLayoutFeedbackCycles
  if transaction.followUpRequested:
    view.xLastLayoutInvalidation = transaction.lastInvalidation
  else:
    let pending = view.firstPendingLayoutView()
    view.xLastLayoutInvalidation = LayoutInvalidationDiagnostic(
      generation: transaction.generation,
      invalidatingView: "<unknown>",
      targetView:
        if pending.isNil or pending.xIdentifier.len == 0:
          "<unnamed>"
        else:
          pending.xIdentifier,
      phase: transaction.phase,
      reason: lirExplicit,
    )
  if view.layoutFeedbackBlocked():
    let diagnostic = view.xLastLayoutInvalidation
    error "NimKit layout feedback stopped",
      updateCycles = view.xLayoutFeedbackCycles,
      maxCycles = view.xLayoutFeedbackLimits.maxCycles,
      generation = diagnostic.generation,
      invalidatingView = diagnostic.invalidatingView,
      target = diagnostic.targetView,
      phase = diagnostic.phase,
      reason = diagnostic.reason
  elif view.xLayoutFeedbackLimits.warningCycles > 0 and
      view.xLayoutFeedbackCycles == view.xLayoutFeedbackLimits.warningCycles:
    let diagnostic = view.xLastLayoutInvalidation
    warn "NimKit repeated layout feedback",
      updateCycles = view.xLayoutFeedbackCycles,
      generation = diagnostic.generation,
      invalidatingView = diagnostic.invalidatingView,
      target = diagnostic.targetView,
      phase = diagnostic.phase,
      reason = diagnostic.reason

proc layoutSubtreeIfNeeded*(view: View) =
  view.runLayoutTransaction()
  runAfterLayoutWork()

proc layoutGeneration*(view: View): Natural =
  view.xLayoutGeneration

proc layoutPhase*(view: View): LayoutTransactionPhase =
  view.xLayoutPhase

proc layoutFeedbackCycles*(view: View): Natural =
  view.xLayoutFeedbackCycles

proc lastLayoutInvalidation*(view: View): LayoutInvalidationDiagnostic =
  view.xLastLayoutInvalidation

proc dirtyRects*(view: View): seq[Rect] =
  view.invalidRects()

proc needsDisplayInSubtree*(view: View): bool =
  ## Hidden descendants cannot draw. Showing one again marks it for display, and
  ## its advanced display revision makes rendering recapture any hidden updates.
  if view.needsDisplay:
    return true
  for child in view.xSubviews:
    if ssHidden notin child.xWidgetStates and child.needsDisplayInSubtree():
      return true

proc needsDisplayUpdateInSubtree*(view: View): bool =
  view.needsDisplayInSubtree() or
    (not view.hasBlockedLayoutAncestor() and view.hasPendingLayoutInSubtree())

proc prepareDisplaySubtree*(view: View): bool =
  view.layoutSubtreeIfNeeded()
  view.needsDisplayInSubtree()

proc finishDisplaySubtree*(view: View) =
  view.needsDisplay = false
  for child in view.xSubviews:
    child.finishDisplaySubtree()

proc acknowledgeDisplayRevision*(view: View, revision: uint64) =
  ## Marks one captured local drawing revision complete without losing a newer one.
  if view.isNil or view.xDisplayRevision != revision:
    return
  view.xPrivProps.excl vipNeedsLocalDisplay

proc refreshDisplayStateSubtree*(view: View): bool {.discardable.} =
  ## Rebuilds aggregate descendant-dirty state after revision acknowledgement.
  if view.isNil:
    return
  var hasDirtyDescendant = false
  for child in view.xSubviews:
    if child.refreshDisplayStateSubtree():
      hasDirtyDescendant = true
  view.setViewInternalProperty(
    vipNeedsDisplay, vipNeedsLocalDisplay in view.xPrivProps or hasDirtyDescendant
  )
  if vipNeedsDisplay notin view.xPrivProps:
    view.xInvalidRects.setLen(0)
  vipNeedsDisplay in view.xPrivProps

proc moveToWindowOwner*(view: View, window: Responder) =
  if view.windowBacklink() == window:
    return
  view.propagateWillMoveToWindow(window)
  view.setWindowOwner(window)
  view.propagateDidMoveToWindow()

proc clearSuperviewForWindowOwner*(view: View) =
  view.xSuperview.target = nil
  view.clearNextResponder()

proc containsView*(view, candidate: View): bool =
  if view.isNil or candidate.isNil:
    return false
  if view == candidate:
    return true
  for child in view.xSubviews:
    if child.containsView(candidate):
      return true
  false

proc initViewFields*(view: View, frame: Rect = AutoRect) =
  initResponder(view)
  view.xProps.incl vpCacheIntrinsicSize
  view.xRenderViewId = nextRenderViewId()
  view.initLayoutSignalBus()
  view.xFrame = frame.resolveAutoRect(rect(0.0, 0.0, 0.0, 0.0))
  view.xBounds = rect(0.0, 0.0, view.xFrame.size.width, view.xFrame.size.height)
  view.xPrivProps.incl vipFlipped
  view.xAlphaValue = 1.0'f32
  view.xPrivProps.incl {vipNeedsDisplay, vipNeedsLocalDisplay}
  view.xDisplayRevision = 1
  view.xRenderSlotRevisions = initTable[RenderSlotId, uint64]()
  view.xPrivProps.incl vipNeedsLayout
  view.xLayoutSolveLimits = defaultLayoutSolveLimits()
  view.setViewInternalProperty(vipAutoresizingMaskConstraints, not frame.hasAutoMetric)
  view.xHuggingPriority[laHorizontal] = LayoutPriorityLow
  view.xHuggingPriority[laVertical] = LayoutPriorityLow
  view.xCompressionPriority[laHorizontal] = LayoutPriorityHigh
  view.xCompressionPriority[laVertical] = LayoutPriorityHigh
  view.xBackgroundColor = color(0.0, 0.0, 0.0, 0.0)
  view.xPrivProps.incl vipUsesThemedRootBackground
  discard view.withProto()
  discard view.withProtocol(DefaultViewResponder)
  discard view.withProtocol(DefaultAccessibilityProtocol)
  view.observeProtocol(view, ViewSuperviewLifecycleSlots)

proc renderViewId*(view: View): RenderViewId =
  if view.isNil:
    return 0.RenderViewId
  if view.xRenderViewId.uint64 == 0:
    view.xRenderViewId = nextRenderViewId()
  view.xRenderViewId

proc newView*(frame: Rect = AutoRect): View =
  result = View()
  initViewFields(result, frame)

proc newView*(name: string, frame: Rect = AutoRect): View =
  result = newView(frame)
  result.name = name

proc handleMouse*(view: View, selector: MouseEventSelector, event: MouseEvent): bool =
  ## ``true`` means event handled and should not bubble further.
  ## ``false`` means event should continue up the responder chain.
  var handled = false
  view.performLocal(selector, event, handled) and handled

proc clearNeedsDisplayTree*(view: View) =
  view.finishDisplaySubtree()

proc clickAt*(view: View, point: Point): bool =
  let hit = view.hitTest(point)
  if hit.isNil:
    return false

  let event = MouseEvent(
    location: hit.pointFromView(point, view), button: mbPrimary, clickCount: 1
  )
  discard hit.handleMouse(mouseDown(), event)
  result = hit.handleMouse(mouseUp(), event)
