protocol TableViewDelegate {.selectorScope: protocol.}:
  ## Customizes cell presentation, interaction, editing, and drops.
  method viewForCell*(
    tableView: TableView, row: int, column: TableColumn
  ): View {.optional.}
    ## Provides a hosted view for a cell instead of standard cell drawing.

  method configureCellView*(
    tableView: TableView,
    row: int,
    column: TableColumn,
    objectValue: ObjectValue,
    view: View,
  ) {.optional.}
    ## Updates a retained cell after a model refresh. Preserve any active edit
    ## when the model value has not changed.

  method tableRowHeight*(tableView: TableView, row: int): float32 {.optional.}
    ## Returns the preferred height for a row.

  method isRowEnabled*(tableView: TableView, row: int): bool {.optional.}
    ## Reports whether a row permits interaction.

  method shouldSelectTableRow*(tableView: TableView, row: int): bool {.optional.}
    ## Reports whether a row may be selected.

  method didSelectTableRow*(tableView: TableView, row: int) {.optional.}
    ## Handles selection of a row.

  method shouldTrackCell*(
    tableView: TableView, row: int, column: TableColumn, target: View
  ): bool {.optional.} ## Reports whether a hosted cell view may track pointer input.

  method hitPolicyForCell*(
    tableView: TableView, row: int, column: TableColumn, target: View, event: MouseEvent
  ): CellHitPolicy {.optional.} ## Chooses how cell input is shared with row selection.

  method didActivateRow*(tableView: TableView, row: int) {.optional.}
    ## Handles activation of a row.

  method sortDescriptorsDidChange*(
    tableView: TableView, column: TableColumn, direction: TableSortDirection
  ) {.optional.} ## Applies the requested column sort direction.

  method shouldEditCell*(
    tableView: TableView, row: int, column: TableColumn
  ): bool {.optional.} ## Reports whether editing is allowed for a cell.

  method didBeginEditingCell*(
    tableView: TableView, row: int, column: TableColumn
  ) {.optional.} ## Handles the start of cell editing.

  method fieldEditorFrameForCell*(
    tableView: TableView, row: int, column: TableColumn, proposedFrame: Rect
  ): Rect {.optional.} ## Adjusts the proposed editor frame for a cell.

  method validationErrorForCell*(
    tableView: TableView, row: int, column: TableColumn, value: string
  ): string {.optional.}
    ## Returns an error message for cell text, or an empty string if valid.

  method parseObjectValueForCell*(
    tableView: TableView, row: int, column: TableColumn, value: string
  ): ObjectParseResult {.optional.} ## Parses editor text into a typed cell value.

  method validationErrorForObjectValue*(
    tableView: TableView, row: int, column: TableColumn, value: ObjectValue
  ): ObjectValidationError {.optional.} ## Validates a typed cell value before writeback.

  method didCommitEditingCell*(
    tableView: TableView, row: int, column: TableColumn, value: string
  ) {.optional.} ## Handles committed cell text.

  method didCommitEditingObjectValue*(
    tableView: TableView, row: int, column: TableColumn, value: ObjectValue
  ) {.optional.} ## Handles a committed typed cell value.

  method didCancelEditingCell*(
    tableView: TableView, row: int, column: TableColumn
  ) {.optional.} ## Handles cancellation of cell editing.

  method validateDragOperation*(
    tableView: TableView, info: DraggingInfo
  ): DragOperations {.optional.} ## Returns the allowed operations for an incoming drag.

  method acceptDragOperation*(
    tableView: TableView, info: DraggingInfo
  ): bool {.optional.} ## Accepts an incoming drag and reports success.

  method validateDropOperation*(
    tableView: TableView,
    info: DraggingInfo,
    proposedOperation: DragOperations,
    target: DraggingDropTarget,
    position: DraggingDropPosition,
  ): DragOperations {.optional.}
    ## Returns allowed operations for the proposed drop target and position.

  method acceptDropOperation*(
    tableView: TableView,
    info: DraggingInfo,
    operation: DragOperations,
    target: DraggingDropTarget,
    position: DraggingDropPosition,
  ): bool {.optional.} ## Performs a validated drop at the proposed target and position.

  method tableDropTargetForLocation*(
    tableView: TableView, location: Point, proposedTarget: DraggingDropTarget
  ): DraggingDropTarget {.optional.}
    ## Adjusts the proposed drop target for a pointer location.

  method shouldReorderRows*(
    tableView: TableView, rows: seq[int], target: DraggingDropTarget
  ): bool {.optional.} ## Reports whether the rows may move to the proposed target.

  method performRowReorder*(
    tableView: TableView, rows: seq[int], target: DraggingDropTarget
  ): bool {.optional.} ## Moves the rows to the proposed target and reports success.

  method drawRow*(
    tableView: TableView, context: DrawContext, rect: Rect, row: RowState
  ) {.optional.} ## Draws a row using its current visual state.
