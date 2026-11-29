## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/accessibility as wrapper
  import ./accessibility/values
  from merenda/nimkit/bindings/responder import
    asDynamicAgent, nativeProtocolAgent, withProtocol, connect, disconnect
  from ./core/types import initPoint, rect
  export
    values, asDynamicAgent, nativeProtocolAgent, withProtocol, connect, disconnect,
    initPoint, rect
  export wrapper except asDynamicAgent, defaultAccessibilityImplementation
else:
  import ./accessibility/protocols
  export protocols

  when defined(binnyNativeDynlibProducer):
    from sigils/binny import exportProtocols, exportProtocolImplementation
    exportProtocols(AccessibilityEvents, AccessibilityProtocol)
    exportProtocolImplementation(
      DefaultAccessibilityProtocol, defaultAccessibilityImplementation
    )
