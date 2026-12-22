## Time scene reconciliation and renderer update creation with live image IDs.
## Run with `nim ic -r tests/benchmarks/render_resources.nim`.
import std/[algorithm, monotimes, strformat, times]

import figdraw
import merenda/nimkit/core/types
import merenda/nimkit/drawing/[renderresources, renderscenes]

type UpdateKind = enum
  placement
  redrawOne
  redrawAll

proc imageSlot(index, imagesPerSlot: int, captured: bool): RenderViewSlotFrame =
  result.slotId = RenderSlotId(index)
  result.captured = captured
  if captured:
    result.resources = initRenderResourceManifest()
    for offset in 1 .. imagesPerSlot:
      result.resources.addImage(ImageId(index * imagesPerSlot + offset))

proc benchmark(slots, imagesPerSlot: int, kind: UpdateKind) =
  let
    imageCount = slots * imagesPerSlot
    scene = newRenderScene()
    viewId = nextRenderViewId()
  var position = 0

  proc update(kind: UpdateKind) =
    let previous = scene.frameGeneration()
    inc position
    var frame = RenderViewFrame(viewId: viewId, placementChanged: true)
    frame.cacheKey.placement.x = (position mod 100).float32
    if kind != placement:
      frame.captured = true
      frame.placement = Fig(kind: nkTransform)
      frame.shell = Fig(kind: nkRectangle)
      frame.contentTransform = Fig(kind: nkTransform)
      frame.escapedTransform = Fig(kind: nkTransform)
      for index in 0 ..< slots:
        frame.slots.add imageSlot(index, imagesPerSlot, kind == redrawAll or index == 0)
    var frames = @[move frame]
    doAssert scene.reconcile(frames, 0.ZLevel)
    var transfer = scene.newRenderSceneUpdate(scene.sceneIdentity(), previous)
    let snapshot = transfer.takeResources()
    doAssert snapshot.imageCount() == imageCount
    if imageCount > 0:
      doAssert snapshot.containsImage(ImageId(imageCount))
    scene.acknowledgeRenderGeneration(transfer.generation())

  update(redrawAll)
  let iterations = if imageCount >= 1000 and kind != placement: 60 else: 1000
  var samples: seq[float]
  for sample in 0 .. 7:
    let started = getMonoTime()
    for iteration in 0 ..< iterations:
      update(kind)
    if sample > 0:
      samples.add (getMonoTime() - started).inNanoseconds.float / iterations.float
  samples.sort()
  let medianUs = samples[samples.len div 2] / 1000
  echo &"{slots},{imagesPerSlot},{kind},{medianUs:.2f}"

echo "slots,images_per_slot,update,median_us"
for (slots, images) in [(1, 0), (1, 8), (1, 1024), (64, 16)]:
  benchmark(slots, images, placement)
  if slots > 1:
    benchmark(slots, images, redrawOne)
  benchmark(slots, images, redrawAll)
