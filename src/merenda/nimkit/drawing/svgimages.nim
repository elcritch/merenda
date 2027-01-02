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
  DisclosureTriangleSvg = """<svg width="16" height="16" viewBox="0 0 16 16">
    <path d="M3.75 3L12.25 8L3.75 13Z"/>
  </svg>"""
  DisclosureChevronSvg = """<svg width="16" height="16" viewBox="0 0 16 16">
    <path d="M4.97 3.53A0.75 0.75 0 0 1 6.03 2.47L11.03 7.47A0.75 0.75 0 0 1 11.03 8.53
             L6.03 13.53A0.75 0.75 0 0 1 4.97 12.47L9.44 8Z"/>
  </svg>"""
  WindowCloseSvg = """<svg width="16" height="16" viewBox="0 0 16 16">
    <path d="M3.4 2.34L8 6.94l4.6-4.6 1.06 1.06L9.06 8l4.6 4.6-1.06 1.06L8 9.06
             l-4.6 4.6-1.06-1.06L6.94 8 2.34 3.4Z"/>
  </svg>"""
  WindowMaximizeSvg = """<svg width="16" height="16" viewBox="0 0 16 16">
    <path d="M9 2h5v5l-1.9-1.9-2.6 2.6-1.2-1.2 2.6-2.6Z
             M7 14H2V9l1.9 1.9 2.6-2.6 1.2 1.2-2.6 2.6Z"/>
  </svg>"""
  WindowMinimizeSvg = """<svg width="16" height="16" viewBox="0 0 16 16">
    <path d="M3 7.25h10v1.5H3z"/>
  </svg>"""

var
  sunResource {.threadvar.}: SvgMtsdfResource
  moonResource {.threadvar.}: SvgMtsdfResource
  disclosureTriangleResource {.threadvar.}: SvgMtsdfResource
  disclosureChevronResource {.threadvar.}: SvgMtsdfResource
  windowCloseResource {.threadvar.}: SvgMtsdfResource
  windowMaximizeResource {.threadvar.}: SvgMtsdfResource
  windowMinimizeResource {.threadvar.}: SvgMtsdfResource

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

proc disclosureTriangleIcon*(): SvgMtsdfResource =
  ## Return a tintable filled triangle that points right, for folding content.
  if disclosureTriangleResource.len == 0:
    disclosureTriangleResource =
      newSvgMtsdfResource(DisclosureTriangleSvg, "nimkit-disclosure-triangle")
  disclosureTriangleResource

proc disclosureChevronIcon*(): SvgMtsdfResource =
  ## Return a tintable chevron that points right, for folding content.
  if disclosureChevronResource.len == 0:
    disclosureChevronResource =
      newSvgMtsdfResource(DisclosureChevronSvg, "nimkit-disclosure-chevron")
  disclosureChevronResource

proc windowCloseIcon*(): SvgMtsdfResource =
  ## Return a tintable cross for a title bar's close button.
  if windowCloseResource.len == 0:
    windowCloseResource = newSvgMtsdfResource(WindowCloseSvg, "nimkit-window-close")
  windowCloseResource

proc windowMaximizeIcon*(): SvgMtsdfResource =
  ## Return a tintable pair of outward arrows for a title bar's maximize button.
  if windowMaximizeResource.len == 0:
    windowMaximizeResource =
      newSvgMtsdfResource(WindowMaximizeSvg, "nimkit-window-maximize")
  windowMaximizeResource

proc windowMinimizeIcon*(): SvgMtsdfResource =
  ## Return a tintable bar for a title bar's minimize button.
  if windowMinimizeResource.len == 0:
    windowMinimizeResource =
      newSvgMtsdfResource(WindowMinimizeSvg, "nimkit-window-minimize")
  windowMinimizeResource
