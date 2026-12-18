## A lazy filesystem tree for Kosmo frontends.

import std/[algorithm, options, os, sets, strutils, tables, times, unicode]

when defined(windows):
  import winim/lean

import merenda/nimkit except performKeyEquivalent
from merenda/nimkit/core import MenuDelegateProtocol, performKeyEquivalent
import merenda/nimkit/viewgeometry
import ../foundation/backrefs
import ./config
import ../services/filesystem/[listings, workspacefiles]
import ../services/git/status as gitstatus
import ../services/textsearch

type
  FileTreeDisplayMode* {.pure.} = enum
    AllFiles
    VisibleFiles
    SourceControlChanges

  FileTreeOpenDisposition* = enum
    fodPermanent
    fodTemporary

  FileTreeOpenHandler* =
    proc(path: string, disposition: FileTreeOpenDisposition) {.closure.}

  FileTreeItemAction* = enum
    ftiaRename
    ftiaDelete
    ftiaGitDiff
    ftiaAgentSessions
    ftiaRemoveRoot
    ftiaCopyFullPath
    ftiaCopyRelativePath

  FileTreeItemActionHandler* =
    proc(path: string, action: FileTreeItemAction) {.closure.}

  BranchMenuAction {.pure.} = enum
    Switch
    Compare
    CopyName
    CheckOutRemote
    PullCurrent
    UpdateBranch

  FileTreeSearchEntry = object
    path: string
    name: string
    hidden: bool

  FileTree* = ref object of nimkit.OutlineView
    xRootPath: string
    xRootPaths: seq[string]
    xWorkspaceFiles: WorkspaceFiles
    xChildren: Table[string, seq[string]]
    xOnOpenFile: FileTreeOpenHandler
    onItemAction*: FileTreeItemActionHandler
    onGitStatus*: proc(snapshot: gitstatus.GitStatusSnapshot) {.closure.}
    onBranchSwitched*: proc(root, branch: string, code: int, output: string) {.closure.}
    onRepositoryUpdated*: proc(
      root, branch: string,
      action: gitstatus.GitRepositoryAction,
      code: int,
      output: string,
    ) {.closure.}
    xOpenDisposition: FileTreeOpenDisposition
    xGitStatusService: gitstatus.GitStatusService
    xGitSnapshots: Table[string, gitstatus.GitStatusSnapshot]
    xGitFileStates: Table[string, gitstatus.GitFileState]
    xGitDescendantStates: Table[string, gitstatus.GitFileState]
    xGitChildren: Table[string, seq[string]]
    xVisibleChildren: Table[string, seq[string]]
    xMatchingPaths: HashSet[string]
    xFilterText: string
    xRegularExpression: bool
    xSearchError: string
    xDisplayMode: FileTreeDisplayMode
    xExpandedBeforeFilter: seq[string]
    xSearchEntries: seq[FileTreeSearchEntry]
    xSearchIndexValid: bool

  BranchMenuInputs = object
    ## Snapshot fields that shape the branch menu; file entries are excluded.
    rootPaths: seq[string]
    snapshots: seq[gitstatus.GitStatusSnapshot]

  FileBrowserPanel* = ref object of nimkit.View
    fileTree*: FileTree
    filterField*: nimkit.TextField
    scopeButton*: nimkit.PopupMenuButton
    branchButton*: nimkit.PopupMenuButton
    onSelectBranch*: proc(root, branch: string) {.closure.}
    onCheckOutRemoteBranch*: proc(root, remoteBranch: string) {.closure.}
    onCompareBranch*: proc(root, branch: string) {.closure.}
    onUpdateRepository*:
      proc(root, branch: string, action: gitstatus.GitRepositoryAction) {.closure.}
    onRemoveBranches*: proc(
      root, base: string, branches: seq[gitstatus.GitBranchInfo], cleanup, bulk: bool
    ) {.closure.}
    onCreateWorktree*:
      proc(root: string, request: gitstatus.GitWorktreeRequest) {.closure.}
    onRemoveWorktree*:
      proc(root: string, worktree: gitstatus.GitWorktreeInfo) {.closure.}
    onOpenTerminal*: proc(directory: string) {.closure.}
    closeFilterButton*: nimkit.Button
    expressionButton: nimkit.Button
    errorLabel: nimkit.Label
    promptLabel: nimkit.Label
    branchMenuInputs: Option[BranchMenuInputs]

  BranchMenuDelegate = ref object of nimkit.DynamicAgent
    panel: BackRef[FileBrowserPanel]

  FileFilterFieldEditor = ref object of nimkit.FieldEditor
    panel: BackRef[FileBrowserPanel]

  FileFilterFieldCell = ref object of nimkit.TextFieldCell
    editor: FileFilterFieldEditor

  FileFilterPromptLabel = ref object of nimkit.Label

const
  GitModifiedColor = nimkit.color(0.82, 0.62, 0.20, 1.0)
  GitAddedColor = nimkit.color(0.32, 0.72, 0.40, 1.0)
  GitDeletedColor = nimkit.color(0.90, 0.32, 0.32, 1.0)
  GitRenamedColor = nimkit.color(0.32, 0.64, 0.88, 1.0)
  GitConflictedColor = nimkit.color(0.94, 0.30, 0.36, 1.0)
  GitIgnoredColor = nimkit.color(0.50, 0.52, 0.56, 0.72)
  # `git branch` shows branches checked out in other worktrees in cyan.
  GitWorktreeBranchColor = nimkit.color(0.16, 0.62, 0.70, 1.0)
  FileTreeScopeAction = "kosmo.fileTreeScope"
  FileTreeCloseFilterAction = "kosmo.fileTreeCloseFilter"
  FileBrowserControlInset = 8.0'f32
  FileBrowserControlHeight = 26.0'f32
  FileBrowserControlRowHeight = 42.0'f32

proc filterQuery(tree: FileTree): string =
  if tree.xRegularExpression:
    tree.xFilterText
  else:
    tree.xFilterText.strip()

func title*(mode: FileTreeDisplayMode): string =
  case mode
  of FileTreeDisplayMode.AllFiles: "All Files"
  of FileTreeDisplayMode.VisibleFiles: "Visible Files"
  of FileTreeDisplayMode.SourceControlChanges: "Changed Files"

proc expandableDirectory(path: string): bool =
  path.isBrowsableDirectory()

proc projectRelativePath*(tree: FileTree, path: string): string =
  ## Return a path relative to the closest containing project root.
  ## Paths outside the workspace retain their normalized absolute path.
  path.projectRelativePath(tree.xRootPaths)

proc loadChildPaths(tree: FileTree, parentIdentifier: string) =
  if tree.xChildren.hasKey(parentIdentifier):
    return
  var children: seq[string]
  if parentIdentifier.len == 0:
    children.add tree.xRootPaths
  elif parentIdentifier.expandableDirectory():
    for entry in tree.xWorkspaceFiles.entries(parentIdentifier):
      children.add entry.path
  tree.xChildren[parentIdentifier] = children

proc rawChildPaths(tree: FileTree, parentIdentifier: string): lent seq[string] =
  tree.loadChildPaths(parentIdentifier)
  tree.xChildren[parentIdentifier]

proc hiddenPath(tree: FileTree, path: string): bool =
  var currentPath = path
  while currentPath.len > 0 and currentPath notin tree.xRootPaths:
    if currentPath.extractFilename().startsWith("."):
      return true
    let parentPath = currentPath.parentDir()
    if parentPath == currentPath:
      break
    currentPath = parentPath

proc ignoredPath(tree: FileTree, path: string): bool =
  var currentPath = path
  while currentPath.len > 0 and currentPath notin tree.xRootPaths:
    if currentPath in tree.xGitFileStates and
        tree.xGitFileStates[currentPath] == gitstatus.gfsIgnored:
      return true
    let parentPath = currentPath.parentDir()
    if parentPath == currentPath:
      break
    currentPath = parentPath

proc treePathExists(path: string): bool =
  fileExists(path) or dirExists(path) or symlinkExists(path)

when defined(windows):
  proc removeDirectorySymlink(path: string) =
    if RemoveDirectoryW(newWideCString(path)) == 0:
      raiseOSError(osLastError(), path)

proc removeFileTreeItem(path: string) =
  when defined(windows):
    if symlinkExists(path) and dirExists(path):
      removeDirectorySymlink(path)
    elif symlinkExists(path) or fileExists(path):
      removeFile(path)
    elif dirExists(path):
      removeDir(path)
    else:
      raise newException(IOError, "The item no longer exists.")
  else:
    if symlinkExists(path) or fileExists(path):
      removeFile(path)
    elif dirExists(path):
      removeDir(path)
    else:
      raise newException(IOError, "The item no longer exists.")

