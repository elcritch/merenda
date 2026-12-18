import std/[options, os, strutils, tempfiles, times, unicode, unittest]

import figdraw

import merenda/nimkit
import merenda/nimkit/mainthread
import merenda/services/git/status
import merenda/kosmo/kosmo
import merenda/services/filesystem/workspacefiles
import fixtures/ui

func center(bounds: Rect): Point =
  initPoint(
    bounds.origin.x + bounds.size.width / 2.0'f32,
    bounds.origin.y + bounds.size.height / 2.0'f32,
  )

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

proc renderedTextStartingWith(view: View, prefix: string): string =
  let renders = buildRenders(view)
  if DefaultDrawLevel notin renders:
    return
  for node in renders[DefaultDrawLevel].nodes:
    if node.kind == nkText:
      let text = node.renderedText()
      if text.startsWith(prefix):
        return text

proc rendersFill(view: View, fillValue: Fill, level = DefaultDrawLevel): bool =
  let renders = buildRenders(view)
  if level notin renders:
    return
  for node in renders[level].nodes:
    if node.kind == nkRectangle and node.fill == fillValue:
      return true

proc rendersTextWithColor(
    view: View, text: string, textColor: Color, level = DefaultDrawLevel
): bool =
  let renders = buildRenders(view)
  if level notin renders:
    return
  for node in renders[level].nodes:
    if node.kind == nkText and node.renderedText() == text:
      for spanColor in node.textLayout.spanColors:
        if spanColor.kind == flColor and spanColor.color == textColor.rgba:
          return true

