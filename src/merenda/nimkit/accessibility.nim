## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/accessibility as wrapper
  import merenda/nimkit/bindings/accessibilityclient
  from ./core/types import initPoint, rect
  export accessibilityclient, initPoint, rect
  export wrapper except
    orderedAccessibilityElements, asDynamicAgent, defaultAccessibilityImplementation
else:
  import ./accessibility/protocols
  export protocols
