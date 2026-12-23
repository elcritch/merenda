## Embedded CSS theme definitions.

import ./[defaulttheme, macostheme, themecore]
import ./private/bundledthemes

const
  Gtk4Css = staticRead("stylesheets/gtk4.css")
  Gtk4DarkCss = staticRead("stylesheets/gtk4-dark.css")

var gtk4CssCache {.threadvar.}: BundledThemeCache
var gtk4DarkCssCache {.threadvar.}: BundledThemeCache

proc initGtk4Theme*(): Theme =
  ## Flat light controls with libadwaita's metrics and blue accent.
  bundledTheme(Gtk4Css, initMacOSTheme(), gtk4CssCache)

proc initGtk4DarkTheme*(): Theme =
  ## The GTK4 theme with libadwaita's dark palette.
  bundledTheme(Gtk4DarkCss, initGtk4Theme(), gtk4DarkCssCache)

registerThemeFactory("gtk4", initGtk4Theme)
registerThemeFactory("gtk", initGtk4Theme)
registerThemeFactory("adwaita", initGtk4Theme)
registerThemeFactory("gtk4-dark", initGtk4DarkTheme)
registerThemeFactory("gtk-dark", initGtk4DarkTheme)
registerThemeFactory("adwaita-dark", initGtk4DarkTheme)
