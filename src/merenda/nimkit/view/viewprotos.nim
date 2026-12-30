import std/algorithm
from sigils/hom import findFirst, get

import ../../foundation/backrefs
import ../app/animations
import ../core/selectors
import ../themes
import ../drawing/drawing
import ../core/types
import ./viewgeometry
import ./viewbase
import sigils/core

proc propagateNeedsDisplayInRect(view: View, rect: Rect)

iterator keyViewChain(view: View, link: Selector[EmptyArgs, View]): View =
  var candidate = view.send(link, ())
  for _ in 0 ..< 4096:
    if candidate.isNil:
      break
    yield candidate
    if candidate == view:
      break
    candidate = candidate.send(link, ())

proc validKeyView(
    view: View, link: Selector[EmptyArgs, View], eligibility: Selector[EmptyArgs, bool]
): View =
  let isValid = proc(candidate: View): bool =
    candidate.send(eligibility, ())
  view.keyViewChain(link).findFirst(isValid).get(nil)

proc updateUncachedIntrinsicCount(view: View, count: uint32, added: bool) =
  if count == 0:
    return
  var current = view
  while not current.isNil:
    if added:
      current.xIntrinsicMeasurement.uncachedSubtree += count
    else:
      current.xIntrinsicMeasurement.uncachedSubtree -= count
    let parent = current.superviewBacklink()
    if not parent.isNil and parent.xSubviews.find(current) < 0:
      break
    current = parent

proc isContainerLayoutFrame(view: View): bool =
  let transaction = activeLayoutTransaction
  if transaction.isNil or transaction.phase != ltpLayingOut or
      transaction.currentView.isNil:
    return
  # Only descendants belong to this callback's layout output. Moving self,
  # an ancestor, or a sibling still changes the inputs of another layout.
  var parent = view.superviewBacklink()
  while not parent.isNil:
    if parent == transaction.currentView:
      return true
    parent = parent.superviewBacklink()

