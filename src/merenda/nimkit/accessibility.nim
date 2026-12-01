## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_accessibility
else:
  import ./accessibility/protocols

  export protocols
