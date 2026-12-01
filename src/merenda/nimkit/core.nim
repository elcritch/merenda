## Common value types, events, selectors, and object values used by NimKit controls.

when defined(merendaNimkitDynlib):
  import merenda_nimkit_core
  import sigils/[collections, selectors]
  import sigils/core as sigilCore
  import ./core/[events, types]

  export collections, selectors, sigilCore, events, types
  export merenda_nimkit_core
else:
  import ./core/[events, objectvalues, selectors, types]

  export events, objectvalues, selectors, types
