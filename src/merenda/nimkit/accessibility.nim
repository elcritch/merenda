## Accessibility roles, attributes, actions, notifications, and view-tree queries.

when defined(merendaNimkitDynlib):
  import merenda_nimkit_accessibility
  export merenda_nimkit_accessibility
else:
  import ./accessibility/protocols

  export protocols