proc isTreeDirectory(tree: FileTree, path: string): bool =
  path.expandableDirectory() or path in tree.xGitDescendantStates

proc compareTreePaths(tree: FileTree, left, right: string): int =
  let
    leftDirectory = tree.isTreeDirectory(left)
    rightDirectory = tree.isTreeDirectory(right)
  if leftDirectory != rightDirectory:
    return if leftDirectory: -1 else: 1
  cmpIgnoreCase(left.fileBrowserDisplayName(), right.fileBrowserDisplayName())

proc changedChildPaths(tree: FileTree, parentIdentifier: string): seq[string] =
  if parentIdentifier in tree.xGitChildren:
    result = tree.xGitChildren[parentIdentifier]

proc rebuildGitChildren(tree: FileTree) =
  tree.xGitChildren.clear()
  var seenChildren = initTable[string, HashSet[string]]()
  for path, state in tree.xGitFileStates:
    if state == gitstatus.gfsIgnored:
      continue
    var childPath = path
    while childPath.len > 0:
      let parentPath = childPath.parentDir()
      if parentPath == childPath:
        break
      if childPath notin seenChildren.mgetOrPut(parentPath, initHashSet[string]()):
        seenChildren[parentPath].incl childPath
        tree.xGitChildren.mgetOrPut(parentPath, @[]).add childPath
      childPath = parentPath
  for parentPath, children in tree.xGitChildren.mpairs:
    discard parentPath
    children.sort(
      proc(left, right: string): int =
        tree.compareTreePaths(left, right)
    )

proc displayModeIncludes(tree: FileTree, path: string): bool =
  case tree.xDisplayMode
  of FileTreeDisplayMode.AllFiles:
    path.treePathExists()
  of FileTreeDisplayMode.VisibleFiles:
    path.treePathExists() and not tree.hiddenPath(path) and not tree.ignoredPath(path)
  of FileTreeDisplayMode.SourceControlChanges:
    (path in tree.xGitFileStates and tree.xGitFileStates[path] != gitstatus.gfsIgnored) or
      path in tree.xGitDescendantStates

proc directChildPath(parentPath, path: string): string =
  if path == parentPath or not path.isRelativeTo(parentPath):
    return
  var child = path
  while child.parentDir() != parentPath:
    let next = child.parentDir()
    if next.len == 0 or next == child:
      return
    child = next
  result = child

proc addMatchingPathsBeyondListing(
    tree: FileTree, parentIdentifier: string, candidates: var seq[string]
) =
  if tree.filterQuery().len == 0 or
      not tree.xWorkspaceFiles.isDirectoryTruncated(parentIdentifier):
    return
  var included = initHashSet[string]()
  for path in candidates:
    included.incl path
  var added: bool
  for entry in tree.xSearchEntries:
    if candidates.len >= DefaultWorkspaceEntryLimit:
      break
    let path = directChildPath(parentIdentifier, entry.path)
    if path.len > 0 and path in tree.xMatchingPaths and path notin included:
      included.incl path
      candidates.add path
      added = true
  if not added:
    return
  candidates.sort(
    proc(left, right: string): int =
      tree.compareTreePaths(left, right)
  )

proc filteredChildPaths(tree: FileTree, parentIdentifier: string): lent seq[string] =
  if parentIdentifier notin tree.xVisibleChildren:
    var candidates: seq[string]
    if parentIdentifier.len == 0:
      candidates.add tree.xRootPaths
    elif tree.xDisplayMode == FileTreeDisplayMode.SourceControlChanges:
      candidates = tree.changedChildPaths(parentIdentifier)
    else:
      candidates.add tree.rawChildPaths(parentIdentifier)
      tree.addMatchingPathsBeyondListing(parentIdentifier, candidates)
    var children: seq[string]
    for path in candidates:
      if tree.displayModeIncludes(path) and
          (tree.filterQuery().len == 0 or path in tree.xMatchingPaths):
        children.add path
    tree.xVisibleChildren[parentIdentifier] = children
  tree.xVisibleChildren[parentIdentifier]

proc includePathAndAncestors(tree: FileTree, path: string, expanded: var seq[string]) =
  for root in tree.xRootPaths:
    if not path.isRelativeTo(root):
      continue
    var currentPath = path
    while currentPath.len > 0:
      tree.xMatchingPaths.incl currentPath
      if currentPath == root:
        if currentPath notin expanded:
          expanded.add currentPath
        break
      currentPath = currentPath.parentDir()
      if currentPath.len > 0 and currentPath notin expanded:
        expanded.add currentPath

proc rebuildSearchIndex(tree: FileTree) =
  if tree.xSearchIndexValid:
    return
  tree.xSearchEntries.setLen(0)
  var seen = initHashSet[string]()
  for root in tree.xRootPaths:
    for relative in projectFiles(
      root, includeIgnored = tree.xDisplayMode == FileTreeDisplayMode.AllFiles
    ):
      let path = root / relative
      if path notin seen:
        seen.incl path
        tree.xSearchEntries.add FileTreeSearchEntry(
          path: path, name: path.fileBrowserDisplayName(), hidden: tree.hiddenPath(path)
        )
  tree.xSearchIndexValid = true

proc invalidateSearchIndex(tree: FileTree) =
  tree.xSearchEntries.setLen(0)
  tree.xSearchIndexValid = false

proc rebuildMatchingPaths(tree: FileTree): seq[string] =
  tree.xMatchingPaths.clear()
  tree.xSearchError = ""
  let needle = tree.filterQuery()
  if needle.len == 0:
    return
  try:
    let pattern =
      initTextSearchPattern(needle, tree.xRegularExpression, caseSensitive = false)
    if tree.xDisplayMode == FileTreeDisplayMode.SourceControlChanges:
      for path, state in tree.xGitFileStates:
        if state != gitstatus.gfsIgnored and
            pattern.contains(path.fileBrowserDisplayName()):
          tree.includePathAndAncestors(path, result)
    else:
      tree.rebuildSearchIndex()
      for entry in tree.xSearchEntries:
        if (
          tree.xDisplayMode != FileTreeDisplayMode.VisibleFiles or
          (not entry.hidden and not tree.ignoredPath(entry.path))
        ) and pattern.contains(entry.name):
          tree.includePathAndAncestors(entry.path, result)
  except TextSearchError as error:
    tree.xMatchingPaths.clear()
    result.setLen(0)
    tree.xSearchError = error.msg

proc reloadFilteredTree(tree: FileTree, updateSearchExpansion = true) =
  tree.xVisibleChildren.clear()
  tree.xSearchError = ""
  if tree.filterQuery().len > 0:
    let expanded = tree.rebuildMatchingPaths()
    if updateSearchExpansion:
      tree.expandedItemIdentifiers = expanded
  tree.reloadOutlineData()

func gitStatePriority(state: gitstatus.GitFileState): int =
  case state
  of gitstatus.gfsConflicted: 6
  of gitstatus.gfsDeleted: 5
  of gitstatus.gfsModified: 4
  of gitstatus.gfsRenamed: 3
  of gitstatus.gfsAdded: 2
  of gitstatus.gfsUntracked: 1
  of gitstatus.gfsIgnored: 0

func gitStateTitle(state: gitstatus.GitFileState): string =
  case state
  of gitstatus.gfsModified: "Modified"
  of gitstatus.gfsAdded: "Added"
  of gitstatus.gfsDeleted: "Deleted"
  of gitstatus.gfsRenamed: "Renamed"
  of gitstatus.gfsUntracked: "Untracked"
  of gitstatus.gfsConflicted: "Merge conflict"
  of gitstatus.gfsIgnored: "Ignored"

func gitStateBadge(state: gitstatus.GitFileState): string =
  case state
  of gitstatus.gfsModified: "M"
  of gitstatus.gfsAdded: "A"
  of gitstatus.gfsDeleted: "D"
  of gitstatus.gfsRenamed: "R"
  of gitstatus.gfsUntracked: "U"
  of gitstatus.gfsConflicted: "!"
  of gitstatus.gfsIgnored: ""

func gitStateColor(state: gitstatus.GitFileState): nimkit.Color =
  case state
  of gitstatus.gfsModified: GitModifiedColor
  of gitstatus.gfsAdded, gitstatus.gfsUntracked: GitAddedColor
  of gitstatus.gfsDeleted: GitDeletedColor
  of gitstatus.gfsRenamed: GitRenamedColor
  of gitstatus.gfsConflicted: GitConflictedColor
  of gitstatus.gfsIgnored: GitIgnoredColor