suite "Kosmo file tree interactions":
  test "Git status updates keep the open branch menu stable until selection":
    let
      root = createTempDir("kosmo-branch-menu-reuse-", "")
      tree = newFileTree(root)
      panel = newFileBrowserPanel(tree)
      window = newWindow("Git branch refresh", rect(0, 0, 640, 320))
      menu = panel.branchButton.menu()
    defer:
      window.close()
      removeDir(root)
    window.setContentView(panel)
    var snapshot = GitStatusSnapshot(
      rootPath: root, isRepository: true, branch: "main", branches: @["main", "feature"]
    )
    tree.applyGitStatus(snapshot)
    require menu.len == 3
    let feature = menu[1]

    snapshot.entries = @[GitStatusEntry(path: "edited.nim", workTreeCode: 'M')]
    tree.applyGitStatus(snapshot)
    check menu[1] == feature

    var selectedBranch: string
    panel.onSelectBranch = proc(root, branch: string) =
      selectedBranch = branch
    panel.branchButton.openPopup()
    require panel.branchButton.popupOpen()
    require panel.branchButton.dispatchPopupKeyDown(KeyEvent(key: keyArrowDown))
    snapshot.branches.insert("another", 1)
    tree.applyGitStatus(snapshot)
    check menu[1] == feature
    require panel.branchButton.dispatchPopupKeyDown(KeyEvent(key: keyEnter))
    check selectedBranch == "feature"
    check not panel.branchButton.popupOpen()
    require menu.len == 4
    check menu[1].title == "another"

  test "branch selector switches directly and shows update and alternate actions":
    let root = createTempDir("kosmo-branch-selector-", "")
    let tree = newFileTree(root)
    let panel = newFileBrowserPanel(tree)
    let window = newWindow("Git branches", rect(0, 0, 680, 320))
    let content = newView(frame = rect(0, 0, 680, 320))
    defer:
      window.close()
      removeDir(root)
    panel.frame = rect(0, 0, 240, 320)
    content.addSubview(panel)
    window.setContentView(content)
    window.setAppearance(initAppearance(initSeafoamDarkTheme()))
    let appearance = window.effectiveAppearance()
    check panel.branchButton.hidden
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: root,
        isRepository: true,
        branch: "main",
        branches: @["main", "feature"],
      )
    )
    panel.layoutSubtreeIfNeeded()
    check not panel.branchButton.hidden
    check panel.branchButton.title == "main"
    check panel.branchButton.frame().maxY <= tree.frame().minY
    require panel.branchButton.menu().items().len == 3
    check panel.branchButton.menu()[0].state == bsOn
    check panel.branchButton.menu()[1].title == "feature"
    var selectedRoot, selectedBranch: string
    panel.onSelectBranch = proc(root, branch: string) =
      selectedRoot = root
      selectedBranch = branch
    panel.branchButton.openPopup()
    let popup = content.popupIn()
    require not popup.isNil
    let index = popup.choiceIndex("feature")
    require index >= 0
    let itemBounds = popup.popupListItemRect(popup.bounds(), index)
    check window.clickAt(popup.pointToWindow(itemBounds.center()))
    check selectedRoot == root
    check selectedBranch == "feature"

    var updatedBranch: string
    var updateAction: GitRepositoryAction
    var updateCalls = 0
    panel.onUpdateRepository = proc(root, branch: string, action: GitRepositoryAction) =
      check root == tree.rootPath
      updatedBranch = branch
      updateAction = action
      inc updateCalls
    require window.makeFirstResponder(panel.branchButton)
    panel.branchButton.openPopup()
    let branchPopup = content.popupIn()
    require not branchPopup.isNil
    let menuStyle = appearance.resolveRowItemStyle(controlStyle(srComboBoxItem))
    check branchPopup.rendersTextWithColor(
      "Repository", menuStyle.text.color, PopupDrawLevel
    )
    let updateIndex = branchPopup.choiceIndex("Repository")
    require updateIndex >= 0
    check branchPopup.itemHasSubmenu(updateIndex)
    check not branchPopup.itemHasSubmenu(index)
    require window.dispatchFlagsChanged(KeyEvent(modifiers: {kmOption}))
    check branchPopup.itemHasSubmenu(index)
    require window.dispatchFlagsChanged(KeyEvent())
    check not branchPopup.itemHasSubmenu(index)
    check branchPopup.itemHasSubmenu(updateIndex)
    require window.dispatchFlagsChanged(KeyEvent(modifiers: {kmOption}))
    let branchBounds = branchPopup.popupListItemRect(branchPopup.bounds(), index)
    require window.clickAt(branchPopup.pointToWindow(branchBounds.center()))
    let branchActions = panel.branchButton.activeSubmenuButton()
    require not branchActions.isNil
    check branchActions.popupOpen()
    discard window.dispatchFlagsChanged(KeyEvent())
    require window.dispatchKeyDown(KeyEvent(key: keyEnd))
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    check updateCalls == 1
    check updatedBranch == "feature"
    check updateAction == GitRepositoryAction.UpdateBranch
    check not panel.branchButton.popupOpen()

    panel.branchButton.openPopup()
    let updatePopup = content.popupIn()
    require not updatePopup.isNil
    let updateBounds = updatePopup.popupListItemRect(updatePopup.bounds(), updateIndex)
    require window.mouseMovedAt(updatePopup.pointToWindow(updateBounds.center()))
    let updateActions = updatePopup.popupIn()
    require not updateActions.isNil
    let disabled = appearance.resolveRowItemStyle(controlStyle(srRowItem, {ssDisabled}))
    check updateActions.rendersTextWithColor(
      "Check Out Remote Branch", disabled.text.color, PopupDrawLevel
    )
    let separator =
      appearance.resolveRowItemStyle(controlStyle(srRowItem)).box.borderColor
    check updateActions.rendersFill(fill(separator), PopupDrawLevel)
    let pullIndex = updateActions.choiceIndex("Pull Current Branch (Fast-forward Only)")
    require pullIndex >= 0
    let pullBounds = updateActions.popupListItemRect(updateActions.bounds(), pullIndex)
    let pullPoint = updateActions.pointToWindow(pullBounds.center())
    check not panel.bounds().contains(panel.pointFromWindow(pullPoint))
    require window.clickAt(pullPoint)
    check updateCalls == 2
    check updateAction == GitRepositoryAction.PullCurrentBranch
    check updatedBranch == "main"
    check tree.removeRootPath(root)
    check panel.branchButton.hidden

  test "branch cleanup menus offer only eligible local branches for bulk review":
    let root = createTempDir("kosmo-branch-cleanup-menu-", "")
    defer:
      removeDir(root)
    let tree = newFileTree(root)
    let panel = newFileBrowserPanel(tree)
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: root,
        isRepository: true,
        branch: "main",
        cleanupBase: "main",
        branches: @["main", "done", "work", "linked"],
        branchInfo: @[
          GitBranchInfo(name: "main", head: "a", protected: true),
          GitBranchInfo(name: "done", head: "b", merged: true),
          GitBranchInfo(name: "work", head: "c"),
          GitBranchInfo(name: "linked", head: "d", merged: true, protected: true),
        ],
      )
    )
    let menu = panel.branchButton.menu()
    check menu[0].optionSubmenu().items()[^1].title == "Update from origin/main"
    check menu[1].optionSubmenu().items()[^1].title == "Clean Up Branch…"
    check menu[2].optionSubmenu().items()[^1].title == "Delete Branch…"
    check menu[3].optionSubmenu().items()[^1].title == "Update from origin/linked"
    let cleanupAll = menu[4].submenu().items()[^1]
    check cleanupAll.title == "Clean Up All…"
    var reviewed: seq[string]
    panel.onRemoveBranches = proc(
        target, base: string, branches: seq[GitBranchInfo], cleanup, bulk: bool
    ) =
      check target == root
      check base == "main"
      check cleanup and bulk
      for branch in branches:
        reviewed.add branch.name
    require cleanupAll.perform(nil)
    check reviewed == @["done"]

  test "worktree menus fetch the default branch and create or remove worktrees":
    let root = createTempDir("kosmo-worktree-menu-", "")
    defer:
      removeDir(root)
    let
      tree = newFileTree(root)
      panel = newFileBrowserPanel(tree)
      linked = GitWorktreeInfo(path: root & "-linked", head: "d", branch: "linked")
      parent = root.parentDir()
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: root,
        isRepository: true,
        branch: "work",
        cleanupBase: "main",
        branches: @["main", "work", "linked"],
        remoteBranches: @["origin/main", "origin/feature/remote", "upstream/linked"],
        worktrees: @[
          GitWorktreeInfo(
            path: root, head: "c", branch: "work", main: true, current: true
          ), linked,
        ],
      )
    )
    let menu = panel.branchButton.menu()
    require menu.items().len == 4
    check menu[0].textColor.isNone
    check menu[1].textColor.isNone
    require menu[2].textColor.isSome
    let window = newWindow("Worktree branches", rect(0, 0, 680, 320))
    defer:
      window.close()
    panel.frame = rect(0, 0, 240, 320)
    window.setContentView(panel)
    panel.branchButton.openPopup()
    let popup = panel.popupIn()
    require not popup.isNil
    check popup.rendersTextWithColor("linked", menu[2].textColor.get, PopupDrawLevel)
    check not popup.rendersTextWithColor("work", menu[2].textColor.get, PopupDrawLevel)
    panel.branchButton.closePopup()
    let repository = menu[3].submenu().items()
    check menu[3].title == "Repository"
    let fetch = repository[0]
    check fetch.title == "Fetch origin main:main"
    check fetch.enabled
    var updated: seq[(string, GitRepositoryAction)]
    panel.onUpdateRepository = proc(
        target, branch: string, action: GitRepositoryAction
    ) =
      updated.add (branch, action)
    require fetch.perform(nil)
    check updated == @[("main", GitRepositoryAction.UpdateBranch)]

    var requests: seq[GitWorktreeRequest]
    panel.onCreateWorktree = proc(target: string, request: GitWorktreeRequest) =
      check target == root
      requests.add request
    let
      mainCheckout = menu[0].optionSubmenu().items()[3]
      linkedCheckout = menu[2].optionSubmenu().items()[3]
    check mainCheckout.title == "Check Out in New Worktree…"
    check mainCheckout.enabled
    check not linkedCheckout.enabled
    let linkedActions = menu[2].optionSubmenu().items()
    check linkedActions[4].title == "Open Terminal Here"
    for actions in [menu[0].optionSubmenu(), menu[1].optionSubmenu()]:
      for item in actions.items():
        check item.title != "Open Terminal Here"
    var terminalDirectories: seq[string]
    panel.onOpenTerminal = proc(directory: string) =
      terminalDirectories.add directory
    require linkedActions[4].perform(nil)
    check terminalDirectories == @[linked.path]
    check not linkedActions[^2].enabled
    require mainCheckout.perform(nil)
    check requests[^1] ==
      GitWorktreeRequest(path: parent / root.lastPathPart() & "-main", branch: "main")

    let remoteItem = repository[2]
    check remoteItem.title == "Check Out Remote Branch"
    check remoteItem.enabled
    let remoteChoices = remoteItem.submenu().items()
    require remoteChoices.len == 1
    check remoteChoices[0].title == "origin/feature/remote"
    var checkedOut: seq[string]
    panel.onCheckOutRemoteBranch = proc(target, remoteBranch: string) =
      check target == root
      checkedOut.add remoteBranch
    require remoteChoices[0].perform(nil)
    check checkedOut == @["origin/feature/remote"]

    let newWorktree = repository[4]
    check newWorktree.title == "New Worktree…"
    require newWorktree.perform(nil)
    check requests[^1] == GitWorktreeRequest(base: "main", createBranch: true)
    check repository[^1].title == "Clean Up All…"

    let removal = linkedActions[^1]
    check removal.title == "Remove Worktree " & linked.path.lastPathPart() & "…"
    check removal.enabled
    for actions in [menu[0].optionSubmenu(), menu[1].optionSubmenu()]:
      for item in actions.items():
        check not item.title.startsWith("Remove Worktree")
    var removed: seq[GitWorktreeInfo]
    panel.onRemoveWorktree = proc(target: string, worktree: GitWorktreeInfo) =
      removed.add worktree
    require removal.perform(nil)
    check removed == @[linked]

  test "h j k l navigate the focused tree exactly like arrow keys":
    let root = createTempDir("kosmo-tree-navigation-", "")
    let folder = root / "folder"
    let nested = folder / "nested"
    let leaf = nested / "leaf.txt"
    let letterMatch = root / "j-match.txt"
    let lastFile = root / "z-last.txt"
    createDir(nested)
    for path in [leaf, letterMatch, lastFile]:
      writeFile(path, "test")
    let window = newWindow("Tree navigation", frame = rect(0, 0, 640, 400))
    let content = newView(frame = rect(0, 0, 640, 400))
    let letters = newFileTree(root, frame = rect(0, 0, 300, 400))
    let arrows = newFileTree(root, frame = rect(320, 0, 300, 400))
    defer:
      window.close()
      removeDir(root)
    content.addSubview(letters)
    content.addSubview(arrows)
    window.setContentView(content)
    for tree in [letters, arrows]:
      tree.expandItem(root)
      require tree.selectItemWithIdentifier(root)
    for (letter, arrow, text, expected) in [
      (keyK, keyArrowUp, "k", root),
      (keyJ, keyArrowDown, "j", folder),
      (keyL, keyArrowRight, "l", folder),
      (keyJ, keyArrowDown, "j", nested),
      (keyL, keyArrowRight, "l", nested),
      (keyJ, keyArrowDown, "j", leaf),
      (keyH, keyArrowLeft, "h", leaf),
      (keyL, keyArrowRight, "l", leaf),
      (keyK, keyArrowUp, "k", nested),
      (keyH, keyArrowLeft, "h", nested),
      (keyK, keyArrowUp, "k", folder),
      (keyH, keyArrowLeft, "h", folder),
      (keyJ, keyArrowDown, "j", letterMatch),
      (keyJ, keyArrowDown, "j", lastFile),
      (keyJ, keyArrowDown, "j", lastFile),
    ]:
      checkpoint(text & " -> " & expected)
      require window.makeFirstResponder(letters)
      let letterHandled =
        window.dispatchKeyDown(KeyEvent(key: letter, keyCode: letter.ord, text: text))
      require window.makeFirstResponder(arrows)
      let arrowHandled =
        window.dispatchKeyDown(KeyEvent(key: arrow, keyCode: arrow.ord))
      check letterHandled == arrowHandled
      check letters.selectedItemIdentifier() == expected
      check letters.selectedItemIdentifier() == arrows.selectedItemIdentifier()
      check letters.expandedItemIdentifiers() == arrows.expandedItemIdentifiers()
    require window.makeFirstResponder(letters)
    require letters.selectItemWithIdentifier(root)
    require window.dispatchKeyDown(
      KeyEvent(key: keyJ, keyCode: keyJ.ord, text: "J", modifiers: {kmShift})
    )
    check letters.selectedItemIdentifier() == letterMatch

  test "navigation letters remain text in the file filter":
    let root = createTempDir("kosmo-tree-filter-navigation-", "")
    writeFile(root / "hjkl.txt", "test")
    let tree = newFileTree(root)
    let panel = newFileBrowserPanel(tree)
    let window = newWindow("Tree filter navigation", frame = rect(0, 0, 320, 400))
    defer:
      window.close()
      removeDir(root)
    window.setContentView(panel)
    require panel.showFilter()
    for (key, text) in [(keyH, "h"), (keyJ, "j"), (keyK, "k"), (keyL, "l")]:
      require window.dispatchKeyDown(KeyEvent(key: key, keyCode: key.ord, text: text))
    check panel.filterField.text == "hjkl"
    check tree.filterText == "hjkl"
    check window.fieldEditorClient() == panel.filterField
    check tree.displayMode == FileTreeDisplayMode.VisibleFiles

  test "file hover shows paths relative to the closest project root":
    let
      workspace = createTempDir("kosmo-tree-tooltips-", "")
      first = workspace / "first"
      second = workspace / "second"
      folder = first / "source folder"
      firstFile = folder / "café.nim"
      secondFile = second / "other λ.txt"
    createDir(folder)
    createDir(second)
    writeFile(firstFile, "first")
    writeFile(secondFile, "second")
    let
      tree = newFileTree(first, frame = rect(20, 20, 280, 300))
      window = newWindow("File path tooltips", frame = rect(0, 0, 440, 360))
      root = newView()
    defer:
      window.close()
      tree.stopGitStatusMonitoring()
      removeDir(workspace)
    require tree.addRootPath(second)
    tree.expandItem(folder)
    root.addSubview(tree)
    window.setContentView(root)
    root.layoutSubtreeIfNeeded()

    for entry in [
      (path: firstFile, relative: "source folder" / "café.nim"),
      (path: secondFile, relative: "other λ.txt"),
    ]:
      let row = tree.rowForItem(entry.path)
      require row >= 0
      check tree.tooltipForItem(entry.path) == entry.relative
      let rowRect = tree.rowItemRect(row)
      require not rowRect.isEmpty
      discard window.mouseMovedAt(tree.pointToWindow(rowRect.center()))
      discard window.animationScheduler().tick(initDuration(milliseconds = 500))
      let renders = window.buildRenders()
      require TooltipDrawLevel in renders.layers
      var found = false
      for node in renders[TooltipDrawLevel].nodes:
        if node.kind == nkText and node.renderedText() == entry.relative:
          found = true
      check found

    require tree.addRootPath(folder)
    check tree.tooltipForItem(firstFile) == "café.nim"
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: first,
        isRepository: true,
        entries: @[GitStatusEntry(path: firstFile, state: gfsModified)],
      )
    )
    check tree.tooltipForItem(firstFile) == "café.nim\nModified"
    require tree.removeRootPath(folder)
    check tree.tooltipForItem(firstFile) == "source folder" / "café.nim" & "\nModified"
    discard window.mouseMovedAt(initPoint(400, 340))
    check TooltipDrawLevel notin window.buildRenders().layers

  test "display shortcuts are scoped to the focused file tree":
    let root = createTempDir("kosmo-browser-shortcuts-", "")
    createDir(root / "folder" / "nested")
    writeFile(root / "folder" / "nested" / "file.txt", "test")
    let
      tree = newFileTree(root)
      panel = newFileBrowserPanel(tree)
      window = newWindow("Browser shortcuts", rect(0, 0, 300, 400))
    defer:
      window.close()
      removeDir(root)
    check tree.displayMode == FileTreeDisplayMode.VisibleFiles
    check panel.scopeButton.title == "Visible Files"
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require window.makeFirstResponder(tree)
    for (key, expected) in [
      (keyF, FileTreeDisplayMode.VisibleFiles),
      (keyH, FileTreeDisplayMode.AllFiles),
      (keyH, FileTreeDisplayMode.VisibleFiles),
      (keyG, FileTreeDisplayMode.SourceControlChanges),
      (keyH, FileTreeDisplayMode.AllFiles),
      (keyG, FileTreeDisplayMode.SourceControlChanges),
      (keyA, FileTreeDisplayMode.AllFiles),
    ]:
      check window.dispatchKeyDown(
        KeyEvent(key: key, keyCode: key.ord, modifiers: {kmShift})
      )
      check tree.displayMode == expected
      check panel.scopeButton.title == expected.title()
      check panel.scopeButton.menu()[expected.ord].state == bsOn
    let expandKey = KeyEvent(key: keyE, keyCode: keyE.ord, modifiers: {kmShift})
    check window.dispatchKeyDown(expandKey)
    check tree.isItemExpanded(root)
    check tree.isItemExpanded(root / "folder")
    check tree.isItemExpanded(root / "folder" / "nested")
    check tree.rowForItem(root / "folder" / "nested" / "file.txt") >= 0
    check window.dispatchKeyDown(expandKey)
    check tree.expandedItemIdentifiers().len == 0
    check window.dispatchKeyDown(expandKey)
    check tree.isItemExpanded(root / "folder" / "nested")
    require panel.showFilter()
    for key in [keyH, keyG, keyF, keyA, keyE]:
      check not panel.performKeyEquivalent(
        KeyEvent(key: key, keyCode: key.ord, modifiers: {kmShift})
      )
      check tree.displayMode == FileTreeDisplayMode.AllFiles
      check tree.isItemExpanded(root / "folder" / "nested")
    panel.dismissFilter()
    let other = newTextField()
    panel.addSubview(other)
    require window.makeFirstResponder(other)
    check not panel.performKeyEquivalent(
      KeyEvent(key: keyG, keyCode: keyG.ord, modifiers: {kmShift})
    )
    check tree.displayMode == FileTreeDisplayMode.AllFiles

  test "Git status refresh redraws retained file rows":
    let
      root = createTempDir("merenda-kosmo-tree-git-redraw-", "")
      ignoredPath = root / "ignored.log"
    writeFile(ignoredPath, "ignored")
    let tree = newFileTree(root, frame = rect(0, 0, 300, 120))
    defer:
      removeFile(ignoredPath)
      removeDir(root)

    tree.displayMode = FileTreeDisplayMode.AllFiles
    discard buildRenders(tree)
    let originalColor = tree.outlineItemWithIdentifier(ignoredPath).decoration.color

    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: absolutePath(root),
        isRepository: true,
        entries: @[GitStatusEntry(path: ignoredPath, state: gfsIgnored)],
      )
    )

    let ignoredColor = tree.outlineItemWithIdentifier(ignoredPath).decoration.color
    require ignoredColor.isSome
    check ignoredColor != originalColor
    check tree.rendersTextWithColor("ignored.log", ignoredColor.get())

  test "hover input redraws the highlighted row":
    let
      root = createTempDir("merenda-kosmo-tree-hover-", "")
      filePath = root / "hover-target.txt"
    writeFile(filePath, "hover target")
    defer:
      removeFile(filePath)
      removeDir(root)

    let
      window = newWindow("Kosmo File Tree Hover", frame = rect(0, 0, 300, 120))
      tree = newFileTree(root, frame = rect(0, 0, 300, 120))
      hoverFill = fill(color(0.91, 0.23, 0.67, 1.0))
    var appearance = initAppearance()
    appearance[srRowItem, {ssHovered}, StyleFill] = hoverFill
    tree.appearance = appearance
    window.setContentView(tree)
    discard buildRenders(tree)

    let
      row = tree.rowForItem(filePath)
      rowRect = tree.rowItemRect(row)
      point = tree.pointToWindow(
        initPoint(rowRect.origin.x + 40.0'f32, rowRect.origin.y + 12.0'f32)
      )
    check not tree.rendersFill(hoverFill)
    check window.mouseMovedAt(point)
    check tree.highlightedIndex() == row
    check tree.rendersFill(hoverFill)

  test "wheel input lazily renders newly visible rows":
    let root = createTempDir("merenda-kosmo-tree-scroll-", "")
    var paths: seq[string]
    for index in 0 ..< 12:
      let path = root / align($index, 2, '0') & "-row.txt"
      writeFile(path, "row " & $index)
      paths.add path
    defer:
      for path in paths:
        removeFile(path)
      removeDir(root)

    let
      window = newWindow("Kosmo File Tree Scroll", frame = rect(0, 0, 300, 74))
      tree = newFileTree(root, frame = rect(0, 0, 300, 74))
    window.setContentView(tree)

    check tree.renderedTextStartingWith("00-row") == "00-row.txt"
    check window.scrollWheelAt(
      tree.pointToWindow(initPoint(40.0'f32, 40.0'f32)), deltaY = -3.0'f32
    )
    check tree.firstVisibleIndex() > 0
    let visibleName =
      tree.itemAtRow(tree.firstVisibleIndex()).identifier.extractFilename()
    check tree.renderedTextStartingWith(visibleName) == visibleName
    check tree.renderedTextStartingWith("00-row").len == 0

  test "filesystem refresh retains the fractional wheel-scrolled file list position":
    let root = createTempDir("merenda-kosmo-tree-refresh-scroll-", "")
    for index in 0 ..< 24:
      writeFile(root / align($index, 2, '0') & "-row.txt", "row " & $index)
    let
      window = newWindow("Kosmo File Tree Refresh", frame = rect(0, 0, 300, 98))
      tree = newFileTree(root, frame = rect(0, 0, 300, 98))
      selectedPath = root / "00-row.txt"
      createdPath = root / "zz-created.txt"
    defer:
      window.close()
      tree.workspaceFiles.close()
      removeDir(root)
    window.setContentView(tree)
    require tree.workspaceFiles.waitForFiles()

    let selectedRect = tree.rowItemRect(tree.rowForItem(selectedPath))
    require window.clickAt(
      tree.pointToWindow(
        initPoint(selectedRect.minX + 40.0'f32, selectedRect.minY + 12.0'f32)
      )
    )
    check tree.selectedItemIdentifier() == selectedPath
    require window.scrollWheelAt(
      tree.pointToWindow(initPoint(40.0'f32, 40.0'f32)), deltaY = -8.5'f32
    )
    let scrolledOffset = tree.scrollView().contentOffset()
    require scrolledOffset.y == 8.5'f32 * tree.rowHeight()

    writeFile(createdPath, "created")
    tree.refresh()
    check tree.scrollView().contentOffset() == scrolledOffset
    require tree.workspaceFiles.waitForFiles(timeoutMilliseconds = 60_000)
    require tree.rowForItem(createdPath) >= 0
    check tree.scrollView().contentOffset() == scrolledOffset

  test "Git refresh leaves a partially visible selected file in place":
    let root = createTempDir("merenda-kosmo-tree-git-scroll-", "")
    for index in 0 ..< 24:
      writeFile(root / align($index, 2, '0') & "-row.txt", "row " & $index)
    let
      window = newWindow("Kosmo File Tree Git Refresh", frame = rect(0, 0, 300, 98))
      tree = newFileTree(root, frame = rect(0, 0, 300, 98))
      selectedPath = root / "07-row.txt"
    defer:
      window.close()
      tree.workspaceFiles.close()
      removeDir(root)
    window.setContentView(tree)
    require tree.workspaceFiles.waitForFiles()
    tree.selectedItemIdentifier = selectedPath
    let
      selectedRow = tree.rowForItem(selectedPath)
      scrolledOffset =
        initPoint(0.0'f32, (selectedRow.float32 + 0.5'f32) * tree.rowHeight())
    tree.scrollView().contentOffset = scrolledOffset
    require tree.selectedItemIdentifier() == selectedPath
    require tree.firstVisibleIndex() == selectedRow

    for state in [gfsModified, gfsAdded, gfsModified]:
      tree.applyGitStatus(
        GitStatusSnapshot(
          rootPath: absolutePath(root),
          isRepository: true,
          entries: @[GitStatusEntry(path: selectedPath, state: state)],
        )
      )
      discard buildRenders(tree)
      check tree.selectedItemIdentifier() == selectedPath
      check tree.scrollView().contentOffset() == scrolledOffset

  test "filesystem refresh anchors visible files when earlier rows change":
    let root = createTempDir("merenda-kosmo-tree-refresh-anchor-", "")
    for index in 0 ..< 24:
      writeFile(root / align($index, 2, '0') & "-row.txt", "row " & $index)
    let
      tree = newFileTree(root, frame = rect(0, 0, 300, 98))
      selectedPath = root / "07-row.txt"
      createdPath = root / "00-created.txt"
    defer:
      tree.workspaceFiles.close()
      removeDir(root)
    require tree.workspaceFiles.waitForFiles(timeoutMilliseconds = 60_000)
    tree.selectedItemIdentifier = selectedPath
    discard buildRenders(tree)
    let offset = initPoint(
      0.0'f32, (tree.rowForItem(selectedPath).float32 + 0.5'f32) * tree.rowHeight()
    )
    tree.scrollView().contentOffset = offset
    let nextRowY = tree.rowItemRect(tree.rowForItem(selectedPath) + 1).origin.y
    require nextRowY > 0.0'f32

    writeFile(createdPath, "created")
    tree.refresh()
    check tree.selectedItemIdentifier() == selectedPath
    check tree.scrollView().contentOffset().y == offset.y + tree.rowHeight()
    check tree.rowItemRect(tree.rowForItem(selectedPath) + 1).origin.y == nextRowY
    require tree.workspaceFiles.waitForFiles(timeoutMilliseconds = 60_000)
    discard buildRenders(tree)
    check tree.selectedItemIdentifier() == selectedPath
    check tree.scrollView().contentOffset().y == offset.y + tree.rowHeight()
    check tree.rowItemRect(tree.rowForItem(selectedPath) + 1).origin.y == nextRowY

    removeFile(createdPath)
    tree.refresh()
    require tree.workspaceFiles.waitForFiles(timeoutMilliseconds = 60_000)
    discard buildRenders(tree)
    check tree.selectedItemIdentifier() == selectedPath
    check tree.scrollView().contentOffset() == offset
    check tree.rowItemRect(tree.rowForItem(selectedPath) + 1).origin.y == nextRowY

  test "display scopes retain folders leading to visible and changed files":
    let
      root = createTempDir("merenda-kosmo-tree-scope-", "")
      folder = root / "source"
      hiddenFolder = root / ".cache"
      visibleFile = root / "README.md"
      hiddenFile = root / ".env"
      changedFile = folder / "changed.nim"
      hiddenNestedFile = hiddenFolder / "generated.txt"
      removedFolder = root / "removed"
      deletedFile = removedFolder / "old.nim"
      unicodeDeletedFile = removedFolder / "École.nim"
    createDir(folder)
    createDir(hiddenFolder)
    writeFile(visibleFile, "visible")
    writeFile(hiddenFile, "hidden")
    writeFile(changedFile, "changed")
    writeFile(hiddenNestedFile, "hidden nested")
    defer:
      removeFile(visibleFile)
      removeFile(hiddenFile)
      removeFile(changedFile)
      removeFile(hiddenNestedFile)
      removeDir(folder)
      removeDir(hiddenFolder)
      removeDir(root)

    let tree = newFileTree(root)
    check tree.displayMode == FileTreeDisplayMode.VisibleFiles
    check tree.rowForItem(hiddenFile) < 0
    check tree.rowForItem(hiddenFolder) < 0
    tree.displayMode = FileTreeDisplayMode.AllFiles
    check tree.rowForItem(hiddenFile) >= 0
    check tree.rowForItem(hiddenFolder) >= 0

    tree.displayMode = FileTreeDisplayMode.VisibleFiles
    check tree.rowForItem(visibleFile) >= 0
    check tree.rowForItem(hiddenFile) < 0
    check tree.rowForItem(hiddenFolder) < 0

    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: absolutePath(root),
        isRepository: true,
        entries: @[
          GitStatusEntry(path: changedFile, state: gfsModified),
          GitStatusEntry(path: deletedFile, state: gfsDeleted),
          GitStatusEntry(path: unicodeDeletedFile, state: gfsDeleted),
        ],
      )
    )
    tree.displayMode = FileTreeDisplayMode.SourceControlChanges
    check tree.rowForItem(visibleFile) < 0
    check tree.rowForItem(folder) >= 0
    check tree.rowForItem(removedFolder) >= 0
    tree.expandItem(folder)
    tree.expandItem(removedFolder)
    check tree.rowForItem(changedFile) >= 0
    check tree.rowForItem(deletedFile) >= 0
    check tree.outlineItemWithIdentifier(deletedFile).decoration.badge == "D"
    tree.filterText = "éCOLE"
    check tree.rowForItem(removedFolder) >= 0
    check tree.rowForItem(unicodeDeletedFile) >= 0
    check tree.rowForItem(deletedFile) < 0
    tree.filterText = ""

  test "visible scope excludes ignored paths and refreshes cached searches":
    let
      root = createTempDir("merenda-kosmo-tree-ignored-", "")
      ignoredFolder = root / "build"
      ignoredFile = root / "needle.log"
      ignoredChild = ignoredFolder / "needle.nim"
      visibleFolder = root / "source"
      visibleFile = visibleFolder / "needle.nim"
    defer:
      removeDir(root)
    createDir(ignoredFolder)
    createDir(visibleFolder)
    for path in [ignoredFile, ignoredChild, visibleFile]:
      writeFile(path, "content")
    let tree = newFileTree(root)
    defer:
      tree.workspaceFiles.close()
    tree.displayMode = FileTreeDisplayMode.VisibleFiles
    tree.filterText = "needle"
    check tree.rowForItem(ignoredChild) >= 0
    check tree.rowForItem(ignoredFile) >= 0

    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: absolutePath(root),
        isRepository: true,
        entries: @[
          GitStatusEntry(path: ignoredFolder, state: gfsIgnored),
          GitStatusEntry(path: ignoredFile, state: gfsIgnored),
        ],
      )
    )
    check tree.rowForItem(ignoredFolder) < 0
    check tree.rowForItem(ignoredChild) < 0
    check tree.rowForItem(ignoredFile) < 0
    check tree.rowForItem(visibleFolder) >= 0
    check tree.rowForItem(visibleFile) >= 0

    tree.displayMode = FileTreeDisplayMode.AllFiles
    check tree.rowForItem(ignoredChild) >= 0
    check tree.rowForItem(ignoredFile) >= 0
    tree.displayMode = FileTreeDisplayMode.VisibleFiles
    tree.filterText = ""
    check tree.rowForItem(ignoredFolder) < 0
    check tree.rowForItem(ignoredFile) < 0
    tree.filterText = "needle"
    tree.applyGitStatus(
      GitStatusSnapshot(rootPath: absolutePath(root), isRepository: true)
    )
    check tree.rowForItem(ignoredFolder) >= 0
    check tree.rowForItem(ignoredChild) >= 0
    check tree.rowForItem(ignoredFile) >= 0

  test "double clicking a deleted ancestor folder toggles it":
    let
      root = createTempDir("merenda-kosmo-tree-deleted-folder-", "")
      removedFolder = root / "removed"
      deletedFile = removedFolder / "old.nim"
      window = newWindow("Kosmo Deleted Folder", frame = rect(0, 0, 300, 120))
      tree = newFileTree(root, frame = rect(0, 0, 300, 120))
    defer:
      window.close()
      removeDir(root)

    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: absolutePath(root),
        isRepository: true,
        entries: @[GitStatusEntry(path: deletedFile, state: gfsDeleted)],
      )
    )
    tree.displayMode = FileTreeDisplayMode.SourceControlChanges
    window.setContentView(tree)
    let
      rowRect = tree.rowItemRect(tree.rowForItem(removedFolder))
      point = tree.pointToWindow(
        initPoint(
          rowRect.origin.x + rowRect.size.width * 0.5'f32,
          rowRect.origin.y + rowRect.size.height * 0.5'f32,
        )
      )
    check window.mouseDownAt(point, clickCount = 2)
    check window.mouseUpAt(point, clickCount = 2)
    check tree.isItemExpanded(removedFolder)
    check tree.rowForItem(deletedFile) >= 0

  test "changed-file filtering preserves every overlapping root hierarchy":
    let
      root = createTempDir("merenda-kosmo-tree-overlapping-roots-", "")
      nestedRoot = root / "source"
      changedFile = nestedRoot / "changed.nim"
    createDir(nestedRoot)
    writeFile(changedFile, "changed")
    defer:
      removeFile(changedFile)
      removeDir(nestedRoot)
      removeDir(root)

    let tree = newFileTree(root)
    check tree.addRootPath(nestedRoot)
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: absolutePath(root),
        isRepository: true,
        entries: @[GitStatusEntry(path: changedFile, state: gfsModified)],
      )
    )
    tree.displayMode = FileTreeDisplayMode.SourceControlChanges
    tree.filterText = "changed"

    var
      nestedUnderOuter = false
      fileUnderOuter = false
    for row in 0 ..< tree.rowCount():
      let identifier = tree.itemIdentifierForRow(row)
      if identifier == nestedRoot and tree.levelForRow(row) == 1:
        nestedUnderOuter = true
      elif identifier == changedFile and tree.levelForRow(row) == 2:
        fileUnderOuter = true
    check nestedUnderOuter
    check fileUnderOuter

  test "file filter expressions retain ancestors, display scopes, and recover from errors":
    let root = createTempDir("kosmo-file-filter-regex-", "")
    createDir(root / "src")
    for name in ["a.b", "axb", "λcat.nim"]:
      writeFile(root / "src" / name, "")
    let
      tree = newFileTree(root)
      panel = newFileBrowserPanel(tree)
      window = newWindow("File filter regex", frame = rect(0, 0, 320, 360))
    defer:
      window.close()
      tree.workspaceFiles.close()
      removeDir(root)
    require tree.workspaceFiles.waitForFiles(timeoutMilliseconds = 60_000)
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require panel.showFilter()
    require window.dispatchTextInput("a.b")
    check tree.rowForItem(root / "src" / "a.b") >= 0
    check tree.rowForItem(root / "src" / "axb") < 0
    let toggle = panel.buttonWithLabel("Use Reni regular expressions")
    require not toggle.isNil
    toggle.checkVisibleIn(panel)
    require window.clickAt(toggle.pointToWindow(initPoint(13, 13)))
    check tree.regularExpression
    check tree.rowForItem(root / "src" / "axb") >= 0
    panel.filterField.selectedRange = initTextRange(0, 3)
    require window.dispatchTextInput(r"(?<=λ)cat\.nim$")
    check tree.rowForItem(root / "src") >= 0
    check tree.rowForItem(root / "src" / "λcat.nim") >= 0
    check tree.rowForItem(root / "src" / "a.b") < 0
    panel.filterField.selectedRange = initTextRange(0, panel.filterField.text().runeLen)
    require window.dispatchTextInput("[")
    check tree.searchError().len > 0
    check tree.rowForItem(root / "src" / "λcat.nim") < 0
    panel.filterField.selectedRange = initTextRange(0, 1)
    require window.dispatchTextInput(r"\.nim$")
    check tree.searchError() == ""
    check tree.rowForItem(root / "src" / "λcat.nim") >= 0
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: root,
        isRepository: true,
        entries:
          @[GitStatusEntry(path: root / "src" / "deleted.nim", state: gfsDeleted)],
      )
    )
    tree.displayMode = FileTreeDisplayMode.SourceControlChanges
    check tree.rowForItem(root / "src" / "deleted.nim") >= 0
    check tree.rowForItem(root / "src" / "λcat.nim") < 0
    panel.dismissFilter()
    check toggle.hidden
    check tree.searchError() == ""

  test "live file filtering is case insensitive and restores expansion state":
    let
      root = createTempDir("merenda-kosmo-tree-filter-", "")
      folder = root / "source"
      hiddenFolder = root / ".cache"
      matchingFile = folder / "NeedleView.nim"
      otherFile = root / "other.txt"
      hiddenMatch = hiddenFolder / "needle-secret.txt"
    createDir(folder)
    createDir(hiddenFolder)
    writeFile(matchingFile, "match")
    writeFile(otherFile, "other")
    writeFile(hiddenMatch, "hidden match")
    defer:
      removeFile(matchingFile)
      removeFile(otherFile)
      removeFile(hiddenMatch)
      removeDir(folder)
      removeDir(hiddenFolder)
      removeDir(root)

    let tree = newFileTree(root)
    check not tree.isItemExpanded(folder)
    tree.filterText = "needLE"
    check tree.filterText == "needLE"
    check tree.isItemExpanded(folder)
    check tree.rowForItem(matchingFile) >= 0
    check tree.rowForItem(otherFile) < 0

    tree.displayMode = FileTreeDisplayMode.VisibleFiles
    check tree.rowForItem(matchingFile) >= 0
    check tree.rowForItem(hiddenFolder) < 0
    check tree.rowForItem(hiddenMatch) < 0

    tree.filterText = ""
    check not tree.isItemExpanded(folder)
    check tree.rowForItem(otherFile) >= 0

  test "search reveals matches beyond a capped folder listing":
    let root = createTempDir("merenda-kosmo-tree-listing-limit-", "")
    var paths: seq[string]
    for index in 0 ..< 6:
      let path = root / ("entry-" & $index & ".txt")
      writeFile(path, "entry")
      paths.add path
    let tree = newFileTree(root, directoryEntryLimit = 3)
    defer:
      tree.workspaceFiles.close()
      for path in paths:
        removeFile(path)
      removeDir(root)

    let listed = tree.workspaceFiles.entries(root)
    require listed.len == 3
    var omittedPath: string
    for path in paths:
      var listedPath: bool
      for entry in listed:
        if entry.path == path:
          listedPath = true
          break
      if not listedPath:
        omittedPath = path
        break
    require omittedPath.len > 0

    tree.filterText = omittedPath.extractFilename()
    check tree.rowForItem(omittedPath) >= 0

  test "file browser controls occupy expected rows and Cmd-F filters the tree":
    let
      root = createTempDir("merenda-kosmo-browser-controls-", "")
      matchingFile = root / "needle.txt"
      otherFile = root / "other.txt"
    writeFile(matchingFile, "match")
    writeFile(otherFile, "other")
    let
      tree = newFileTree(root)
      panel = newFileBrowserPanel(tree)
      window = newWindow("Kosmo File Browser Controls", rect(0, 0, 280, 320))
    defer:
      window.close()
      removeFile(matchingFile)
      removeFile(otherFile)
      removeDir(root)
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()

    check panel.scopeButton.title == "Visible Files"
    check panel.scopeButton.menu().items().len == 3
    check panel.scopeButton.menu()[0].title == "All Files"
    check panel.scopeButton.menu()[1].title == "Visible Files"
    check panel.scopeButton.menu()[2].title == "Changed Files"
    check panel.scopeButton.menu()[1].state == bsOn
    check panel.scopeButton.frame().minY >= panel.fileTree.frame().maxY
    check panel.filterField.hidden

    require window.makeFirstResponder(tree)
    check window.dispatchKeyDown(
      KeyEvent(key: keyF, keyCode: keyF.ord, modifiers: shortcutModifiers())
    )
    check not panel.filterField.hidden
    check window.fieldEditorClient() == panel.filterField
    check panel.filterField.frame().maxY <= panel.fileTree.frame().minY
    require window.makeFirstResponder(tree)
    let filterBounds = panel.filterField.bounds()
    let filterPoint = panel.filterField.pointToWindow(
      initPoint(
        filterBounds.origin.x + filterBounds.size.width * 0.5'f32,
        filterBounds.origin.y + filterBounds.size.height * 0.5'f32,
      )
    )
    check window.mouseDownAt(filterPoint)
    discard window.mouseUpAt(filterPoint)
    check window.fieldEditorClient() == panel.filterField
    check window.dispatchTextInput("needle")
    check tree.filterText == "needle"
    check tree.rowForItem(matchingFile) >= 0
    check tree.rowForItem(otherFile) < 0

    check window.dispatchKeyDown(KeyEvent(key: keyEscape, keyCode: keyEscape.ord))
    check panel.filterField.hidden
    check tree.filterText.len == 0
    check window.firstResponder() == tree

    panel.scopeButton.popupPresentation = ppInline
    let scopeBounds = panel.scopeButton.bounds()
    check window.clickAt(
      panel.scopeButton.pointToWindow(
        initPoint(
          scopeBounds.origin.x + scopeBounds.size.width * 0.5'f32,
          scopeBounds.origin.y + scopeBounds.size.height * 0.5'f32,
        )
      )
    )
    check panel.scopeButton.popupOpen()
    let popup = panel.popupIn()
    require not popup.isNil
    let changedIndex = popup.choiceIndex("Changed Files")
    require changedIndex >= 0
    let itemBounds = popup.popupListItemRect(popup.bounds(), changedIndex)
    check window.clickAt(
      popup.pointToWindow(
        initPoint(
          itemBounds.origin.x + itemBounds.size.width * 0.5'f32,
          itemBounds.origin.y + itemBounds.size.height * 0.5'f32,
        )
      )
    )
    check tree.displayMode == FileTreeDisplayMode.SourceControlChanges
    check panel.scopeButton.title == "Changed Files"
    check panel.scopeButton.toolTip == "Changed Files"
    check panel.scopeButton.accessibilityValue() == "Changed Files"
    check panel.scopeButton.menu()[2].state == bsOn

    for mode in [
      FileTreeDisplayMode.AllFiles, FileTreeDisplayMode.VisibleFiles,
      FileTreeDisplayMode.SourceControlChanges, FileTreeDisplayMode.AllFiles,
    ]:
      panel.scopeButton.openPopup()
      let scopePopup = panel.popupIn()
      require not scopePopup.isNil
      let choice = scopePopup.choiceIndex(mode.title())
      require choice >= 0
      let choiceBounds = scopePopup.popupListItemRect(scopePopup.bounds(), choice)
      check window.clickAt(
        scopePopup.pointToWindow(
          initPoint(
            choiceBounds.origin.x + choiceBounds.size.width * 0.5'f32,
            choiceBounds.origin.y + choiceBounds.size.height * 0.5'f32,
          )
        )
      )
      check tree.displayMode == mode
      check panel.scopeButton.title == mode.title()
      for index, item in panel.scopeButton.menu().items():
        check item.state == (if item.title == mode.title(): bsOn else: bsOff)
      if mode != FileTreeDisplayMode.SourceControlChanges:
        check tree.rowForItem(otherFile) >= 0

