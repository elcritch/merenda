## Share the native responder and its default accessibility implementation with Sigils clients.
import ../accessibility/protocols as a11y
import ../responder/responders as responders
from sigils/selectors import DynamicAgent, ProtocolImplementation

proc asDynamicAgent*(responder: responders.Responder): DynamicAgent =
  responders.asDynamicAgent(responder)

proc defaultAccessibilityImplementation*(): ProtocolImplementation =
  a11y.DefaultAccessibilityProtocol.init()

proc focusable*(responder: responders.Responder): bool =
  responders.focusable(responder)

proc `focusable=`*(responder: responders.Responder, value: bool) =
  responders.`focusable=`(responder, value)