proc includeGitState(
    states: var Table[string, gitstatus.GitFileState],
    path: string,
    state: gitstatus.GitFileState,
) =
  if path notin states or state.gitStatePriority() > states[path].gitStatePriority():
    states[path] = state

proc isWithinHiddenDirectory(tree: FileTree, path: string): bool =
  var currentPath = path
  while currentPath.len > 0 and currentPath notin tree.xRootPaths:
    if currentPath.extractFilename().startsWith(".") and dirExists(currentPath):
      return true
    let parentPath = currentPath.parentDir()
    if parentPath == currentPath:
      break
    currentPath = parentPath

proc gitDecoration(tree: FileTree, path: string): nimkit.OutlineItemDecoration =
  if path in tree.xGitFileStates:
    let state = tree.xGitFileStates[path]
    return nimkit.initOutlineItemDecoration(
      badge = state.gitStateBadge(),
      color = some(state.gitStateColor()),
      tooltip = state.gitStateTitle(),
      badgePlacement = nimkit.oibpLeading,
    )
  var parentPath = path.parentDir()
  while parentPath.len > 0:
    if parentPath in tree.xGitFileStates and
        tree.xGitFileStates[parentPath] == gitstatus.gfsIgnored:
      return nimkit.initOutlineItemDecoration(
        color = some(GitIgnoredColor), tooltip = gitstatus.gfsIgnored.gitStateTitle()
      )
    if parentPath in tree.xRootPaths:
      break
    let nextParent = parentPath.parentDir()
    if nextParent == parentPath:
      break
    parentPath = nextParent
  if tree.isWithinHiddenDirectory(path):
    return nimkit.initOutlineItemDecoration(
      color = some(GitIgnoredColor), tooltip = gitstatus.gfsIgnored.gitStateTitle()
    )
  if path in tree.xGitDescendantStates:
    let state = tree.xGitDescendantStates[path]
    return nimkit.initOutlineItemDecoration(
      color = some(state.gitStateColor()),
      tooltip = "Contains " & state.gitStateTitle().toLowerAscii() & " files",
    )

protocol FileTreeDataSource of nimkit.OutlineViewDataSource:
  method numberOfChildren(
      tree: FileTree, outlineView: nimkit.OutlineView, parentIdentifier: string
  ): int =
    discard outlineView
    tree.filteredChildPaths(parentIdentifier).len

  method childIdentifier(
      tree: FileTree,
      outlineView: nimkit.OutlineView,
      parentIdentifier: string,
      index: int,
  ): string =
    discard outlineView
    let children = tree.filteredChildPaths(parentIdentifier)
    if index in 0 ..< children.len:
      children[index]
    else:
      ""

  method outlineItem(
      tree: FileTree, outlineView: nimkit.OutlineView, identifier: string
  ): nimkit.OutlineItem =
    discard outlineView
    if identifier.len == 0:
      return
    let
      expandable = tree.isTreeDirectory(identifier)
      decoration = tree.gitDecoration(identifier)
      relativePath = tree.projectRelativePath(identifier)
    nimkit.initOutlineItem(
      identifier,
      identifier.fileBrowserDisplayName(),
      parentIdentifier =
        if identifier in tree.xRootPaths:
          ""
        else:
          identifier.parentDir(),
      expandable = expandable,
      leaf = not expandable,
      tooltip =
        if decoration.tooltip.len > 0:
          relativePath & "\n" & decoration.tooltip
        else:
          relativePath,
      decoration = decoration,
    )

protocol FileTreeTableDelegate of nimkit.TableViewDelegate:
  method shouldEditCell(
      tree: FileTree, tableView: nimkit.TableView, row: int, column: nimkit.TableColumn
  ): bool =
    false

proc refreshAfterMutation(tree: FileTree) =
  tree.xChildren.clear()
  tree.invalidateSearchIndex()
  tree.xWorkspaceFiles.refresh()
  tree.reloadFilteredTree()

proc renameItem*(tree: FileTree, path, name: string): string =
  ## Rename an item within its parent. Reject empty names and existing destinations.
  if path in tree.xRootPaths or name.len == 0 or name in [".", ".."] or
      name.contains('/') or name.contains('\\') or name.contains('\0'):
    raise newException(ValueError, "Enter a single file or folder name.")
  result = path.parentDir() / name
  if result == path:
    return
  if fileExists(result) or dirExists(result) or symlinkExists(result):
    raise newException(IOError, "An item with that name already exists.")
  if dirExists(path) and not symlinkExists(path):
    moveDir(path, result)
  else:
    moveFile(path, result)
  tree.refreshAfterMutation()
  discard tree.selectItemWithIdentifier(result)

proc deleteItem*(tree: FileTree, path: string) =
  ## Permanently remove an item after the caller obtains confirmation.
  if path.len == 0 or path in tree.xRootPaths:
    raise newException(ValueError, "Project roots cannot be deleted from the browser.")
  removeFileTreeItem(path)
  tree.refreshAfterMutation()

proc itemContextMenu*(tree: FileTree, path: string): nimkit.Menu =
  ## Build actions for the clicked item, retaining its path while the menu is open.
  if path.len == 0:
    return
  result = nimkit.newMenu("File Actions")
  var actions =
    @[ftiaRename, ftiaDelete, ftiaGitDiff, ftiaCopyFullPath, ftiaCopyRelativePath]
  if path in tree.xRootPaths:
    # Each root has its own Agent sessions tab, opened in that directory.
    actions.add [ftiaAgentSessions, ftiaRemoveRoot]
  for action in actions:
    let
      title =
        case action
        of ftiaRename: "Rename…"
        of ftiaDelete: "Delete…"
        of ftiaGitDiff: "Git Diff"
        of ftiaAgentSessions: "Agent Sessions"
        of ftiaRemoveRoot: "Remove Project Root"
        of ftiaCopyFullPath: "Copy Full Path"
        of ftiaCopyRelativePath: "Copy Relative Path"
      selector = nimkit.actionSelector("kosmo.fileTree." & $action)
      item = nimkit.newMenuItem(title, selector)
    item.validates = false
    item.enabled =
      not tree.onItemAction.isNil and
      (action notin {ftiaRename, ftiaDelete} or path notin tree.xRootPaths)
    item.target = nimkit.newActionTarget(selector, tree, (path, action)) do(
      tree: FileTree,
      context: tuple[path: string, action: FileTreeItemAction],
      sender: nimkit.DynamicAgent
    ):
      if not tree.onItemAction.isNil:
        tree.onItemAction(context.path, context.action)
    discard result.add(item)

protocol FileTreeEvents of nimkit.ResponderEventProtocol:
  method keyDown(tree: FileTree, event: nimkit.KeyEvent): bool =
    ## Routes unmodified h/j/k/l through the outline's arrow-key handlers.
    var navigation = event
    if event.modifiers == {}:
      case event.key
      of nimkit.keyJ:
        navigation.key = nimkit.keyArrowDown
      of nimkit.keyK:
        navigation.key = nimkit.keyArrowUp
      of nimkit.keyH:
        navigation.key = nimkit.keyArrowLeft
      of nimkit.keyL:
        navigation.key = nimkit.keyArrowRight
      else:
        discard
      if navigation.key != event.key:
        navigation.keyCode = navigation.key.ord
        navigation.text = ""
    tree.performNext(keyDown, navigation).get(false)

  method rightMouseDown(tree: FileTree, event: nimkit.MouseEvent): bool =
    let row = tree.rowItemIndexAtPoint(event.location)
    if row < 0:
      tree.menu = nil
      return true
    let path = tree.itemIdentifierForRow(row)
    discard tree.selectItemWithIdentifier(path)
    tree.menu = tree.itemContextMenu(path)
    not tree.menu().popUpContextMenu(tree, event).isNil

  method mouseUp(tree: FileTree, event: nimkit.MouseEvent): bool =
    tree.xOpenDisposition = if event.clickCount >= 2: fodPermanent else: fodTemporary
    defer:
      tree.xOpenDisposition = fodPermanent
    let next = tree.performNext(mouseUp, event)
    if next.isSome: next.get else: false

proc fileTreeRowWasActivated(tree: FileTree, sender: nimkit.DynamicAgent) {.slot.} =
  if sender != nimkit.DynamicAgent(tree):
    return
  let path = tree.selectedItemIdentifier()
  if tree.isTreeDirectory(path):
    if tree.xOpenDisposition == fodPermanent:
      tree.toggleItem(path)
  elif fileExists(path) and not tree.xOnOpenFile.isNil:
    tree.xOnOpenFile(path, tree.xOpenDisposition)

proc rootPath*(tree: FileTree): string =
  ## Return the first project root, used as the default working directory.
  tree.xRootPath

