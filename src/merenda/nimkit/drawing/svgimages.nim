## SVG resources for NimKit drawing.

import figdraw/svgs/svgimages as figSvgImages except parseSomePaint

export figSvgImages

const
  SunIconSvg = """<svg width="16" height="16" viewBox="0 0 16 16">
    <path d="M7.25 0.75h1.5v3h-1.5z M7.25 12.25h1.5v3h-1.5z
             M0.75 7.25h3v1.5h-3z M12.25 7.25h3v1.5h-3z
             M2.35 3.4l1.06-1.06 2.12 2.12-1.06 1.06z
             M10.48 11.53l1.06-1.06 2.12 2.12-1.06 1.06z
             M2.35 12.6l2.12-2.12 1.06 1.06-2.12 2.12z
             M10.48 4.47l2.12-2.12 1.06 1.06-2.12 2.12z"/>
    <circle cx="8" cy="8" r="3.1"/>
  </svg>"""
  MoonIconSvg = """<svg width="16" height="16" viewBox="0 0 16 16">
    <path d="M13.95 9.2A6.2 6.2 0 1 1 6.8 2.05a5.15 5.15 0 0 0 7.15 7.15Z"/>
  </svg>"""

var
  sunResource {.threadvar.}: SvgMtsdfResource
  moonResource {.threadvar.}: SvgMtsdfResource

proc sunIcon*(): SvgMtsdfResource =
  ## Return a tintable sun symbol for actions such as switching to light mode.
  if sunResource.len == 0:
    sunResource = newSvgMtsdfResource(SunIconSvg, "nimkit-sun-icon")
  sunResource

proc moonIcon*(): SvgMtsdfResource =
  ## Return a tintable crescent moon symbol for actions such as switching to dark mode.
  if moonResource.len == 0:
    moonResource = newSvgMtsdfResource(MoonIconSvg, "nimkit-moon-icon")
  moonResource
