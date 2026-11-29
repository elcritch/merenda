proc readWithGetter[R, T](
    receiver: R, getter: proc(receiver: R): T {.nimcall.}
): T {.nimcall.} =
  getter(receiver)

template bindValue*(
    scope: BindingScope,
    id: string,
    controller: typed,
    signal: untyped,
    getter, target, setter: untyped,
    initialApply: bool = true,
) =
  ## Observe a controller signal and read from that controller without extra context.
  block:
    let owner = controller
    type Receiver = typeof(owner)
    type Value = typeof(getter(owner))
    let read: proc(receiver: Receiver): Value {.nimcall.} = getter
    bindValue(
      scope,
      id,
      owner,
      signal,
      owner,
      read,
      readWithGetter[Receiver, Value],
      target,
      setter,
      initialApply,
    )

proc bindValue*[T, V](
    scope: BindingScope,
    id: string,
    input: Sigil[T],
    target: V,
    apply: proc(target: V, value: T) {.nimcall.},
) =
  ## Bind a Sigil directly to a weak widget target. The scope retains the input;
  ## callers need no extra receiver, context, or forwarding getter.
  proc readInput(target: V, input: Sigil[T]): T {.nimcall.} =
    unBindSigilEvents:
      result = input{}

  bindSigilValue(scope, id, input, target, input, readInput, target, apply)

proc bindValue*[T, V](
    scope: BindingScope,
    id: string,
    input: CollectionValue[T],
    target: V,
    apply: proc(target: V, value: T) {.nimcall.},
) =
  ## Read-only collection projection, sharing the normal binding lifetime.
  proc readInput(target: V, input: CollectionValue[T]): T {.nimcall.} =
    input.snapshot()

  bindSigilValue(scope, id, input, target, input, readInput, target, apply)

proc bindValue*[K, T, V](
    scope: BindingScope,
    id: string,
    input: CollectionSigil[K, T],
    target: V,
    apply: proc(target: V, value: seq[T]) {.nimcall.},
) =
  proc readInput(target: V, input: CollectionSigil[K, T]): seq[T] {.nimcall.} =
    input.snapshot()

  bindSigilValue(scope, id, input, target, input, readInput, target, apply)

type TextCallbacks[R] = object
  read: proc(receiver: R): string {.nimcall.}
  write: proc(receiver: R, text: string) {.nimcall.}

proc readReceiverText[R](receiver: R, callbacks: TextCallbacks[R]): string {.nimcall.} =
  callbacks.read(receiver)

proc editReceiverText[R](
    receiver: R, callbacks: TextCallbacks[R], text: string
) {.nimcall.} =
  callbacks.write(receiver, text)

template bindTextField*(
    scope: BindingScope,
    id: string,
    controller: typed,
    signal: untyped,
    getter, field, edit: untyped,
) =
  ## Use a controller's change signal and read and edit procs without extra context.
  block:
    let owner = controller
    type Receiver = typeof(owner)
    let callbacks = TextCallbacks[Receiver](read: getter, write: edit)
    bindTextField(
      scope,
      id,
      owner,
      signal,
      callbacks,
      readReceiverText[Receiver],
      field,
      editReceiverText[Receiver],
    )

template bindTextField*[T](
    scope: BindingScope,
    id: string,
    input: Sigil[T] | CollectionValue[T],
    receiver, getter, field, edit: untyped,
) =
  ## Observe a Sigil and use read and edit procs without extra context.
  block:
    let owner = receiver
    type Receiver = typeof(owner)
    let callbacks = TextCallbacks[Receiver](read: getter, write: edit)
    bindTextField(
      scope,
      id,
      input,
      owner,
      callbacks,
      readReceiverText[Receiver],
      field,
      editReceiverText[Receiver],
    )
