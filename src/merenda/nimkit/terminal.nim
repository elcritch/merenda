## Terminal emulation, pseudo-terminal transport, and NimKit presentation.

import ./terminal/[terminalfilelinks, terminaloptions, terminalpalettes]
export terminalfilelinks, terminaloptions, terminalpalettes

when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
  import ./dynlibsetup

when defined(merendaNimkitDynlib) or
    (defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit)):
  when defined(features.merenda.dynlib) and not defined(merendaBuildingNimkit):
    include "../../../build/libmerenda_nimkit_bindings/merenda_nimkit_terminal"
  else:
    include merenda_nimkit_terminal

  when not defined(ios) and declared(TerminalView):
    from terminex/termscreen import initTerminalPosition
    from terminex/termsessions import
      TerminexSessionError, initTerminalEnvironmentVariable, initTerminalSpawnOptions
    export
      initTerminalPosition, TerminexSessionError, initTerminalEnvironmentVariable,
      initTerminalSpawnOptions

    type TerminalViewSession* = typeof(session(default(TerminalView)))
else:
  import terminex/[compactscrollback, ringbuffer, termparser, termscreen]
  export compactscrollback, ringbuffer, termparser, termscreen

  when not defined(ios):
    import terminex/termsessions
    export termsessions

  when not defined(ios) and defined(features.merenda.terminal):
    import ./terminal/terminalviews
    export terminalviews
