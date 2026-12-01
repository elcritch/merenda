## Asynchronous Git work-tree status snapshots backed by a Sigils worker pool.

import std/[monotimes, os, strutils, tables, times]

import sigils/[core, threadProxies, threads]
import ../../foundation/[backgroundworkers, timerthreads]
import ./[branches, processes, worktrees]

export branches except
  GitBranchMergeCache, readGitBranches, readGitRemoteBranches, removeGitBranches
export worktrees except readGitWorktrees, createGitWorktree, removeGitWorktree

const DefaultGitStatusRefreshInterval*: Duration = initDuration(seconds = 3)

type
  GitFileState* = enum
    gfsModified
    gfsAdded
    gfsDeleted
    gfsRenamed
    gfsUntracked
    gfsConflicted
    gfsIgnored

  GitStatusEntry* = object
    path*: string
    originalPath*: string
    state*: GitFileState
    indexCode*: char
    workTreeCode*: char

  GitStatusSnapshot* = object
    rootPath*: string
    branch*: string
    branches*: seq[string]
    branchInfo*: seq[GitBranchInfo]
    remoteBranches*: seq[string] ## Remote-tracking branches, such as `origin/topic`.
    cleanupBase*: string
    worktrees*: seq[GitWorktreeInfo]
    entries*: seq[GitStatusEntry]
    isRepository*: bool
    errorMessage*: string
    workerThreadId*: int

  GitRepositoryAction* {.pure.} = enum
    SwitchBranch
    CheckOutRemoteBranch
    PullCurrentBranch
    UpdateBranch
    CleanupBranches
    DeleteBranch
    CreateWorktree
    RemoveWorktree

  GitActionRequest = object
    branch: string
    selected: seq[GitBranchInfo]
    worktree: GitWorktreeInfo
    worktreeRequest: GitWorktreeRequest
    force: bool

  GitStatusWorker = ref object of AgentActor
    branchCaches: Table[string, GitBranchMergeCache]

  GitStatusRefreshTicker = ref object of AgentActor

  GitStatusService* = ref object of Agent
    xPool: SigilThreadPoolPtr
    xWorker: AgentProxy[GitStatusWorker]
    xTimerThread: NimkitTimerThreadPtr
    xTicker: AgentProxy[GitStatusRefreshTicker]
    xTimer: SigilTimer
    xRootPaths: seq[string]
    xLastSnapshot: GitStatusSnapshot
    xNextIdentifier: uint64
    xActiveIdentifier: uint64
    xRefreshPending: bool
    xChangingRepository: bool
    xClosed: bool

proc nextNulField(output: string, cursor: var int): string =
  if cursor >= output.len:
    return
  let fieldEnd = output.find('\0', cursor)
  if fieldEnd < 0:
    result = output[cursor ..^ 1]
    cursor = output.len
  else:
    result = output[cursor ..< fieldEnd]
    cursor = fieldEnd + 1

func gitFileState(code: string): GitFileState =
  if code == "??":
    return gfsUntracked
  if code == "!!":
    return gfsIgnored
  let
    indexCode =
      if code.len > 0:
        code[0]
      else:
        ' '
    workTreeCode =
      if code.len > 1:
        code[1]
      else:
        ' '
  if indexCode == 'U' or workTreeCode == 'U' or code in ["AA", "DD"]:
    gfsConflicted
  elif indexCode == 'D' or workTreeCode == 'D':
    gfsDeleted
  elif indexCode == 'R' or workTreeCode == 'R':
    gfsRenamed
  elif indexCode in {'A', 'C'} or workTreeCode in {'A', 'C'}:
    gfsAdded
  else:
    gfsModified

func absoluteGitPath(rootPath, relativePath: string): string =
  normalizedPath(rootPath / relativePath)

func rootRelativeGitPath(path, repositoryPrefix: string): string =
  if repositoryPrefix.len > 0 and path.startsWith(repositoryPrefix):
    path[repositoryPrefix.len ..^ 1]
  else:
    path