suite "Kosmo file browser item actions":
  test "secondary click activates the window containing the file tree":
    let
      firstRoot = createTempDir("kosmo-context-first-", "")
      secondRoot = createTempDir("kosmo-context-second-", "")
      app = newApplication("Kosmo Context Window Test")
      firstWindow = newWindow("First", frame = rect(0, 0, 400, 240))
      secondWindow = newWindow("Second", frame = rect(20, 20, 400, 240))
      firstContent = newView(frame = rect(0, 0, 400, 240))
      secondContent = newView(frame = rect(0, 0, 400, 240))
    defer:
      firstWindow.close()
      secondWindow.close()
      removeDir(firstRoot)
      removeDir(secondRoot)
    writeFile(firstRoot / "first.txt", "first")
    writeFile(secondRoot / "second.txt", "second")
    let
      firstTree = newFileTree(firstRoot, frame = rect(20, 20, 340, 180))
      secondTree = newFileTree(secondRoot, frame = rect(20, 20, 340, 180))
    firstContent.addSubview(firstTree)
    secondContent.addSubview(secondTree)
    firstWindow.setContentView(firstContent)
    secondWindow.setContentView(secondContent)
    firstContent.layoutSubtreeIfNeeded()
    secondContent.layoutSubtreeIfNeeded()
    app.addWindow(firstWindow)
    app.addWindow(secondWindow)
    app.activateWindow(firstWindow)

    require firstTree.workspaceFiles.waitForFiles()
    require secondTree.workspaceFiles.waitForFiles()
    let row = secondTree.rowForItem(secondRoot / "second.txt")
    require row >= 0
    let bounds = secondTree.rowItemRect(row)
    let point = secondTree.pointToWindow(initPoint(bounds.minX + 120, bounds.minY + 12))
    require secondWindow.rightMouseDownAt(point)
    check app.keyWindow() == secondWindow
    check not firstWindow.hasActiveTransientSession()
    check secondWindow.hasActiveTransientSession()
    check secondTree.menu().isOpen()
    check firstTree.menu().isNil
    require secondWindow.dispatchKeyDown(
      KeyEvent(key: keyEscape, keyCode: keyEscape.ord)
    )

  test "secondary click selects the clicked row and retains its action target":
    let root = createTempDir("kosmo-context-", "")
    defer:
      removeDir(root)
    writeFile(root / "one.txt", "one")
    writeFile(root / "two.txt", "two")
    let
      window = newWindow("Context", frame = rect(0, 0, 400, 240))
      tree = newFileTree(root, frame = rect(20, 20, 340, 180))
      content = newView(frame = rect(0, 0, 400, 240))
    defer:
      window.close()
    content.addSubview(tree)
    window.setContentView(content)
    var actions: seq[tuple[path: string, action: FileTreeItemAction]]
    tree.onItemAction = proc(path: string, action: FileTreeItemAction) =
      actions.add (path, action)
    content.layoutSubtreeIfNeeded()
    discard tree.selectItemWithIdentifier(root / "two.txt")
    let bounds = tree.rowItemRect(tree.rowForItem(root / "one.txt"))
    let point = tree.pointToWindow(initPoint(bounds.minX + 120, bounds.minY + 12))
    require window.rightMouseDownAt(point)
    check tree.selectedItemIdentifier() == root / "one.txt"
    let menu = tree.menu()
    require not menu.isNil
    check menu.isOpen()
    let expectedActions =
      @[ftiaRename, ftiaDelete, ftiaGitDiff, ftiaCopyFullPath, ftiaCopyRelativePath]
    require menu.items().len == expectedActions.len
    discard tree.selectItemWithIdentifier(root / "two.txt")
    for index, item in menu.items():
      check item.perform(window)
      check actions[^1] == (root / "one.txt", expectedActions[index])
    require window.dispatchKeyDown(KeyEvent(key: keyEscape, keyCode: keyEscape.ord))
    check not window.hasActiveTransientSession()
    discard window.rightMouseDownAt(tree.pointToWindow(initPoint(120, 170)))
    check tree.menu().isNil

  test "project root context menus retain the clicked root for removal":
    let
      root = createTempDir("kosmo-root-context-", "")
      nested = root / "nested"
      window = newWindow("Root Context", frame = rect(0, 0, 400, 240))
      tree = newFileTree(root, frame = rect(0, 0, 340, 180))
    createDir(nested)
    require tree.addRootPath(nested)
    defer:
      window.close()
      tree.stopGitStatusMonitoring()
      removeDir(root)
    window.setContentView(tree)
    var actions: seq[tuple[path: string, action: FileTreeItemAction]]
    tree.onItemAction = proc(path: string, action: FileTreeItemAction) =
      actions.add (path, action)
    tree.layoutSubtreeIfNeeded()
    let bounds = tree.rowItemRect(tree.rowForItem(root))
    require window.rightMouseDownAt(
      tree.pointToWindow(initPoint(bounds.minX + 120, bounds.minY + 12))
    )
    let menu = tree.menu()
    require not menu.isNil
    require menu.items().len == 7
    check not menu.items()[0].enabled
    check not menu.items()[1].enabled
    check menu.items()[^2].title == "Agent Sessions"
    let removeItem = menu.items()[^1]
    check removeItem.title == "Remove Project Root"
    check removeItem.enabled
    discard tree.selectItemWithIdentifier(nested)
    require removeItem.perform(window)
    check actions == @[(root, ftiaRemoveRoot)]
    require window.dispatchKeyDown(KeyEvent(key: keyEscape, keyCode: keyEscape.ord))

  test "revealing the active file opens the sidebar and scrolls to its nested row":
    let
      root = createTempDir("kosmo-reveal-active-file-", "")
      outer = root / "zz-outer"
      inner = outer / "inner"
      target = inner / "target.txt"
    for index in 0 ..< 40:
      createDir(root / ("folder-" & align($index, 2, '0')))
    createDir(inner)
    writeFile(target, "target")
    let frontend = newKosmoApplication(
      newApplication("Kosmo Reveal Active File"), root, monitorsGitStatus = false
    )
    defer:
      frontend.close()
      removeDir(root)
    let tree = frontend.fileTree
    require tree.workspaceFiles.waitForFiles()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    frontend.splitView.setPaneCollapsed(0, true)
    require frontend.openPath(target)
    require not tree.isItemExpanded(outer)

    require frontend.revealActiveFile()
    check not frontend.splitView.isPaneCollapsed(0)
    check tree.isItemExpanded(outer)
    check tree.isItemExpanded(inner)
    check tree.selectedItemIdentifier() == target
    let targetRow = tree.rowForItem(target)
    var visible: bool
    for row in tree.visibleRowSummaries():
      if row.index == targetRow:
        visible = true
    check visible

  test "copy path actions retain the clicked item and use its containing project root":
    let
      workspace = createTempDir("kosmo-copy-tree-path-", "")
      first = workspace / "first"
      second = workspace / "second"
      folder = first / "source folder"
      firstFile = folder / "café.nim"
      secondFile = second / "other λ.txt"
    createDir(folder)
    createDir(second)
    writeFile(firstFile, "first")
    writeFile(secondFile, "second")
    let frontend = newKosmoApplication(
      newApplication("Kosmo Copy Tree Path"), first, monitorsGitStatus = false
    )
    let
      pasteboard = generalPasteboard()
      previousProvider = pasteboard.provider
    pasteboard.provider = nil
    pasteboard.clearContents()
    defer:
      frontend.close()
      pasteboard.clearContents()
      pasteboard.provider = previousProvider
      removeDir(workspace)
    require frontend.openPath(second)
    let cases = @[
      (path: firstFile, relative: "source folder" / "café.nim"),
      (path: secondFile, relative: "other λ.txt"),
      (path: folder, relative: "source folder"),
      (path: first, relative: "."),
      (path: second, relative: "."),
    ]
    for entry in cases:
      let menu = frontend.fileTree.itemContextMenu(entry.path)
      discard frontend.fileTree.selectItemWithIdentifier(first)
      for action in [ftiaCopyFullPath, ftiaCopyRelativePath]:
        let item = menu.menuItemForAction("kosmo.fileTree." & $action)
        require not item.isNil
        check item.title ==
          (if action == ftiaCopyFullPath: "Copy Full Path" else: "Copy Relative Path")
        check item.enabled
        pasteboard.declareTypes([PasteboardTypeTextStorage])
        require pasteboard.setAttributedString(
          newAttributedString("previous selection")
        )
        require item.perform(frontend.window)
        check pasteboard.plainText() ==
          (if action == ftiaCopyFullPath: entry.path else: entry.relative)
        check pasteboard.availableTypeFromArray(
          [PasteboardTypeTextStorage, PasteboardTypeString]
        ) == PasteboardTypeString

    require frontend.openPath(folder)
    for entry in [
      (path: firstFile, relative: "café.nim"), (path: folder, relative: ".")
    ]:
      let menu = frontend.fileTree.itemContextMenu(entry.path)
      let item = menu.menuItemForAction("kosmo.fileTree." & $ftiaCopyRelativePath)
      require not item.isNil
      require item.perform(frontend.window)
      check pasteboard.plainText() == entry.relative

    let deletedPath = second / "deleted.txt"
    frontend.fileTree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: second,
        isRepository: true,
        entries: @[GitStatusEntry(path: deletedPath, state: gfsDeleted)],
      )
    )
    frontend.fileTree.displayMode = FileTreeDisplayMode.SourceControlChanges
    require frontend.fileTree.rowForItem(deletedPath) >= 0
    let deletedMenu = frontend.fileTree.itemContextMenu(deletedPath)
    for action in [ftiaCopyFullPath, ftiaCopyRelativePath]:
      let item = deletedMenu.menuItemForAction("kosmo.fileTree." & $action)
      require not item.isNil
      require item.perform(frontend.window)
      check pasteboard.plainText() ==
        (if action == ftiaCopyFullPath: deletedPath else: "deleted.txt")

  test "rename and delete update files and reject overwriting":
    let root = createTempDir("kosmo-mutations-", "")
    defer:
      removeDir(root)
    writeFile(root / "one.txt", "one")
    writeFile(root / "two.txt", "two")
    createDir(root / "folder")
    writeFile(root / "folder" / "child.txt", "child")
    let tree = newFileTree(root)
    expect ValueError:
      discard tree.renameItem(root / "one.txt", "../escape")
    expect IOError:
      discard tree.renameItem(root / "one.txt", "two.txt")
    let renamed = tree.renameItem(root / "one.txt", "renamed.txt")
    check readFile(renamed) == "one"
    check not fileExists(root / "one.txt")
    check tree.rowForItem(renamed) >= 0
    let folder = tree.renameItem(root / "folder", "renamed-folder")
    check fileExists(folder / "child.txt")
    tree.deleteItem(folder)
    check not dirExists(folder)
    tree.deleteItem(renamed)
    check not fileExists(renamed)
    check readFile(root / "two.txt") == "two"
    expect ValueError:
      tree.deleteItem(root)

  test "branch and file deletion confirmations render with the Kosmo window theme":
    let
      root = createTempDir("kosmo-confirmation-theme-", "")
      path = root / "draft.txt"
      app = newApplication("Kosmo confirmations")
      frontend = newKosmoApplication(app, root, monitorsGitStatus = false)
    defer:
      frontend.close()
      removeDir(root)
    writeFile(path, "draft")
    app.addWindow(frontend.window)
    app.setAppearance(initAppearance(initMacOSDarkTheme()))
    frontend.interfaceStyle = KosmoInterfaceStyle(theme: "aqua")
    require frontend.window.hasAppearance
    let background = frontend.window.effectiveAppearance().resolveFill(
        controlStyle(srView), fill(color(0, 0, 0, 0)), StyleBackgroundFill
      )
    var dialogs: seq[string]
    proc inspectAndCancel(): bool =
      let dialog = app.modalSession().window
      app.stopModal(PanelResponseCancel)
      dialogs.add dialog.title
      check dialog.contentView().rendersFill(background)
      # Skip native window creation at the end of this frame.
      dialog.orderOut()

    scheduleMainThreadWork(inspectAndCancel)
    frontend.fileBrowserPanel.onRemoveBranches(
      root, "main", @[GitBranchInfo(name: "topic")], false, false
    )
    scheduleMainThreadWork(inspectAndCancel)
    frontend.fileTree.onItemAction(path, ftiaDelete)
    check dialogs == @["Delete topic", "Delete draft.txt"]
    check fileExists(path)

  test "rename alert shows its accessory and action buttons":
    let alert =
      newAlert("Rename file.txt", "/tmp/file.txt", buttons = ["Rename", "Cancel"])
    defer:
      alert.window.close()
    alert.window.frame = rect(
      alert.window.frame().origin,
      initSize(alert.window.frame().size.width, KosmoRenameAlertHeight),
    )
    alert.accessoryView = View(newTextField("file.txt"))
    discard alert.rebuildAlertView()
    alert.contentView.layoutSubtreeIfNeeded()
    let contentBounds = alert.contentView.bounds()
    require alert.buttonViews.len == 2
    for buttonView in alert.buttonViews:
      check buttonView.frame().maxY <= contentBounds.maxY

  test "deleting a directory symlink preserves its target":
    let root = createTempDir("kosmo-symlink-", "")
    defer:
      removeDir(root)
    createDir(root / "target")
    writeFile(root / "target" / "child.txt", "keep")
    createSymlink(root / "target", root / "link")
    let tree = newFileTree(root)
    tree.deleteItem(root / "link")
    check not symlinkExists(root / "link")
    check readFile(root / "target" / "child.txt") == "keep"
