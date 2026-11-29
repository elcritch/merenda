## Terminal emulation, pseudo-terminal transport, and NimKit presentation.

when defined(merendaNimkitDynlib):
  import merenda/nimkit/bindings/terminal as wrapper
  export wrapper
else:
  import terminex/[compactscrollback, ringbuffer, termparser, termscreen, termsessions]

  import ./terminal/[terminalfilelinks, terminalpalettes]

  when defined(features.merenda.terminal) or defined(features.merenda.kosmo):
    import ./terminal/terminalviews
    export terminalviews

  export compactscrollback
  export ringbuffer
  export termparser
  export termscreen
  export termsessions
  export terminalfilelinks, terminalpalettes

  when defined(binnyNativeDynlibProducer):
    import std/monotimes
    type TerminalSession* = typeof(termsessions.newTerminalSession())

    template register(operation: untyped) =
      let specialization {.used.} =
        operation[TerminexCell, TerminexLine, RingBuffer[TerminexLine]]

    register(termsessions.processOutput)
    register(termsessions.screenInfo)
    register(termsessions.lineAtAbsolute)
    register(termsessions.resize)
    register(termsessions.clearScrollback)
    register(termsessions.start)
    register(termsessions.poll)
    register(termsessions.write)
    register(termsessions.state)
    register(termsessions.exitCode)
    register(termsessions.interrupt)
    register(termsessions.terminate)
    register(termsessions.close)
