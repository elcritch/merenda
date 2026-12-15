## Stable identifiers for Kosmo viewer tabs that belong to one project root.

import std/os
when defined(windows):
  import std/strutils

proc projectTabIdentifier*(namespace, rootPath: string): string =
  ## Return `namespace:root` for the project's canonical root, so different
  ## spellings of one folder share a tab and different roots get their own.
  var root = normalizedPath(absolutePath(rootPath))
  try:
    root = normalizedPath(expandFilename(root))
  except OSError:
    discard
  when defined(windows):
    root = root.toLowerAscii()
  namespace & ":" & root
