## Retained, per-view render scenes built on FigDraw fragment attachments.
##
## Each visible view owns stable placement and content transform fragments. They
## keep frame and bounds-origin movement separate from replaceable drawing::
##
##   placement transform
##   +-- background/clip shell
##   |   +-- clipped content transform
##   |       +-- self drawing
##   |       +-- child placement transform
##   +-- escaped content transform
##       +-- escaped drawing
##
## Scrolling or moving an ancestor updates only placement transform nodes. It does
## not rebuild a descendant's drawing unless that drawing read changed
## `DrawContext.bounds` or `DrawContext.visibleRect` during capture. Explicit
## layers use equivalent layer-root transforms. Stable fragment IDs and nested
## attachments therefore survive placement-only updates.

import std/[hashes, tables]

import figdraw except parseSomePaint

import ./renderresources
import ../core/types

type
  RenderViewId* = distinct uint64
    ## Stable application-thread identity for a NimKit view.

  RenderScrollPosition* = object
    ## Absolute vertical scroll position, in clip-view coordinates.
    clipId*, documentId*: RenderViewId
    bounds*: Rect

  RenderScrollCoverage* = object
    ## Range of origins for which the retained drawing covers the viewport.
    position*: RenderScrollPosition
    minimumY*, maximumY*: float32

  RenderViewCacheKey* = object
    ## Drawing and placement inputs for one stable view identity.
    displayRevision*: uint64
    appearanceGeneration*: uint64
    frame*: Rect
    placement*: Point
    bounds*: Rect
    visibleRect*: Rect
    level*: ZLevel
    isRoot*: bool

  RenderLayerContribution* = object
    ## Root drawing emitted explicitly onto a layer by one view.
    level*: ZLevel
    contents*: RenderList

  RenderViewSlotFrame* = object
    ## One ordered, independently replaceable part of a view's own drawing.
    slotId*: RenderSlotId
    position*: RenderSlotPosition
    revision*: uint64
    captured*: bool
    contents*: RenderList
    escapedContents*: RenderList
    extraLayers*: seq[RenderLayerContribution]
    resources*: RenderResourceManifest
    usesBounds*: bool
    usesVisibleRect*: bool
    verticalBuffer*: float32

  RenderViewFrame* = object
    ## One visible view's changed placement and optional drawing contribution.
    viewId*: RenderViewId
    parentViewId*: RenderViewId
    cacheKey*: RenderViewCacheKey
    placementChanged*: bool
    captured*: bool
    placement*: Fig
    shell*: Fig
    contentTransform*: Fig
    escapedTransform*: Fig
    slots*: seq[RenderViewSlotFrame]

  ViewPlacement = object
    viewId: RenderViewId
    parentViewId: RenderViewId
    level: ZLevel

  ViewRenderSlotEntry = object
    position: RenderSlotPosition
    revision: uint64
    contents: RenderList
    escapedContents: RenderList
    extraLayers: seq[RenderLayerContribution]
    resources: RenderResourceManifest
    usesBounds: bool
    usesVisibleRect: bool
    verticalBuffer: float32
    handle: RenderFragmentHandle
    escapedHandle: RenderFragmentHandle
    extraHandles: Table[ZLevel, RenderFragmentHandle]
    changeGeneration: uint64

  ScrollDrawingDependency = enum
    sddBounds
    sddVisibleRect
    sddEscapedDrawing

  ViewRenderEntry = object
    capturedVisibleRect: Rect
    cacheKey: RenderViewCacheKey
    placement: Fig
    shell: Fig
    contentTransform: Fig
    escapedTransform: Fig
    slots: Table[RenderSlotId, ViewRenderSlotEntry]
    slotOrder: seq[RenderSlotId]
    placementHandle: RenderFragmentHandle
    placementCursor: RenderCursor
    shellHandle: RenderFragmentHandle
    shellCursor: RenderCursor
    contentHandle: RenderFragmentHandle
    contentCursor: RenderCursor
    escapedTransformHandle: RenderFragmentHandle
    escapedTransformCursor: RenderCursor
    externalParent: RenderViewId
    captureGeneration: uint64
    changeGeneration: uint64
    captureChangeGeneration: uint64
    scrollDependencies: set[ScrollDrawingDependency]
    scrollPadding: float32

  RenderSlotCacheState* = object
    ## Cached slot metadata used to plan a partial view recapture.
    slotId*: RenderSlotId
    position*: RenderSlotPosition
    revision*: uint64
    usesBounds*: bool
    usesVisibleRect*: bool
    verticalBuffer*: float32

  RetiredRenderResources = object
    releaseGeneration: uint64
    manifest: RenderResourceManifest

  RenderScene* = ref object
    ## Fragment-backed render state owned by one window/content render root.
    tree: RenderFragments
    rootLevels: seq[ZLevel]
    rootFragments: seq[RenderFragmentHandle]
    viewEntries: Table[RenderViewId, ViewRenderEntry]
    placements: seq[ViewPlacement]
    generation: uint64
    perViewMode: bool
    liveResources: RenderResourceManifest
    retiredResources: seq[RetiredRenderResources]
    identity: uint64
    baseLevel: ZLevel
    replicaMode: bool
    fullTransferGeneration: uint64
    placementOrderChangeGeneration: uint64
    scrollCoverage: seq[RenderScrollCoverage]

  RenderSceneUpdate* = object
    ## Move-only cumulative update for a renderer-owned scene replica.
    ##
    ## The placement order is included only when it changed after
    ## `baseGeneration`. Only changed contributions carry drawing payloads.
    ## Placement-only changes carry cache keys and update retained transform nodes.
    ## A full update carries every payload and acts as an ordering barrier.
    sceneIdentity: uint64
    baseGeneration: uint64
    generation: uint64
    full: bool
    baseLevel: ZLevel
    placementOrderChanged: bool
    totalViewCount: Natural
    placements: seq[ViewPlacement]
    frames: seq[RenderViewFrame]
    resources: RenderResourceSnapshot
    scrollCoverage: seq[RenderScrollCoverage]

var
  renderViewIdCounter: uint64
  renderSceneIdCounter: uint64

proc `=copy`*(destination: var RenderSceneUpdate, source: RenderSceneUpdate) {.error.}
proc `=dup`*(source: RenderSceneUpdate): RenderSceneUpdate {.error.}

func `==`*(a, b: RenderViewId): bool {.borrow.}
func hash*(id: RenderViewId): Hash {.borrow.}

proc advance(value: var uint64) =
  inc value
  if value == 0:
    value = 1

proc nextRenderViewId*(): RenderViewId =
  ## Allocates an identity on NimKit's application thread.
  renderViewIdCounter.advance()
  renderViewIdCounter.RenderViewId

proc nextRenderSceneId(): uint64 =
  renderSceneIdCounter.advance()
  renderSceneIdCounter

