## Resource-document editing and identity-preserving previews for NimKit.

when not defined(merendaNimkitDynlib):
  {.error: "Tekton requires the NimKit shared library. Build it with nim buildDynlib and pass -d:merenda.nimkitDynlib.".}

import ./[editor, preview, valueediting, tkapp]

export editor, preview, valueediting, tkapp

when isMainModule:
  import std/os

  let arguments = commandLineParams()
  runTekton(
    if arguments.len > 0:
      arguments[0]
    else:
      ""
  )
