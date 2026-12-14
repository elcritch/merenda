## Terminal emulation, pseudo-terminal transport, and NimKit presentation.

import ./terminal/[terminalfilelinks, terminaloptions, terminalpalettes]
export terminalfilelinks, terminaloptions, terminalpalettes

when defined(merendaNimkitDynlib):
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

  when not defined(ios) and
      (defined(features.merenda.terminal) or defined(features.merenda.kosmo)):
    import ./terminal/terminalviews
    export terminalviews
