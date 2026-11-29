## Responder chains, target/action dispatch, and keyboard command bindings.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/responder as wrapper
  from ./responder/responderclasses import `target=`
  export wrapper, `target=`
else:
  import ./responder/[actiontargets, keybindingjson, keybindings, responders]

  export responders, actiontargets, keybindings, keybindingjson
