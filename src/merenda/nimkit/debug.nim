## Inspect views and highlight selections in a running application.

when defined(merendaNimkitDynlib):
  import merenda_nimkit_debug
  export merenda_nimkit_debug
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
