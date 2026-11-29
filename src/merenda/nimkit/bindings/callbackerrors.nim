## Shared data for callbacks invoked through a native binding.
type CallbackFailure* = object
  error*: ref CatchableError

template captureCallbackError*(failure: var CallbackFailure, body: untyped) =
  try:
    body
  except CatchableError as error:
    failure.error = error

proc check*(failure: CallbackFailure) =
  if not failure.error.isNil:
    raise failure.error

type CallbackContext* = ref object of RootObj
  matches*: proc(a, b: CallbackContext, failure: var CallbackFailure): bool {.nimcall.}

proc `==`*(a, b: CallbackContext): bool =
  ## Re-registering a binding with the same getter and context preserves a draft.
  if a.isNil or b.isNil:
    return a.isNil and b.isNil
  if not a.matches.isNil and a.matches == b.matches:
    var failure: CallbackFailure
    result = a.matches(a, b, failure)
    failure.check()
