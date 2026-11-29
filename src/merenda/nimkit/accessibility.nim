## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/accessibility as wrapper
  import merenda/nimkit/bindings/accessibilityclient
  from ./core import rect
  export accessibilityclient, rect
  export wrapper except
    initPoint, orderedAccessibilityElements, asDynamicAgent,
    defaultAccessibilityImplementation
else:
  import ./accessibility/protocols
  export protocols
