type CollectionRowBuilder* =
  proc(row: DirectView, controller: ArrayController, identifier: string) {.closure.}
