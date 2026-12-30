import std/[strutils, times]
import loadline/[sysinfo, procdetails, procactions, traytext]
import merenda/nimkit
import sigils/[core, selectors]
import ./monitor/processes

type ProcessTable = ref object of TableView
  selecting: bool

# NimKit activates a row on every mouse-up. Keep single clicks for selection
# while allowing double clicks and keyboard activation to open the inspector.
protocol ProcessInput of ResponderEventProtocol:
  method mouseUp(table: ProcessTable, event: MouseEvent): bool =
    if table.headerMouseUp(event):
      return true
    table.selecting = event.clickCount < 2
    defer:
      table.selecting = false
    table.defaultTableViewMouseUp(event)

type ProcessController* = ref object of Responder
  table*: TableView
  search*: TextField
  count*: Label
  query*: Query
  processes*, rows: seq[Process]

proc showReport*(title, text: string) =
  let window = newWindow(title, frame = rect(190, 190, 800, 540))
  let lines = text.splitLines()
  var width = 800
  for line in lines:
    width = max(width, line.len * 10 + 32)
  let viewer = newMonoTextViewer(
    text, frame = rect(0, 0, width.float32, max(540, lines.len * 24 + 32).float32)
  )
  sharedApplication().showWindow(window, newScrollView(documentView = viewer))

proc inspect(p: ProcSnapshot) =
  let d = readDetails(p.pid, p.name)
  if not d.found:
    discard sharedApplication().runModal(newAlert("Process no longer available"))
    return
  var text =
    "PID " & $p.pid & "    Parent " & $p.ppid & "    User " & d.user & "\nCPU " &
    formatFloat(p.cpu, ffDecimal, 1) & "%    Memory " & fmtBytes(p.mem.float) &
    "    Threads " & $d.threads & "    Descriptors " & $d.descriptors
  if d.started > 0:
    text.add "\nStarted " & $fromUnix(int64(d.started / 1000)).local
  text.add "\nProgram " & d.path & "\nFolder " & d.folder & "\nCommand " & d.command
  text.add "\n\nOpen ports"
  for port in d.ports:
    text.add "\n" & port.protocol & " " & port.address & ":" & $port.port
  text.add "\n\nConnections"
  for c in d.connections:
    text.add "\n" & c.protocol & " " & c.address & ":" & $c.port & " → " & c.remote &
      ":" & $c.remotePort & " " & $c.state
  text.add "\n\nOpen files\n" & d.files.join("\n")
  showReport(p.name, text)

proc act*(ctrl: ProcessController, action: string) =
  let row = ctrl.table.selectedIndex
  if row notin 0 ..< ctrl.rows.len:
    discard sharedApplication().runModal(newAlert("Select a process first"))
    return
  let p = ctrl.rows[row].stats
  var response: ActionResult
  case action
  of "Details":
    inspect(p)
    return
  of "Reveal":
    response = showProgramFile(p.pid, p.name)
  of "Quit", "Force Quit":
    let alert = newAlert(
      action & " " & p.name & "?",
      "PID " & $p.pid & ". Unsaved changes may be lost.",
      asWarning,
      ["Cancel", action],
    )
    discard alert.setButtonResponse(0, PanelResponseCancel)
    discard alert.setButtonResponse(1, 10)
    if sharedApplication().runModal(alert) != 10:
      return
    response = requestQuit(p.pid, p.name, action == "Force Quit")
  else:
    return
  if not response.ok:
    discard sharedApplication().runModal(newAlert(action & " failed", response.message))

proc refresh*(ctrl: ProcessController) =
  let offset = ctrl.table.listContentOffset()
  ctrl.table.reloadData(
    proc() =
      ctrl.rows = ctrl.processes.visibleRows(ctrl.query)
  )
  ctrl.table.setTableContentOffset(offset, true)
  ctrl.count.text = $ctrl.rows.len & " processes"

proc searchChanged(ctrl: ProcessController, sender: DynamicAgent) {.slot.} =
  ctrl.query.filter = ctrl.search.text
  ctrl.refresh()

func identity(p: Process): string =
  $p.stats.pid & "/" & p.stats.name

protocol ProcessSource of TableViewDataSource:
  method numberOfRows(ctrl: ProcessController, table: TableView): int =
    ctrl.rows.len

  method textForCell(
      ctrl: ProcessController, table: TableView, row: int, column: TableColumn
  ): string =
    if row in 0 ..< ctrl.rows.len:
      result = ctrl.rows[row].cell(column.identifier)

  method identifierForRow(ctrl: ProcessController, table: TableView, row: int): string =
    if row in 0 ..< ctrl.rows.len:
      result = ctrl.rows[row].identity

  method rowForIdentifier(
      ctrl: ProcessController, table: TableView, identifier: string
  ): int =
    for i, p in ctrl.rows:
      if p.identity == identifier:
        return i
    -1

protocol ProcessDelegate of TableViewDelegate:
  method sortDescriptorsDidChange(
      ctrl: ProcessController,
      table: TableView,
      column: TableColumn,
      direction: TableSortDirection,
  ) =
    ctrl.query.column =
      (if direction == tsdNone or column.isNil: "cpu" else: column.identifier)
    ctrl.query.ascending = direction == tsdAscending
    ctrl.refresh()

  method didActivateRow(ctrl: ProcessController, table: TableView, row: int) =
    if not ProcessTable(table).selecting and row in 0 ..< ctrl.rows.len:
      inspect(ctrl.rows[row].stats)

proc newProcessController*(): ProcessController =
  let table = ProcessTable()
  table.initTableViewFields()
  discard table.withProtocol(ProcessInput)
  result = ProcessController(
    table: table, search: newTextField(""), count: newLabel("Processes")
  )
  initResponder(result)
  discard result.withProtocol(ProcessSource)
  discard result.withProtocol(ProcessDelegate)
  result.search.placeholder = "Filter by name or PID"
  result.search.connect(textDidChange, result, searchChanged)
  table.addColumn(
    newTableColumn(
      "name", "Process", width = 300, minWidth = 200, sizingPolicy = tcspFlexible
    )
  )
  table.addColumn(newTableColumn("pid", "PID", width = 92, alignment = taRight))
  table.addColumn(newTableColumn("cpu", "CPU", width = 116, alignment = taRight))
  table.addColumn(newTableColumn("mem", "Memory", width = 138, alignment = taRight))
  table.addColumn(newTableColumn("disk", "Disk I/O", width = 145, alignment = taRight))
  table.addColumn(newTableColumn("ports", "Ports", width = 160))
  table.addColumn(newTableColumn("command", "Command line", width = 600))
  table.dataSource = result
  table.delegate = result
  table.showsHeader = true
  table.columnSizing = tvcsFill
  table.rowHeight = 26
  table.selectionMode = tsmSingle
  table.usesAlternatingRowBackgrounds = true
