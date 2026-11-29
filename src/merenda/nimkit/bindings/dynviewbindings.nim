## Public lifetime and text-binding operations on a library-owned binding scope.
import merenda_nimkit_abi as abi
from merenda/foundation/backrefs import BackRef
import sigils/[collections, reactive]
import ./callbackerrors

export
  abi.BindingScope, abi.isActive, abi.onSchedule, abi.flushBindings,
  abi.suspendBindings, abi.removeBinding, abi.beginBindings, abi.endBindings,
  abi.ownsText, abi.relinquishText, abi.dispose, abi.hasPendingBindings,
  abi.bindTextField

proc newBindingScope*(preview = false): BindingScope =
  abi.newBindingScope(preview)

proc newBindingScope*(owner: BackRef[Responder], preview = false): BindingScope =
  abi.newBindingScope(owner, preview)

proc resumeBindings*(scope: BindingScope, flush = true) =
  abi.resumeBindings(scope, flush)

type ApplyValue =
  proc(target, owner: Responder, failure: var CallbackFailure) {.closure.}

type PrepareValue =
  proc(owner: Responder, error: var CallbackFailure): ApplyValue {.closure.}

proc prepareValue[R, C, V, T](
    context: C,
    getter: proc(receiver: R, context: C): T {.nimcall.},
    setter: proc(target: V, value: T) {.nimcall.},
): PrepareValue =
  result = proc(owner: Responder, failure: var CallbackFailure): ApplyValue =
    captureCallbackError(failure):
      let value = getter(R(owner), context)
      result = proc(widget, owner: Responder, error: var CallbackFailure) =
        captureCallbackError(error):
          setter(V(widget), value)

proc bindSigilValue*[R, C, V, T](
    scope: BindingScope,
    id: string,
    source: SigilBase,
    receiver: R,
    context: C,
    getter: proc(receiver: R, context: C): T {.nimcall.},
    target: V,
    setter: proc(target: V, value: T) {.nimcall.},
    initialApply = true,
) =
  abi.bindDirectValue(
    scope,
    id,
    source,
    receiver,
    target,
    prepareValue(context, getter, setter),
    initialApply,
  )

template bindingSignal(signal: untyped): string =
  when compiles(reactive.SigilName(signal)):
    $reactive.SigilName(signal)
  else:
    $signalName(signal)

template bindValue*(
    scope: BindingScope,
    id: string,
    source: Responder,
    signal: untyped,
    receiver, context, getter, target, setter: untyped,
    initialApply: bool = true,
) =
  abi.bindDirectValue(
    scope,
    id,
    source,
    bindingSignal(signal),
    receiver,
    target,
    prepareValue(context, getter, setter),
    initialApply,
  )

type TextBinding[R, C] = ref object of CallbackContext
  context: C
  getter: proc(receiver: R, context: C): string {.nimcall.}
  edit: proc(receiver: R, context: C, text: string) {.nimcall.}

proc sameTextBinding[R, C](a, b: CallbackContext, failure: var CallbackFailure): bool =
  let left = TextBinding[R, C](a)
  let right = TextBinding[R, C](b)
  when compiles(left.context == right.context):
    captureCallbackError(failure):
      result = left.getter == right.getter and left.context == right.context

proc readText[R, C](
    owner: Responder, context: CallbackContext, failure: var CallbackFailure
): string =
  let binding = TextBinding[R, C](context)
  captureCallbackError(failure):
    result = binding.getter(R(owner), binding.context)

proc writeText[R, C](
    owner: Responder,
    context: CallbackContext,
    value: string,
    failure: var CallbackFailure,
) =
  let binding = TextBinding[R, C](context)
  captureCallbackError(failure):
    binding.edit(R(owner), binding.context, value)

proc bindText[S, R, C](
    scope: BindingScope,
    id: string,
    source: S,
    signal: string,
    receiver: R,
    context: C,
    getter: proc(receiver: R, context: C): string {.nimcall.},
    field: TextField,
    edit: proc(receiver: R, context: C, text: string) {.nimcall.},
) =
  let binding = TextBinding[R, C](
    context: context, getter: getter, edit: edit, matches: sameTextBinding[R, C]
  )
  when S is SigilBase:
    abi.bindDirectText(
      scope, id, source, receiver, field, binding, readText[R, C], writeText[R, C]
    )
  else:
    abi.bindDirectText(
      scope,
      id,
      source,
      signal,
      receiver,
      field,
      binding,
      readText[R, C],
      writeText[R, C],
    )

template bindTextField*(
    scope: BindingScope,
    id: string,
    input: SigilBase,
    receiver, context, getter, field, edit: untyped,
) =
  bindText(scope, id, input, "", receiver, context, getter, field, edit)

template bindTextField*(
    scope: BindingScope,
    id: string,
    source: Responder,
    signal: untyped,
    receiver, context, getter, field, edit: untyped,
) =
  bindText(
    scope, id, source, bindingSignal(signal), receiver, context, getter, field, edit
  )

template bindTextField*[R, C](
    scope: BindingScope,
    id: string,
    controller: R,
    signal: untyped,
    context: C,
    getter: proc(receiver: R, context: C): string {.nimcall.},
    field, edit: untyped,
) =
  bindTextField(scope, id, controller, signal, controller, context, getter, field, edit)

include ../view/private/bindingfrontend
