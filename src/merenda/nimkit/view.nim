## View hierarchy, protocols, layout, bindings, and image and canvas views.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/view as wrapper
  from merenda/nimkit/bindings/viewbindings import
    bindTextField, bindValue, bindSigilValue
  from ./core/types import rect
  import ./view/[layoutanchors, layoutdsl]
  from ./drawing import
    DrawContext, ZLevel, ViewDrawingProtocol, drawsStyledBackground, drawLevel,
    drawUnderlay, draw, drawOverlay
  export
    DrawContext, ZLevel, ViewDrawingProtocol, drawsStyledBackground, drawLevel,
    drawUnderlay, draw, drawOverlay
  export layoutanchors, layoutdsl, rect, bindTextField, bindValue, bindSigilValue
  export wrapper except bindDirectValue, bindDirectText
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
