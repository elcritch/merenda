import std/[math, options, tables]

from figdraw import
  Fig, FigIdx, RenderList, Renders, TransformStyle, ZLevel, addChild, addRoot,
  childIndex, figUiScale, fill, nkTransform, pairs, rect, vec2

import ./drawing
import ./renderscenes
import ./textrendering
import ../core/selectors
import ../debug/viewprofiling
import ../themes
import ../core/types
import ../view/views

const ZeroPoint = types.Point(x: 0.0'f32, y: 0.0'f32)

proc addPoints(a, b: types.Point): types.Point =
  initPoint(a.x + b.x, a.y + b.y)

proc offsetPoint(point, offset: types.Point): types.Point =
  initPoint(point.x + offset.x, point.y + offset.y)

proc boundsTranslation(bounds: types.Rect): types.Point =
  initPoint(-bounds.origin.x, -bounds.origin.y)

proc viewBackgroundStyleContext(view: View): StyleContext =
  controlStyle(
    srView, view.widgetStateSet(), id = view.styleId, classes = view.styleClasses
  )

proc usesThemedRootBackground(view: View, isRoot: bool): bool =
  isRoot and view.usesThemedRootBackground() and view.backgroundColor.a <= 0.0'f32

proc renderFrameRect(view: View, parentOrigin: types.Point): types.Rect =
  let
    frame = view.frame()
    bounds = view.bounds()
    origin = parentOrigin.offsetPoint(frame.origin)
  rect(origin, bounds.size)

func scaledAlpha(value: ColorRGBA, alpha: float32): ColorRGBA =
  result = value
  result.a = uint8(round(value.a.float32 * alpha))

func scaledAlpha(value: Fill, alpha: float32): Fill =
  result = value
  case value.kind
  of flColor:
    result.color = value.color.scaledAlpha(alpha)
  of flLinear2:
    result.lin2.start = value.lin2.start.scaledAlpha(alpha)
    result.lin2.stop = value.lin2.stop.scaledAlpha(alpha)
  of flLinear3:
    result.lin3.start = value.lin3.start.scaledAlpha(alpha)
    result.lin3.mid = value.lin3.mid.scaledAlpha(alpha)
    result.lin3.stop = value.lin3.stop.scaledAlpha(alpha)

proc viewBackgroundFill(view: View, appearance: Appearance, isRoot: bool): Fill =
  let color = view.backgroundColor
  if view.trySendLocal(drawsStyledBackground()).get(false):
    return fill(color).scaledAlpha(view.alphaValue)
  var fallback = fill(color)
  let themedRoot = view.usesThemedRootBackground(isRoot)
  if themedRoot:
    let context = view.viewBackgroundStyleContext()
    let fallbackColor = appearance.resolveColor(
      context, StyleBackgroundColor, color(0.94, 0.95, 0.97, 1.0)
    )
    fallback = appearance.resolveFill(context, fill(fallbackColor), StyleBackgroundFill)
  let themed = appearance.resolveFill(view.viewBackgroundStyleContext(), fallback)
  if themedRoot:
    return themed
  themed.scaledAlpha(view.alphaValue)

when defined(ios):
  proc rootBackgroundColor*(view: View): Color =
    ## Extend the root background behind the status bar and home indicator.
    view.viewBackgroundFill(view.effectiveAppearance(), true).centerColor()

const MaximumRootPinstripeBands = 4096

