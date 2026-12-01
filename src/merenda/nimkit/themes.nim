when defined(merendaNimkitDynlib):
  import merenda_nimkit_themes
  import ./themes/stylevalues

  export stylevalues
  export merenda_nimkit_themes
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
