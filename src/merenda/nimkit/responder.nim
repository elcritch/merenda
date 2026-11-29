## Responder chains, target/action dispatch, and keyboard command bindings.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/responder as wrapper
  from merenda/nimkit/bindings/dynlib import ActionProc
  export ActionProc
  export wrapper
else:
  import ./responder/[actiontargets, keybindingjson, keybindings, responders]

  export responders, actiontargets, keybindings, keybindingjson
