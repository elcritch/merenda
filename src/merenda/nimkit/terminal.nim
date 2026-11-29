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
