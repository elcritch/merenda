## Common value types, events, selectors, and object values used by NimKit controls.

when defined(merendaNimkitDynlib):
  import sigils/selectors as sigilSelectors
  import merenda/nimkit/bindings/core as wrapper
  import ./core/types
  from merenda/nimkit/bindings/dynlib import nativeLibrary
  export nativeLibrary, sigilSelectors, types, wrapper
else:
  import ./core/[events, objectvalues, selectors, types]

  export events, objectvalues, selectors, types
