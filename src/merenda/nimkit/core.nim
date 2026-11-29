## Common value types, events, selectors, and object values used by NimKit controls.

when defined(merendaNimkitDynlib):
  import sigils/selectors as sigilSelectors
  import merenda/nimkit/bindings/core as wrapper
  import ./core/[events, selectorvalues, types]
  export events, selectorvalues, sigilSelectors, types, wrapper
else:
  import ./core/[events, objectvalues, selectors, types]

  export events, objectvalues, selectors, types

  when defined(binnyNativeDynlibProducer):
    import binny/native_dynlib/declarations
    nativeNim:
      client:
        import merenda/nimkit/core/events