proc initRenderScene(identity: uint64): RenderScene =
  RenderScene(
    tree: newRenderFragments(),
    viewEntries: initTable[RenderViewId, ViewRenderEntry](),
    identity: identity,
  )

proc newRenderScene*(): RenderScene =
  initRenderScene(nextRenderSceneId())

proc newRenderSceneReplica*(): RenderScene =
  ## Creates renderer-owned storage whose application identity comes from updates.
  result = initRenderScene(0)
  result.replicaMode = true

proc copyRenderList(list: RenderList): RenderList =
  ## Copies the node storage for the renderer. FigDraw keeps glyph, rune and
  ## drawable payloads in atomically refcounted, copy-on-write boxes, so the
  ## copies share them safely across threads without deep isolation.
  result.nodes = newSeqOfCap[Fig](list.nodes.len)
  for node in list.nodes:
    result.nodes.add node
  result.rootIds = newSeqOfCap[FigIdx](list.rootIds.len)
  for root in list.rootIds:
    result.rootIds.add root

proc nodeRenderList(node: Fig): RenderList =
  discard result.addRoot(node)

proc buildFragmentTree(
    renders: Renders
): tuple[tree: RenderFragments, levels: seq[ZLevel], roots: seq[RenderFragmentHandle]] =
  if renders.isNil:
    raise newException(ValueError, "cannot build a render scene from nil Renders")

  result.tree = newRenderFragments()
  for level, list in renders.pairs():
    result.levels.add level
    result.roots.add result.tree.attachRootFragment(level, 0, list.copyRenderList())

proc replaceContents*(
    scene: RenderScene,
    renders: Renders,
    resources: RenderResourceManifest,
    seenViews: openArray[RenderViewId],
) =
  ## Installs a validated monolithic build as a fragment snapshot.
  ##
  ## This compatibility path deliberately discards per-view cache entries. The
  ## next incremental reconciliation will capture scene-local contributions.
  if scene.isNil:
    raise newException(ValueError, "cannot update a nil render scene")

  let built = renders.buildFragmentTree()
  var nextGeneration = scene.generation
  nextGeneration.advance()

  var nextEntries = initTable[RenderViewId, ViewRenderEntry]()
  for id in seenViews:
    if id.uint64 == 0:
      raise newException(ValueError, "render scene received an invalid view identity")
    nextEntries[id] = ViewRenderEntry()

  if not scene.liveResources.isNil and scene.liveResources != resources:
    scene.retiredResources.add RetiredRenderResources(
      releaseGeneration: nextGeneration, manifest: scene.liveResources
    )

  if not scene.perViewMode and scene.rootLevels == built.levels and
      scene.rootFragments.len == built.roots.len:
    var nextRoots = newSeqOfCap[RenderFragmentHandle](scene.rootFragments.len)
    for index, level in built.levels:
      nextRoots.add scene.tree.replaceFragment(
        scene.rootFragments[index], renders.layers[level].copyRenderList()
      )
    scene.rootFragments = move nextRoots
  else:
    scene.tree = built.tree
    scene.rootLevels = built.levels
    scene.rootFragments = built.roots
  scene.viewEntries = move nextEntries
  scene.placements.setLen(0)
  scene.scrollCoverage.setLen(0)
  scene.generation = nextGeneration
  scene.perViewMode = false
  scene.liveResources = resources

proc requiresFullViewCapture*(
    scene: RenderScene, viewId: RenderViewId, cacheKey: RenderViewCacheKey
): bool =
  ## Reports whether every drawing slot must be recaptured for this view.
  if scene.isNil or not scene.perViewMode or viewId notin scene.viewEntries:
    return true
  let cached = scene.viewEntries[viewId].cacheKey
  cached.appearanceGeneration != cacheKey.appearanceGeneration or
    cached.frame.size != cacheKey.frame.size or
    cached.bounds.size != cacheKey.bounds.size or cached.level != cacheKey.level or
    cached.isRoot != cacheKey.isRoot

proc viewSlotCacheStates*(
    scene: RenderScene, viewId: RenderViewId
): seq[RenderSlotCacheState] =
  ## Returns slot revisions in their current drawing order.
  if scene.isNil or not scene.perViewMode or viewId notin scene.viewEntries:
    return
  let entry = addr scene.viewEntries[viewId]
  result = newSeqOfCap[RenderSlotCacheState](entry[].slotOrder.len)
  for slotId in entry[].slotOrder:
    let slot = addr entry[].slots[slotId]
    result.add RenderSlotCacheState(
      slotId: slotId,
      position: slot[].position,
      revision: slot[].revision,
      usesBounds: slot[].usesBounds,
      usesVisibleRect: slot[].usesVisibleRect,
      verticalBuffer: slot[].verticalBuffer,
    )

func geometryChanged(
    slot: ViewRenderSlotEntry, cached, current: RenderViewCacheKey
): bool =
  (slot.usesBounds and cached.bounds != current.bounds) or
    (slot.usesVisibleRect and cached.visibleRect != current.visibleRect)

proc forcedGeometrySlots*(
    scene: RenderScene, viewId: RenderViewId, cacheKey: RenderViewCacheKey
): seq[RenderSlotId] =
  ## Returns slots whose drawing read bounds or a visible rectangle that changed.
  if scene.isNil or not scene.perViewMode or viewId notin scene.viewEntries:
    return
  let entry = addr scene.viewEntries[viewId]
  # Even a partial redraw enumerates all line slots. Refresh buffered slots
  # together so their coverage stays anchored to the same captured viewport.
  if entry[].cacheKey.bounds == cacheKey.bounds and
      entry[].capturedVisibleRect == cacheKey.visibleRect:
    return
  for slotId in entry[].slotOrder:
    let slot = addr entry[].slots[slotId]
    if slot[].geometryChanged(entry[].cacheKey, cacheKey) or (
      slot[].verticalBuffer > 0 and entry[].capturedVisibleRect != cacheKey.visibleRect
    ):
      result.add slotId

proc needsViewCapture*(
    scene: RenderScene, viewId: RenderViewId, cacheKey: RenderViewCacheKey
): bool =
  ## Reports whether this scene needs at least one current drawing slot.
  if scene.requiresFullViewCapture(viewId, cacheKey):
    return true
  let entry = addr scene.viewEntries[viewId]
  if entry[].cacheKey.displayRevision != cacheKey.displayRevision:
    return true
  if entry[].cacheKey.bounds != cacheKey.bounds or
      entry[].cacheKey.visibleRect != cacheKey.visibleRect:
    for slotId in entry[].slotOrder:
      let slot = addr entry[].slots[slotId]
      if slot[].geometryChanged(entry[].cacheKey, cacheKey):
        return true
      if slot[].verticalBuffer > 0:
        # The placement key advances on every scroll, the buffer only on draw.
        let previous = entry[].capturedVisibleRect
        if previous.size != cacheKey.visibleRect.size or
            previous.x != cacheKey.visibleRect.x or
            abs(previous.y - cacheKey.visibleRect.y) > slot[].verticalBuffer:
          return true