proc parseGitStatusPorcelain*(
    rootPath, output: string, repositoryPrefix = ""
): seq[GitStatusEntry] =
  ## Parse `git status --porcelain=v1 -z` output into absolute paths.
  let root = absolutePath(rootPath)
  var cursor = 0
  while cursor < output.len:
    let record = output.nextNulField(cursor)
    if record.len >= 3:
      let
        code = record[0 .. 1]
        relativePath = record[3 ..^ 1].rootRelativeGitPath(repositoryPrefix)
        renamed = code[0] in {'R', 'C'} or code[1] in {'R', 'C'}
        originalRelativePath =
          if renamed:
            output.nextNulField(cursor).rootRelativeGitPath(repositoryPrefix)
          else:
            ""
      result.add GitStatusEntry(
        path: absoluteGitPath(root, relativePath),
        originalPath:
          if originalRelativePath.len > 0:
            absoluteGitPath(root, originalRelativePath)
          else:
            "",
        state: gitFileState(code),
        indexCode: code[0],
        workTreeCode: code[1],
      )

proc readGitStatus(
    rootPath: string, cache: var GitBranchMergeCache
): GitStatusSnapshot =
  result.rootPath = absolutePath(rootPath)
  result.workerThreadId = getThreadId()
  if not dirExists(result.rootPath):
    result.errorMessage = "Git status root is not a directory: " & result.rootPath
    return

  try:
    let repository =
      runGitCommand(result.rootPath, ["rev-parse", "--show-toplevel", "--show-prefix"])
    if repository.exitCode != 0:
      result.errorMessage = repository.output.strip()
      return
    let
      repositoryLines = repository.output.splitLines()
      worktreePath = repositoryLines[0].strip()
      repositoryPrefix =
        if repositoryLines.len > 1:
          repositoryLines[1].strip()
        else:
          ""
      status = runGitCommand(
        result.rootPath,
        [
          "status", "--porcelain=v1", "-z", "--untracked-files=all",
          "--ignored=matching", "--", ".",
        ],
      )
    if status.exitCode == 0:
      result.isRepository = true
      let current = runGitCommand(result.rootPath, ["symbolic-ref", "--quiet", "HEAD"])
      if current.exitCode == 0:
        let reference = current.output.strip()
        const branchPrefix = "refs/heads/"
        result.branch =
          if reference.startsWith(branchPrefix):
            reference[branchPrefix.len .. ^1]
          else:
            reference
      else:
        let head = runGitCommand(result.rootPath, ["rev-parse", "--short", "HEAD"])
        if head.exitCode == 0:
          result.branch = "Detached HEAD · " & head.output.strip()
      let branches = readGitBranches(result.rootPath, cache)
      result.cleanupBase = branches.base
      result.branchInfo = branches.branches
      for branch in result.branchInfo:
        result.branches.add branch.name
      result.remoteBranches = readGitRemoteBranches(result.rootPath)
      result.worktrees = readGitWorktrees(result.rootPath, worktreePath)
      result.entries =
        parseGitStatusPorcelain(result.rootPath, status.output, repositoryPrefix)
      let gitMetadataPath = normalizedPath(result.rootPath / ".git")
      if dirExists(gitMetadataPath) or fileExists(gitMetadataPath) or
          symlinkExists(gitMetadataPath):
        result.entries.add GitStatusEntry(
          path: gitMetadataPath, state: gfsIgnored, indexCode: '!', workTreeCode: '!'
        )
    else:
      result.errorMessage = status.output.strip()
  except CatchableError:
    result.errorMessage = getCurrentExceptionMsg()

proc executeGitStatus(
  worker: AgentProxy[GitStatusWorker], identifier: uint64, rootPaths: seq[string]
) {.signal.}

proc gitStatusFinished(
  worker: GitStatusWorker, identifier: uint64, snapshots: seq[GitStatusSnapshot]
) {.signal.}

proc executeGitStatus(
    worker: GitStatusWorker, identifier: uint64, rootPaths: seq[string]
) {.slot.} =
  var snapshots: seq[GitStatusSnapshot]
  for root in rootPaths:
    snapshots.add readGitStatus(
      root, worker.branchCaches.mgetOrPut(root, GitBranchMergeCache())
    )
  emit worker.gitStatusFinished(identifier, snapshots)

proc gitStatusRefreshTicked(ticker: GitStatusRefreshTicker) {.signal.}
proc refresh*(service: GitStatusService): bool {.discardable.}

proc executeGitAction(
  worker: AgentProxy[GitStatusWorker],
  root: string,
  action: GitRepositoryAction,
  request: GitActionRequest,
) {.signal.}

proc gitActionFinished(
  worker: GitStatusWorker,
  root, branch: string,
  action: GitRepositoryAction,
  code: int,
  output: string,
) {.signal.}

