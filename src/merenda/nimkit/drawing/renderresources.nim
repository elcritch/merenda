import std/[hashes, sets, tables]

import figdraw except parseSomePaint
import thetos/box
import ./images

const
  ImageAtlasPressureThreshold* = 0.88'f32
  ImageAtlasPressureCooldownFrames* = 120
  ImageAtlasShrinkWorkingSetDivisor* = 4

type
  RenderImageResource = object
    ## Retains the FigDraw handle and the local pixel source for NimKit images.
    source: ImageResource
    owned: ImageRef

  RenderResourceIds = object
    fonts: HashSet[FontId]
    images: HashSet[ImageId]

  RenderResourceManifest* = ref object
    ## Fonts and images referenced by one live render contribution or scene.
    fonts: Table[FontId, FontRef]
    images: Table[ImageId, RenderImageResource]
    cachedIds: Box[RenderResourceIds]

  RenderResourceSnapshot* = object
    ## Thread-transferable identities for one live render resource working set.
    ##
    ## Managed `FontRef`, `ImageRef`, and `ImageResource` handles remain on the
    ## application thread. FigDraw's retained image replay supplies pixels to
    ## the renderer thread, while this snapshot limits replay to live IDs.
    ids: Box[RenderResourceIds]

  RenderResourceMetrics* = object
    replayCount*: uint64
    generationRecoveryCount*: uint64
    residencyRecoveryCount*: uint64
      ## Replays triggered because a live image was missing from this
      ## renderer's atlas although no atlas generation change was seen.
    pressureRebuildCount*: uint64
    atlasShrinkRebuildCount*: uint64
    automaticPreloadEvictionCount*: uint64
    atlasGeneration*: uint64
    atlasRebuildCount*: uint64
    atlasUsedRatio*: float32
    atlasPackedRatio*: float32
    atlasHighWaterRatio*: float32

  RenderResourceManager* = ref object
    pressureThreshold: float32
    pressureCooldownFrames: Natural
    pressureCooldown: int
    initialAtlasSize: int
    atlasHighWaterUsedArea: int
    atlasGeneration: uint64
    metricsValue: RenderResourceMetrics

proc initRenderResourceManifest*(): RenderResourceManifest =
  RenderResourceManifest()

proc ensureManifest(manifest: var RenderResourceManifest) =
  if manifest.isNil:
    manifest = initRenderResourceManifest()

proc addFont*(manifest: var RenderResourceManifest, font: FigFont) =
  manifest.ensureManifest()
  let owned = fontRef(font)
  manifest.fonts[owned.fontId] = owned

proc addFonts*(manifest: var RenderResourceManifest, layout: GlyphArrangement) =
  manifest.ensureManifest()
  # A single line can have many styled spans but usually only a few fonts.
  if manifest.fonts.len == 0 and layout.fonts.len > 0:
    manifest.fonts = initTable[FontId, FontRef](2)
  for fontIndex in 0 ..< layout.fonts.len:
    let glyphFont = layout.fonts[fontIndex]
    if glyphFont.fontId notin manifest.fonts:
      let owned = fontRef(getFigFont(glyphFont.fontId))
      manifest.fonts[glyphFont.fontId] = owned

proc addImage*(manifest: var RenderResourceManifest, image: ImageResource) =
  if image.isNil:
    return
  manifest.ensureManifest()
  let owned = image.renderingRef()
  manifest.images[owned.id] = RenderImageResource(source: image, owned: owned)

proc addImage*(manifest: var RenderResourceManifest, id: ImageId) =
  ## Retains an image already uploaded through FigDraw's image cache.
  manifest.ensureManifest()
  if id notin manifest.images:
    manifest.images[id] = RenderImageResource(owned: imageRef(id))

proc addResources*(
    manifest: var RenderResourceManifest, resources: RenderResourceManifest
) =
  ## Merges retained font and image resources into `manifest` by identity.
  if resources.isNil:
    return
  manifest.ensureManifest()
  for id, font in resources.fonts:
    manifest.fonts[id] = font
  for id, image in resources.images:
    manifest.images[id] = image

proc mergeRenderResources*(
    manifests: openArray[RenderResourceManifest]
): RenderResourceManifest =
  result = initRenderResourceManifest()
  for manifest in manifests:
    result.addResources(manifest)

proc resourceIds[K, V](resources: Table[K, V]): HashSet[K] =
  if resources.len > 0:
    result = initHashSet[K](resources.len)
    for id in resources.keys:
      result.incl id

proc snapshot*(manifest: RenderResourceManifest): RenderResourceSnapshot =
  ## Shares immutable resource identities with the renderer across frame updates.
  if manifest.isNil:
    return
  # A manifest only adds IDs or replaces handles under existing IDs. Either
  # count growing is sufficient to detect a changed working set.
  if manifest.cachedIds.isEmpty or manifest.cachedIds[].fonts.len != manifest.fonts.len or
      manifest.cachedIds[].images.len != manifest.images.len:
    manifest.cachedIds = box(
      RenderResourceIds(
        fonts: resourceIds(manifest.fonts), images: resourceIds(manifest.images)
      )
    )
  result.ids = manifest.cachedIds

