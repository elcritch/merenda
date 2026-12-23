## View hierarchy, protocols, layout, bindings, and image and canvas views.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_view"
  else:
    include merenda_nimkit_view
  import sigils/selectors
  import ./view/viewbindings

  export selectors, viewbindings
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
