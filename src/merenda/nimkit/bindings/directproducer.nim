## Concrete widget casts and callbacks for the retained DirectViews runtime.
import ../../nimkit as kit
from sigils/reactive import SigilBase, toSigilName
import ../../foundation/backrefs
import ./callbackerrors
import ../directviews/[actions, runtime, collectionrows, modelbindings]

template exportWidget(T: typedesc) =
  proc readWidget*(node: DirectNode, widget: var T) =
    let view = node.view
    if not view.isNil and not (view of T):
      raise newException(ValueError, "retained DirectView widget has a different type")
    widget = T(view)

exportWidget(kit.View)
exportWidget(kit.Button)
exportWidget(kit.Label)
exportWidget(kit.StackView)
exportWidget(kit.TextField)
exportWidget(DirectView)
exportWidget(kit.CollectionView)
exportWidget(kit.TableView)

proc setDirectAction*(
    button: kit.Button, receiver: kit.Responder, action: kit.ActionSelector
) =
  button.setAction(initViewAction(action, receiver))

proc setDirectChange*(
    field: kit.TextField, receiver: kit.Responder, action: kit.ActionSelector
) =
  field.setChange(initViewAction(action, receiver))

# The native action adapter holds the receiver weakly and checks the sender
# before calling back into the consumer with the typed widget handle.
proc typedAction[T: kit.View](
    receiver: kit.Responder,
    handler: proc(widget: T, receiver: kit.Responder) {.closure.},
): ViewAction =
  proc invoke(
      receiver: kit.Responder, handler: typeof(handler), sender: kit.DynamicAgent
  ) =
    if sender of T and not handler.isNil:
      handler(T(sender), receiver)

  viewAction(receiver, handler, invoke)

proc setDirectAction*(
    button: kit.Button,
    receiver: kit.Responder,
    handler: proc(widget: kit.Button, receiver: kit.Responder) {.closure.},
) =
  button.setAction(typedAction(receiver, handler))

proc setDirectChange*(
    field: kit.TextField,
    receiver: kit.Responder,
    handler: proc(widget: kit.TextField, receiver: kit.Responder) {.closure.},
) =
  field.setChange(typedAction(receiver, handler))

type
  ApplyValue =
    proc(target, owner: kit.Responder, failure: var CallbackFailure) {.closure.}
  PrepareValue =
    proc(owner: kit.Responder, failure: var CallbackFailure): ApplyValue {.closure.}
  PreparedValue = object
    owner: BackRef[kit.Responder]
    apply: ApplyValue

proc read(owner: kit.Responder, prepare: PrepareValue): PreparedValue =
  var failure: CallbackFailure
  result.apply = prepare(owner, failure)
  failure.check()
  result.owner.target = owner

proc apply(target: kit.Responder, value: PreparedValue) =
  let owner = value.owner{}
  if not owner.isNil:
    var failure: CallbackFailure
    value.apply(target, owner, failure)
    failure.check()

proc bindDirectValue*(
    scope: kit.BindingScope,
    id: string,
    source: SigilBase,
    receiver, target: kit.Responder,
    prepare: PrepareValue,
    initialApply: bool,
) =
  # The native binding checks the generation and weak target between the read
  # and apply callbacks. A getter may replace its own subscription synchronously.
  kit.bindSigilValue(
    scope, id, source, receiver, prepare, read, target, apply, initialApply
  )

proc bindDirectValue*(
    scope: kit.BindingScope,
    id: string,
    source: kit.Responder,
    signal: string,
    receiver, target: kit.Responder,
    prepare: PrepareValue,
    initialApply: bool,
) =
  kit.bindValue(
    scope,
    id,
    source,
    toSigilName(signal),
    receiver,
    prepare,
    read,
    target,
    apply,
    initialApply,
  )

type
  ReadText = proc(
    owner: kit.Responder, context: CallbackContext, failure: var CallbackFailure
  ): string {.nimcall.}
  WriteText = proc(
    owner: kit.Responder,
    context: CallbackContext,
    text: string,
    failure: var CallbackFailure,
  ) {.nimcall.}
  TextBinding = tuple[context: CallbackContext, read: ReadText, write: WriteText]

proc readText(owner: kit.Responder, binding: TextBinding): string =
  var failure: CallbackFailure
  result = binding.read(owner, binding.context, failure)
  failure.check()

proc writeText(owner: kit.Responder, binding: TextBinding, text: string) =
  var failure: CallbackFailure
  binding.write(owner, binding.context, text, failure)
  failure.check()

proc bindDirectText*(
    scope: kit.BindingScope,
    id: string,
    source: SigilBase,
    receiver: kit.Responder,
    field: kit.TextField,
    context: CallbackContext,
    read: ReadText,
    write: WriteText,
) =
  kit.bindTextField(
    scope, id, source, receiver, (context, read, write), readText, field, writeText
  )

proc bindDirectText*(
    scope: kit.BindingScope,
    id: string,
    source: kit.Responder,
    signal: string,
    receiver: kit.Responder,
    field: kit.TextField,
    context: CallbackContext,
    read: ReadText,
    write: WriteText,
) =
  kit.bindTextField(
    scope,
    id,
    source,
    toSigilName(signal),
    receiver,
    (context, read, write),
    readText,
    field,
    writeText,
  )