proc fontCount*(manifest: RenderResourceManifest): Natural =
  if manifest.isNil: 0 else: manifest.fonts.len.Natural

proc imageCount*(manifest: RenderResourceManifest): Natural =
  if manifest.isNil: 0 else: manifest.images.len.Natural

proc fontCount*(snapshot: RenderResourceSnapshot): Natural =
  if snapshot.ids.isEmpty: 0 else: snapshot.ids[].fonts.len.Natural

proc imageCount*(snapshot: RenderResourceSnapshot): Natural =
  if snapshot.ids.isEmpty: 0 else: snapshot.ids[].images.len.Natural

proc containsFont*(manifest: RenderResourceManifest, id: FontId): bool =
  ## Reports whether `manifest` retains `id` for rendering.
  not manifest.isNil and id in manifest.fonts

proc containsImage*(manifest: RenderResourceManifest, id: ImageId): bool =
  ## Reports whether `manifest` retains `id` and its recovery source.
  not manifest.isNil and id in manifest.images

proc containsFont*(snapshot: RenderResourceSnapshot, id: FontId): bool =
  not snapshot.ids.isEmpty and id in snapshot.ids[].fonts

proc containsImage*(snapshot: RenderResourceSnapshot, id: ImageId): bool =
  not snapshot.ids.isEmpty and id in snapshot.ids[].images

proc hasResourceFilter(resources: RenderResourceManifest): bool =
  not resources.isNil

proc hasResourceFilter(resources: RenderResourceSnapshot): bool =
  not resources.ids.isEmpty

proc newRenderResourceManager*(
    pressureThreshold = ImageAtlasPressureThreshold,
    pressureCooldownFrames = ImageAtlasPressureCooldownFrames,
): RenderResourceManager =
  RenderResourceManager(
    pressureThreshold: clamp(pressureThreshold, 0.0'f32, 1.0'f32),
    pressureCooldownFrames: max(pressureCooldownFrames, 0).Natural,
  )

proc metrics*(manager: RenderResourceManager): RenderResourceMetrics =
  if not manager.isNil:
    result = manager.metricsValue

proc removeResourcesOutsideManifest[BackendState](
    renderer: FigRenderer[BackendState], resources: auto, residentEntries: HashSet[Hash]
) =
  if not resources.hasResourceFilter():
    return

  var removed: seq[Hash]
  for key, metadata in tables.pairs(renderer.ctx.atlasEntryMetaPtr()):
    let retained =
      case metadata.kind
      of aekImage:
        resources.containsImage(metadata.imageId)
      of aekGlyph:
        resources.containsFont(metadata.fontId)
      of aekGenerated:
        # FigDraw owns generated atlas entries such as its solid rectangle and
        # rasterized drawing primitives. They have no application resource ID
        # to include in a render manifest, and evicting them here makes every
        # frame allocate the same entries again until the atlas is exhausted.
        true
    if not retained and not sets.contains(residentEntries, key):
      removed.add key
  for key in removed:
    renderer.ctx.removeAtlasEntry(key)

proc restoreManifestImages[BackendState](
    renderer: FigRenderer[BackendState], resources: RenderResourceManifest
) =
  if resources.isNil:
    return
  for id, resource in tables.pairs(resources.images):
    if not resource.source.isNil:
      let pixels = resource.source.pixels()
      discard renderer.ensureImage(id, pixels)

proc restoreManifestImages[BackendState](
    renderer: FigRenderer[BackendState], resources: RenderResourceSnapshot
) =
  ## Image pixels are replayed by FigDraw's cross-thread retained-image store.
  discard renderer
  discard resources

proc missingLiveImage[BackendState](
    renderer: FigRenderer[BackendState], resources: RenderResourceManifest
): bool =
  if resources.isNil:
    return
  for id in tables.keys(resources.images):
    if not renderer.containsImage(id):
      return true

proc missingLiveImage[BackendState](
    renderer: FigRenderer[BackendState], resources: RenderResourceSnapshot
): bool =
  if resources.ids.isEmpty:
    return
  for id in sets.items(resources.ids[].images):
    if not renderer.containsImage(id):
      return true

proc replayWorkingSet[BackendState](
    manager: RenderResourceManager,
    renderer: FigRenderer[BackendState],
    resources: auto,
    preserveResident = false,
) =
  var attempts = 0
  while attempts < 8:
    let generation = renderer.atlasGeneration()
    var residentEntries: HashSet[Hash]
    if preserveResident:
      for key in tables.keys(renderer.ctx.atlasEntryMetaPtr()):
        sets.incl(residentEntries, key)
    renderer.ctx.ensureImageMessageSubscription()
    replayImageMessages(renderer.ctx.imageMessages)
    renderer.processImageMessages()
    if renderer.atlasGeneration() != generation:
      sets.clear(residentEntries)
    renderer.removeResourcesOutsideManifest(resources, residentEntries)
    renderer.restoreManifestImages(resources)
    inc manager.metricsValue.replayCount
    if renderer.atlasGeneration() == generation:
      break
    inc manager.metricsValue.generationRecoveryCount
    inc attempts