proc rootPaths*(tree: FileTree): lent seq[string] =
  ## Return the file browser's ordered top-level folders.
  tree.xRootPaths

func displayMode*(tree: FileTree): FileTreeDisplayMode =
  tree.xDisplayMode

proc `displayMode=`*(tree: FileTree, mode: FileTreeDisplayMode) =
  ## Choose whether the tree shows every file, non-hidden/non-ignored files, or Git changes.
  if tree.isNil or tree.xDisplayMode == mode:
    return
  tree.xDisplayMode = mode
  tree.invalidateSearchIndex()
  tree.reloadFilteredTree()

proc filterText*(tree: FileTree): string =
  tree.xFilterText

func searchError*(tree: FileTree): string =
  tree.xSearchError

func regularExpression*(tree: FileTree): bool =
  tree.xRegularExpression

proc `regularExpression=`*(tree: FileTree, enabled: bool) =
  ## Re-run the filename filter with literal text or Reni syntax.
  let wasFiltering = tree.filterQuery().len > 0
  tree.xRegularExpression = enabled
  let isFiltering = tree.filterQuery().len > 0
  if not wasFiltering and isFiltering:
    tree.xExpandedBeforeFilter = tree.expandedItemIdentifiers()
  elif wasFiltering and not isFiltering:
    tree.xMatchingPaths.clear()
    tree.expandedItemIdentifiers = tree.xExpandedBeforeFilter
  tree.reloadFilteredTree()

proc `filterText=`*(tree: FileTree, text: string) =
  ## Filter file names case-insensitively while retaining their ancestor folders.
  if tree.isNil or tree.xFilterText == text:
    return
  let wasFiltering = tree.filterQuery().len > 0
  tree.xFilterText = text
  let isFiltering = tree.filterQuery().len > 0
  if not wasFiltering and isFiltering:
    tree.xExpandedBeforeFilter = tree.expandedItemIdentifiers()
  elif wasFiltering and not isFiltering:
    tree.xSearchError = ""
    tree.xMatchingPaths.clear()
    tree.xVisibleChildren.clear()
    tree.expandedItemIdentifiers = tree.xExpandedBeforeFilter
    tree.reloadOutlineData()
    return
  tree.reloadFilteredTree()

proc revealPath*(tree: FileTree, path: string): bool {.discardable.} =
  ## Expand, select, and scroll to a path visible in the current roots and scope.
  if tree.isNil or path.len == 0:
    return
  let targetPath = normalizedPath(absolutePath(path))
  var rootPath: string
  for root in tree.xRootPaths:
    if targetPath == root or targetPath.isRelativeTo(root):
      rootPath = root
      break
  if rootPath.len == 0 or not tree.displayModeIncludes(targetPath):
    return
  if tree.filterQuery().len > 0 and targetPath notin tree.xMatchingPaths:
    return

  var ancestors: seq[string]
  var currentPath = targetPath.parentDir()
  while currentPath.len > 0:
    ancestors.add currentPath
    if currentPath == rootPath:
      break
    let parentPath = currentPath.parentDir()
    if parentPath == currentPath:
      return
    currentPath = parentPath
  if ancestors.len == 0 or ancestors[^1] != rootPath:
    return
  ancestors.reverse()
  for ancestor in ancestors:
    tree.expandItem(ancestor)
  result = tree.selectItemWithIdentifier(targetPath)

proc reloadRoots(tree: FileTree, expanded: seq[string]) =
  tree.xWorkspaceFiles.setRoots(tree.xRootPaths)
  tree.xChildren.clear()
  tree.invalidateSearchIndex()
  tree.xVisibleChildren.clear()
  tree.xExpandedBeforeFilter = expanded
  if tree.filterQuery().len > 0:
    tree.xMatchingPaths.clear()
    tree.expandedItemIdentifiers = tree.rebuildMatchingPaths()
  else:
    tree.expandedItemIdentifiers = expanded
  tree.selectedItemIdentifier = ""
  tree.reloadOutlineData()

proc rebuildGitStates(tree: FileTree): bool =
  var
    fileStates = initTable[string, gitstatus.GitFileState]()
    descendantStates = initTable[string, gitstatus.GitFileState]()
  for root, rootSnapshot in tree.xGitSnapshots:
    if rootSnapshot.isRepository:
      for entry in rootSnapshot.entries:
        fileStates.includeGitState(entry.path, entry.state)
        if entry.state != gitstatus.gfsIgnored:
          var parentPath = entry.path.parentDir()
          while parentPath.len > 0:
            descendantStates.includeGitState(parentPath, entry.state)
            if parentPath == root:
              break
            let nextParent = parentPath.parentDir()
            if nextParent == parentPath:
              break
            parentPath = nextParent
  if tree.xGitFileStates == fileStates and tree.xGitDescendantStates == descendantStates:
    return
  tree.xGitFileStates = fileStates
  tree.xGitDescendantStates = descendantStates
  tree.invalidateSearchIndex()
  tree.rebuildGitChildren()
  result = true

proc `rootPath=`*(tree: FileTree, path: string) =
  let next =
    if path.len > 0 and dirExists(path):
      normalizedPath(absolutePath(path))
    else:
      ""
  let nextRoots =
    if next.len > 0:
      @[next]
    else:
      @[]
  if tree.xRootPath == next and tree.xRootPaths == nextRoots:
    return
  tree.xRootPath = next
  tree.xRootPaths = nextRoots
  tree.xGitFileStates.clear()
  tree.xGitDescendantStates.clear()
  tree.xGitChildren.clear()
  tree.xGitSnapshots.clear()
  if not tree.onGitStatus.isNil:
    tree.onGitStatus(gitstatus.GitStatusSnapshot())
  if not tree.xGitStatusService.isNil:
    tree.xGitStatusService.rootPaths = nextRoots
  let expanded =
    if next.len > 0:
      @[next]
    else:
      @[]
  tree.reloadRoots(expanded)

proc addRootPath*(tree: FileTree, path: string): bool {.discardable.} =
  ## Append a directory to the browser's ordered top-level folders.
  if tree.isNil or path.len == 0 or not dirExists(path):
    return
  let next = normalizedPath(absolutePath(path))
  if next in tree.xRootPaths:
    return
  if tree.xRootPath.len == 0:
    tree.xRootPath = next
    tree.xGitFileStates.clear()
    tree.xGitDescendantStates.clear()
    tree.xGitChildren.clear()
  tree.xRootPaths.add next
  if not tree.onGitStatus.isNil:
    tree.onGitStatus(gitstatus.GitStatusSnapshot())
  if not tree.xGitStatusService.isNil:
    tree.xGitStatusService.rootPaths = tree.xRootPaths
  var expanded = tree.expandedItemIdentifiers()
  expanded.add next
  tree.reloadRoots(expanded)
  result = true

proc removeRootPath*(tree: FileTree, path: string): bool {.discardable.} =
  ## Remove a top-level folder from the workspace without changing files on disk.
  if tree.isNil or path.len == 0:
    return
  let root = normalizedPath(absolutePath(path))
  let index = tree.xRootPaths.find(root)
  if index < 0:
    return
  tree.xRootPaths.delete(index)
  tree.xRootPath =
    if tree.xRootPaths.len > 0:
      tree.xRootPaths[0]
    else:
      ""
  tree.xGitSnapshots.del(root)
  if not tree.onGitStatus.isNil:
    tree.onGitStatus(gitstatus.GitStatusSnapshot())
  discard tree.rebuildGitStates()
  if not tree.xGitStatusService.isNil:
    tree.xGitStatusService.rootPaths = tree.xRootPaths
  let previousExpanded =
    if tree.filterQuery().len > 0:
      tree.xExpandedBeforeFilter
    else:
      tree.expandedItemIdentifiers()
  var expanded: seq[string]
  for identifier in previousExpanded:
    for remainingRoot in tree.xRootPaths:
      if identifier == remainingRoot or identifier.isRelativeTo(remainingRoot):
        expanded.add identifier
        break
  tree.reloadRoots(expanded)
  result = true

proc refresh*(tree: FileTree) =
  ## Discard cached directory listings and reload the visible hierarchy.
  tree.xWorkspaceFiles.refresh()
  tree.xChildren.clear()
  tree.invalidateSearchIndex()
  tree.reloadFilteredTree()

proc workspaceFiles*(tree: FileTree): WorkspaceFiles =
  ## The shared workspace inventory, also used by quick open.
  tree.xWorkspaceFiles

proc applyWorkspaceFiles(tree: FileTree) {.slot.} =
  tree.xChildren.clear()
  tree.invalidateSearchIndex()
  tree.reloadFilteredTree()

