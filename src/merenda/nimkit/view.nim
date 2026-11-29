## View hierarchy, protocols, layout, bindings, and image and canvas views.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/view as wrapper
  import merenda/nimkit/bindings/dynviewbindings
  from merenda/nimkit/bindings/dynlib import nil
  import merenda/nimkit/bindings/canvasdefaults
  import ./view/[layoutanchors, layoutdsl]
  from ./drawing import
    DrawContext, ZLevel, ViewDrawingProtocol, drawsStyledBackground, drawLevel,
    drawUnderlay, draw, drawOverlay
  export
    DrawContext, ZLevel, ViewDrawingProtocol, drawsStyledBackground, drawLevel,
    drawUnderlay, draw, drawOverlay
  export canvasdefaults, layoutdsl, dynlib.addSubviews
  export layoutanchors except contentLayoutGuide, LayoutEdges
  export
    dynviewbindings, dynlib.initViewFields, dynlib.newView, dynlib.pinEdges,
    dynlib.contentLayoutGuide, dynlib.rect, dynlib.LayoutEdges, dynlib.AllLayoutEdges
  export wrapper except
    initCanvasViewFields, newCanvasView, fill, arc, ellipse, initViewFields, newView,
    pinEdges, contentLayoutGuide, newBindingScope, resumeBindings, addSubviews
else:
  import sigils/selectors as sigilSelectors
  from figdraw import ZLevel
  from ./core/types import IntrinsicSize
  from ./drawing/drawing import DrawContext
  from ./themes/themecore import StyleContext
  import ./core/selectors
  import ./view/[canvasviews, imageviews, viewbindings, viewprotos, views]

  export canvasviews, imageviews, viewbindings, views
  export viewprotos except ViewSuperviewLifecycleSlots
  export sigilSelectors, DrawContext, IntrinsicSize, StyleContext, ZLevel
  export
    selectors.ViewDrawingProtocol, selectors.drawsStyledBackground, selectors.drawLevel,
    selectors.drawUnderlay, selectors.draw, selectors.drawOverlay
  export
    selectors.ViewLayoutProtocol, selectors.layoutStyleContext,
    selectors.managesSubviewLayout, selectors.layoutIntrinsicContentSize,
    selectors.updateConstraints, selectors.layoutSubviews, selectors.layout

  when defined(features.merenda.uirelays):
    import ./view/uirelaysviews
    export uirelaysviews
