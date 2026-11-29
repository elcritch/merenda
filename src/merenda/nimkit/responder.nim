## Responder chains, target/action dispatch, and keyboard command bindings.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/responder as wrapper
  from merenda/nimkit/bindings/dynlib import ActionProc, focusable, `focusable=`
  import ./bindings/sigilresponders
  export ActionProc, focusable, `focusable=`, sigilresponders
  export wrapper
else:
  import ./responder/[actiontargets, keybindingjson, keybindings, responders]

  export responders, actiontargets, keybindings, keybindingjson
