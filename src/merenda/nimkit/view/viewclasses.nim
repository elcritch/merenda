## Shared layout of views, their constraints and layout bookkeeping.
import std/tables
when defined(merendaPersistentLayout):
  import pkg/kiwiberry
else:
  from pkg/kiwiberry import Variable

from ../responder/responderclasses import Responder
import ../../foundation/backrefs
import ../core/types
import ../themes/appearancevalues
import ../drawing/renderids

type
  LayoutInvalidationReason* = enum
    lirFrame
    lirBounds
    lirSuperview
    lirSuperviewGeometry
    lirSubviews
    lirHierarchy
    lirDescendantGeometry
    lirDescendantIntrinsic
    lirHidden
    lirAutoresizingMask
    lirConstraints
    lirIntrinsic
    lirAppearanceMetrics
    lirContainerMetrics
    lirExplicit

  LayoutTransactionPhase* = enum
    ltpIdle
    ltpUpdatingConstraints
    ltpSolvingConstraints
    ltpLayingOut

  LayoutInputSource* = enum
    lisUser
    lisAutoresizingMask
    lisIntrinsic
    lisContainer
    lisCss

  LayoutInputSources* = set[LayoutInputSource]

  LayoutSolveLimitKind* = enum
    lslNone
    lslViews
    lslConstraints
    lslCoefficients
    lslMemory
    lslTime

  LayoutSolveLimits* = object
    ## Bounds applied to one temporary constraint solve.
    ##
    ## A zero value disables an individual bound. The default limits are
    ## installed on every new view and can be replaced on a solve root.
    maxViews*: Natural
    maxConstraints*: Natural
    maxCoefficients*: Natural
    ## Projected sparse solver working-set bound; not an allocator sample.
    maxMemoryBytes*: Natural
    ## Cooperative deadline checked between solver operations.
    maxMilliseconds*: Natural

  LayoutFeedbackLimits* = object
    ## Thresholds for consecutive transactions that leave a layout root dirty.
    ## Zero disables the corresponding warning or hard limit.
    warningCycles*: Natural = 3
    maxCycles*: Natural = 16

  LayoutSolveMode* = enum
    lsmLayout
    lsmFitting

  LayoutSolveFailure* = object
    ## Failed-attempt signature used to suppress only an unchanged solve.
    blocked*: bool
    limits*: LayoutSolveLimits
    inputRevision*: uint64

  LayoutSolveDiagnostic* = object
    ## Snapshot of a solve that was stopped before it could commit frames.
    failed*: bool
    limit*: LayoutSolveLimitKind
    views*: Natural
    constraints*: Natural
    coefficients*: Natural
    estimatedMemoryBytes*: Natural
    elapsedMilliseconds*: Natural

  LayoutInputKind* = enum
    likConstraint
    likEquation

  LayoutFrameOrigin* = enum
    lfoAuthored
    lfoContainer
    lfoSolver

  FocusRingType* = enum
    frtDefault
    frtNone
    frtExterior

  SubviewPosition* = enum
    svpAbove
    svpBelow

  ViewTrackingOption* = enum
    vtoMouseEnteredAndExited
    vtoMouseMoved
    vtoCursorUpdate
    vtoActiveAlways
    vtoInVisibleRect

  ViewTrackingOptions* = set[ViewTrackingOption]

  ViewProperty* = enum
    vpDraggable ## Marks a subtree for declarative dragging.
    vpAccessibilityElement ## Explicitly exposes the view as an accessibility element.
    vpAccessibilityIgnored ## Excludes the view from accessibility traversal.
    vpCacheIntrinsicSize ## Enabled by default; requires valid measurement invalidation.
    vpPersistentLayout ## Retain a verified solver with -d:merendaPersistentLayout.

  ViewInternalProperty* = enum
    vipFlipped
    vipNeedsDisplay
    vipNeedsLocalDisplay
    vipUsesThemedRootBackground
    vipNeedsUpdateConstraints
    vipNeedsLayout
    vipNeedsLocalConstraintLayout
    vipLayoutSubtreeInProgress
    vipAutoresizingMaskConstraints
    vipContainerOwnedFrame
      ## The superview's layout callback placed this view, so the solver keeps
      ## its frame instead of sizing it to its intrinsic content.
    vipHasCachedRenders
    vipContextMenuHandlerInstalled

  ViewCursorRect* = object
    rect*: Rect
    cursor*: string

  ViewTrackingArea* = object
    rect*: Rect
    options*: ViewTrackingOptions
    tag*: int
    owner*: Responder

  AutoresizingState* = object
    referenceRect*: Rect
    referenceSuperviewRect*: Rect
    hasReference*: bool
    referenceDirty*: bool
    inputsDirty*: bool

  LayoutConstraint* = ref object
    xFirstItemRef*: BackRef[View]
    xFirstAttribute*: LayoutAttribute
    xRelation*: LayoutRelation
    xSecondItemRef*: BackRef[View]
    xSecondAttribute*: LayoutAttribute
    xMultiplier*: float32
    xConstant*: float32
    xPriority*: LayoutPriority
    xActive*: bool
    xOwningViewRef*: BackRef[View]

  LayoutTerm* = object
    ## Generated equations describe views without extending their lifetimes.
    xItemRef*: BackRef[View]
    attribute*: LayoutAttribute
    multiplier*: float32

  LayoutEquation* = object
    terms*: seq[LayoutTerm]
    relation*: LayoutRelation
    constant*: float32
    priority*: LayoutPriority
    source*: LayoutInputSource
    cssProperty*: string

  LayoutInput* = object
    case kind*: LayoutInputKind
    of likConstraint:
      constraint*: LayoutConstraint
    of likEquation:
      equation*: LayoutEquation

  LayoutInputCache* = object
    generated*: array[LayoutInputSource, seq[LayoutInput]]
    dirtySources*: LayoutInputSources
    aggregateDirtySources*: LayoutInputSources
    structureDirty*: bool
    aggregateStructureDirty*: bool
    sourceGenerations*: array[LayoutInputSource, Natural]
    generation*: Natural

  SolverVariables* = object
    ## A view's alignment-rect variables, created by its first solve and reused
    ## by later solves so that layout passes do not allocate them again.
    left*, top*, width*, height*: Variable

  PersistentSolverView* = object
    when defined(merendaPersistentLayout):
      item*: BackRef[View]
      left*, top*, width*, height*: Variable

  PersistentLayoutCache* = object
    when defined(merendaPersistentLayout):
      valid*: bool
      solver*: Solver
      items*: seq[PersistentSolverView]
      constraints*: seq[Constraint]

  IntrinsicMeasurementCache* = object
    revision*, storedRevision*: uint64
    uncachedSubtree*: uint32
    valid*: bool
    value*: IntrinsicSize
    when defined(merendaProfile):
      profileHadEntry*: bool
      profileInvalidation*: string

  LayoutInputSummary* = object
    source*: LayoutInputSource
    constraints*: Natural
    equations*: Natural
    terms*: Natural

  LayoutInvalidationDiagnostic* = object
    generation*: Natural
    invalidatingView*: string
    targetView*: string
    phase*: LayoutTransactionPhase
    reason*: LayoutInvalidationReason

  LayoutTransactionState* = object
    root*: View
    currentView*: View
    generation*: Natural
    phase*: LayoutTransactionPhase
    followUpRequested*: bool
    lastInvalidation*: LayoutInvalidationDiagnostic

  ViewRenderCache* = ref object of RootObj
    ## Owned by the drawing subsystem and allocated only for a rendered root.

  View* = ref object of Responder
    xTag*: int
    xIdentifier*: string
    xProps*: set[ViewProperty]
    xPrivProps*: set[ViewInternalProperty]
    xFrame*: Rect
    xBounds*: Rect
    xDisplayRevision*: uint64
    xRenderSlotRevisions*: Table[RenderSlotId, uint64]
    xInvalidRects*: seq[Rect]
    xBackgroundColor*: Color
    xClipsToBounds*: bool
    xFocusRingType*: FocusRingType
    xAlphaValue*: float32
    xShadow*: seq[BoxShadow]
    xAppearance*: Appearance
    xHasAppearance*: bool
    xInheritedAppearance*: Appearance
    xHasInheritedAppearance*: bool
    xStyleId*: string
    xStyleClasses*: seq[string]
    xWidgetStates*: set[WidgetState]
    xHasAccessibilityRole*: bool
    xAccessibilityRole*: AccessibilityRole
    xAccessibilityLabel*: string
    xAccessibilityValue*: string
    xAccessibilityHelp*: string
    xAccessibilityIdentifier*: string
    xAccessibilityTraits*: AccessibilityTraits
    xValidationMessage*: string
    xLayoutGeneration*: Natural
    xConstraintVisitGeneration*: Natural
    xLayoutVisitGeneration*: Natural
    xLayoutPhase*: LayoutTransactionPhase
    xLayoutFeedbackCycles*: Natural
    xLayoutFeedbackLimits*: LayoutFeedbackLimits
    xLastLayoutInvalidation*: LayoutInvalidationDiagnostic
    xLayoutSolveLimits*: LayoutSolveLimits
    xLastLayoutSolveDiagnostic*: LayoutSolveDiagnostic
    xLayoutSolveFailures*: array[LayoutSolveMode, LayoutSolveFailure]
    xLayoutInputRevision*: uint64
    xIntrinsicMeasurement*: IntrinsicMeasurementCache
    xAutoresizingMask*: AutoresizingMask
    xAutoresizingState*: AutoresizingState
    xAlignmentInsets*: EdgeInsets
    xLastBaselineOffset*: float32
    xFirstBaselineOffset*: float32
    xHuggingPriority*: array[LayoutAxis, LayoutPriority]
    xCompressionPriority*: array[LayoutAxis, LayoutPriority]
    xConstraints*: seq[LayoutConstraint]
    xLayoutInputCache*: LayoutInputCache
    xSolverVariables*: SolverVariables
    when defined(merendaPersistentLayout):
      xPersistentLayout*: PersistentLayoutCache
    xCssLayoutDiagnostics*: array[LayoutSolveMode, seq[CssLayoutDiagnostic]]
    xNextKeyView*: BackRef[View]
    xPreviousKeyView*: BackRef[View]
    xSuperview*: BackRef[View]
    xWindow*: BackRef[Responder]
    xDirectNode*: BackRef[Responder]
    xSubviews*: seq[View]
    xToolTip*: string
    xCursorRects*: seq[ViewCursorRect]
    xTrackingAreas*: seq[ViewTrackingArea]
    xRegisteredDraggedTypes*: seq[string]
    xContextMenu*: Responder
    xRenderViewId*: RenderViewId
    xRenderCache*: ViewRenderCache