proc applyGitStatus*(tree: FileTree, snapshot: gitstatus.GitStatusSnapshot) =
  ## Replace one root's decorations while retaining snapshots for the other roots.
  if tree.isNil or snapshot.rootPath notin tree.xRootPaths:
    return
  tree.xGitSnapshots[snapshot.rootPath] = snapshot
  if not tree.onGitStatus.isNil:
    tree.onGitStatus(snapshot)
  if tree.rebuildGitStates():
    tree.reloadFilteredTree()

proc applyRefreshedGitStatus(
    tree: FileTree, snapshot: gitstatus.GitStatusSnapshot
) {.slot.} =
  tree.applyGitStatus(snapshot)

proc workspaceGitChanged(tree: FileTree) {.slot.} =
  if not tree.xGitStatusService.isNil:
    discard tree.xGitStatusService.refresh()

proc branchSwitched(
    tree: FileTree, root, branch: string, code: int, output: string
) {.slot.} =
  if not tree.onBranchSwitched.isNil:
    tree.onBranchSwitched(root, branch, code, output)

proc repositoryUpdated(
    tree: FileTree,
    root, branch: string,
    action: gitstatus.GitRepositoryAction,
    code: int,
    output: string,
) {.slot.} =
  if not tree.onRepositoryUpdated.isNil:
    tree.onRepositoryUpdated(root, branch, action, code, output)

proc switchBranch*(tree: FileTree, root, branch: string): bool {.discardable.} =
  not tree.isNil and not tree.xGitStatusService.isNil and
    tree.xGitStatusService.switchBranch(root, branch)

proc performGitAction*(
    tree: FileTree, root, branch: string, action: gitstatus.GitRepositoryAction
): bool {.discardable.} =
  not tree.isNil and tree.xGitStatusService.performGitAction(root, branch, action)

proc removeBranches*(
    tree: FileTree, root: string, selected: seq[gitstatus.GitBranchInfo], cleanup: bool
): bool {.discardable.} =
  not tree.isNil and tree.xGitStatusService.removeBranches(root, selected, cleanup)

proc checkOutRemoteBranch*(
    tree: FileTree, root, remoteBranch: string
): bool {.discardable.} =
  not tree.isNil and not tree.xGitStatusService.isNil and
    tree.xGitStatusService.checkOutRemoteBranch(root, remoteBranch)

proc createWorktree*(
    tree: FileTree, root: string, request: gitstatus.GitWorktreeRequest
): bool {.discardable.} =
  not tree.isNil and tree.xGitStatusService.createWorktree(root, request)

proc removeWorktree*(
    tree: FileTree, root: string, worktree: gitstatus.GitWorktreeInfo, force = false
): bool {.discardable.} =
  not tree.isNil and tree.xGitStatusService.removeWorktree(root, worktree, force)

proc startGitStatusMonitoring*(
    tree: FileTree, refreshInterval: Duration = initDuration()
): gitstatus.GitStatusService =
  ## Watch workspace changes and refresh Git on demand. A positive interval
  ## explicitly opts into additional periodic refreshes for compatibility.
  if tree.isNil:
    return
  if not tree.xGitStatusService.isNil:
    tree.xGitStatusService.close()
  result = gitstatus.newGitStatusService(refreshInterval = refreshInterval)
  result.connect(gitstatus.gitStatusDidRefresh, tree, applyRefreshedGitStatus)
  result.connect(gitstatus.gitBranchDidSwitch, tree, branchSwitched)
  result.connect(gitstatus.gitRepositoryDidUpdate, tree, repositoryUpdated)
  tree.xGitStatusService = result
  result.rootPaths = tree.xRootPaths
  tree.xWorkspaceFiles.startMonitoring()

proc refreshGitStatus*(tree: FileTree): bool {.discardable.} =
  ## Request an immediate status refresh in addition to the periodic schedule.
  not tree.isNil and not tree.xGitStatusService.isNil and
    tree.xGitStatusService.refresh()

proc waitForGitStatus*(
    tree: FileTree, timeoutMilliseconds: Natural = 5_000
): bool {.discardable.} =
  not tree.isNil and not tree.xGitStatusService.isNil and
    tree.xGitStatusService.waitForIdle(timeoutMilliseconds)

proc stopGitStatusMonitoring*(tree: FileTree) =
  ## Release workspace watches and this tree's Git subscription.
  if tree.isNil:
    return
  tree.xWorkspaceFiles.stopMonitoring()
  if tree.xGitStatusService.isNil:
    return
  tree.xGitStatusService.disconnect(
    gitstatus.gitStatusDidRefresh, tree, applyRefreshedGitStatus
  )
  tree.xGitStatusService.disconnect(gitstatus.gitBranchDidSwitch, tree, branchSwitched)
  tree.xGitStatusService.disconnect(
    gitstatus.gitRepositoryDidUpdate, tree, repositoryUpdated
  )
  tree.xGitStatusService.close()
  tree.xGitStatusService = nil

proc onOpenFile*(tree: FileTree): FileTreeOpenHandler =
  tree.xOnOpenFile

proc `onOpenFile=`*(tree: FileTree, handler: FileTreeOpenHandler) =
  tree.xOnOpenFile = handler

proc syncScopeControl(panel: FileBrowserPanel) =
  let mode = panel.fileTree.displayMode()
  panel.scopeButton.title = mode.title()
  panel.scopeButton.toolTip = mode.title()
  for index, item in panel.scopeButton.menu().items():
    item.state = if index == mode.ord: nimkit.bsOn else: nimkit.bsOff

proc branchActionItem(
    panel: FileBrowserPanel,
    root, branch, label: string,
    branchAction: BranchMenuAction,
    enabled = true,
): nimkit.MenuItem =
  let action = nimkit.actionSelector("kosmo.branch." & $branchAction)
  result = nimkit.newMenuItem(label, action)
  result.enabled = enabled
  result.validates = false
  result.target = nimkit.newActionTarget(action, panel, (root, branch, branchAction)) do(
    panel: FileBrowserPanel,
    context: tuple[root, branch: string, action: BranchMenuAction],
    sender: nimkit.DynamicAgent
  ):
    let (root, branch, branchAction) = context
    case branchAction
    of BranchMenuAction.Switch:
      if not panel.onSelectBranch.isNil:
        panel.onSelectBranch(root, branch)
    of BranchMenuAction.Compare:
      if not panel.onCompareBranch.isNil:
        panel.onCompareBranch(root, branch)
    of BranchMenuAction.CopyName:
      discard nimkit.generalPasteboard().replaceWithPlainText(branch)
    of BranchMenuAction.CheckOutRemote:
      if not panel.onCheckOutRemoteBranch.isNil:
        panel.onCheckOutRemoteBranch(root, branch)
    of BranchMenuAction.PullCurrent, BranchMenuAction.UpdateBranch:
      if not panel.onUpdateRepository.isNil:
        let action =
          case branchAction
          of BranchMenuAction.PullCurrent:
            gitstatus.GitRepositoryAction.PullCurrentBranch
          else:
            gitstatus.GitRepositoryAction.UpdateBranch
        panel.onUpdateRepository(root, branch, action)

proc branchRemovalItem(
    panel: FileBrowserPanel,
    root, base, title: string,
    branches: seq[gitstatus.GitBranchInfo],
    cleanup, bulk: bool,
): nimkit.MenuItem =
  let action = nimkit.actionSelector("kosmo.branch.remove")
  result = nimkit.newMenuItem(title, action)
  result.enabled = branches.len > 0
  result.validates = false
  result.target = nimkit.newActionTarget(
    action, panel, (root, base, branches, cleanup, bulk)
  ) do(
    panel: FileBrowserPanel,
    context:
      tuple[
        root, base: string, branches: seq[gitstatus.GitBranchInfo], cleanup, bulk: bool
      ],
    sender: nimkit.DynamicAgent
  ):
    let (root, base, branches, cleanup, bulk) = context
    if not panel.onRemoveBranches.isNil:
      panel.onRemoveBranches(root, base, branches, cleanup, bulk)

proc worktreeCreationItem(
    panel: FileBrowserPanel,
    root, title: string,
    request: gitstatus.GitWorktreeRequest,
    enabled = true,
): nimkit.MenuItem =
  let action = nimkit.actionSelector("kosmo.worktree.create")
  result = nimkit.newMenuItem(title, action)
  result.enabled = enabled
  result.validates = false
  result.target = nimkit.newActionTarget(action, panel, (root, request)) do(
    panel: FileBrowserPanel,
    context: tuple[root: string, request: gitstatus.GitWorktreeRequest],
    sender: nimkit.DynamicAgent
  ):
    let (root, request) = context
    if not panel.onCreateWorktree.isNil:
      panel.onCreateWorktree(root, request)

