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

proc hasSelectedPane(attachment: KosmoTmuxAttachment, group: KosmoEditorGroup): bool =
  for binding in attachment.panes.values:
    if not binding.document.isNil and
        binding.document.identifier == group.selectedTabIdentifier:
      return true

func tmuxTabTitle(attachment: KosmoTmuxAttachment, pane: TmuxPane): string =
  "tmux " & attachment.client.sessionName & " · " & pane.title

func tmuxTabTooltip(attachment: KosmoTmuxAttachment, id: string): string =
  result = "tmux " & attachment.client.sessionName & ", pane " & id
  if attachment.host.len > 0:
    result.add " on " & attachment.host

proc attachTmux(
  frontend: KosmoApplication, group: KosmoEditorGroup, session, host, socketPath: string
)

proc addTmuxTabActions(
  owner: backrefs.BackRef[KosmoApplication],
  connection: backrefs.BackRef[KosmoTmuxAttachment],
  document: KosmoPaneDocument,
  menu: nimkit.Menu,
)

proc bindTmuxPane(
    attachment: KosmoTmuxAttachment,
    id: string,
    view: KosmoTerminalView,
    reconnecting = false,
) =
  var connection: backrefs.BackRef[KosmoTmuxAttachment]
  connection.set(attachment, attachment.backRefs)
  let
    client = attachment.client
    # Input callbacks share the capture's environment and can outlive this session.
    sessionId = view.session().workerIdentity()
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
  client.capture(id) do(bytes: string):
    let attachment = connection{}
    if attachment.isNil or id notin attachment.panes:
      return
    let binding = attachment.panes[id]
    if binding.document.isNil:
      return
    let
      terminal = KosmoTerminalView(binding.document.contentView)
      session = terminal.session()
    if session.workerIdentity() != sessionId:
      return # The tab was closed and reopened during capture.
    if reconnecting:
      # Keep the last screen available if the connection drops during capture.
      let next = nimkit.newTerminalViewSession(binding.pane.columns, binding.pane.rows)
      next.processOutput(bytes)
      session.close()
      terminal.session = next
    else:
      session.processOutput(bytes)
    attachment.panes[id].ready = true

proc openTmuxPane(
    frontend: KosmoApplication, attachment: KosmoTmuxAttachment, pane: TmuxPane
): KosmoPaneDocument =
  var
    owner: backrefs.BackRef[KosmoApplication]
    connection: backrefs.BackRef[KosmoTmuxAttachment]
  owner.set(frontend, frontend.backRefs)
  connection.set(attachment, attachment.backRefs)
  let
    id = pane.id
    view = newKosmoTerminalView(nimkit.newTerminalViewSession(pane.columns, pane.rows))
  frontend.dockController.configureTerminalView(view, attachment.host.len == 0)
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
  attachment.bindTmuxPane(id, view)

proc showTmuxPane(
    frontend: KosmoApplication,
    attachment: KosmoTmuxAttachment,
    group: KosmoEditorGroup,
    pane: TmuxPane,
    select = true,
): KosmoPaneDocument =
  attachment.panes[pane.id] = KosmoTmuxPane(pane: pane)
  result = frontend.openTmuxPane(attachment, pane)
  attachment.panes[pane.id].document = result
  discard frontend.dockController.openPaneDocument(group, result, select = select)

proc openTmuxWindow(attachment: KosmoTmuxAttachment, group: KosmoEditorGroup): bool =
  if not attachment.client.connected():
    group.editorView.statusLabel.text = "tmux disconnected"
    return
  attachment.client.newWindow do(pane: string):
    attachment.newWindowGroups[pane] = group
  true

type TmuxTabActionContext =
  tuple[connection: backrefs.BackRef[KosmoTmuxAttachment], tabId, paneId: string]

