## Connect the consumer's Sigils code to the agent owned by a native responder.
when defined(binnyNativeDynlibProducer):
  from ../responder/responders import nil
  from sigils/selectors import DynamicAgent

  proc asDynamicAgent*(responder: responders.Responder): DynamicAgent =
    responders.asDynamicAgent(responder)

else:
  import sigils/core as signals
  import sigils/selectors as selectors
  import merenda_nimkit_abi as abi

  export abi.asDynamicAgent

  type OpaqueResponder = concept responder
    responder is distinct
    abi.asDynamicAgent(responder) is DynamicAgent

  converter nativeProtocolAgent*[T: OpaqueResponder](responder: T): DynamicAgent =
    ## Dispatch client selector calls through the native widget’s Sigils method table.
    abi.asDynamicAgent(responder)

  proc withProtocol*[T: OpaqueResponder](
      responder: T, implementation: ProtocolImplementation
  ): T {.discardable.} =
    discard selectors.withProtocol(abi.asDynamicAgent(responder), implementation)
    responder

  proc withProtocol*[T: OpaqueResponder, P](
      responder: T, protocol: typedesc[P]
  ): T {.discardable.} =
    discard selectors.withProtocol(abi.asDynamicAgent(responder), protocol)
    responder

  template connect*[S: OpaqueResponder](
      source: S,
      signal: typed,
      target: Agent,
      slot: untyped,
      acceptVoidSlot: static bool = false,
  ): untyped =
    signals.connect(abi.asDynamicAgent(source), signal, target, slot, acceptVoidSlot)

  template disconnect*[S: OpaqueResponder](
      source: S, signal: typed, target: Agent, slot: untyped
  ): untyped =
    signals.disconnect(abi.asDynamicAgent(source), signal, target, slot)

  template disconnect*[S: OpaqueResponder](
      source: S, signal: typed, target: Agent
  ): untyped =
    signals.disconnect(abi.asDynamicAgent(source), signal, target)

  template connect*[S: Agent, T: OpaqueResponder](
      source: S,
      signal: typed,
      target: T,
      slot: untyped,
      acceptVoidSlot: static bool = false,
  ): untyped =
    # Sigils stores the native agent weakly. Instantiate the slot with the
    # original widget handle type so its receiver keeps the public type.
    template nativeSlot(_: typedesc[DynamicAgent]): untyped =
      slot(T)

    template nativeSlot(
        kind: typedesc[LocalSignalTypes], _: typedesc[DynamicAgent]
    ): untyped =
      slot(kind, T)

    template nativeSlot(
        kind: typedesc[LocalSignalTypes],
        _: typedesc[DynamicAgent],
        cloneKind: typedesc[LocalSlotCloneInfo],
    ): untyped =
      slot(kind, T, cloneKind)

    signals.connect(
      source, signal, abi.asDynamicAgent(target), nativeSlot, acceptVoidSlot
    )

  template disconnect*[S: Agent, T: OpaqueResponder](
      source: S, signal: typed, target: T, slot: untyped
  ): untyped =
    source.delSubscription(signalName(signal), abi.asDynamicAgent(target), slot(T))

  template disconnect*[S: Agent, T: OpaqueResponder](
      source: S, signal: typed, target: T
  ): untyped =
    signals.disconnect(source, signal, abi.asDynamicAgent(target))

  template connect*[S: OpaqueResponder, T: OpaqueResponder](
      source: S,
      signal: typed,
      target: T,
      slot: untyped,
      acceptVoidSlot: static bool = false,
  ): untyped =
    connect(abi.asDynamicAgent(source), signal, target, slot, acceptVoidSlot)

  template disconnect*[S: OpaqueResponder, T: OpaqueResponder](
      source: S, signal: typed, target: T, slot: untyped
  ): untyped =
    disconnect(abi.asDynamicAgent(source), signal, target, slot)

  template disconnect*[S: OpaqueResponder, T: OpaqueResponder](
      source: S, signal: typed, target: T
  ): untyped =
    disconnect(abi.asDynamicAgent(source), signal, target)
