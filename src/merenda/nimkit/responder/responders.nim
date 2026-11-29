import sigils/selectors as dynamicSelectors
import ../../foundation/backrefs

type
  Responder* = ref object of DynamicAgent
    xBackRefs*: BackRefSet[Responder]
    xNextResponderLink: ResponderLink
    xFocusable: bool

  ResponderLink = ref object of DynamicAgent
    targetRef: BackRef[Responder]

proc `target=`*[T: Responder](backRef: var BackRef[T], target: T) {.inline.} =
  if target.isNil:
    backRef.clear()
  else:
    backRef.set(target, target.xBackRefs)

when not defined(merendaNimkitDynlib):
  include ./private/responderbehavior
