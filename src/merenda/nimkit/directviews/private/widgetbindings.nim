template bindTextField*(view: View, args: varargs[untyped]): untyped =
  ## Bind a text field using this widget's active DirectView scope.
  bindTextField(bindingScopeFor(view), args)

template bindTextField*[T, R](
    widget: TextField,
    id: string,
    input: Sigil[T] | CollectionValue[T],
    receiver: R,
    getter: proc(receiver: R): string {.nimcall.},
    edit: untyped,
) =
  let target = widget
  bindTextField(bindingScopeFor(target), id, input, receiver, getter, target, edit)

template bindTextField*[T, C, R](
    widget: TextField,
    id: string,
    input: Sigil[T] | CollectionValue[T],
    receiver: R,
    context: C,
    getter: proc(receiver: R, context: C): string {.nimcall.},
    edit: untyped,
) =
  let target = widget
  bindTextField(
    bindingScopeFor(target), id, input, receiver, context, getter, target, edit
  )

template bindTextField*[R](
    widget: TextField,
    id: string,
    controller: R,
    signal: untyped,
    getter: proc(receiver: R): string {.nimcall.},
    edit: untyped,
) =
  let target = widget
  bindTextField(bindingScopeFor(target), id, controller, signal, getter, target, edit)

template bindTextField*[C, R](
    widget: TextField,
    id: string,
    controller: R,
    signal: untyped,
    context: C,
    getter: proc(receiver: R, context: C): string {.nimcall.},
    edit: untyped,
) =
  let target = widget
  bindTextField(
    bindingScopeFor(target), id, controller, signal, context, getter, target, edit
  )

template bindTextField*[C, R](
    widget: TextField,
    id: string,
    source: Responder,
    signal: untyped,
    receiver: R,
    context: C,
    getter: proc(receiver: R, context: C): string {.nimcall.},
    edit: untyped,
) =
  let target = widget
  bindTextField(
    bindingScopeFor(target), id, source, signal, receiver, context, getter, target, edit
  )

template bindValue*(view: View, args: varargs[untyped]): untyped =
  ## Bind a value using this widget's active DirectView scope.
  bindValue(bindingScopeFor(view), args)

template bindValue*[V](widget: V, id: string, input, apply: untyped) =
  ## Apply values to this widget within its active DirectView scope.
  let target = widget
  bindValue(bindingScopeFor(target), id, input, target, apply)

template bindValue*[V](
    widget: V,
    id: string,
    controller: typed,
    signal, getter, setter: untyped,
    initialApply: bool = true,
) =
  let target = widget
  bindValue(
    bindingScopeFor(target),
    id,
    controller,
    signal,
    getter,
    target,
    setter,
    initialApply,
  )

template bindValue*[V, R, C, T](
    widget: V,
    id: string,
    source: Responder,
    signal: untyped,
    receiver: R,
    context: C,
    getter: proc(receiver: R, context: C): T {.nimcall.},
    setter: proc(target: V, value: T) {.nimcall.},
    initialApply: bool = true,
) =
  let target = widget
  bindValue(
    bindingScopeFor(target),
    id,
    source,
    signal,
    receiver,
    context,
    getter,
    target,
    setter,
    initialApply,
  )
