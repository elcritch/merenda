when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_drawing"
  else:
    include merenda_nimkit_drawing
  import ./drawing/drawlevels
  export drawlevels
  from ./themes/stylevalues import fill, linear

  export fill, linear
else:
  import ./drawing/drawing
  import ./drawing/rendering
  import ./drawing/images
  import ./drawing/svgimages
  import ./drawing/renderresources
  import ./drawing/renderscenes
  import ./drawing/textrendering
  import ./drawing/chrome
  import ./drawing/chromes/adwaitachrome
  import ./drawing/chromes/aquachrome
  import ./drawing/chromes/flattransparentchrome
  import ./drawing/chromes/fluentchrome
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
  export textrendering except applyTextRendering, recordTextRenderingSupport
  export chrome, adwaitachrome, aquachrome, flattransparentchrome, fluentchrome
