## Tekton's Linux shared-library test runner.
import support/backgroundwindows

when defined(linux) and defined(merendaNimkitDynlib):
  import std/exitprocs
  import
    tekton/[application, editor, layout_authoring, preview, regressions, user_workflows]

  when isMainModule:
    # Nim ic can otherwise exit successfully after unittest records a failure.
    if getProgramResult() != 0:
      quit(getProgramResult())