proc prepareWithResources[BackendState, Resources](
    manager: RenderResourceManager,
    renderer: FigRenderer[BackendState],
    resources: Resources,
) =
  if manager.isNil or renderer.isNil:
    return

  if manager.initialAtlasSize <= 0:
    manager.initialAtlasSize = renderer.atlasUsage().atlasSize

  let
    generationBefore = renderer.atlasGeneration()
    generationChanged =
      manager.atlasGeneration != 0 and manager.atlasGeneration != generationBefore
  renderer.processImageMessages()
  if generationChanged or renderer.atlasGeneration() != generationBefore:
    inc manager.metricsValue.generationRecoveryCount
    manager.replayWorkingSet(renderer, resources)
  elif renderer.missingLiveImage(resources):
    # Atlas residency is per renderer, but uploads are skipped for images any
    # window already published. An image evicted from this renderer while it
    # was outside the live manifest must be restored when it returns.
    inc manager.metricsValue.residencyRecoveryCount
    # Retain resident images across visibility changes. Atlas rebuilds and
    # pressure recovery still prune to the current working set.
    manager.replayWorkingSet(renderer, resources, preserveResident = true)

  var usage = renderer.atlasUsage()
  manager.atlasHighWaterUsedArea = max(manager.atlasHighWaterUsedArea, usage.usedArea)
  let pressure = max(usage.usedRatio(), usage.packedRatio())
  manager.metricsValue.atlasUsedRatio = usage.usedRatio()
  manager.metricsValue.atlasPackedRatio = usage.packedRatio()
  manager.metricsValue.atlasHighWaterRatio =
    max(manager.metricsValue.atlasHighWaterRatio, pressure)
  let shouldShrink =
    manager.initialAtlasSize > 0 and usage.atlasSize > manager.initialAtlasSize and
    manager.atlasHighWaterUsedArea > 0 and
    usage.usedArea.int64 * ImageAtlasShrinkWorkingSetDivisor.int64 <=
    manager.atlasHighWaterUsedArea.int64
  if shouldShrink:
    let previousAtlasSize = usage.atlasSize
    renderer.rebuildImageAtlas(manager.initialAtlasSize)
    manager.replayWorkingSet(renderer, resources)
    usage = renderer.atlasUsage()
    if usage.atlasSize < previousAtlasSize:
      inc manager.metricsValue.atlasShrinkRebuildCount
    manager.atlasHighWaterUsedArea = usage.usedArea
    manager.pressureCooldown = manager.pressureCooldownFrames.int
  elif manager.pressureCooldown > 0:
    dec manager.pressureCooldown
  elif pressure >= manager.pressureThreshold:
    manager.metricsValue.automaticPreloadEvictionCount +=
      purgeAutomaticImagePreloads().uint64
    renderer.processImageMessages()
    usage = renderer.atlasUsage()
    if max(usage.usedRatio(), usage.packedRatio()) >= manager.pressureThreshold:
      let minimumSize =
        if usage.usedRatio() >= manager.pressureThreshold:
          usage.atlasSize * 2
        else:
          usage.atlasSize
      renderer.rebuildImageAtlas(minimumSize)
      inc manager.metricsValue.pressureRebuildCount
      manager.pressureCooldown = manager.pressureCooldownFrames.int
      manager.replayWorkingSet(renderer, resources)
      usage = renderer.atlasUsage()
      manager.atlasHighWaterUsedArea =
        max(manager.atlasHighWaterUsedArea, usage.usedArea)

  manager.metricsValue.atlasUsedRatio = usage.usedRatio()
  manager.metricsValue.atlasPackedRatio = usage.packedRatio()
  manager.metricsValue.atlasGeneration = usage.generation
  manager.metricsValue.atlasRebuildCount = usage.rebuildCount
  manager.atlasGeneration = usage.generation

proc prepare*[BackendState](
    manager: RenderResourceManager,
    renderer: FigRenderer[BackendState],
    resources: RenderResourceManifest = nil,
) =
  ## Applies pending resource messages and repairs atlas loss or pressure.
  ##
  ## When `resources` is present, recovery restores only that live manifest.
  ## Passing `nil` retains the global replay behavior used by compatibility
  ## monolithic snapshots.
  manager.prepareWithResources(renderer, resources)

proc prepare*[BackendState](
    manager: RenderResourceManager,
    renderer: FigRenderer[BackendState],
    resources: RenderResourceSnapshot,
) =
  ## Repairs renderer-thread atlas state using only the transferred live IDs.
  manager.prepareWithResources(renderer, resources)

proc clear*(manager: RenderResourceManager) =
  if not manager.isNil:
    manager.atlasGeneration = 0
    manager.metricsValue = default(RenderResourceMetrics)
