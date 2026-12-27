## Common value types, events, selectors, and object values used by NimKit controls.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_core"
  else:
    include merenda_nimkit_core
  import sigils/[collections, selectors]
  import sigils/core as sigilCore
  import ./core/[events, types]

  export collections, selectors, sigilCore, events, types

  type KeyEventSelector* = Selector[KeyEvent, bool]
else:
  import ./core/[events, objectvalues, selectors, types]

  export events, objectvalues, selectors, types
