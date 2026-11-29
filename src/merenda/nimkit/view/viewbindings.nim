## Scope-owned value bindings. All operations run on the owning GUI thread.
import std/tables
import binny/native_dynlib/declarations
import sigils/[collections, core, reactive, selectors]
import ../../foundation/backrefs
import ../responder/responders
import ../../foundation/mainthreadwork
import ../../foundation/sourcedispatch
import ../debug/viewprofiling
import ../text/textfields

type
  BindingScope* = ref object of Responder
    bindings: Table[string, Binding]
    owner: BackRef[Responder]
    preview: bool
    disposed: bool
    schedule: proc() {.closure.}
    collecting, scheduled, suspended: bool
    ticket: uint64
    seen: Table[string, bool]

  Binding = ref object of Responder
    scope: BackRef[BindingScope]
    textTarget: BackRef[TextField]
    active, pending, needsConnect, updating: bool
    applyValue: proc(binding: Binding) {.nimcall.}
    editor: EditBinding
    disconnectEditor: proc(binding: Binding) {.closure.}
    generation: uint64
    sourceKey: pointer
    signalKey: string
    disconnectSource: proc(binding: Binding) {.closure.}

  EditBinding = ref object of Responder
    owner: BackRef[Binding]
    invoke: proc(editor: EditBinding) {.nimcall.}

  TextEditBinding[R, C] = ref object of EditBinding
    receiver: BackRef[R]
    field: BackRef[TextField]
    context: C
    edit: proc(receiver: R, context: C, text: string) {.nimcall.}

  ValueBinding[R, C, V, T] = ref object of Binding
    receiver: BackRef[R]
    target: BackRef[V]
    context: C
    getter: proc(receiver: R, context: C): T {.nimcall.}
    setter: proc(target: V, value: T) {.nimcall.}
    skipUnchanged, hasLast: bool
    lastValue: T

proc isActive*(scope: BindingScope): bool {.inline.} =
  ## A standalone scope stays active until disposal. An owned scope also needs its owner.
  not scope.isNil and not scope.disposed and
    (scope.owner == nil or not scope.owner.isNil)

proc applyValue[R: Responder, C; V: Responder, T](base: Binding) =
  profileViewPhase(vppBindingUpdate)
  let binding = ValueBinding[R, C, V, T](base)
  let receiver = binding.receiver{}
  let target = binding.target{}
  if not receiver.isNil and not target.isNil:
    let generation = binding.generation
    let value = binding.getter(receiver, binding.context)
    let scope = binding.scope{}
    if not binding.active or binding.generation != generation:
      return
    if not scope.isActive:
      return
    if scope.suspended:
      binding.pending = true
      return
    when compiles(value == binding.lastValue):
      if binding.skipUnchanged and binding.hasLast and value == binding.lastValue:
        return
    # A setter can synchronously flush a newer value for this binding.
    binding.lastValue = value
    binding.hasLast = true
    let wasUpdating = binding.updating
    binding.updating = true
    var applied = false
    try:
      binding.setter(target, value)
      applied = true
    finally:
      binding.updating = wasUpdating
      if not applied and binding.generation == generation:
        binding.hasLast = false

proc textEdited(editor: EditBinding, sender: DynamicAgent) {.slot.} =
  let owner = editor.owner{}
  if not owner.isNil and owner.active and not owner.updating:
    let scope = owner.scope{}
    if scope.isActive:
      editor.invoke(editor)

proc invokeEdit[R: Responder, C](base: EditBinding) =
  let editor = TextEditBinding[R, C](base)
  let receiver = editor.receiver{}
  let field = editor.field{}
  if not receiver.isNil and not field.isNil:
    editor.edit(receiver, editor.context, field.stringValue)

proc setBoundText(field: TextField, value: string) {.nimcall.} =
  if field.stringValue != value:
    field.stringValue = value

proc newBindingScope*(preview = false): BindingScope =
  BindingScope(preview: preview)

proc newBindingScope*(owner: BackRef[Responder], preview = false): BindingScope =
  ## Stop applying bindings when the weak owner expires.
  BindingScope(preview: preview, owner: owner)

proc onSchedule*(scope: BindingScope, callback: proc() {.closure.}) =
  ## Called on the GUI thread when the first pending update needs a flush.
  scope.schedule = callback

proc flushBindings*(scope: BindingScope)

