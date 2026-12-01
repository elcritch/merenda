when defined(merendaNimkitDynlib):
  import merenda_nimkit_drawing
  from ./themes/stylevalues import fill, linear

  export fill, linear
  export merenda_nimkit_drawing
else:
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

  export drawing except drawingDependsOnVisibleRect
  export rendering, images, svgimages
  export fill, linear
  export renderresources except RenderResourceSnapshot, snapshot
  export renderscenes except
    RenderLayerContribution, RenderViewCacheKey, RenderViewFrame, needsViewCapture,
    needsViewPlacementUpdate, RenderSceneUpdate, apply, baseGeneration, canApply,
    capturedViewCount, generation, fullSnapshot, newRenderSceneReplica,
    newRenderSceneUpdate, reconcile, renderFrame, renderRoot, sceneIdentity,
    takeResources, traversalNodeCount, viewCount
  export chrome, aquachrome, flattransparentchrome
