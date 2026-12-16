## Route pane shortcuts through the current parent after tab moves and splits.

import merenda/nimkit/[core, view]
import ./panekeys

protocol KosmoPaneHostProtocol:
  method handleReaderPaneKey*(event: KeyEvent): bool
  method handleTerminalPaneCommand*(command: KosmoPaneCommand): bool

proc routeReaderPaneKey*(
    reader: View, event: KeyEvent, handler: proc(event: KeyEvent): bool {.closure.}
): bool =
  if not handler.isNil:
    return handler(event)
  let host = reader.superview()
  if not host.isNil and host.respondsTo(handleReaderPaneKey()):
    result = host.handleReaderPaneKey(event)
