## Standard Buttons styled for compact search toolbars.

import ./buttons
import ../accessibility/accessibility
import ../core/types
import ../themes
import ../drawing

const
  ChevronRight = "M6 3 L11 8 L6 13 L4.8 11.8 L8.6 8 L4.8 4.2 Z"
  ChevronDown = "M3 6 L8 11 L13 6 L11.8 4.8 L8 8.6 L4.2 4.8 Z"
  ArrowUp = "M7.2 13 L7.2 5.2 L4.2 8.2 L3 7 L8 2 L13 7 L11.8 8.2 L8.8 5.2 L8.8 13 Z"
  ArrowDown = "M7.2 3 L7.2 10.8 L4.2 7.8 L3 9 L8 14 L13 9 L11.8 7.8 L8.8 10.8 L8.8 3 Z"
  Close =
    "M4.2 3 L8 6.8 L11.8 3 L13 4.2 L9.2 8 L13 11.8 L11.8 13 L8 9.2 L4.2 13 L3 11.8 L6.8 8 L3 4.2 Z"

type SearchSymbol = enum
  expand, collapse, previous, next, dismiss

const paths = [ChevronRight, ChevronDown, ArrowUp, ArrowDown, Close]

# Building another search bar must not send another copy of each icon to
# every idle renderer. Image handles belong to the thread that created them.
var icons {.threadvar.}: array[SearchSymbol, SvgMtsdfResource]

proc searchIcon(title: string): SvgMtsdfResource =
  let symbol = case title
    of "›": expand
    of "⌄": collapse
    of "↑": previous
    of "↓": next
    of "×", "X": dismiss
    else: return
  if icons[symbol].len == 0:
    icons[symbol] = newSvgMtsdfResource(
      "<svg width=\"16\" height=\"16\" viewBox=\"0 0 16 16\"><path d=\"" & paths[symbol.ord] &
        "\"/></svg>",
      "nimkit-search-" & title,
    )
  icons[symbol]

proc newSearchButton*(title: string, symbol = false): Button =
  result = newButton(title)
  result.addStyleClass(ToolbarButtonStyleClass)
  if symbol:
    result.addStyleClass(ToolbarSymbolStyleClass)
    result.icon = searchIcon(title)

proc newExpressionButton*(): Button =
  result = newSearchButton(".*", symbol = true)
  result.buttonType = btToggle
  result.accessibilityLabel = "Use Reni regular expressions"
  result.toolTip = "Use Reni regular expressions"

proc showSearchDisclosure*(button: Button, expanded: bool) =
  button.title = if expanded: "⌄" else: "›"
  button.icon = searchIcon(button.title)
