import sigils/selectors as dynamicSelectors
import ../../foundation/backrefs

type
  Responder* = ref object of DynamicAgent
    xBackRefs*: BackRefSet[Responder]
    xNextResponderLink: ResponderLink
    xFocusable: bool

  ResponderLink = ref object of DynamicAgent
    targetRef: BackRef[Responder]

when not defined(merendaNimkitDynlib):
  include ./private/responderbehavior
