## Shared runner for tests requiring cross-component or process-level integration.
import support/backgroundwindows
import std/exitprocs
when not defined(merendaNimkitDynlib):
  import integrations/fixtures/backgroundcommand
  import integrations/fixtures/devcontrol
import integrations/fixtures/atomicsavefailure
import integrations/atomicsaves

when not defined(merendaNimkitDynlib):
  import integrations/application_sigils
  import integrations/carethittesting
  import integrations/figdraw_text_offsets
  import integrations/backgroundprocesses
  import integrations/nativewindowactivation
  import integrations/nativecomposition
  import integrations/nativeeventloop
  import integrations/nativewindowlifecycle
  import integrations/nativewindowrepaint
  import integrations/nativewindowscale
  import integrations/urlassets
  import integrations/chronosopenssl
  import integrations/terminalwatch
  import integrations/terminals
  import integrations/devcontrol
  import integrations/iossimulator
  import integrations/backgroundworkershutdown
else:
  import integrations/urlassets

when isMainModule:
  # Nim ic can otherwise exit successfully after unittest records a failure.
  if getProgramResult() != 0:
    when not defined(merendaNimkitDynlib):
      releaseWorkerForFailedExit()
    quit(getProgramResult())
