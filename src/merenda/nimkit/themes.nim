when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/themes as wrapper
  from ./themes/appearancevalues import
    BoxShadow, BoxShadowKind, StyleContext, StyleRole, controlStyle, initStyleContext,
    initBoxShadow, dropShadow, insetShadow
  export
    wrapper, BoxShadow, BoxShadowKind, StyleContext, StyleRole, controlStyle,
    initStyleContext, initBoxShadow, dropShadow, insetShadow
else:
  import ./themes/contentthemepalettes
  import ./themes/themecore
  import ./themes/defaulttheme
  import ./themes/darkbsdtheme
  import ./themes/macostheme
  import ./themes/adaptivetheme
  import ./themes/nebulatheme
  import ./themes/peachytheme
  import ./themes/punchtheme
  import ./themes/synthwave83theme
  import ./themes/cssthemes

  export contentthemepalettes
  export themecore except
    LayoutStyleSelection, layoutStyleSelection, constraintCount, validStyleConstraint,
    layoutAttributeCategory
  export
    defaulttheme, darkbsdtheme, macostheme, adaptivetheme, nebulatheme, peachytheme,
    punchtheme, synthwave83theme, cssthemes
