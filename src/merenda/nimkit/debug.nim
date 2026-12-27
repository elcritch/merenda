## Inspect views and highlight selections in a running application.

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_debug"
  else:
    include merenda_nimkit_debug
else:
  import ./debug/[selectionrings, viewinspectors, viewselection]

  export selectionrings, viewinspectors, viewselection

  when defined(merendaProfile):
    import ./debug/[intrinsicprofiling, viewprofiling]
    export intrinsicprofiling
    export
      ViewProfilePhase, ViewProfileSample, ViewProfile, IntrinsicProfileEvent,
      IntrinsicProfileCount, currentIntrinsicProfile, currentViewProfile,
      resetViewProfile
