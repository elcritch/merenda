## Embedded CSS theme definitions.

import ./[defaulttheme, macostheme, themecore]
import ./private/bundledthemes

const
  SeafoamCss = staticRead("stylesheets/seafoam.css")
  SeafoamDarkCss = staticRead("stylesheets/seafoam-dark.css")

var seafoamCssCache {.threadvar.}: BundledThemeCache
var seafoamDarkCssCache {.threadvar.}: BundledThemeCache

proc initSeafoamTheme*(): Theme =
  ## Light slate surfaces with a mint accent.
  bundledTheme(SeafoamCss, initMacOSTheme(), seafoamCssCache)

proc initSeafoamDarkTheme*(): Theme =
  ## Navy surfaces with glossy slate controls and a mint accent.
  bundledTheme(SeafoamDarkCss, initSeafoamTheme(), seafoamDarkCssCache)

registerThemeFactory("seafoam", initSeafoamTheme)
registerThemeFactory("seafoam-light", initSeafoamTheme)
registerThemeFactory("seafoam-dark", initSeafoamDarkTheme)
registerThemeFactory("dark-seafoam", initSeafoamDarkTheme)