protocol ViewProtocol {.setterStyle: nim.} from View:
  property tag -> int
  property identifier -> string
  property properties -> set[ViewProperty]
  property frame -> Rect
  property bounds -> Rect
  property needsDisplay -> bool
  property backgroundColor -> Color
  property hidden -> bool
  property flipped -> bool
  property focusRingType -> FocusRingType
  property alphaValue -> float32
  property shadow -> seq[BoxShadow]
  property toolTip -> string
  property styleId -> string
  property styleClasses -> seq[string]
  property usesThemedRootBackground -> bool
  property clipsToBounds -> bool
  property nextKeyView -> View
  property previousKeyView -> View

  method tag(self: View): int =
    self.xTag

  method `tag=`(self: View, tag: int) =
    self.xTag = tag

  method identifier(self: View): string =
    self.xIdentifier

  method `identifier=`(self: View, identifier: string) =
    self.xIdentifier = identifier

  method properties(self: View): set[ViewProperty] =
    ## Optional view behaviors. Set via `properties=` to retain the protocol hook.
    self.xProps

  method `properties=`(self: View, properties: set[ViewProperty]) =
    let cacheChanged =
      (vpCacheIntrinsicSize in self.xProps) != (vpCacheIntrinsicSize in properties)
    when defined(merendaPersistentLayout):
      let persistenceChanged =
        (vpPersistentLayout in self.xProps) != (vpPersistentLayout in properties)
    if cacheChanged:
      when defined(merendaProfile):
        if self.xIntrinsicMeasurement.valid:
          self.xIntrinsicMeasurement.profileInvalidation = "cacheOptionChanged"
      self.xIntrinsicMeasurement.valid = false
      inc self.xIntrinsicMeasurement.revision
    self.xProps = properties
    if cacheChanged:
      self.updateUncachedIntrinsicCount(1, vpCacheIntrinsicSize notin properties)
      var current = self
      var ancestor = current.superviewBacklink()
      while not ancestor.isNil and ancestor.xSubviews.find(current) >= 0:
        when defined(merendaProfile):
          if ancestor.xIntrinsicMeasurement.valid:
            ancestor.xIntrinsicMeasurement.profileInvalidation = "cacheOptionChanged"
        ancestor.xIntrinsicMeasurement.valid = false
        inc ancestor.xIntrinsicMeasurement.revision
        current = ancestor
        ancestor = current.superviewBacklink()
    when defined(merendaPersistentLayout):
      if persistenceChanged:
        self.xPersistentLayout = default(PersistentLayoutCache)
        self.invalidateLayoutItemGeometry(lirExplicit)

  method frame(self: View): Rect =
    self.xFrame

  method `frame=`(self: View, frame: Rect) =
    let nextFrame = self.resolvedFrame(frame)
    if frame.hasAutoMetric:
      self.autoresizingMaskConstraints = false
    let containerOutput = self.isContainerLayoutFrame()
    if self.xFrame == nextFrame:
      if containerOutput:
        self.setFrameFromLayout(nextFrame)
      else:
        self.releaseContainerFrame()
      return
    discard
      recordPropertyAnimation(DynamicAgent(self), `frame=`(), self.xFrame, nextFrame)
    if containerOutput:
      self.setFrameFromLayout(nextFrame)
      return
    self.xFrame = nextFrame
    self.xBounds = rect(self.xBounds.origin, nextFrame.size)
    self.invalidateLayoutItemGeometry(lirFrame)
    self.refreshAutoresizingReference()
    emit self.geometryDidChange()
    self.needsDisplay = true

  method bounds(self: View): Rect =
    self.xBounds

  method `bounds=`(self: View, bounds: Rect) =
    if self.xBounds == bounds:
      return
    let previousBounds = self.xBounds
    discard
      recordPropertyAnimation(DynamicAgent(self), `bounds=`(), self.xBounds, bounds)
    self.xBounds = rect(bounds.origin, bounds.size)
    emit self.layoutInputChanged(lirBounds)
    emit self.geometryDidChange()
    if previousBounds.size == bounds.size:
      self.markRenderStructureChanged()
    else:
      self.needsDisplay = true

  method needsDisplay(self: View): bool =
    vipNeedsDisplay in self.xPrivProps

  method `needsDisplay=`(self: View, value: bool) =
    if not value:
      self.xPrivProps.excl vipNeedsDisplay
      self.xPrivProps.excl vipNeedsLocalDisplay
      self.xInvalidRects.setLen(0)
      return

    self.markLocalNeedsDisplay()
    let parent = self.superviewBacklink()
    if not parent.isNil:
      parent.propagateNeedsDisplayInRect(self.rectToView(self.bounds, parent))

  method setNeedsDisplayInRect*(self: View, rect: Rect) =
    let clipped = rect.intersection(self.visibleRect())
    if clipped.isEmpty:
      return
    let wasDirty = vipNeedsDisplay in self.xPrivProps
    self.markLocalNeedsDisplay(wholeView = false)
    if not wasDirty:
      self.xInvalidRects = @[clipped]
    elif self.xInvalidRects.len > 0:
      self.xInvalidRects[0] = self.xInvalidRects[0].union(clipped)
      self.xInvalidRects.setLen(1)
    let parent = self.superviewBacklink()
    if not parent.isNil:
      parent.propagateNeedsDisplayInRect(self.rectToView(clipped, parent))

  method invalidRect*(self: View): Rect =
    if vipNeedsDisplay notin self.xPrivProps:
      return rect(0.0, 0.0, 0.0, 0.0)
    if self.xInvalidRects.len == 0:
      return self.visibleRect()
    result = self.xInvalidRects[0]
    for idx in 1 ..< self.xInvalidRects.len:
      result = result.union(self.xInvalidRects[idx])

  method invalidRects*(self: View): seq[Rect] =
    if vipNeedsDisplay notin self.xPrivProps:
      return @[]
    if self.xInvalidRects.len == 0:
      return @[self.visibleRect()]
    self.xInvalidRects

  method backgroundColor(self: View): Color =
    self.xBackgroundColor

  method `backgroundColor=`(self: View, color: Color) =
    if self.xBackgroundColor == color:
      return
    self.xBackgroundColor = color
    self.needsDisplay = true

  method hidden(self: View): bool =
    self.isHidden()

  method flipped(self: View): bool =
    vipFlipped in self.xPrivProps

  method `flipped=`(self: View, flipped: bool) =
    if (vipFlipped in self.xPrivProps) == flipped:
      return
    self.setViewInternalProperty(vipFlipped, flipped)
    self.invalidateLayoutItemGeometry(lirBounds)
    self.setNeedsDisplaySubtree()

  method focusRingType(self: View): FocusRingType =
    self.xFocusRingType

  method `focusRingType=`(self: View, focusRingType: FocusRingType) =
    if self.xFocusRingType == focusRingType:
      return
    self.xFocusRingType = focusRingType
    self.needsDisplay = true

  method alphaValue(self: View): float32 =
    self.xAlphaValue

  method `alphaValue=`(self: View, alphaValue: float32) =
    let normalized = min(max(alphaValue, 0.0'f32), 1.0'f32)
    if self.xAlphaValue == normalized:
      return
    discard recordPropertyAnimation(
      DynamicAgent(self), `alphaValue=`(), self.xAlphaValue, normalized
    )
    self.xAlphaValue = normalized
    self.setNeedsDisplaySubtree()

  method shadow(self: View): seq[BoxShadow] =
    self.xShadow

  method `shadow=`(self: View, shadows: seq[BoxShadow]) =
    if self.xShadow == shadows:
      return
    self.xShadow = shadows
    self.needsDisplay = true

  method toolTip(self: View): string =
    self.xToolTip

  method `toolTip=`(self: View, toolTip: string) =
    self.xToolTip = toolTip

  method toolTipAtPoint*(self: View, point: Point): string =
    ## Return tooltip text at a point in the view's local coordinates.
    ## Containers can override this to supply help for individual items.
    self.toolTip()

  method styleId(self: View): string =
    self.xStyleId

  method `styleId=`(self: View, id: string) =
    if self.xStyleId == id:
      return
    self.xStyleId = id
    self.invalidateIntrinsicContentSize()
    self.needsDisplay = true

  method styleClasses(self: View): seq[string] =
    self.xStyleClasses

  method `styleClasses=`(self: View, classes: seq[string]) =
    if self.xStyleClasses == classes:
      return
    self.xStyleClasses = classes
    self.invalidateIntrinsicContentSize()
    self.needsDisplay = true

  method usesThemedRootBackground(self: View): bool =
    vipUsesThemedRootBackground in self.xPrivProps

  method `usesThemedRootBackground=`(self: View, enabled: bool) =
    if (vipUsesThemedRootBackground in self.xPrivProps) == enabled:
      return
    self.setViewInternalProperty(vipUsesThemedRootBackground, enabled)
    self.needsDisplay = true

  method clipsToBounds(self: View): bool =
    self.xClipsToBounds

  method `clipsToBounds=`(self: View, clipsToBounds: bool) =
    if self.xClipsToBounds == clipsToBounds:
      return
    self.xClipsToBounds = clipsToBounds
    self.setNeedsDisplaySubtree()

  method nextKeyView(self: View): View =
    self.xNextKeyView.target

  method `nextKeyView=`(self: View, next: View) =
    if self.nextKeyView() == next:
      return

    let oldNext = self.nextKeyView()
    if not oldNext.isNil and oldNext.previousKeyView() == self:
      oldNext.xPreviousKeyView.clear()

    self.xNextKeyView.target = next
    if not next.isNil:
      let oldPrevious = next.previousKeyView()
      if not oldPrevious.isNil and oldPrevious != self and
          oldPrevious.nextKeyView() == next:
        oldPrevious.xNextKeyView.clear()
      next.xPreviousKeyView.target = self

  method previousKeyView(self: View): View =
    self.xPreviousKeyView.target

  method `previousKeyView=`(self: View, previous: View) =
    if self.previousKeyView() == previous:
      return
    if previous.isNil:
      let oldPrevious = self.previousKeyView()
      if not oldPrevious.isNil and oldPrevious.nextKeyView() == self:
        oldPrevious.xNextKeyView.clear()
      self.xPreviousKeyView.clear()
      return
    previous.nextKeyView = self

  method canBecomeKeyView*(self: View): bool =
    self.viewCanBecomeKeyView()

  method nextValidKeyView*(self: View): View =
    self.validKeyView(nextKeyView(), canBecomeKeyView())

  method previousValidKeyView*(self: View): View =
    self.validKeyView(previousKeyView(), canBecomeKeyView())

  method isHidden*(self: View): bool =
    ssHidden in self.xWidgetStates

  method `hidden=`*(self: View, hidden: bool) =
    if (ssHidden in self.xWidgetStates) == hidden:
      return
    if hidden:
      self.xWidgetStates.incl(ssHidden)
    else:
      self.xWidgetStates.excl(ssHidden)
    self.invalidateLayoutItemGeometry(lirHidden)
    self.needsDisplay = true

  method isHiddenOrHasHiddenAncestor*(self: View): bool =
    var current = self
    while not current.isNil:
      if ssHidden in current.xWidgetStates:
        return true
      current = current.superviewBacklink()
    false

  method visibleRect*(self: View): Rect =
    if self.isHiddenOrHasHiddenAncestor():
      return
    self.clippedBounds()

  method superview*(self: View): View =
    self.superviewBacklink()

  method window*(self: View): Responder =
    self.windowBacklink()

  method subviews*(self: View): seq[View] =
    self.xSubviews

  method removeFromSuperview*(self: View) =
    let parent = self.superviewBacklink()
    if parent.isNil:
      return
    let oldWindow = self.windowBacklink()
    emit parent.willRemoveSubview(self)
    emit self.viewWillMoveToSuperview(nil)
    if oldWindow != nil:
      self.propagateWillMoveToWindow(nil)
    let idx = parent.xSubviews.find(self)
    if idx >= 0:
      parent.xSubviews.delete(idx)
      parent.updateUncachedIntrinsicCount(
        self.xIntrinsicMeasurement.uncachedSubtree, false
      )
      emit self.layoutInputChanged(lirSuperview)
      emit parent.layoutInputChanged(lirHierarchy)
      parent.propagateNeedsDisplayInRect(self.rectToView(self.bounds, parent))
    self.xSuperview.target = nil
    self.resetAutoresizingState()
    self.clearNextResponder()
    self.nextKeyView = nil
    self.previousKeyView = nil
    self.setWindowOwner(nil)
    self.clearInheritedAppearance()
    emit self.viewDidMoveToSuperview()
    if oldWindow != nil:
      self.propagateDidMoveToWindow()
    emit self.layoutInputChanged(lirSuperview)

  method addSubview*(self: View, child: View) =
    if child.isNil:
      return
    if not child.superviewBacklink().isNil:
      child.removeFromSuperview()
    let oldWindow = child.windowBacklink()
    let window = self.windowBacklink()
    emit child.viewWillMoveToSuperview(self)
    if oldWindow != window:
      child.propagateWillMoveToWindow(window)
    child.xSuperview.target = self
    child.refreshAutoresizingReference()
    self.xSubviews.add child
    self.updateUncachedIntrinsicCount(child.xIntrinsicMeasurement.uncachedSubtree, true)
    child.setNextResponder(self)
    child.setWindowOwner(window)
    child.setInheritedAppearance(self.effectiveAppearance())
    emit self.didAddSubview(child)
    emit child.viewDidMoveToSuperview()
    if oldWindow != window:
      child.propagateDidMoveToWindow()
    emit child.layoutInputChanged(lirSuperview)
    emit self.layoutInputChanged(lirHierarchy)
    self.propagateNeedsDisplayInRect(child.rectToView(child.bounds, self))

  method pointInside*(self: View, point: Point): bool =
    self.xBounds.contains(point)

  method hitTestLevel*(self: View, point: Point): int =
    DefaultDrawLevel.int

  method hitTest*(self: View, point: Point): View =
    if self.isHidden():
      return nil

    let inside = self.pointInside(point)
    if inside or not self.xClipsToBounds:
      var
        bestHit: View
        bestLevel = low(int)
      for idx in countdown(self.xSubviews.high, 0):
        let child = self.xSubviews[idx]
        let local = child.pointFromView(point, self)
        let hit = child.hitTest(local)
        if not hit.isNil:
          let
            hitLocal = hit.pointFromView(point, self)
            level = max(child.hitTestLevel(local), hit.hitTestLevel(hitLocal))
          if bestHit.isNil or level > bestLevel:
            bestHit = hit
            bestLevel = level
      if not bestHit.isNil:
        return bestHit

    if inside: self else: nil

proc `{}`*(view: View, property: ViewProperty): bool =
  ## Read an individual view property through the protocol getter.
  property in view.properties

proc `{}=`*(view: View, property: ViewProperty, enabled: bool) =
  ## Change one property through the protocol setter, preserving the others.
  if view{property} == enabled:
    return
  let properties = view.properties
  view.properties =
    if enabled:
      properties + {property}
    else:
      properties - {property}

proc propagateNeedsDisplayInRect(view: View, rect: Rect) =
  if view.isHiddenOrHasHiddenAncestor():
    return
  var
    current = view
    dirty = rect
  while not current.isNil:
    # Subviews can draw outside a parent that does not clip, as cascading
    # submenus do, so only clipping views bound the area that needs display.
    if current.xClipsToBounds:
      dirty = dirty.intersection(current.xBounds)
    if dirty.isEmpty:
      return

    if vipNeedsDisplay notin current.xPrivProps:
      current.xPrivProps.incl vipNeedsDisplay
      current.xInvalidRects = @[dirty]
    elif current.xInvalidRects.len > 0:
      current.xInvalidRects[0] = current.xInvalidRects[0].union(dirty)
      current.xInvalidRects.setLen(1)

    let parent = current.superviewBacklink()
    if not parent.isNil:
      dirty = current.rectToView(dirty, parent)
    current = parent

proc setNeedsDisplayInRenderSlot*(view: View, slot: RenderSlotId) =
  ## Invalidates one stable drawing slot without rebuilding sibling slots.
  if view.isNil:
    return
  view.markRenderSlotNeedsDisplay(slot)
  let parent = view.superviewBacklink()
  if not parent.isNil:
    parent.propagateNeedsDisplayInRect(view.rectToView(view.bounds(), parent))

protocol ViewLifecycleProtocol:
  proc viewWillMoveToSuperview*(view: View, superview: View) {.signal.}
  proc viewDidMoveToSuperview*(view: View) {.signal.}
  proc viewWillMoveToWindow*(view: View, window: Responder) {.signal.}
  proc viewDidMoveToWindow*(view: View) {.signal.}
  proc didAddSubview*(view: View, subview: View) {.signal.}
  proc willRemoveSubview*(view: View, subview: View) {.signal.}

protocol ViewSuperviewLifecycleSlots of ViewLifecycleProtocol:
  proc unbindSuperviewGeometry(
      view: View, superview: View
  ) {.slotFor: viewWillMoveToSuperview.} =
    view.unobserveSuperviewGeometry()

  proc bindSuperviewGeometry(view: View) {.slotFor: viewDidMoveToSuperview.} =
    view.observeSuperviewGeometry()

proc background*(view: View): Color =
  view.backgroundColor()

proc `background=`*(view: View, color: Color) =
  view.backgroundColor = color

proc cornerRadius*(view: View): float32 =
  ## The radius that rounds the corners of the view's background and shadow.
  view.xCornerRadius

proc `cornerRadius=`*(view: View, radius: float32) =
  let radius = max(radius, 0.0'f32)
  if view.xCornerRadius == radius:
    return
  view.xCornerRadius = radius
  view.needsDisplay = true

proc setNeedsDisplaySubtree*(view: View) =
  view.needsDisplay = true
  for child in view.xSubviews:
    child.setNeedsDisplaySubtree()

proc setHiddenFromLayout*(view: View, hidden: bool) =
  ## Apply container-owned visibility without feeding it back into layout inputs.
  if view.isNil or view.isHidden() == hidden:
    return
  let parent = view.superviewBacklink()
  if not parent.isNil:
    parent.propagateNeedsDisplayInRect(view.rectToView(view.bounds(), parent))
  if hidden:
    view.xWidgetStates.incl ssHidden
  else:
    view.xWidgetStates.excl ssHidden
  view.needsDisplay = true
  if not hidden and not parent.isNil:
    parent.propagateNeedsDisplayInRect(view.rectToView(view.bounds(), parent))

proc setBoundsOriginFromLayout*(view: View, origin: Point) =
  ## Apply a container-owned content offset without invalidating drawing.
  if view.isNil or view.xBounds.origin == origin:
    return
  view.xBounds.origin = origin
  view.markRenderStructureChanged()

proc setCompositorContentCoverage*(view: View, coverage: Rect) =
  ## Bounds, in local coordinates, of the content currently mounted by a
  ## virtualized view. The compositor must keep the viewport inside them.
  when defined(macosx) and not defined(ios):
    if not view.xHasCompositorContentCoverage or
        view.xCompositorContentCoverage != coverage:
      view.xHasCompositorContentCoverage = true
      view.xCompositorContentCoverage = coverage
      view.markRenderStructureChanged()

proc clearCompositorContentCoverage*(view: View) =
  when defined(macosx) and not defined(ios):
    if view.xHasCompositorContentCoverage:
      view.xHasCompositorContentCoverage = false
      view.markRenderStructureChanged()

proc viewCanBecomeKeyView*(view: View): bool =
  view.focusable() and not view.isHiddenOrHasHiddenAncestor()

proc hasAppearance*(view: View): bool =
  view.xHasAppearance

proc appearance*(view: View): Appearance =
  if not view.xHasAppearance:
    return initAppearance()
  view.xAppearance

proc effectiveAppearance*(view: View): Appearance =
  if view.xHasAppearance:
    return view.xAppearance
  let superview = view.superviewBacklink()
  if not superview.isNil:
    return superview.effectiveAppearance()
  if view.xHasInheritedAppearance:
    return view.xInheritedAppearance
  if not view.xInheritedAppearance.theme.isInitialized:
    view.xInheritedAppearance = initAppearance()
  view.xInheritedAppearance

proc resolvedAppearance*(view: View, inherited: Appearance): Appearance =
  if view.xHasAppearance:
    return view.xAppearance
  if view.xHasInheritedAppearance and view.superviewBacklink().isNil:
    return view.xInheritedAppearance
  inherited

proc `appearance=`*(view: View, appearance: Appearance) =
  view.xAppearance = appearance
  view.xHasAppearance = true
  view.invalidateIntrinsicContentSizeSubtree(lirAppearanceMetrics)
  view.setNeedsDisplaySubtree()

proc clearAppearance*(view: View) =
  if not view.xHasAppearance:
    return
  view.xAppearance = Appearance()
  view.xHasAppearance = false
  view.invalidateIntrinsicContentSizeSubtree(lirAppearanceMetrics)
  view.setNeedsDisplaySubtree()

proc assignInheritedAppearance(view: View, appearance: Appearance) =
  view.xInheritedAppearance = appearance
  view.xHasInheritedAppearance = true
  for child in view.xSubviews:
    child.assignInheritedAppearance(appearance)

proc setInheritedAppearance*(view: View, appearance: Appearance) =
  view.assignInheritedAppearance(appearance)
  view.invalidateIntrinsicContentSizeSubtree(lirAppearanceMetrics)
  view.setNeedsDisplaySubtree()

proc clearInheritedAppearanceFields(view: View) =
  view.xInheritedAppearance = Appearance()
  view.xHasInheritedAppearance = false
  for child in view.xSubviews:
    child.clearInheritedAppearanceFields()

proc clearInheritedAppearance*(view: View) =
  view.clearInheritedAppearanceFields()
  view.invalidateIntrinsicContentSizeSubtree(lirAppearanceMetrics)
  view.setNeedsDisplaySubtree()

proc propagateWillMoveToWindow*(view: View, window: Responder) =
  emit view.viewWillMoveToWindow(window)
  for child in view.xSubviews:
    child.propagateWillMoveToWindow(window)

proc propagateDidMoveToWindow*(view: View) =
  emit view.viewDidMoveToWindow()
  for child in view.xSubviews:
    child.propagateDidMoveToWindow()

proc setWindowOwner*(view: View, window: Responder) =
  view.xWindow.target = window
  for child in view.xSubviews:
    child.setWindowOwner(window)

proc attachSubviewAt(view, child: View, index: Natural) =
  if child.isNil:
    return
  if not child.superviewBacklink().isNil:
    child.removeFromSuperview()
  let oldWindow = child.windowBacklink()
  let window = view.windowBacklink()
  emit child.viewWillMoveToSuperview(view)
  if oldWindow != window:
    child.propagateWillMoveToWindow(window)
  child.xSuperview.target = view
  child.refreshAutoresizingReference()
  view.xSubviews.insert(child, min(index, view.xSubviews.len))
  view.updateUncachedIntrinsicCount(child.xIntrinsicMeasurement.uncachedSubtree, true)
  child.setNextResponder(view)
  child.setWindowOwner(window)
  child.setInheritedAppearance(view.effectiveAppearance())
  emit view.didAddSubview(child)
  emit child.viewDidMoveToSuperview()
  if oldWindow != window:
    child.propagateDidMoveToWindow()
  emit child.layoutInputChanged(lirSuperview)
  emit view.layoutInputChanged(lirHierarchy)
  view.propagateNeedsDisplayInRect(child.rectToView(child.bounds, view))

proc insertSubview*(view, child: View, index: Natural) =
  if view.isNil:
    return
  view.attachSubviewAt(child, index)

proc addSubview*(
    view, child: View, positioned: SubviewPosition, relativeTo: View = nil
) =
  if view.isNil:
    return
  var index = if positioned == svpBelow: 0 else: view.xSubviews.len
  if not relativeTo.isNil:
    let relativeIndex = view.xSubviews.find(relativeTo)
    if relativeIndex >= 0:
      index =
        if positioned == svpBelow:
          relativeIndex
        else:
          relativeIndex + 1
  view.attachSubviewAt(child, index)

proc replaceSubview*(view, oldChild, newChild: View): bool =
  if view.isNil or oldChild.isNil or oldChild.superviewBacklink() != view:
    return
  let index = view.xSubviews.find(oldChild)
  if index < 0:
    return
  oldChild.removeFromSuperview()
  if not newChild.isNil:
    view.attachSubviewAt(newChild, index)
  true

proc sortSubviews*(view: View, compare: proc(a, b: View): int) =
  if compare.isNil:
    return
  view.xSubviews.sort(compare)
  emit view.layoutInputChanged(lirHierarchy)
  view.needsDisplay = true

type NamedSubview* = tuple[view: View, name: string]

include ./subviewnames

proc addSubviews*(view: View, subviews: openArray[NamedSubview], override = false) =
  ## Adds several subviews and assigns provided names as identifiers.
  ## Existing identifiers are preserved unless ``override`` is true.
  for subview in subviews:
    if not subview.view.isNil and (override or subview.view.xIdentifier.len == 0):
      subview.view.xIdentifier = subview.name
    view.addSubview(subview.view)
