## Connect the consumer's Sigils code to the agent owned by a native responder.
import sigils/core as signals
import sigils/selectors as selectors
import merenda_nimkit_abi as abi

export abi.asDynamicAgent

type NativeResponder = concept responder
  abi.asDynamicAgent(responder) is DynamicAgent

converter nativeProtocolAgent*[T: NativeResponder](responder: T): DynamicAgent =
  ## Dispatch client selector calls through the native widget’s Sigils method table.
  abi.asDynamicAgent(responder)

proc withProtocol*[T: NativeResponder](
    responder: T, implementation: ProtocolImplementation
): T {.discardable.} =
  discard selectors.withProtocol(abi.asDynamicAgent(responder), implementation)
  responder

proc withProtocol*[T: NativeResponder, P](
    responder: T, protocol: typedesc[P]
): T {.discardable.} =
  discard selectors.withProtocol(abi.asDynamicAgent(responder), protocol)
  responder

template connect*(
    source: abi.Responder,
    signal: typed,
    target: Agent,
    slot: untyped,
    acceptVoidSlot: static bool = false,
): untyped =
  signals.connect(abi.asDynamicAgent(source), signal, target, slot, acceptVoidSlot)

template disconnect*(
    source: abi.Responder, signal: typed, target: Agent, slot: untyped
): untyped =
  signals.disconnect(abi.asDynamicAgent(source), signal, target, slot)

template disconnect*(source: abi.Responder, signal: typed, target: Agent): untyped =
  signals.disconnect(abi.asDynamicAgent(source), signal, target)