proc needsViewPlacementUpdate*(
    scene: RenderScene, viewId: RenderViewId, cacheKey: RenderViewCacheKey
): bool =
  ## Reports whether the view's retained transform placement changed.
  if scene.isNil or not scene.perViewMode or viewId notin scene.viewEntries:
    return true
  let
    entry = addr scene.viewEntries[viewId]
    cached = entry[].cacheKey
  if cached.placement != cacheKey.placement or
      cached.bounds.origin != cacheKey.bounds.origin:
    return true
  # Ordinary children inherit their ancestor's transform. Only explicit layer
  # roots encode an absolute origin of their own.
  if cached.frame.origin != cacheKey.frame.origin:
    for slotId in entry[].slotOrder:
      if entry[].slots[slotId].extraLayers.len > 0:
        return true

proc externalParent(
    frame: RenderViewFrame, levels: Table[RenderViewId, ZLevel]
): RenderViewId =
  if frame.parentViewId.uint64 == 0 or levels[frame.parentViewId] != frame.cacheKey.level:
    return 0.RenderViewId
  frame.parentViewId

proc validateFrames(frames: openArray[RenderViewFrame]) =
  var levels = initTable[RenderViewId, ZLevel]()
  for frame in frames:
    if frame.viewId.uint64 == 0:
      raise newException(ValueError, "render frame received an invalid view identity")
    if frame.viewId in levels:
      raise newException(ValueError, "render frame contains a duplicate view identity")
    if frame.parentViewId.uint64 != 0 and frame.parentViewId notin levels:
      raise newException(ValueError, "render frame parent must precede its child")
    var slots = initTable[RenderSlotId, bool]()
    for slot in frame.slots:
      if slot.slotId in slots:
        raise newException(ValueError, "render frame contains a duplicate slot")
      slots[slot.slotId] = true
    levels[frame.viewId] = frame.cacheKey.level

proc nextPlacements(frames: openArray[RenderViewFrame]): seq[ViewPlacement] =
  result = newSeqOfCap[ViewPlacement](frames.len)
  for frame in frames:
    result.add ViewPlacement(
      viewId: frame.viewId,
      parentViewId: frame.parentViewId,
      level: frame.cacheKey.level,
    )

proc containsLevel(levels: openArray[ZLevel], level: ZLevel): bool =
  for candidate in levels:
    if candidate == level:
      return true

proc sameLayerShape(
    cached: openArray[RenderLayerContribution],
    captured: openArray[RenderLayerContribution],
): bool =
  if cached.len != captured.len:
    return false
  for index, layer in cached:
    if layer.level != captured[index].level:
      return false
  true

proc desiredLevels(
    scene: RenderScene, frames: openArray[RenderViewFrame], baseLevel: ZLevel
): seq[ZLevel] =
  result.add baseLevel
  for frame in frames:
    if not result.containsLevel(frame.cacheKey.level):
      result.add frame.cacheKey.level
    let entry = addr scene.viewEntries[frame.viewId]
    for slotId in entry[].slotOrder:
      for extra in entry[].slots[slotId].extraLayers:
        if not result.containsLevel(extra.level):
          result.add extra.level

proc attachRoot(
    scene: RenderScene, level: ZLevel, contents: var RenderList
): RenderFragmentHandle =
  if scene.replicaMode:
    scene.tree.attachRootFragment(level, 0, move contents)
  else:
    scene.tree.attachRootFragment(level, 0, contents.copyRenderList())

proc attachChild(
    scene: RenderScene, parent: RenderCursor, contents: var RenderList
): RenderFragmentHandle =
  if scene.replicaMode:
    scene.tree.attachChildFragment(parent, 0, move contents)
  else:
    scene.tree.attachChildFragment(parent, 0, contents.copyRenderList())

proc attachViewEntry(
    scene: RenderScene, entry: var ViewRenderEntry, parent: RenderViewId
) =
  var placementList = entry.placement.nodeRenderList()
  if parent.uint64 == 0:
    entry.placementHandle = scene.attachRoot(entry.cacheKey.level, placementList)
  else:
    entry.placementHandle =
      scene.attachChild(scene.viewEntries[parent].contentCursor, placementList)

  let roots = scene.tree.fragmentRoots(entry.placementHandle)
  if roots.len != 1:
    raise newException(
      ValueError, "a view placement fragment must contain exactly one root"
    )
  entry.placementCursor = roots[0]

  var shellList = entry.shell.nodeRenderList()
  entry.shellHandle = scene.attachChild(entry.placementCursor, shellList)
  let shellRoots = scene.tree.fragmentRoots(entry.shellHandle)
  if shellRoots.len != 1:
    raise
      newException(ValueError, "a view shell fragment must contain exactly one root")
  entry.shellCursor = shellRoots[0]

  var contentList = entry.contentTransform.nodeRenderList()
  entry.contentHandle = scene.attachChild(entry.shellCursor, contentList)
  let contentRoots = scene.tree.fragmentRoots(entry.contentHandle)
  if contentRoots.len != 1:
    raise
      newException(ValueError, "a view content fragment must contain exactly one root")
  entry.contentCursor = contentRoots[0]

  var escapedTransformList = entry.escapedTransform.nodeRenderList()
  entry.escapedTransformHandle =
    scene.attachChild(entry.placementCursor, escapedTransformList)
  let escapedTransformRoots = scene.tree.fragmentRoots(entry.escapedTransformHandle)
  if escapedTransformRoots.len != 1:
    raise newException(
      ValueError, "an escaped content fragment must contain exactly one root"
    )
  entry.escapedTransformCursor = escapedTransformRoots[0]
  for slotId in entry.slotOrder:
    let slot = addr entry.slots[slotId]
    slot[].handle = scene.attachChild(entry.contentCursor, slot[].contents)
    slot[].escapedHandle =
      scene.attachChild(entry.escapedTransformCursor, slot[].escapedContents)
    # A rebuild invalidates old handles. Most slots never draw on another layer.
    reset(slot[].extraHandles)
    for extra in slot[].extraLayers.mitems:
      slot[].extraHandles[extra.level] = scene.attachRoot(extra.level, extra.contents)
  entry.externalParent = parent

proc detachEntry(scene: RenderScene, entry: ViewRenderEntry) =
  for slotId in entry.slotOrder:
    let slot = entry.slots[slotId]
    for _, handle in slot.extraHandles:
      if scene.tree.isValid(handle):
        scene.tree.removeFragment(handle)
  if scene.tree.isValid(entry.placementHandle):
    scene.tree.removeFragment(entry.placementHandle)