proc performTmuxTabAction(
    lifecycle: KosmoWindowLifecycle,
    context: TmuxTabActionContext,
    sender: nimkit.DynamicAgent,
) =
  dismissActionPopup(sender)
  let
    frontend = lifecycle.frontend{}
    attachment = context.connection{}
  if frontend.isNil or frontend.xClosed or attachment.isNil or
      not attachment.client.connected():
    return
  for group in frontend.dockController.groups:
    if not group.documentForIdentifier(context.tabId).isNil:
      if context.paneId.len == 0:
        discard attachment.openTmuxWindow(group)
      elif context.paneId in attachment.panes and
          attachment.panes[context.paneId].document.isNil:
        discard frontend.showTmuxPane(
          attachment, group, attachment.panes[context.paneId].pane
        )
      return

proc reconnectTmuxTab(
    lifecycle: KosmoWindowLifecycle,
    context: TmuxTabActionContext,
    sender: nimkit.DynamicAgent,
) =
  dismissActionPopup(sender)
  let
    frontend = lifecycle.frontend{}
    attachment = context.connection{}
  if frontend.isNil or frontend.xClosed or attachment.isNil or
      attachment.client.connected():
    return
  for group in frontend.dockController.groups:
    if not group.documentForIdentifier(context.tabId).isNil:
      try:
        frontend.attachTmux(
          group, attachment.client.sessionName, attachment.host, attachment.socketPath
        )
      except CatchableError as error:
        let message = "tmux " & attachment.client.sessionName & ": " & error.msg
        frontend.dockController.editor.setHostMessage(message)
        frontend.statusLabel.text = message
      return

proc addTmuxTabActions(
    owner: backrefs.BackRef[KosmoApplication],
    connection: backrefs.BackRef[KosmoTmuxAttachment],
    document: KosmoPaneDocument,
    menu: nimkit.Menu,
) =
  let attachment = connection{}
  if owner.isNil or attachment.isNil:
    return
  if not attachment.client.connected():
    # A session created without a name cannot be found again until tmux names it.
    if attachment.client.isNil or attachment.client.sessionName.len == 0:
      return
    let
      selector = nimkit.actionSelector(sig"kosmo.editorTabs.reconnectTmux")
      action = nimkit.newMenuItem("Reconnect tmux session", selector)
    action.validates = false
    action.target = nimkit.newActionTarget(
      selector,
      owner{}.xWindowLifecycle,
      (connection, document.identifier, ""),
      reconnectTmuxTab,
    )
    menu.addSeparator()
    discard menu.add(action)
    return
  let
    submenu = nimkit.newMenu("Open tmux tab")
    item = nimkit.newMenuItem(submenu.title)
  proc addAction(title, paneId: string) =
    let
      selector = nimkit.actionSelector(sig"kosmo.editorTabs.openTmuxTab")
      action = nimkit.newMenuItem(title, selector)
    action.validates = false
    action.target = nimkit.newActionTarget(
      selector,
      owner{}.xWindowLifecycle,
      (connection, document.identifier, paneId),
      performTmuxTabAction,
    )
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
    frontend: KosmoApplication,
    attachment: KosmoTmuxAttachment,
    panes: seq[TmuxPane],
    reconnecting: bool,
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
  let
    responder = destination.window.firstResponder()
    followsSession =
      not attaching and attachment.hasSelectedPane(destination) and
      (responder.isNil or responder == destination.pane.contentView)
  var
    openIds: seq[string]
    selection: KosmoPaneDocument
  for pane in panes:
    openIds.add pane.id
    if pane.id notin attachment.panes or
        (attaching and attachment.panes[pane.id].document.isNil):
      var group: KosmoEditorGroup
      let requested = attachment.newWindowGroups.pop(pane.id, group)
      if group.isNil or group notin controller.groups:
        group = destination
      discard frontend.showTmuxPane(
        attachment, group, pane, select = requested or (followsSession and pane.active)
      )
    else:
      let current = attachment.panes[pane.id]
      attachment.panes[pane.id].pane = pane
      let doc = current.document
      if doc.isNil:
        continue
      let view = KosmoTerminalView(doc.contentView)
      if reconnecting:
        attachment.bindTmuxPane(pane.id, view, reconnecting = true)
      elif current.pane.columns != pane.columns or current.pane.rows != pane.rows:
        view.session().resize(pane.columns, pane.rows)
      if reconnecting or current.pane.windowPanes != pane.windowPanes:
        attachment.panes[pane.id].requestedColumns = 0
        view.resizeToFit()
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

