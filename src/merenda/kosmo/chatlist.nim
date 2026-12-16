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
    let cell = ChatRow(title: newLabel(), detail: newStatusLabel())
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
  if rows != list.entries:
    list.entries = move rows
    table.reloadData()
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
