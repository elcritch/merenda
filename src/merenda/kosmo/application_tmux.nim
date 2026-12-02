## Project each attached session into movable Kosmo terminal documents.

proc disconnectTmux(attachment: KosmoTmuxAttachment) =
  if not attachment.cancelPoll.isNil:
    attachment.cancelPoll()
    attachment.cancelPoll = nil
  attachment.attachGroup = nil
  attachment.newWindowGroups.clear()
  attachment.client.close()

proc detachIfNoTmuxTabs(frontend: KosmoApplication, attachment: KosmoTmuxAttachment) =
  for binding in attachment.panes.values:
    if not binding.document.isNil:
      return
  attachment.disconnectTmux()
  let index = frontend.tmuxAttachments.find(attachment)
  if index >= 0:
    frontend.tmuxAttachments.del(index)

func tmuxTabTitle(attachment: KosmoTmuxAttachment, pane: TmuxPane): string =
  "tmux " & attachment.client.sessionName & " · " & pane.title

func tmuxTabTooltip(attachment: KosmoTmuxAttachment, id: string): string =
  result = "tmux " & attachment.client.sessionName & ", pane " & id
  if attachment.host.len > 0:
    result.add " on " & attachment.host

proc addTmuxTabActions(
  owner: backrefs.BackRef[KosmoApplication],
  connection: backrefs.BackRef[KosmoTmuxAttachment],
  document: KosmoPaneDocument,
  menu: nimkit.Menu,
)

proc openTmuxPane(
    frontend: KosmoApplication, attachment: KosmoTmuxAttachment, pane: TmuxPane
): KosmoPaneDocument =
  var
    owner: backrefs.BackRef[KosmoApplication]
    connection: backrefs.BackRef[KosmoTmuxAttachment]
  owner.set(frontend, frontend.backRefs)
  connection.set(attachment, attachment.backRefs)
  let
    client = attachment.client
    id = pane.id
    view = newKosmoTerminalView(nimkit.newTerminalViewSession(pane.columns, pane.rows))
  frontend.dockController.configureTerminalView(view, attachment.host.len == 0)
  view.inputWriter = proc(bytes: string): bool =
    client.sendInput(id, bytes)
  view.viewportResized = proc(columns, rows: int) =
    let attachment = connection{}
    if attachment.isNil or not client.connected() or id notin attachment.panes:
      return
    let current = attachment.panes[id]
    if current.pane.windowPanes == 1 and columns > 1 and rows > 1 and
        (columns != current.requestedColumns or rows != current.requestedRows):
      attachment.panes[id].requestedColumns = columns
      attachment.panes[id].requestedRows = rows
      client.resizeWindow(current.pane.window, columns, rows)
  result = newKosmoPaneDocument(
    identifier = attachment.identifier & "." & id,
    title = attachment.tmuxTabTitle(pane),
    tooltip = attachment.tmuxTabTooltip(id),
    contentView = view,
    onClose = proc(document: KosmoPaneDocument): bool =
      discard document.closeTerminalDocument()
      let attachment = connection{}
      if not owner.isNil and not attachment.isNil and id in attachment.panes:
        # Keep the pane available for reopening until the server closes it.
        attachment.panes[id].document = nil
        owner{}.detachIfNoTmuxTabs(attachment)
      true,
  )
  result.onTabContextMenu = proc(document: KosmoPaneDocument, menu: nimkit.Menu) =
    addTmuxTabActions(owner, connection, document, menu)
  client.capture(id) do(bytes: string):
    let attachment = connection{}
    if not attachment.isNil and id in attachment.panes:
      let document = attachment.panes[id].document
      if not document.isNil and document.contentView == nimkit.View(view):
        view.session().processOutput(bytes)
        attachment.panes[id].ready = true

proc showTmuxPane(
    frontend: KosmoApplication,
    attachment: KosmoTmuxAttachment,
    group: KosmoEditorGroup,
    pane: TmuxPane,
): KosmoPaneDocument =
  attachment.panes[pane.id] = KosmoTmuxPane(pane: pane)
  result = frontend.openTmuxPane(attachment, pane)
  attachment.panes[pane.id].document = result
  discard frontend.dockController.openPaneDocument(group, result)

proc openTmuxWindow(attachment: KosmoTmuxAttachment, group: KosmoEditorGroup): bool =
  if not attachment.client.connected():
    group.editorView.statusLabel.text = "tmux disconnected"
    return
  attachment.client.newWindow do(pane: string):
    attachment.newWindowGroups[pane] = group
  true

proc addTmuxTabActions(
    owner: backrefs.BackRef[KosmoApplication],
    connection: backrefs.BackRef[KosmoTmuxAttachment],
    document: KosmoPaneDocument,
    menu: nimkit.Menu,
) =
  let attachment = connection{}
  if attachment.isNil or not attachment.client.connected():
    return
  let
    submenu = nimkit.newMenu("Open tmux tab")
    item = nimkit.newMenuItem(submenu.title)
  proc addAction(title, paneId: string) =
    let
      selector = nimkit.actionSelector(sig"kosmo.editorTabs.openTmuxTab")
      action = nimkit.newMenuItem(title, selector)
    action.validates = false
    action.target = nimkit.newActionTarget(selector) do(sender: nimkit.DynamicAgent):
      dismissActionPopup(sender)
      let
        frontend = owner{}
        attachment = connection{}
      if frontend.isNil or frontend.xClosed or attachment.isNil or
          not attachment.client.connected():
        return
      for group in frontend.dockController.groups:
        if document in group.documents:
          if paneId.len == 0:
            discard attachment.openTmuxWindow(group)
          elif paneId in attachment.panes and attachment.panes[paneId].document.isNil:
            discard
              frontend.showTmuxPane(attachment, group, attachment.panes[paneId].pane)
          break
    discard submenu.add(action)

  addAction("New tmux window", "")
  var hidden: seq[TmuxPane]
  for binding in attachment.panes.values:
    if binding.document.isNil:
      hidden.add binding.pane
  if hidden.len > 0:
    submenu.addSeparator()
    hidden.sort(
      proc(left, right: TmuxPane): int =
        cmp(left.title, right.title)
    )
    for pane in hidden:
      addAction(pane.title, pane.id)
  item.submenu = submenu
  item.validates = false
  menu.addSeparator()
  discard menu.add(item)