proc scheduleTmuxPoll(
    owner: backrefs.BackRef[KosmoApplication],
    connection: backrefs.BackRef[KosmoTmuxAttachment],
) =
  connection{}.cancelPoll = scheduleMainThreadTimer(initDuration(milliseconds = 16)) do():
    let frontend = owner{}
    let attachment = connection{}
    if frontend.isNil or frontend.xClosed or attachment.isNil:
      return
    attachment.cancelPoll = nil
    try:
      attachment.client.poll()
      if attachment.client.connected():
        scheduleTmuxPoll(owner, connection)
    except CatchableError as error:
      attachment.disconnectTmux()
      frontend.detachIfNoTmuxTabs(attachment)
      var message = "tmux"
      if attachment.client.sessionName.len > 0:
        message.add " " & attachment.client.sessionName
      message.add ": " & error.msg
      frontend.dockController.editor.setHostMessage(message)
      frontend.statusLabel.text = message

proc attachTmux(
    frontend: KosmoApplication,
    group: KosmoEditorGroup,
    session, host, socketPath: string,
) =
  var attachment: KosmoTmuxAttachment
  for candidate in frontend.tmuxAttachments:
    if session.len > 0 and candidate.client.sessionName == session and
        candidate.host == host and candidate.socketPath == socketPath:
      if candidate.client.connected():
        candidate.attachGroup = group
        candidate.client.listPanes()
        return
      attachment = candidate
      break
  # Reconnecting must not replace a session that was killed with an empty one.
  let client = startTmux(session, host, socketPath, create = attachment.isNil)
  var reconnecting = not attachment.isNil
  if attachment.isNil:
    attachment = KosmoTmuxAttachment(
      host: host, socketPath: socketPath, identifier: "kosmo.tmux." & randomIdentifier()
    )
    frontend.tmuxAttachments.add attachment
  else:
    # Ignore live output until the new client has captured the panes still on the server.
    for binding in attachment.panes.mvalues:
      binding.ready = false
  attachment.client = client
  attachment.attachGroup = group
  var
    owner: backrefs.BackRef[KosmoApplication]
    connection: backrefs.BackRef[KosmoTmuxAttachment]
  owner.set(frontend, frontend.backRefs)
  connection.set(attachment, attachment.backRefs)
  attachment.client.onPanes = proc(panes: seq[TmuxPane]) =
    if not owner.isNil and not connection.isNil:
      owner{}.syncTmuxPanes(connection{}, panes, reconnecting)
      reconnecting = false
  attachment.client.onOutput = proc(id, bytes: string) =
    let attachment = connection{}
    if not attachment.isNil and id in attachment.panes:
      let binding = attachment.panes[id]
      if binding.ready and not binding.document.isNil:
        KosmoTerminalView(binding.document.contentView).session().processOutput(bytes)
  frontend.statusLabel.text =
    if session.len == 0:
      "Creating tmux session"
    else:
      "Connecting to tmux session " & session
  scheduleTmuxPoll(owner, connection)

proc attachTmux*(
    frontend: KosmoApplication, session: string, host = "", socketPath = ""
) =
  ## Open a session's panes as tabs, creating the session when it does not exist.
  ## An empty name creates a new session that tmux names.
  if frontend.isNil or frontend.xClosed:
    raise newException(ValueError, "Cannot attach tmux to a closed Kosmo window")
  frontend.attachTmux(
    frontend.dockController.activePaneGroup(), session, host, socketPath
  )
