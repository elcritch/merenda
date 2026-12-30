import std/unittest

import sigils/core

import merenda/foundation/backrefs
import merenda/nimkit
import merenda/nimkit/responder/responders as nimkitResponders
import merenda/nimkit/view/viewgeometry
import ./fixtures/vieworder

type
  MouseSpyView = ref object of View

  LifecycleSpyView = ref object of View
    events: seq[string]
    superviews: seq[View]
    windows: seq[Responder]
    addedSubviews: seq[View]
    removedSubviews: seq[View]

  LayoutSpyView = ref object of View
    events: seq[string]

  FrameAssignmentPhase = enum
    fapUpdateConstraints
    fapLayoutSubviews
    fapLayout

  FrameAssigningView = ref object of View
    frameTarget: BackRef[View]
    requestedFrame: Rect
    assignmentPhase: FrameAssignmentPhase

  LayoutInvalidatingView = ref object of View
    layoutCount: int
    target: View
    invalidatesTarget: bool

  SiblingMovingView = ref object of View
    sibling: View
    moves: int
    defersMove: bool
    failsAfterLayout: bool
    phasesDuringMove: seq[LayoutTransactionPhase]

  ReentrantLayoutView = ref object of View
    target: LayoutSpyView
    targetEventsDuringLayout: int

  NonConvergingLayoutView = ref object of View
    layoutCount: int
    remainingInvalidations: int

  NonConvergingConstraintView = ref object of View
    updateCount: int

  ConstraintSpyView = ref object of View
    name: string
    constraintTarget: View

  ConstraintRemovingView = ref object of View
    target: View
    updateCount: int

var
  spyMouseDownPoint: Point
  spyMouseUpPoint: Point
  spyMouseDownCount: int
  spyMouseUpCount: int
  constraintEvents: seq[string]

protocol MouseSpyEvents of ResponderEventProtocol:
  method mouseDown(spy: MouseSpyView, event: MouseEvent): bool =
    spyMouseDownPoint = event.location
    inc spyMouseDownCount
    true

  method mouseUp(spy: MouseSpyView, event: MouseEvent): bool =
    spyMouseUpPoint = event.location
    inc spyMouseUpCount
    true

protocol LifecycleSpyViewEvents of ViewLifecycleProtocol:
  proc rememberViewWillMoveToSuperview(
      spy: LifecycleSpyView, superview: View
  ) {.slotFor: viewWillMoveToSuperview.} =
    spy.events.add "willSuperview"
    spy.superviews.add superview

  proc rememberViewDidMoveToSuperview(
      spy: LifecycleSpyView
  ) {.slotFor: viewDidMoveToSuperview.} =
    spy.events.add "didSuperview"

  proc rememberViewWillMoveToWindow(
      spy: LifecycleSpyView, window: Responder
  ) {.slotFor: viewWillMoveToWindow.} =
    spy.events.add "willWindow"
    spy.windows.add window

  proc rememberViewDidMoveToWindow(
      spy: LifecycleSpyView
  ) {.slotFor: viewDidMoveToWindow.} =
    spy.events.add "didWindow"

  proc rememberDidAddSubview(
      spy: LifecycleSpyView, subview: View
  ) {.slotFor: didAddSubview.} =
    spy.events.add "didAddSubview"
    spy.addedSubviews.add subview

  proc rememberWillRemoveSubview(
      spy: LifecycleSpyView, subview: View
  ) {.slotFor: willRemoveSubview.} =
    spy.events.add "willRemoveSubview"
    spy.removedSubviews.add subview

protocol LayoutSpyHooks of ViewLayoutProtocol:
  method layoutSubviews(spy: LayoutSpyView) =
    spy.events.add "layoutSubviews"

  method layout(spy: LayoutSpyView) =
    spy.events.add "layout"

proc assignFrame(spy: FrameAssigningView, phase: FrameAssignmentPhase) =
  if spy.assignmentPhase != phase:
    return
  let target = spy.frameTarget.target
  if not target.isNil:
    spy.frameTarget.clear()
    target.frame = spy.requestedFrame

protocol FrameAssigningHooks of ViewLayoutProtocol:
  method updateConstraints(spy: FrameAssigningView) =
    spy.assignFrame(fapUpdateConstraints)

  method layoutSubviews(spy: FrameAssigningView) =
    spy.assignFrame(fapLayoutSubviews)

  method layout(spy: FrameAssigningView) =
    spy.assignFrame(fapLayout)

protocol LayoutInvalidatingHooks of ViewLayoutProtocol:
  method layout(spy: LayoutInvalidatingView) =
    inc spy.layoutCount
    if spy.invalidatesTarget:
      spy.invalidatesTarget = false
      spy.target.setNeedsLayout()

proc moveSibling(view: SiblingMovingView, root: View) =
  inc view.moves
  view.phasesDuringMove.add root.layoutPhase
  view.sibling.frame = rect(0, float32(view.moves), 10, 10)

protocol SiblingMovingHooks of ViewLayoutProtocol:
  method layout(view: SiblingMovingView) =
    let root = view.superview()
    if view.failsAfterLayout:
      performAfterLayout(
        proc() =
          raise newException(ValueError, "deferred failure")
      )
    if view.defersMove:
      performAfterLayout(
        proc() =
          view.moveSibling(root)
      )
    else:
      view.moveSibling(root)

proc newSiblingMovingView(sibling: View, defersMove: bool): SiblingMovingView =
  result = SiblingMovingView(sibling: sibling, defersMove: defersMove)
  initViewFields(result, rect(0, 0, 20, 20))
  result.identifier = "sibling-mover"
  discard result.withProtocol(SiblingMovingHooks)

protocol ReentrantLayoutHooks of ViewLayoutProtocol:
  method layoutSubviews(spy: ReentrantLayoutView) =
    spy.properties = {vpDraggable}
    spy.target.layoutSubtreeIfNeeded()
    spy.targetEventsDuringLayout = spy.target.events.len

protocol NonConvergingLayoutHooks of ViewLayoutProtocol:
  method layout(spy: NonConvergingLayoutView) =
    inc spy.layoutCount
    if spy.remainingInvalidations > 0:
      dec spy.remainingInvalidations
      spy.setNeedsLayout()
      spy.setNeedsLayout()

protocol NonConvergingConstraintHooks of ViewLayoutProtocol:
  method updateConstraints(spy: NonConvergingConstraintView) =
    inc spy.updateCount
    spy.setNeedsUpdateConstraints()

protocol ConstraintSpyHooks of ViewLayoutProtocol:
  method updateConstraints(spy: ConstraintSpyView) =
    constraintEvents.add spy.name & ".updateConstraints"
    if not spy.constraintTarget.isNil:
      let target = spy.constraintTarget
      spy.constraintTarget = nil
      target.setNeedsUpdateConstraints()

  method layoutSubviews(spy: ConstraintSpyView) =
    constraintEvents.add spy.name & ".layoutSubviews"

  method layout(spy: ConstraintSpyView) =
    constraintEvents.add spy.name & ".layout"

