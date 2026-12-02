import std/[hashes, os, tables, unittest]

import pkg/pixie
import pkg/pixie/fileformats/png

import figdraw

import merenda/nimkit
import fixtures/renderresourceimports

proc testImage(width, height: int): Image =
  result = newImage(width, height)
  result.fill(rgba(64, 128, 192, 255))

type RecoveryContext = ref object of BackendContext
  entries: Table[Hash, figdraw.Rect]
  entryMetadata: Table[Hash, AtlasEntryMeta]
  atlasSizeValue: int
  packedArea: int
  uploadCount: int
  resetOnSecondUpload: bool

method entriesPtr*(context: RecoveryContext): ptr Table[Hash, figdraw.Rect] =
  context.entries.addr

method atlasEntryMetaPtr*(context: RecoveryContext): var Table[Hash, AtlasEntryMeta] =
  context.entryMetadata

method atlasSize*(context: RecoveryContext): int =
  context.atlasSizeValue

method atlasPackedArea*(context: RecoveryContext): int =
  context.packedArea

method hasImage*(context: RecoveryContext, key: Hash): bool =
  key in context.entries

proc recordImageUpload(context: RecoveryContext, key: Hash) =
  inc context.uploadCount
  if context.resetOnSecondUpload and context.uploadCount == 2:
    context.resetOnSecondUpload = false
    context.resetImageAtlas(16)
  let atlasSize = context.atlasSizeValue.float32
  context.entries[key] = figdraw.rect(0, 0, 1.0'f32 / atlasSize, 1.0'f32 / atlasSize)

method putImage*(context: RecoveryContext, key: Hash, image: Image) =
  discard image
  context.recordImageUpload(key)

method putImage*(context: RecoveryContext, image: ImgObj) =
  context.recordImageUpload(image.id.Hash)

method resetImageAtlas*(context: RecoveryContext, minimumSize: int) =
  context.atlasSizeValue = plannedAtlasSize(16, minimumSize)
  context.entries.clear()
  context.entryMetadata.clear()
  context.packedArea = 0
  context.noteAtlasRebuilt()

proc newRecoveryRenderer(): tuple[
  context: RecoveryContext, renderer: FigRenderer[NoRendererBackendState]
] =
  result.context = RecoveryContext(
    entries: initTable[Hash, figdraw.Rect](),
    entryMetadata: initTable[Hash, AtlasEntryMeta](),
    atlasSizeValue: 16,
    packedArea: 255,
    resetOnSecondUpload: true,
  )
  result.renderer = newFigRenderer(result.context)

