## Table data source protocol and constructors for dynlib clients.
import sigils/[core, selectors]
import merenda_nimkit_abi as abi
from ../core/types import AutoRect, CellHitPolicy, Point, Rect
from ../core/events import MouseEvent
from ../containers/rowstates import RowState

include ../tables/private/[tabledatasource, tabledelegate]

proc newTableView*(frame: Rect = AutoRect): TableView =
  abi.newTableView(frame)

proc newTableColumn*(
    identifier: string,
    title = "",
    width = NaN,
    minWidth = NaN,
    maxWidth = NaN,
    alignment = abi.TextAlignment.taLeft,
    resizePolicy = tcrResizable,
    sizingPolicy = tcspFixed,
): TableColumn =
  abi.newTableColumn(
    identifier, title, width, minWidth, maxWidth, alignment, resizePolicy, sizingPolicy
  )

proc reloadData*(tableView: TableView, updateRows: proc() {.closure.} = nil) =
  abi.reloadData(tableView, updateRows)
