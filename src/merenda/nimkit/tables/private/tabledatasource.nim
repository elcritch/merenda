protocol TableViewDataSource {.selectorScope: protocol.}:
  ## Supplies row counts, cell values, and stable row identities.
  method numberOfRows*(tableView: TableView): int {.optional.}
    ## Returns the number of available rows.

  method textForCell*(
    tableView: TableView, row: int, column: TableColumn
  ): string {.optional.} ## Returns display text for the requested cell.

  method textForRowHeader*(tableView: TableView, row: int): string {.optional.}
    ## Returns display text for a row header.

  method normalizedSearchTextForRow*(
    tableView: TableView, row: int
  ): string {.optional.} ## Returns normalized row text for keyboard type selection.

  method objectValueForCell*(
    tableView: TableView, row: int, column: TableColumn
  ): ObjectValue {.optional.} ## Returns the typed value for the requested cell.

  method setObjectValueForCell*(
    tableView: TableView, row: int, column: TableColumn, value: ObjectValue
  ): bool {.optional.} ## Stores a typed cell value and reports whether it was accepted.

  method identifierForRow*(tableView: TableView, row: int): string {.optional.}
    ## Returns a stable identity for the row.

  method rowForIdentifier*(tableView: TableView, identifier: string): int {.optional.}
    ## Resolves a stable row identity, or returns -1 when absent.

  method tableIntrinsicContentWidth*(tableView: TableView): float32 {.optional.}
    ## Returns the preferred content width supplied by the data source.