proc gitActionArguments(
    root, branch: string, action: GitRepositoryAction
): seq[string] =
  case action
  of GitRepositoryAction.SwitchBranch:
    @["switch", "--no-guess", "--", branch]
  of GitRepositoryAction.CheckOutRemoteBranch:
    # Create a local branch named after the remote branch and track it.
    let reference = "refs/remotes/" & branch
    if runGitCommand(root, ["check-ref-format", reference]).exitCode == 0 and
        runGitCommand(root, ["show-ref", "--verify", "--quiet", reference]).exitCode == 0:
      return @["switch", "--track", "--", branch]
    @[]
  of GitRepositoryAction.PullCurrentBranch:
    @["pull", "--ff-only"]
  of GitRepositoryAction.UpdateBranch:
    let reference = "refs/heads/" & branch
    if runGitCommand(root, ["check-ref-format", reference]).exitCode == 0 and
        runGitCommand(root, ["show-ref", "--verify", "--quiet", reference]).exitCode == 0:
      return @["fetch", "--", "origin", reference & ":" & reference]
    @[]
  of GitRepositoryAction.CleanupBranches, GitRepositoryAction.DeleteBranch,
      GitRepositoryAction.CreateWorktree, GitRepositoryAction.RemoveWorktree:
    @[]

proc executeGitAction(
    worker: GitStatusWorker,
    root: string,
    action: GitRepositoryAction,
    request: GitActionRequest,
) {.slot.} =
  let branch = request.branch
  var command: GitCommandResult
  case action
  of GitRepositoryAction.CleanupBranches, GitRepositoryAction.DeleteBranch:
    command = removeGitBranches(
      root,
      request.selected,
      action == GitRepositoryAction.CleanupBranches,
      worker.branchCaches.mgetOrPut(root, GitBranchMergeCache()),
    )
  of GitRepositoryAction.CreateWorktree:
    command = createGitWorktree(root, request.worktreeRequest)
  of GitRepositoryAction.RemoveWorktree:
    command = removeGitWorktree(root, request.worktree, request.force)
  else:
    let arguments = gitActionArguments(root, branch, action)
    command =
      if arguments.len > 0:
        runGitCommand(root, arguments, timeoutMilliseconds = 120_000)
      else:
        GitCommandResult(
          exitCode: 1,
          output:
            if action == GitRepositoryAction.CheckOutRemoteBranch:
              "The selected remote branch no longer exists."
            else:
              "The selected local branch no longer exists.",
        )
  emit worker.gitActionFinished(root, branch, action, command.exitCode, command.output)

proc gitBranchDidSwitch*(
  service: GitStatusService, root, branch: string, code: int, output: string
) {.signal.}

# A created worktree reports its path as `output`.
proc gitRepositoryDidUpdate*(
  service: GitStatusService,
  root, branch: string,
  action: GitRepositoryAction,
  code: int,
  output: string,
) {.signal.}

proc completeGitAction(
    service: GitStatusService,
    root, branch: string,
    action: GitRepositoryAction,
    code: int,
    output: string,
) {.slot.} =
  if service.xClosed:
    return
  service.xChangingRepository = false
  if action in
      {GitRepositoryAction.SwitchBranch, GitRepositoryAction.CheckOutRemoteBranch}:
    emit service.gitBranchDidSwitch(root, branch, code, output)
  else:
    emit service.gitRepositoryDidUpdate(root, branch, action, code, output)
  discard service.refresh()

proc queueGitAction(
    service: GitStatusService,
    root: string,
    action: GitRepositoryAction,
    request: GitActionRequest,
): bool =
  if service.isNil or service.xClosed or service.xChangingRepository or
      root notin service.xRootPaths:
    return
  service.xChangingRepository = true
  emit service.xWorker.executeGitAction(root, action, request)
  true

proc performGitAction*(
    service: GitStatusService, root, branch: string, action: GitRepositoryAction
): bool {.discardable.} =
  ## Queue a Git action for a monitored repository on the status worker.
  action in {
    GitRepositoryAction.SwitchBranch, GitRepositoryAction.CheckOutRemoteBranch,
    GitRepositoryAction.PullCurrentBranch, GitRepositoryAction.UpdateBranch,
  } and service.queueGitAction(root, action, GitActionRequest(branch: branch))