proc rebuildTree(
    scene: RenderScene, frames: openArray[RenderViewFrame], levels: seq[ZLevel]
) =
  scene.tree = newRenderFragments()
  scene.rootLevels = levels
  scene.rootFragments.setLen(0)

  var viewLevels = initTable[RenderViewId, ZLevel]()
  for frame in frames:
    viewLevels[frame.viewId] = frame.cacheKey.level
  for frame in frames:
    let entry = addr scene.viewEntries[frame.viewId]
    scene.attachViewEntry(entry[], frame.externalParent(viewLevels))

proc refreshPlacementNodes(entry: var ViewRenderEntry, cacheKey: RenderViewCacheKey) =
  entry.cacheKey = cacheKey
  entry.placement.transform.translation =
    vec2(cacheKey.placement.x, cacheKey.placement.y)
  let contentTranslation = cacheKey.bounds.origin
  entry.contentTransform.transform.translation =
    vec2(-contentTranslation.x, -contentTranslation.y)
  entry.escapedTransform.transform.translation =
    entry.contentTransform.transform.translation
  for slotId in entry.slotOrder:
    for extra in entry.slots[slotId].extraLayers.mitems:
      # Renderer replicas move drawing storage into the fragment tree.
      if extra.contents.nodes.len == 0:
        continue
      if extra.contents.rootIds.len != 1:
        raise newException(ValueError, "an extra-layer placement must have one root")
      let root = extra.contents.rootIds[0]
      if extra.contents.nodes[root.int].kind != nkTransform:
        raise
          newException(ValueError, "an extra-layer placement root must be a transform")
      extra.contents.nodes[root.int].transform.translation = vec2(
        cacheKey.frame.origin.x - cacheKey.bounds.origin.x,
        cacheKey.frame.origin.y - cacheKey.bounds.origin.y,
      )

proc updateLayerPlacements(scene: RenderScene, entry: var ViewRenderEntry) =
  for slotId in entry.slotOrder:
    let slot = addr entry.slots[slotId]
    for extra in slot[].extraLayers:
      let roots = scene.tree.fragmentRoots(slot[].extraHandles[extra.level])
      if roots.len != 1:
        raise newException(ValueError, "an extra-layer fragment must have one root")
      var transform = scene.tree[roots[0]]
      transform.transform.translation = vec2(
        entry.cacheKey.frame.origin.x - entry.cacheKey.bounds.origin.x,
        entry.cacheKey.frame.origin.y - entry.cacheKey.bounds.origin.y,
      )
      scene.tree.updateNode(roots[0], transform)

proc updatePlacementEntry(scene: RenderScene, entry: var ViewRenderEntry) =
  scene.tree.updateNode(entry.placementCursor, entry.placement)
  scene.tree.updateNode(entry.contentCursor, entry.contentTransform)
  scene.tree.updateNode(entry.escapedTransformCursor, entry.escapedTransform)
  scene.updateLayerPlacements(entry)

proc restrictScrollCoverage*(
    scene: RenderScene,
    coverage: var RenderScrollCoverage,
    viewId: RenderViewId,
    parentId: RenderViewId,
    extent, visible: Rect,
    contentOrigin: Point,
): bool =
  ## Intersects the clip's range with geometry captured for one descendant.
  let entry = addr scene.viewEntries[viewId]
  let clip = coverage.position.clipId == viewId
  if entry[].cacheKey.visibleRect != visible or
      {sddVisibleRect, sddEscapedDrawing} * entry[].scrollDependencies != {} or (
    if clip: sddBounds in entry[].scrollDependencies or entry[].scrollPadding > 0
    else: entry[].externalParent != parentId
  ):
    return false
  let padding = entry[].scrollPadding
  if padding > 0:
    let
      captured = entry[].capturedVisibleRect
      top = contentOrigin.y + captured.minY - padding
      bottom = contentOrigin.y + captured.maxY + padding
    if extent.minY < top:
      coverage.minimumY = max(coverage.minimumY, top)
    if extent.maxY > bottom:
      coverage.maximumY = min(coverage.maximumY, bottom - coverage.position.bounds.h)
  true

proc setScrollCoverage*(scene: RenderScene, coverage: sink seq[RenderScrollCoverage]) =
  scene.scrollCoverage = coverage

proc coversScrollPosition*(scene: RenderScene, position: RenderScrollPosition): bool =
  if scene.isNil:
    return
  for coverage in scene.scrollCoverage:
    if coverage.position.clipId == position.clipId:
      return
        coverage.position.documentId == position.documentId and
        coverage.position.bounds.size == position.bounds.size and
        coverage.position.bounds.x == position.bounds.x and
        position.bounds.y >= coverage.minimumY and position.bounds.y <= coverage.maximumY

proc hasCanonicalScrollPosition*(
    scene: RenderScene, position: RenderScrollPosition
): bool =
  not scene.isNil and position.clipId in scene.viewEntries and
    scene.viewEntries[position.clipId].cacheKey.bounds == position.bounds

proc setCompositorScrollPosition*(
    scene: RenderScene, position: RenderScrollPosition
): bool {.discardable.} =
  ## Updates only the renderer-local clipped transform. Keep the canonical
  ## cache key and node intact for cumulative application-thread updates.
  if not scene.replicaMode or not scene.coversScrollPosition(position):
    return
  let entry = addr scene.viewEntries[position.clipId]
  var transform = entry[].contentTransform
  transform.transform.translation = vec2(-position.bounds.x, -position.bounds.y)
  scene.tree.updateNode(entry[].contentCursor, transform)
  true

proc resetCompositorScrollPosition*(scene: RenderScene, clipId: RenderViewId) =
  if not scene.isNil and clipId in scene.viewEntries:
    let entry = addr scene.viewEntries[clipId]
    scene.tree.updateNode(entry[].contentCursor, entry[].contentTransform)

proc updateCapturedSlot(scene: RenderScene, slot: var ViewRenderSlotEntry) =
  if scene.replicaMode:
    slot.handle = scene.tree.replaceFragment(slot.handle, move slot.contents)
    slot.escapedHandle =
      scene.tree.replaceFragment(slot.escapedHandle, move slot.escapedContents)
  else:
    slot.handle =
      scene.tree.replaceFragment(slot.handle, slot.contents.copyRenderList())
    slot.escapedHandle = scene.tree.replaceFragment(
      slot.escapedHandle, slot.escapedContents.copyRenderList()
    )

  if slot.extraLayers.len == 0 and slot.extraHandles.len == 0:
    return
  var retained = initTable[ZLevel, bool](slot.extraLayers.len)
  for extra in slot.extraLayers.mitems:
    retained[extra.level] = true
    if extra.level in slot.extraHandles:
      if scene.replicaMode:
        slot.extraHandles[extra.level] = scene.tree.replaceFragment(
          slot.extraHandles[extra.level], move extra.contents
        )
      else:
        slot.extraHandles[extra.level] = scene.tree.replaceFragment(
          slot.extraHandles[extra.level], extra.contents.copyRenderList()
        )
    else:
      slot.extraHandles[extra.level] = scene.attachRoot(extra.level, extra.contents)

  var removed: seq[ZLevel]
  for level in slot.extraHandles.keys:
    if level notin retained:
      removed.add level
  for level in removed:
    let handle = slot.extraHandles[level]
    if scene.tree.isValid(handle):
      scene.tree.removeFragment(handle)
    slot.extraHandles.del(level)

