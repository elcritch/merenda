## Keyboard-navigable history alongside the conversation on wide panes.
import std/[strutils, times]
import sigils/core
import merenda/nimkit/core as nimkitCore
import
  merenda/nimkit/[accessibility, containers, controls, tables, text, view, viewgeometry]
import merenda/nimkit/[drawing, themes]
import ../services/agentsessions/types
import ./scrolling

type
  ChatList* = ref object of TableView
    entries*: seq[AgentSessionSummary]
    updating*: bool
    contextMenu*: proc(entry: AgentSessionSummary): Menu
      ## Builds the actions offered when the person right-clicks a chat.
    workingRows: seq[int]
    phase: float32

  ChatRow = ref object of View
    title, detail: Label
    badge: ProviderBadge
    spinner: ProgressIndicator

  ProviderBadge* = ref object of View
    ## Neutral provider mark drawn from lines. Product logos are trademarks,
    ## and a font may lack symbol glyphs.
    provider*: AgentProvider

func providerColor*(provider: AgentProvider): Color =
  case provider
  of apClaude:
    color(0.85, 0.47, 0.32, 1.0)
  of apCodex:
    color(0.22, 0.62, 0.68, 1.0)

protocol ProviderBadgeDrawing of ViewDrawingProtocol:
  method draw(badge: ProviderBadge, context: DrawContext) =
    let
      bounds = badge.bounds()
      ink = fill(badge.provider.providerColor())
      weight = 1.6'f32
      cx = bounds.minX + bounds.size.width / 2
      cy = bounds.minY + bounds.size.height / 2
      r = min(bounds.size.width, bounds.size.height) / 2 - 1.5'f32
    case badge.provider
    of apClaude:
      # An asterisk: three strokes through the center.
      const offsets = [(0.0'f32, 1.0'f32), (0.866'f32, 0.5'f32), (0.866'f32, -0.5'f32)]
      for (dx, dy) in offsets:
        context.addRenderLine(
          initPoint(cx - dx * r, cy - dy * r),
          initPoint(cx + dx * r, cy + dy * r),
          ink,
          weight,
        )
    of apCodex:
      # A shell prompt: a chevron and an underscore.
      let left = cx - r
      context.addRenderLine(
        initPoint(left, cy - r * 0.8), initPoint(left + r * 0.9, cy), ink, weight
      )
      context.addRenderLine(
        initPoint(left + r * 0.9, cy), initPoint(left, cy + r * 0.8), ink, weight
      )
      context.addRenderLine(
        initPoint(cx + r * 0.1, cy + r * 0.8),
        initPoint(cx + r, cy + r * 0.8),
        ink,
        weight,
      )

proc newProviderBadge*(provider: AgentProvider): ProviderBadge =
  result = ProviderBadge(provider: provider)
  result.initViewFields()
  discard result.withProtocol(ProviderBadgeDrawing)
  result.accessibilityIdentifier = "kosmo.agent.chat.provider"

proc showProvider*(badge: ProviderBadge, provider: AgentProvider) =
  badge.accessibilityLabel = $provider
  badge.toolTip = $provider
  if badge.provider != provider:
    badge.provider = provider
    badge.needsDisplay = true

