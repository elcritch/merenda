import ./themes/contentthemepalettes
export contentthemepalettes

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_themes"
  else:
    include merenda_nimkit_themes
  import ./themes/stylevalues

  export stylevalues
else:
  import ./themes/themecore
  import ./themes/defaulttheme
  import ./themes/darkbsdtheme
  import ./themes/macostheme
  import ./themes/adaptivetheme
  import ./themes/gtk4theme
  import ./themes/peachytheme
  import ./themes/punchtheme
  import ./themes/seafoamtheme
  import ./themes/synthwave83theme
  import ./themes/windows11theme
  import ./themes/cssthemes

  export themecore except
    LayoutStyleSelection, layoutStyleSelection, constraintCount, validStyleConstraint,
    layoutAttributeCategory
  export
    defaulttheme, darkbsdtheme, macostheme, adaptivetheme, peachytheme, punchtheme,
    seafoamtheme, synthwave83theme, gtk4theme, windows11theme, cssthemes