proc updateCapturedEntry(
    scene: RenderScene,
    entry: var ViewRenderEntry,
    capturedSlots: openArray[RenderSlotId],
) =
  scene.tree.updateNode(entry.placementCursor, entry.placement)
  scene.tree.updateNode(entry.shellCursor, entry.shell)
  scene.tree.updateNode(entry.contentCursor, entry.contentTransform)
  scene.tree.updateNode(entry.escapedTransformCursor, entry.escapedTransform)
  for slotId in capturedSlots:
    scene.updateCapturedSlot(entry.slots[slotId])
  scene.updateLayerPlacements(entry)

proc moveViewEntry(
    scene: RenderScene, entry: var ViewRenderEntry, parent: RenderViewId
) =
  if entry.externalParent == parent:
    return
  if parent.uint64 == 0:
    entry.placementHandle =
      scene.tree.moveFragmentToRoot(entry.placementHandle, entry.cacheKey.level, 0)
  else:
    let parentCursor = scene.viewEntries[parent].contentCursor
    entry.placementHandle =
      scene.tree.moveFragment(entry.placementHandle, parentCursor, 0)
  entry.externalParent = parent

proc reconcileOrders(
    scene: RenderScene,
    frames: openArray[RenderViewFrame],
    levels: openArray[ZLevel],
    placementsChanged: bool,
) =
  var
    viewLevels = initTable[RenderViewId, ZLevel]()
    childOrders = initTable[RenderViewId, seq[RenderFragmentHandle]]()
    rootOrders = initTable[ZLevel, seq[RenderFragmentHandle]]()

  for level in levels:
    rootOrders[level] = @[]
  for frame in frames:
    viewLevels[frame.viewId] = frame.cacheKey.level
    # When scrolling replaces just the buffered line slots, other views
    # keep both their slot order and their child placement order.
    if not placementsChanged and not frame.captured:
      continue
    childOrders[frame.viewId] = @[]
    let entry = addr scene.viewEntries[frame.viewId]
    for slotId in entry[].slotOrder:
      if entry[].slots[slotId].position == rspBeforeSubviews:
        childOrders[frame.viewId].add entry[].slots[slotId].handle

  for frame in frames:
    let
      entry = addr scene.viewEntries[frame.viewId]
      parent = frame.externalParent(viewLevels)
    if parent.uint64 == 0:
      rootOrders[frame.cacheKey.level].add entry[].placementHandle
    elif parent in childOrders:
      childOrders[parent].add entry[].placementHandle
    for slotId in entry[].slotOrder:
      let slot = addr entry[].slots[slotId]
      for extra in slot[].extraLayers:
        rootOrders[extra.level].add slot[].extraHandles[extra.level]

  for frame in frames:
    if frame.viewId notin childOrders:
      continue
    let entry = addr scene.viewEntries[frame.viewId]
    var escapedOrder: seq[RenderFragmentHandle]
    for slotId in entry[].slotOrder:
      let slot = addr entry[].slots[slotId]
      if slot[].position == rspAfterSubviews:
        childOrders[frame.viewId].add slot[].handle
      escapedOrder.add slot[].escapedHandle
    scene.tree.reorderChildFragments(
      entry[].placementCursor, [entry[].shellHandle, entry[].escapedTransformHandle]
    )
    scene.tree.reorderChildFragments(entry[].shellCursor, [entry[].contentHandle])
    scene.tree.reorderChildFragments(entry[].contentCursor, childOrders[frame.viewId])
    scene.tree.reorderChildFragments(entry[].escapedTransformCursor, escapedOrder)
  scene.rootFragments.setLen(0)
  for level in levels:
    scene.tree.reorderRootFragments(level, rootOrders[level])
    scene.rootFragments.add rootOrders[level]

proc mergeEntryResources(
    scene: RenderScene, frames: openArray[RenderViewFrame]
): RenderResourceManifest =
  result = initRenderResourceManifest()
  for frame in frames:
    let entry = addr scene.viewEntries[frame.viewId]
    for slotId in entry[].slotOrder:
      result.addResources(entry[].slots[slotId].resources)

proc detachSlot(scene: RenderScene, slot: ViewRenderSlotEntry) =
  for _, handle in slot.extraHandles:
    if scene.tree.isValid(handle):
      scene.tree.removeFragment(handle)
  if scene.tree.isValid(slot.handle):
    scene.tree.removeFragment(slot.handle)
  if scene.tree.isValid(slot.escapedHandle):
    scene.tree.removeFragment(slot.escapedHandle)

proc attachEmptySlot(
    scene: RenderScene, entry: var ViewRenderEntry, slotId: RenderSlotId
) =
  let slot = addr entry.slots[slotId]
  var contents = RenderList()
  slot[].handle = scene.attachChild(entry.contentCursor, contents)
  var escaped = RenderList()
  slot[].escapedHandle = scene.attachChild(entry.escapedTransformCursor, escaped)

proc frameSlotIds(frame: RenderViewFrame): seq[RenderSlotId] =
  result = newSeqOfCap[RenderSlotId](frame.slots.len)
  for slot in frame.slots:
    result.add slot.slotId

proc capturedSlotIds(frame: RenderViewFrame): seq[RenderSlotId] =
  for slot in frame.slots:
    if slot.captured:
      result.add slot.slotId

