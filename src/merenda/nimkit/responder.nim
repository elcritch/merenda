## Responder chains, target/action dispatch, and keyboard command bindings.

when defined(merendaNimkitDynlib):
  include merenda_nimkit_responder
  import ./responder/keybindingresults
  export keybindingresults
else:
  import ./responder/[actiontargets, keybindingjson, keybindings, responders]

  export responders, actiontargets, keybindings, keybindingjson
