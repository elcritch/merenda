## Typed weak references for NimKit responders.

import ../../foundation/backrefs

proc `target=`*[T: Responder](backRef: var BackRef[T], target: T) {.inline.} =
  if target.isNil:
    backRef.clear()
  else:
    backRef.set(target, target.xBackRefs)

proc `target=`*(backRef: var BackRef[Responder], target: Responder) =
  # Keep nil responders out of the DynamicAgent upcast on Nim 2.2.
  if target.isNil:
    backRef.clear()
  else:
    backRef.set(target, target.xBackRefs)

proc `target=`*(backRef: var BackRef[Responder], target: DynamicAgent) =
  ## Action targets need Responder's zeroing lifetime tracking.
  if not target.isNil and not (target of Responder):
    raise newException(ValueError, "Action target must be a Responder")
  if target.isNil:
    backRef.clear()
  else:
    let responder = Responder(target)
    backRef.set(responder, responder.xBackRefs)

proc `{}=`*[T: Responder](backRef: var BackRef[T], target: T) {.inline.} =
  ## Set a responder back reference without retaining the target.
  backRef.target = target

proc `{}=`*(backRef: var BackRef[Responder], target: Responder) {.inline.} =
  ## Keep typed nil responders out of the DynamicAgent upcast on Nim 2.2.
  backRef.target = target

proc `{}=`*(backRef: var BackRef[Responder], target: DynamicAgent) {.inline.} =
  ## Set a responder back reference, rejecting non-responder targets.
  backRef.target = target

proc `{}=`*[T: Responder](backRef: var BackRef[T], target: typeof(nil)) {.inline.} =
  ## Clear a responder back reference.
  backRef.clear()

proc asDynamicAgent*[T: Responder](target: T): DynamicAgent {.inline.} =
  ## Upcast only non-nil responders; Nim 2.2 otherwise emits a nil member access.
  if not target.isNil:
    result = DynamicAgent(target)
