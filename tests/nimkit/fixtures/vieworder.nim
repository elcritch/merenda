import merenda/nimkit

func sameViews*(actual: openArray[View], expected: varargs[View]): bool =
  ## Compare identity and order without asking unittest to format a seq[View].
  actual == expected