proc invalidate(binding: Binding) {.slot.} =
  let scope = binding.scope{}
  if binding.active and scope.isActive:
    binding.pending = true
    if not scope.suspended and not scope.scheduled:
      scope.scheduled = true
      inc scope.ticket
      if not scope.schedule.isNil:
        scope.schedule()
      else:
        var weakScope: BackRef[BindingScope]
        weakScope.target = scope
        let ticket = scope.ticket
        scheduleMainThreadWork(
          proc(): bool =
            let current = weakScope{}
            if current.isActive and current.scheduled and current.ticket == ticket:
              current.flushBindings()
            false
        )

proc suspendBindings*(scope: BindingScope) =
  ## Keep subscriptions and ownership, while deferring source reads and writes.
  if scope.isActive and not scope.suspended:
    scope.suspended = true
    scope.scheduled = false
    inc scope.ticket

proc resumeBindings*(scope: BindingScope, flush = true) =
  ## Re-enable a scope and, by default, apply its pending current values.
  if scope.isActive and scope.suspended:
    scope.suspended = false
    if flush:
      scope.flushBindings()

proc removeBinding*(scope: BindingScope, id: string)

proc beginBindings*(scope: BindingScope) =
  ## Mark registrations in this pass; endBindings removes omitted identities.
  scope.collecting = true
  scope.seen.clear()

proc endBindings*(scope: BindingScope) =
  if scope.collecting:
    scope.collecting = false
    var omitted: seq[string]
    for id in scope.bindings.keys:
      if not scope.seen.hasKey(id):
        omitted.add id
    for id in omitted:
      scope.removeBinding(id)

proc removeBinding*(scope: BindingScope, id: string) =
  if scope.bindings.hasKey(id):
    let binding = scope.bindings[id]
    binding.active = false
    if not binding.disconnectEditor.isNil:
      binding.disconnectEditor(binding)
      binding.disconnectEditor = nil
    binding.editor = nil
    binding.pending = false
    if not binding.disconnectSource.isNil:
      let disconnect = binding.disconnectSource
      binding.disconnectSource = nil
      disconnect(binding)
    binding.scope.clear()
    scope.bindings.del(id)

proc ownsText*(scope: BindingScope, field: TextField): bool =
  ## Whether this scope has a bindTextField owner for the field.
  if scope.isActive:
    for binding in scope.bindings.values:
      if binding.textTarget{} == field:
        return true

proc relinquishTextExcept(
    scope: BindingScope, field: TextField, exceptId: string, keepId: bool
): bool =
  ## Transfer ownership before another writer changes the field. Omission alone
  ## uses endBindings and leaves the current field value intact.
  if scope.isActive:
    var removed: seq[string]
    for id, binding in scope.bindings:
      if (not keepId or id != exceptId) and binding.textTarget{} == field:
        removed.add id
    for id in removed:
      scope.removeBinding(id)
    result = removed.len > 0

proc relinquishText*(scope: BindingScope, field: TextField): bool =
  ## Retire this scope's text binding before another writer updates the field.
  ## Returns whether an owner was removed; the current text is left unchanged.
  scope.relinquishTextExcept(field, "", false)

proc dispose*(scope: BindingScope) =
  if not scope.isNil and not scope.disposed:
    scope.disposed = true
    scope.scheduled = false
    inc scope.ticket
    var ids: seq[string]
    for id in scope.bindings.keys:
      ids.add id
    for id in ids:
      scope.removeBinding(id)
    scope.schedule = nil

proc flushBindings*(scope: BindingScope) =
  ## One pass: invalidations raised while applying wait for the next pass.
  ## A failed binding remains pending for an explicit flush or a new source
  ## notification; other bindings in the batch are still delivered.
  ## The first callback error is re-raised after the batch has been attempted.
  if not scope.isActive or scope.suspended:
    return
  scope.scheduled = false
  inc scope.ticket
  var pending: seq[tuple[binding: Binding, generation: uint64]]
  for binding in scope.bindings.values:
    if binding.pending:
      binding.pending = false
      pending.add (binding, binding.generation)
  var failure: ref CatchableError
  for item in pending:
    if item.binding.active and item.binding.generation == item.generation:
      if not scope.isActive:
        break
      if scope.suspended:
        item.binding.pending = true
      else:
        try:
          item.binding.applyValue(item.binding)
        except CatchableError as error:
          if item.binding.active and item.binding.generation == item.generation and
              scope.isActive:
            item.binding.pending = true
          if failure.isNil:
            failure = error
  if not failure.isNil:
    raise failure

