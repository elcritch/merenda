## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/accessibility as wrapper
  import ./accessibility/values
  import ./bindings/sigilresponders
  from ./core/types import initPoint, rect
  export values, sigilresponders, initPoint, rect
  export wrapper except asDynamicAgent, defaultAccessibilityImplementation
else:
  import ./accessibility/protocols
  export protocols