proc worktreeRemovalItem(
    panel: FileBrowserPanel,
    root: string,
    worktree: gitstatus.GitWorktreeInfo,
    enabled: bool,
): nimkit.MenuItem =
  let action = nimkit.actionSelector("kosmo.worktree.remove")
  result = nimkit.newMenuItem(
    "Remove Worktree " & worktree.path.lastPathPart() & "…", action
  )
  result.enabled = enabled
  result.validates = false
  result.target = nimkit.newActionTarget(action, panel, (root, worktree)) do(
    panel: FileBrowserPanel,
    context: tuple[root: string, worktree: gitstatus.GitWorktreeInfo],
    sender: nimkit.DynamicAgent
  ):
    let (root, worktree) = context
    if not panel.onRemoveWorktree.isNil:
      panel.onRemoveWorktree(root, worktree)

proc worktreeTerminalItem(
    panel: FileBrowserPanel, worktree: gitstatus.GitWorktreeInfo
): nimkit.MenuItem =
  let action = nimkit.actionSelector("kosmo.worktree.openTerminal")
  result = nimkit.newMenuItem("Open Terminal Here", action)
  result.enabled = not worktree.prunable
  result.validates = false
  result.target = nimkit.newActionTarget(action, panel, worktree.path) do(
    panel: FileBrowserPanel, path: string, sender: nimkit.DynamicAgent
  ):
    if not panel.onOpenTerminal.isNil:
      panel.onOpenTerminal(path)

proc branchMenuInputs(tree: FileTree): BranchMenuInputs =
  result.rootPaths = tree.rootPaths
  for root in tree.rootPaths:
    if root in tree.xGitSnapshots:
      let snapshot = tree.xGitSnapshots[root]
      var inputs = gitstatus.GitStatusSnapshot(
        rootPath: root,
        isRepository: snapshot.isRepository,
        branch: snapshot.branch,
        branches: snapshot.branches,
        cleanupBase: snapshot.cleanupBase,
        remoteBranches: snapshot.remoteBranches,
        worktrees: snapshot.worktrees,
      )
      for branch in snapshot.branchInfo:
        if not branch.protected and branch.name != snapshot.branch:
          inputs.branchInfo.add branch
      result.snapshots.add move(inputs)

proc updateBranches(panel: FileBrowserPanel) =
  let menu = panel.branchButton.menu()
  # Keep the rows and their submenus stable while the user is choosing a branch.
  if menu.isOpen():
    return
  # File edits refresh Git status often, but rarely change branches or worktrees.
  let inputs = panel.fileTree.branchMenuInputs()
  if panel.branchMenuInputs == some(inputs):
    return
  panel.branchMenuInputs = some(inputs)
  menu.clear()
  var repositories = 0
  var current = ""
  # Worktrees holding any open root stay put, even when another root lists them.
  var openWorktrees: HashSet[string]
  for snapshot in panel.fileTree.xGitSnapshots.values:
    for worktree in snapshot.worktrees:
      if worktree.current:
        openWorktrees.incl worktree.path
  for root in panel.fileTree.rootPaths:
    if root notin panel.fileTree.xGitSnapshots:
      continue
    let snapshot = panel.fileTree.xGitSnapshots[root]
    if not snapshot.isRepository:
      continue
    inc repositories
    if current.len == 0:
      current = snapshot.branch
    var
      branchInfo: Table[string, gitstatus.GitBranchInfo]
      merged: seq[gitstatus.GitBranchInfo]
      checkedOut = [snapshot.branch].toHashSet()
      mainWorktree = ""
      linkedWorktrees: Table[string, gitstatus.GitWorktreeInfo]
      otherWorktrees: Table[string, gitstatus.GitWorktreeInfo]
    for worktree in snapshot.worktrees:
      if worktree.main:
        mainWorktree = worktree.path
      if worktree.branch.len > 0:
        checkedOut.incl worktree.branch
        if not worktree.current and not worktree.bare:
          otherWorktrees[worktree.branch] = worktree
        if not worktree.main and not worktree.bare:
          linkedWorktrees[worktree.branch] = worktree
    for branch in snapshot.branchInfo:
      if not branch.protected and branch.name != snapshot.branch:
        branchInfo[branch.name] = branch
        if branch.merged:
          merged.add branch
    let prefix =
      if panel.fileTree.rootPaths.len > 1:
        root.lastPathPart() & ": "
      else:
        ""
    for branch in snapshot.branches:
      let
        item = branchActionItem(
          panel, root, branch, prefix & branch, BranchMenuAction.Switch
        )
        isCurrent = branch == snapshot.branch
        actions = nimkit.newMenu(branch)
      item.state = if isCurrent: nimkit.bsOn else: nimkit.bsOff
      if branch in otherWorktrees:
        item.textColor = some(GitWorktreeBranchColor)
      discard actions.add(
        branchActionItem(
          panel,
          root,
          branch,
          "Switch to Branch",
          BranchMenuAction.Switch,
          not isCurrent,
        )
      )
      discard actions.add(
        branchActionItem(
          panel,
          root,
          branch,
          "Compare with Current Branch",
          BranchMenuAction.Compare,
          not isCurrent,
        )
      )
      discard actions.add(
        branchActionItem(
          panel, root, branch, "Copy Branch Name", BranchMenuAction.CopyName
        )
      )
      discard actions.add(
        worktreeCreationItem(
          panel,
          root,
          "Check Out in New Worktree…",
          gitstatus.GitWorktreeRequest(
            branch: branch,
            path:
              if mainWorktree.len > 0:
                gitstatus.defaultWorktreePath(mainWorktree, branch)
              else:
                "",
          ),
          branch notin checkedOut,
        )
      )
      if branch in otherWorktrees:
        discard actions.add(worktreeTerminalItem(panel, otherWorktrees[branch]))
      actions.addSeparator()
      # Git refuses to fetch into a branch checked out in any worktree.
      discard actions.add(
        branchActionItem(
          panel,
          root,
          branch,
          "Update from origin/" & branch,
          BranchMenuAction.UpdateBranch,
          branch notin checkedOut,
        )
      )
      if branch in linkedWorktrees:
        let worktree = linkedWorktrees[branch]
        discard actions.add(
          worktreeRemovalItem(panel, root, worktree, worktree.path notin openWorktrees)
        )
      let info = branchInfo.getOrDefault(branch)
      if info.head.len > 0:
        let title = if info.merged: "Clean Up Branch…" else: "Delete Branch…"
        discard actions.add(
          branchRemovalItem(
            panel, root, snapshot.cleanupBase, title, @[info], info.merged, false
          )
        )
      item.optionSubmenu = actions
      discard menu.add(item)
    let update = nimkit.newMenuItem(prefix & "Repository")
    update.validates = false
    let
      actions = nimkit.newMenu("Repository")
      base = snapshot.cleanupBase
      fetchTitle =
        if base.len > 0:
          "Fetch origin " & base & ":" & base
        else:
          "Fetch origin main:main"
    discard actions.add(
      branchActionItem(
        panel,
        root,
        base,
        fetchTitle,
        BranchMenuAction.UpdateBranch,
        base in snapshot.branches and base notin checkedOut,
      )
    )
    discard actions.add(
      branchActionItem(
        panel,
        root,
        snapshot.branch,
        "Pull Current Branch (Fast-forward Only)",
        BranchMenuAction.PullCurrent,
        snapshot.branch in snapshot.branches,
      )
    )
    # Offer remote branches that have no local branch of the same name yet.
    let
      remoteItem = nimkit.newMenuItem("Check Out Remote Branch")
      remoteActions = nimkit.newMenu("Check Out Remote Branch")
    remoteItem.validates = false
    for remoteBranch in snapshot.remoteBranches:
      let separator = remoteBranch.find('/')
      if separator > 0 and remoteBranch[separator + 1 .. ^1] notin snapshot.branches:
        discard remoteActions.add(
          branchActionItem(
            panel, root, remoteBranch, remoteBranch, BranchMenuAction.CheckOutRemote
          )
        )
    remoteItem.enabled = remoteActions.items().len > 0
    remoteItem.submenu = remoteActions
    discard actions.add(remoteItem)
    actions.addSeparator()
    discard actions.add(
      worktreeCreationItem(
        panel,
        root,
        "New Worktree…",
        gitstatus.GitWorktreeRequest(
          createBranch: true, base: if base in snapshot.branches: base else: ""
        ),
      )
    )
    actions.addSeparator()
    discard actions.add(
      branchRemovalItem(
        panel, root, snapshot.cleanupBase, "Clean Up All…", merged, true, true
      )
    )
    update.submenu = actions
    discard menu.add(update)
  panel.branchButton.title =
    if current.len == 0:
      "Git branch"
    elif repositories > 1:
      current & " (+" & $(repositories - 1) & ")"
    else:
      current
  panel.branchButton.hidden = repositories == 0
  panel.setNeedsLayout()

