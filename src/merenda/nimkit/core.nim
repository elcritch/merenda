## Common value types, events, selectors, and object values used by NimKit controls.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_core
  import sigils/[collections, selectors]
  import sigils/core as sigilCore
  import ./core/[events, types]

  export collections, selectors, sigilCore, events, types

  type KeyEventSelector* = Selector[KeyEvent, bool]
else:
  import ./core/[events, objectvalues, selectors, types]

  export events, objectvalues, selectors, types
