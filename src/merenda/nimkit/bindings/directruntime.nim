## DirectView client defaults and callbacks. Composition state lives in NimKit.
import merenda_nimkit_abi as abi
from merenda/nimkit/bindings/directviews import composeBody, CollectionRowBuilder
from ../core import AutoRect
from sigils/reactive import unBindSigilEvents, `{}`, Sigil
from sigils/collections import CollectionValue
import ./callbackerrors
import ./dynviewbindings
export dynviewbindings, composeBody, CollectionRowBuilder

export
  abi.DirectNode, abi.DirectView, abi.DirectViewSession, abi.BindingScope, abi.view,
  abi.bindingScope, abi.beginChildren, abi.endChildren, abi.clear, abi.close,
  abi.beginUpdate, abi.endUpdate, abi.abortUpdate, abi.componentChild, abi.endComponent,
  abi.takeDetachedRoot, abi.patchText, abi.`arrangedSizing=`, abi.retireEffects,
  abi.flushBindings, abi.suspendUpdates, abi.resumeUpdates, abi.CollectionRows,
  abi.newCollectionRows, abi.bindCollectionModel, abi.bindTableModel, abi.isNil,
  abi.`==`

proc newDirectView*(frame = AutoRect, detached = false): DirectView =
  abi.newDirectView(frame, detached)

proc newDirectViewSession*(host: StackView, detached = false): DirectViewSession =
  abi.newDirectViewSession(host, detached)

proc child*[T](
    parent: DirectNode, id, widgetType: string, factory: proc(): T {.closure.}
): DirectNode =
  result = abi.reuseChild(parent, id, widgetType)
  if result.isNil:
    result = abi.mountChild(parent, id, widgetType, factory())

proc widgetFor*[T](node: DirectNode, _: typedesc[T]): T =
  ## Check the retained widget's native type before using its opaque handle.
  abi.readWidget(node, result)

template directHandlers(T, event, attach: untyped) =
  proc event*(widget: T, receiver: Responder, action: ActionSelector) =
    attach(widget, receiver, action)

  proc event*[R](
      widget: T, receiver: R, handler: proc(sender: T, receiver: R) {.nimcall.}
  ) =
    # The producer keeps a weak link to receiver and passes it back only while
    # alive. Its concrete type is the type supplied at registration.
    attach(
      widget,
      receiver,
      proc(sender: T, owner: Responder) =
        handler(sender, R(owner)),
    )

  proc event*[R, C](
      widget: T,
      receiver: R,
      context: C,
      handler: proc(sender: T, receiver: R, context: C) {.nimcall.},
  ) =
    attach(
      widget,
      receiver,
      proc(sender: T, owner: Responder) =
        handler(sender, R(owner), context),
    )

directHandlers(Button, onAction, abi.setDirectAction)
directHandlers(TextField, onChange, abi.setDirectChange)

include ../directviews/private/widgetbindings

proc bindBody*[S, R, T](
    node: DirectNode,
    input: S,
    owner: R,
    draw: proc(context: DirectNode, owner: R, value: T) {.nimcall.},
) =
  type Apply = proc(target, owner: Responder, error: var CallbackFailure) {.closure.}
  proc prepare(owner: Responder, error: var CallbackFailure): Apply =
    captureCallbackError(error):
      var value: T
      unBindSigilEvents:
        value = input{}
      result = proc(target, owner: Responder, error: var CallbackFailure) =
        captureCallbackError(error):
          draw(DirectNode(target), R(owner), value)

  abi.bindDirectValue(
    abi.bodyBindingScope(node), "body", input, owner, node, prepare, true
  )