proc applyOrDefer(binding: Binding) =
  let scope = binding.scope{}
  if scope.isActive:
    if scope.suspended:
      binding.pending = true
    else:
      binding.applyValue(binding)

proc createValueBinding[R: Responder, C; V: Responder, T](
    scope: BindingScope,
    id: string,
    receiver: R,
    context: C,
    getter: proc(receiver: R, context: C): T {.nimcall.},
    target: V,
    setter: proc(target: V, value: T) {.nimcall.},
    sourceKey: pointer,
    signalKey: string,
    textBinding: bool,
): ValueBinding[R, C, V, T] =
  if not scope.isActive:
    raise newException(ValueError, "Binding scope is inactive")
  if scope.collecting:
    scope.seen[id] = true
  if scope.bindings.hasKey(id) and scope.bindings[id] of ValueBinding[R, C, V, T]:
    let existing = scope.bindings[id]
    if existing.sourceKey != sourceKey or existing.signalKey != signalKey:
      scope.removeBinding(id)
  if scope.bindings.hasKey(id) and scope.bindings[id] of ValueBinding[R, C, V, T]:
    result = ValueBinding[R, C, V, T](scope.bindings[id])
  else:
    scope.removeBinding(id)
    result = ValueBinding[R, C, V, T](active: true, needsConnect: true)
    result.scope.target = scope
    result.applyValue = applyValue[R, C, V, T]
    scope.bindings[id] = result
  inc result.generation
  if result.skipUnchanged != textBinding:
    if not result.disconnectEditor.isNil:
      result.disconnectEditor(result)
      result.disconnectEditor = nil
    result.editor = nil
    result.skipUnchanged = textBinding
    result.hasLast = false
  if not textBinding:
    result.textTarget.clear()
  if result.getter != getter or result.setter != setter:
    result.hasLast = false
  if result.receiver{} != receiver or result.target{} != target:
    result.hasLast = false
  when compiles(result.context == context):
    if result.context != context:
      result.hasLast = false
  else:
    result.hasLast = false
  result.sourceKey = sourceKey
  result.signalKey = signalKey
  result.context = context
  result.getter = getter
  result.setter = setter
  result.receiver.target = receiver
  result.target.target = target
  if not scope.suspended:
    result.pending = false

proc subscribe(binding: Binding, source: Responder, name: SigilName) =
  let packed = invalidate(Binding)
  let direct = invalidate(LocalSignalTypes, Binding)
  source.addSubscription(name, binding, packed, direct)

proc disconnectWhenRetired(
    source: Responder, name: SigilName
): proc(owned: Binding) {.closure.} =
  var weakSource: BackRef[Responder]
  weakSource.target = source
  result = proc(owned: Binding) =
    let current = weakSource{}
    if not current.isNil:
      if sourceDispatchActive(Agent(current)):
        discard deferSourceWork(
          Agent(current),
          proc() =
            current.delSubscription(name, owned, invalidate(Binding)),
        )
      else:
        current.delSubscription(name, owned, invalidate(Binding))

template bindValueImpl(
    scope: BindingScope,
    id: string,
    source: Responder,
    signal: untyped,
    receiver, context, getter, target, setter: untyped,
    initialApply: bool,
    textBinding: bool,
) =
  block:
    let bindingInput = source
    # A library consumer supplies the signal name after expanding its template.
    let name =
      when compiles(SigilName(signal)):
        SigilName(signal)
      else:
        checkSignalTypes(bindingInput, signal, Binding(nil), invalidate(Binding), true)
        signalName(signal)
    let binding = createValueBinding(
      scope,
      id,
      receiver,
      context,
      getter,
      target,
      setter,
      cast[pointer](bindingInput),
      $name,
      textBinding,
    )
    if binding.needsConnect and not scope.preview and not bindingInput.isNil:
      binding.needsConnect = false
      if sourceDispatchActive(Agent(bindingInput)):
        let pending = Binding(binding)
        discard deferSourceWork(
          Agent(bindingInput),
          proc() =
            if pending.active:
              pending.subscribe(bindingInput, name)
          ,
        )
      else:
        Binding(binding).subscribe(bindingInput, name)
      binding.disconnectSource = disconnectWhenRetired(bindingInput, name)
    if initialApply:
      binding.applyOrDefer()

