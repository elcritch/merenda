## Embedded CSS theme definitions.

import ./[defaulttheme, macostheme, themecore]
import ./private/bundledthemes

const
  Windows11Css = staticRead("stylesheets/windows11.css")
  Windows11DarkCss = staticRead("stylesheets/windows11-dark.css")

var windows11CssCache {.threadvar.}: BundledThemeCache
var windows11DarkCssCache {.threadvar.}: BundledThemeCache

proc initWindows11Theme*(): Theme =
  ## Light Fluent surfaces, control metrics and accent, as in WinUI 3.
  bundledTheme(Windows11Css, initMacOSTheme(), windows11CssCache)

proc initWindows11DarkTheme*(): Theme =
  ## The Windows 11 theme with Fluent's dark palette.
  bundledTheme(Windows11DarkCss, initWindows11Theme(), windows11DarkCssCache)

registerThemeFactory("windows11", initWindows11Theme)
registerThemeFactory("windows", initWindows11Theme)
registerThemeFactory("fluent", initWindows11Theme)
registerThemeFactory("windows11-dark", initWindows11DarkTheme)
registerThemeFactory("windows-dark", initWindows11DarkTheme)
registerThemeFactory("fluent-dark", initWindows11DarkTheme)
