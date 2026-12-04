import std/[options, os, osproc, strutils, tempfiles, times, unicode, unittest]

import figdraw
import figdraw/debugtools

import merenda/nimkit
import merenda/services/filesystem/listings
import merenda/services/git/status
import merenda/nimkit/text/monotextviews as monoTextViews
import merenda/kosmo/kosmo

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

proc renderedTextFrameStartingWith(
    view: View, prefix: string
): typeof(default(Fig).screenBox) =
  let renders = buildRenders(view)
  if DefaultDrawLevel notin renders:
    return
  for hit in renders[DefaultDrawLevel].collectDebugFigs():
    if hit.node.kind == nkText and hit.node.renderedText().startsWith(prefix):
      return hit.bounds

suite "Kosmo":
  test "file tree column follows its viewport and retruncates after resize":
    let
      root = createTempDir("merenda-kosmo-tree-resize-", "")
      longName = "a_very_long_filename_that_needs_live_truncation.nim"
      longPath = root / longName
    var paths = @[longPath]
    writeFile(longPath, "long")
    for index in 0 ..< 8:
      let path = root / ("short-" & $index & ".nim")
      writeFile(path, "short")
      paths.add path
    defer:
      for path in paths:
        removeFile(path)
      removeDir(root)

    let
      tree = newFileTree(root, frame = rect(0, 0, 340, 120))
      scrollView = tree.scrollView()
      wideTitle = tree.renderedTextStartingWith("a_very")
      wideTextFrame = tree.renderedTextFrameStartingWith("a_very")
      wideScrollerMinX =
        scrollView.frame().origin.x + scrollView.verticalScrollerRect().origin.x

    check not scrollView.verticalScrollerRect().isEmpty
    check scrollView.horizontalScrollerRect().isEmpty
    check wideTextFrame.x + wideTextFrame.w <= wideScrollerMinX + 1

    tree.frame = rect(0, 0, 190, 120)
    let
      narrowTitle = tree.renderedTextStartingWith("a_very")
      narrowTextFrame = tree.renderedTextFrameStartingWith("a_very")
      narrowScrollerMinX =
        scrollView.frame().origin.x + scrollView.verticalScrollerRect().origin.x

    check scrollView.horizontalScrollerRect().isEmpty
    check narrowTextFrame.x + narrowTextFrame.w <= narrowScrollerMinX + 1
    check narrowTitle != wideTitle
    check narrowTitle.endsWith("…")

  test "file tree lazily exposes folders before files":
    let
      root = createTempDir("merenda-kosmo-tree-", "")
      folder = root / "folder"
      nestedFile = folder / "nested.txt"
      rootFile = root / "root.txt"
    createDir(folder)
    writeFile(nestedFile, "nested")
    writeFile(rootFile, "root")
    defer:
      removeFile(nestedFile)
      removeFile(rootFile)
      removeDir(folder)
      removeDir(root)

    let tree = newFileTree(root)
    check tree.indentationPerLevel == 10.0'f32
    check tree.rootPath == absolutePath(root)
    require tree.rowForItem(folder) >= 0
    check tree.rowForItem(folder) < tree.rowForItem(rootFile)
    check tree.rowForItem(nestedFile) < 0
    check tree.outlineItemWithIdentifier(rootFile).leaf

    tree.expandItem(folder)
    check tree.rowForItem(nestedFile) > tree.rowForItem(folder)
    check tree.outlineItemWithIdentifier(nestedFile).leaf

  test "file tree appends ordered top-level folders":
    let
      workspace = createTempDir("merenda-kosmo-tree-roots-", "")
      firstRoot = workspace / "first"
      secondRoot = workspace / "second"
    createDir(firstRoot)
    createDir(secondRoot)
    defer:
      removeDir(secondRoot)
      removeDir(firstRoot)
      removeDir(workspace)

    let tree = newFileTree(firstRoot)
    check tree.rootPaths == @[absolutePath(firstRoot)]
    check tree.addRootPath(secondRoot)
    check tree.rootPaths == @[absolutePath(firstRoot), absolutePath(secondRoot)]
    check tree.outlineItemWithIdentifier(firstRoot).parentIdentifier.len == 0
    check tree.outlineItemWithIdentifier(secondRoot).parentIdentifier.len == 0
    check not tree.addRootPath(secondRoot)

    tree.rootPath = firstRoot
    check tree.rootPaths == @[absolutePath(firstRoot)]

  test "removing roots retains order, expansion, and remaining Git decorations":
    let
      workspace = createTempDir("kosmo-remove-roots-", "")
      first = workspace / "first"
      second = workspace / "second"
      third = workspace / "third"
      folder = third / "folder"
    for root in [first, second, folder]:
      createDir(root)
    for root in [second, folder]:
      writeFile(root / "file.txt", "keep")
    let tree = newFileTree(first)
    defer:
      tree.stopGitStatusMonitoring()
      removeDir(workspace)
    require tree.addRootPath(second)
    require tree.addRootPath(third)
    tree.expandItem(folder)
    for root in [second, third]:
      let path = (if root == third: folder else: root) / "file.txt"
      tree.applyGitStatus(
        GitStatusSnapshot(
          rootPath: root,
          isRepository: true,
          entries: @[GitStatusEntry(path: path, state: gfsUntracked)],
        )
      )
    check not tree.removeRootPath("")
    check not tree.removeRootPath(folder)
    require tree.removeRootPath(second / ".")
    check tree.rootPaths == @[first, third]
    check tree.rootPath == first
    check tree.rowForItem(second) < 0
    check tree.isItemExpanded(folder)
    check tree.outlineItemWithIdentifier(second / "file.txt").decoration.badge == ""
    check tree.outlineItemWithIdentifier(folder / "file.txt").decoration.badge == "U"
    check not tree.removeRootPath(second)
    require tree.removeRootPath(first)
    check tree.rootPath == third
    require tree.removeRootPath(third)
    check tree.rootPaths.len == 0
    check tree.rootPath.len == 0
    check tree.rowCount() == 0
    check readFile(folder / "file.txt") == "keep"
    require tree.addRootPath(second)
    check tree.rootPaths == @[second]
    check tree.outlineItemWithIdentifier(second / "file.txt").decoration.badge == ""

  test "removing an overlapping root rebuilds filtered paths from remaining snapshots":
    let
      root = createTempDir("kosmo-remove-overlapping-root-", "")
      nested = root / "nested"
      path = nested / "changed.txt"
    createDir(nested)
    writeFile(path, "keep")
    let tree = newFileTree(root)
    defer:
      tree.stopGitStatusMonitoring()
      removeDir(root)
    require tree.addRootPath(nested)
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: root,
        isRepository: true,
        entries: @[
          GitStatusEntry(path: path, state: gfsModified),
          GitStatusEntry(path: root / "changed-deleted.txt", state: gfsDeleted),
        ],
      )
    )
    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: nested,
        isRepository: true,
        entries: @[GitStatusEntry(path: path, state: gfsAdded)],
      )
    )
    tree.displayMode = FileTreeDisplayMode.SourceControlChanges
    tree.filterText = "changed"
    require tree.removeRootPath(root)
    check tree.rootPaths == @[nested]
    check tree.rowForItem(root) < 0
    check tree.rowForItem(path) >= 0
    check tree.outlineItemWithIdentifier(path).decoration.badge == "A"
    tree.filterText = ""
    check tree.isItemExpanded(nested)
    check tree.rowForItem(path) >= 0
    require tree.addRootPath(root)
    check tree.rowForItem(root / "changed-deleted.txt") < 0

  test "file tree exposes Git file badges and descendant folder colors":
    let
      root = createTempDir("merenda-kosmo-tree-git-", "")
      folder = root / "folder"
      nestedFile = folder / "nested.nim"
      gitDirectory = root / ".git"
      githubFolder = root / ".github"
      githubFile = githubFolder / "workflow.yml"
      ignoredFolder = root / "ignored-cache"
      ignoredNestedFile = ignoredFolder / "cached.bin"
      untrackedFile = root / "notes.txt"
      ignoredFile = root / "ignored.log"
      tree = newFileTree(root, frame = rect(0, 0, 300, 140))
    createDir(folder)
    createDir(gitDirectory)
    createDir(githubFolder)
    createDir(ignoredFolder)
    writeFile(nestedFile, "let nested = true\n")
    writeFile(githubFile, "name: checks\n")
    writeFile(ignoredNestedFile, "cached\n")
    writeFile(untrackedFile, "notes\n")
    writeFile(ignoredFile, "ignored\n")
    defer:
      removeFile(nestedFile)
      removeFile(githubFile)
      removeFile(ignoredNestedFile)
      removeFile(untrackedFile)
      removeFile(ignoredFile)
      removeDir(folder)
      removeDir(gitDirectory)
      removeDir(githubFolder)
      removeDir(ignoredFolder)
      removeDir(root)

    tree.applyGitStatus(
      GitStatusSnapshot(
        rootPath: absolutePath(root),
        isRepository: true,
        entries: @[
          GitStatusEntry(path: nestedFile, state: gfsModified),
          GitStatusEntry(path: untrackedFile, state: gfsUntracked),
          GitStatusEntry(path: gitDirectory, state: gfsIgnored),
          GitStatusEntry(path: ignoredFile, state: gfsIgnored),
          GitStatusEntry(path: ignoredFolder, state: gfsIgnored),
        ],
      )
    )
    tree.displayMode = FileTreeDisplayMode.AllFiles
    tree.expandItem(folder)
    tree.expandItem(githubFolder)
    tree.expandItem(ignoredFolder)

    let
      modifiedDecoration = tree.outlineItemWithIdentifier(nestedFile).decoration
      untrackedDecoration = tree.outlineItemWithIdentifier(untrackedFile).decoration
      gitItem = tree.outlineItemWithIdentifier(gitDirectory)
      githubItem = tree.outlineItemWithIdentifier(githubFolder)
      githubFileItem = tree.outlineItemWithIdentifier(githubFile)
      ignoredItem = tree.outlineItemWithIdentifier(ignoredFile)
      ignoredNestedItem = tree.outlineItemWithIdentifier(ignoredNestedFile)
      folderItem = tree.outlineItemWithIdentifier(folder)
    check modifiedDecoration.badge == "M"
    require modifiedDecoration.color.isSome
    check modifiedDecoration.badgePlacement == oibpLeading
    check untrackedDecoration.badge == "U"
    require untrackedDecoration.color.isSome
    check untrackedDecoration.color != modifiedDecoration.color
    check untrackedDecoration.badgePlacement == oibpLeading
    let ignoredColor = ignoredItem.decoration.color
    require ignoredColor.isSome
    check ignoredColor != modifiedDecoration.color
    check gitItem.decoration.color == ignoredColor
    check gitItem.tooltip.endsWith("Ignored")
    check githubItem.decoration.color == ignoredColor
    check githubItem.tooltip.endsWith("Ignored")
    check githubFileItem.decoration.color == ignoredColor
    check githubFileItem.tooltip.endsWith("Ignored")
    check ignoredItem.decoration.badge.len == 0
    check ignoredItem.decoration.color == ignoredColor
    check ignoredItem.tooltip.endsWith("Ignored")
    check ignoredNestedItem.decoration.color == ignoredColor
    check ignoredNestedItem.tooltip.endsWith("Ignored")
    check folderItem.decoration.badge.len == 0
    check folderItem.decoration.color == modifiedDecoration.color
    check folderItem.tooltip.endsWith("Contains modified files")

  test "file tree displays Git status after a background refresh":
    let root = createTempDir("merenda-kosmo-tree-git-worker-", "")
    discard execProcess(
      "git",
      workingDir = root,
      args = ["init", "-q"],
      options = {poUsePath, poStdErrToStdOut},
    )
    let untrackedFile = root / "worker-result.txt"
    writeFile(untrackedFile, "worker result\n")
    let tree = newFileTree(root)
    discard tree.startGitStatusMonitoring(refreshInterval = initDuration())
    defer:
      tree.stopGitStatusMonitoring()
      removeDir(root)

    check tree.waitForGitStatus(timeoutMilliseconds = 10_000)
    check tree.outlineItemWithIdentifier(untrackedFile).decoration.badge == "U"

  test "file tree activates files without entering inline editing":
    let
      root = createTempDir("merenda-kosmo-tree-activation-", "")
      filePath = root / "document.txt"
    writeFile(filePath, "document body")
    let
      window = newWindow("Kosmo File Tree Activation", frame = rect(0, 0, 300, 120))
      tree = newFileTree(root, frame = rect(0, 0, 300, 120))
    defer:
      removeFile(filePath)
      removeDir(root)

    var openRequests: seq[tuple[path: string, disposition: FileTreeOpenDisposition]]
    tree.onOpenFile = proc(path: string, disposition: FileTreeOpenDisposition) =
      openRequests.add (path, disposition)
    window.setContentView(tree)
    discard buildRenders(tree)

    let
      row = tree.rowForItem(filePath)
      rowRect = tree.rowItemRect(row)
      point = tree.pointToWindow(
        initPoint(
          rowRect.origin.x + rowRect.size.width * 0.5'f32,
          rowRect.origin.y + rowRect.size.height * 0.5'f32,
        )
      )
    check window.mouseDownAt(point)
    check window.mouseUpAt(point)
    check not tree.editingState.active
    check openRequests == @[(filePath, fodTemporary)]

    check window.mouseDownAt(point, clickCount = 2)
    check window.mouseUpAt(point, clickCount = 2)
    check not tree.editingState.active
    check openRequests == @[(filePath, fodTemporary), (filePath, fodPermanent)]

    openRequests.setLen(0)
    check tree.keyDown(KeyEvent(key: keyEnter, keyCode: keyEnter.ord))
    check not tree.editingState.active
    check openRequests == @[(filePath, fodPermanent)]

  test "double clicking a file tree folder toggles it":
    let
      root = createTempDir("merenda-kosmo-tree-folder-", "")
      folder = root / "folder"
      nestedFile = folder / "nested.txt"
    createDir(folder)
    writeFile(nestedFile, "nested")
    let
      window = newWindow("Kosmo Folder Activation", frame = rect(0, 0, 300, 120))
      tree = newFileTree(root, frame = rect(0, 0, 300, 120))
    defer:
      removeFile(nestedFile)
      removeDir(folder)
      removeDir(root)

    window.setContentView(tree)
    discard buildRenders(tree)
    let
      rowRect = tree.rowItemRect(tree.rowForItem(folder))
      point = tree.pointToWindow(
        initPoint(
          rowRect.origin.x + rowRect.size.width * 0.5'f32,
          rowRect.origin.y + rowRect.size.height * 0.5'f32,
        )
      )

    check window.mouseDownAt(point)
    check window.mouseUpAt(point)
    check not tree.isItemExpanded(folder)

    check window.mouseDownAt(point, clickCount = 2)
    check window.mouseUpAt(point, clickCount = 2)
    check tree.isItemExpanded(folder)
    check tree.rowForItem(nestedFile) >= 0

    check window.mouseDownAt(point, clickCount = 2)
    check window.mouseUpAt(point, clickCount = 2)
    check not tree.isItemExpanded(folder)
    check tree.rowForItem(nestedFile) < 0

  test "opening files preserves roots and opening folders appends them":
    let
      root = createTempDir("merenda-kosmo-open-path-", "")
      folder = root / "folder"
      secondFolder = root / "second-folder"
      filePath = root / "document.txt"
    createDir(folder)
    createDir(secondFolder)
    writeFile(filePath, "document body")
    defer:
      removeFile(filePath)
      removeDir(secondFolder)
      removeDir(folder)
      removeDir(root)

    let
      frontend = newKosmoApplication(newApplication("Kosmo Open Path Test"))
      initialRoot = frontend.fileTree.rootPath
      initialRootName = initialRoot.fileBrowserDisplayName()
    check frontend.window.title == "Kosmo • " & initialRootName
    check frontend.openPath(filePath)
    check frontend.fileTree.rootPaths == @[initialRoot]

    check frontend.openPath(folder)
    check frontend.fileTree.rootPaths == @[initialRoot, absolutePath(folder)]
    check frontend.window.title == "Kosmo • " & initialRootName & " • folder"

    check frontend.openPath(secondFolder)
    check frontend.fileTree.rootPaths ==
      @[initialRoot, absolutePath(folder), absolutePath(secondFolder)]
    let threeProjects = "Kosmo • " & initialRootName & " • folder • second-folder"
    check frontend.window.title == threeProjects
    for i in 1 .. 3:
      let extra = root / ("extra-" & $i)
      createDir(extra)
      check frontend.openPath(extra)
      check frontend.window.title == threeProjects & " • … " & $i & " more"
    frontend.close()

  test "opening a project creates a new window with its own file browser":
    let
      folder = createTempDir("merenda-kosmo-project-window-", "")
      app = newApplication("Kosmo Project Window Test")
      manager = newKosmoWindowManager(app)
    defer:
      removeDir(folder)

    let frontend = manager.openProject(folder)
    require not frontend.isNil
    check frontend.hasFileBrowser()
    check frontend.fileTree.rootPaths == @[absolutePath(folder)]
    check frontend.window.title == "Kosmo • " & folder.fileBrowserDisplayName()
    check not frontend.sidebarPane.isHidden
    check not frontend.fileTree.bounds().isEmpty
    check manager.managedWindows() == @[frontend]
    check frontend.window in app.windows()

    frontend.window.close()
    check manager.managedWindows().len == 0

  test "opening a file without a window creates a browserless window":
    let
      folder = createTempDir("merenda-kosmo-file-window-", "")
      filePath = folder / "document.txt"
      app = newApplication("Kosmo File Window Test")
      manager = newKosmoWindowManager(app)
    writeFile(filePath, "document body")
    defer:
      removeFile(filePath)
      removeDir(folder)

    check manager.openPath(filePath)
    let windows = manager.managedWindows()
    require windows.len == 1
    let frontend = windows[0]
    check not frontend.hasFileBrowser()
    check frontend.fileTree.rootPaths.len == 0
    check frontend.window.title == "Kosmo"
    check frontend.editorView.editor.tabs()[0].filePath == some(filePath)
    check not frontend.showFileExplorer()
    check frontend.window in app.windows()

    frontend.window.close()
    check manager.managedWindows().len == 0

  test "open panel action buttons keep their natural height":
    let panel = newOpenPanel()
    let folder = createTempDir("merenda-kosmo-panel-folder-", "")
    defer:
      removeDir(folder)
    panel.canChooseDirectories = true
    panel.selectUrl(folder)
    let content = panel.contentView()
    content.layoutSubtreeIfNeeded()
    let button = Button(panel.buttonViews[0])

    check panel.validateSelection()
    check button.frame().size.height == button.sizeThatFits().height
    check button.frame().size.height < content.bounds().size.height / 2.0'f32