protocol ConstraintRemovingHooks of ViewLayoutProtocol:
  method updateConstraints(view: ConstraintRemovingView) =
    inc view.updateCount
    if not view.target.isNil:
      view.target.removeFromSuperview()
      view.target = nil

proc newMouseSpyView(frame: Rect): MouseSpyView =
  result = MouseSpyView()
  initViewFields(result, frame)
  discard result.withProtocol(MouseSpyEvents)

proc newLifecycleSpyView(frame: Rect): LifecycleSpyView =
  result = LifecycleSpyView()
  initViewFields(result, frame)
  result = result.withProto()
  discard result.withProtocol(LifecycleSpyViewEvents)
  result.observeProtocol(result, LifecycleSpyViewEvents)

proc newLayoutSpyView(frame: Rect): LayoutSpyView =
  result = LayoutSpyView()
  initViewFields(result, frame)
  discard result.withProtocol(LayoutSpyHooks)

proc newFrameAssigningView(phase = fapLayoutSubviews): FrameAssigningView =
  result = FrameAssigningView(assignmentPhase: phase)
  initViewFields(result, rect(0, 0, 200, 160))
  discard result.withProtocol(FrameAssigningHooks)

proc newLayoutInvalidatingView(
    frame: Rect, target: View, invalidatesTarget = true
): LayoutInvalidatingView =
  result = LayoutInvalidatingView(target: target, invalidatesTarget: invalidatesTarget)
  initViewFields(result, frame)
  discard result.withProtocol(LayoutInvalidatingHooks)

proc newReentrantLayoutView(frame: Rect, target: LayoutSpyView): ReentrantLayoutView =
  result = ReentrantLayoutView(target: target)
  initViewFields(result, frame)
  discard result.withProtocol(ReentrantLayoutHooks)

proc newNonConvergingLayoutView(frame: Rect): NonConvergingLayoutView =
  result = NonConvergingLayoutView(remainingInvalidations: high(int))
  initViewFields(result, frame)
  result.identifier = "nonconverging-layout-test"
  discard result.withProtocol(NonConvergingLayoutHooks)

proc newNonConvergingConstraintView(frame: Rect): NonConvergingConstraintView =
  result = NonConvergingConstraintView()
  initViewFields(result, frame)
  discard result.withProtocol(NonConvergingConstraintHooks)

proc newConstraintSpyView(
    name: string, frame: Rect, constraintTarget: View = nil
): ConstraintSpyView =
  result = ConstraintSpyView(name: name, constraintTarget: constraintTarget)
  initViewFields(result, frame)
  discard result.withProtocol(ConstraintSpyHooks)

proc newConstraintRemovingView(frame: Rect, target: View): ConstraintRemovingView =
  result = ConstraintRemovingView(target: target)
  initViewFields(result, frame)
  discard result.withProtocol(ConstraintRemovingHooks)