proc syncTmuxPanes(
    frontend: KosmoApplication, attachment: KosmoTmuxAttachment, panes: seq[TmuxPane]
) =
  let
    controller = frontend.dockController
    attaching = not attachment.attachGroup.isNil
    destination =
      if attaching and attachment.attachGroup in controller.groups:
        attachment.attachGroup
      else:
        controller.activePaneGroup()
  attachment.attachGroup = nil
  if destination.isNil:
    return
  var
    openIds: seq[string]
    selection: KosmoPaneDocument
  for pane in panes:
    openIds.add pane.id
    if pane.id notin attachment.panes or
        (attaching and attachment.panes[pane.id].document.isNil):
      var group: KosmoEditorGroup
      discard attachment.newWindowGroups.pop(pane.id, group)
      if group.isNil or group notin controller.groups:
        group = destination
      discard frontend.showTmuxPane(attachment, group, pane)
    else:
      let current = attachment.panes[pane.id]
      attachment.panes[pane.id].pane = pane
      let doc = current.document
      if doc.isNil:
        continue
      if current.pane.columns != pane.columns or current.pane.rows != pane.rows:
        KosmoTerminalView(doc.contentView).session().resize(pane.columns, pane.rows)
      if current.pane.windowPanes != pane.windowPanes:
        attachment.panes[pane.id].requestedColumns = 0
        KosmoTerminalView(doc.contentView).resizeToFit()
      let title = attachment.tmuxTabTitle(pane)
      if doc.title != title:
        doc.title = title
        doc.tooltip = attachment.tmuxTabTooltip(pane.id)
        for group in controller.groups:
          if doc in group.documents:
            group.editorView.syncTabs(group.editorView.editor.tabs())
    if attaching and pane.active:
      selection = attachment.panes[pane.id].document
  # A pane may close before the listing requested by its creation arrives.
  attachment.newWindowGroups.clear()
  if not selection.isNil:
    for group in controller.groups:
      if selection in group.documents:
        controller.activatePanelWindow(group.window)
        controller.activatePaneTab(group, selection.identifier)
        break
  var removed: seq[string]
  for id in attachment.panes.keys:
    if id notin openIds:
      removed.add id
  for id in removed:
    let doc = attachment.panes[id].document
    attachment.panes.del(id)
    if not doc.isNil:
      for group in controller.groups:
        if doc in group.documents:
          discard group.pane.documentTabs.closeTab(doc.identifier)
          break
  if removed.len > 0:
    frontend.detachIfNoTmuxTabs(attachment)

proc scheduleTmuxPoll(frontend: KosmoApplication, attachment: KosmoTmuxAttachment) =
  let owner = frontend.unsafeWeakRef()
  attachment.cancelPoll = scheduleMainThreadTimer(initDuration(milliseconds = 16)) do():
    if owner.isNil or owner[].xClosed:
      return
    let frontend = owner[]
    attachment.cancelPoll = nil
    try:
      attachment.client.poll()
      if attachment.client.connected():
        frontend.scheduleTmuxPoll(attachment)
    except CatchableError as error:
      attachment.disconnectTmux()
      frontend.detachIfNoTmuxTabs(attachment)
      var message = "tmux"
      if attachment.client.sessionName.len > 0:
        message.add " " & attachment.client.sessionName
      message.add ": " & error.msg
      frontend.dockController.editor.setHostMessage(message)
      frontend.statusLabel.text = message

proc attachTmux*(
    frontend: KosmoApplication, session: string, host = "", socketPath = ""
) =
  ## Open a named session's panes as tabs. An empty name creates a new session.
  if frontend.isNil or frontend.xClosed:
    raise newException(ValueError, "Cannot attach tmux to a closed Kosmo window")
  let group = frontend.dockController.activePaneGroup()
  for attachment in frontend.tmuxAttachments:
    if session.len > 0 and attachment.client.sessionName == session and
        attachment.host == host and attachment.socketPath == socketPath and
        attachment.client.connected():
      attachment.attachGroup = group
      attachment.client.listPanes()
      return
  let
    owner = frontend.unsafeWeakRef()
    attachment = KosmoTmuxAttachment(
      host: host,
      socketPath: socketPath,
      identifier: "kosmo.tmux." & randomIdentifier(),
      attachGroup: group,
      client: startTmux(session, host, socketPath),
    )
  frontend.tmuxAttachments.add attachment
  attachment.client.onPanes = proc(panes: seq[TmuxPane]) =
    if not owner.isNil:
      owner[].syncTmuxPanes(attachment, panes)
  attachment.client.onOutput = proc(id, bytes: string) =
    if id in attachment.panes:
      let binding = attachment.panes[id]
      if binding.ready and not binding.document.isNil:
        KosmoTerminalView(binding.document.contentView).session().processOutput(bytes)
  frontend.statusLabel.text =
    if session.len == 0:
      "Creating tmux session"
    else:
      "Connecting to tmux session " & session
  frontend.scheduleTmuxPoll(attachment)