proc removeBranches*(
    service: GitStatusService,
    root: string,
    selected: seq[GitBranchInfo],
    mergedOnly: bool,
): bool {.discardable.} =
  ## Revalidate the confirmed branch tips on the worker before deleting them.
  if selected.len == 0 or (not mergedOnly and selected.len != 1):
    return
  let action =
    if mergedOnly:
      GitRepositoryAction.CleanupBranches
    else:
      GitRepositoryAction.DeleteBranch
  let branch =
    if selected.len == 1:
      selected[0].name
    else:
      ""
  service.queueGitAction(
    root, action, GitActionRequest(branch: branch, selected: selected)
  )

proc createWorktree*(
    service: GitStatusService, root: string, request: GitWorktreeRequest
): bool {.discardable.} =
  ## Queue `git worktree add` for a monitored repository.
  request.branch.len > 0 and
    service.queueGitAction(
      root,
      GitRepositoryAction.CreateWorktree,
      GitActionRequest(branch: request.branch, worktreeRequest: request),
    )

proc removeWorktree*(
    service: GitStatusService, root: string, worktree: GitWorktreeInfo, force = false
): bool {.discardable.} =
  ## Revalidate a linked worktree on the worker, then `git worktree remove` it.
  ## `force` discards its uncommitted changes.
  not worktree.main and worktree.path.len > 0 and
    service.queueGitAction(
      root,
      GitRepositoryAction.RemoveWorktree,
      GitActionRequest(branch: worktree.branch, worktree: worktree, force: force),
    )

proc switchBranch*(
    service: GitStatusService, root, branch: string
): bool {.discardable.} =
  service.performGitAction(root, branch, GitRepositoryAction.SwitchBranch)

proc checkOutRemoteBranch*(
    service: GitStatusService, root, remoteBranch: string
): bool {.discardable.} =
  ## Switch to a new local branch tracking `remoteBranch`, such as `origin/topic`.
  ## Completion is reported through `gitBranchDidSwitch`.
  service.performGitAction(root, remoteBranch, GitRepositoryAction.CheckOutRemoteBranch)

proc emitGitStatusRefreshTick(ticker: GitStatusRefreshTicker) {.slot.} =
  emit ticker.gitStatusRefreshTicked()

proc gitStatusDidRefresh*(
  service: GitStatusService, snapshot: GitStatusSnapshot
) {.signal.}

proc completeGitStatus(
    service: GitStatusService, identifier: uint64, snapshots: seq[GitStatusSnapshot]
) {.slot.} =
  if service.xClosed or identifier != service.xActiveIdentifier:
    return
  service.xActiveIdentifier = 0
  for snapshot in snapshots:
    if not service.xRefreshPending and snapshot.rootPath in service.xRootPaths:
      if snapshot.rootPath == service.xRootPaths[0]:
        service.xLastSnapshot = snapshot
      emit service.gitStatusDidRefresh(snapshot)
  let refreshPending = service.xRefreshPending
  service.xRefreshPending = false
  if refreshPending:
    discard service.refresh()

proc requestPeriodicGitStatusRefresh(service: GitStatusService) {.slot.} =
  # A slow scan must finish before the next periodic scan is requested.
  if service.xActiveIdentifier == 0:
    discard service.refresh()

proc rootPath*(service: GitStatusService): string =
  ## Return the first monitored root.
  if not service.isNil and service.xRootPaths.len > 0:
    result = service.xRootPaths[0]

proc rootPaths*(service: GitStatusService): seq[string] =
  ## Return the folders refreshed by this service's single worker.
  if not service.isNil:
    result = service.xRootPaths

proc `rootPaths=`*(service: GitStatusService, rootPaths: openArray[string]) =
  ## Replace the monitored roots, coalescing updates with any active refresh.
  if service.isNil or service.xClosed:
    return
  var next: seq[string]
  for root in rootPaths:
    if root.len > 0:
      let path = normalizedPath(absolutePath(root))
      if path notin next:
        next.add path
  if service.xRootPaths == next:
    return
  service.xRootPaths = next
  service.xLastSnapshot = GitStatusSnapshot(rootPath: service.rootPath())
  if service.xActiveIdentifier != 0:
    service.xRefreshPending = next.len > 0
  elif next.len > 0:
    discard service.refresh()

proc `rootPath=`*(service: GitStatusService, rootPath: string) =
  ## Replace the monitored folders with a single root; empty clears them.
  service.rootPaths = [rootPath]

