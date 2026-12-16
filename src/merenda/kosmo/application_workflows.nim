# Save file references and pane-local view positions. Opening into a new
# frontend leaves dirty buffers, running terminals and recovery copies alone.

proc capturePane(
    controller: KosmoDockController, view: nimkit.View, tabs: seq[KosmoTab]
): WorkflowPane =
  if view of nimkit.SplitView:
    let
      split = nimkit.SplitView(view)
      fractions = split.captureState().fractions
    result.horizontal = split.splitAxis() == nimkit.laHorizontal
    for index, pane in split.panes():
      var child = controller.capturePane(pane, tabs)
      child.weight = fractions[index]
      result.addPane(move child)
    result.collapseSinglePane()
  elif view of nimkit.DockPanel:
    let group = controller.groupForPanel(nimkit.DockPanel(view))
    if group.isNil:
      return
    let editorView = group.editorView
    editorView.saveViewState()
    result.active = group == controller.activeGroup
    for id in editorView.bufferIds:
      for tab in tabs:
        if tab.id != id or tab.filePath.isNone:
          continue
        let path =
          resolvedEditorFilePath(tab.filePath.get, controller.editor.workingDirectory())
        if not fileExists(path):
          break
        var saved = WorkflowTab(
          path: path,
          selected: editorView.selectedBufferId == some(id),
          source: editorView.markdownMode(id) == kmmSyntax,
        )
        let index = editorView.viewStateIndex(id)
        if index >= 0:
          (saved.line, saved.column, saved.topLine, saved.detached) =
            editorView.viewStates[index].filePosition()
        result.tabs.add saved
        break

proc captureWorkflow(frontend: KosmoApplication): KosmoWorkflow =
  if frontend.isNil or frontend.xClosed:
    return
  let
    controller = frontend.dockController
    tabs = controller.editor.tabs()
  if frontend.hasFileBrowser():
    result.roots = frontend.fileTree.rootPaths
    result.sidebarCollapsed = frontend.splitView.isPaneCollapsed(0)
    result.sidebarWidth = (
      if result.sidebarCollapsed: frontend.documentView.fileTreeWidth
      else: frontend.splitView.positionOfDivider(0)
    )
    result.searchSelected = frontend.sidebarTabs.selectedIndex == 1
  for host in controller.hosts:
    var pane = controller.capturePane(host.workspace.rootView(), tabs)
    if pane.hasFiles():
      let frame = host.window.frame()
      result.windows.add WorkflowWindow(
        x: frame.origin.x,
        y: frame.origin.y,
        width: frame.size.width,
        height: frame.size.height,
        pane: move(pane),
      )

proc saveWorkflow*(frontend: KosmoApplication, path: string, replace = false) =
  ## Save the current project's file tabs and layout. Never writes their contents.
  frontend.captureWorkflow().writeWorkflow(path, replace)

proc rememberWorkflow(frontend: KosmoApplication): bool =
  let
    manager = frontend.xWindowManager{}
    path = lastWorkflowPath(manager.configPath)
  if path.len == 0:
    return
  try:
    let workflow = frontend.captureWorkflow()
    if workflow.windows.len == 0:
      return
    workflow.writeWorkflow(path, replace = true)
    result = true
  except CatchableError as error:
    stderr.writeLine("Could not save Kosmo's last workflow. " & error.msg)

