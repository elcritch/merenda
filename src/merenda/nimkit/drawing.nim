when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/drawing as wrapper
  export wrapper
else:
  from figdraw import ZLevel
  import ./drawing/drawing
  import ./drawing/rendering
  import ./drawing/images
  import ./drawing/svgimages
  import ./drawing/renderresources
  import ./drawing/renderscenes
  import ./drawing/chrome
  import ./drawing/chromes/aquachrome
  import ./drawing/chromes/flattransparentchrome
  from ./themes/stylevalues import fill, linear
  from ./core/selectors import
    ViewDrawingProtocol, draw, drawLevel, drawOverlay, drawsStyledBackground,
    drawUnderlay

  export drawing except drawingDependsOnVisibleRect
  export rendering, images, svgimages
  export fill, linear
  export
    ViewDrawingProtocol, ZLevel, draw, drawLevel, drawOverlay, drawsStyledBackground,
    drawUnderlay
  export renderresources except RenderResourceSnapshot, snapshot
  export renderscenes except
    RenderLayerContribution, RenderViewCacheKey, RenderViewFrame, needsViewCapture,
    needsViewPlacementUpdate, RenderSceneUpdate, apply, baseGeneration, canApply,
    capturedViewCount, generation, fullSnapshot, newRenderSceneReplica,
    newRenderSceneUpdate, reconcile, renderFrame, renderRoot, sceneIdentity,
    takeResources, traversalNodeCount, viewCount
  export chrome, aquachrome, flattransparentchrome

  when defined(binnyNativeDynlibProducer):
    import binny/native_dynlib/declarations
    nativeNim:
      client:
        type ZLevel* = int8