template bindValue*(
    scope: BindingScope,
    id: string,
    source: Responder,
    signal: untyped,
    receiver, context, getter, target, setter: untyped,
    initialApply: bool = true,
) =
  ## Replacing an ID disconnects its previous subscription before initial read.
  bindValueImpl(
    scope, id, source, signal, receiver, context, getter, target, setter, initialApply,
    false,
  )

template bindSigilValueImpl(
    scope: BindingScope,
    id: string,
    source: untyped,
    receiver, context, getter, target, setter: untyped,
    initialApply, textBinding: bool,
) =
  ## Explicit fixed Sigil input; rebind to replace its subscription.
  block:
    let bindingInput = source
    let binding = createValueBinding(
      scope,
      id,
      receiver,
      context,
      getter,
      target,
      setter,
      cast[pointer](bindingInput),
      "sigil.change",
      textBinding,
    )
    if binding.needsConnect and not scope.preview and not bindingInput.isNil:
      proc makeDisconnect(
          input: typeof(bindingInput)
      ): proc(owned: Binding) {.closure.} =
        result = proc(owned: Binding) =
          input.disconnect(change, owned, invalidate)

      binding.needsConnect = false
      bindingInput.connect(change, Binding(binding), invalidate, true)
      binding.disconnectSource = makeDisconnect(bindingInput)
    if initialApply:
      binding.applyOrDefer()

template bindSigilValue*(
    scope: BindingScope,
    id: string,
    source: untyped,
    receiver, context, getter, target, setter: untyped,
    initialApply: bool = true,
) =
  ## Observe an explicit Sigil input with a weak receiver and value context.
  bindSigilValueImpl(
    scope, id, source, receiver, context, getter, target, setter, initialApply, false
  )

proc hasPendingBindings*(scope: BindingScope): bool =
  if scope.isActive:
    for binding in scope.bindings.values:
      if binding.pending:
        return true

proc installTextEdit[R: Responder, C](
    binding: ValueBinding[R, C, TextField, string],
    receiver: R,
    context: C,
    field: TextField,
    edit: proc(receiver: R, context: C, text: string) {.nimcall.},
) =
  binding.skipUnchanged = true
  var editor: TextEditBinding[R, C]
  if not binding.editor.isNil:
    editor = TextEditBinding[R, C](binding.editor)
    if editor.field{} != field:
      if not binding.disconnectEditor.isNil:
        binding.disconnectEditor(binding)
      binding.editor = nil
      editor = nil
  if editor.isNil:
    editor = TextEditBinding[R, C](invoke: invokeEdit[R, C])
    editor.owner.target = binding
    editor.field.target = field
    binding.editor = editor
    var fieldRef: BackRef[TextField]
    fieldRef.target = field
    binding.disconnectEditor = proc(owned: Binding) =
      let current = fieldRef{}
      if not current.isNil and not owned.editor.isNil:
        current.disconnect(textDidChange, owned.editor, textEdited)
    field.connect(textDidChange, EditBinding(editor), textEdited)
  editor.receiver.target = receiver
  editor.context = context
  editor.edit = edit

template bindTextField*(
    scope: BindingScope,
    id: string,
    source: Responder,
    signal: untyped,
    receiver, context, getter, field, edit: untyped,
) =
  ## The edit callback performs controller validation, undo, and model mutation.
  block:
    discard scope.relinquishTextExcept(field, id, true)
    bindValueImpl(
      scope, id, source, signal, receiver, context, getter, field, setBoundText, false,
      true,
    )
    let binding = ValueBinding[typeof(receiver), typeof(context), TextField, string](
      scope.bindings[id]
    )
    binding.textTarget.target = field
    if not scope.preview:
      installTextEdit(binding, receiver, context, field, edit)
    else:
      binding.skipUnchanged = true
    binding.applyOrDefer()

template bindTextField*(
    scope: BindingScope,
    id: string,
    controller: Responder,
    signal: untyped,
    context, getter, field, edit: untyped,
) =
  ## Common MVC case: the controller both emits changes and owns edit commands.
  bindTextField(scope, id, controller, signal, controller, context, getter, field, edit)

template bindTextField*(
    scope: BindingScope,
    id: string,
    input: SigilBase,
    receiver, context, getter, field, edit: untyped,
) =
  ## Observe a Sigil snapshot while routing edits through a weak controller.
  block:
    discard scope.relinquishTextExcept(field, id, true)
    bindSigilValueImpl(
      scope, id, input, receiver, context, getter, field, setBoundText, false, true
    )
    let binding = ValueBinding[typeof(receiver), typeof(context), TextField, string](
      scope.bindings[id]
    )
    binding.textTarget.target = field
    if not scope.preview:
      installTextEdit(binding, receiver, context, field, edit)
    binding.applyOrDefer()