protocol ChatMetadataDrawing of ViewDrawingProtocol:
  method draw(label: Label, context: DrawContext) =
    var style = context.appearance.resolveTextFieldStyle(
      controlStyle(srTextField, label.widgetStateSet(), classes = label.styleClasses)
    ).text
    style.fontSize = max(1.0'f32, style.fontSize - 2)
    style.color.a *= 0.78'f32
    let bounds = label.bounds().inset(style.insets)
    context.addText(bounds, label.text.clippedText(bounds.size.width, style), style)

protocol ChatRowLayout of ViewLayoutProtocol:
  method layoutSubviews(cell: ChatRow) =
    let size = cell.bounds().size
    let width = max(size.width - 18, 0)
    cell.title.setFrameFromLayout(rect(9, 2, width, 22))
    cell.badge.setFrameFromLayout(rect(9, 27, 12, 12))
    # Reserve the trailing slot on the metadata line to keep labels stable.
    cell.detail.setFrameFromLayout(rect(26, 24, max(0, width - 37), 18))
    if not cell.spinner.isNil:
      cell.spinner.setFrameFromLayout(rect(size.width - 23, 26, 14, 14))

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

proc newChatSpinner*(identifier: string): ProgressIndicator =
  result = newProgressIndicator()
  result.accessibilityIdentifier = identifier
  result.accessibilityLabel = "Agent working"
  result.progressIndicatorStyle = pisSpinning
  result.indeterminate = true
  result.displayedWhenStopped = false
  result.hidden = true

proc showWorking*(spinner: ProgressIndicator, working: bool) =
  if spinner.animating == working:
    return
  spinner.hidden = not working
  if working:
    spinner.startAnimation()
  else:
    spinner.stopAnimation()

proc showWorking(cell: ChatRow, working: bool, phase: float32) =
  if cell.spinner.isNil:
    if not working:
      return
    cell.spinner = newChatSpinner("kosmo.agent.chat.working")
    cell.addSubview(cell.spinner)
    cell.needsLayout = true
  cell.spinner.showWorking(working)
  if working:
    cell.spinner.animationPhase = phase

proc configureLabels(cell: ChatRow, entry: AgentSessionSummary) =
  cell.title.text = entry.chatTitle()
  cell.badge.showProvider(entry.provider)
  cell.detail.text = entry.modified.displayTime()
  cell.toolTip = cell.title.text

proc configure(cell: ChatRow, list: ChatList, row: int) =
  cell.configureLabels(list.entries[row])
  cell.showWorking(row in list.workingRows, list.phase)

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
    let cell =
      ChatRow(title: newLabel(), detail: newLabel(), badge: newProviderBadge(apClaude))
    discard cell.detail.withProtocol(ChatMetadataDrawing)
    cell.initViewFields()
    discard cell.withProtocol(ChatRowLayout)
    cell.addSubview(cell.title)
    cell.addSubview(cell.detail)
    cell.addSubview(cell.badge)
    cell.configure(list, row)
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
      ChatRow(view).configure(list, row)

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
          ChatRow(cell).configureLabels(row)
    list.entries = move rows
  if table.selectedIndex != index:
    table.selectedIndex = index

proc hasWorkingRows*(list: ChatList): bool =
  list.workingRows.len > 0

proc updateWorkingRows*(list: ChatList, rows: sink seq[int]) =
  # Update only changed cells. Filtering and scrolling can recycle them.
  if rows == list.workingRows:
    return
  let table = TableView(list)
  for row in list.workingRows:
    if row notin rows:
      let cell = table.visibleCellView(row, table.columnAt(0))
      if not cell.isNil:
        ChatRow(cell).showWorking(false, list.phase)
  for row in rows:
    if row notin list.workingRows:
      let cell = table.visibleCellView(row, table.columnAt(0))
      if not cell.isNil:
        ChatRow(cell).showWorking(true, list.phase)
  list.workingRows = move rows

proc advanceSpinners*(list: ChatList, phase: float32) =
  list.phase = phase
  let table = TableView(list)
  for row in list.workingRows:
    let cell = table.visibleCellView(row, table.columnAt(0))
    if not cell.isNil and not ChatRow(cell).spinner.isNil:
      ChatRow(cell).spinner.animationPhase = phase

protocol ChatListEvents of ResponderEventProtocol:
  method rightMouseDown(list: ChatList, event: MouseEvent): bool =
    let row = list.rowItemIndexAtPoint(event.location)
    list.menu = (
      if row in 0 ..< list.entries.len and not list.contextMenu.isNil:
        list.contextMenu(list.entries[row])
      else: nil
    )
    list.menu.isNil or not list.menu().popUpContextMenu(list, event).isNil

proc newChatList*(): ChatList =
  result = ChatList()
  result.initTableViewFields()
  discard result.withProtocol(ChatListSource)
  discard result.withProtocol(ChatListCells)
  discard DynamicAgent(result).pushMethods(ChatListEvents.init())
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