proc restorePane(
    controller: KosmoDockController,
    group: KosmoEditorGroup,
    pane: WorkflowPane,
    buffers: Table[string, KosmoBufferId],
    active: var KosmoEditorGroup,
) =
  if pane.children.len > 0:
    # Build siblings before descendants. Splitting a child first could turn
    # the next split into a child of that child.
    let position = (if pane.horizontal: nimkit.dpRight else: nimkit.dpBottom)
    var
      groups = @[group]
      state: nimkit.SplitViewState
    for child in pane.children:
      if state.fractions.len > 0:
        let next = controller.newEditorGroup(group.workspace, group.window, [])
        if not group.workspace.splitPanel(groups[^1].panel, next.panel, position):
          raise newException(ValueError, "Could not restore a saved editor split.")
        groups.add next
      state.fractions.add child.weight
    let split = nimkit.SplitView(group.panel.superview())
    for index, child in pane.children:
      controller.restorePane(groups[index], child, buffers, active)
    split.restoreState(state)
    return

  let view = group.editorView
  view.bufferIds.setLen(0)
  view.viewStates.setLen(0)
  view.selectedBufferId = none(KosmoBufferId)
  view.lastTabs.setLen(0)
  group.tabOrder.setLen(0)
  for tab in pane.tabs:
    let id = buffers[tab.path]
    if id in view.bufferIds:
      continue
    view.bufferIds.add id
    group.tabOrder.add id.tabIdentifier
    view.viewStates.add initKosmoEditorViewState(
      id, tab.line, tab.column, tab.topLine, tab.detached
    )
    if tab.source:
      view.markdownSyntaxBufferIds.add id
    if tab.selected or view.selectedBufferId.isNone:
      view.selectedBufferId = some(id)
  # The editor initially projects the last opened file. Do not copy its
  # position over the saved position for this pane when activating the tab.
  if controller.projectedEditorView.target == view:
    controller.projectedEditorView.clear()
  controller.activatePaneTab(
    group, view.selectedBufferId.get.tabIdentifier, focus = false
  )
  if active.isNil or pane.active:
    active = group

proc restoreWindows(
    frontend: KosmoApplication,
    workflow: KosmoWorkflow,
    buffers: Table[string, KosmoBufferId],
) =
  let controller = frontend.dockController
  var active: KosmoEditorGroup
  for index, saved in workflow.windows:
    let frame = nimkit.rect(saved.x, saved.y, saved.width, saved.height)
    if index == 0:
      frontend.window.setFrame(frame)
      controller.restorePane(controller.groups[0], saved.pane, buffers, active)
    else:
      let
        host = controller.newDetachedHost(frame)
        group = controller.newEditorGroup(
          host.workspace, host.window, [], addToWorkspace = true
        )
      controller.restorePane(group, saved.pane, buffers, active)
      host.window.setContentView(host.contentView)
      frontend.application.addWindow(host.window)
      if frontend.application.isRunning():
        frontend.application.activateWindow(host.window)
  frontend.show()
  if frontend.hasFileBrowser():
    # Set the divider after the first layout and before collapsing the sidebar.
    # This also restores its width when the user expands it later.
    frontend.contentView.layoutSubtreeIfNeeded()
    if workflow.sidebarWidth > 0:
      frontend.splitView.setPositionOfDivider(0, workflow.sidebarWidth)
      frontend.documentView.fileTreeWidth = workflow.sidebarWidth
    discard frontend.sidebarTabs.trySelect(int(workflow.searchSelected))
    frontend.splitView.setPaneCollapsed(0, workflow.sidebarCollapsed)
    frontend.syncSidebarButtons()
  discard controller.focusGroup(active)

proc openWorkflow*(
    manager: KosmoWindowManager, path: string, monitorsGitStatus = true
): KosmoApplication {.discardable.} =
  ## Reopen saved files in a new project window. Missing files and folders
  ## are skipped. Invalid or empty workflows leave the current windows alone.
  var
    workflow = readWorkflow(path)
    roots: seq[string]
    skipped: seq[string]
    firstFile: string
  for root in workflow.roots:
    if dirExists(root):
      roots.add root
    else:
      skipped.add root
  workflow.retainFiles do(file: string) -> bool:
    if fileExists(file):
      if firstFile.len == 0:
        firstFile = file
      return true
    if file notin skipped:
      skipped.add file
  if workflow.windows.len == 0:
    raise newException(IOError, "None of the workflow's files are available.")

  let
    initial = (if roots.len > 0: roots[0] else: firstFile)
    frontend = newKosmoApplication(manager, initial, roots.len > 0, monitorsGitStatus)
  try:
    for index in 1 ..< roots.len:
      discard frontend.openPath(roots[index])
    let editor = frontend.dockController.editor
    var buffers: Table[string, KosmoBufferId]
    workflow.retainFiles do(file: string) -> bool:
      if file in buffers:
        return true
      if editor.openFile(file).loaded:
        let id = editor.captureViewState().bufferId
        if id.isSome:
          buffers[file] = id.get
          return true
      if file notin skipped:
        skipped.add file
    if workflow.windows.len == 0:
      raise newException(IOError, "Kosmo could not open any of the workflow's files.")
    frontend.restoreWindows(workflow, buffers)
    if skipped.len > 0:
      frontend.statusLabel.text = "Skipped " & $skipped.len & " unavailable paths"
      frontend.statusLabel.toolTip = skipped.join("\n")
    result = frontend
  finally:
    if result.isNil:
      manager.unregister(frontend)
      frontend.close()

