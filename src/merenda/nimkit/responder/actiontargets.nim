## Action receivers with explicit weak or retained ownership.

import ../../foundation/backrefs
import ./responders
import ../core/selectors

type
  ActionProc* = proc(sender: DynamicAgent) {.closure.}

  ActionAdapter* = ref object of Responder
    ## An action adapter explicitly owned by its control or item model.

  ClosureTarget* = ref object of ActionAdapter
    callback: ActionProc

  ActionTargetKind = enum
    atkWeak
    atkOwned

  ActionTarget* = object
    ## Copies preserve receiver identity and the selected ownership policy.
    case kind: ActionTargetKind
    of atkWeak:
      reference: BackRef[Responder]
    of atkOwned:
      owner: Responder

proc `{}`*(target: ActionTarget): Responder =
  case target.kind
  of atkWeak:
    target.reference{}
  of atkOwned:
    target.owner

proc `{}=`*(storage: var ActionTarget, target: DynamicAgent) =
  var reference: BackRef[Responder]
  if storage.kind == atkWeak:
    reference = storage.reference
  reference{} = target
  storage = ActionTarget(kind: atkWeak, reference: reference)

proc `{}=`*(storage: var ActionTarget, target: Responder) =
  storage{} = asDynamicAgent(target)

proc setRetainedTarget*(storage: var ActionTarget, target: DynamicAgent) =
  ## Explicit retained assignment, also used by the action-cell adapter API.
  if target.isNil:
    storage = ActionTarget()
  elif target of Responder:
    storage = ActionTarget(kind: atkOwned, owner: Responder(target))
  else:
    raise newException(ValueError, "Action target must be a Responder")

proc `{}=`*(storage: var ActionTarget, target: ClosureTarget) =
  storage.setRetainedTarget(asDynamicAgent(target))

proc `{}=`*(storage: var ActionTarget, target: ActionAdapter) =
  storage.setRetainedTarget(asDynamicAgent(target))

proc `{}=`*(storage: var ActionTarget, target: typeof(nil)) =
  storage = ActionTarget()

proc retainedTarget*(storage: ActionTarget): DynamicAgent =
  if storage.kind == atkOwned:
    result = asDynamicAgent(storage.owner)

proc invokeClosureTarget(self: DynamicAgent, invocation: var Invocation) =
  let target = ClosureTarget(self)
  let args = invocation.argsAs(ActionArgs)
  if not target.callback.isNil:
    target.callback(args.sender)
  invocation.setResult(())

proc newActionTarget*(action: ActionSelector, callback: ActionProc): ClosureTarget =
  result = ClosureTarget(callback: callback)
  initResponder(result)
  discard result.replaceMethod(action, DynamicMethod(invokeClosureTarget))

include ./actiontargetclient
