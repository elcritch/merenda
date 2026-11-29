## Common value types, events, selectors, and object values used by NimKit controls.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/core as wrapper
  from merenda/nimkit/bindings/dynlib import
    rect, AutoRect, AutoMetric, LayoutPriorityRequired, nativeLibrary
  export rect, AutoRect, AutoMetric, LayoutPriorityRequired, nativeLibrary
  export wrapper
else:
  import ./core/[events, objectvalues, selectors, types]

  export events, objectvalues, selectors, types