proc resumeLastWorkflow*(
    manager: KosmoWindowManager, monitorsGitStatus = true
): KosmoApplication {.discardable.} =
  ## Resume the most recently closed project that contained saved files.
  let path = lastWorkflowPath(manager.configPath)
  if path.len == 0 or not fileExists(path):
    raise newException(IOError, "No previous workflow is available.")
  manager.openWorkflow(path, monitorsGitStatus)

proc workflowDirectory(manager: KosmoWindowManager): string =
  if manager.configPath.len == 0:
    return getCurrentDir()
  result = manager.configPath.parentDir() / "workflows"
  createDir(result)

proc chooseWorkflow(frontend: KosmoApplication, saving: bool): string =
  let
    manager = frontend.xWindowManager{}
    directory = manager.workflowDirectory()
  if saving:
    let panel = nimkit.newSavePanel()
    defer:
      panel.window.close()
    panel.window.title = "Save Workflow As"
    panel.message =
      "Save the layout and paths to files on disk. Unsaved text is excluded."
    panel.allowedFileTypes = @[KosmoWorkflowExtension]
    panel.directoryUrl = directory
    panel.nameFieldStringValue = "Workflow"
    centerWindowOnWindow(panel.window, frontend.window)
    frontend.window.addChildWindow(panel.window)
    if frontend.application.runModal(panel) == nimkit.PanelResponseOk:
      return nimkit.filePathFromUrl(panel.selectedUrl())
  else:
    let panel = nimkit.newOpenPanel()
    defer:
      panel.window.close()
    panel.window.title = "Open Workflow"
    panel.message = "Choose a saved workflow to open in a new window."
    panel.allowedFileTypes = @[KosmoWorkflowExtension]
    panel.directoryUrl = directory
    centerWindowOnWindow(panel.window, frontend.window)
    frontend.window.addChildWindow(panel.window)
    if frontend.application.runModal(panel) == nimkit.PanelResponseOk:
      return nimkit.filePathFromUrl(panel.selectedUrl())

proc performWorkflowAction(manager: KosmoWindowManager, identifier: string) =
  let frontend = manager.activeFrontend()
  if frontend.isNil:
    return
  try:
    if identifier == KosmoResumeWorkflowAction:
      discard manager.resumeLastWorkflow()
      return
    let
      saving = identifier == KosmoSaveWorkflowAction
      path = frontend.chooseWorkflow(saving)
    if path.len == 0:
      return
    if not saving:
      discard manager.openWorkflow(path)
      return
    let replace = fileExists(path)
    if replace:
      let alert = nimkit.newAlert(
        "Replace " & path.extractFilename() & "?",
        "This will replace the previous workflow.",
        buttons = ["Replace", "Cancel"],
      )
      defer:
        alert.window.close()
      frontend.window.addChildWindow(alert.window)
      if frontend.application.runModal(alert) != nimkit.PanelResponseOk:
        return
    frontend.saveWorkflow(path, replace)
    frontend.statusLabel.text = "Saved " & path.extractFilename()
  except CatchableError as error:
    let alert = nimkit.newAlert("Could not complete the workflow action", error.msg)
    defer:
      alert.window.close()
    frontend.window.addChildWindow(alert.window)
    discard frontend.application.runModal(alert)