proc reconcile*(
    scene: RenderScene, frames: var seq[RenderViewFrame], baseLevel: ZLevel
): bool {.discardable.} =
  ## Reconciles one frame while retaining clean per-view drawing fragments.
  ##
  ## `frames` must be in depth-first view order, with parents before children.
  ## A captured entry atomically updates only its changed named slots. Placement-
  ## only entries update retained transforms. Clean entries only participate in
  ## ordering.
  if scene.isNil:
    raise newException(ValueError, "cannot update a nil render scene")
  frames.validateFrames()

  let
    placements = frames.nextPlacements()
    placementOrderChanged = not scene.perViewMode or placements != scene.placements
  var
    topologyChanged = placementOrderChanged
    changed = topologyChanged
    levelChanged = false
    seen = initTable[RenderViewId, bool]()
    changedViews: seq[RenderViewId]
    capturedViews: seq[RenderViewId]
    addedSlots = initTable[RenderViewId, seq[RenderSlotId]]()
    removedSlots = initTable[RenderViewId, seq[RenderSlotId]]()

  for frame in frames.mitems:
    seen[frame.viewId] = true
    let existed = frame.viewId in scene.viewEntries and scene.perViewMode
    if not existed and not frame.captured:
      raise newException(ValueError, "a new render view must include a capture")
    if frame.captured and not frame.placementChanged:
      raise newException(ValueError, "a captured render view must include placement")
    if not existed:
      topologyChanged = true
    if existed and scene.viewEntries[frame.viewId].cacheKey.level != frame.cacheKey.level:
      levelChanged = true

    if not existed:
      # Size the first allocation for the captured slots. The table can grow
      # as more lines enter the viewport.
      scene.viewEntries[frame.viewId] = ViewRenderEntry(
        slots: initTable[RenderSlotId, ViewRenderSlotEntry](frame.slots.len)
      )
    let entry = addr scene.viewEntries[frame.viewId]
    if frame.captured:
      let nextSlotOrder = frame.frameSlotIds()
      if existed and entry[].slotOrder != nextSlotOrder:
        topologyChanged = true
      if existed:
        for slotId in entry[].slotOrder:
          if slotId notin nextSlotOrder:
            removedSlots.mgetOrPut(frame.viewId, @[]).add slotId
        for slot in frame.slots:
          if slot.slotId notin entry[].slots:
            if not slot.captured:
              raise newException(ValueError, "a new render slot must include a capture")
            addedSlots.mgetOrPut(frame.viewId, @[]).add slot.slotId
          else:
            let cachedSlot = addr entry[].slots[slot.slotId]
            if cachedSlot[].position != slot.position or
                slot.captured and
                not cachedSlot[].extraLayers.sameLayerShape(slot.extraLayers):
              topologyChanged = true
      else:
        for slot in frame.slots:
          if not slot.captured:
            raise newException(ValueError, "a new render view needs every slot capture")

      entry[].capturedVisibleRect = frame.cacheKey.visibleRect
      entry[].cacheKey = frame.cacheKey
      entry[].placement = move frame.placement
      entry[].shell = move frame.shell
      entry[].contentTransform = move frame.contentTransform
      entry[].escapedTransform = move frame.escapedTransform
      entry[].slotOrder = nextSlotOrder
      entry[].scrollDependencies = {}
      entry[].scrollPadding = 0
      for slot in frame.slots.mitems:
        if slot.slotId notin entry[].slots:
          entry[].slots[slot.slotId] = ViewRenderSlotEntry()
        let cachedSlot = addr entry[].slots[slot.slotId]
        cachedSlot[].position = slot.position
        cachedSlot[].revision = slot.revision
        if slot.captured:
          cachedSlot[].contents = move slot.contents
          cachedSlot[].escapedContents = move slot.escapedContents
          cachedSlot[].extraLayers = move slot.extraLayers
          cachedSlot[].resources = move slot.resources
          cachedSlot[].usesBounds = slot.usesBounds
          cachedSlot[].usesVisibleRect = slot.usesVisibleRect
          cachedSlot[].verticalBuffer = slot.verticalBuffer
        if cachedSlot[].usesBounds:
          entry[].scrollDependencies.incl sddBounds
        if cachedSlot[].usesVisibleRect:
          entry[].scrollDependencies.incl sddVisibleRect
        if cachedSlot[].escapedContents.nodes.len > 0 or cachedSlot[].extraLayers.len > 0:
          entry[].scrollDependencies.incl sddEscapedDrawing
        let padding = cachedSlot[].verticalBuffer
        if padding > 0 and
            (entry[].scrollPadding == 0 or padding < entry[].scrollPadding):
          entry[].scrollPadding = padding
      entry[].refreshPlacementNodes(frame.cacheKey)
      entry[].captureGeneration.advance()
      capturedViews.add frame.viewId
      changedViews.add frame.viewId
      changed = true
    elif frame.placementChanged:
      entry[].refreshPlacementNodes(frame.cacheKey)
      changedViews.add frame.viewId
      changed = true
    elif entry[].cacheKey != frame.cacheKey:
      if scene.needsViewCapture(frame.viewId, frame.cacheKey) or
          scene.needsViewPlacementUpdate(frame.viewId, frame.cacheKey):
        raise newException(ValueError, "a changed render view must include an update")
      # Keep clipping and absolute geometry current for the next capture without
      # rewriting descendant transforms that already inherit this movement.
      entry[].cacheKey = frame.cacheKey

  var removed: seq[RenderViewId]
  for viewId in scene.viewEntries.keys:
    if viewId notin seen:
      removed.add viewId
  if removed.len > 0:
    changed = true
    topologyChanged = true

  let levels = scene.desiredLevels(frames, baseLevel)
  let rebuild = not scene.perViewMode or levelChanged or levels != scene.rootLevels
  if not changed and not rebuild:
    return false

  var nextGeneration = scene.generation
  nextGeneration.advance()

  for viewId in changedViews:
    scene.viewEntries[viewId].changeGeneration = nextGeneration
  for viewId in capturedViews:
    scene.viewEntries[viewId].captureChangeGeneration = nextGeneration
  for frame in frames:
    if frame.captured:
      for slot in frame.slots:
        if slot.captured:
          scene.viewEntries[frame.viewId].slots[slot.slotId].changeGeneration =
            nextGeneration
  if rebuild:
    scene.fullTransferGeneration = nextGeneration
  if placementOrderChanged:
    scene.placementOrderChangeGeneration = nextGeneration

  if rebuild:
    for viewId, slotIds in removedSlots:
      for slotId in slotIds:
        scene.viewEntries[viewId].slots.del(slotId)
    for viewId in removed:
      scene.viewEntries.del(viewId)
    scene.rebuildTree(frames, levels)
  else:
    for viewId, slotIds in removedSlots:
      for slotId in slotIds:
        scene.detachSlot(scene.viewEntries[viewId].slots[slotId])
        scene.viewEntries[viewId].slots.del(slotId)
    for viewId, slotIds in addedSlots:
      for slotId in slotIds:
        scene.attachEmptySlot(scene.viewEntries[viewId], slotId)

    if topologyChanged:
      var viewLevels = initTable[RenderViewId, ZLevel]()
      for frame in frames:
        viewLevels[frame.viewId] = frame.cacheKey.level
      for frame in frames:
        let entry = addr scene.viewEntries[frame.viewId]
        if not scene.tree.isValid(entry[].placementHandle):
          scene.attachViewEntry(entry[], frame.externalParent(viewLevels))
        else:
          scene.moveViewEntry(entry[], frame.externalParent(viewLevels))
          if frame.captured:
            scene.updateCapturedEntry(entry[], frame.capturedSlotIds())
          elif frame.placementChanged:
            scene.updatePlacementEntry(entry[])
    else:
      for frame in frames:
        if frame.captured:
          scene.updateCapturedEntry(
            scene.viewEntries[frame.viewId], frame.capturedSlotIds()
          )
        elif frame.placementChanged:
          scene.updatePlacementEntry(scene.viewEntries[frame.viewId])

    for viewId in removed:
      scene.detachEntry(scene.viewEntries[viewId])
      scene.viewEntries.del(viewId)

  if rebuild or topologyChanged:
    scene.reconcileOrders(frames, levels, rebuild or placementOrderChanged)
  # Replicas receive a separate resource snapshot. Their slots carry no
  # manifests and only the application scene receives acknowledgements.
  if not scene.replicaMode and
      (not scene.perViewMode or capturedViews.len > 0 or removed.len > 0):
    let resources = scene.mergeEntryResources(frames)
    if not scene.liveResources.isNil:
      scene.retiredResources.add RetiredRenderResources(
        releaseGeneration: nextGeneration, manifest: scene.liveResources
      )
    scene.liveResources = resources
  scene.placements = placements
  scene.rootLevels = levels
  scene.baseLevel = baseLevel
  scene.generation = nextGeneration
  scene.perViewMode = true
  true

