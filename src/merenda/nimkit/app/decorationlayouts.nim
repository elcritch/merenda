## The order and side of the window buttons in a title bar an app draws itself.
##
## Layouts use GTK's syntax: the buttons at the start, a colon, the buttons at
## the end, as in `"close:maximize"` or `"icon,menu:minimize,maximize,close"`.
## Names other than `minimize`, `maximize` and `close` (such as `icon`, `menu`
## or `appmenu`) are ignored.

import std/[os, osproc, strutils]

type
  WindowButtonKind* = enum
    ## A button that acts on its window.
    wbkMinimize
    wbkMaximize
    wbkClose

  DecorationLayout* = object
    ## The window buttons at the start and at the end of a title bar, each in
    ## order from left to right.
    start*, finish*: seq[WindowButtonKind]

const
  DecorationLayoutEnv* = "MERENDA_DECORATION_LAYOUT"
    ## Overrides the system's layout, in GTK syntax.
  DefaultDecorationLayout* =
    when defined(macosx): "close,minimize,maximize:" else: ":minimize,maximize,close"

var systemLayoutCache {.threadvar.}: string

func parseButtons(side: string): seq[WindowButtonKind] =
  for token in side.split(','):
    case token.strip()
    of "minimize":
      result.add wbkMinimize
    of "maximize":
      result.add wbkMaximize
    of "close":
      result.add wbkClose
    else:
      discard

func parseDecorationLayout*(layout: string): DecorationLayout =
  ## Reads a layout in GTK syntax. Without a colon, every button is at the end.
  let colon = layout.find(':')
  if colon < 0:
    result.finish = parseButtons(layout)
  else:
    result.start = parseButtons(layout[0 ..< colon])
    result.finish = parseButtons(layout[colon + 1 .. ^1])

proc settingOutput(command: string, args: openArray[string]): string =
  ## One line of a settings tool's output, or "" when it is missing or fails.
  if findExe(command).len == 0:
    return
  try:
    let (output, code) = execCmdEx(quoteShellCommand(@[command] & @args))
    if code == 0:
      result = output.strip(chars = {'\'', '"', ' ', '\n', '\r'})
  except OSError, IOError:
    discard

proc readSystemDecorationLayout(): string =
  ## The override wins as given; settings tools count only with a colon, as
  ## an unset or unknown key prints something else.
  result = getEnv(DecorationLayoutEnv)
  if result.len == 0:
    when defined(linux) or defined(bsd):
      result = settingOutput(
        "gsettings", ["get", "org.gnome.desktop.wm.preferences", "button-layout"]
      )
      if ':' notin result:
        result = settingOutput(
          "xfconf-query", ["-c", "xsettings", "-p", "/Gtk/DecorationLayout"]
        )
    if ':' notin result:
      result = DefaultDecorationLayout

proc systemDecorationLayout*(): string =
  ## The desktop's window-button layout: `MERENDA_DECORATION_LAYOUT` if set;
  ## on Linux and BSD GNOME's `button-layout`, else Xfce's
  ## `/Gtk/DecorationLayout`; else the platform's usual order. Read once.
  if systemLayoutCache.len == 0:
    systemLayoutCache = readSystemDecorationLayout()
  systemLayoutCache