proc lastSnapshot*(service: GitStatusService): lent GitStatusSnapshot =
  ## Return the most recent completed snapshot for the first monitored root.
  service.xLastSnapshot

func isRefreshing*(service: GitStatusService): bool =
  not service.isNil and service.xActiveIdentifier != 0

proc refresh*(service: GitStatusService): bool {.discardable.} =
  ## Request one status refresh, coalescing requests while Git is already running.
  if service.isNil or service.xClosed or service.xRootPaths.len == 0:
    return
  if service.xActiveIdentifier != 0:
    service.xRefreshPending = true
    return
  inc service.xNextIdentifier
  service.xActiveIdentifier = service.xNextIdentifier
  emit service.xWorker.executeGitStatus(service.xActiveIdentifier, service.xRootPaths)
  true

proc newGitStatusService*(
    rootPath = "", refreshInterval: Duration = DefaultGitStatusRefreshInterval
): GitStatusService =
  ## Start a one-worker Git service and optionally refresh it on an interval.
  startLocalThreadDefault()
  result = GitStatusService(xPool: backgroundWorkerPool())
  var worker = GitStatusWorker()
  result.xWorker = worker.moveToThread(result.xPool)
  connectThreaded(result.xWorker, executeGitStatus, result.xWorker, executeGitStatus)
  connectThreaded(result.xWorker, executeGitAction, result.xWorker, executeGitAction)
  connectThreaded(
    result.xWorker, gitActionFinished, result, GitStatusService.completeGitAction()
  )
  connectThreaded(
    result.xWorker, gitStatusFinished, result, GitStatusService.completeGitStatus()
  )

  if refreshInterval.inNanoseconds > 0:
    result.xTimerThread = backgroundTimerThread()
    var ticker = GitStatusRefreshTicker()
    result.xTicker = ticker.moveToThread(result.xTimerThread)
    result.xTimer = newSigilTimer(refreshInterval)
    connectThreaded(
      result.xTimer,
      timeout,
      result.xTicker,
      GitStatusRefreshTicker.emitGitStatusRefreshTick(),
    )
    connectThreaded(
      result.xTicker,
      gitStatusRefreshTicked,
      result,
      GitStatusService.requestPeriodicGitStatusRefresh(),
    )
    result.xTimer.start(result.xTimerThread)

  result.rootPath = rootPath

proc poll*(service: GitStatusService): int {.discardable.} =
  ## Deliver completed status snapshots on the service's owning thread.
  if not service.isNil:
    getCurrentSigilThread().pollAll(NonBlocking)

proc waitForIdle*(
    service: GitStatusService, timeoutMilliseconds: Natural = 5_000
): bool {.discardable.} =
  ## Poll until the active and coalesced refreshes have completed.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while (
    service.isRefreshing() or service.xRefreshPending or service.xChangingRepository
  ) and getMonoTime() < deadline
  :
    discard service.poll()
    if service.isRefreshing() or service.xRefreshPending or service.xChangingRepository:
      sleep(1)
  discard service.poll()
  not service.isRefreshing() and not service.xRefreshPending and
    not service.xChangingRepository

proc close*(service: GitStatusService) =
  ## Cancel this subscription, leaving the shared workers available to other clients.
  if service.isNil or service.xClosed:
    return
  service.xClosed = true
  if not service.xTimer.isNil and not service.xTimerThread.isNil:
    service.xTimer.cancel(service.xTimerThread)
  if not service.xTimer.isNil and not service.xTicker.isNil:
    service.xTimer.disconnect(timeout, service.xTicker)
  if not service.xTicker.isNil:
    service.xTicker.disconnect(gitStatusRefreshTicked, service)
  if not service.xWorker.isNil:
    service.xWorker.disconnect(gitStatusFinished, service)
    service.xWorker.disconnect(gitActionFinished, service)
    service.xWorker.disconnect(executeGitStatus, service.xWorker)
    service.xWorker.disconnect(executeGitAction, service.xWorker)
  discard service.poll()
  service.xTimer = nil
  service.xTicker = nil
  service.xTimerThread = nil
  service.xWorker = nil
  service.xPool = nil
  service.xActiveIdentifier = 0
  service.xRefreshPending = false

var gitStatusWorkerLifetime {.used.}: BackgroundWorkerLifetime
