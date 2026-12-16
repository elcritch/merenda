## Keyboard-navigable history alongside the conversation on wide panes.
import std/[strutils, times]
import sigils/core
import merenda/nimkit/core as nimkitCore
import
  merenda/nimkit/[accessibility, containers, controls, tables, text, view, viewgeometry]
import ../services/agentsessions/types
import ./scrolling

type
  ChatList* = ref object of TableView
    entries*: seq[AgentSessionSummary]
    updating*: bool

  ChatRow = ref object of View
    title, detail: Label

protocol ChatRowLayout of ViewLayoutProtocol:
  method layoutSubviews(cell: ChatRow) =
    let size = cell.bounds().size
    let width = max(size.width - 18, 0)
    cell.title.setFrameFromLayout(rect(9, 2, width, 22))
    cell.detail.setFrameFromLayout(rect(9, 24, width, 18))

func chatTitle*(entry: AgentSessionSummary): string =
  if entry.title.len > 0:
    entry.title.firstLine()
  else:
    entry.id

func sameChatRow*(left, right: AgentSessionSummary): bool =
  ## The list and menu display minute precision. Appending transcript bytes
  ## within that minute usually changes no visible part of either control.
  left.key == right.key and left.path == right.path and left.title == right.title and
    left.modified.toUnix() div 60 == right.modified.toUnix() div 60

proc configure(cell: ChatRow, entry: AgentSessionSummary) =
  cell.title.text = entry.chatTitle()
  cell.detail.text =
    $entry.provider & "  ·  " & entry.modified.local().format("MMM d, HH:mm")
  cell.toolTip = cell.title.text

protocol ChatListSource of TableViewDataSource:
  method numberOfRows(list: ChatList, tableView: TableView): int =
    list.entries.len

  method textForCell(
      list: ChatList, tableView: TableView, row: int, column: TableColumn
  ): string =
    if row in 0 ..< list.entries.len:
      result = list.entries[row].chatTitle()

  method identifierForRow(list: ChatList, tableView: TableView, row: int): string =
    if row in 0 ..< list.entries.len:
      result = list.entries[row].path

protocol ChatListCells of TableViewDelegate:
  method viewForCell(
      list: ChatList, tableView: TableView, row: int, column: TableColumn
  ): View =
    if row notin 0 ..< list.entries.len:
      return
    let cell = ChatRow(title: newLabel(), detail: newLabel())
    cell.detail.alphaValue = 0.78
    cell.initViewFields()
    discard cell.withProtocol(ChatRowLayout)
    cell.addSubview(cell.title)
    cell.addSubview(cell.detail)
    cell.configure(list.entries[row])
    result = cell

  method configureCellView(
      list: ChatList,
      tableView: TableView,
      row: int,
      column: TableColumn,
      objectValue: ObjectValue,
      view: View,
  ) =
    if row in 0 ..< list.entries.len:
      ChatRow(view).configure(list.entries[row])

  method shouldTrackCell(
      list: ChatList, tableView: TableView, row: int, column: TableColumn, target: View
  ): bool =
    discard

  method shouldEditCell(
      list: ChatList, tableView: TableView, row: int, column: TableColumn
  ): bool =
    discard

proc updateChats*(
    list: ChatList, entries: seq[AgentSessionSummary], query: string, selected: AgentKey
) =
  let term = query.strip().toLowerAscii()
  var rows: seq[AgentSessionSummary]
  var index = -1
  for entry in entries:
    if term.len > 0 and term notin entry.chatTitle().toLowerAscii() and
        term notin ($entry.provider).toLowerAscii():
      continue
    if entry.key == selected:
      index = rows.len
    rows.add entry
  list.updating = true
  defer:
    list.updating = false
  let table = TableView(list)
  var reordered = rows.len != list.entries.len
  if not reordered:
    for i, row in rows:
      if row.path != list.entries[i].path or row.key != list.entries[i].key:
        reordered = true
        break
  if reordered:
    table.reloadData(
      proc() =
        list.entries = move rows
    )
  else:
    # Preserve the table's viewport, cell views and selection on live appends.
    for i, row in rows:
      if not row.sameChatRow(list.entries[i]):
        let cell = table.visibleCellView(i, table.columnAt(0))
        if not cell.isNil:
          ChatRow(cell).configure(row)
    list.entries = move rows
  if table.selectedIndex != index:
    table.selectedIndex = index

proc newChatList*(): ChatList =
  result = ChatList()
  result.initTableViewFields()
  discard result.withProtocol(ChatListSource)
  discard result.withProtocol(ChatListCells)
  result.addColumn(
    newTableColumn(
      "chat", "Chats", width = 220.0, minWidth = 80.0, sizingPolicy = tcspFlexible
    )
  )
  result.columnSizing = tvcsFill
  result.showsHeader = false
  result.showsRowSeparators = false
  result.usesAlternatingRowBackgrounds = false
  result.rowHeight = 48
  result.selectionMode = tsmSingle
  result.accessibilityLabel = "Chat history"
  result.accessibilityIdentifier = "kosmo.agent.chats"
  result.scrollView.controlScrollMultiplier = KosmoControlScrollMultiplier
  result.dataSource = result
  result.delegate = result
