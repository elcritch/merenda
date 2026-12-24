## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_accessibility"
  else:
    include merenda_nimkit_accessibility
  import ./accessibility/accessibilitynames
  export accessibilitynames
else:
  import ./accessibility/protocols

  export protocols
