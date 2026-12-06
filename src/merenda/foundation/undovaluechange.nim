type UndoValueApplyProc*[T] = proc(value: T) {.closure.}

proc registerValueChange*[T](
    manager: UndoManager, apply: UndoValueApplyProc[T], oldValue: T, actionName = ""
) =
  manager.registerUndo(
    proc() =
      apply(oldValue),
    actionName,
  )
