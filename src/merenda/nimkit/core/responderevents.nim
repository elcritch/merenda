## Input selectors shared by native responder dispatch and its clients.
import sigils/selectors
import ./events

## Event handler return contract:
## returning ``true`` means the handler consumed the event and bubbling should stop;
## returning ``false`` means the event was not handled and should continue to the
## next responder in the chain.
protocol ResponderEventProtocol:
  method mouseCancelled*() {.optional.}
  method mouseDown*(event: MouseEvent): bool {.optional.}
  method mouseUp*(event: MouseEvent): bool {.optional.}
  method rightMouseDown*(event: MouseEvent): bool {.optional.}
  method rightMouseDragged*(event: MouseEvent): bool {.optional.}
  method rightMouseUp*(event: MouseEvent): bool {.optional.}
  method otherMouseDown*(event: MouseEvent): bool {.optional.}
  method otherMouseDragged*(event: MouseEvent): bool {.optional.}
  method otherMouseUp*(event: MouseEvent): bool {.optional.}
  method mouseEntered*(event: MouseEvent): bool {.optional.}
  method mouseExited*(event: MouseEvent): bool {.optional.}
  method mouseMoved*(event: MouseEvent): bool {.optional.}
  method mouseDragged*(event: MouseEvent): bool {.optional.}
  method mouseTrackingTick*(event: MouseEvent): bool {.optional.}
  method cursorUpdate*(event: MouseEvent): bool {.optional.}
  method updateTrackingAreas*(event: MouseEvent): bool {.optional.}
  method wantsForwardedScrollEvents*(event: ScrollEvent): bool {.optional.}
  method scrollWheel*(event: ScrollEvent): bool {.optional.}
  method keyDown*(event: KeyEvent): bool {.optional.}
  method keyUp*(event: KeyEvent): bool {.optional.}
  method flagsChanged*(event: KeyEvent): bool {.optional.}
  method helpRequested*(event: MouseEvent): bool {.optional.}