proc copyLayerContributions(
    layers: openArray[RenderLayerContribution]
): seq[RenderLayerContribution] =
  result = newSeqOfCap[RenderLayerContribution](layers.len)
  for layer in layers:
    result.add RenderLayerContribution(
      level: layer.level, contents: layer.contents.copyRenderList()
    )

proc transferFrame(
    entry: ViewRenderEntry,
    placement: ViewPlacement,
    placementChanged: bool,
    acknowledgedGeneration: uint64,
    full: bool,
): RenderViewFrame =
  let captured = full or entry.captureChangeGeneration > acknowledgedGeneration
  result = RenderViewFrame(
    viewId: placement.viewId,
    parentViewId: placement.parentViewId,
    cacheKey: entry.cacheKey,
    placementChanged: placementChanged,
    captured: captured,
  )
  if captured:
    result.placement = entry.placement
    result.shell = entry.shell
    result.contentTransform = entry.contentTransform
    result.escapedTransform = entry.escapedTransform
    result.slots = newSeqOfCap[RenderViewSlotFrame](entry.slotOrder.len)
    for slotId in entry.slotOrder:
      let slot = entry.slots[slotId]
      let slotCaptured = full or slot.changeGeneration > acknowledgedGeneration
      var frameSlot = RenderViewSlotFrame(
        slotId: slotId,
        position: slot.position,
        revision: slot.revision,
        captured: slotCaptured,
        usesBounds: slot.usesBounds,
        usesVisibleRect: slot.usesVisibleRect,
        verticalBuffer: slot.verticalBuffer,
      )
      if slotCaptured:
        frameSlot.contents = slot.contents.copyRenderList()
        frameSlot.escapedContents = slot.escapedContents.copyRenderList()
        frameSlot.extraLayers = slot.extraLayers.copyLayerContributions()
      result.slots.add move frameSlot

proc newRenderSceneUpdate*(
    scene: RenderScene,
    acknowledgedSceneIdentity: uint64,
    acknowledgedGeneration: uint64,
    forceFull = false,
): RenderSceneUpdate =
  ## Builds a self-contained cumulative update from an acknowledged baseline.
  ##
  ## The update owns independent node sequences. It can therefore be moved to a
  ## renderer thread without sharing the mutable application scene or its
  ## FigDraw fragment handles.
  if scene.isNil:
    raise newException(ValueError, "cannot transfer a nil render scene")
  if not scene.perViewMode:
    raise newException(ValueError, "only reconciled per-view scenes can be transferred")

  let full =
    forceFull or acknowledgedSceneIdentity != scene.identity or
    acknowledgedGeneration == 0 or acknowledgedGeneration > scene.generation or
    scene.fullTransferGeneration > acknowledgedGeneration
  result.sceneIdentity = scene.identity
  result.baseGeneration = if full: 0 else: acknowledgedGeneration
  result.generation = scene.generation
  result.full = full
  result.baseLevel = scene.baseLevel
  result.totalViewCount = scene.placements.len.Natural
  result.placementOrderChanged =
    full or scene.placementOrderChangeGeneration > acknowledgedGeneration
  if result.placementOrderChanged:
    result.placements = scene.placements
  for placement in scene.placements:
    let entry = addr scene.viewEntries[placement.viewId]
    if not full and entry[].changeGeneration <= acknowledgedGeneration:
      continue
    result.frames.add entry[].transferFrame(
      placement,
      full or entry[].changeGeneration > acknowledgedGeneration,
      acknowledgedGeneration,
      full,
    )
  result.resources = scene.liveResources.snapshot()
  result.scrollCoverage = scene.scrollCoverage

func sceneIdentity*(scene: RenderScene): uint64 =
  if scene.isNil: 0 else: scene.identity

func sceneIdentity*(update: RenderSceneUpdate): uint64 =
  update.sceneIdentity

func baseGeneration*(update: RenderSceneUpdate): uint64 =
  update.baseGeneration

func generation*(update: RenderSceneUpdate): uint64 =
  update.generation

func fullSnapshot*(update: RenderSceneUpdate): bool =
  update.full

func capturedViewCount*(update: RenderSceneUpdate): Natural =
  for frame in update.frames:
    if frame.captured:
      inc result

func capturedRenderSlotCount*(update: RenderSceneUpdate): Natural =
  ## Counts independently transferred view slots in this update.
  for frame in update.frames:
    for slot in frame.slots:
      if slot.captured:
        inc result

func viewCount*(update: RenderSceneUpdate): Natural =
  update.totalViewCount

func estimatedTransferBytes*(update: RenderSceneUpdate): int =
  ## Lower bound for owned frame, slot and drawing arrays. Excludes allocator
  ## overhead, spare capacity, glyph/font payloads and resource snapshots.
  result =
    update.placements.len * sizeof(ViewPlacement) +
    update.frames.len * sizeof(RenderViewFrame)
  for frame in update.frames:
    result += frame.slots.len * sizeof(RenderViewSlotFrame)
    for slot in frame.slots:
      result += (slot.contents.nodes.len + slot.escapedContents.nodes.len) * sizeof(Fig)
      result += slot.extraLayers.len * sizeof(RenderLayerContribution)
      for layer in slot.extraLayers:
        result += layer.contents.nodes.len * sizeof(Fig)

func canApply*(
    update: RenderSceneUpdate, currentSceneIdentity, currentGeneration: uint64
): bool =
  ## Checks ordering without consulting renderer-local fragment generations.
  ##
  ## Cumulative updates can apply to a renderer newer than their baseline, but
  ## never to an older one. Full updates establish a new ordering epoch.
  if update.sceneIdentity == 0 or update.generation == 0:
    return false
  if update.full:
    return
      update.sceneIdentity != currentSceneIdentity or
      update.generation >= currentGeneration
  update.sceneIdentity == currentSceneIdentity and
    update.baseGeneration <= currentGeneration and update.generation >= currentGeneration

