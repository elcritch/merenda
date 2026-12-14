## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_accessibility
  import ./accessibility/accessibilitynames
  export accessibilitynames
else:
  import ./accessibility/protocols

  export protocols