suite "nimkit views":
  test "replacing view properties preserves display and appearance state":
    let view = newView(frame = rect(0, 0, 100, 80))
    check view.properties == {vpCacheIntrinsicSize}
    check view.flipped
    check view.needsDisplay
    check view.usesThemedRootBackground

    view.properties = {vpDraggable}
    check view.properties == {vpDraggable}
    check view.flipped
    check view.needsDisplay
    check view.usesThemedRootBackground
    view.acknowledgeDisplayRevision(view.xDisplayRevision)
    view.refreshDisplayStateSubtree()
    check not view.needsDisplay

    view.flipped = false
    view.usesThemedRootBackground = false
    view.needsDisplay = false
    view.properties = {}
    check not view.flipped
    check not view.usesThemedRootBackground
    check not view.needsDisplay
    check view.properties == {}

    view.needsDisplay = true
    view.properties = {vpAccessibilityElement}
    view.refreshDisplayStateSubtree()
    check view.needsDisplay
    check view.properties == {vpAccessibilityElement}

  test "replacing view properties preserves pending layout flags":
    let view = newView(frame = rect(0, 0, 100, 80))
    view.setNeedsUpdateConstraints()
    view.applyLayoutFrame(rect(0, 0, 120, 100))
    check view.needsUpdateConstraints
    check view.needsLayout
    check vipNeedsLocalConstraintLayout in view.xPrivProps

    view.properties = {vpDraggable}
    check view.properties == {vpDraggable}
    check view.needsUpdateConstraints
    check view.needsLayout
    check vipNeedsLocalConstraintLayout in view.xPrivProps

    view.layoutSubtreeIfNeeded()
    check not view.needsUpdateConstraints
    check not view.needsLayout
    check vipNeedsLocalConstraintLayout notin view.xPrivProps
    check vipLayoutSubtreeInProgress notin view.xPrivProps

  test "replacing view properties preserves autoresizing behavior":
    let view = newView(frame = rect(0, 0, 100, 80))
    check view.autoresizingMaskConstraints
    view.properties = {vpDraggable}
    check view.autoresizingMaskConstraints
    view.autoresizingMaskConstraints = false
    view.properties = {}
    check not view.autoresizingMaskConstraints
    check not newView().autoresizingMaskConstraints

  test "layer surface window API is limited to Wayland platforms":
    when defined(linux) or defined(bsd):
      check declared(LayerSurfaceConfig)
      check declared(newLayerSurfaceWindow)
    else:
      check not declared(LayerSurfaceConfig)
      check not declared(newLayerSurfaceWindow)

  test "frame changes preserve bounds origin":
    let view = newView(frame = rect(0, 0, 100, 80))

    view.bounds = rect(20, 30, 100, 80)
    view.frame = rect(10, 15, 120, 90)
    check view.bounds == rect(20, 30, 120, 90)

    view.applyLayoutFrame(rect(12, 18, 130, 95))
    check view.bounds == rect(20, 30, 130, 95)

  test "subviews participate in hit testing from front to back":
    let root = newView(frame = rect(0, 0, 200, 160))
    let back = newView(frame = rect(20, 20, 80, 50))
    let front = newView(frame = rect(30, 25, 80, 50))
    root.addSubviews(autoNames(back, front))

    check root.hitTest(initPoint(35, 30)) == front
    check root.hitTest(initPoint(22, 22)) == back
    check root.hitTest(initPoint(199, 159)) == root
    check root.hitTest(initPoint(220, 159)).isNil

  test "hidden views do not hit test":
    let root = newView(frame = rect(0, 0, 200, 160))
    let child = newView(frame = rect(20, 20, 80, 50))
    root.addSubview(child)
    child.hidden = true

    check root.hitTest(initPoint(25, 25)) == root

  test "unclipped subviews can hit test outside parent bounds":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      parent = newView(frame = rect(20, 20, 40, 40))
      child = newView(frame = rect(50, 0, 40, 40))

    root.addSubview(parent)
    parent.addSubview(child)

    check root.hitTest(initPoint(85, 30)) == child

    parent.clipsToBounds = true
    check root.hitTest(initPoint(85, 30)) == root

  test "child invalidation propagates to parent":
    let root = newView(frame = rect(0, 0, 200, 160))
    let child = newView(frame = rect(20, 20, 80, 50))
    root.addSubview(child)
    root.needsDisplay = false
    child.needsDisplay = false

    child.background = color(1, 0, 0)

    check child.needsDisplay
    check root.needsDisplay

  test "hidden descendants do not request display until shown":
    let root = newView(frame = rect(0, 0, 200, 160))
    let container = newView(frame = rect(0, 0, 200, 160))
    let child = newView(frame = rect(20, 20, 80, 50))
    root.addSubview(container)
    container.addSubview(child)
    container.hidden = true
    root.finishDisplaySubtree()

    child.background = color(1, 0, 0)

    check child.needsDisplay
    check not root.needsDisplayInSubtree()
    container.hidden = false
    check root.needsDisplayInSubtree()

  test "appearance inherits from application window and view":
    let
      app = newApplication()
      window = newWindow("Appearance", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      child = newView(frame = rect(10, 10, 80, 40))

    root.addSubview(child)
    window.setContentView(root)
    app.addWindow(window)

    var appAppearance = initAppearance()
    let appFill = color(0.1, 0.2, 0.3, 1.0)
    appAppearance[srButton, StyleFill] = appFill
    app.setAppearance(appAppearance)

    let appStyle =
      child.effectiveAppearance().resolveButtonStyle(controlStyle(srButton))
    check appStyle.box.fill == appFill

    root.needsDisplay = false
    child.needsDisplay = false

    var windowAppearance = initAppearance()
    let windowFill = color(0.4, 0.5, 0.6, 1.0)
    windowAppearance[srButton, StyleFill] = windowFill
    window.setAppearance(windowAppearance)

    let inheritedStyle =
      child.effectiveAppearance().resolveButtonStyle(controlStyle(srButton))
    check inheritedStyle.box.fill == windowFill
    check root.needsDisplay
    check child.needsDisplay

    root.needsDisplay = false
    child.needsDisplay = false

    var rootAppearance = initAppearance()
    let rootFill = color(0.7, 0.2, 0.1, 1.0)
    rootAppearance[srButton, StyleFill] = rootFill
    root.appearance = rootAppearance

    let rootStyle =
      child.effectiveAppearance().resolveButtonStyle(controlStyle(srButton))
    check rootStyle.box.fill == rootFill
    check root.needsDisplay
    check child.needsDisplay

    root.clearAppearance()
    let clearedStyle =
      child.effectiveAppearance().resolveButtonStyle(controlStyle(srButton))
    check clearedStyle.box.fill == windowFill

  test "style identity is stored on views and invalidates display":
    let view = newView(frame = rect(0, 0, 100, 80))
    view.needsDisplay = false

    view.styleId = "primary"
    check view.styleId == "primary"
    check view.needsDisplay

    view.needsDisplay = false
    view.styleClasses = @["toolbar", "primary"]
    check view.styleClasses == @["toolbar", "primary"]
    check view.hasStyleClass("toolbar")
    check view.needsDisplay

    view.needsDisplay = false
    view.addStyleClass("danger")
    check view.styleClasses == @["toolbar", "primary", "danger"]
    check view.needsDisplay

    view.needsDisplay = false
    view.removeStyleClass("primary")
    check view.styleClasses == @["toolbar", "danger"]
    check not view.hasStyleClass("primary")
    check view.needsDisplay

  test "clipsToBounds defaults off and invalidates display":
    let view = newView(frame = rect(0, 0, 100, 80))

    check not view.clipsToBounds

    view.needsDisplay = false
    view.clipsToBounds = true
    check view.clipsToBounds
    check view.needsDisplay

    view.needsDisplay = false
    view.clipsToBounds = false
    check not view.clipsToBounds
    check view.needsDisplay

  test "view identity supports tag names identifiers and recursive lookup":
    let
      root = newView("root", frame = rect(0, 0, 200, 160))
      child = newView(frame = rect(20, 20, 80, 40))
      grandchild = newView("grandchild", frame = rect(5, 5, 30, 20))

    root.tag = 1
    child.tag = 2
    child.name = "child"
    grandchild.tag = 3
    root.addSubview(child)
    child.addSubview(grandchild)

    check root.tag == 1
    check root.identifier == "root"
    check root.name == "root"
    check child.identifier == "child"
    check child.name == "child"
    check root.viewWithTag(1) == root
    check root.viewWithTag(2) == child
    check root.viewWithTag(3) == grandchild
    check root.viewWithTag(99).isNil
    check root.viewWithIdentifier("root") == root
    check root.viewWithIdentifier("child") == child
    check root.viewNamed("grandchild") == grandchild
    check root.viewNamed("missing").isNil

  test "addSubviews assigns automatic child identifiers":
    let
      root = newView("root")
      title = newView()
      detail = newView()
      explicit = newView("explicit.name")

    root.addSubviews(autoNames(title, detail, explicit))
    root.addSubviews(autoNames(newView()))

    check title.identifier == "title"
    check title.name == "title"
    check detail.identifier == "detail"
    check explicit.identifier == "explicit.name"
    check root.viewNamed("title") == title
    check root.subviews[^1].identifier == ""

  test "addSubviews override replaces existing child identifiers":
    let
      root = newView("root")
      detail = newView("old.detail")

    root.addSubviews(autoNames(detail))
    check detail.identifier == "old.detail"
    check root.viewNamed("detail").isNil

    root.addSubviews({detail: "main.detail"}, override = true)

    check detail.identifier == "main.detail"
    check root.viewNamed("main.detail") == detail

  test "positioned subview insertion replacement and sorting preserve hierarchy state":
    let
      parent = newLifecycleSpyView(rect(0, 0, 200, 160))
      first = newLifecycleSpyView(rect(0, 0, 10, 10))
      second = newLifecycleSpyView(rect(0, 0, 10, 10))
      third = newLifecycleSpyView(rect(0, 0, 10, 10))
      replacement = newLifecycleSpyView(rect(0, 0, 10, 10))

    first.tag = 30
    second.tag = 10
    third.tag = 20
    replacement.tag = 15

    parent.addSubview(first)
    parent.insertSubview(second, 0)
    parent.addSubview(third, positioned = svpBelow, relativeTo = first)

    check sameViews(parent.subviews, second, third, first)
    check third.superview == parent
    check sameViews(parent.addedSubviews, first, second, third)

    check parent.replaceSubview(third, replacement)
    check third.superview.isNil
    check replacement.superview == parent
    check sameViews(parent.subviews, second, replacement, first)

    parent.sortSubviews(
      proc(a, b: View): int =
        cmp(a.tag, b.tag)
    )
    check sameViews(parent.subviews, second, replacement, first)

  test "layout lifecycle runs selector hooks before display cleanup":
    let
      root = newLayoutSpyView(rect(0, 0, 200, 160))
      child = newLayoutSpyView(rect(20, 30, 80, 40))

    root.addSubview(child)
    root.events.setLen(0)
    child.events.setLen(0)

    check root.needsLayout
    check child.needsLayout

    check root.prepareDisplaySubtree()
    check root.events == @["layoutSubviews", "layout"]
    check child.events == @["layoutSubviews", "layout"]
    check not root.needsLayout
    check not child.needsLayout

    root.frame = rect(0, 0, 220, 180)
    check root.needsLayout
    root.finishDisplaySubtree()
    check not root.needsDisplay

  test "equal frame assignments can claim and release container ownership":
    let
      root = newFrameAssigningView()
      child = newLabel("short")
    child.autoresizingMaskConstraints = false
    root.addSubview(child)
    root.layoutSubtreeIfNeeded()
    let assigned = child.frame

    root.frameTarget.target = View(child)
    root.requestedFrame = assigned
    root.setNeedsLayout()
    root.layoutSubtreeIfNeeded()

    child.stringValue = "a much longer label"
    root.layoutSubtreeIfNeeded()
    require child.frame == assigned
    let naturalWidth = child.resolvedIntrinsicContentSize().width
    require naturalWidth > assigned.size.width

    child.frame = assigned
    root.layoutSubtreeIfNeeded()
    check child.frame.size.width == naturalWidth

  test "frame assignments to descendants are output in both layout hooks":
    for phase in [fapLayoutSubviews, fapLayout]:
      let
        root = newFrameAssigningView(phase)
        parent = newView(frame = rect(0, 0, 100, 80))
        child = newLayoutSpyView(rect(0, 0, 40, 20))
      child.bounds = rect(5, 7, 40, 20)
      parent.addSubview(child)
      root.addSubview(parent)
      root.layoutSubtreeIfNeeded()
      root.finishDisplaySubtree()
      child.events.setLen(0)
      let generation = root.layoutInputGeneration()

      root.frameTarget.target = View(child)
      root.requestedFrame = rect(13, 17, 60, 25)
      root.setNeedsLayout()
      root.layoutSubtreeIfNeeded()

      check child.frame == root.requestedFrame
      check child.bounds == rect(5, 7, 60, 25)
      check child.events == @["layoutSubviews", "layout"]
      check child.needsDisplay
      check root.layoutInputGeneration() == generation
      check root.layoutFeedbackCycles() == 0
      root.finishDisplaySubtree()
      check not root.needsDisplayUpdateInSubtree()

      # The same property assignment outside the callback is an input edit.
      child.frame = rect(15, 19, 65, 30)
      check root.needsUpdateConstraints
      root.layoutSubtreeIfNeeded()
      check root.layoutInputGeneration() == generation + 1

  test "frame assignments to self ancestors and other views remain input edits":
    for relation in ["self", "ancestor", "sibling", "other root"]:
      let
        root = newView(frame = rect(0, 0, 300, 240))
        writer = newFrameAssigningView()
        sibling = newView(frame = rect(0, 180, 40, 20))
        otherRoot = newView(frame = rect(0, 0, 100, 80))
      root.addSubview(writer)
      root.addSubview(sibling)
      root.layoutSubtreeIfNeeded()
      otherRoot.layoutSubtreeIfNeeded()
      let target =
        case relation
        of "self":
          View(writer)
        of "ancestor":
          root
        of "sibling":
          sibling
        else:
          otherRoot
      let revision = target.xLayoutInputRevision
      writer.frameTarget.target = target
      writer.requestedFrame = rect(
        target.frame.origin,
        initSize(target.frame.size.width + 10.0'f32, target.frame.size.height),
      )
      writer.setNeedsLayout()
      root.layoutSubtreeIfNeeded()

      check target.xLayoutInputRevision > revision
      check target.needsUpdateConstraints
      if target != otherRoot:
        check root.layoutFeedbackCycles() == 1

  test "frame assignments during constraint updates remain input edits":
    let
      root = newFrameAssigningView(fapUpdateConstraints)
      child = newView(frame = rect(0, 0, 40, 20))
    root.addSubview(child)
    root.layoutSubtreeIfNeeded()
    let revision = child.xLayoutInputRevision
    root.frameTarget.target = child
    root.requestedFrame = rect(10, 15, 60, 25)
    root.setNeedsUpdateConstraints()
    root.layoutSubtreeIfNeeded()

    check child.xLayoutInputRevision > revision
    check child.frame == root.requestedFrame

  test "blocked layout consistently suppresses descendant callbacks":
    let
      root = newLayoutSpyView(rect(0, 0, 200, 160))
      child = newLayoutSpyView(rect(20, 30, 80, 40))
    root.addSubview(child)
    root.events.setLen(0)
    child.events.setLen(0)
    root.finishDisplaySubtree()
    root.xLayoutSolveLimits = LayoutSolveLimits(maxViews: 1)

    root.layoutSubtreeIfNeeded()

    check root.xLastLayoutSolveDiagnostic.failed
    check root.events.len == 0
    check child.events.len == 0
    check root.needsLayout
    check child.needsLayout
    check not root.needsDisplayUpdateInSubtree()

    root.layoutSubtreeIfNeeded()

    check root.events.len == 0
    check child.events.len == 0

    root.xLayoutSolveLimits = defaultLayoutSolveLimits()
    check root.needsDisplayUpdateInSubtree()
    root.layoutSubtreeIfNeeded()

    check not root.xLastLayoutSolveDiagnostic.failed
    check root.events == @["layoutSubviews", "layout"]
    check child.events == @["layoutSubviews", "layout"]
    check not root.needsLayout
    check not child.needsLayout

  test "descendant constraint updates retry a blocked ancestor":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      extra = newView(frame = rect(0, 0, 20, 20))
      updater = newConstraintRemovingView(rect(20, 30, 80, 40), nil)
    updater.addSubview(extra)
    root.addSubview(updater)
    root.xLayoutSolveLimits = LayoutSolveLimits(maxViews: 2)

    root.layoutSubtreeIfNeeded()

    check root.xLastLayoutSolveDiagnostic.failed
    check extra.superview == updater

    updater.target = extra
    updater.updateCount = 0
    updater.setNeedsUpdateConstraints()
    root.layoutSubtreeIfNeeded()

    check updater.updateCount == 1
    check extra.superview.isNil
    check not root.xLastLayoutSolveDiagnostic.failed

  test "layout subtree defers invalidations of an already visited view":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      target = newLayoutSpyView(rect(0, 0, 80, 40))
      invalidator = newLayoutInvalidatingView(rect(0, 50, 80, 40), target)

    root.addSubview(target)
    root.addSubview(invalidator)
    target.events.setLen(0)

    root.layoutSubtreeIfNeeded()

    check target.events == @["layoutSubviews", "layout"]
    check invalidator.layoutCount == 1
    check target.needsLayout

    root.layoutSubtreeIfNeeded()

    check target.events == @["layoutSubviews", "layout", "layoutSubviews", "layout"]
    check invalidator.layoutCount == 1
    check not root.needsLayout
    check not target.needsLayout
    check not invalidator.needsLayout

  test "layout invalidation of an unvisited descendant joins the transaction":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      target = newLayoutSpyView(rect(0, 50, 80, 40))
      invalidator =
        newLayoutInvalidatingView(rect(0, 0, 80, 40), target, invalidatesTarget = false)

    root.addSubview(invalidator)
    root.addSubview(target)
    root.layoutSubtreeIfNeeded()
    target.events.setLen(0)
    invalidator.invalidatesTarget = true
    invalidator.setNeedsLayout()

    root.layoutSubtreeIfNeeded()

    check invalidator.layoutCount == 2
    check target.events == @["layoutSubviews", "layout"]
    check not target.needsLayout
    check root.layoutPhase() == ltpIdle

  test "nested subtree layout waits for the active ancestor layout pass":
    let
      target = newLayoutSpyView(rect(0, 0, 80, 40))
      root = newReentrantLayoutView(rect(0, 0, 200, 160), target)

    root.addSubview(target)
    target.events.setLen(0)
    root.layoutSubtreeIfNeeded()

    check root.targetEventsDuringLayout == 0
    check root.properties == {vpDraggable}
    check target.events == @["layoutSubviews", "layout"]
    check not root.needsLayout
    check not target.needsLayout

  test "self invalidation queues one callback for the next transaction":
    let view = newNonConvergingLayoutView(rect(0, 0, 200, 160))

    view.layoutSubtreeIfNeeded()

    check view.layoutCount == 1
    check view.needsLayout

    view.layoutSubtreeIfNeeded()

    check view.layoutCount == 2
    check view.needsLayout

    view.layoutSubtreeIfNeeded()

    check view.layoutCount == 3
    check view.needsLayout
    check view.layoutFeedbackCycles() == 3
    check view.layoutGeneration() > 0
    check view.layoutPhase() == ltpIdle
    let diagnostic = view.lastLayoutInvalidation()
    check diagnostic.generation == view.layoutGeneration()
    check diagnostic.invalidatingView == "nonconverging-layout-test"
    check diagnostic.targetView == "nonconverging-layout-test"
    check diagnostic.phase == ltpLayingOut
    check diagnostic.reason == lirExplicit

  test "feedback diagnostics name the view whose frame layout changed":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      sibling = newView(frame = rect(0, 0, 10, 10))
      mover = newSiblingMovingView(sibling, defersMove = false)
    sibling.identifier = "moved-sibling"
    root.addSubview(mover)
    root.addSubview(sibling)

    root.layoutSubtreeIfNeeded()

    check root.layoutFeedbackCycles() == 1
    let diagnostic = root.lastLayoutInvalidation()
    check diagnostic.invalidatingView == "sibling-mover"
    check diagnostic.targetView == "moved-sibling"
    check diagnostic.reason == lirFrame

  test "work deferred from layout runs after the transaction":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      sibling = newView(frame = rect(0, 0, 10, 10))
      mover = newSiblingMovingView(sibling, defersMove = true)
    root.addSubview(mover)
    root.addSubview(sibling)

    root.layoutSubtreeIfNeeded()

    check mover.moves == 1
    check mover.phasesDuringMove == @[ltpIdle]
    check sibling.frame == rect(0, 1, 10, 10)
    check root.layoutFeedbackCycles() == 0

  test "a deferred error propagates after the remaining layout work runs":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      sibling = newView(frame = rect(0, 0, 10, 10))
      mover = newSiblingMovingView(sibling, defersMove = true)
    mover.failsAfterLayout = true
    root.addSubview(mover)
    root.addSubview(sibling)

    expect ValueError:
      root.layoutSubtreeIfNeeded()

    check mover.phasesDuringMove == @[ltpIdle]
    check sibling.frame == rect(0, 1, 10, 10)

  test "repeated self invalidation stops scheduling layout":
    let view = newNonConvergingLayoutView(rect(0, 0, 200, 160))
    let limits = LayoutFeedbackLimits()
    var allocated: View
    new allocated

    check limits.warningCycles == 3
    check limits.maxCycles == 16
    check allocated.xLayoutFeedbackLimits == limits
    check view.xLayoutFeedbackLimits == limits
    check newView().xLayoutFeedbackLimits == limits

    for attempt in 0 ..< 64:
      view.layoutSubtreeIfNeeded()
      view.finishDisplaySubtree()

    check view.layoutCount == 16
    check view.layoutFeedbackCycles() == 16
    check view.layoutFeedbackBlocked()
    check view.needsLayout
    check not view.needsDisplayUpdateInSubtree()
    let diagnostic = view.lastLayoutInvalidation()
    check diagnostic.generation == view.layoutGeneration()
    check diagnostic.invalidatingView == "nonconverging-layout-test"
    check diagnostic.targetView == "nonconverging-layout-test"

    view.needsDisplay = true
    check view.needsDisplayUpdateInSubtree()
    discard view.prepareDisplaySubtree()
    check view.layoutCount == 16
    view.finishDisplaySubtree()
    check not view.needsDisplayUpdateInSubtree()

  test "external layout input retries a stopped root":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      child = newNonConvergingLayoutView(rect(0, 0, 80, 40))
    root.xLayoutFeedbackLimits = LayoutFeedbackLimits(warningCycles: 1, maxCycles: 4)
    root.addSubview(child)

    for attempt in 0 ..< 10:
      root.layoutSubtreeIfNeeded()
      root.finishDisplaySubtree()

    child.layoutSubtreeIfNeeded()

    check root.layoutFeedbackBlocked()
    check child.layoutCount == 4
    check child.needsLayout
    check not root.needsDisplayUpdateInSubtree()
    check not child.needsDisplayUpdateInSubtree()

    child.remainingInvalidations = 0
    child.invalidateIntrinsicContentSize()

    check not root.layoutFeedbackBlocked()
    check root.layoutFeedbackCycles() == 0
    check root.needsDisplayUpdateInSubtree()
    root.layoutSubtreeIfNeeded()

    check child.layoutCount == 5
    check not child.needsLayout
    check root.layoutFeedbackCycles() == 0
    check root.lastLayoutInvalidation() == LayoutInvalidationDiagnostic()

  test "feedback hard limits can be raised or disabled":
    let view = newNonConvergingLayoutView(rect(0, 0, 200, 160))
    view.xLayoutFeedbackLimits = LayoutFeedbackLimits(maxCycles: 2)
    check view.xLayoutFeedbackLimits.warningCycles == 3

    for attempt in 0 ..< 8:
      view.layoutSubtreeIfNeeded()
    check view.layoutCount == 2
    check view.layoutFeedbackBlocked()

    view.xLayoutFeedbackLimits.maxCycles = 4
    check not view.layoutFeedbackBlocked()
    for attempt in 0 ..< 8:
      view.layoutSubtreeIfNeeded()
    check view.layoutCount == 4
    check view.layoutFeedbackBlocked()

    view.xLayoutFeedbackLimits.maxCycles = 0
    view.layoutSubtreeIfNeeded()
    view.layoutSubtreeIfNeeded()
    check view.layoutCount == 6
    check not view.layoutFeedbackBlocked()

    view.remainingInvalidations = 0
    view.setNeedsLayout()
    view.layoutSubtreeIfNeeded()
    check view.layoutCount == 7
    check view.layoutFeedbackCycles() == 0

  test "ordinary follow-up layout settles before the hard limit":
    let view = newNonConvergingLayoutView(rect(0, 0, 200, 160))
    view.remainingInvalidations = 5

    for attempt in 0 ..< 20:
      view.layoutSubtreeIfNeeded()
      view.finishDisplaySubtree()

    check view.layoutCount == 6
    check not view.layoutFeedbackBlocked()
    check view.layoutFeedbackCycles() == 0
    check not view.needsDisplayUpdateInSubtree()

  test "separate external changes start fresh layout feedback sequences":
    let view = newNonConvergingLayoutView(rect(0, 0, 200, 160))

    for update in 0 ..< 32:
      view.setNeedsLayout()
      view.layoutSubtreeIfNeeded()
      check view.layoutFeedbackCycles() == 1
      check not view.layoutFeedbackBlocked()

    check view.layoutCount == 32

  test "repeated constraint updates also stop scheduling layout":
    let view = newNonConvergingConstraintView(rect(0, 0, 200, 160))
    view.xLayoutFeedbackLimits = LayoutFeedbackLimits(maxCycles: 4)
    view.setNeedsUpdateConstraints()

    for attempt in 0 ..< 16:
      view.layoutSubtreeIfNeeded()
      view.finishDisplaySubtree()

    check view.updateCount == 4
    check view.needsUpdateConstraints
    check view.layoutFeedbackBlocked()
    check not view.needsDisplayUpdateInSubtree()
    check view.lastLayoutInvalidation().phase == ltpUpdatingConstraints

  test "layout subtree settles recursive constraint invalidations":
    let
      child = newConstraintSpyView("child", rect(0, 0, 80, 40))
      root =
        newConstraintSpyView("root", rect(0, 0, 200, 160), constraintTarget = child)

    root.addSubview(child)
    constraintEvents.setLen(0)

    root.layoutSubtreeIfNeeded()

    var childConstraintUpdates = 0
    for event in constraintEvents:
      if event == "child.updateConstraints":
        inc childConstraintUpdates
    check childConstraintUpdates == 1
    check child.needsUpdateConstraints

    root.layoutSubtreeIfNeeded()

    childConstraintUpdates = 0
    for event in constraintEvents:
      if event == "child.updateConstraints":
        inc childConstraintUpdates
    check childConstraintUpdates == 2
    check not root.needsUpdateConstraints
    check not child.needsUpdateConstraints

  test "display update predicate includes display layout and constraints":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      child = newView(frame = rect(20, 20, 80, 40))

    root.addSubview(child)
    discard root.prepareDisplaySubtree()
    root.finishDisplaySubtree()
    check not root.needsDisplayUpdateInSubtree()

    child.needsDisplay = true
    check root.needsDisplayUpdateInSubtree()
    root.finishDisplaySubtree()
    check not root.needsDisplayUpdateInSubtree()

    child.setNeedsLayout()
    check root.needsDisplayUpdateInSubtree()
    child.layoutSubtreeIfNeeded()
    check not root.needsDisplayUpdateInSubtree()

    child.setNeedsUpdateConstraints()
    check root.needsDisplayUpdateInSubtree()
    child.updateConstraintsForSubtreeIfNeeded()
    check not root.needsDisplayUpdateInSubtree()

  test "constraint update lifecycle runs before layout":
    let
      root = newConstraintSpyView("root", rect(0, 0, 200, 160))
      child = newConstraintSpyView("child", rect(20, 30, 80, 40))

    root.addSubview(child)
    root.needsLayout = false
    child.needsLayout = false
    constraintEvents.setLen(0)

    root.setNeedsUpdateConstraints()
    child.setNeedsUpdateConstraints()
    check root.needsUpdateConstraints
    check child.needsUpdateConstraints

    root.updateConstraintsForSubtreeIfNeeded()

    check constraintEvents == @["child.updateConstraints", "root.updateConstraints"]
    check not root.needsUpdateConstraints
    check not child.needsUpdateConstraints
    check not root.needsLayout
    check not child.needsLayout

    constraintEvents.setLen(0)
    root.needsLayout = true
    child.needsLayout = true
    root.setNeedsUpdateConstraints()
    child.setNeedsUpdateConstraints()

    root.layoutSubtreeIfNeeded()

    check constraintEvents ==
      @[
        "child.updateConstraints", "root.updateConstraints", "root.layoutSubviews",
        "root.layout", "child.layoutSubviews", "child.layout",
      ]
    check not root.needsUpdateConstraints
    check not child.needsUpdateConstraints
    check not root.needsLayout
    check not child.needsLayout

  test "setNeedsUpdateConstraints ignores false like AppKit":
    let view = newView(frame = rect(0, 0, 100, 80))

    check not view.needsUpdateConstraints
    view.setNeedsUpdateConstraints(false)
    check not view.needsUpdateConstraints
    view.setNeedsUpdateConstraints()
    view.setNeedsUpdateConstraints(false)
    check view.needsUpdateConstraints

  test "nested clips respect fractional scroll offsets and reversed vertical axes":
    let
      root = newView(frame = rect(40, 20, 100, 80))
      viewport = newView(frame = rect(15, 20, 100, 90))
      document = newView(frame = rect(0, 0, 150, 300))
    root.addSubview(viewport)
    viewport.addSubview(document)
    root.clipsToBounds = true
    viewport.clipsToBounds = true
    viewport.bounds = rect(4, 12.5, 100, 90)
    viewport.flipped = false
    check document.visibleRect == rect(4, 42.5, 85, 60)
    document.flipped = false
    check document.visibleRect == rect(4, 197.5, 85, 60)

  test "setNeedsDisplayInRect clips and unions dirty rects":
    let view = newView(frame = rect(0, 0, 100, 80))
    view.needsDisplay = false

    view.setNeedsDisplayInRect(rect(10, 10, 20, 20))
    check view.needsDisplay
    check view.invalidRects == @[rect(10, 10, 20, 20)]
    check view.invalidRect == rect(10, 10, 20, 20)

    view.setNeedsDisplayInRect(rect(25, 25, 50, 30))
    check view.invalidRects == @[rect(10, 10, 65, 45)]
    check view.invalidRect == rect(10, 10, 65, 45)

    view.setNeedsDisplayInRect(rect(-10, -10, 20, 20))
    check view.invalidRects == @[rect(0, 0, 75, 55)]

  test "visibleRect only clips through clipping ancestors":
    let
      root = newView(frame = rect(0, 0, 100, 80))
      child = newView(frame = rect(80, 60, 50, 40))
      grandchild = newView(frame = rect(10, 10, 30, 30))

    root.addSubview(child)
    child.addSubview(grandchild)

    check root.visibleRect == rect(0, 0, 100, 80)
    check child.visibleRect == rect(0, 0, 50, 40)
    check grandchild.visibleRect == rect(0, 0, 30, 30)

    root.clipsToBounds = true
    check child.visibleRect == rect(0, 0, 20, 20)
    check grandchild.visibleRect == rect(0, 0, 10, 10)

    root.hidden = true
    check root.visibleRect.isEmpty
    check child.visibleRect.isEmpty
    check grandchild.visibleRect.isEmpty

  test "setNeedsDisplayInRect clips to effective visibleRect":
    let
      root = newView(frame = rect(0, 0, 100, 80))
      child = newView(frame = rect(80, 60, 50, 40))

    root.addSubview(child)
    root.needsDisplay = false
    child.needsDisplay = false

    child.setNeedsDisplayInRect(rect(0, 0, 50, 40))

    # The child overflows a root that does not clip, so all of it is visible.
    check child.invalidRects == @[rect(0, 0, 50, 40)]
    check root.invalidRects == @[rect(80, 60, 50, 40)]

    root.clipsToBounds = true
    root.needsDisplay = false
    child.needsDisplay = false

    child.setNeedsDisplayInRect(rect(0, 0, 50, 40))

    check child.invalidRects == @[rect(0, 0, 20, 20)]
    check root.invalidRects == @[rect(80, 60, 20, 20)]

  test "overflowing descendants invalidate every non-clipping ancestor":
    # Cascading submenus nest each list outside its parent list's bounds.
    let
      root = newView(frame = rect(0, 0, 400, 300))
      list = newView(frame = rect(10, 10, 100, 50))
      submenu = newView(frame = rect(99, 20, 100, 80))
      nested = newView(frame = rect(99, 30, 120, 100))

    root.addSubview(list)
    list.addSubview(submenu)
    submenu.addSubview(nested)
    for view in [root, list, submenu, nested]:
      view.needsDisplay = false

    nested.needsDisplay = true

    check submenu.invalidRects == @[rect(99, 30, 120, 100)]
    check list.invalidRects == @[rect(198, 50, 120, 100)]
    check root.invalidRects == @[rect(208, 60, 120, 100)]

  test "child invalid rect propagates to parent coordinates":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      child = newView(frame = rect(20, 30, 80, 50))

    root.addSubview(child)
    root.needsDisplay = false
    child.needsDisplay = false

    child.setNeedsDisplayInRect(rect(5, 6, 10, 11))

    check child.invalidRects == @[rect(5, 6, 10, 11)]
    check root.invalidRects == @[rect(25, 36, 10, 11)]

  test "whole-view invalidation propagates as child frame":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      child = newView(frame = rect(20, 30, 80, 50))

    root.addSubview(child)
    root.needsDisplay = false
    child.needsDisplay = false

    child.needsDisplay = true

    check child.invalidRects == @[rect(0, 0, 80, 50)]
    check root.invalidRects == @[rect(20, 30, 80, 50)]

  test "coordinate conversion covers hierarchy, siblings, and rectangles":
    let
      root = newView(frame = rect(0, 0, 300, 240))
      child = newView(frame = rect(20, 30, 100, 80))
      sibling = newView(frame = rect(150, 40, 70, 60))
      grandchild = newView(frame = rect(5, 7, 30, 20))

    root.addSubview(child)
    root.addSubview(sibling)
    child.addSubview(grandchild)

    check root.pointFromView(initPoint(3, 4), child) == initPoint(23, 34)
    check child.pointToView(initPoint(3, 4), root) == initPoint(23, 34)
    check child.pointFromView(initPoint(23, 34), root) == initPoint(3, 4)
    check sibling.pointFromView(initPoint(3, 4), child) == initPoint(-127, -6)
    check grandchild.pointToView(initPoint(1, 2), root) == initPoint(26, 39)

    check root.rectFromView(rect(1, 2, 10, 11), child) == rect(21, 32, 10, 11)
    check child.rectFromView(rect(21, 32, 10, 11), root) == rect(1, 2, 10, 11)

  test "coordinate conversion honors non-zero bounds origins":
    let
      root = newView(frame = rect(0, 0, 300, 240))
      child = newView(frame = rect(30, 40, 100, 80))

    root.bounds = rect(10, 20, 300, 240)
    child.bounds = rect(5, 6, 100, 80)
    root.addSubview(child)

    check child.pointFromView(initPoint(30, 40), root) == initPoint(5, 6)
    check root.pointFromView(initPoint(5, 6), child) == initPoint(30, 40)
    check child.pointToWindow(initPoint(5, 6)) == initPoint(20, 20)
    check child.pointFromWindow(initPoint(20, 20)) == initPoint(5, 6)

  test "coordinate conversion supports unflipped y-up local coordinates":
    let
      root = newView(frame = rect(0, 0, 300, 240))
      child = newView(frame = rect(10, 20, 100, 80))

    root.addSubview(child)

    check child.flipped
    check child.pointToWindow(initPoint(0, 0)) == initPoint(10, 20)

    child.flipped = false

    check not child.flipped
    check child.pointToWindow(initPoint(0, 0)) == initPoint(10, 100)
    check child.pointFromWindow(initPoint(10, 100)) == initPoint(0, 0)
    check child.rectToWindow(rect(0, 0, 10, 10)) == rect(10, 90, 10, 10)
    check child.rectFromWindow(rect(10, 90, 10, 10)) == rect(0, 0, 10, 10)

  test "coordinate conversion updates after reparenting":
    let
      firstRoot = newView(frame = rect(0, 0, 200, 160))
      secondRoot = newView(frame = rect(10, 15, 200, 160))
      child = newView(frame = rect(20, 30, 80, 40))

    firstRoot.addSubview(child)
    check child.pointToWindow(initPoint(0, 0)) == initPoint(20, 30)

    secondRoot.addSubview(child)
    check child.superview == secondRoot
    check child.pointToWindow(initPoint(0, 0)) == initPoint(30, 45)

  test "add and remove subview route selector-backed lifecycle hooks":
    let
      parent = newLifecycleSpyView(rect(0, 0, 200, 160))
      child = newLifecycleSpyView(rect(20, 30, 80, 40))

    parent.addSubview(child)

    check child.superview == parent
    check nimkitResponders.nextResponder(Responder(child)) == Responder(parent)
    check sameViews(parent.addedSubviews, child)
    check sameViews(child.superviews, parent)
    check child.events == @["willSuperview", "didSuperview"]
    check parent.events == @["didAddSubview"]

    child.removeFromSuperview()

    check child.superview.isNil
    check nimkitResponders.nextResponder(Responder(child)).isNil
    check sameViews(parent.removedSubviews, child)
    check child.superviews.len == 2
    check child.superviews[1].isNil
    check child.events ==
      @["willSuperview", "didSuperview", "willSuperview", "didSuperview"]
    check parent.events == @["didAddSubview", "willRemoveSubview"]

  test "superview back links do not retain destroyed parents":
    let child = newView(frame = rect(20, 30, 80, 40))

    block:
      let parent = newView(frame = rect(0, 0, 200, 160))
      parent.addSubview(child)

      check child.superview == parent
      check nimkitResponders.nextResponder(Responder(child)) == Responder(parent)

    check child.superview.isNil
    check nimkitResponders.nextResponder(Responder(child)).isNil

  test "content view changes route window lifecycle through descendants":
    let
      window = newWindow("Lifecycle", frame = rect(0, 0, 240, 160))
      root = newLifecycleSpyView(rect(0, 0, 240, 160))
      child = newLifecycleSpyView(rect(20, 30, 80, 40))
      replacement = newLifecycleSpyView(rect(0, 0, 240, 160))

    root.addSubview(child)
    root.events.setLen(0)
    child.events.setLen(0)

    window.setContentView(root)

    check window.contentView == root
    check root.window == Responder(window)
    check child.window == Responder(window)
    check nimkitResponders.nextResponder(Responder(root)) == Responder(window)
    check nimkitResponders.nextResponder(Responder(child)) == Responder(root)
    check root.windows == @[Responder(window)]
    check child.windows == @[Responder(window)]
    check root.events == @["willWindow", "didWindow"]
    check child.events == @["willWindow", "didWindow"]

    window.setContentView(replacement)

    check window.contentView == replacement
    check root.window.isNil
    check child.window.isNil
    check nimkitResponders.nextResponder(Responder(root)).isNil
    check root.windows.len == 2
    check root.windows[1].isNil
    check child.windows.len == 2
    check child.windows[1].isNil
    check replacement.window == Responder(window)
    check nimkitResponders.nextResponder(Responder(replacement)) == Responder(window)

  test "window back links do not retain destroyed windows":
    let content = newView(frame = rect(0, 0, 240, 160))

    block:
      let window = newWindow("Back link", frame = rect(0, 0, 240, 160))
      window.setAutorecalculatesKeyViewLoop(false)
      window.setContentView(content)

      check content.window == Responder(window)
      check nimkitResponders.nextResponder(Responder(content)) == Responder(window)

    check content.window.isNil
    check nimkitResponders.nextResponder(Responder(content)).isNil

  test "content view replacement clears first responder from removed subtree":
    let
      window = newWindow("First responder cleanup", frame = rect(0, 0, 240, 160))
      root = newView(frame = rect(0, 0, 240, 160))
      button = newButton("Action", frame = rect(20, 30, 80, 30))

    root.addSubview(button)
    window.setContentView(root)

    check window.makeFirstResponder(button)
    check window.firstResponder == button

    window.setContentView(newView(frame = rect(0, 0, 240, 160)))

    check window.firstResponder.isNil

  test "window coordinate helpers convert through content view frames and bounds":
    let content = newView(frame = rect(10, 15, 240, 180))
    content.bounds = rect(5, 7, 240, 180)

    check content.pointToWindow(initPoint(5, 7)) == initPoint(10, 15)
    check content.pointFromWindow(initPoint(10, 15)) == initPoint(5, 7)
    check content.rectToWindow(rect(5, 7, 20, 30)) == rect(10, 15, 20, 30)
    check content.rectFromWindow(rect(10, 15, 20, 30)) == rect(5, 7, 20, 30)

  test "hit testing and mouse dispatch use conversion helpers":
    let
      root = newView(frame = rect(0, 0, 200, 160))
      child = newMouseSpyView(rect(30, 40, 80, 50))

    root.bounds = rect(10, 20, 200, 160)
    child.bounds = rect(5, 6, 80, 50)
    root.addSubview(child)

    spyMouseDownPoint = initPoint(0, 0)
    spyMouseUpPoint = initPoint(0, 0)
    spyMouseDownCount = 0
    spyMouseUpCount = 0

    check root.hitTest(initPoint(30, 40)) == child
    check root.clickAt(initPoint(30, 40))
    check spyMouseDownPoint == initPoint(5, 6)
    check spyMouseUpPoint == initPoint(5, 6)
    check spyMouseDownCount == 1
    check spyMouseUpCount == 1

  test "focus alpha and shadow attributes invalidate display":
    let view = newView(frame = rect(0, 0, 100, 80))
    let shadow = dropShadow(color(0, 0, 0, 0.25), 0, 2, 6, 0)

    check view.focusRingType == frtDefault
    check view.alphaValue == 1.0'f32

    view.needsDisplay = false
    view.focusRingType = frtExterior
    check view.focusRingType == frtExterior
    check view.needsDisplay

    view.needsDisplay = false
    view.alphaValue = 0.5
    check view.alphaValue == 0.5'f32
    check view.needsDisplay

    view.needsDisplay = false
    view.alphaValue = 2.0
    check view.alphaValue == 1.0'f32
    check view.needsDisplay

    view.needsDisplay = false
    view.shadow = @[shadow]
    check view.shadow == @[shadow]
    check view.needsDisplay

  test "tracking cursor tooltip and drag metadata are stored explicitly":
    let view = newView(frame = rect(0, 0, 100, 80))
    let area = ViewTrackingArea(
      rect: rect(0, 0, 30, 20),
      options: {vtoMouseEnteredAndExited, vtoMouseMoved},
      tag: 42,
      owner: Responder(view),
    )

    view.toolTip = "Details"
    check view.toolTip == "Details"

    view.addCursorRect(rect(0, 0, 10, 10), "pointingHand")
    check view.cursorRects ==
      @[ViewCursorRect(rect: rect(0, 0, 10, 10), cursor: "pointingHand")]
    view.discardCursorRects()
    check view.cursorRects.len == 0

    view.addTrackingArea(area)
    check view.trackingAreas == @[area]
    check view.removeTrackingArea(42)
    check view.trackingAreas.len == 0

    view.registerForDraggedTypes(["public.text", "public.file-url"])
    check view.registeredDraggedTypes == @["public.text", "public.file-url"]
    view.unregisterDraggedTypes()
    check view.registeredDraggedTypes.len == 0

    check not view.autoscroll(MouseEvent(location: initPoint(0, 0)))