nativeNim("merenda/nimkit/bindings/view"):
  client:
    import sigils/[collections, reactive]
    from merenda/nimkit/bindings/viewbindings import
      bindSigilValue, bindTextField, bindValue
  shared:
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

    proc readReceiverText[R](
        receiver: R, callbacks: TextCallbacks[R]
    ): string {.nimcall.} =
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

proc bindTextField*(
    scope: BindingScope, id: string, source: Sigil[string], field: TextField
) =
  ## Display a writable string Sigil and publish field edits back to it.
  if source.isNil:
    raise newException(ValueError, "Text binding requires a string Sigil")

  proc readInput(_: TextField, input: Sigil[string]): string {.nimcall.} =
    unBindSigilEvents:
      result = input{}

  proc editInput(_: TextField, input: Sigil[string], text: string) {.nimcall.} =
    input <- text

  bindTextField(scope, id, source, field, source, readInput, field, editInput)

when defined(binnyNativeDynlibProducer):
  import ../bindings/callbackerrors

  type
    ApplyValue =
      proc(target, owner: Responder, failure: var CallbackFailure) {.closure.}
    PrepareValue =
      proc(owner: Responder, failure: var CallbackFailure): ApplyValue {.closure.}
    PreparedValue = object
      owner: BackRef[Responder]
      apply: ApplyValue

  proc read(owner: Responder, prepare: PrepareValue): PreparedValue =
    var failure: CallbackFailure
    result.apply = prepare(owner, failure)
    failure.check()
    result.owner.target = owner

  proc apply(target: Responder, value: PreparedValue) =
    let owner = value.owner{}
    if not owner.isNil:
      var failure: CallbackFailure
      value.apply(target, owner, failure)
      failure.check()

  proc bindDirectValue*(
      scope: BindingScope,
      id: string,
      source: SigilBase,
      receiver, target: Responder,
      prepare: PrepareValue,
      initialApply: bool,
  ) =
    # The native binding checks the generation and weak target between the read
    # and apply callbacks. A getter may replace its own subscription synchronously.
    bindSigilValue(
      scope, id, source, receiver, prepare, read, target, apply, initialApply
    )

  proc bindDirectValue*(
      scope: BindingScope,
      id: string,
      source: Responder,
      signal: string,
      receiver, target: Responder,
      prepare: PrepareValue,
      initialApply: bool,
  ) =
    bindValue(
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
      owner: Responder, context: CallbackContext, failure: var CallbackFailure
    ): string {.nimcall.}
    WriteText = proc(
      owner: Responder,
      context: CallbackContext,
      text: string,
      failure: var CallbackFailure,
    ) {.nimcall.}
    TextBinding = tuple[context: CallbackContext, read: ReadText, write: WriteText]

  proc readText(owner: Responder, binding: TextBinding): string =
    var failure: CallbackFailure
    result = binding.read(owner, binding.context, failure)
    failure.check()

  proc writeText(owner: Responder, binding: TextBinding, text: string) =
    var failure: CallbackFailure
    binding.write(owner, binding.context, text, failure)
    failure.check()

  proc bindDirectText*(
      scope: BindingScope,
      id: string,
      source: SigilBase,
      receiver: Responder,
      field: TextField,
      context: CallbackContext,
      read: ReadText,
      write: WriteText,
  ) =
    bindTextField(
      scope, id, source, receiver, (context, read, write), readText, field, writeText
    )

  proc bindDirectText*(
      scope: BindingScope,
      id: string,
      source: Responder,
      signal: string,
      receiver: Responder,
      field: TextField,
      context: CallbackContext,
      read: ReadText,
      write: WriteText,
  ) =
    bindTextField(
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

nativeNim("merenda/nimkit/bindings/viewbindings"):
  client:
    import sigils/reactive
    import merenda/nimkit/bindings/callbackerrors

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
      bindDirectValue(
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
      bindDirectValue(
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

    proc sameTextBinding[R, C](
        a, b: CallbackContext, failure: var CallbackFailure
    ): bool =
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
        bindDirectText(
          scope, id, source, receiver, field, binding, readText[R, C], writeText[R, C]
        )
      else:
        bindDirectText(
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
      bindTextField(
        scope, id, controller, signal, controller, context, getter, field, edit
      )
