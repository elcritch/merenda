## Typed event handlers for the native DirectViews runtime.
import std/macros
from sigils/selectors import DynamicAgent
from ../core/selectors import ActionSelector
import ../view/views
import ../controls/buttons
import ../text/textfields
import ./[actions, runtime]

proc takeActionParameter(params, callback: NimNode): tuple[name, typ: NimNode] =
  if params.len < 2:
    error(
      "DirectView handlers take a typed sender, receiver, and optional context",
      callback,
    )
  let parameter = params[1]
  if parameter.kind != nnkIdentDefs or parameter[^2].kind == nnkEmpty:
    error("Specify a type for the DirectView sender and receiver parameters", parameter)
  result = (parameter[0], parameter[^2])
  if parameter.len == 3:
    params.del(1)
  else:
    parameter.del(0)

proc directAction(widget, receiver, context, callback: NimNode): NimNode =
  if callback.kind notin {nnkDo, nnkLambda}:
    error("DirectView actions with explicit context require an inline proc", callback)
  let
    handler = callback.copyNimTree()
    params = handler.params
    (senderName, senderType) = takeActionParameter(params, callback)
    (receiverName, receiverType) = takeActionParameter(params, callback)
    sender = ident(genSym(nskParam, "directViewSender").repr)
    boundReceiver = ident(genSym(nskParam, "directViewReceiver").repr)
    body = handler.body
  params.insert(1, newIdentDefs(boundReceiver, receiver.getTypeInst()))
  params.add newIdentDefs(sender, bindSym"DynamicAgent")
  handler.body = quote:
    if `sender` of `senderType`:
      let
        `senderName` = `senderType`(`sender`)
        `receiverName`: `receiverType` = `boundReceiver`
      `body`

  let action = newCall(bindSym"viewAction", receiver)
  if context.kind != nnkEmpty:
    action.add context
  action.add handler
  result = quote:
    when typeof(`widget`) is `senderType`:
      `action`
    else:
      {.error: "The first DirectView handler parameter must have the widget's type".}

proc bindDirectAction[R: Responder](
    _: View, receiver: R, action: ActionSelector
): ViewAction =
  initViewAction(action, receiver)

proc invokeDirectHandler[W: View, R: Responder, S, O: DynamicAgent](
    receiver: R, handler: proc(sender: S, owner: O) {.nimcall.}, sender: DynamicAgent
) {.nimcall.} =
  if not handler.isNil and sender of W:
    handler(W(sender), receiver)

proc bindDirectAction[W: View, R: Responder, S, O: DynamicAgent](
    _: W, receiver: R, handler: proc(sender: S, owner: O) {.nimcall.}
): ViewAction =
  viewAction(receiver, handler, invokeDirectHandler[W, R, S, O])

macro directViewAction(widget, receiver: typed, handler: untyped): untyped =
  if handler.kind in {nnkDo, nnkLambda}:
    directAction(widget, receiver, newEmptyNode(), handler)
  else:
    newCall(bindSym"bindDirectAction", widget, receiver, handler)

macro directViewAction(widget, receiver, context: typed, handler: untyped): untyped =
  directAction(widget, receiver, context, handler)

template onAction*(button: Button, receiver: typed, handler: untyped) =
  ## Register a selector or sender-first handler during DirectView composition.
  let widget = button
  widget.setAction(directViewAction(widget, receiver, handler))

template onAction*(button: Button, receiver, context: typed, handler: untyped) =
  let widget = button
  widget.setAction(directViewAction(widget, receiver, context, handler))

template onChange*(field: TextField, receiver: typed, handler: untyped) =
  ## Register a selector or sender-first text change handler during composition.
  let widget = field
  widget.setChange(directViewAction(widget, receiver, handler))

template onChange*(field: TextField, receiver, context: typed, handler: untyped) =
  let widget = field
  widget.setChange(directViewAction(widget, receiver, context, handler))