protocol FileBrowserBranchMenuDelegate of MenuDelegateProtocol:
  method menuDidClose(delegate: BranchMenuDelegate, menu: nimkit.DynamicAgent) =
    if not delegate.panel.isNil:
      delegate.panel{}.updateBranches()

proc selectScope(panel: FileBrowserPanel, mode: FileTreeDisplayMode) =
  panel.fileTree.displayMode = mode
  panel.syncScopeControl()

proc toggleTreeExpansion(tree: FileTree) =
  var
    pending = @[(path: "", depth: -1)]
    directories: seq[string]
    seen = initHashSet[string]()
    hasCollapsedDirectory = false
    visited: int
  while pending.len > 0 and visited < DefaultWorkspaceEntryLimit:
    let parent = pending.pop()
    for path in tree.filteredChildPaths(parent.path):
      if visited >= DefaultWorkspaceEntryLimit:
        break
      inc visited
      if path notin seen and tree.isTreeDirectory(path):
        seen.incl path
        directories.add path
        if parent.depth + 1 < DefaultWorkspaceDepth and not path.isFilesystemRoot():
          pending.add (path: path, depth: parent.depth + 1)
        if not tree.isItemExpanded(path):
          hasCollapsedDirectory = true
  tree.expandedItemIdentifiers =
    if hasCollapsedDirectory:
      directories
    else:
      @[]

proc newScopeMenuItem(
    panel: FileBrowserPanel, mode: FileTreeDisplayMode
): nimkit.MenuItem =
  let action = nimkit.actionSelector(FileTreeScopeAction)
  result = nimkit.newMenuItem(mode.title(), action)
  result.target = nimkit.newActionTarget(action, panel, mode) do(
    panel: FileBrowserPanel, mode: FileTreeDisplayMode, sender: nimkit.DynamicAgent
  ):
    panel.selectScope(mode)
  result.validates = false

proc filterTextDidChange(
    panel: FileBrowserPanel, sender: nimkit.DynamicAgent
) {.slot.} =
  discard sender
  panel.promptLabel.hidden = panel.filterField.text().len > 0
  panel.fileTree.filterText = panel.filterField.text()
  panel.errorLabel.text = panel.fileTree.searchError()
  panel.errorLabel.toolTip = panel.fileTree.searchError()
  panel.errorLabel.hidden = panel.fileTree.searchError().len == 0
  panel.setNeedsLayout()

proc setFilterButtonsHidden(panel: FileBrowserPanel, hidden: bool) =
  panel.closeFilterButton.hidden = hidden
  panel.expressionButton.hidden = hidden

proc showFilter*(panel: FileBrowserPanel): bool {.discardable.} =
  ## Reveal and focus the live file-name filter.
  if panel.isNil or not (panel.window() of nimkit.Window):
    return
  if panel.filterField.hidden():
    panel.filterField.hidden = false
    panel.promptLabel.hidden = panel.filterField.text().len > 0
    panel.setFilterButtonsHidden(false)
    panel.setNeedsLayout()
    panel.layoutSubtreeIfNeeded()
  else:
    panel.filterField.selectedRange =
      nimkit.initTextRange(0, panel.filterField.text().runeLen)
  nimkit.Window(panel.window()).makeFirstResponder(panel.filterField)

proc dismissFilter*(panel: FileBrowserPanel) =
  ## Clear and hide the live filter, returning keyboard focus to the tree.
  if panel.isNil:
    return
  panel.filterField.text = ""
  panel.fileTree.filterText = ""
  panel.promptLabel.hidden = true
  panel.filterField.hidden = true
  panel.setFilterButtonsHidden(true)
  panel.errorLabel.hidden = true
  panel.setNeedsLayout()
  let owner = panel.window()
  if owner of nimkit.Window:
    discard nimkit.Window(owner).makeFirstResponder(panel.fileTree)

proc toggleToolbarFocus*(panel: FileBrowserPanel, focused: nimkit.Responder): bool =
  ## Toggle keyboard focus between the file tree and the panel's filter controls.
  if panel.isNil:
    return false
  let owner = panel.window()
  if not (owner of nimkit.Window):
    return false
  let window = nimkit.Window(owner)
  for control in [
    nimkit.Responder(panel.filterField),
    nimkit.Responder(panel.scopeButton),
    nimkit.Responder(panel.closeFilterButton),
    nimkit.Responder(panel.expressionButton),
  ]:
    if not control.isNil and focused == control:
      discard window.makeFirstResponder(panel.fileTree)
      return true
  if panel.filterField.hidden():
    discard panel.showFilter()
    return true
  discard window.makeFirstResponder(panel.filterField)
  return true

protocol FileBrowserToolbarFocus of nimkit.ToolbarFocusProtocol:
  method requestToolbarFocus(
      panel: FileBrowserPanel, focused: nimkit.Responder
  ): Option[bool] =
    some(panel.toggleToolbarFocus(focused))

proc closeFileFilter(panel: FileBrowserPanel, sender: nimkit.DynamicAgent) =
  discard sender
  panel.dismissFilter()

protocol FileFilterFieldCellEditing of nimkit.CellEditingProtocol:
  method fieldEditorForView(
      cell: FileFilterFieldCell, controlView: nimkit.View
  ): nimkit.FieldEditor =
    discard controlView
    cell.editor

protocol FileFilterPromptHitTesting of nimkit.ViewProtocol:
  method pointInside(label: FileFilterPromptLabel, point: nimkit.Point): bool =
    discard label
    discard point
    false

protocol FileFilterEditorCancellation of nimkit.MenuCommandProtocol:
  method cancelOperation(editor: FileFilterFieldEditor, args: nimkit.ActionArgs) =
    discard args
    if not editor.panel.isNil:
      editor.panel{}.dismissFilter()

protocol FileFilterEditorKeyEquivalents of nimkit.ResponderCommandDispatchProtocol:
  method performKeyEquivalent(
      editor: FileFilterFieldEditor, event: nimkit.KeyEvent
  ): bool =
    if event.key == nimkit.keyF and event.modifiers == nimkit.shortcutModifiers() and
        not editor.panel.isNil:
      return editor.panel{}.showFilter()

protocol FileBrowserPanelCommands of nimkit.ResponderCommandDispatchProtocol:
  method performKeyEquivalent(panel: FileBrowserPanel, event: nimkit.KeyEvent): bool =
    if event.key == nimkit.keyF and event.modifiers == nimkit.shortcutModifiers():
      return panel.showFilter()
    if event.modifiers == {nimkit.kmShift} and panel.window() of nimkit.Window and
        nimkit.Window(panel.window()).firstResponder == panel.fileTree:
      case event.key
      of nimkit.keyE:
        panel.fileTree.toggleTreeExpansion()
      of nimkit.keyH:
        panel.selectScope(
          if panel.fileTree.displayMode() == FileTreeDisplayMode.AllFiles:
            FileTreeDisplayMode.VisibleFiles
          else:
            FileTreeDisplayMode.AllFiles
        )
      of nimkit.keyG:
        panel.selectScope(FileTreeDisplayMode.SourceControlChanges)
      of nimkit.keyF:
        panel.selectScope(FileTreeDisplayMode.VisibleFiles)
      of nimkit.keyA:
        panel.selectScope(FileTreeDisplayMode.AllFiles)
      else:
        return
      return true

protocol FileBrowserPanelMenuCommands of nimkit.MenuCommandProtocol:
  method cancelOperation(panel: FileBrowserPanel, args: nimkit.ActionArgs) =
    discard args
    if not panel.filterField.hidden():
      panel.dismissFilter()

