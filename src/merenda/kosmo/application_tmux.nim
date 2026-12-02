## Project the attached session into movable Kosmo terminal documents.

proc disconnectTmux(frontend: KosmoApplication) =
  if not frontend.cancelTmuxPoll.isNil:
    frontend.cancelTmuxPoll()
    frontend.cancelTmuxPoll = nil
  frontend.tmux.close()

proc detachIfNoTmuxTabs(frontend: KosmoApplication) =
  for binding in frontend.tmuxPanes.values:
    if not binding.document.isNil:
      return
  frontend.disconnectTmux()

proc openTmuxPane(
    frontend: KosmoApplication, pane: TmuxPane, localFiles: bool
): KosmoPaneDocument =
  let
    controller = frontend.dockController
    owner = frontend.unsafeWeakRef()
    client = frontend.tmux
    id = pane.id
    view = newKosmoTerminalView(nimkit.newTerminalViewSession(pane.columns, pane.rows))
  controller.configureTerminalView(view, localFiles)
  view.inputWriter = proc(bytes: string): bool =
    client.sendInput(id, bytes)
  view.viewportResized = proc(columns, rows: int) =
    if owner.isNil or not client.connected() or id notin owner[].tmuxPanes:
      return
    let current = owner[].tmuxPanes[id]
    if current.pane.windowPanes == 1 and columns > 1 and rows > 1 and
        (columns != current.requestedColumns or rows != current.requestedRows):
      owner[].tmuxPanes[id].requestedColumns = columns
      owner[].tmuxPanes[id].requestedRows = rows
      client.resizeWindow(current.pane.window, columns, rows)
  result = newKosmoPaneDocument(
    identifier = "kosmo.tmux." & id,
    title = pane.title,
    tooltip = "tmux pane " & id,
    contentView = view,
    onClose = proc(document: KosmoPaneDocument): bool =
      KosmoTerminalView(document.contentView).close()
      if not owner.isNil and id in owner[].tmuxPanes:
        # Keep a hidden entry until this pane disappears from the server.
        owner[].tmuxPanes[id].document = nil
        owner[].detachIfNoTmuxTabs()
      true,
  )
  client.capture(id) do(bytes: string):
    if not owner.isNil and id in owner[].tmuxPanes:
      let document = owner[].tmuxPanes[id].document
      if not document.isNil:
        KosmoTerminalView(document.contentView).session().processOutput(bytes)
        owner[].tmuxPanes[id].ready = true

proc syncTmuxPanes(frontend: KosmoApplication, panes: seq[TmuxPane], localFiles: bool) =
  let
    controller = frontend.dockController
    destination = controller.activePaneGroup()
  if destination.isNil:
    return
  var
    openIds: seq[string]
    selection: string
  let initial = frontend.tmuxPanes.len == 0
  for pane in panes:
    openIds.add pane.id
    if pane.id notin frontend.tmuxPanes:
      frontend.tmuxPanes[pane.id] = KosmoTmuxPane(pane: pane)
      let doc = frontend.openTmuxPane(pane, localFiles)
      frontend.tmuxPanes[pane.id].document = doc
      discard controller.openPaneDocument(destination, doc)
      if initial and pane.active:
        selection = doc.identifier
    else:
      let current = frontend.tmuxPanes[pane.id]
      frontend.tmuxPanes[pane.id].pane = pane
      let doc = current.document
      if doc.isNil:
        continue
      if current.pane.columns != pane.columns or current.pane.rows != pane.rows:
        KosmoTerminalView(doc.contentView).session().resize(pane.columns, pane.rows)
      if current.pane.windowPanes != pane.windowPanes:
        frontend.tmuxPanes[pane.id].requestedColumns = 0
        KosmoTerminalView(doc.contentView).resizeToFit()
      if doc.title != pane.title:
        doc.title = pane.title
        for group in controller.groups:
          if doc in group.documents:
            group.editorView.syncTabs(group.editorView.editor.tabs())
  if selection.len > 0:
    controller.activatePaneTab(destination, selection)
  var removed: seq[string]
  for id in frontend.tmuxPanes.keys:
    if id notin openIds:
      removed.add id
  for id in removed:
    let doc = frontend.tmuxPanes[id].document
    frontend.tmuxPanes.del(id)
    if not doc.isNil:
      for group in controller.groups:
        if doc in group.documents:
          discard group.pane.documentTabs.closeTab(doc.identifier)
          break
  if removed.len > 0:
    frontend.detachIfNoTmuxTabs()

proc scheduleTmuxPoll(frontend: KosmoApplication) =
  let owner = frontend.unsafeWeakRef()
  frontend.cancelTmuxPoll = scheduleMainThreadTimer(initDuration(milliseconds = 16)) do():
    if owner.isNil or owner[].xClosed:
      return
    let frontend = owner[]
    frontend.cancelTmuxPoll = nil
    try:
      frontend.tmux.poll()
      if frontend.tmux.connected():
        frontend.scheduleTmuxPoll()
    except CatchableError as error:
      frontend.disconnectTmux()
      let message = "tmux: " & error.msg
      frontend.dockController.editor.setHostMessage(message)
      frontend.statusLabel.text = message

proc attachTmux*(
    frontend: KosmoApplication, session: string, host = "", socketPath = ""
) =
  ## Attach one session to this frontend. A closed tab detaches its local view.
  if frontend.isNil or frontend.xClosed or not frontend.tmux.isNil:
    raise newException(ValueError, "Attach tmux in a fresh Kosmo window")
  let owner = frontend.unsafeWeakRef()
  frontend.tmux = startTmux(session, host, socketPath)
  let localFiles = host.len == 0
  frontend.tmux.onPanes = proc(panes: seq[TmuxPane]) =
    if not owner.isNil:
      owner[].syncTmuxPanes(panes, localFiles)
  frontend.tmux.onOutput = proc(id, bytes: string) =
    if not owner.isNil and id in owner[].tmuxPanes:
      let binding = owner[].tmuxPanes[id]
      if binding.ready and not binding.document.isNil:
        KosmoTerminalView(binding.document.contentView).session().processOutput(bytes)
  frontend.statusLabel.text = "Connecting to tmux session " & session
  frontend.scheduleTmuxPoll()