suite "nimkit image resources":
  test "payload accounting reads existing pixels without decoding or copying":
    let image =
      newImageResource(testImage(5, 3), name = "payload", cachePolicy = icpNever)
    let payload = image.imageResourcePayload()
    check payload.descriptorBytes > "payload".len
    check payload.pixelBytes == 5 * 3 * 4
    check payload.pixelIdentity != nil
    check payload.incomplete
    check image.imageResourcePayload().pixelIdentity == payload.pixelIdentity
    let absent = ImageResource(nil).imageResourcePayload()
    check absent.pixelBytes == 0
    check absent.pixelIdentity == nil
    check not absent.incomplete

  test "image resources can be created from pixels data files and names":
    let
      source = testImage(4, 3)
      direct = newImageResource(source, name = "direct")
      data = source.encodePng()
      fromData = newImageResourceFromData(data, name = "from-data")
      filePath = getTempDir() / "nimkit-image-resource.png"

    source.writeFile(filePath)
    let fromFile = newImageResourceFromFile(filePath)
    removeFile(filePath)

    check direct.name == "direct"
    check direct.size == initSize(4, 3)
    check fromData.name == "from-data"
    check fromData.size == initSize(4, 3)
    check fromFile.name == "nimkit-image-resource"
    check fromFile.filePath == filePath
    check fromFile.size == initSize(4, 3)

    registerImage("registered", direct)
    check imageNamed("registered") == direct
    check removeImageNamed("registered")
    check imageNamed("registered").isNil

  test "pasteboards store image resources by type":
    let
      pasteboard = newPasteboard("images")
      image = newImageResource(testImage(5, 2), name = "pasteboard-image")

    check pasteboard.setImage(PasteboardTypeImage, image)
    check pasteboard.availableTypeFromArray([PasteboardTypeImage]) == PasteboardTypeImage

    let copied = pasteboard.imageForType(PasteboardTypeImage)
    check not copied.isNil
    check copied != image
    check copied.name == "pasteboard-image"
    check copied.size == initSize(5, 2)

  test "image views expose intrinsic size accessibility and render image nodes":
    let
      image = newImageResource(testImage(12, 6), name = "logo")
      root = newView(frame = rect(0, 0, 80, 40))
      imageView = newImageView(image, frame = rect(10, 8, 40, 20))

    root.addSubview(imageView)

    check imageView.intrinsicContentSize == initIntrinsicSize(12, 6)
    check imageView.accessibilityRole() == arImage
    check atImage in imageView.accessibilityTraits()
    check imageView.accessibilityLabel() == "logo"

    let list = buildRenders(root)[DefaultDrawLevel]
    var foundImage = false
    for node in list.nodes:
      if node.kind == nkImage:
        foundImage = true
        check node.image.id == image.imageId()
        check node.screenBox.w == 12.0
        check node.screenBox.h == 6.0
    check foundImage

  test "image sources stay lazy and copies have independent identities":
    let
      source = testImage(7, 5)
      image = newImageResource(source)
      copied = image.copyImageResource()

    check not hasImage(image.imageId())
    check image.imageId() != copied.imageId()
    check copied.size == image.size
    check copied.pixels().data == image.pixels().data

  test "automatic preload explicit preload and named pins are independent":
    let image = newImageResource(testImage(8, 8), cachePolicy = icpAlways)

    check image.isImagePreloaded()
    image.preloadImage()
    image.cachePolicy = icpNever
    check image.isImagePreloaded()
    image.unpreloadImage()
    check not image.isImagePreloaded()

    image.pinImage()
    registerImage("retained-image", image)
    check image.isImagePinned()
    check removeImageNamed("retained-image")
    check image.isImagePinned()
    image.unpinImage()
    check not image.isImagePinned()

  test "automatic preload purges preserve live manifests and explicit preloads":
    clearImageCache()
    discard purgeAutomaticImagePreloads()
    let
      cached = newImageResource(testImage(8, 8), cachePolicy = icpAlways)
      explicit = newImageResource(testImage(9, 9), cachePolicy = icpAlways)
    explicit.preloadImage()
    var manifest = initRenderResourceManifest()
    manifest.addImage(cached)

    check cached.isImagePreloaded()
    check explicit.isImagePreloaded()
    check purgeAutomaticImagePreloads() == 2
    check not cached.isImagePreloaded()
    check explicit.isImagePreloaded()
    check hasImage(cached.imageId())

    manifest = nil
    check not hasImage(cached.imageId())
    explicit.unpreloadImage()
    check not hasImage(explicit.imageId())

  test "preload admission is bounded and supports readmission":
    var images: seq[ImageResource]
    for _ in 0 .. MaximumPreloadedImages:
      let image = newImageResource(testImage(1, 1))
      image.preloadImage()
      images.add(image)

    check not images[0].isImagePreloaded()
    check images[^1].isImagePreloaded()
    images[^1].unpreloadImage()
    check not images[^1].isImagePreloaded()
    images[^1].preloadImage()
    check images[^1].isImagePreloaded()

    for image in images:
      image.unpreloadImage()

  test "managed image messages publish replacement pixels under one image ID":
    clearImageCache()
    let messages = newImageMessageSubscription()
    let
      first = newImageResource(testImage(4, 4), name = "replacement-message")
      secondPixels = testImage(4, 4)
    secondPixels.data[0] = rgba(220, 40, 10, 255).rgbx()
    let second = newImageResource(secondPixels, name = "replacement-message")
    var
      firstManifest = initRenderResourceManifest()
      secondManifest = initRenderResourceManifest()
    firstManifest.addImage(first)
    secondManifest.addImage(second)

    var
      message: ImageMsg
      putCount = 0
      lastPixel: ColorRGBX
    while messages.tryRecvImageMsg(message):
      if message.kind == ImkPutPixie and message.id == first.imageId():
        inc putCount
        lastPixel = message.pimg.data[0]
    check first.imageId() == second.imageId()
    check putCount == 2
    check lastPixel == rgba(220, 40, 10, 255).rgbx()

  test "draw manifests include visible images and omit hidden images":
    let
      image = newImageResource(testImage(10, 4))
      root = newView(frame = rect(0, 0, 80, 40))
      imageView = newImageView(image, frame = rect(2, 3, 10, 4))
    root.addSubview(imageView)

    discard buildRenders(root)
    check root.renderResources().imageCount == 1
    check hasImage(image.imageId())

    imageView.hidden = true
    discard buildRenders(root)
    check root.renderResources().imageCount == 0
    check not hasImage(image.imageId())

  test "render manifests release active images while explicit pins retain them":
    clearImageCache()
    let image = newImageResource(testImage(6, 6))
    var manifest = initRenderResourceManifest()
    manifest.addImage(image)
    check hasImage(image.imageId())
    manifest = nil
    check not hasImage(image.imageId())

    image.pinImage()
    check hasImage(image.imageId())
    manifest = initRenderResourceManifest()
    manifest.addImage(image)
    manifest = nil
    check hasImage(image.imageId())
    image.unpinImage()
    check not hasImage(image.imageId())

  test "a retained FigDraw SVG image survives a renderer atlas rebuild":
    let
      context = initDrawContext()
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
    recovery.context.resetOnSecondUpload = false
    recovery.context.packedArea = 0
    var id: ImageId
    block:
      let svg = newSvgMtsdfResource(
        """<svg viewBox="0 0 16 16"><path d="M1 1 L15 1 L8 15 Z"/></svg>"""
      )
      let index =
        context.addSvgMtsdf(DefaultDrawLevel, FigIdx(-1), rect(0, 0, 16, 16), svg)
      require index.int >= 0
      let node = context.renderList.nodes[index.int]
      require node.kind == nkMtsdfImage
      id = node.mtsdfImage.id

    require context.resources.containsImage(id)
    manager.prepare(recovery.renderer, context.resources)
    check id.Hash in recovery.context.entries

    recovery.renderer.rebuildImageAtlas()
    require id.Hash notin recovery.context.entries
    manager.prepare(recovery.renderer, context.resources)
    check id.Hash in recovery.context.entries

  test "managed subscriptions recover renderer generations and pressure rebuilds":
    clearImageCache()
    let
      first = newImageResource(testImage(2, 2))
      second = newImageResource(testImage(3, 3))
      cached = newImageResource(testImage(4, 4), cachePolicy = icpAlways)
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
    var manifest = initRenderResourceManifest()
    manifest.addImage(first)
    manifest.addImage(second)

    manager.prepare(recovery.renderer)
    check first.imageId().Hash in recovery.context.entries
    check second.imageId().Hash in recovery.context.entries
    check manager.metrics.generationRecoveryCount > 0

    recovery.context.packedArea = 255
    manager.prepare(recovery.renderer)
    check manager.metrics.pressureRebuildCount == 1
    check manager.metrics.automaticPreloadEvictionCount >= 1
    check manager.metrics.atlasRebuildCount >= 2
    check manager.metrics.atlasPackedRatio < ImageAtlasPressureThreshold
    check manager.metrics.replayCount >= 2
    check recovery.context.uploadCount >= 6
    check not cached.isImagePreloaded()

    manager.clear()
    recovery.renderer.processImageMessages()

  test "managed resources shrink a grown atlas after its working set contracts":
    clearImageCache()
    discard purgeAutomaticImagePreloads()
    let
      retainedImage = newImageResource(testImage(2, 2))
      releasedImage = newImageResource(testImage(8, 8))
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
    recovery.context.resetOnSecondUpload = false
    recovery.context.packedArea = 0
    manager.prepare(recovery.renderer)

    var
      retainedManifest = initRenderResourceManifest()
      releasedManifest = initRenderResourceManifest()
    retainedManifest.addImage(retainedImage)
    releasedManifest.addImage(releasedImage)
    manager.prepare(recovery.renderer)

    recovery.context.atlasSizeValue = 64
    recovery.context.entries[retainedImage.imageId().Hash] =
      figdraw.rect(0, 0, 1.0'f32 / 64.0'f32, 1.0'f32 / 64.0'f32)
    recovery.context.entries[releasedImage.imageId().Hash] =
      figdraw.rect(0, 0, 0.5, 0.5)
    recovery.context.entryMetadata[retainedImage.imageId().Hash] =
      AtlasEntryMeta(kind: aekImage, imageId: retainedImage.imageId())
    recovery.context.entryMetadata[releasedImage.imageId().Hash] =
      AtlasEntryMeta(kind: aekImage, imageId: releasedImage.imageId())
    recovery.context.packedArea = 1024
    manager.prepare(recovery.renderer)
    check recovery.context.atlasSizeValue == 64

    releasedManifest = nil
    manager.prepare(recovery.renderer)
    check recovery.context.atlasSizeValue == 16
    check retainedImage.imageId().Hash in recovery.context.entries
    check releasedImage.imageId().Hash notin recovery.context.entries
    check manager.metrics.atlasShrinkRebuildCount == 1

  test "atlas recovery restores only the current live manifest":
    clearImageCache()
    let
      retainedImage = newImageResource(testImage(3, 2))
      unrelatedImage = newImageResource(testImage(4, 3))
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
    recovery.context.resetOnSecondUpload = false
    recovery.context.packedArea = 0
    var
      liveManifest = initRenderResourceManifest()
      unrelatedManifest = initRenderResourceManifest()
    liveManifest.addImage(retainedImage)
    unrelatedManifest.addImage(unrelatedImage)

    manager.prepare(recovery.renderer)
    check retainedImage.imageId().Hash in recovery.context.entries
    check unrelatedImage.imageId().Hash in recovery.context.entries

    recovery.renderer.rebuildImageAtlas()
    manager.prepare(recovery.renderer, liveManifest)
    check retainedImage.imageId().Hash in recovery.context.entries
    check unrelatedImage.imageId().Hash notin recovery.context.entries
    check manager.metrics.generationRecoveryCount >= 1

    clearImageCache()
    manager.prepare(recovery.renderer, liveManifest)
    check retainedImage.imageId().Hash in recovery.context.entries
    check unrelatedImage.imageId().Hash notin recovery.context.entries

  test "images evicted while outside a manifest return when it is live again":
    # One window's atlas recovery can evict an image another window still
    # retains, so it is never republished; residency checks must restore it.
    clearImageCache()
    let
      retainedImage = newImageResource(testImage(3, 2))
      returningImage = newImageResource(testImage(4, 3))
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
    recovery.context.resetOnSecondUpload = false
    recovery.context.packedArea = 0
    var
      liveManifest = initRenderResourceManifest()
      returningManifest = initRenderResourceManifest()
    liveManifest.addImage(retainedImage)
    returningManifest.addImage(returningImage)

    manager.prepare(recovery.renderer, returningManifest)
    check returningImage.imageId().Hash in recovery.context.entries
    recovery.renderer.rebuildImageAtlas()
    manager.prepare(recovery.renderer, liveManifest)
    check returningImage.imageId().Hash notin recovery.context.entries

    let replaysBefore = manager.metrics.replayCount
    manager.prepare(recovery.renderer, returningManifest)
    check returningImage.imageId().Hash in recovery.context.entries
    check manager.metrics.residencyRecoveryCount == 1
    check manager.metrics.replayCount > replaysBefore

    let steadyReplays = manager.metrics.replayCount
    for _ in 0 ..< 5:
      manager.prepare(recovery.renderer, liveManifest)
      manager.prepare(recovery.renderer, returningManifest)
    check retainedImage.imageId().Hash in recovery.context.entries
    check manager.metrics.replayCount == steadyReplays
    check manager.metrics.residencyRecoveryCount == 1

  test "renderer-thread residency recovery keeps alternating images resident":
    clearImageCache()
    let
      retainedImage = newImageResource(testImage(3, 2))
      returningImage = newImageResource(testImage(4, 3))
      unrelatedImage = newImageResource(testImage(5, 4))
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
    recovery.context.resetOnSecondUpload = false
    recovery.context.packedArea = 0
    var
      liveManifest = initRenderResourceManifest()
      returningManifest = initRenderResourceManifest()
      unrelatedManifest = initRenderResourceManifest()
    liveManifest.addImage(retainedImage)
    returningManifest.addImage(returningImage)
    unrelatedManifest.addImage(unrelatedImage)
    let
      live = liveManifest.snapshot()
      returning = returningManifest.snapshot()

    manager.prepareSnapshot(recovery.renderer, returning)
    check returningImage.imageId().Hash in recovery.context.entries
    recovery.renderer.rebuildImageAtlas()
    manager.prepareSnapshot(recovery.renderer, live)
    check returningImage.imageId().Hash notin recovery.context.entries

    manager.prepareSnapshot(recovery.renderer, returning)
    check returningImage.imageId().Hash in recovery.context.entries
    check unrelatedImage.imageId().Hash notin recovery.context.entries
    let steadyReplays = manager.metrics.replayCount
    for _ in 0 ..< 5:
      manager.prepareSnapshot(recovery.renderer, live)
      manager.prepareSnapshot(recovery.renderer, returning)
    check retainedImage.imageId().Hash in recovery.context.entries
    check manager.metrics.residencyRecoveryCount == 1
    check manager.metrics.replayCount == steadyReplays

  test "renderer-thread atlas recovery filters by transferred resource IDs":
    clearImageCache()
    let
      retainedImage = newImageResource(testImage(3, 2))
      unrelatedImage = newImageResource(testImage(4, 3))
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
    recovery.context.resetOnSecondUpload = false
    recovery.context.packedArea = 0
    var
      liveManifest = initRenderResourceManifest()
      unrelatedManifest = initRenderResourceManifest()
    liveManifest.addImage(retainedImage)
    unrelatedManifest.addImage(unrelatedImage)
    let liveSnapshot = liveManifest.snapshot()

    manager.prepare(recovery.renderer)
    check retainedImage.imageId().Hash in recovery.context.entries
    check unrelatedImage.imageId().Hash in recovery.context.entries

    recovery.renderer.rebuildImageAtlas()
    manager.prepare(recovery.renderer, liveSnapshot)
    check retainedImage.imageId().Hash in recovery.context.entries
    check unrelatedImage.imageId().Hash notin recovery.context.entries
    check manager.metrics.generationRecoveryCount >= 1

    recovery.renderer.rebuildImageAtlas()
    manager.prepareSnapshot(recovery.renderer, initRenderResourceManifest().snapshot())
    check retainedImage.imageId().Hash notin recovery.context.entries

    recovery.renderer.rebuildImageAtlas()
    manager.prepareSnapshot(
      recovery.renderer, default(RenderResourceManifest).snapshot()
    )
    check retainedImage.imageId().Hash in recovery.context.entries
    check unrelatedImage.imageId().Hash in recovery.context.entries

  test "live manifests retain renderer-generated atlas entries":
    let
      manager = newRenderResourceManager()
      recovery = newRecoveryRenderer()
      generatedKey = hash("figdraw-generated-rectangle")
    recovery.context.resetOnSecondUpload = false
    recovery.context.packedArea = 1
    recovery.context.entries[generatedKey] = figdraw.rect(0, 0, 0.25, 0.25)
    recovery.context.entryMetadata[generatedKey] = AtlasEntryMeta(kind: aekGenerated)

    let liveManifest = initRenderResourceManifest()
    manager.prepare(recovery.renderer, liveManifest)
    manager.prepare(recovery.renderer, liveManifest.snapshot())

    check generatedKey in recovery.context.entries
    check recovery.context.entryMetadata[generatedKey].kind == aekGenerated
