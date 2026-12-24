## Drag sources, destinations, sessions, and model-driven drag views.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_interaction"
  else:
    include merenda_nimkit_interaction
else:
  import ./app/dragging
  import ./interaction/dragcontrollers

  export dragging, dragcontrollers
