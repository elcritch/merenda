## Compact toolbar buttons shared with NimKit search controls.

when defined(merendaNimkitDynlib):
  from merenda_nimkit_abi import
    newExpressionButton, newSearchButton, showSearchDisclosure
  export newExpressionButton, newSearchButton, showSearchDisclosure
else:
  import ../nimkit/controls/searchbuttons
  export searchbuttons
