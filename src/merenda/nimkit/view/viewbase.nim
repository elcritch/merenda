import std/tables
import ../responder/responders
import ../../foundation/backrefs
import ../core/types
import ./viewclasses

export responders, viewclasses

proc item*(term: LayoutTerm): View =
  ## Returns nil after the referenced view has been destroyed.
  term.xItemRef.target

proc `item=`*(term: var LayoutTerm, item: View) =
  term.xItemRef.target = item

proc defaultLayoutSolveLimits*(): LayoutSolveLimits =
  ## Conservative interactive defaults for a single layout transaction.
  ##
  ## Callers that intentionally manage a larger solve can replace these on
  ## the solve root with ``xLayoutSolveLimits``. Keeping the limits on the
  ## view avoids a process-global setting and makes tests deterministic.
  LayoutSolveLimits(
    maxViews: 8_192,
    maxConstraints: 50_000,
    maxCoefficients: 250_000,
    maxMemoryBytes: 256 * 1024 * 1024,
    maxMilliseconds: 500,
  )

proc layoutFeedbackBlocked*(view: View): bool =
  ## Whether this root has exhausted its consecutive layout retry budget.
  ## Pending work is retained. New external input or a higher limit permits retry.
  not view.isNil and view.xLayoutFeedbackLimits.maxCycles > 0 and
    view.xLayoutFeedbackCycles >= view.xLayoutFeedbackLimits.maxCycles

proc superviewBacklink*(view: View): View {.inline.} =
  if not view.isNil and not view.xSuperview.isNil:
    result = view.xSuperview.target

proc windowBacklink*(view: View): Responder {.inline.} =
  if not view.isNil and not view.xWindow.isNil:
    result = view.xWindow.target

proc hasBlockedLayoutAncestor*(view: View): bool =
  var current = view
  while not current.isNil:
    if current.layoutFeedbackBlocked():
      return true
    current = current.superviewBacklink()

var activeLayoutTransaction* {.threadvar.}: ptr LayoutTransactionState
var layoutGenerationCounter {.threadvar.}: Natural

proc advanceRevision(value: var uint64) =
  inc value
  if value == 0:
    value = 1

proc renderSlotRevision*(view: View, slot: RenderSlotId): uint64 =
  ## Returns a view-local revision, creating the slot on first use.
  if view.isNil:
    return
  if slot notin view.xRenderSlotRevisions:
    view.xRenderSlotRevisions[slot] = 1
  view.xRenderSlotRevisions[slot]

proc setViewInternalProperty*(
    view: View, property: ViewInternalProperty, enabled: bool
) {.inline.} =
  if enabled:
    view.xPrivProps.incl property
  else:
    view.xPrivProps.excl property

proc markLocalNeedsDisplay*(
    view: View,
    wholeView = true,
    propagateAncestors = false,
    invalidateIntrinsic = false,
) =
  if view.isNil:
    return
  if invalidateIntrinsic and vpCacheIntrinsicSize in view.xProps:
    when defined(merendaProfile):
      if view.xIntrinsicMeasurement.valid:
        view.xIntrinsicMeasurement.profileInvalidation = "layoutFrame"
    inc view.xIntrinsicMeasurement.revision
    view.xIntrinsicMeasurement.valid = false
  view.xDisplayRevision.advanceRevision()
  for revision in view.xRenderSlotRevisions.mvalues:
    revision.advanceRevision()
  view.xPrivProps.incl {vipNeedsDisplay, vipNeedsLocalDisplay}
  if wholeView:
    view.xInvalidRects.setLen(0)
  if propagateAncestors:
    var ancestor = view.superviewBacklink()
    while not ancestor.isNil:
      if invalidateIntrinsic and vpCacheIntrinsicSize in ancestor.xProps:
        when defined(merendaProfile):
          if ancestor.xIntrinsicMeasurement.valid:
            ancestor.xIntrinsicMeasurement.profileInvalidation = "descendantLayoutFrame"
        inc ancestor.xIntrinsicMeasurement.revision
        ancestor.xIntrinsicMeasurement.valid = false
      ancestor.xPrivProps.incl vipNeedsDisplay
      ancestor = ancestor.superviewBacklink()

proc markRenderSlotNeedsDisplay*(
    view: View, slot: RenderSlotId, propagateAncestors = false
) =
  ## Invalidates one registered drawing slot while retaining the other slots.
  if view.isNil:
    return
  view.xDisplayRevision.advanceRevision()
  discard view.renderSlotRevision(slot)
  view.xRenderSlotRevisions[slot].advanceRevision()
  view.xPrivProps.incl {vipNeedsDisplay, vipNeedsLocalDisplay}
  view.xInvalidRects.setLen(0)
  if propagateAncestors:
    var ancestor = view.superviewBacklink()
    while not ancestor.isNil:
      ancestor.xPrivProps.incl vipNeedsDisplay
      ancestor = ancestor.superviewBacklink()

proc markRenderStructureChanged*(view: View) =
  ## Schedules retained-transform reconciliation without dirtying view drawing.
  if view.isNil:
    return
  view.xPrivProps.incl vipNeedsDisplay
  var ancestor = view.superviewBacklink()
  while not ancestor.isNil:
    ancestor.xPrivProps.incl vipNeedsDisplay
    ancestor = ancestor.superviewBacklink()

proc nextLayoutGeneration*(): Natural =
  inc layoutGenerationCounter
  if layoutGenerationCounter == 0:
    inc layoutGenerationCounter
  layoutGenerationCounter

proc layoutDiagnosticName(view: View): string =
  if view.isNil:
    return "<none>"
  if view.xIdentifier.len > 0:
    return view.xIdentifier
  "<unnamed frame=" & $view.xFrame & ">"

proc belongsToLayoutTransaction(
    view: View, transaction: ptr LayoutTransactionState
): bool =
  var current = view
  while not current.isNil:
    if current == transaction.root:
      return true
    current = current.superviewBacklink()

proc noteLayoutInvalidation*(
    target: View, reason: LayoutInvalidationReason, affectsConstraints: bool
) =
  let transaction = activeLayoutTransaction
  if target.isNil:
    return
  if transaction.isNil or not target.belongsToLayoutTransaction(transaction):
    # External changes start a fresh feedback sequence on all affected roots.
    # Layout-generated input revisions must not reset their own retry budget.
    var current = target
    while not current.isNil:
      current.xLayoutFeedbackCycles = 0
      current.xLastLayoutInvalidation = LayoutInvalidationDiagnostic()
      current = current.superviewBacklink()
    return

  let requiresFollowUp =
    case transaction.phase
    of ltpIdle:
      false
    of ltpUpdatingConstraints:
      affectsConstraints and target.xConstraintVisitGeneration == transaction.generation
    of ltpSolvingConstraints:
      affectsConstraints
    of ltpLayingOut:
      affectsConstraints or target.xLayoutVisitGeneration == transaction.generation
  if not requiresFollowUp:
    return

  if transaction.followUpRequested and
      reason in {lirDescendantGeometry, lirDescendantIntrinsic}:
    # Ancestors are notified after the view that changed. Keep naming that view
    # rather than the root at the end of the walk.
    return
  let invalidatingView =
    if transaction.currentView.isNil: target else: transaction.currentView
  transaction.followUpRequested = true
  transaction.lastInvalidation = LayoutInvalidationDiagnostic(
    generation: transaction.generation,
    invalidatingView: invalidatingView.layoutDiagnosticName(),
    targetView: target.layoutDiagnosticName(),
    phase: transaction.phase,
    reason: reason,
  )