protocol FileBrowserPanelLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(panel: FileBrowserPanel) =
    let
      bounds = panel.bounds()
      branchHeight =
        if panel.branchButton.hidden:
          0.0'f32
        else:
          min(FileBrowserControlRowHeight, bounds.size.height)
      searchHeight =
        if panel.filterField.hidden:
          0.0'f32
        else:
          min(
            FileBrowserControlRowHeight +
              (if panel.errorLabel.hidden: 0.0'f32 else: 22.0'f32),
            max(bounds.size.height - branchHeight, 0.0'f32),
          )
      scopeHeight = min(
        FileBrowserControlRowHeight,
        max(bounds.size.height - branchHeight - searchHeight, 0.0'f32),
      )
      treeHeight =
        max(bounds.size.height - branchHeight - searchHeight - scopeHeight, 0.0'f32)
      contentWidth = max(bounds.size.width - FileBrowserControlInset * 2.0'f32, 0.0'f32)
      closeWidth = min(FileBrowserControlHeight, contentWidth / 2.0'f32)
      filterWidth = max(contentWidth - 2 * closeWidth - 12.0'f32, 0.0'f32)
    panel.fileTree.setFrameFromLayout(
      nimkit.rect(0.0'f32, branchHeight + searchHeight, bounds.size.width, treeHeight)
    )
    panel.filterField.setFrameFromLayout(
      nimkit.rect(
        FileBrowserControlInset,
        branchHeight + FileBrowserControlInset,
        filterWidth,
        min(FileBrowserControlHeight, searchHeight),
      )
    )
    panel.promptLabel.setFrameFromLayout(
      nimkit.rect(
        FileBrowserControlInset + 10.0'f32,
        branchHeight + FileBrowserControlInset,
        max(filterWidth - 20.0'f32, 0.0'f32),
        min(FileBrowserControlHeight, searchHeight),
      )
    )
    panel.expressionButton.setFrameFromLayout(
      nimkit.rect(
        FileBrowserControlInset + filterWidth + 6.0'f32,
        branchHeight + FileBrowserControlInset,
        closeWidth,
        min(FileBrowserControlHeight, searchHeight),
      )
    )
    panel.closeFilterButton.setFrameFromLayout(
      nimkit.rect(
        FileBrowserControlInset + filterWidth + closeWidth + 12.0'f32,
        branchHeight + FileBrowserControlInset,
        closeWidth,
        min(FileBrowserControlHeight, searchHeight),
      )
    )
    panel.errorLabel.setFrameFromLayout(
      nimkit.rect(
        FileBrowserControlInset,
        branchHeight + FileBrowserControlRowHeight,
        contentWidth,
        max(searchHeight - FileBrowserControlRowHeight, 0.0'f32),
      )
    )
    panel.scopeButton.setFrameFromLayout(
      nimkit.rect(
        FileBrowserControlInset,
        branchHeight + searchHeight + treeHeight + FileBrowserControlInset,
        contentWidth,
        min(FileBrowserControlHeight, scopeHeight),
      )
    )
    panel.branchButton.setFrameFromLayout(
      nimkit.rect(
        FileBrowserControlInset,
        FileBrowserControlInset,
        contentWidth,
        min(FileBrowserControlHeight, branchHeight),
      )
    )

proc newFileTree*(
    rootPath = "",
    frame: nimkit.Rect = nimkit.AutoRect,
    directoryEntryLimit: Positive = DefaultFileBrowserEntryLimit,
    indentationPerLevel: float32 = DefaultFileTreeIndentation,
): FileTree =
  ## Create a file tree with configurable hierarchy spacing in points.
  result = FileTree(xDisplayMode: FileTreeDisplayMode.VisibleFiles)
  result.initOutlineViewFields(frame)
  result.indentationPerLevel = indentationPerLevel
  result.xWorkspaceFiles = newWorkspaceFiles(entryLimit = directoryEntryLimit)
  result.xWorkspaceFiles.connect(workspaceFilesDidChange, result, applyWorkspaceFiles)
  result.xWorkspaceFiles.connect(
    workspaceRepositoryDidChange, result, workspaceGitChanged
  )
  result.xGitFileStates = initTable[string, gitstatus.GitFileState]()
  result.xGitDescendantStates = initTable[string, gitstatus.GitFileState]()
  result.xGitChildren = initTable[string, seq[string]]()
  result.xVisibleChildren = initTable[string, seq[string]]()
  result.xMatchingPaths = initHashSet[string]()
  discard result.withProtocol(FileTreeDataSource)
  discard result.withProtocol(FileTreeTableDelegate)
  discard nimkit.DynamicAgent(result).pushMethods(FileTreeEvents.init())
  result.outlineDataSource = result
  result.outlineColumn().title = "Files"
  result.outlineColumn().width = 260.0'f32
  result.outlineColumn().sizingPolicy = nimkit.tcspFlexible
  result.columnSizing = nimkit.tvcsFill
  result.showsHeader = false
  result.rowHeight = 24.0'f32
  result.selectionMode = nimkit.tsmSingle
  result.usesAlternatingRowBackgrounds = false
  result.showsRowSeparators = false
  result.connect(nimkit.rowWasActivated, result, fileTreeRowWasActivated)
  result.rootPath = rootPath

proc newFileBrowserPanel*(tree: FileTree): FileBrowserPanel =
  ## Wrap a file tree with live filtering and a persistent display-scope popup.
  let
    filterField = nimkit.newTextField()
    scopeMenu = nimkit.newMenu("Files Shown")
    scopeButton = nimkit.newPopupMenuButton(tree.displayMode().title(), scopeMenu)
    branchButton =
      nimkit.newPopupMenuButton("Git branch", nimkit.newMenu("Git branches"))
    closeFilterButton = newSearchButton("×", symbol = true)
    promptLabel = FileFilterPromptLabel()
  promptLabel.initLabelFields("Filter Files")
  discard promptLabel.withProtocol(FileFilterPromptHitTesting)
  result = FileBrowserPanel(
    fileTree: tree,
    filterField: filterField,
    scopeButton: scopeButton,
    branchButton: branchButton,
    closeFilterButton: closeFilterButton,
    expressionButton: newExpressionButton(),
    errorLabel: nimkit.newStatusLabel(""),
    promptLabel: promptLabel,
  )
  result.initViewFields()
  result.clipsToBounds = true

  var panel: BackRef[FileBrowserPanel]
  panel.target = result
  let editor = FileFilterFieldEditor(panel: panel)
  editor.initFieldEditorFields()
  discard editor.withProtocol(FileFilterEditorCancellation)
  discard editor.withProtocol(FileFilterEditorKeyEquivalents)
  let cell = FileFilterFieldCell(editor: editor)
  cell.initTextFieldCellFields()
  discard cell.withProtocol(FileFilterFieldCellEditing)
  filterField.setCell(cell)

  result.addSubview(tree)
  result.addSubview(filterField)
  result.addSubview(promptLabel)
  result.addSubview(closeFilterButton)
  result.addSubview(result.expressionButton)
  result.addSubview(result.errorLabel)
  result.addSubview(scopeButton)
  result.addSubview(branchButton)
  # Cascading menus need room beyond the clipped sidebar and a native popup's bounds.
  branchButton.popupPresentation = nimkit.ppInline
  let branchMenuDelegate = BranchMenuDelegate(panel: panel)
  discard branchMenuDelegate.withProtocol(FileBrowserBranchMenuDelegate)
  branchButton.menu().delegate = branchMenuDelegate
  branchButton.toolTip =
    when defined(macosx):
      "Hold Option for branch actions"
    else:
      "Hold Alt for branch actions"
  branchButton.hidden = true
  tree.onGitStatus = proc(snapshot: gitstatus.GitStatusSnapshot) =
    discard snapshot
    if not panel.isNil:
      panel{}.updateBranches()
  discard result.withProtocol(FileBrowserPanelCommands)
  discard result.withProtocol(FileBrowserPanelMenuCommands)
  discard result.withProtocol(FileBrowserPanelLayout)
  discard result.withProtocol(FileBrowserToolbarFocus)

  let closeAction = nimkit.actionSelector(FileTreeCloseFilterAction)
  for mode in FileTreeDisplayMode:
    discard scopeMenu.add(newScopeMenuItem(result, mode))
  closeFilterButton.target =
    nimkit.newActionTarget(closeAction, result, closeFileFilter)
  closeFilterButton.action = closeAction
  result.expressionButton.state =
    if tree.regularExpression: nimkit.bsOn else: nimkit.bsOff
  result.expressionButton.action =
    nimkit.actionSelector(sig"kosmo.fileFilterExpressions")
  result.expressionButton.target = nimkit.newActionTarget(
    result.expressionButton.action, result
  ) do(panel: FileBrowserPanel, sender: nimkit.DynamicAgent):
    panel.fileTree.regularExpression = panel.expressionButton.state == nimkit.bsOn
    panel.filterTextDidChange(sender)
    discard panel.showFilter()
  closeFilterButton.accessibilityLabel = "Close file filter"
  closeFilterButton.toolTip = "Close file filter"
  filterField.accessibilityLabel = "Filter files"
  scopeButton.accessibilityLabel = "Files shown"
  filterField.hidden = true
  promptLabel.hidden = true
  result.setFilterButtonsHidden(true)
  result.errorLabel.hidden = true
  filterField.connect(nimkit.textDidChange, result, filterTextDidChange)
  result.syncScopeControl()
