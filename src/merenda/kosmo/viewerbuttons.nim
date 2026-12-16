## Compact actions shared by Kosmo's document viewer toolbars.

import merenda/nimkit/[accessibility, controls, drawing, themes, view]

const RefreshIconSvg =
  """<svg width="16" height="16" viewBox="0 0 24 24"><path d="M19 4v6h-6l2.4-2.4A6 6 0 1 0 18 12h2a8 8 0 1 1-3.2-6.4L19 4z"/></svg>"""

const SidebarIconSvg =
  """<svg width="16" height="16" viewBox="0 0 24 24"><path fill-rule="evenodd" d="M4 3h16a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zm0 2v14h5V5H4zm7 0v14h9V5h-9z"/></svg>"""

var sidebarIcon {.threadvar.}: SvgMtsdfResource
var refreshIcon {.threadvar.}: SvgMtsdfResource

proc newViewerRefreshButton*(label: string): Button =
  ## Create a compact icon button with a readable accessibility label and tooltip.
  if refreshIcon.len == 0:
    refreshIcon = newSvgMtsdfResource(RefreshIconSvg, "kosmo-viewer-refresh")
  result = newButton(label)
  result.addStyleClass(ToolbarButtonStyleClass)
  result.icon = refreshIcon
  result.accessibilityLabel = label
  result.toolTip = label

proc newViewerSidebarButton*(label: string): Button =
  if sidebarIcon.len == 0:
    sidebarIcon = newSvgMtsdfResource(SidebarIconSvg, "kosmo-viewer-sidebar")
  result = newButton(label)
  result.addStyleClass(ToolbarButtonStyleClass)
  result.icon = sidebarIcon
  result.accessibilityLabel = label
  result.toolTip = label
