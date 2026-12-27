## Work scheduling and source dispatch shared with the application thread.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_mainthread"
  else:
    include merenda_nimkit_mainthread
else:
  import ../foundation/[mainthreadwork, sourcedispatch]
  export mainthreadwork, sourcedispatch
