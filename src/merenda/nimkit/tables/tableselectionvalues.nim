## Selection modes shared by table widgets and their native bindings.

type TableSelectionMode* = enum
  lsmNone
  lsmSingle
  lsmMultiple
  lsmExtended

const
  tsmNone* = TableSelectionMode.lsmNone
  tsmSingle* = TableSelectionMode.lsmSingle
  tsmMultiple* = TableSelectionMode.lsmMultiple
  tsmExtended* = TableSelectionMode.lsmExtended