proc addRootBackgroundPinstripes(
    context: DrawContext,
    view: View,
    level: ZLevel,
    parent: FigIdx,
    frame: types.Rect,
    appearance: Appearance,
) =
  let
    style = view.viewBackgroundStyleContext()
    rawPeriod = appearance.resolveLength(style, StyleBackgroundPinstripePeriod, 0.0'f32)
    stripeHeight =
      appearance.resolveLength(style, StyleBackgroundPinstripeHeight, 1.0'f32)

  if rawPeriod <= 0.0'f32 or stripeHeight <= 0.0'f32 or frame.size.width <= 0.0'f32 or
      frame.size.height <= 0.0'f32:
    return

  let
    highlightColor = appearance.resolveColor(
      style, StyleBackgroundPinstripeHighlightColor, color(0.0, 0.0, 0.0, 0.0)
    )
    stripeColor = appearance.resolveColor(
      style, StyleBackgroundPinstripeColor, color(0.0, 0.0, 0.0, 0.0)
    )

  if highlightColor.a <= 0.0'f32 and stripeColor.a <= 0.0'f32:
    return

  let
    period = max(
      max(rawPeriod, stripeHeight * 2.0'f32),
      max(1.0'f32, frame.size.height / MaximumRootPinstripeBands.float32),
    )
    bottom = frame.origin.y + frame.size.height

  var y = frame.origin.y
  for band in 0 ..< MaximumRootPinstripeBands:
    if y >= bottom:
      break
    let highlightHeight = min(stripeHeight, bottom - y)
    if highlightColor.a > 0.0'f32 and highlightHeight > 0.0'f32:
      discard context.addRenderRectangle(
        level,
        parent,
        rect(frame.origin.x, y, frame.size.width, highlightHeight),
        fill(highlightColor),
      )

    let stripeY = y + stripeHeight
    let darkHeight = min(stripeHeight, bottom - stripeY)
    if stripeColor.a > 0.0'f32 and darkHeight > 0.0'f32:
      discard context.addRenderRectangle(
        level,
        parent,
        rect(frame.origin.x, stripeY, frame.size.width, darkHeight),
        fill(stripeColor),
      )

    let nextY = y + period
    if nextY <= y:
      break
    y = nextY

type DisplayRevisionSnapshot = object
  view: View
  revision: uint64

proc renderAppearance(view: View, inherited: ptr Appearance): ptr Appearance =
  ## Keeps immutable theme snapshots borrowed during a synchronous scene walk.
  if view.xHasAppearance:
    return addr view.xAppearance
  if view.xHasInheritedAppearance and view.superviewBacklink().isNil:
    return addr view.xInheritedAppearance
  inherited

proc appendSubtree(
    source: RenderList,
    sourceRoot: FigIdx,
    destination: var RenderList,
    parent = (-1).FigIdx,
) =
  var node = source.nodes[sourceRoot.int]
  node.childCount = 0
  let destinationRoot =
    if parent.int < 0:
      destination.addRoot(node)
    else:
      destination.addChild(parent, node)
  for child in source.nodes.childIndex(sourceRoot):
    source.appendSubtree(child, destination, destinationRoot)

proc transformNode(origin: Point, size: Size): Fig =
  Fig(
    kind: nkTransform,
    screenBox: rect(0.0'f32, 0.0'f32, size.width, size.height),
    transform: TransformStyle(translation: vec2(origin.x, origin.y)),
  )

proc placementNode(cacheKey: RenderViewCacheKey): Fig =
  transformNode(cacheKey.placement, cacheKey.frame.size)

proc contentTransformNode(cacheKey: RenderViewCacheKey): Fig =
  transformNode(cacheKey.bounds.boundsTranslation(), cacheKey.frame.size)

proc layerTransformNode(cacheKey: RenderViewCacheKey): Fig =
  transformNode(
    cacheKey.frame.origin.addPoints(cacheKey.bounds.boundsTranslation()),
    cacheKey.frame.size,
  )

proc wrapInPlacement(source: RenderList, placement: Fig): RenderList =
  let root = result.addRoot(placement)
  for sourceRoot in source.rootIds:
    source.appendSubtree(sourceRoot, result, root)

proc takeOnlyRootChildren(
    source: var RenderList, sourceRoot: FigIdx, shell: var Fig, contents: var RenderList
) =
  ## Splits the common single-root capture without copying every `Fig`.
  ## `captureViewFrame` creates the shell first, so its index is zero.
  shell = source.nodes[sourceRoot.int]
  shell.parent = (-1).FigIdx
  shell.childCount = 0
  contents.nodes = move source.nodes
  for index in 1 ..< contents.nodes.len:
    if contents.nodes[index].parent == sourceRoot:
      contents.nodes[index].parent = (-1).FigIdx
      contents.rootIds.add (index - 1).FigIdx
    else:
      contents.nodes[index].parent = (contents.nodes[index].parent.int - 1).FigIdx
  contents.nodes.delete(0)
  source.rootIds.setLen(0)

proc captureViewFrame(
    scene: RenderScene,
    view: View,
    viewId: RenderViewId,
    parentViewId: RenderViewId,
    cacheKey: RenderViewCacheKey,
    appearance: ptr Appearance,
): RenderViewFrame =
  let localFrame =
    rect(0.0'f32, 0.0'f32, cacheKey.frame.size.width, cacheKey.frame.size.height)
  let shellContext = initDrawContext()
  # Reserve FigDraw's single fast rectangle mask for leaves. Using it on a
  # container would force every nested label back to a full-size mask pass.
  let
    clips = view.clipsToBounds
    clipLeaf = clips and view.xSubviews.len == 0 and view.cornerRadius == 0
  let shellRoot = shellContext.addRenderRectangle(
    cacheKey.level,
    (-1).FigIdx,
    localFrame,
    view.viewBackgroundFill(appearance[], cacheKey.isRoot),
    cornerRadius = view.cornerRadius,
    shadows = view.shadow,
    clips = clips and not clipLeaf,
    lightMaskContent = clipLeaf,
  )
  let shell = shellContext.renders.layers[cacheKey.level].nodes[shellRoot.int]

  var cachedRevisions = initTable[RenderSlotId, uint64]()
  for state in scene.viewSlotCacheStates(viewId):
    cachedRevisions[state.slotId] = state.revision
  let
    forceAll = scene.requiresFullViewCapture(viewId, cacheKey)
    forcedSlots = scene.forcedGeometrySlots(viewId, cacheKey)
    context = initDrawContext()
    defaultRevision = view.renderSlotRevision(0.RenderSlotId)
  context.beginRenderSlotCapture(
    shell, ZeroPoint, cacheKey.bounds, cacheKey.visibleRect, appearance[],
    defaultRevision, cachedRevisions, forcedSlots, forceAll, cacheKey.level,
  )

  if view.usesThemedRootBackground(cacheKey.isRoot):
    if context.beginRenderSlot(0.RenderSlotId, defaultRevision):
      context.addRootBackgroundPinstripes(
        view, cacheKey.level, context.renderParent, localFrame, appearance[]
      )

  block:
    profileViewPhase(vppDrawing)
    discard view.sendLocalIfHandled(drawUnderlay(), context)
    discard view.sendLocalIfHandled(draw(), context)
    discard view.sendLocalIfHandled(drawOverlay(), context)

  result = RenderViewFrame(
    viewId: viewId,
    parentViewId: parentViewId,
    cacheKey: cacheKey,
    placementChanged: true,
    captured: true,
    placement: cacheKey.placementNode(),
    shell: shell,
    contentTransform: cacheKey.contentTransformNode(),
    escapedTransform: cacheKey.contentTransformNode(),
  )
  var captures = context.takeRenderSlotCaptures()
  result.slots = newSeqOfCap[RenderViewSlotFrame](captures.len)
  for capture in captures.mitems:
    var frameSlot = RenderViewSlotFrame(
      slotId: capture.slotId,
      position: capture.position,
      revision: capture.revision,
      captured: capture.captured,
      resources: move capture.resources,
      usesBounds: capture.usesBounds,
      usesVisibleRect: capture.usesVisibleRect,
      verticalBuffer: capture.verticalBuffer,
    )
    if capture.captured:
      var ownLayer = move capture.renders.layers[cacheKey.level]
      let rootIdx = ownLayer.rootIds[0]
      if rootIdx.int == 0 and ownLayer.rootIds == @[rootIdx]:
        var ignoredShell: Fig
        ownLayer.takeOnlyRootChildren(rootIdx, ignoredShell, frameSlot.contents)
      else:
        for child in ownLayer.nodes.childIndex(rootIdx):
          ownLayer.appendSubtree(child, frameSlot.contents)
        for escapedRoot in ownLayer.rootIds:
          if escapedRoot != rootIdx:
            ownLayer.appendSubtree(escapedRoot, frameSlot.escapedContents)
      for level, list in capture.renders.pairs():
        if level != cacheKey.level and list.nodes.len > 0:
          frameSlot.extraLayers.add RenderLayerContribution(
            level: level, contents: list.wrapInPlacement(cacheKey.layerTransformNode())
          )
    result.slots.add move frameSlot

proc collectRenderFrames(
    scene: RenderScene,
    view: View,
    inheritedAppearance: ptr Appearance,
    frames: var seq[RenderViewFrame],
    revisions: var seq[DisplayRevisionSnapshot],
    scrollTargets: var seq[View],
    parentViewId = 0.RenderViewId,
    parentLevel = DefaultDrawLevel,
    parentOrigin = ZeroPoint,
    excluded: seq[View] = @[],
    captureAll = false,
) =
  if view in excluded:
    return
  # The clip still masks the final scene. Capture offscreen children as well
  # as the document's own drawing so scrolling only changes placement.
  let
    full = captureAll or vipCapturesEntireSubtree in view.xPrivProps
    visibleRect =
      if full and not view.isHiddenOrHasHiddenAncestor():
        view.bounds()
      else:
        view.visibleRect()
  if visibleRect.isEmpty:
    view.finishDisplaySubtree()
    return

  let
    appearance = view.renderAppearance(inheritedAppearance)
    level = view.trySendLocal(drawLevel()).get(parentLevel)
    viewId = view.renderViewId()
    absoluteFrame = view.renderFrameRect(parentOrigin)
    viewFrame = view.frame()
    cacheKey = RenderViewCacheKey(
      displayRevision: view.xDisplayRevision,
      appearanceGeneration: uint64(appearance[].theme.generation()),
      frame: absoluteFrame,
      placement:
        if parentViewId.uint64 == 0 or level != parentLevel:
          absoluteFrame.origin
        else:
          viewFrame.origin,
      bounds: view.bounds(),
      visibleRect: visibleRect,
      level: level,
      isRoot: parentViewId.uint64 == 0,
    )

  let capture = scene.needsViewCapture(viewId, cacheKey)
  if capture:
    frames.add scene.captureViewFrame(view, viewId, parentViewId, cacheKey, appearance)
  else:
    frames.add RenderViewFrame(
      viewId: viewId,
      parentViewId: parentViewId,
      cacheKey: cacheKey,
      placementChanged: scene.needsViewPlacementUpdate(viewId, cacheKey),
    )
  revisions.add DisplayRevisionSnapshot(view: view, revision: cacheKey.displayRevision)
  if view.xCompositorScrollTarget:
    scrollTargets.add view

  let contentOrigin =
    absoluteFrame.origin.addPoints(cacheKey.bounds.boundsTranslation())
  for child in view.subviews:
    scene.collectRenderFrames(
      child, appearance, frames, revisions, scrollTargets, viewId, level, contentOrigin,
      excluded, full,
    )

proc restrictScrollSubtree(
    scene: RenderScene,
    coverage: var RenderScrollCoverage,
    view: View,
    parentId: RenderViewId,
    parentOrigin: Point,
    ancestorClip: Rect,
    hasAncestorClip: bool,
    captureAll = false,
): bool =
  if view.isHidden():
    return true
  if not view.isFlipped():
    return false
  let
    bounds = view.bounds()
    frame = view.renderFrameRect(parentOrigin)
    extent = (if hasAncestorClip: frame.intersection(ancestorClip)
    else: frame)
    viewId = view.renderViewId()
    viewport = coverage.position.bounds
    full = captureAll or vipCapturesEntireSubtree in view.xPrivProps
    origin = frame.origin.addPoints(bounds.boundsTranslation())
  if not scene.containsView(viewId):
    # A culled child was never captured. Stop the fast path before its edge
    # enters the viewport. The usual scene build will mount/draw it there.
    if not extent.isEmpty and extent.minX < viewport.maxX and extent.maxX > viewport.minX:
      if extent.maxY <= viewport.minY:
        coverage.minimumY = max(coverage.minimumY, extent.maxY)
      elif extent.minY >= viewport.maxY:
        coverage.maximumY = min(coverage.maximumY, extent.minY - viewport.h)
      else:
        return false
    # Unclipped descendants may extend beyond the culled parent's frame.
    if view.clipsToBounds or view.xSubviews.len == 0:
      return true
  else:
    let visible = extent.intersection(viewport)
    let localVisible =
      if full:
        bounds
      else:
        rect(initPoint(visible.x - origin.x, visible.y - origin.y), visible.size)
    if not scene.restrictScrollCoverage(
      coverage, viewId, parentId, extent, localVisible, origin
    ):
      return false
    if view.xHasCompositorContentCoverage:
      let mounted = view.xCompositorContentCoverage
      if mounted.isEmpty or mounted.minX + origin.x > visible.minX or
          mounted.maxX + origin.x < visible.maxX:
        return false
      let
        top = mounted.minY + origin.y
        bottom = mounted.maxY + origin.y
      if extent.minY < top:
        coverage.minimumY = max(coverage.minimumY, top)
      if extent.maxY > bottom:
        coverage.maximumY = min(coverage.maximumY, bottom - viewport.h)
  let
    clips = view.clipsToBounds
    childClip = (if clips: extent else: ancestorClip)
  for child in view.xSubviews:
    if not scene.restrictScrollSubtree(
      coverage, child, viewId, origin, childClip, clips or hasAncestorClip, full
    ):
      return false
  true

proc captureScrollCoverage(scene: RenderScene, targets: openArray[View]) =
  var ranges: seq[RenderScrollCoverage]
  for clip in targets:
    let bounds = clip.bounds()
    if not clip.clipsToBounds or not clip.isFlipped() or clip.xSubviews.len != 1 or
        clip.visibleRect() != bounds:
      continue
    let
      document = clip.xSubviews[0]
      clipId = clip.renderViewId()
      margin = min(bounds.h, 360.0'f32)
    var coverage = RenderScrollCoverage(
      position: RenderScrollPosition(
        clipId: clipId, documentId: document.renderViewId(), bounds: bounds
      ),
      minimumY: bounds.y - margin,
      maximumY: bounds.y + margin,
    )
    if scene.restrictScrollCoverage(
      coverage, clipId, 0.RenderViewId, bounds, bounds, ZeroPoint
    ) and
        scene.restrictScrollSubtree(
          coverage, document, clipId, ZeroPoint, Rect(), false
        ) and coverage.minimumY < coverage.maximumY:
      ranges.add coverage
  scene.setScrollCoverage(move ranges)

proc invalidateRenderCache*(root: View) =
  if root.isNil:
    return
  root.xCachedRenders = nil
  root.xCachedRenderResources = nil
  root.xCachedRenderScene = nil
  root.xPrivProps.excl vipHasCachedRenders

proc updateRenderScene(root: View, appearance: Appearance): RenderScene =
  let
    pixelScale = figUiScale()
    hintingRevision = currentTextHintingRevision()
  if root.xCachedRenderScale != pixelScale or
      root.xCachedTextHintingRevision != hintingRevision:
    # Retained slots contain glyph images and offsets built for these settings.
    root.invalidateRenderCache()
  root.layoutSubtreeIfNeeded()
  if not root.xCachedRenderScene.isNil and root.xCachedRenderScene.frameGeneration() > 0 and
      vipNeedsDisplay notin root.xPrivProps and
      root.xCachedAppearanceGeneration == appearance.theme.generation():
    return root.xCachedRenderScene
  if root.xCachedRenderScene.isNil:
    root.xCachedRenderScene = newRenderScene()

  var
    frames: seq[RenderViewFrame]
    revisions: seq[DisplayRevisionSnapshot]
    scrollTargets: seq[View]
  root.xCachedRenderScene.collectRenderFrames(
    root, unsafeAddr appearance, frames, revisions, scrollTargets
  )
  let changed = root.xCachedRenderScene.reconcile(frames, DefaultDrawLevel)
  root.xCachedRenderScene.captureScrollCoverage(scrollTargets)
  for snapshot in revisions:
    snapshot.view.acknowledgeDisplayRevision(snapshot.revision)
  root.refreshDisplayStateSubtree()

  if changed:
    root.xCachedRenders = nil
    root.xPrivProps.excl vipHasCachedRenders
  root.xCachedRenderResources = root.xCachedRenderScene.renderResources()
  root.xCachedAppearanceGeneration = appearance.theme.generation()
  root.xCachedRenderScale = pixelScale
  root.xCachedTextHintingRevision = hintingRevision
  root.xCachedRenderScene

proc buildRenders*(root: View, appearance: Appearance): Renders =
  profileViewPhase(vppRenderBuild)
  let scene = root.updateRenderScene(appearance)
  if vipHasCachedRenders notin root.xPrivProps:
    root.xCachedRenders = scene.materialize()
    root.xPrivProps.incl vipHasCachedRenders
  scene.acknowledgeRenderGeneration(scene.frameGeneration())
  result = root.xCachedRenders

proc buildRenders*(root: View, theme: Theme): Renders =
  buildRenders(root, initAppearance(theme))

proc buildRenders*(root: View): Renders =
  buildRenders(root, root.effectiveAppearance())

proc buildRenderScene*(root: View, appearance: Appearance): RenderScene =
  ## Builds or incrementally updates `root`'s scene-local per-view render cache.
  ## Clean view contributions retain their fragments and do not invoke `draw`.
  root.updateRenderScene(appearance)

proc buildRenderScene*(root: View, theme: Theme): RenderScene =
  root.buildRenderScene(initAppearance(theme))

proc buildRenderScene*(root: View): RenderScene =
  root.buildRenderScene(root.effectiveAppearance())

proc renderResources*(root: View): RenderResourceManifest =
  if root.isNil:
    return nil
  root.xCachedRenderResources

proc captureRenderScene*(
    root: View, appearance: Appearance, excluded: seq[View] = @[]
): RenderScene =
  ## Captures an independent scene, optionally omitting subtrees without changing
  ## their layout or visibility. Use detached trees for speculative rendering.
  profileViewPhase(vppRenderCapture)
  root.layoutSubtreeIfNeeded()
  result = newRenderScene()
  var frames: seq[RenderViewFrame]
  var revisions: seq[DisplayRevisionSnapshot]
  var scrollTargets: seq[View]
  result.collectRenderFrames(
    root, unsafeAddr appearance, frames, revisions, scrollTargets, excluded = excluded
  )
  discard result.reconcile(frames, DefaultDrawLevel)
