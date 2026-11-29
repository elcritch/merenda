## Shared responder layouts and weak references.
from sigils/selectors import DynamicAgent
import ../../foundation/backrefs

type
  Responder* = ref object of DynamicAgent
    xBackRefs*: BackRefSet[Responder]
    xNextResponderLink: ResponderLink
    xFocusable: bool

  ResponderLink* = ref object of DynamicAgent
    targetRef: BackRef[Responder]

proc `target=`*[T: Responder](backRef: var BackRef[T], target: T) {.inline.} =
  if target.isNil:
    backRef.clear()
  else:
    backRef.set(target, target.xBackRefs)

proc asDynamicAgent*[T: Responder](target: T): DynamicAgent {.inline.} =
  ## Upcast only non-nil responders; Nim 2.2 otherwise emits a nil member access.
  if not target.isNil:
    result = DynamicAgent(target)