proc apply*(scene: RenderScene, update: var RenderSceneUpdate) =
  ## Applies an accepted update to renderer-owned scene storage.
  if scene.isNil:
    raise newException(ValueError, "cannot update a nil renderer scene")
  if not update.canApply(scene.identity, scene.generation):
    raise
      newException(ValueError, "render-scene update is stale or has a generation gap")
  if update.full:
    for frame in update.frames:
      if not frame.captured:
        raise
          newException(ValueError, "a full render-scene update must capture every view")
      for slot in frame.slots:
        if not slot.captured:
          raise newException(
            ValueError, "a full render-scene update must capture every view slot"
          )
  # Expand unchanged metadata only on the receiving thread. Keep the existing
  # order when no view was added, removed, reparented or reordered.
  var frames = newSeqOfCap[RenderViewFrame](update.totalViewCount)
  var changedIndex = 0
  for placement in (
    if update.placementOrderChanged: update.placements else: scene.placements
  ):
    if changedIndex < update.frames.len and
        update.frames[changedIndex].viewId == placement.viewId:
      frames.add move update.frames[changedIndex]
      inc changedIndex
    else:
      if update.full or placement.viewId notin scene.viewEntries:
        raise newException(ValueError, "render-scene update omits a new view")
      frames.add RenderViewFrame(
        viewId: placement.viewId,
        parentViewId: placement.parentViewId,
        cacheKey: scene.viewEntries[placement.viewId].cacheKey,
      )
  discard scene.reconcile(frames, update.baseLevel)
  scene.identity = update.sceneIdentity
  scene.generation = update.generation
  scene.scrollCoverage = move update.scrollCoverage

proc takeResources*(update: var RenderSceneUpdate): RenderResourceSnapshot =
  ## Moves the update's thread-safe live-resource identities to its receiver.
  result = move update.resources

proc materialize*(scene: RenderScene): Renders =
  ## Returns an independent monolithic snapshot for diagnostics and transfer.
  if scene.isNil:
    raise newException(ValueError, "cannot materialize a nil render scene")
  scene.tree.materialize()

proc renderRoot*(scene: RenderScene, context: BackendContext) =
  ## Sends the retained fragment graph directly through FigDraw's renderer traversal.
  if scene.isNil:
    raise newException(ValueError, "cannot render a nil render scene")
  context.renderRoot(scene.tree)

proc countTraversalNodes(tree: RenderFragments, cursor: RenderCursor): Natural =
  result = 1
  for child in tree.children(cursor):
    result += tree.countTraversalNodes(child)

proc traversalNodeCount*(scene: RenderScene): Natural =
  ## Traverses retained fragment edges without materializing a render tree.
  if scene.isNil:
    return
  for level in scene.tree.levels():
    for root in scene.tree.roots(level):
      result += scene.tree.countTraversalNodes(root)

proc renderFrame*[BackendState](
    scene: RenderScene,
    renderer: FigRenderer[BackendState],
    frameSize: Vec2,
    clearMain = true,
    clearFrameColor = color(1.0, 1.0, 1.0, 1.0),
) =
  ## Renders the retained fragment graph without creating a monolithic snapshot.
  if scene.isNil:
    raise newException(ValueError, "cannot render a nil render scene")
  when defined(merenda.softwareRenderer) or defined(windows):
    renderer.renderFrame(
      scene.tree,
      frameSize,
      clearMain = clearMain,
      clearColor = clearFrameColor,
      allowOpenGlFallback = renderer.backendKind() != rbSoftware,
    )
  else:
    renderer.renderFrame(
      scene.tree, frameSize, clearMain = clearMain, clearColor = clearFrameColor
    )

proc frameGeneration*(scene: RenderScene): uint64 =
  if not scene.isNil:
    result = scene.generation

proc rootFragmentIds*(scene: RenderScene): seq[uint64] =
  ## Returns tree-local identities for equivalence and operation-count diagnostics.
  if scene.isNil:
    return
  result = newSeqOfCap[uint64](scene.rootFragments.len)
  for handle in scene.rootFragments:
    result.add handle.fragmentId()

proc viewCaptureGeneration*(scene: RenderScene, id: RenderViewId): uint64 =
  ## Returns how many contributions this scene has captured for one view identity.
  if not scene.isNil and id in scene.viewEntries:
    result = scene.viewEntries[id].captureGeneration

proc viewFragmentIds*(scene: RenderScene, id: RenderViewId): seq[uint64] =
  ## Returns stable transform and ordered slot IDs for diagnostics.
  if scene.isNil or id notin scene.viewEntries:
    return
  let entry = addr scene.viewEntries[id]
  for handle in [
    entry[].placementHandle, entry[].shellHandle, entry[].contentHandle,
    entry[].escapedTransformHandle,
  ]:
    if scene.tree.isValid(handle):
      result.add handle.fragmentId()
  for slotId in entry[].slotOrder:
    for handle in [entry[].slots[slotId].handle, entry[].slots[slotId].escapedHandle]:
      if scene.tree.isValid(handle):
        result.add handle.fragmentId()

proc viewRenderSlotFragmentId*(
    scene: RenderScene, id: RenderViewId, slotId: RenderSlotId
): uint64 =
  ## Returns the stable normal-content fragment identity for one view slot.
  if scene.isNil or id notin scene.viewEntries or
      slotId notin scene.viewEntries[id].slots:
    return
  let handle = scene.viewEntries[id].slots[slotId].handle
  if scene.tree.isValid(handle):
    result = handle.fragmentId()

proc viewRenderSlotChangeGeneration*(
    scene: RenderScene, id: RenderViewId, slotId: RenderSlotId
): uint64 =
  ## Returns the scene generation that most recently replaced one slot.
  if not scene.isNil and id in scene.viewEntries and
      slotId in scene.viewEntries[id].slots:
    result = scene.viewEntries[id].slots[slotId].changeGeneration

proc viewEntryCount*(scene: RenderScene): Natural =
  if not scene.isNil:
    result = scene.viewEntries.len.Natural

proc containsView*(scene: RenderScene, id: RenderViewId): bool =
  not scene.isNil and id in scene.viewEntries

proc renderResources*(scene: RenderScene): RenderResourceManifest =
  if not scene.isNil:
    result = scene.liveResources

proc retiredResourceCount*(scene: RenderScene): Natural =
  if not scene.isNil:
    result = scene.retiredResources.len.Natural

proc acknowledgeRenderGeneration*(scene: RenderScene, generation: uint64) =
  ## Releases manifests that cannot be referenced after `generation`.
  if scene.isNil:
    return
  var idx = scene.retiredResources.len
  while idx > 0:
    dec idx
    if scene.retiredResources[idx].releaseGeneration <= generation:
      scene.retiredResources.delete(idx)
