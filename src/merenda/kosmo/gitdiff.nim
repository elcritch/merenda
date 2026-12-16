## Standard Git hunks in retained native sections with full-context syntax highlighting.

import std/[atomics, isolation, monotimes, os, sets, strutils, tables, times, unicode]
from std/options import Option, some, none, isSome, get
import sigils/[core, threadProxies, threads]
import threading/smartptrs
import merenda/nimkit
import merenda/nimkit/[core as nimkitSelectors, mainthread, viewgeometry]
import ../foundation/[backgroundworkers, backrefs]
import ../services/git/processes
import ../services/backgroundprocesses
import ./[projecttabs, readerpresentation]
import ./themetargets
import ./panehost
import ./scrolling

import ./[hintsmode, viewerbuttons, viewersearch, vscodegrammars]

const
  KosmoGitDiffTabIdentifier* = "kosmo.gitDiff"
    ## Namespace for project-specific identifiers returned by `gitDiffTabIdentifier`.
  GitDiffRefreshDebounceInterval = initDuration(milliseconds = 300)
  GitDiffCommandPollInterval = initDuration(seconds = 2)
  GitDiffRepositoryAutoRefreshToolTip =
    "Automatically refresh Git diff when files change"
  GitDiffCommandTimeoutMilliseconds = 60_000
  GitDiffCommandOutputLimit* = 8 * 1024 * 1024
  GitDiffReservedSummaryHeight = 240.0'f32
  # Highlighting runs on backgroundWorkerPool, so this deadline does not block the UI.
  GitDiffHighlightTimeBudgetMs = 6000
  GitDiffMaximumHighlightSourceBytes = 1 * 1024 * 1024
  GitDiffMaximumHighlightQueuedBytes = 8 * 1024 * 1024
  GitDiffMaximumHighlightCachedBytes = 16 * 1024 * 1024
  GitDiffDefaultPerFileByteLimit* = 2 * 1024 * 1024
  GitDiffDefaultTotalByteLimit* = 32 * 1024 * 1024
  GitDiffAutoExpandLineLimit* = 400
  GitDiffAutoExpandByteLimit* = 20 * 1024
  GitDiffDefaultFileLimit* = 10_000
  GitDiffCardPadding = 10.0'f32 ## Inner horizontal padding of each file's shaded card.
  GitDiffMetadataOutputByteLimit = 16 * 1024 * 1024
  GitDiffDisclosureButtonPoolLimit = 128
  GitDiffFromRevisionIdentifierPrefix = "kosmo.gitDiff.from."
  GitDiffToRevisionIdentifierPrefix = "kosmo.gitDiff.to."
  GitDiffWorkingTreeSymbol = "^*"
  GitDiffParentCommitTitle = "Parent"
  GitDiffParentCommitSuffix = "~parent" ## Resolved by Kosmo before running a diff.
  GitDiffHistoryChoices = [
    (title: "-", suffix: ""),
    (title: "^", suffix: "^"),
    (title: "^2", suffix: "~2"),
    (title: "^3", suffix: "~3"),
    (title: GitDiffParentCommitTitle, suffix: GitDiffParentCommitSuffix),
  ]

proc gitDiffTabIdentifier*(rootPath: string): string =
  ## Return the stable document identifier for a project's Git diff viewer.
  projectTabIdentifier(KosmoGitDiffTabIdentifier, rootPath)

type
  GitDiffHighlightKey = tuple[source, language: string]

  GitDiffReservationKind = enum
    gdrQueued
    gdrCached

  GitDiffSource* = enum
    gdsRepository
    gdsStandardInput

  GitDiffComparisonKind* = enum
    ## How the Git diff comparison endpoints are selected.
    gdckWorkingTree
    ## Compatibility for callers using the original merge-base-to-HEAD comparison.
    gdckBranch
    ## A comparison between two explicitly selected Git revisions.
    gdckRevisionRange

  GitDiffComparison* = object
    ## A working-tree or revision comparison shown by the Git diff viewer.
    kind*: GitDiffComparisonKind
    branch*: string ## Local branch used by the legacy gdckBranch comparison.
    fromRevision*: string ## Left revision for gdckRevisionRange.
    toRevision*: string ## Right revision for gdckRevisionRange.
    toWorkingTree*: bool ## Compare fromRevision with the working tree.
    pullRequestRepository*: string ## Fetch PR refs from this repository when set.
    pullRequestBaseBranch*: string
    pullRequestHeadBranch*: string
    pullRequestNumber*: int

  GitDiffRevisionChoice* = object
    title*: string ## Human-readable branch or revision expression.
    revision*: string ## Git revision expression, fully qualified for local branches.

  GitDiffRevisionSide = enum
    gdrsFrom
    gdrsTo

  GitDiffFileStatus* = enum
    gdfsModified
    gdfsAdded
    gdfsDeleted
    gdfsRenamed
    gdfsCopied
    gdfsTypeChanged
    gdfsConflicted
    gdfsUntracked

  GitDiffPatchState* = enum
    gdpsUnloaded
    gdpsLoaded
    gdpsSkipped
    gdpsFailed

  GitDiffPatchLimits* = object
    perFileBytes*: int
    totalBytes*: int

  GitDiffPatchRequest = object
    path: string
    generation: uint64
    explicit: bool

  GitFileDiff* = object
    path*: string
    patch*: string ## Standard three-line-context patch displayed by the viewer.
    syntaxPatch*: string ## Full-context patch used only for language highlighting.
    additions*, deletions*: int
    binary*: bool
    status*: GitDiffFileStatus
    patchState*: GitDiffPatchState
    requiresExplicitLoad*: bool
    large*: bool ## Exceeds the default auto-expansion limit.
    patchBytes*: int
    errorMessage*: string
    revision*: string

  GitDiffSnapshot* = object
    source*: GitDiffSource
    rootPath*: string
    scopePath*: string ## Absolute file or folder path; empty for the whole repository.
    branch*: string
    comparison*: GitDiffComparison ## Comparison used to produce this snapshot.
    branches*: seq[string] ## Local branches available for comparison.
    hasHead*: bool
    files*: seq[GitFileDiff]
    revisions*: seq[GitDiffRevisionChoice] ## Local branch tips and recent ancestors.
    fileLimitReached*: bool
    errorMessage*: string
    revision*: string
    patchComparison: GitDiffComparison ## Resolved endpoints for lazy patch loads.

  GitDiffControl = object
    cancelled: Atomic[bool]
    highlightQueuedBytes: Atomic[int64]
    highlightCachedBytes: Atomic[int64]

  GitDiffHighlightRequestState = object
    generation: Atomic[uint64]

  GitDiffByteReservation = object
    control: SharedPtr[GitDiffControl]
    kind: GitDiffReservationKind
    bytes: int64

template releaseReservationAccounting(
    reservation: GitDiffByteReservation, reservedBytes: int64
) =
  if reservedBytes > 0 and not reservation.control.isNil:
    case reservation.kind
    of gdrQueued:
      discard reservation.control[].highlightQueuedBytes.fetchSub(
        reservedBytes, moAcquireRelease
      )
    of gdrCached:
      discard reservation.control[].highlightCachedBytes.fetchSub(
        reservedBytes, moAcquireRelease
      )

proc `=destroy`(reservation: var GitDiffByteReservation) =
  releaseReservationAccounting(reservation, reservation.bytes)
  `=destroy`(reservation.control)

type
  GitDiffWorker = ref object of AgentActor

  GitDiffHighlightWorker = ref object of AgentActor
    key: GitDiffHighlightKey
    spans: seq[nimkit.SyntaxTokenSpan]
    cached: bool
    grammars: nimkit.MatterGrammarCache
    grammarSources: seq[nimkit.MatterGrammarSource]
    cacheReservation: SharedPtr[GitDiffByteReservation]

  GitDiffHighlightResult = object
    path: string
    source: string
    runs: seq[nimkit.TextAttributeRun]
    errorMessage: string
    generation: uint64
    built: bool
    threadId: int

  GitDiffFileLoadResult = object
    file: GitFileDiff
    comparison: GitDiffComparison
    generation: uint64
    threadId: int

  GitDiffDisclosureButton = ref object of nimkit.Button
    panel: BackRef[KosmoGitDiffPanel]
    fileIndex: int
    filePath: string
    expanded: bool
    styleGeneration: uint64
    openButton: nimkit.Button

  GitDiffTextView = ref object of nimkit.TextView

  GitDiffDocumentView = ref object of nimkit.View
    panel: BackRef[KosmoGitDiffPanel]

  GitDiffSection = object
    textView: GitDiffTextView
    disclosureButton: GitDiffDisclosureButton
    status: GitDiffFileStatus
    revision: string
    patch: string
    syntaxPatch: string
    queuedKey: GitDiffHighlightKey
    queuedVisibleSource: string
    queuedStyleGeneration: uint64
    highlightRequestState: SharedPtr[GitDiffHighlightRequestState]
    patchState: GitDiffPatchState
    requiresExplicitLoad: bool
    patchError: string
    patchBytes: int
    additions: int
    deletions: int
    binary: bool
    generation: uint64
    loadGeneration: uint64
    patchPending: bool
    pending: bool
    ready: bool
    layoutStarted: bool
    contentHeight: float32

  GitDiffSectionGeometry = object
    heading: nimkit.Rect
    content: nimkit.Rect

  GitDiffKeyEquivalentHandler* = proc(event: nimkit.KeyEvent): bool {.closure.}

  KosmoGitDiffPanel* = ref object of nimkit.View
    search: KosmoViewerSearch
    pendingSearchMatch: KosmoViewerMatch
    searchRevealPending: bool
    markdownView*: nimkit.MarkdownView
    scrollView*: nimkit.ScrollView
    documentView*: nimkit.View
    refreshButton*: nimkit.Button
    comparisonButton*: nimkit.PopupMenuButton ## Compatibility alias for the To selector.
    fromRevisionButton*: nimkit.PopupMenuButton ## Selects the left diff revision.
    toRevisionButton*: nimkit.PopupMenuButton ## Selects the right diff revision.
    fromHistoryButton*: nimkit.PopupMenuButton
      ## First-parent history for the left revision.
    toHistoryButton*: nimkit.PopupMenuButton
      ## First-parent history for the right revision.
    revisionSeparator: nimkit.Label
    expandButton*: nimkit.Button
    collapseButton*: nimkit.Button
    autoRefreshLabel: nimkit.Label
    autoRefreshSwitch*: nimkit.SwitchButton
    snapshot*: GitDiffSnapshot
    collapsed: HashSet[string]
    manuallyExpanded: HashSet[string]
    manuallyCollapsed: HashSet[string]
    pool: SigilThreadPoolPtr
    worker: AgentProxy[GitDiffWorker]
    highlightWorker: AgentProxy[GitDiffHighlightWorker]
    sections: Table[string, GitDiffSection]
    snapshotFileIndexes: Table[string, int]
    hasSnapshot: bool
    readingGit: bool
    refreshPending: bool
    refreshDeadline: MonoTime
    refreshDebounce: Duration
    xRepositoryBacked: bool
    diffCommand: string ## Shell command whose output this view shows and re-runs.
    diffCommandDirectory: string
    commandPollDeadline: MonoTime
    repositoryRootPath: string
    repositoryScopePath: string
    comparison: GitDiffComparison
    relayoutPending: bool
    viewportUpdatePending: bool
    layingOutSections: bool
    sectionLayoutValid: bool
    sectionGeometry: seq[GitDiffSectionGeometry]
    sectionViewport: nimkit.Size
    materializedRect: nimkit.Rect
    generation: uint64
    styleGeneration: uint64
    readGeneration: uint64
    loading: bool
    closed: bool
    control: SharedPtr[GitDiffControl]
    disclosureButtons: Table[string, GitDiffDisclosureButton]
    disclosureButtonPool: seq[GitDiffDisclosureButton]
    forcedDisclosurePaths: HashSet[string]
    forcedTextPaths: HashSet[string]
    explicitPatchPaths: HashSet[string]
    patchLimits*: GitDiffPatchLimits
    patchBytesUsed: int
    activePatchPath: string
    patchQueue: seq[GitDiffPatchRequest]
    patchGeneration: uint64
    keyEquivalentHandler: GitDiffKeyEquivalentHandler
    onOpenFile*: proc(path: string) {.closure.}
    xHighlightBuildCount: int
    xHighlightThreadId: int
    xRepositoryReadCount: int
    xMatterGrammarSources: seq[nimkit.MatterGrammarSource]

func gitDiffRevisionIdentifier(fromSide: bool, revision: string): string =
  (
    if fromSide: GitDiffFromRevisionIdentifierPrefix
    else: GitDiffToRevisionIdentifierPrefix
  ) & revision

func checkedOutRevision(snapshot: GitDiffSnapshot): string =
  if snapshot.branch in snapshot.branches:
    "refs/heads/" & snapshot.branch
  else:
    "HEAD"

func splitHistoryRevision(revision: string): tuple[base, suffix: string] =
  for choice in GitDiffHistoryChoices:
    if choice.suffix.len > 0 and revision.endsWith(choice.suffix):
      return (revision[0 ..< revision.len - choice.suffix.len], choice.suffix)
  (revision, "")

proc appendRevisionChoices(snapshot: var GitDiffSnapshot) =
  if snapshot.hasHead:
    for suffix in ["", "^", "~2", "~3"]:
      snapshot.revisions.add GitDiffRevisionChoice(
        title: "HEAD" & suffix, revision: "HEAD" & suffix
      )
  for branch in snapshot.branches:
    let branchRevision = "refs/heads/" & branch
    for suffix in ["", "^", "~2", "~3"]:
      snapshot.revisions.add GitDiffRevisionChoice(
        title: branch & suffix, revision: branchRevision & suffix
      )

proc newGitDiffControl(): SharedPtr[GitDiffControl] =
  result = newSharedPtr(GitDiffControl)
  result[].cancelled.store(false, moRelaxed)
  result[].highlightQueuedBytes.store(0, moRelaxed)
  result[].highlightCachedBytes.store(0, moRelaxed)

proc reserveHighlightBytes(control: SharedPtr[GitDiffControl], bytes: int): bool =
  if bytes <= 0:
    return true
  let requested = int64(bytes)
  let previous = control[].highlightQueuedBytes.fetchAdd(requested, moAcquireRelease)
  if previous + requested <= GitDiffMaximumHighlightQueuedBytes:
    return true
  discard control[].highlightQueuedBytes.fetchSub(requested, moAcquireRelease)

proc reserveHighlightCacheBytes(
    control: SharedPtr[GitDiffControl], bytes: int64
): bool =
  if bytes <= 0:
    return true
  let previous = control[].highlightCachedBytes.fetchAdd(bytes, moAcquireRelease)
  if previous + bytes <= GitDiffMaximumHighlightCachedBytes:
    return true
  discard control[].highlightCachedBytes.fetchSub(bytes, moAcquireRelease)
  false

proc releaseHighlightCacheBytes(control: SharedPtr[GitDiffControl], bytes: int64) =
  if bytes > 0:
    discard control[].highlightCachedBytes.fetchSub(bytes, moAcquireRelease)

proc newGitDiffByteReservation(
    control: SharedPtr[GitDiffControl], kind: GitDiffReservationKind, bytes: int64 = 0
): SharedPtr[GitDiffByteReservation] =
  newSharedPtr(GitDiffByteReservation(control: control, kind: kind, bytes: bytes))

proc completeGitDiffByteReservation(reservation: SharedPtr[GitDiffByteReservation]) =
  if reservation.isNil:
    return
  let reservedBytes = reservation[].bytes
  reservation[].bytes = 0
  releaseReservationAccounting(reservation[], reservedBytes)

proc executeGit(
    root: string,
    args: openArray[string],
    control: SharedPtr[GitDiffControl],
    maxOutputBytes: Natural = 128 * 1024 * 1024,
): tuple[output: string, code: int, limitExceeded: bool] =
  var arguments = @["--literal-pathspecs"]
  arguments.add args
  let command = runGitCommand(
    root,
    arguments,
    maxOutputBytes = maxOutputBytes,
    cancelled = proc(): bool =
      control[].cancelled.load(moAcquire),
  )
  (command.output, command.exitCode, command.outputLimitExceeded)

proc defaultComparisonBranch(root: string, control: SharedPtr[GitDiffControl]): string =
  let refs = executeGit(
    root,
    [
      "for-each-ref", "--format=%(refname)%09%(symref)", "refs/heads",
      "refs/remotes/origin",
    ],
    control,
  )
  const originHead = "refs/remotes/origin/HEAD\t"
  var names: seq[string]
  for line in refs.output.splitLines():
    if line.startsWith(originHead) and line.len > originHead.len:
      return line[originHead.len .. ^1]
    let separator = line.find('\t')
    if separator > 0:
      names.add line[0 ..< separator]
  for name in ["main", "master", "trunk"]:
    for prefix in ["refs/heads/", "refs/remotes/origin/"]:
      let candidate = prefix & name
      if candidate in names:
        return candidate

proc resolveDiffCommit(
    root, revision: string, control: SharedPtr[GitDiffControl]
): tuple[commit, error: string] =
  let response = executeGit(
    root, ["rev-parse", "--verify", "--end-of-options", revision & "^{commit}"], control
  )
  if response.code == 0:
    result.commit = response.output.strip()
  else:
    result.error =
      "Could not resolve Git revision " & revision & ".\n" & response.output.strip()

proc resolveDiffEndpoint(
    snapshot: GitDiffSnapshot,
    revision, defaultBranch: string,
    control: SharedPtr[GitDiffControl],
): tuple[commit, error: string] =
  let (base, suffix) = revision.splitHistoryRevision()
  if suffix != GitDiffParentCommitSuffix:
    return resolveDiffCommit(snapshot.rootPath, revision, control)
  let tip = resolveDiffCommit(snapshot.rootPath, base, control)
  if tip.error.len > 0:
    return tip
  let branch = (if base == "HEAD": snapshot.checkedOutRevision() else: base)
  const remotePrefix = "refs/remotes/origin/"
  let localDefault =
    if defaultBranch.startsWith(remotePrefix):
      "refs/heads/" & defaultBranch[remotePrefix.len .. ^1]
    else:
      defaultBranch
  if defaultBranch.len == 0:
    return ("", branch & " has no parent commit without a default branch.")
  if branch in [defaultBranch, localDefault]:
    return ("", branch & " is the default branch, so it has no parent commit.")
  # Counting the first-parent range keeps command output bounded on long histories.
  let count = executeGit(
    snapshot.rootPath,
    ["rev-list", "--first-parent", "--count", tip.commit, "^" & defaultBranch, "--"],
    control,
  )
  if count.code != 0:
    return
      ("", "Could not read the history of " & branch & ".\n" & count.output.strip())
  # The fork point is the parent of the branch's oldest own commit. A branch with
  # no commits of its own still sits on its fork point.
  let commits = parseInt(count.output.strip())
  if commits == 0:
    return tip
  resolveDiffCommit(snapshot.rootPath, tip.commit & "~" & $commits, control)

func workingFilePath*(snapshot: GitDiffSnapshot, path: string): string =
  ## Resolve a diff path against the snapshot root. Piped diffs may name files
  ## by absolute path, such as an edit on another Windows drive.
  if path.isAbsolute():
    path
  else:
    snapshot.rootPath / path

proc initGitDiffPatchLimits*(
    perFileBytes = GitDiffDefaultPerFileByteLimit,
    totalBytes = GitDiffDefaultTotalByteLimit,
): GitDiffPatchLimits =
  ## Return bounded patch storage limits for repository-backed diffs.
  result.perFileBytes = max(perFileBytes, 1)
  result.totalBytes = max(totalBytes, 1)

proc sameGitPath(left, right: string): bool =
  when defined(windows):
    cmpIgnoreCase(left, right) == 0
  else:
    left == right

proc gitScopeRelativePath(
    repositoryRoot, scopePath: string, control: SharedPtr[GitDiffControl]
): tuple[path: string, valid: bool] =
  if scopePath.len == 0:
    return (path: "", valid: true)
  var scope = absolutePath(scopePath)
  var leaf = ""
  if not dirExists(scope):
    leaf = lastPathPart(scope)
    scope = parentDir(scope)
  let scopeRepository = executeGit(scope, ["rev-parse", "--show-toplevel"], control)
  if scopeRepository.code != 0:
    return
  let canonicalScopeRepository = normalizedPath(scopeRepository.output.strip())
  if not sameGitPath(canonicalScopeRepository, repositoryRoot):
    return
  let prefix = executeGit(scope, ["rev-parse", "--show-prefix"], control)
  if prefix.code != 0:
    return
  result.valid = true
  result.path = prefix.output.strip().replace('\\', '/').strip(chars = {'/'})
  if leaf.len > 0:
    if result.path.len > 0:
      result.path.add '/'
    result.path.add leaf.replace('\\', '/')

func generatedDiffPath(path: string): bool =
  let normalized = path.replace('\\', '/').toLowerAscii()
  (normalized.startsWith("nifcache/") or normalized.startsWith("nimcache/")) and
    normalized.endsWith(".nim.c")

func inGitDiffScope(path, scopePath, scopePrefix: string): bool =
  scopePath.len == 0 or path == scopePath or path.startsWith(scopePrefix)

func gitDiffFileStatus(code: string): GitDiffFileStatus =
  if code.len == 0:
    return gdfsModified
  case code[0]
  of 'A': gdfsAdded
  of 'D': gdfsDeleted
  of 'R': gdfsRenamed
  of 'C': gdfsCopied
  of 'T': gdfsTypeChanged
  of 'U': gdfsConflicted
  else: gdfsModified

proc nextGitField(value: string, cursor: var int): string =
  if cursor >= value.len:
    return
  let fieldEnd = value.find('\0', cursor)
  if fieldEnd < 0:
    result = value[cursor ..^ 1]
    cursor = value.len
  else:
    result = value[cursor ..< fieldEnd]
    cursor = fieldEnd + 1

proc untrackedFileRevision(rootPath, path: string): string =
  result = "untracked:" & path
  try:
    let info = getFileInfo(rootPath / path)
    result.add ":" & $info.size & ":" & $info.lastWriteTime.toUnix() & ":" &
      $info.lastWriteTime.nanosecond
  except CatchableError:
    discard

proc fileMetadataRevision(rootPath, path: string): string =
  result = "file:" & path
  try:
    let info = getFileInfo(rootPath / path)
    result.add ":" & $info.size & ":" & $info.lastWriteTime.toUnix() & ":" &
      $info.lastWriteTime.nanosecond & ":" & $info.permissions
  except CatchableError:
    result.add ":missing"

proc largeLocalDiff(rootPath, path: string): bool =
  ## Bound inspection of files that have no committed side for --numstat.
  try:
    let filePath = rootPath / path
    let info = getFileInfo(filePath, followSymlink = false)
    if info.kind != pcFile:
      return
    if info.size > GitDiffAutoExpandByteLimit:
      return true
    let content = readFile(filePath)
    let lines = content.count('\n') + ord(content.len > 0 and content[^1] != '\n')
    result = lines > GitDiffAutoExpandLineLimit
  except CatchableError:
    discard

proc appendGitDiffFile(
    snapshot: var GitDiffSnapshot,
    seen: var HashSet[string],
    path: string,
    status: GitDiffFileStatus,
    revision: string,
    fileLimit: int,
): bool =
  if snapshot.files.len >= fileLimit:
    snapshot.fileLimitReached = true
    return
  seen.incl path
  snapshot.files.add GitFileDiff(
    path: path,
    status: status,
    patchState: gdpsUnloaded,
    requiresExplicitLoad: generatedDiffPath(path),
    revision: revision,
  )
  true

proc readGitDiff(
    rootPath: string,
    control: SharedPtr[GitDiffControl],
    scopePath = "",
    fileLimit: Positive = GitDiffDefaultFileLimit,
    comparison = GitDiffComparison(),
): GitDiffSnapshot =
  ## Read changed filenames and status for the selected repository comparison.
  ## Patch contents are fetched only after a file is explicitly expanded.
  result.rootPath = rootPath
  result.scopePath = scopePath
  result.comparison = comparison
  result.patchComparison = comparison
  proc runGit(
      root: string, args: openArray[string]
  ): tuple[output: string, code: int, limitExceeded: bool] =
    executeGit(root, args, control, maxOutputBytes = GitDiffMetadataOutputByteLimit)

  try:
    let repository = runGit(rootPath, ["rev-parse", "--show-toplevel"])
    if repository.code != 0:
      result.errorMessage =
        "This folder is not a Git working tree.\n" & repository.output.strip()
      return
    result.rootPath = normalizedPath(repository.output.strip())
    if comparison.pullRequestRepository.len > 0:
      let fetched = runGit(
        result.rootPath,
        [
          "fetch",
          "--no-tags",
          "--no-write-fetch-head",
          "--no-recurse-submodules",
          "--",
          comparison.pullRequestRepository,
          "+refs/heads/" & comparison.pullRequestBaseBranch & ":" &
            comparison.fromRevision,
          "+refs/pull/" & $comparison.pullRequestNumber & "/head:" &
            comparison.toRevision,
        ],
      )
      if fetched.code != 0:
        result.errorMessage =
          "Could not fetch pull request diff.\n" & fetched.output.strip()
        return
    if dirExists(result.rootPath):
      try:
        result.rootPath = normalizedPath(expandFilename(result.rootPath))
      except CatchableError:
        discard
    let head = runGit(result.rootPath, ["rev-parse", "--verify", "HEAD"])
    let hasHead = head.code == 0
    result.hasHead = hasHead
    let branch = runGit(result.rootPath, ["symbolic-ref", "--quiet", "--short", "HEAD"])
    if branch.code == 0:
      result.branch = branch.output.strip()
    elif hasHead:
      let commit = runGit(result.rootPath, ["rev-parse", "--short", "HEAD"])
      result.branch = "Detached HEAD · " & commit.output.strip()
    let branches = runGit(
      result.rootPath, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]
    )
    if branches.code == 0:
      for branchName in branches.output.splitLines():
        let name = branchName.strip()
        if name.len > 0:
          result.branches.add name
    result.appendRevisionChoices()
    var comparisonRevision = "working-tree"
    if comparison.kind == gdckBranch:
      if comparison.branch.len == 0:
        result.errorMessage = "No Git branch was selected for comparison."
        return
      if not hasHead:
        result.errorMessage =
          "Cannot compare branches before the repository has a commit."
        return
      let target = runGit(
        result.rootPath, ["rev-parse", "--verify", comparison.branch & "^{commit}"]
      )
      if target.code != 0:
        result.errorMessage =
          "Could not resolve Git branch " & comparison.branch & ".\n" &
          target.output.strip()
        return
      comparisonRevision =
        "branch:" & comparison.branch & "|" & target.output.strip() & "|" &
        head.output.strip()
    elif comparison.kind == gdckRevisionRange:
      if comparison.fromRevision.len == 0 or
          (comparison.toRevision.len == 0 and not comparison.toWorkingTree):
        result.errorMessage = "Select both Git revisions for comparison."
        return
      let defaultBranch =
        if comparison.fromRevision.endsWith(GitDiffParentCommitSuffix) or
            comparison.toRevision.endsWith(GitDiffParentCommitSuffix):
          defaultComparisonBranch(result.rootPath, control)
        else:
          ""
      let fromResult =
        result.resolveDiffEndpoint(comparison.fromRevision, defaultBranch, control)
      if fromResult.error.len > 0:
        result.errorMessage = fromResult.error
        return
      result.patchComparison.fromRevision = fromResult.commit
      var toRevision = "working-tree"
      if not comparison.toWorkingTree:
        let toResult =
          result.resolveDiffEndpoint(comparison.toRevision, defaultBranch, control)
        if toResult.error.len > 0:
          result.errorMessage = toResult.error
          return
        toRevision = toResult.commit
        result.patchComparison.toRevision = toRevision
      comparisonRevision =
        "revisions:" & comparison.fromRevision & "|" & fromResult.commit & "|" &
        (if comparison.toWorkingTree: "working-tree" else: comparison.toRevision) & "|" &
        toRevision
    elif hasHead:
      comparisonRevision &= "|" & head.output.strip()
    result.revision.add "comparison:" & comparisonRevision & '\0'
    let scopeResult = gitScopeRelativePath(result.rootPath, scopePath, control)
    if not scopeResult.valid:
      return
    let
      scopeRelativePath = scopeResult.path
      scopePrefix = scopeRelativePath & "/"
      pathspec =
        if scopeRelativePath.len > 0:
          @[scopeRelativePath]
        else:
          @[]
    var namesArguments: seq[string]
    if comparison.kind == gdckBranch:
      namesArguments = @[
        "diff",
        "--no-ext-diff",
        "--no-textconv",
        "--no-renames",
        "--name-status",
        "-z",
        comparison.branch & "...HEAD",
        "--",
      ]
    elif comparison.kind == gdckRevisionRange:
      namesArguments = @[
        "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-status", "-z",
        result.patchComparison.fromRevision,
      ]
      if not comparison.toWorkingTree:
        namesArguments.add result.patchComparison.toRevision
      namesArguments.add "--"
    elif hasHead:
      namesArguments = @[
        "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--name-status", "-z",
        "HEAD", "--",
      ]
    else:
      namesArguments = @["ls-files", "--cached", "-z", "--"]
    namesArguments.add pathspec
    let names = runGit(result.rootPath, namesArguments)
    var untracked: tuple[output: string, code: int, limitExceeded: bool]
    let includesUntracked =
      comparison.kind == gdckWorkingTree or
      (comparison.kind == gdckRevisionRange and comparison.toWorkingTree)
    if includesUntracked:
      var untrackedArguments =
        @["ls-files", "--others", "--exclude-standard", "-z", "--"]
      untrackedArguments.add pathspec
      untracked = runGit(result.rootPath, untrackedArguments)
    if names.limitExceeded or (includesUntracked and untracked.limitExceeded):
      result.errorMessage =
        "The changed-file listing exceeded the safety limit. " &
        "Narrow the Git Diff path and try again."
      return
    if names.code != 0 or (includesUntracked and untracked.code != 0):
      result.errorMessage =
        "Could not list changed files.\n" & names.output & untracked.output
      return
    var seen = initHashSet[string]()
    if hasHead or comparison.kind == gdckRevisionRange:
      var cursor: int
      while cursor < names.output.len:
        let statusCode = nextGitField(names.output, cursor)
        let path = nextGitField(names.output, cursor).replace('\\', '/')
        if statusCode.len > 0 and path.len > 0 and path notin seen and
            path.inGitDiffScope(scopeRelativePath, scopePrefix):
          if not appendGitDiffFile(
            result,
            seen,
            path,
            gitDiffFileStatus(statusCode),
            statusCode & "|" & comparisonRevision & "|" &
              fileMetadataRevision(result.rootPath, path),
            fileLimit.int,
          ):
            break
    else:
      for rawPath in names.output.split('\0'):
        let path = rawPath.replace('\\', '/')
        if path.len > 0 and path notin seen and
            path.inGitDiffScope(scopeRelativePath, scopePrefix):
          if not appendGitDiffFile(
            result,
            seen,
            path,
            gdfsAdded,
            "index:" & comparisonRevision & "|" & path & "|" &
              fileMetadataRevision(result.rootPath, path),
            fileLimit.int,
          ):
            break
    if not result.fileLimitReached and includesUntracked:
      for rawPath in untracked.output.split('\0'):
        let path = rawPath.replace('\\', '/')
        if path.len > 0 and path notin seen and
            path.inGitDiffScope(scopeRelativePath, scopePrefix):
          if not appendGitDiffFile(
            result,
            seen,
            path,
            gdfsUntracked,
            untrackedFileRevision(result.rootPath, path),
            fileLimit.int,
          ):
            break
    var largePaths = initHashSet[string]()
    if namesArguments.len > 0 and namesArguments[0] == "diff":
      var statsArguments: seq[string]
      for argument in namesArguments:
        statsArguments.add(if argument == "--name-status": "--numstat" else: argument)
      let stats = runGit(result.rootPath, statsArguments)
      if stats.code == 0 and not stats.limitExceeded:
        for entry in stats.output.split('\0'):
          let firstTab = entry.find('\t')
          let secondTab = entry.find('\t', firstTab + 1)
          if firstTab < 0 or secondTab < 0:
            continue
          try:
            let additions = parseInt(entry[0 ..< firstTab])
            let deletions = parseInt(entry[firstTab + 1 ..< secondTab])
            if additions + deletions > GitDiffAutoExpandLineLimit:
              largePaths.incl entry[secondTab + 1 .. ^1].replace('\\', '/')
          except ValueError:
            discard
    for file in result.files.mitems:
      file.large =
        if file.status == gdfsUntracked or not hasHead:
          largeLocalDiff(result.rootPath, file.path)
        else:
          file.path in largePaths
    if result.fileLimitReached:
      result.revision.add "file-limit\0"
    for file in result.files:
      result.revision.add file.path
      result.revision.add '\0'
      result.revision.add $file.status
      result.revision.add '\0'
      result.revision.add file.revision
      result.revision.add '\0'
  except CatchableError:
    result.errorMessage = getCurrentExceptionMsg()

proc readGitDiff*(
    rootPath: string,
    scopePath = "",
    fileLimit: Positive = GitDiffDefaultFileLimit,
    comparison = GitDiffComparison(),
): GitDiffSnapshot =
  ## Read changed filenames and status without loading patch contents.
  ## Revision ranges compare the selected endpoints directly. Legacy branch
  ## comparisons show changes from their merge base to the current `HEAD`.
  readGitDiff(rootPath, newGitDiffControl(), scopePath, fileLimit, comparison)

func normalizedPipedDiffPath(rawPath: string): string =
  var path = rawPath.strip()
  let tab = path.find('\t')
  if tab >= 0:
    path.setLen(tab)
  if path.len >= 2 and path[0] == '"' and path[^1] == '"':
    path = path[1 .. ^2]
  if path.startsWith("a/") or path.startsWith("b/"):
    path = path[2 .. ^1]
  if path != "/dev/null":
    result = path

func pathFromGitDiffHeader(line: string): string =
  var marker = line.rfind(" \"b/")
  if marker >= 0:
    return normalizedPipedDiffPath(line[marker + 1 .. ^1])
  marker = line.rfind(" b/")
  if marker >= 0:
    result = normalizedPipedDiffPath(line[marker + 1 .. ^1])

func withoutLineEnd(value: string): string =
  result = value
  result.stripLineEnd()

proc summarizePatch(file: var GitFileDiff, source: string) =
  file.patchState = gdpsLoaded
  file.patchBytes = file.patch.len + file.syntaxPatch.len
  var inHunk: bool
  for line in source.splitLines():
    if line.startsWith("@@ "):
      inHunk = true
    elif inHunk and line.startsWith("+"):
      inc file.additions
    elif inHunk and line.startsWith("-"):
      inc file.deletions
    elif line.startsWith("Binary files ") or line.startsWith("GIT binary patch"):
      file.binary = true

proc summarizePipedFile(file: var GitFileDiff) =
  file.syntaxPatch = file.patch
  file.status = gdfsModified
  file.summarizePatch(file.patch)

proc finishPipedFile(
    snapshot: var GitDiffSnapshot,
    current: var GitFileDiff,
    oldPath: var string,
    active: var bool,
) =
  if not active:
    return
  if current.path.len == 0:
    current.path = oldPath
  if current.path.len == 0:
    current.path = "Patch " & $(snapshot.files.len + 1)
  current.summarizePipedFile()
  current.large =
    current.additions + current.deletions > GitDiffAutoExpandLineLimit or
    current.patch.len > GitDiffAutoExpandByteLimit
  snapshot.files.add current
  current = GitFileDiff()
  oldPath.setLen(0)
  active = false

proc parseGitDiff*(
    content: string, workingDirectory = getCurrentDir()
): GitDiffSnapshot =
  ## Parse ordinary `git diff` output into the retained Git Diff view model.
  result.source = gdsStandardInput
  result.rootPath = normalizedPath(absolutePath(workingDirectory))
  var
    current: GitFileDiff
    oldPath: string
    active: bool

  for line in content.splitLines(keepEol = true):
    if line.startsWith("diff --git "):
      result.finishPipedFile(current, oldPath, active)
      active = true
      current.path = pathFromGitDiffHeader(line.withoutLineEnd())
    elif not active and line.startsWith("--- "):
      active = true
    if not active:
      continue
    current.patch.add line
    if line.startsWith("--- "):
      oldPath = normalizedPipedDiffPath(line[4 .. ^1].withoutLineEnd())
    elif line.startsWith("+++ "):
      let newPath = normalizedPipedDiffPath(line[4 .. ^1].withoutLineEnd())
      if newPath.len > 0:
        current.path = newPath
  result.finishPipedFile(current, oldPath, active)
  if content.strip().len > 0 and result.files.len == 0:
    result.errorMessage = "Standard input is not a unified Git diff."

proc gitDiffArguments(
    file: GitFileDiff, hasHead: bool, comparison: GitDiffComparison, unified: int
): seq[string] =
  result = @[
    "diff",
    "--no-ext-diff",
    "--no-textconv",
    "--no-color",
    "--no-renames",
    "--unified=" & $unified,
  ]
  if file.status == gdfsUntracked:
    result.add ["--no-index", "--", "/dev/null", file.path]
  elif comparison.kind == gdckBranch:
    result.add [comparison.branch & "...HEAD", "--", file.path]
  elif comparison.kind == gdckRevisionRange:
    result.add comparison.fromRevision
    if not comparison.toWorkingTree:
      result.add comparison.toRevision
    result.add ["--", file.path]
  elif not hasHead:
    result.add ["--no-index", "--", "/dev/null", file.path]
  else:
    result.add ["HEAD", "--", file.path]

proc patchLimitError(path: string, limit: int, total: bool): string =
  if total:
    return
      "The Git diff byte limit for this panel was reached before " & path &
      " could be loaded."
  "The diff for " & path & " exceeds the per-file limit of " & $limit & " bytes."

proc loadGitDiffFile(
    rootPath: string,
    hasHead: bool,
    comparison: GitDiffComparison,
    file: GitFileDiff,
    limits: GitDiffPatchLimits,
    usedBytes: int,
    explicit: bool,
    control: SharedPtr[GitDiffControl],
): GitDiffFileLoadResult =
  result.file = file
  result.file.patch.setLen(0)
  result.file.syntaxPatch.setLen(0)
  result.file.additions = 0
  result.file.deletions = 0
  result.file.binary = false
  result.file.errorMessage.setLen(0)
  let
    perFileLimit = max(limits.perFileBytes, 1)
    remaining = limits.totalBytes - usedBytes
  if file.requiresExplicitLoad and not explicit:
    result.file.patchState = gdpsSkipped
    result.file.errorMessage =
      "Large generated files are not loaded automatically. Expand this file to request its diff."
    return
  if remaining <= 0:
    result.file.patchState = gdpsSkipped
    result.file.errorMessage = patchLimitError(file.path, perFileLimit, total = true)
    return
  let
    automaticLimit =
      if explicit:
        high(int)
      else:
        GitDiffAutoExpandByteLimit
    visibleLimit = min(min(perFileLimit, remaining), automaticLimit)
  let visible = executeGit(
    rootPath,
    file.gitDiffArguments(hasHead, comparison, 3),
    control,
    maxOutputBytes = visibleLimit,
  )
  if visible.limitExceeded:
    if not explicit and automaticLimit < min(perFileLimit, remaining):
      result.file.large = true
      result.file.patchState = gdpsUnloaded
    else:
      result.file.patchState = gdpsSkipped
      result.file.errorMessage =
        patchLimitError(file.path, perFileLimit, total = remaining <= perFileLimit)
    return
  if visible.code != 0 and
      not ((not hasHead or file.status == gdfsUntracked) and visible.code == 1):
    result.file.patchState = gdpsFailed
    result.file.errorMessage =
      "Could not read diff hunks for " & file.path & ":\n" & visible.output
    return
  if not explicit:
    var visibleSummary: GitFileDiff
    visibleSummary.summarizePatch(visible.output)
    if visibleSummary.additions + visibleSummary.deletions > GitDiffAutoExpandLineLimit:
      result.file.large = true
      result.file.patchState = gdpsUnloaded
      return
  if visible.output.len == 0:
    result.file.patchState = gdpsLoaded
    result.file.patchBytes = 0
    result.threadId = getThreadId()
    return
  let
    syntaxRemaining = remaining - visible.output.len
    perFileRemaining = perFileLimit - visible.output.len
  if syntaxRemaining <= 0:
    result.file.patchState = gdpsSkipped
    result.file.errorMessage = patchLimitError(file.path, perFileLimit, total = true)
    return
  if perFileRemaining <= 0:
    result.file.patchState = gdpsSkipped
    result.file.errorMessage = patchLimitError(file.path, perFileLimit, total = false)
    return
  let syntax = executeGit(
    rootPath,
    file.gitDiffArguments(hasHead, comparison, 2_147_483_647),
    control,
    maxOutputBytes = min(perFileRemaining, syntaxRemaining),
  )
  if syntax.limitExceeded:
    result.file.patchState = gdpsSkipped
    result.file.errorMessage = patchLimitError(
      file.path, perFileLimit, total = syntaxRemaining <= perFileRemaining
    )
    return
  if syntax.code != 0 and
      not ((not hasHead or file.status == gdfsUntracked) and syntax.code == 1):
    result.file.patchState = gdpsFailed
    result.file.errorMessage =
      "Could not read diff for " & file.path & ":\n" & syntax.output
    return
  result.file.patch = visible.output
  result.file.syntaxPatch = syntax.output
  result.file.summarizePatch(syntax.output)
  result.threadId = getThreadId()

proc markdownLabel(value: string): string =
  for ch in value:
    case ch
    of '\\', '[', ']', '*', '_', '`', '<', '>', '|':
      result.add '\\'
      result.add ch
    of '\n', '\r':
      result.add ' '
    else:
      result.add ch

proc fencedPatch(patch: string, language = ""): string =
  var fence = "```"
  while fence in patch:
    fence.add '`'
  fence & "diff" & (if language.len > 0: ":" & language else: "") & "\n" & patch & "\n" &
    fence & "\n\n"

proc diffLanguage(path: string): string =
  if path.lastPathPart().toLowerAscii() == "dockerfile":
    "dockerfile"
  else:
    path.splitFile().ext.strip(chars = {'.'}).toLowerAscii()

proc diffHighlight(
    grammars: var nimkit.MatterGrammarCache,
    source, language: string,
    timeLimitMs: int,
    cancelled: nimkit.MatterHighlightCancellation,
    completed: var bool,
): seq[nimkit.SyntaxTokenSpan] =
  type DiffRow = object
    start, length, oldStart, newStart: int
    kind: char

  var
    rows: seq[DiffRow]
    oldSource, newSource: string
    oldOffset, newOffset, offset: int
    inHunk: bool
    startedAt = getMonoTime()
  completed = false
  proc shouldStop(): bool =
    let cancelledNow = not cancelled.isNil and cancelled()
    let timedOut =
      timeLimitMs > 0 and
      getMonoTime() - startedAt >= initDuration(milliseconds = timeLimitMs)
    cancelledNow or timedOut

  for line in source.splitLines(keepEol = true):
    if shouldStop():
      return
    let length = line.runeLen
    if line.startsWith("@@ "):
      inHunk = true
    let kind =
      if inHunk and line.len > 0 and line[0] in {' ', '+', '-'}:
        line[0]
      else:
        '@'
    rows.add DiffRow(
      start: offset,
      length: length,
      oldStart: oldOffset,
      newStart: newOffset,
      kind: kind,
    )
    if kind in {' ', '+', '-'}:
      if kind != '+':
        oldSource.add line[1 .. ^1]
        oldOffset += length - 1
      if kind != '-':
        newSource.add line[1 .. ^1]
        newOffset += length - 1
    offset += length
  let sourceLanguage =
    if language.startsWith("diff:"):
      language[5 .. ^1]
    else:
      ""
  var
    oldClasses = newSeq[nimkit.SyntaxTokenClass](oldOffset)
    newClasses = newSeq[nimkit.SyntaxTokenClass](newOffset)
  for classes in [addr oldClasses, addr newClasses]:
    for token in classes[].mitems:
      token = nimkit.stcOther
  if shouldStop():
    return
  let oldRemainingMs =
    max(1, timeLimitMs - int((getMonoTime() - startedAt).inMilliseconds))
  let oldHighlight = grammars.matterSyntaxHighlighterBounded(
    oldSource, sourceLanguage, oldRemainingMs, shouldStop
  )
  for span in oldHighlight.spans:
    for index in int(span.range.location) ..< span.range.maxIndex:
      oldClasses[index] = span.tokenClass
  if not oldHighlight.completed or shouldStop():
    return
  let newRemainingMs =
    max(1, timeLimitMs - int((getMonoTime() - startedAt).inMilliseconds))
  let newHighlight = grammars.matterSyntaxHighlighterBounded(
    newSource, sourceLanguage, newRemainingMs, shouldStop
  )
  for span in newHighlight.spans:
    for index in int(span.range.location) ..< span.range.maxIndex:
      newClasses[index] = span.tokenClass
  if not newHighlight.completed or shouldStop():
    return
  for row in rows:
    if shouldStop():
      return
    let change =
      case row.kind
      of '+': nimkit.sckAdded
      of '-': nimkit.sckDeleted
      else: nimkit.sckUnchanged
    if row.kind == '@':
      result.add nimkit.SyntaxTokenSpan(
        range: nimkit.initTextRange(row.start, row.length),
        tokenClass: nimkit.stcComment,
      )
    elif row.length > 0:
      result.add nimkit.SyntaxTokenSpan(
        range: nimkit.initTextRange(row.start, 1),
        tokenClass: nimkit.stcOther,
        changeKind: change,
        changeMarker: true,
      )
      var index = 1
      while index < row.length:
        let token =
          if row.kind == '-':
            oldClasses[row.oldStart + index - 1]
          else:
            newClasses[row.newStart + index - 1]
        let start = index
        inc index
        while index < row.length and
            (
              if row.kind == '-':
                oldClasses[row.oldStart + index - 1]
              else:
                newClasses[row.newStart + index - 1]
            ) == token
        :
          inc index
        result.add nimkit.SyntaxTokenSpan(
          range: nimkit.initTextRange(row.start + start, index - start),
          tokenClass: token,
          changeKind: change,
        )
  completed = true

proc diffTextAttributes(style: nimkit.MarkdownStyle): nimkit.TextAttributes =
  result = nimkit.defaultTextAttributes()
  result.fontName = style.codeFontName
  result.fontSize = style.bodyFontSize
  result.foregroundColor = style.codeColor
  result.paragraphStyle.lineBreakMode = nimkit.tlbmClipping

iterator patchRows(
    source: string
): tuple[key: tuple[kind: char, oldLine, newLine: int], start, length: int] =
  var oldLine, newLine, offset: int
  var inHunk = false
  for line in source.splitLines(keepEol = true):
    if line.startsWith("@@ "):
      let parts = strutils.splitWhitespace(line)
      oldLine = parseInt(parts[1][1 .. ^1].split(',')[0])
      newLine = parseInt(parts[2][1 .. ^1].split(',')[0])
      inHunk = true
    let kind =
      if inHunk and line.len > 0 and line[0] in {' ', '+', '-'}:
        line[0]
      else:
        '@'
    let length = line.runeLen
    yield ((kind, oldLine, newLine), offset, length)
    if kind in {' ', '-'}:
      inc oldLine
    if kind in {' ', '+'}:
      inc newLine
    offset += length

iterator visibleSpans(
    fullSource, visibleSource: string,
    spans: seq[nimkit.SyntaxTokenSpan],
    cancelled: proc(): bool {.closure.},
): nimkit.SyntaxTokenSpan =
  block scan:
    var positions = initTable[tuple[kind: char, oldLine, newLine: int], int]()
    for row in fullSource.patchRows():
      if cancelled():
        break scan
      if row.key.kind != '@':
        positions[row.key] = row.start
    for row in visibleSource.patchRows():
      if cancelled():
        break scan
      if row.key.kind == '@' or not positions.hasKey(row.key):
        yield nimkit.SyntaxTokenSpan(
          range: nimkit.initTextRange(row.start, row.length),
          tokenClass: nimkit.stcComment,
        )
      else:
        let start = positions[row.key]
        let stop = start + row.length
        var low = 0
        var high = spans.len
        while low < high:
          let middle = (low + high) div 2
          if spans[middle].range.maxIndex <= start:
            low = middle + 1
          else:
            high = middle
        while low < spans.len and int(spans[low].range.location) < stop:
          if cancelled():
            break scan
          var span = spans[low]
          let a = max(start, int(span.range.location))
          let b = min(stop, span.range.maxIndex)
          span.range = nimkit.initTextRange(row.start + a - start, b - a)
          yield span
          inc low

proc syncDisclosureButtons(panel: KosmoGitDiffPanel)
proc syncVisibleSections(panel: KosmoGitDiffPanel)
proc scheduleSectionLayout(panel: KosmoGitDiffPanel)
proc diffScrollGeometryChanged(panel: KosmoGitDiffPanel) {.slot.}
proc showSearch*(panel: KosmoGitDiffPanel): bool {.discardable.}
proc loadSearchPatches(panel: KosmoGitDiffPanel)
proc revealPendingSearch(panel: KosmoGitDiffPanel)
proc handleSharedKeys(panel: KosmoGitDiffPanel, event: nimkit.KeyEvent): bool
proc handleReaderKeys(panel: KosmoGitDiffPanel, event: nimkit.KeyEvent): bool
proc ensureFileMaterialized(panel: KosmoGitDiffPanel, index: int, forceText = false)
proc queueFilePatch(
  panel: KosmoGitDiffPanel, path: string, explicit: bool, retry = false
)

proc updateLoading(panel: KosmoGitDiffPanel)
proc refresh*(panel: KosmoGitDiffPanel)

proc queueSection(panel: KosmoGitDiffPanel, path: string)
proc layoutDisclosureButtons(
  panel: KosmoGitDiffPanel, snapshot: nimkit.TextLayoutSnapshot
) {.slot.}

proc selectComparison*(panel: KosmoGitDiffPanel, comparison: GitDiffComparison)
proc selectRevision(
  panel: KosmoGitDiffPanel,
  side: GitDiffRevisionSide,
  revision: string,
  workingTree = false,
)

proc syncComparisonControls(panel: KosmoGitDiffPanel)

func repositoryBacked(panel: KosmoGitDiffPanel): bool {.inline.} =
  panel.xRepositoryBacked

proc `repositoryBacked=`(panel: KosmoGitDiffPanel, value: bool) =
  panel.xRepositoryBacked = value
  panel.fromRevisionButton.hidden = not value
  panel.toRevisionButton.hidden = not value
  panel.fromHistoryButton.hidden = not value
  panel.toHistoryButton.hidden = not value
  panel.revisionSeparator.hidden = not value

func gitDiffStatusLabel(status: GitDiffFileStatus): string =
  case status
  of gdfsModified: "modified"
  of gdfsAdded: "added"
  of gdfsDeleted: "deleted"
  of gdfsRenamed: "renamed"
  of gdfsCopied: "copied"
  of gdfsTypeChanged: "type changed"
  of gdfsConflicted: "conflicted"
  of gdfsUntracked: "untracked"

func selectedFromRevision(comparison: GitDiffComparison): string =
  case comparison.kind
  of gdckWorkingTree:
    "HEAD"
  of gdckRevisionRange:
    comparison.fromRevision
  of gdckBranch:
    "refs/heads/" & comparison.branch

func selectedToRevision(
    comparison: GitDiffComparison
): tuple[revision: string, workingTree: bool] =
  case comparison.kind
  of gdckWorkingTree:
    (revision: "", workingTree: true)
  of gdckRevisionRange:
    (revision: comparison.toRevision, workingTree: comparison.toWorkingTree)
  of gdckBranch:
    (revision: "HEAD", workingTree: false)

proc selectedHistorySuffix(
    panel: KosmoGitDiffPanel, side: GitDiffRevisionSide
): string =
  let revision =
    if side == gdrsFrom:
      panel.comparison.selectedFromRevision()
    else:
      panel.comparison.selectedToRevision().revision
  revision.splitHistoryRevision().suffix

proc newGitDiffRevisionMenuItem(
    panel: KosmoGitDiffPanel, side: GitDiffRevisionSide, choice: GitDiffRevisionChoice
): nimkit.MenuItem =
  let isFrom = side == gdrsFrom
  let action = nimkit.actionSelector(sig"kosmo.selectGitDiffRevision")
  result = nimkit.newMenuItem(choice.title, action)
  result.identifier = gitDiffRevisionIdentifier(isFrom, choice.revision)
  result.target = nimkit.newActionTarget(action, panel, (side, choice.revision)) do(
    panel: KosmoGitDiffPanel,
    choice: tuple[side: GitDiffRevisionSide, revision: string],
    sender: nimkit.DynamicAgent
  ):
    if choice.side == gdrsTo and panel.comparison.selectedToRevision().workingTree and
        choice.revision in ["HEAD", panel.snapshot.checkedOutRevision()]:
      return
    let revision = choice.revision & panel.selectedHistorySuffix(choice.side)
    panel.selectRevision(choice.side, revision)
  result.validates = false

proc newGitDiffHistoryMenuItem(
    panel: KosmoGitDiffPanel,
    side: GitDiffRevisionSide,
    title, suffix: string,
    workingTree = false,
): nimkit.MenuItem =
  let action = nimkit.actionSelector(sig"kosmo.selectGitDiffHistory")
  let caption = (if suffix == GitDiffParentCommitSuffix: "Parent commit" else: title)
  result = nimkit.newMenuItem(caption, action)
  result.identifier =
    (
      if side == gdrsFrom: GitDiffFromRevisionIdentifierPrefix
      else: GitDiffToRevisionIdentifierPrefix
    ) & "history." & (if workingTree: GitDiffWorkingTreeSymbol else: title)
  result.target = nimkit.newActionTarget(action, panel, (side, suffix, workingTree)) do(
    panel: KosmoGitDiffPanel,
    choice: tuple[side: GitDiffRevisionSide, suffix: string, workingTree: bool],
    sender: nimkit.DynamicAgent
  ):
    let (side, suffix, workingTree) = choice
    if workingTree:
      if panel.comparison.selectedToRevision().workingTree:
        return
      panel.selectRevision(side, "", workingTree = true)
    else:
      let current =
        if side == gdrsFrom:
          panel.comparison.selectedFromRevision()
        else:
          let selection = panel.comparison.selectedToRevision()
          if selection.workingTree: "HEAD" else: selection.revision
      panel.selectRevision(side, current.splitHistoryRevision().base & suffix)
  result.validates = false

proc syncHistoryControl(
    panel: KosmoGitDiffPanel,
    button: nimkit.PopupMenuButton,
    side: GitDiffRevisionSide,
    enabled: bool,
) =
  let
    menu = button.menu()
    selectedSuffix = panel.selectedHistorySuffix(side)
    workingTree = side == gdrsTo and panel.comparison.selectedToRevision().workingTree
  menu.clear()
  for choice in GitDiffHistoryChoices:
    let item = newGitDiffHistoryMenuItem(panel, side, choice.title, choice.suffix)
    item.enabled = enabled
    if not workingTree and choice.suffix == selectedSuffix:
      item.state = nimkit.bsOn
      button.title = choice.title
    discard menu.add(item)
  if side == gdrsTo and panel.snapshot.source == gdsRepository:
    let item = newGitDiffHistoryMenuItem(
      panel, side, GitDiffWorkingTreeSymbol & " Working Tree", "", workingTree = true
    )
    if workingTree:
      item.state = nimkit.bsOn
      button.title = GitDiffWorkingTreeSymbol
    discard menu.add(item)
    button.enabled = true
    button.toolTip =
      "Select a commit offset, the branch's parent commit, or the working tree (^*)"
  else:
    button.enabled = enabled
    button.toolTip = "Select a commit offset or the commit the branch started from"

proc revisionTitle(panel: KosmoGitDiffPanel, revision: string): string =
  if panel.comparison.pullRequestRepository.len > 0:
    if revision == panel.comparison.fromRevision:
      return panel.comparison.pullRequestBaseBranch
    if revision == panel.comparison.toRevision:
      return panel.comparison.pullRequestHeadBranch
  if revision.endsWith(GitDiffParentCommitSuffix):
    return
      panel.revisionTitle(revision.splitHistoryRevision().base) & " (parent commit)"
  for choice in panel.snapshot.revisions:
    if choice.revision == revision:
      return choice.title
  if revision == "HEAD" and not panel.snapshot.hasHead:
    return "Empty Tree"
  revision

proc syncComparisonControls(panel: KosmoGitDiffPanel) =
  if panel.isNil or panel.fromRevisionButton.isNil or panel.toRevisionButton.isNil:
    return
  let
    fromMenu = panel.fromRevisionButton.menu()
    toMenu = panel.toRevisionButton.menu()
  if fromMenu.isNil or toMenu.isNil:
    return
  fromMenu.clear()
  toMenu.clear()
  if panel.snapshot.source == gdsRepository:
    for choice in panel.snapshot.revisions:
      if choice.revision.splitHistoryRevision().suffix.len == 0:
        discard fromMenu.add(newGitDiffRevisionMenuItem(panel, gdrsFrom, choice))
        discard toMenu.add(newGitDiffRevisionMenuItem(panel, gdrsTo, choice))
  let
    fromRevision = panel.comparison.selectedFromRevision()
    toSelection = panel.comparison.selectedToRevision()
    fromBase = fromRevision.splitHistoryRevision().base
    toBase =
      if toSelection.workingTree:
        "HEAD"
      else:
        toSelection.revision.splitHistoryRevision().base
    fromControlBase =
      if fromBase == "HEAD":
        panel.snapshot.checkedOutRevision()
      else:
        fromBase
    toControlBase =
      if toBase == "HEAD":
        panel.snapshot.checkedOutRevision()
      else:
        toBase
    fromIdentifier = gitDiffRevisionIdentifier(true, fromControlBase)
    toIdentifier = gitDiffRevisionIdentifier(false, toControlBase)
    fromTitle = panel.revisionTitle(fromControlBase)
    toTitle = panel.revisionTitle(toControlBase)
  panel.fromRevisionButton.title = fromTitle
  panel.toRevisionButton.title = toTitle
  panel.syncHistoryControl(panel.fromHistoryButton, gdrsFrom, panel.snapshot.hasHead)
  panel.syncHistoryControl(panel.toHistoryButton, gdrsTo, panel.snapshot.hasHead)
  # Narrow selectors truncate long branch names, so the tooltip repeats them in full.
  let checkedOut =
    if panel.snapshot.branch.len > 0:
      "\nChecked out: " & panel.snapshot.branch
    else:
      ""
  panel.fromRevisionButton.toolTip =
    "Select the starting Git revision\nSelected: " & fromTitle & checkedOut
  panel.toRevisionButton.toolTip =
    "Select the ending Git revision\nSelected: " & toTitle & checkedOut
  for item in fromMenu.items():
    item.state = if item.identifier == fromIdentifier: nimkit.bsOn else: nimkit.bsOff
  for item in toMenu.items():
    item.state = if item.identifier == toIdentifier: nimkit.bsOn else: nimkit.bsOff
  panel.fromRevisionButton.accessibilityLabel = "Git diff from revision"
  panel.toRevisionButton.accessibilityLabel = "Git diff to revision"

proc selectRevision(
    panel: KosmoGitDiffPanel,
    side: GitDiffRevisionSide,
    revision: string,
    workingTree = false,
) =
  if panel.isNil or panel.closed or not panel.repositoryBacked:
    return
  let toSelection = panel.comparison.selectedToRevision()
  var comparison = GitDiffComparison(
    kind: gdckRevisionRange,
    fromRevision: panel.comparison.selectedFromRevision(),
    toRevision: toSelection.revision,
    toWorkingTree: toSelection.workingTree,
  )
  case side
  of gdrsFrom:
    comparison.fromRevision = revision
  of gdrsTo:
    comparison.toRevision = revision
    comparison.toWorkingTree = workingTree
  panel.selectComparison(comparison)

proc selectComparison*(panel: KosmoGitDiffPanel, comparison: GitDiffComparison) =
  ## Select a repository comparison and refresh the displayed file list.
  if panel.isNil or panel.closed or not panel.repositoryBacked:
    return
  if comparison.kind == gdckBranch and comparison.branch.len == 0:
    return
  if comparison.kind == gdckRevisionRange and (
    comparison.fromRevision.len == 0 or
    (comparison.toRevision.len == 0 and not comparison.toWorkingTree)
  ):
    return
  if panel.comparison == comparison:
    return
  panel.comparison = comparison
  panel.syncComparisonControls()
  if panel.readingGit:
    inc panel.readGeneration
    panel.readingGit = false
    panel.updateLoading()
  panel.refresh()

proc renderDiff(panel: KosmoGitDiffPanel) =
  var document = "# Git Diff\n\n"
  var additions, deletions, binaries, loadedFiles: int
  for file in panel.snapshot.files:
    if file.patchState == gdpsLoaded:
      inc loadedFiles
      additions += file.additions
      deletions += file.deletions
      if file.binary:
        inc binaries
  if panel.snapshot.source == gdsStandardInput:
    document.add "| Source | Standard input |\n| --- | --- |\n"
  else:
    document.add "| Repository | " &
      panel.snapshot.rootPath.lastPathPart().markdownLabel() & " |\n| --- | --- |\n"
    if panel.snapshot.branch.len > 0:
      document.add "| Branch | " & panel.snapshot.branch.markdownLabel() & " |\n"
  if panel.snapshot.scopePath.len > 0:
    document.add "| Path | " & panel.snapshot.scopePath.markdownLabel() & " |\n"
  document.add "| Location | " & panel.snapshot.rootPath.markdownLabel() & " |\n"
  if (panel.hasSnapshot or not panel.readingGit) and panel.snapshot.errorMessage.len == 0:
    document.add "| Changes | " & $panel.snapshot.files.len & " files"
    if panel.snapshot.fileLimitReached:
      document.add " · showing the first " & $panel.snapshot.files.len
    if loadedFiles > 0:
      document.add " · " & $loadedFiles & " loaded · +" & $additions & " / −" &
        $deletions
      if binaries > 0:
        document.add " · " & $binaries & " binary"
    if panel.snapshot.source == gdsStandardInput:
      document.add " |\n| Compare | Piped unified diff |\n"
    else:
      if panel.snapshot.comparison.kind == gdckRevisionRange:
        let comparison = panel.snapshot.comparison
        document.add " |\n| Compare | " &
          panel.revisionTitle(comparison.fromRevision).markdownLabel() & " ↔ " & (
          if comparison.toWorkingTree:
            "Working Tree"
          else:
            panel.revisionTitle(comparison.toRevision).markdownLabel()
        ) & " |\n"
      elif panel.snapshot.comparison.kind == gdckBranch and
          panel.snapshot.comparison.branch.len > 0:
        document.add " |\n| Compare | " &
          panel.snapshot.comparison.branch.markdownLabel() & " ↔ " &
          panel.snapshot.branch.markdownLabel() & " |\n"
      else:
        document.add " |\n| Compare | Working tree ↔ " &
          (if panel.snapshot.hasHead: "HEAD" else: "empty tree") &
          " · includes untracked files |\n"
  document.add "\n"
  if panel.snapshot.fileLimitReached:
    document.add "Only the first listed files are shown. " &
      "Narrow the Git Diff path to inspect more changes.\n\n"
  if panel.readingGit and not panel.hasSnapshot:
    document.add "Loading changes…\n"
  elif panel.snapshot.errorMessage.len > 0:
    document.add "Could not load Git diff.\n\n" &
      panel.snapshot.errorMessage.fencedPatch()
  elif panel.snapshot.files.len == 0:
    if panel.snapshot.source == gdsStandardInput:
      document.add "The piped diff contains no changes.\n"
    elif panel.snapshot.scopePath.len > 0:
      document.add "No changes in this path.\n"
    elif panel.snapshot.comparison.kind in {gdckBranch, gdckRevisionRange}:
      document.add "No changes between the selected revisions.\n"
    else:
      document.add "No changes. Your working tree matches HEAD.\n"
  panel.markdownView.markdown = document
  panel.scheduleSectionLayout()

proc toggleFile*(panel: KosmoGitDiffPanel, index: int) =
  ## Toggle a file section and request its patch when it is expanded.
  if index in 0 ..< panel.snapshot.files.len:
    let path = panel.snapshot.files[index].path
    if path in panel.collapsed:
      panel.collapsed.excl path
      panel.manuallyCollapsed.excl path
      panel.manuallyExpanded.incl path
      panel.forcedDisclosurePaths.clear()
      panel.forcedDisclosurePaths.incl path
      panel.forcedTextPaths.clear()
      panel.forcedTextPaths.incl path
      panel.explicitPatchPaths.incl path
      panel.ensureFileMaterialized(index, forceText = true)
      panel.queueFilePatch(path, explicit = true, retry = true)
    else:
      panel.collapsed.incl path
      panel.manuallyExpanded.excl path
      panel.manuallyCollapsed.incl path
      panel.forcedTextPaths.excl path
      let section = addr panel.sections[path]
      let owner = panel.window()
      if owner of nimkit.Window and not section[].textView.isNil and
          nimkit.Window(owner).firstResponder == section[].textView:
        panel.ensureFileMaterialized(index)
        if not section[].disclosureButton.isNil:
          discard nimkit.Window(owner).makeFirstResponder(section[].disclosureButton)
      panel.scheduleSectionLayout()

proc expandAllFiles(panel: KosmoGitDiffPanel) =
  panel.collapsed.clear()
  panel.manuallyCollapsed.clear()
  panel.forcedDisclosurePaths.clear()
  panel.forcedTextPaths.clear()
  for file in panel.snapshot.files:
    panel.manuallyExpanded.incl file.path
    panel.explicitPatchPaths.incl file.path
    panel.queueFilePatch(file.path, explicit = true, retry = true)
  panel.scheduleSectionLayout()

func collapseByDefault(file: GitFileDiff): bool =
  file.requiresExplicitLoad or file.large or
    file.additions + file.deletions > GitDiffAutoExpandLineLimit or
    file.patch.len > GitDiffAutoExpandByteLimit

proc isFileCollapsed*(panel: KosmoGitDiffPanel, index: int): bool =
  index in 0 ..< panel.snapshot.files.len and
    panel.snapshot.files[index].path in panel.collapsed

proc activateDisclosure(button: GitDiffDisclosureButton): bool =
  if button.isNil or button.panel.isNil:
    return
  for fileIndex, file in button.panel{}.snapshot.files:
    if file.path == button.filePath:
      button.panel{}.toggleFile(fileIndex)
      return true

protocol GitDiffDisclosureDrawing of nimkit.ViewDrawingProtocol:
  method draw(button: GitDiffDisclosureButton, context: nimkit.DrawContext) =
    let style = context.appearance.resolveButtonStyle(
      nimkit.controlStyle(
        nimkit.srButton,
        button.widgetStateSet(),
        id = button.styleId(),
        classes = button.styleClasses(),
      )
    )
    let frame = context.renderRectFor(button.bounds())
    if button.panel.isNil:
      return
    let palette = button.panel{}.markdownView.markdownStyle()
    discard context.addRenderRectangle(frame, palette.codeBlockStyle.backgroundColor)
    let disclosure = nimkit.rect(0, (button.bounds().size.height - 16) / 2, 16, 16)
    context.drawDisclosureAffordance(disclosure, button.expanded, button.highlighted())
    let textRect = nimkit.rect(
      24, 0, max(button.bounds().size.width - 24, 0), button.bounds().size.height
    )
    let textStyle = nimkit.TextStyle(
      color: palette.headingColor,
      fontName: palette.emphasisFontName,
      fontSize: palette.bodyFontSize,
    )
    context.addText(
      textRect, button.title.clippedText(textRect.size.width, textStyle), textStyle
    )
    if button.isFocusVisible():
      context.addFocusRing(frame, style.box)

protocol GitDiffDisclosureFocus of nimkit.ResponderProtocol:
  method didBecomeFirstResponder(button: GitDiffDisclosureButton) =
    if not button.panel.isNil:
      let scrollView = button.panel{}.scrollView
      if not scrollView.isNil:
        discard
          scrollView.scrollRectToVisible(button.frame().inset(nimkit.insets(-8.0'f32)))

protocol GitDiffDisclosureAccessibility of nimkit.AccessibilityProtocol:
  method accessibilityRole(button: GitDiffDisclosureButton): nimkit.AccessibilityRole =
    nimkit.arDisclosureButton

  method accessibilityLabel(button: GitDiffDisclosureButton): string =
    if button.filePath.len > 0: button.filePath else: "Git diff file"

  method accessibilityValue(button: GitDiffDisclosureButton): string =
    if not button.panel.isNil and button.panel{}.isFileCollapsed(button.fileIndex):
      "collapsed"
    else:
      "expanded"

  method accessibilityTraits(
      button: GitDiffDisclosureButton
  ): nimkit.AccessibilityTraits =
    result = {nimkit.atButton}
    if button.focused():
      result.incl nimkit.atFocused

  method isAccessibilityElement(button: GitDiffDisclosureButton): bool =
    not button.isNil

  method accessibilityActionNames(button: GitDiffDisclosureButton): seq[string] =
    result = @[nimkit.AccessibilityActionPress]
    if not button.panel.isNil and button.panel{}.isFileCollapsed(button.fileIndex):
      result.add nimkit.AccessibilityActionExpand
    else:
      result.add nimkit.AccessibilityActionCollapse

  method accessibilityPerformAction(
      button: GitDiffDisclosureButton, action: string
  ): bool =
    if action == nimkit.AccessibilityActionPress:
      return button.activateDisclosure()
    if button.panel.isNil:
      return
    let collapsed = button.panel{}.isFileCollapsed(button.fileIndex)
    if action == nimkit.AccessibilityActionExpand and collapsed or
        action == nimkit.AccessibilityActionCollapse and not collapsed:
      return button.activateDisclosure()

proc focusAdjacentDisclosure(button: GitDiffDisclosureButton, backwards: bool): bool =
  let owner = button.window()
  if owner of nimkit.Window and not button.panel.isNil:
    let
      window = nimkit.Window(owner)
      panel = button.panel{}
      next = button.fileIndex + (if backwards: -1 else: 1)
    var target: nimkit.Responder
    if next < 0:
      panel.forcedDisclosurePaths.clear()
      panel.syncDisclosureButtons()
      target = panel.markdownView.textView()
    elif next >= panel.snapshot.files.len:
      panel.forcedDisclosurePaths.clear()
      panel.syncDisclosureButtons()
      target = panel.refreshButton
    else:
      let path = panel.snapshot.files[next].path
      panel.forcedDisclosurePaths.clear()
      panel.forcedDisclosurePaths.incl path
      panel.ensureFileMaterialized(next)
      panel.syncDisclosureButtons()
      let previous = panel.disclosureButtons.getOrDefault(path)
      if backwards and not previous.isNil and previous.openButton.enabled:
        target = previous.openButton
      else:
        target = previous
    result = window.makeFirstResponder(target)

proc newDisclosureButton(
    panel: KosmoGitDiffPanel, fileIndex: int, filePath: string, frame: nimkit.Rect
): GitDiffDisclosureButton =
  result = GitDiffDisclosureButton(fileIndex: fileIndex, filePath: filePath)
  result.panel.target = panel
  result.initButtonFields("", frame)
  discard result.withProtocol(GitDiffDisclosureDrawing)
  discard result.withProtocol(GitDiffDisclosureFocus)
  discard result.withProtocol(GitDiffDisclosureAccessibility)
  let toggleAction = nimkit.actionSelector(sig"kosmo.toggleGitDiffFile")
  result.action = toggleAction
  result.target = nimkit.newActionTarget(toggleAction, result) do(
    button: GitDiffDisclosureButton, sender: nimkit.DynamicAgent
  ):
    discard button.activateDisclosure()
  let keyEquivalentMethod: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    let
      button = GitDiffDisclosureButton(self)
      event = invocation.argsAs(nimkit.KeyEvent)
    if event.modifiers == {} and event.key in {nimkit.keyEnter, nimkit.keySpace}:
      invocation.setResult(button.activateDisclosure())
    elif event.key == nimkit.keyTab and event.modifiers in [{}, {nimkit.kmShift}]:
      if nimkit.kmShift notin event.modifiers and button.openButton.enabled:
        let owner = button.window()
        invocation.setResult(
          owner of nimkit.Window and
            nimkit.Window(owner).makeFirstResponder(button.openButton)
        )
      else:
        invocation.setResult(
          button.focusAdjacentDisclosure(nimkit.kmShift in event.modifiers)
        )
    else:
      invocation.setResult(
        not button.panel.isNil and button.panel{}.handleReaderKeys(event)
      )
  discard
    result.replaceMethod(nimkitSelectors.performKeyEquivalent(), keyEquivalentMethod)
  result.openButton = nimkit.newButton("Open")
  result.openButton.addStyleClass(nimkit.ToolbarButtonStyleClass)
  let openAction = nimkit.actionSelector(sig"kosmo.openGitDiffFile")
  result.openButton.action = openAction
  result.openButton.target = nimkit.newActionTarget(openAction, result) do(
    button: GitDiffDisclosureButton, sender: nimkit.DynamicAgent
  ):
    let panel = button.panel{}
    if not panel.isNil and not panel.closed and not panel.onOpenFile.isNil:
      let path = panel.snapshot.workingFilePath(button.filePath)
      if fileExists(path):
        panel.onOpenFile(path)
  var weakButton: BackRef[GitDiffDisclosureButton]
  weakButton.target = result
  let openKeyMethod: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    let event = invocation.argsAs(nimkit.KeyEvent)
    if not weakButton.isNil and event.key == nimkit.keyTab and
        event.modifiers in [{}, {nimkit.kmShift}]:
      let button = weakButton{}
      if nimkit.kmShift in event.modifiers:
        let owner = button.window()
        invocation.setResult(
          owner of nimkit.Window and nimkit.Window(owner).makeFirstResponder(button)
        )
      else:
        invocation.setResult(button.focusAdjacentDisclosure(false))
    elif event.modifiers == {} and event.key in {nimkit.keyEnter, nimkit.keySpace}:
      invocation.setResult(nimkit.Button(self).sendAction())
    else:
      invocation.setResult(
        not weakButton.isNil and not weakButton{}.panel.isNil and
          weakButton{}.panel{}.handleReaderKeys(event)
      )
  discard result.openButton.replaceMethod(
    nimkitSelectors.performKeyEquivalent(), openKeyMethod
  )
  result.accessibilityIdentifier = "kosmo.gitDiff.file." & $fileIndex
  result.toolTip =
    (if panel.isFileCollapsed(fileIndex): "Expand " else: "Collapse ") &
    panel.snapshot.files[fileIndex].path

proc bindDisclosureButton(
    panel: KosmoGitDiffPanel,
    button: GitDiffDisclosureButton,
    fileIndex: int,
    filePath: string,
) =
  button.panel.target = panel
  button.fileIndex = fileIndex
  button.filePath = filePath
  button.accessibilityIdentifier = "kosmo.gitDiff.file." & $fileIndex

protocol GitDiffTextDrawing of nimkit.ViewDrawingProtocol:
  method drawUnderlay(view: GitDiffTextView, context: nimkit.DrawContext) =
    view.drawTextViewUnderlayInViewport(context)

  method draw(view: GitDiffTextView, context: nimkit.DrawContext) =
    view.drawTextViewTextInViewport(context)

  method drawOverlay(view: GitDiffTextView, context: nimkit.DrawContext) =
    view.drawTextViewOverlay(context)

proc newGitDiffTextView(panel: KosmoGitDiffPanel): GitDiffTextView =
  result = GitDiffTextView()
  result.initTextViewFields()
  result.editable = false
  result.selectable = true
  result.propagatesIntrinsicContentSizeChanges = false
  # The view spans its file card; the padding keeps text off the card edge
  # while added and removed line tints still reach it.
  result.textContainer = nimkit.initTextContainer(
    wraps = false, widthTracksTextView = true, lineFragmentPadding = GitDiffCardPadding
  )
  result.layoutManager().usesBackgroundLayout = true
  var weakPanel: BackRef[KosmoGitDiffPanel]
  weakPanel.target = panel
  let keys: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    invocation.setResult(
      not weakPanel.isNil and
        weakPanel{}.handleReaderKeys(invocation.argsAs(nimkit.KeyEvent))
    )
  discard result.withProtocol(GitDiffTextDrawing)
  discard result.replaceMethod(nimkitSelectors.performKeyEquivalent(), keys)
  result.layoutManager().connect(
    nimkit.layoutDidComplete, panel, layoutDisclosureButtons
  )
  result.textStorage = nimkit.newTextStorage()

proc clearQueuedHighlight(section: var GitDiffSection) =
  section.pending = false
  section.queuedKey = default(GitDiffHighlightKey)
  section.queuedVisibleSource = ""
  section.queuedStyleGeneration = 0

proc cancelHighlight(section: var GitDiffSection) =
  if not section.highlightRequestState.isNil:
    section.highlightRequestState[].generation.store(0, moRelease)
  section.clearQueuedHighlight()

proc releaseFileTextView(panel: KosmoGitDiffPanel, path: string) =
  if not panel.sections.hasKey(path):
    return
  let section = addr panel.sections[path]
  if section[].textView.isNil:
    return
  let textView = section[].textView
  textView.removeFromSuperview()
  textView.setHiddenFromLayout(true)
  section[].textView = nil
  section[].cancelHighlight()
  section[].ready = false
  section[].layoutStarted = false

proc releaseFileDisclosureButton(panel: KosmoGitDiffPanel, path: string) =
  if not panel.sections.hasKey(path):
    return
  let section = addr panel.sections[path]
  if section[].disclosureButton.isNil:
    return
  let button = section[].disclosureButton
  button.removeFromSuperview()
  button.openButton.removeFromSuperview()
  button.setHiddenFromLayout(true)
  section[].disclosureButton = nil
  panel.disclosureButtons.del path
  if panel.disclosureButtonPool.len < GitDiffDisclosureButtonPoolLimit:
    panel.disclosureButtonPool.add button

proc ensureFileMaterialized(panel: KosmoGitDiffPanel, index: int, forceText = false) =
  if panel.closed or index notin 0 ..< panel.snapshot.files.len:
    return
  let
    file = panel.snapshot.files[index]
    path = file.path
  if not panel.sections.hasKey(path):
    return
  let section = addr panel.sections[path]
  if section[].disclosureButton.isNil:
    let button =
      if panel.disclosureButtonPool.len > 0:
        let next = panel.disclosureButtonPool[^1]
        panel.disclosureButtonPool.setLen(panel.disclosureButtonPool.len - 1)
        next
      else:
        panel.newDisclosureButton(index, path, nimkit.rect(0, 0, 100, 30))
    panel.bindDisclosureButton(button, index, path)
    section[].disclosureButton = button
    panel.disclosureButtons[path] = button
    panel.documentView.addSubview(button)
    panel.documentView.addSubview(button.openButton)
  if forceText or path notin panel.collapsed:
    if section[].textView.isNil:
      let textView = panel.newGitDiffTextView()
      textView.accessibilityLabel = "Diff for " & path
      section[].textView = textView
      panel.documentView.addSubview(textView)
      if section[].patchState in {gdpsSkipped, gdpsFailed}:
        textView.textStorage = nimkit.newTextStorage(
          if section[].patchError.len > 0:
            section[].patchError
          else:
            "This diff could not be loaded."
        )
        section[].ready = true
      elif section[].patchState == gdpsLoaded and not section[].pending:
        section[].ready = false
        panel.queueSection(path)
      else:
        textView.textStorage = nimkit.newTextStorage("Loading diff…")

proc syncDisclosureButton(panel: KosmoGitDiffPanel, index: int, frame: nimkit.Rect) =
  let
    file = panel.snapshot.files[index]
    section = addr panel.sections[file.path]
    button = section[].disclosureButton
  if button.isNil:
    return
  button.fileIndex = index
  button.title =
    file.path & (
      if section[].patchState == gdpsLoaded:
        if file.binary: "   binary"
        else:
          "   +" & $file.additions & " / −" & $file.deletions
      elif section[].patchPending:
        "   preparing…"
      elif section[].patchState in {gdpsSkipped, gdpsFailed}:
        "   diff unavailable"
      else:
        "   " & gitDiffStatusLabel(file.status)
    )
  let openWidth = min(68.0'f32, max(frame.size.width - 24.0'f32, 0.0'f32))
  button.setFrameFromLayout(
    nimkit.rect(
      frame.origin.x, frame.origin.y, frame.size.width - openWidth, frame.size.height
    )
  )
  button.openButton.setFrameFromLayout(
    nimkit.rect(frame.maxX - openWidth, frame.origin.y, openWidth, frame.size.height)
  )
  button.openButton.enabled =
    not panel.onOpenFile.isNil and panel.snapshot.rootPath.len > 0 and
    fileExists(panel.snapshot.workingFilePath(file.path))
  button.openButton.identifier = "kosmo.gitDiff.openFile." & $index
  button.openButton.accessibilityIdentifier = "kosmo.gitDiff.openFile." & $index
  button.openButton.accessibilityLabel = "Open " & file.path & " in editor"
  button.openButton.toolTip =
    if button.openButton.enabled:
      "Open working file in editor: " & file.path
    else:
      "Working file is unavailable: " & file.path
  button.openButton.setHiddenFromLayout(false)
  button.setHiddenFromLayout(false)
  let expanded = file.path notin panel.collapsed
  if button.expanded != expanded or button.styleGeneration != panel.styleGeneration:
    button.expanded = expanded
    button.styleGeneration = panel.styleGeneration
    button.needsDisplay = true
  button.toolTip = (if expanded: "Collapse " else: "Expand ") & file.path

proc bufferedViewport(panel: KosmoGitDiffPanel): nimkit.Rect =
  let
    viewport = panel.scrollView.viewportSize()
    offset = panel.scrollView.contentOffset()
    buffer = max(viewport.height, 120.0'f32) * 2
    top = max(offset.y - buffer, 0.0'f32)
  nimkit.rect(
    0, top, max(viewport.width, 1.0'f32), offset.y + viewport.height + buffer - top
  )

proc syncDisclosureButtons(panel: KosmoGitDiffPanel) =
  if panel.closed or panel.scrollView.isNil or panel.layingOutSections:
    return
  panel.layingOutSections = true
  defer:
    panel.layingOutSections = false
    panel.diffScrollGeometryChanged()
    panel.revealPendingSearch()
  let
    viewport = panel.scrollView.viewportSize()
    width = max(viewport.width - 48, 1)
    materializedRect = panel.bufferedViewport()
  let summary = panel.markdownView.textView().layoutManager().layoutSnapshot()
  let summaryHeight = max(
    summary.contentSize.height + panel.markdownView.textInsets().vertical,
    GitDiffReservedSummaryHeight,
  )
  panel.markdownView.setFrameFromLayout(
    nimkit.rect(0, 0, viewport.width, summaryHeight)
  )
  var
    desiredButtons = initHashSet[string]()
    desiredTextViews = initHashSet[string]()
    y = summaryHeight + 16
    documentWidth = viewport.width
    focusedDisclosurePath: string
  let owner = panel.window()
  if owner of nimkit.Window:
    for path, section in panel.sections:
      if nimkit.Window(owner).firstResponder == section.disclosureButton or (
        not section.disclosureButton.isNil and
        nimkit.Window(owner).firstResponder == section.disclosureButton.openButton
      ):
        focusedDisclosurePath = path
        break
  if focusedDisclosurePath.len > 0:
    desiredButtons.incl focusedDisclosurePath
  for path in panel.forcedDisclosurePaths:
    if panel.sections.hasKey(path):
      desiredButtons.incl path
  for path in panel.forcedTextPaths:
    if panel.sections.hasKey(path):
      desiredButtons.incl path
      desiredTextViews.incl path
  for file in panel.snapshot.files:
    let
      path = file.path
      section = addr panel.sections[path]
      headingFrame = nimkit.rect(24, y, width, 30)
      expanded = path notin panel.collapsed
      contentHeight = max(section[].contentHeight, 24.0'f32)
      contentFrame = nimkit.rect(24, y + 38, max(width, 1), contentHeight)
    if not headingFrame.intersection(materializedRect).isEmpty:
      desiredButtons.incl path
    # Opened sections retain their text, selection, and layout until collapsed.
    if expanded and (
      not section[].textView.isNil or path in panel.manuallyExpanded or
      not contentFrame.intersection(materializedRect).isEmpty
    ):
      desiredButtons.incl path
      desiredTextViews.incl path
    if expanded:
      y += 38 + contentHeight + 24
    else:
      y += 46
  for path in desiredTextViews:
    let section = addr panel.sections[path]
    if section[].patchState == gdpsUnloaded and not section[].patchPending:
      let explicit = path in panel.explicitPatchPaths
      if not section[].requiresExplicitLoad or explicit:
        panel.queueFilePatch(path, explicit)
  var releasedTextView: bool
  for path, section in panel.sections:
    if not desiredTextViews.contains(path) and not section.textView.isNil:
      panel.releaseFileTextView(path)
      releasedTextView = true
    if not desiredButtons.contains(path) and not section.disclosureButton.isNil:
      panel.releaseFileDisclosureButton(path)
  if releasedTextView:
    panel.updateLoading()
  panel.sectionGeometry.setLen(panel.snapshot.files.len)
  y = summaryHeight + 16
  for index, file in panel.snapshot.files:
    let path = file.path
    let section = addr panel.sections[path]
    if path in desiredButtons:
      panel.ensureFileMaterialized(index, forceText = path in desiredTextViews)
    let geometry = addr panel.sectionGeometry[index]
    geometry[].heading = nimkit.rect(
      24 + GitDiffCardPadding, y, max(width - GitDiffCardPadding * 2, 1), 30
    )
    geometry[].content = default(nimkit.Rect)
    panel.syncDisclosureButton(index, geometry[].heading)
    let expanded = path notin panel.collapsed
    y += 38
    if expanded:
      let textView = section[].textView
      if not textView.isNil:
        let manager = textView.layoutManager()
        textView.setHiddenFromLayout(false)
        if section[].ready and not section[].layoutStarted:
          textView.setFrameFromLayout(nimkit.rect(24, y, max(width, 1), 1))
          manager.requestBackgroundLayout(allowUncachedLayout = true)
          section[].layoutStarted = true
        let snapshot = manager.layoutSnapshot()
        let size = nimkit.initSize(
          max(snapshot.contentSize.width, snapshot.usedRect.maxX),
          max(snapshot.contentSize.height, snapshot.usedRect.maxY),
        )
        var codeHeight = max(size.height, 24.0'f32)
        if section[].ready and not manager.isBackgroundLayoutPending():
          section[].contentHeight = codeHeight
        else:
          codeHeight = max(section[].contentHeight, 24.0'f32)
        let codeWidth = max(max(width, size.width + GitDiffCardPadding), 1.0'f32)
        textView.setFrameFromLayout(nimkit.rect(24, y, codeWidth, codeHeight))
        geometry[].content = textView.frame()
        documentWidth = max(documentWidth, codeWidth + 48)
        y += codeHeight + 24
      else:
        let contentHeight = max(section[].contentHeight, 24.0'f32)
        geometry[].content = nimkit.rect(24, y, max(width, 1), contentHeight)
        y += contentHeight + 24
    else:
      let textView = section[].textView
      if not textView.isNil:
        textView.setHiddenFromLayout(true)
      y += 8
  panel.documentView.setFrameFromLayout(
    nimkit.rect(0, 0, documentWidth, max(y, viewport.height))
  )
  panel.documentView.needsDisplay = true
  panel.sectionViewport = viewport
  panel.sectionLayoutValid = true
  panel.materializedRect = materializedRect
  panel.scrollView.tile()
  if panel.scrollView.viewportSize() == viewport:
    # Newly completed layouts can shorten sections and expose more rows than
    # the initial materialization pass predicted.
    panel.syncVisibleSections()

proc scheduleSectionLayout(panel: KosmoGitDiffPanel) =
  panel.sectionLayoutValid = false
  if panel.closed or panel.relayoutPending:
    return
  panel.relayoutPending = true
  var weakPanel: BackRef[KosmoGitDiffPanel]
  weakPanel.target = panel
  scheduleMainThreadWork(
    proc(): bool =
      let panel = weakPanel{}
      if panel.isNil:
        return
      if not panel.closed:
        panel.relayoutPending = false
        panel.syncDisclosureButtons()
  )

proc syncVisibleSections(panel: KosmoGitDiffPanel) =
  ## Use established section geometry to load newly exposed content. Existing
  ## text layouts and opened sections remain untouched while scrolling.
  if not panel.sectionLayoutValid:
    panel.scheduleSectionLayout()
    return
  let materializedRect = panel.bufferedViewport()
  var first = 0
  var last = panel.sectionGeometry.len
  while first < last:
    let
      middle = (first + last) div 2
      geometry = panel.sectionGeometry[middle]
    if max(geometry.heading.maxY, geometry.content.maxY) < materializedRect.minY:
      first = middle + 1
    else:
      last = middle
  var
    desiredButtons = initHashSet[string]()
    addedTextView: bool
    index = first
  while index < panel.sectionGeometry.len:
    let geometry = panel.sectionGeometry[index]
    if geometry.heading.minY > materializedRect.maxY:
      break
    let
      path = panel.snapshot.files[index].path
      section = addr panel.sections[path]
      hadTextView = not section[].textView.isNil
    desiredButtons.incl path
    panel.ensureFileMaterialized(index)
    panel.syncDisclosureButton(index, geometry.heading)
    if not section[].textView.isNil:
      if not hadTextView:
        addedTextView = true
      if section[].patchState == gdpsUnloaded and not section[].patchPending:
        let explicit = path in panel.explicitPatchPaths
        if not section[].requiresExplicitLoad or explicit:
          panel.queueFilePatch(path, explicit)
    inc index
  let owner = panel.window()
  var released: seq[string]
  for path, button in panel.disclosureButtons:
    let section = addr panel.sections[path]
    if path in desiredButtons or path in panel.forcedDisclosurePaths or
        path in panel.forcedTextPaths or
        (path notin panel.collapsed and not section[].textView.isNil) or (
      owner of nimkit.Window and
      nimkit.Window(owner).firstResponder in
      [nimkit.Responder(button), nimkit.Responder(button.openButton)]
    ):
      continue
    released.add path
  for path in released:
    panel.releaseFileDisclosureButton(path)
  panel.materializedRect = materializedRect
  if addedTextView:
    panel.scheduleSectionLayout()

proc diffScrollGeometryChanged(panel: KosmoGitDiffPanel) {.slot.} =
  if panel.closed or panel.scrollView.isNil or panel.layingOutSections or
      panel.relayoutPending:
    return
  let viewport = panel.scrollView.viewportSize()
  if not panel.sectionLayoutValid or viewport != panel.sectionViewport:
    panel.scheduleSectionLayout()
    return
  let offset = panel.scrollView.contentOffset()
  if offset.y >= panel.materializedRect.minY and
      offset.y + viewport.height <= panel.materializedRect.maxY:
    return
  if panel.viewportUpdatePending:
    return
  panel.viewportUpdatePending = true
  var weakPanel: BackRef[KosmoGitDiffPanel]
  weakPanel.target = panel
  scheduleMainThreadWork(
    proc(): bool =
      let panel = weakPanel{}
      if panel.isNil:
        return
      panel.viewportUpdatePending = false
      if not panel.closed and not panel.relayoutPending:
        panel.syncVisibleSections()
  )

func fileCard(geometry: GitDiffSectionGeometry): nimkit.Rect =
  ## One shaded card holds a file's heading and, when expanded, its diff.
  let heading = geometry.heading
  if heading.isEmpty:
    return
  var
    left = heading.minX - GitDiffCardPadding
    right = heading.maxX + GitDiffCardPadding
    bottom = heading.maxY + 4
  if not geometry.content.isEmpty:
    left = min(left, geometry.content.minX)
    right = max(right, geometry.content.maxX)
    bottom = geometry.content.maxY + 8
  nimkit.rect(left, heading.minY - 4, right - left, bottom - heading.minY + 4)

protocol GitDiffDocumentDrawing of nimkit.ViewDrawingProtocol:
  method draw(view: GitDiffDocumentView, context: nimkit.DrawContext) =
    if view.panel.isNil:
      return
    let panel = view.panel{}
    let visible = context.visibleRect()
    discard context.addRenderRectangle(
      context.renderRectFor(view.bounds()),
      panel.markdownView.markdownStyle().backgroundColor,
    )
    let style = panel.markdownView.markdownStyle().codeBlockStyle
    for geometry in panel.sectionGeometry:
      let card = geometry.fileCard()
      if card.minY > visible.maxY:
        break
      if not card.intersection(visible).isEmpty:
        discard context.addRenderRectangle(
          context.renderRectFor(card),
          style.backgroundColor,
          style.outlineColor,
          style.outlineWidth,
          style.cornerRadius,
        )

proc layoutDisclosureButtons(
    panel: KosmoGitDiffPanel, snapshot: nimkit.TextLayoutSnapshot
) {.slot.} =
  discard snapshot
  panel.scheduleSectionLayout()

proc markdownParsingFinished(panel: KosmoGitDiffPanel, workerThreadId: int) {.slot.} =
  discard workerThreadId
  panel.scheduleSectionLayout()

proc disclosureButtonForFile*(panel: KosmoGitDiffPanel, fileIndex: int): nimkit.Button =
  ## Return a disclosure control, materializing that row when necessary.
  if fileIndex in 0 ..< panel.snapshot.files.len:
    let path = panel.snapshot.files[fileIndex].path
    panel.forcedDisclosurePaths.clear()
    panel.forcedDisclosurePaths.incl path
    panel.ensureFileMaterialized(fileIndex)
    panel.syncDisclosureButtons()
    return panel.disclosureButtons.getOrDefault(path)

proc focusFirstDisclosure(panel: KosmoGitDiffPanel): bool =
  panel.syncDisclosureButtons()
  for file in panel.snapshot.files:
    let button = panel.disclosureButtons.getOrDefault(file.path)
    if not button.isNil and not button.hidden:
      let owner = button.window()
      if owner of nimkit.Window:
        return nimkit.Window(owner).makeFirstResponder(button)
      return

proc toggleToolbarFocus*(panel: KosmoGitDiffPanel, focused: nimkit.Responder): bool =
  ## Toggle keyboard focus between the diff content and the panel toolbar.
  ## The toolbar target is the first visible, enabled control so snapshot-only
  ## diffs (whose refresh button is disabled) still reach a focusable control.
  if panel.isNil or panel.markdownView.isNil:
    return false
  let owner = panel.window()
  if not (owner of nimkit.Window):
    return false
  let window = nimkit.Window(owner)
  for control in [
    nimkit.Control(panel.refreshButton), panel.fromRevisionButton,
    panel.toRevisionButton, panel.fromHistoryButton, panel.toHistoryButton,
    panel.expandButton, panel.collapseButton, panel.autoRefreshSwitch,
  ]:
    if not control.isNil and not control.hidden():
      if focused == nimkit.Responder(control):
        return window.makeFirstResponder(panel.markdownView.textView())
      if control.enabled:
        return window.makeFirstResponder(control)
  false

protocol GitDiffToolbarFocus of nimkit.ToolbarFocusProtocol:
  method requestToolbarFocus(
      panel: KosmoGitDiffPanel, focused: nimkit.Responder
  ): Option[bool] =
    some(panel.toggleToolbarFocus(focused))

proc `keyEquivalentHandler=`*(
    panel: KosmoGitDiffPanel, handler: GitDiffKeyEquivalentHandler
) =
  ## Route application-specific key equivalents before Markdown navigation.
  panel.keyEquivalentHandler = handler

proc handleSharedKeys(panel: KosmoGitDiffPanel, event: nimkit.KeyEvent): bool =
  if event.key == nimkit.keyF and event.modifiers == nimkit.shortcutModifiers():
    return panel.showSearch()
  if not panel.search.isNil and panel.search.handleSearchKey(event):
    return true
  panel.routeReaderPaneKey(event, panel.keyEquivalentHandler)

proc handleReaderKeys(panel: KosmoGitDiffPanel, event: nimkit.KeyEvent): bool =
  if panel.handleSharedKeys(event):
    return true
  if event.key == nimkit.keyTab and event.modifiers == {}:
    return panel.focusFirstDisclosure()
  panel.scrollView.handleScrollNavigationKey(event)

# Resolve the selector before protocol expansion mixes in menu/window overloads.
let performKeyEquivalent = nimkitSelectors.performKeyEquivalent()

protocol GitDiffKeyEquivalents of nimkit.ResponderCommandDispatchProtocol:
  method performKeyEquivalent(panel: KosmoGitDiffPanel, event: nimkit.KeyEvent): bool =
    panel.handleSharedKeys(event)

proc executeDiff(
  worker: AgentProxy[GitDiffWorker],
  root: string,
  scopePath: string,
  comparison: GitDiffComparison,
  generation: uint64,
  control: SharedPtr[GitDiffControl],
) {.signal.}

proc diffFinished(
  worker: GitDiffWorker, snapshot: GitDiffSnapshot, generation: uint64
) {.signal.}

proc executeDiffCommand(
  worker: AgentProxy[GitDiffWorker],
  command: string,
  workingDirectory: string,
  generation: uint64,
  control: SharedPtr[GitDiffControl],
) {.signal.}

proc executeFileDiff(
  worker: AgentProxy[GitDiffWorker],
  root: string,
  path: string,
  status: GitDiffFileStatus,
  requiresExplicitLoad: bool,
  comparison: GitDiffComparison,
  hasHead: bool,
  limits: GitDiffPatchLimits,
  usedBytes: int,
  explicit: bool,
  generation: uint64,
  control: SharedPtr[GitDiffControl],
) {.signal.}

proc fileDiffFinished(
  worker: GitDiffWorker, loaded: SharedPtr[GitDiffFileLoadResult]
) {.signal.}

proc executeDiff(
    worker: GitDiffWorker,
    root: string,
    scopePath: string,
    comparison: GitDiffComparison,
    generation: uint64,
    control: SharedPtr[GitDiffControl],
) {.slot.} =
  emit worker.diffFinished(
    readGitDiff(root, control, scopePath, comparison = comparison), generation
  )

proc readCommandDiff*(
    command, workingDirectory: string, cancelled: proc(): bool {.closure, gcsafe.} = nil
): GitDiffSnapshot =
  ## Run `command` through the shell and parse its output as a unified diff.
  let output =
    try:
      when defined(windows):
        runBackgroundCommand(
          "cmd",
          ["/d", "/s", "/c", command],
          workingDirectory,
          timeoutMilliseconds = GitDiffCommandTimeoutMilliseconds,
          cancelled = cancelled,
          maxOutputBytes = GitDiffCommandOutputLimit,
          diagnosticName = "Git diff command",
        )
      else:
        runBackgroundCommand(
          "/bin/sh",
          ["-c", command],
          workingDirectory,
          timeoutMilliseconds = GitDiffCommandTimeoutMilliseconds,
          cancelled = cancelled,
          maxOutputBytes = GitDiffCommandOutputLimit,
          diagnosticName = "Git diff command",
        )
    except CatchableError as error:
      BackgroundCommandResult(exitCode: -1, output: error.msg)
  result = parseGitDiff(output.output, workingDirectory)
  # `git diff --exit-code` exits with 1 when it prints changes, so only a
  # failure without a diff is reported as an error.
  if output.exitCode != 0 and result.files.len == 0:
    result.errorMessage =
      "`" & command & "` exited with status " & $output.exitCode &
      (if output.output.strip().len > 0: ": " & output.output.strip()
      else: "")

proc executeDiffCommand(
    worker: GitDiffWorker,
    command: string,
    workingDirectory: string,
    generation: uint64,
    control: SharedPtr[GitDiffControl],
) {.slot.} =
  let cancelled = proc(): bool {.closure, gcsafe.} =
    control[].cancelled.load(moAcquire)
  emit worker.diffFinished(
    readCommandDiff(command, workingDirectory, cancelled), generation
  )

proc executeFileDiff(
    worker: GitDiffWorker,
    root: string,
    path: string,
    status: GitDiffFileStatus,
    requiresExplicitLoad: bool,
    comparison: GitDiffComparison,
    hasHead: bool,
    limits: GitDiffPatchLimits,
    usedBytes: int,
    explicit: bool,
    generation: uint64,
    control: SharedPtr[GitDiffControl],
) {.slot.} =
  let file =
    GitFileDiff(path: path, status: status, requiresExplicitLoad: requiresExplicitLoad)
  var loaded = loadGitDiffFile(
    root, hasHead, comparison, file, limits, usedBytes, explicit, control
  )
  loaded.comparison = comparison
  loaded.generation = generation
  loaded.threadId = getThreadId()
  emit worker.fileDiffFinished(newSharedPtr(unsafeIsolate(move loaded)))

proc highlightDiff(
  worker: AgentProxy[GitDiffHighlightWorker],
  path: string,
  key: GitDiffHighlightKey,
  visibleSource: string,
  style: nimkit.MarkdownStyle,
  generation: uint64,
  control: SharedPtr[GitDiffControl],
  requestState: SharedPtr[GitDiffHighlightRequestState],
  reservation: SharedPtr[GitDiffByteReservation],
  grammarSources: seq[nimkit.MatterGrammarSource],
) {.signal.}

proc highlightingFinished(
  worker: GitDiffHighlightWorker, highlighted: SharedPtr[GitDiffHighlightResult]
) {.signal.}

proc highlightDiff(
    worker: GitDiffHighlightWorker,
    path: string,
    key: GitDiffHighlightKey,
    visibleSource: string,
    style: nimkit.MarkdownStyle,
    generation: uint64,
    control: SharedPtr[GitDiffControl],
    requestState: SharedPtr[GitDiffHighlightRequestState],
    reservation: SharedPtr[GitDiffByteReservation],
    grammarSources: seq[nimkit.MatterGrammarSource],
) {.slot.} =
  let startedAt = getMonoTime()
  defer:
    reservation.completeGitDiffByteReservation()

  proc requestCurrent(): bool =
    not control[].cancelled.load(moAcquire) and
      requestState[].generation.load(moAcquire) == generation

  proc withinBudget(): bool =
    getMonoTime() - startedAt < initDuration(
      milliseconds = GitDiffHighlightTimeBudgetMs
    )

  proc cancelledRequest(): bool =
    not requestCurrent() or not withinBudget()

  if not requestCurrent():
    return
  var prepared = GitDiffHighlightResult(
    path: path, source: visibleSource, generation: generation, threadId: getThreadId()
  )
  var fallbackPlain: bool
  try:
    if worker.grammarSources != grammarSources:
      worker.grammars.setGrammarSources(grammarSources)
      worker.grammarSources = grammarSources
      worker.cached = false
    var spans: seq[nimkit.SyntaxTokenSpan]
    if not withinBudget():
      fallbackPlain = true
    elif worker.cached and worker.key == key:
      spans = worker.spans
    else:
      var complete = false
      spans = diffHighlight(
        worker.grammars, key.source, key.language, GitDiffHighlightTimeBudgetMs,
        cancelledRequest, complete,
      )
      if not requestCurrent():
        return
      if not complete or not withinBudget():
        fallbackPlain = true
      else:
        let cacheBytes =
          int64(key.source.len) + int64(spans.len * sizeof(nimkit.SyntaxTokenSpan))
        let previousCacheBytes = worker.cacheReservation[].bytes
        let cacheDelta = cacheBytes - previousCacheBytes
        var cache = cacheDelta <= 0
        if cacheDelta > 0:
          cache = control.reserveHighlightCacheBytes(cacheDelta)
        if cache:
          if cacheDelta < 0:
            control.releaseHighlightCacheBytes(-cacheDelta)
          worker.cacheReservation[].bytes = cacheBytes
          worker.spans = move spans
          worker.key = key
          worker.cached = true
          spans = worker.spans
        prepared.built = true
    if not fallbackPlain:
      let attributes = diffTextAttributes(style)
      for span in visibleSpans(key.source, visibleSource, spans, cancelledRequest):
        var token = attributes
        token.foregroundColor = style.syntaxTokenColors[span.tokenClass]
        if span.changeKind != nimkit.sckUnchanged:
          let tint = (
            if span.changeKind == nimkit.sckAdded:
              nimkit.color(0.20, 0.65, 0.35, 1)
            else: nimkit.color(0.85, 0.25, 0.30, 1)
          )
          token.lineBackgroundColor = tint
          token.lineBackgroundColor.a = 0.13
          if span.changeMarker:
            token.foregroundColor = tint
        prepared.runs.add nimkit.TextAttributeRun(range: span.range, attributes: token)
      if not requestCurrent():
        return
      if not withinBudget():
        fallbackPlain = true
    if fallbackPlain:
      prepared.runs = default(seq[nimkit.TextAttributeRun])
      let sourceLength = visibleSource.runeLen
      if sourceLength > 0:
        prepared.runs.add nimkit.TextAttributeRun(
          range: nimkit.initTextRange(0, sourceLength),
          attributes: diffTextAttributes(style),
        )
  except CatchableError as error:
    prepared.errorMessage = error.msg
  if requestCurrent():
    emit worker.highlightingFinished(newSharedPtr(unsafeIsolate(move prepared)))

proc updateLoading(panel: KosmoGitDiffPanel) =
  panel.loading = panel.readingGit
  var preparing = panel.readingGit and not panel.hasSnapshot
  for section in panel.sections.values:
    panel.loading = panel.loading or section.patchPending or section.pending
    preparing = preparing or section.patchPending or section.pending
  let refreshable = panel.repositoryBacked or panel.diffCommand.len > 0
  panel.refreshButton.enabled = not preparing and refreshable
  panel.autoRefreshSwitch.enabled = refreshable

proc applyHighlighting(
    panel: KosmoGitDiffPanel, highlighted: SharedPtr[GitDiffHighlightResult]
) {.slot.} =
  if panel.closed or not panel.sections.hasKey(highlighted[].path):
    return
  var section = addr panel.sections[highlighted[].path]
  if section[].generation != highlighted[].generation or not section[].pending:
    return
  var prepared = move highlighted[]
  section[].clearQueuedHighlight()
  section[].ready = not section[].textView.isNil
  section[].layoutStarted = false
  if prepared.built:
    inc panel.xHighlightBuildCount
  panel.xHighlightThreadId = prepared.threadId
  if not section[].textView.isNil:
    if prepared.errorMessage.len > 0:
      section[].textView.textStorage =
        nimkit.newTextStorage("Could not prepare this diff: " & prepared.errorMessage)
    else:
      section[].textView.textStorage =
        nimkit.newTextStorage(move prepared.source, move prepared.runs)
  panel.updateLoading()
  panel.scheduleSectionLayout()

proc finishPlainHighlighting(panel: KosmoGitDiffPanel, path: string) =
  var section = addr panel.sections[path]
  section[].clearQueuedHighlight()
  section[].ready = not section[].textView.isNil
  section[].layoutStarted = false
  if not section[].textView.isNil:
    section[].textView.textStorage = nimkit.newTextStorage(
      section[].patch.replace("\r\n", "\n"),
      diffTextAttributes(panel.markdownView.markdownStyle()),
    )
  panel.updateLoading()
  panel.scheduleSectionLayout()

proc queueSection(panel: KosmoGitDiffPanel, path: string) =
  if not panel.sections.hasKey(path) or panel.sections[path].textView.isNil:
    return
  let section = addr panel.sections[path]
  let installedLanguage = panel.xMatterGrammarSources.matterLanguageForFile(path)
  let key = (
    source: section[].syntaxPatch.replace("\r\n", "\n"),
    language:
      "diff:" &
      (if installedLanguage.len > 0: installedLanguage
      else: path.diffLanguage()),
  )
  let visibleSource = section[].patch.replace("\r\n", "\n")
  if section[].pending and section[].queuedKey == key and
      section[].queuedVisibleSource == visibleSource and
      section[].queuedStyleGeneration == panel.styleGeneration:
    return

  inc panel.generation
  section[].generation = panel.generation
  section[].pending = true
  section[].queuedKey = key
  section[].queuedVisibleSource = visibleSource
  section[].queuedStyleGeneration = panel.styleGeneration
  if section[].highlightRequestState.isNil:
    section[].highlightRequestState = newSharedPtr(GitDiffHighlightRequestState)
  section[].highlightRequestState[].generation.store(panel.generation, moRelease)
  let reservedBytes = key.source.len + visibleSource.len
  if key.source.len > GitDiffMaximumHighlightSourceBytes or
      not panel.control.reserveHighlightBytes(reservedBytes):
    panel.finishPlainHighlighting(path)
    return
  let reservation =
    newGitDiffByteReservation(panel.control, gdrQueued, int64(reservedBytes))
  emit panel.highlightWorker.highlightDiff(
    path,
    key,
    visibleSource,
    panel.markdownView.markdownStyle(),
    panel.generation,
    panel.control,
    section[].highlightRequestState,
    reservation,
    panel.xMatterGrammarSources,
  )
  panel.updateLoading()

proc updateSnapshotFile(panel: KosmoGitDiffPanel, file: GitFileDiff) =
  let index = panel.snapshotFileIndexes.getOrDefault(file.path, -1)
  if index >= 0:
    panel.snapshot.files[index] = file

func snapshotFileIndex(panel: KosmoGitDiffPanel, path: string): int =
  panel.snapshotFileIndexes.getOrDefault(path, -1)

proc skipQueuedPatch(panel: KosmoGitDiffPanel, path, message: string) =
  if not panel.sections.hasKey(path):
    return
  var section = addr panel.sections[path]
  section[].patchPending = false
  section[].patchState = gdpsSkipped
  section[].patchError = message
  let index = panel.snapshotFileIndex(path)
  if index >= 0:
    panel.snapshot.files[index].patchState = gdpsSkipped
    panel.snapshot.files[index].errorMessage = message
    panel.snapshot.files[index].patchBytes = 0

proc startNextPatch(panel: KosmoGitDiffPanel) =
  if panel.closed or panel.activePatchPath.len > 0:
    return
  while panel.patchQueue.len > 0:
    let request = panel.patchQueue.pop()
    if not panel.sections.hasKey(request.path):
      continue
    let section = addr panel.sections[request.path]
    if section[].loadGeneration != request.generation or not section[].patchPending:
      continue
    if not panel.repositoryBacked:
      section[].patchPending = false
      continue
    if panel.patchBytesUsed >= panel.patchLimits.totalBytes:
      panel.skipQueuedPatch(
        request.path,
        patchLimitError(request.path, panel.patchLimits.perFileBytes, total = true),
      )
      continue
    panel.activePatchPath = request.path
    let fileIndex = panel.snapshotFileIndex(request.path)
    if fileIndex < 0:
      section[].patchPending = false
      panel.activePatchPath.setLen(0)
      continue
    let file = panel.snapshot.files[fileIndex]
    let rootPath =
      if panel.snapshot.rootPath.len > 0:
        panel.snapshot.rootPath
      else:
        panel.repositoryRootPath
    emit panel.worker.executeFileDiff(
      rootPath, request.path, file.status, file.requiresExplicitLoad,
      panel.snapshot.patchComparison, panel.snapshot.hasHead, panel.patchLimits,
      panel.patchBytesUsed, request.explicit, request.generation, panel.control,
    )
    return
  panel.updateLoading()
  panel.renderDiff()
  panel.scheduleSectionLayout()

proc queueFilePatch(
    panel: KosmoGitDiffPanel, path: string, explicit: bool, retry = false
) =
  if panel.closed or not panel.sections.hasKey(path) or not panel.repositoryBacked:
    return
  let section = addr panel.sections[path]
  if section[].patchPending or section[].patchState == gdpsLoaded:
    return
  if section[].patchState in {gdpsSkipped, gdpsFailed} and not retry:
    return
  inc panel.patchGeneration
  section[].patchPending = true
  section[].loadGeneration = panel.patchGeneration
  panel.patchQueue.add GitDiffPatchRequest(
    path: path, generation: panel.patchGeneration, explicit: explicit
  )
  panel.updateLoading()
  panel.startNextPatch()

proc repositoryFileDiffFinished(
    panel: KosmoGitDiffPanel, loaded: SharedPtr[GitDiffFileLoadResult]
) {.slot.} =
  if panel.closed:
    return
  let path = loaded[].file.path
  if panel.activePatchPath == path:
    panel.activePatchPath.setLen(0)
  if loaded[].comparison != panel.snapshot.patchComparison:
    panel.startNextPatch()
    return
  if not panel.sections.hasKey(path):
    panel.startNextPatch()
    return
  let section = addr panel.sections[path]
  if section[].loadGeneration != loaded[].generation:
    panel.startNextPatch()
    return
  let previousBytes = section[].patchBytes
  section[].patchPending = false
  section[].patchState = loaded[].file.patchState
  section[].patchError = loaded[].file.errorMessage
  section[].patchBytes = loaded[].file.patchBytes
  section[].additions = loaded[].file.additions
  section[].deletions = loaded[].file.deletions
  section[].binary = loaded[].file.binary
  if previousBytes > 0:
    panel.patchBytesUsed -= previousBytes
  if loaded[].file.patchState == gdpsLoaded:
    section[].patch = move loaded[].file.patch
    section[].syntaxPatch = move loaded[].file.syntaxPatch
    section[].requiresExplicitLoad = loaded[].file.requiresExplicitLoad
    panel.patchBytesUsed += section[].patchBytes
  else:
    section[].patch.setLen(0)
    section[].syntaxPatch.setLen(0)
  var snapshotFile = loaded[].file
  snapshotFile.revision = section[].revision
  snapshotFile.patch = section[].patch
  snapshotFile.syntaxPatch = section[].syntaxPatch
  snapshotFile.patchState = section[].patchState
  snapshotFile.patchBytes = section[].patchBytes
  snapshotFile.errorMessage = section[].patchError
  snapshotFile.additions = section[].additions
  snapshotFile.deletions = section[].deletions
  snapshotFile.binary = section[].binary
  panel.updateSnapshotFile(snapshotFile)
  if snapshotFile.large and path notin panel.manuallyExpanded:
    panel.collapsed.incl path
  if not section[].textView.isNil:
    if section[].patchState == gdpsLoaded:
      section[].ready = false
      section[].layoutStarted = false
      panel.queueSection(path)
    else:
      section[].textView.textStorage = nimkit.newTextStorage(
        if section[].patchError.len > 0:
          section[].patchError
        else:
          "This diff could not be loaded."
      )
      section[].ready = true
      section[].layoutStarted = false
  panel.updateLoading()
  panel.renderDiff()
  panel.scheduleSectionLayout()
  panel.startNextPatch()
  panel.search.refreshSearch()

func sameGitDiffMetadata(left, right: GitDiffSnapshot): bool =
  if left.source != right.source or left.rootPath != right.rootPath or
      left.scopePath != right.scopePath or left.branch != right.branch or
      left.comparison != right.comparison or left.hasHead != right.hasHead or
      left.errorMessage != right.errorMessage or left.revision != right.revision or
      left.fileLimitReached != right.fileLimitReached or
      left.files.len != right.files.len:
    return false
  for index, file in left.files:
    let other = right.files[index]
    if file.path != other.path or file.status != other.status or
        file.requiresExplicitLoad != other.requiresExplicitLoad or
        (other.large and not file.large):
      return false
  true

proc clearSectionContent(panel: KosmoGitDiffPanel, path: string) =
  if not panel.sections.hasKey(path):
    return
  let section = addr panel.sections[path]
  if section[].patchBytes > 0:
    panel.patchBytesUsed = max(panel.patchBytesUsed - section[].patchBytes, 0)
  section[].patch.setLen(0)
  section[].syntaxPatch.setLen(0)
  section[].patchState = gdpsUnloaded
  section[].patchError.setLen(0)
  section[].patchBytes = 0
  section[].additions = 0
  section[].deletions = 0
  section[].binary = false
  section[].loadGeneration = 0
  section[].patchPending = false
  section[].cancelHighlight()
  section[].ready = false
  section[].layoutStarted = false
  if not section[].textView.isNil:
    section[].textView.textStorage = nimkit.newTextStorage("Loading diff…")

func sameGitDiffFileMetadata(left, right: GitFileDiff): bool =
  left.path == right.path and left.status == right.status and
    left.requiresExplicitLoad == right.requiresExplicitLoad and left.large == right.large and
    left.revision.len > 0 and left.revision == right.revision

proc rebuildSnapshotFileIndexes(panel: KosmoGitDiffPanel) =
  panel.snapshotFileIndexes.clear()
  for index, file in panel.snapshot.files:
    panel.snapshotFileIndexes[file.path] = index

proc mergeSectionIntoSnapshot(panel: KosmoGitDiffPanel, index: int, path: string) =
  let section = addr panel.sections[path]
  if index notin 0 ..< panel.snapshot.files.len:
    return
  panel.snapshot.files[index].patch = section[].patch
  panel.snapshot.files[index].syntaxPatch = section[].syntaxPatch
  panel.snapshot.files[index].patchState = section[].patchState
  panel.snapshot.files[index].patchBytes = section[].patchBytes
  panel.snapshot.files[index].errorMessage = section[].patchError
  panel.snapshot.files[index].additions = section[].additions
  panel.snapshot.files[index].deletions = section[].deletions
  panel.snapshot.files[index].binary = section[].binary

proc applyDiff(panel: KosmoGitDiffPanel, snapshot: GitDiffSnapshot) {.slot.} =
  if panel.closed:
    return
  panel.readingGit = false
  panel.comparison = snapshot.comparison
  if panel.hasSnapshot and (
    if snapshot.source == gdsRepository:
      sameGitDiffMetadata(panel.snapshot, snapshot)
    else:
      panel.snapshot == snapshot
  ):
    panel.snapshot.branches = snapshot.branches
    panel.snapshot.revisions = snapshot.revisions
    panel.syncComparisonControls()
    panel.updateLoading()
    panel.scheduleSectionLayout()
    return
  let
    previousSnapshot = panel.snapshot
    revisionChanged =
      panel.hasSnapshot and snapshot.source == gdsRepository and (
        previousSnapshot.source != gdsRepository or
        previousSnapshot.rootPath != snapshot.rootPath or
        previousSnapshot.revision != snapshot.revision
      )
  if revisionChanged:
    panel.patchQueue.setLen(0)
  panel.hasSnapshot = true
  panel.snapshot = snapshot
  panel.syncComparisonControls()
  panel.rebuildSnapshotFileIndexes()
  var previousFileIndexes = initTable[string, int]()
  if revisionChanged and previousSnapshot.source == gdsRepository:
    for index, file in previousSnapshot.files:
      previousFileIndexes[file.path] = index
  var retained = initHashSet[string]()
  for index, file in snapshot.files:
    retained.incl file.path
    if not panel.sections.hasKey(file.path):
      panel.sections[file.path] = GitDiffSection(contentHeight: 24.0'f32)
    if file.path in panel.manuallyExpanded:
      panel.collapsed.excl file.path
    elif file.path in panel.manuallyCollapsed or file.collapseByDefault():
      panel.collapsed.incl file.path
    else:
      panel.collapsed.excl file.path
    let section = addr panel.sections[file.path]
    var previousFile: GitFileDiff
    var foundPreviousFile: bool
    if revisionChanged and previousSnapshot.source == gdsRepository and
        previousFileIndexes.hasKey(file.path):
      previousFile = previousSnapshot.files[previousFileIndexes[file.path]]
      foundPreviousFile = true
    let preservePatch =
      revisionChanged and foundPreviousFile and
      sameGitDiffFileMetadata(previousFile, file) and section[].patchState == gdpsLoaded and
      not section[].patchPending
    if revisionChanged and not preservePatch:
      panel.clearSectionContent(file.path)
    let incomingLoaded = file.patchState == gdpsLoaded or file.patch.len > 0
    var contentChanged: bool
    if incomingLoaded:
      contentChanged =
        section[].patchState != gdpsLoaded or section[].patch != file.patch or
        section[].syntaxPatch != file.syntaxPatch
      if contentChanged:
        panel.clearSectionContent(file.path)
        section[].patch = file.patch
        section[].syntaxPatch = file.syntaxPatch
        section[].patchState = gdpsLoaded
        section[].patchBytes =
          if file.patchBytes > 0:
            file.patchBytes
          else:
            file.patch.len + file.syntaxPatch.len
        panel.patchBytesUsed += section[].patchBytes
      section[].additions = file.additions
      section[].deletions = file.deletions
      section[].binary = file.binary
    section[].requiresExplicitLoad = file.requiresExplicitLoad
    section[].revision = file.revision
    if file.status != section[].status:
      section[].status = file.status
    section[].patchError = file.errorMessage
    if file.patchState in {gdpsSkipped, gdpsFailed}:
      section[].patchState = file.patchState
      section[].additions = file.additions
      section[].deletions = file.deletions
      section[].binary = file.binary
    panel.mergeSectionIntoSnapshot(index, file.path)
    if contentChanged and not section[].textView.isNil:
      section[].ready = false
      panel.queueSection(file.path)
  var stale: seq[string]
  for path in panel.sections.keys:
    if path notin retained:
      stale.add path
  for path in stale:
    let
      owner = panel.window()
      section = panel.sections[path]
      openButton =
        if section.disclosureButton.isNil: nil else: section.disclosureButton.openButton
    if owner of nimkit.Window and
        nimkit.Window(owner).firstResponder in [
          nimkit.Responder(section.textView),
          nimkit.Responder(section.disclosureButton),
          nimkit.Responder(openButton),
        ]:
      discard nimkit.Window(owner).makeFirstResponder(panel.markdownView.textView())
    panel.releaseFileTextView(path)
    panel.releaseFileDisclosureButton(path)
    panel.clearSectionContent(path)
    panel.sections.del path
    panel.collapsed.excl path
    panel.manuallyExpanded.excl path
    panel.manuallyCollapsed.excl path
    panel.forcedDisclosurePaths.excl path
    panel.forcedTextPaths.excl path
    panel.explicitPatchPaths.excl path
  panel.updateLoading()
  panel.renderDiff()
  if panel.search.searchVisible():
    panel.loadSearchPatches()
    panel.search.refreshSearch(reset = true)

proc repositoryDiffFinished(
    panel: KosmoGitDiffPanel, snapshot: GitDiffSnapshot, generation: uint64
) {.slot.} =
  if not panel.closed and generation == panel.readGeneration:
    if panel.diffCommand.len > 0:
      panel.commandPollDeadline = getMonoTime() + GitDiffCommandPollInterval
    panel.applyDiff(snapshot)

proc displayDiff*(panel: KosmoGitDiffPanel, snapshot: GitDiffSnapshot) =
  ## Replace the current contents with an already prepared, static snapshot.
  if panel.isNil or panel.closed:
    return
  panel.repositoryRootPath = ""
  panel.repositoryScopePath = ""
  panel.repositoryBacked = false
  panel.diffCommand = ""
  panel.diffCommandDirectory = ""
  inc panel.readGeneration
  panel.readingGit = false
  panel.applyDiff(snapshot)

proc displayCommandDiff*(panel: KosmoGitDiffPanel, command, workingDirectory: string) =
  ## Show the diff printed by a shell command run in `workingDirectory`. Refresh
  ## re-runs the command, and Auto-refresh re-runs it periodically.
  if panel.isNil or panel.closed or command.len == 0:
    return
  panel.repositoryRootPath = ""
  panel.repositoryScopePath = ""
  panel.repositoryBacked = false
  panel.diffCommand = command
  panel.diffCommandDirectory = normalizedPath(absolutePath(workingDirectory))
  panel.autoRefreshSwitch.toolTip = "Re-run `" & command & "` every 2 seconds"
  if panel.readingGit:
    inc panel.readGeneration
    panel.readingGit = false
  panel.refresh()

func diffCommand*(panel: KosmoGitDiffPanel): string =
  ## Return the shell command behind a command-backed diff, or an empty string.
  panel.diffCommand

proc pollRepositoryRefresh*(panel: KosmoGitDiffPanel): bool {.discardable.} =
  ## Start a trailing repository refresh once its quiet period has elapsed.
  if panel.isNil or panel.closed or panel.autoRefreshSwitch.isNil:
    return
  if not panel.autoRefreshSwitch.on:
    panel.refreshPending = false
    return
  if panel.diffCommand.len > 0:
    # Commands have no change notifications, so poll after each run finishes.
    if not panel.loading and getMonoTime() >= panel.commandPollDeadline:
      panel.refresh()
      result = true
    return
  if not panel.repositoryBacked or not panel.refreshPending or panel.loading:
    return
  if getMonoTime() >= panel.refreshDeadline:
    panel.refreshPending = false
    panel.refresh()
    result = true

proc scheduleRepositoryRefresh*(panel: KosmoGitDiffPanel) =
  ## Coalesce repository notifications until the workspace has been quiet.
  if panel.isNil or panel.closed or panel.autoRefreshSwitch.isNil or
      not panel.autoRefreshSwitch.on or not panel.repositoryBacked:
    return
  panel.refreshPending = true
  panel.refreshDeadline = getMonoTime() + panel.refreshDebounce

proc displayRepositoryDiff*(
    panel: KosmoGitDiffPanel, rootPath: string, scopePath = ""
) =
  ## Refresh a repository or path without clearing the displayed snapshot.
  if panel.isNil or panel.closed:
    return
  let changed =
    not panel.repositoryBacked or panel.repositoryRootPath != rootPath or
    panel.repositoryScopePath != scopePath
  if not panel.repositoryBacked or panel.repositoryRootPath != rootPath:
    panel.comparison = GitDiffComparison()
  panel.repositoryRootPath = rootPath
  panel.repositoryScopePath = scopePath
  panel.repositoryBacked = true
  panel.diffCommand = ""
  panel.diffCommandDirectory = ""
  panel.autoRefreshSwitch.toolTip = GitDiffRepositoryAutoRefreshToolTip
  panel.syncComparisonControls()
  if changed and panel.readingGit:
    inc panel.readGeneration
    panel.readingGit = false
    panel.updateLoading()
  panel.refresh()

proc refresh*(panel: KosmoGitDiffPanel) =
  ## Refresh the current repository, or re-run the diff command, on a worker thread.
  if not panel.closed and not panel.readingGit and panel.diffCommand.len > 0:
    panel.refreshPending = false
    inc panel.readGeneration
    panel.loading = true
    panel.readingGit = true
    if not panel.hasSnapshot:
      panel.refreshButton.enabled = false
      panel.renderDiff()
    emit panel.worker.executeDiffCommand(
      panel.diffCommand, panel.diffCommandDirectory, panel.readGeneration, panel.control
    )
  elif not panel.closed and not panel.readingGit and panel.repositoryBacked:
    panel.refreshPending = false
    inc panel.readGeneration
    inc panel.xRepositoryReadCount
    panel.loading = true
    panel.readingGit = true
    if not panel.hasSnapshot:
      panel.refreshButton.enabled = false
      panel.renderDiff()
    emit panel.worker.executeDiff(
      panel.repositoryRootPath, panel.repositoryScopePath, panel.comparison,
      panel.readGeneration, panel.control,
    )

proc waitForDiff*(panel: KosmoGitDiffPanel, timeoutMilliseconds = 10000): bool =
  ## Deliver worker results until the diff finishes, for callers without an event loop.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while getMonoTime() < deadline:
    discard panel.pollRepositoryRefresh()
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    var pending =
      panel.loading or panel.refreshPending or panel.relayoutPending or
      panel.viewportUpdatePending or panel.markdownView.isMarkdownParsing() or
      panel.markdownView.isMarkdownRendering() or
      panel.markdownView.textView().layoutManager().isBackgroundLayoutPending()
    for path, section in panel.sections:
      pending = pending or section.patchPending or section.pending
      if path notin panel.collapsed and not section.textView.isNil:
        pending =
          pending or section.textView.layoutManager().isBackgroundLayoutPending()
    if not pending:
      return true
    sleep(1)

proc close*(panel: KosmoGitDiffPanel) {.slot.} =
  if not panel.closed:
    panel.closed = true
    panel.keyEquivalentHandler = nil
    panel.onOpenFile = nil
    inc panel.generation
    panel.loading = false
    panel.refreshPending = false
    panel.control[].cancelled.store(true, moRelease)
    var paths: seq[string]
    for path, section in panel.sections.mpairs:
      section.cancelHighlight()
      paths.add path
    for path in paths:
      panel.releaseFileTextView(path)
      panel.releaseFileDisclosureButton(path)
    panel.sections.clear()
    panel.sectionGeometry.setLen(0)
    panel.sectionLayoutValid = false
    panel.snapshotFileIndexes.clear()
    panel.disclosureButtons.clear()
    panel.disclosureButtonPool.setLen(0)
    panel.forcedDisclosurePaths.clear()
    panel.forcedTextPaths.clear()
    panel.explicitPatchPaths.clear()
    panel.patchQueue.setLen(0)
    panel.activePatchPath.setLen(0)
    panel.highlightWorker = default(AgentProxy[GitDiffHighlightWorker])
    panel.pool.stop(immediate = true)
    panel.pool.join()
    discard getCurrentSigilThread().pollAll(NonBlocking)

proc historyControlWidth(button: nimkit.PopupMenuButton): float32 =
  var style = button.effectiveAppearance().resolveComboBoxStyle(
      nimkit.controlStyle(
        nimkit.srComboBox, id = button.styleId, classes = button.styleClasses
      )
    )
  style.minSize.width = 0
  var width = nimkit.textNaturalSize(GitDiffWorkingTreeSymbol, style.text).width
  for choice in GitDiffHistoryChoices:
    width = max(width, nimkit.textNaturalSize(choice.title, style.text).width)
  let titleSize = nimkit.initSize(width, style.text.fontSize)
  style.comboBoxControlSize(titleSize).width + 2

protocol GitDiffLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(panel: KosmoGitDiffPanel) =
    let
      bounds = panel.bounds()
      inset = min(12.0'f32, bounds.size.width * 0.05'f32)
      gap = min(8.0'f32, bounds.size.width * 0.03'f32)
      availableWidth = max(bounds.size.width - inset * 2.0'f32, 0)
      hasComparison = not panel.fromRevisionButton.hidden
      labelWidth = panel.autoRefreshLabel.sizeThatFits().width
      switchWidth = panel.autoRefreshSwitch.sizeThatFits().width
      labelGap = 2.0'f32
      separatorWidth =
        if hasComparison:
          panel.revisionSeparator.sizeThatFits().width
        else:
          0.0'f32
      historyWidth = panel.fromHistoryButton.historyControlWidth()
      historyGap = 4.0'f32
      comparisonMinimumWidth =
        (96.0'f32 + historyWidth + historyGap) * 2 + separatorWidth + gap * 2
      actionContentWidth = 44.0'f32 * 3 + labelWidth + switchWidth
      actionGroupWidth = actionContentWidth + gap * 3 + labelGap
      wrapActions =
        hasComparison and
        comparisonMinimumWidth + gap + actionGroupWidth > availableWidth
      comparisonWidth =
        if wrapActions:
          availableWidth
        else:
          max(availableWidth - actionGroupWidth - gap, 0)
      stackRevisions = hasComparison and comparisonMinimumWidth > comparisonWidth
      revisionWidth = min(
        145.0'f32,
        max(
          if stackRevisions:
            comparisonWidth - historyWidth - historyGap - separatorWidth - gap
          else:
            (
              comparisonWidth - historyWidth * 2 - historyGap * 2 - separatorWidth -
              gap * 2
            ) * 0.5'f32,
          0,
        ),
      )
      toRevisionY = if stackRevisions: 52.0'f32 else: 8.0'f32
      actionY =
        if stackRevisions:
          96.0'f32
        elif wrapActions:
          52.0'f32
        else:
          8.0'f32
      scale = min(max(availableWidth - gap * 3 - labelGap, 0) / actionContentWidth, 1)
      refreshWidth = 44.0'f32 * scale
      actionWidth = 44.0'f32 * scale
      autoRefreshLabelWidth = labelWidth * scale
      autoRefreshWidth = switchWidth * scale
      fromRevisionX = inset
      fromHistoryX = fromRevisionX + revisionWidth + historyGap
      separatorX = fromHistoryX + historyWidth + gap
      toRevisionX =
        if stackRevisions:
          inset
        else:
          separatorX + separatorWidth + gap
      toHistoryX = toRevisionX + revisionWidth + historyGap
      refreshX = bounds.size.width - inset - refreshWidth
      autoRefreshX = refreshX - gap - autoRefreshWidth
      autoRefreshLabelX = autoRefreshX - labelGap - autoRefreshLabelWidth
      collapseX = autoRefreshLabelX - gap - actionWidth
      expandX = collapseX - gap - actionWidth
    panel.refreshButton.setFrameFromLayout(
      nimkit.rect(refreshX, actionY, refreshWidth, 28)
    )
    if hasComparison:
      panel.fromRevisionButton.setFrameFromLayout(
        nimkit.rect(fromRevisionX, 8, revisionWidth, 28)
      )
      panel.toRevisionButton.setFrameFromLayout(
        nimkit.rect(toRevisionX, toRevisionY, revisionWidth, 28)
      )
      panel.fromHistoryButton.setFrameFromLayout(
        nimkit.rect(fromHistoryX, 8, historyWidth, 28)
      )
      panel.revisionSeparator.setFrameFromLayout(
        nimkit.rect(separatorX, 8, separatorWidth, 28)
      )
      panel.toHistoryButton.setFrameFromLayout(
        nimkit.rect(toHistoryX, toRevisionY, historyWidth, 28)
      )
    panel.expandButton.setFrameFromLayout(
      nimkit.rect(expandX, actionY, actionWidth, 28)
    )
    panel.collapseButton.setFrameFromLayout(
      nimkit.rect(collapseX, actionY, actionWidth, 28)
    )
    panel.autoRefreshLabel.setFrameFromLayout(
      nimkit.rect(autoRefreshLabelX, actionY, autoRefreshLabelWidth, 28)
    )
    panel.autoRefreshSwitch.setFrameFromLayout(
      nimkit.rect(autoRefreshX, actionY, autoRefreshWidth, 28)
    )
    let toolbarHeight = actionY + 36
    panel.scrollView.setFrameFromLayout(
      nimkit.rect(
        0, toolbarHeight, bounds.size.width, max(bounds.size.height - toolbarHeight, 0)
      )
    )
    panel.syncDisclosureButtons()

proc `markdownStyle=`*(panel: KosmoGitDiffPanel, style: nimkit.MarkdownStyle) =
  ## Apply the shared Markdown palette while keeping file controls compact.
  var diffStyle = style
  diffStyle.headingFontSizes[1] = style.bodyFontSize
  if panel.markdownView.markdownStyle() == diffStyle:
    return
  panel.markdownView.markdownStyle = diffStyle
  inc panel.styleGeneration
  for path, section in panel.sections:
    if not section.textView.isNil:
      panel.queueSection(path)
  panel.updateLoading()

proc matterGrammarSources*(panel: KosmoGitDiffPanel): seq[nimkit.MatterGrammarSource] =
  ## Return installed grammars used by the diff's background classifier.
  panel.xMatterGrammarSources

proc `matterGrammarSources=`*(
    panel: KosmoGitDiffPanel, sources: seq[nimkit.MatterGrammarSource]
) =
  ## Rehighlight materialized hunks when installed grammars change.
  if panel.xMatterGrammarSources != sources:
    panel.xMatterGrammarSources = sources
    panel.markdownView.matterGrammarSources = sources
    inc panel.styleGeneration
    for path, section in panel.sections:
      if not section.textView.isNil:
        panel.queueSection(path)

proc highlightBuildCount*(panel: KosmoGitDiffPanel): int =
  ## Number of uncached diff highlighting passes, for performance diagnostics.
  panel.xHighlightBuildCount

proc highlightQueuedBytes*(panel: KosmoGitDiffPanel): int64 =
  ## Source bytes retained by queued or active highlighting requests.
  panel.control[].highlightQueuedBytes.load(moAcquire)

proc highlightCachedBytes*(panel: KosmoGitDiffPanel): int64 =
  ## Source and span bytes retained by the highlighting worker cache.
  panel.control[].highlightCachedBytes.load(moAcquire)

proc highlightThreadId*(panel: KosmoGitDiffPanel): int =
  ## Thread that prepared the latest highlighted snapshot; zero before completion.
  panel.xHighlightThreadId

proc repositoryReadCount*(panel: KosmoGitDiffPanel): int =
  ## Number of repository snapshots requested, for refresh diagnostics.
  panel.xRepositoryReadCount

proc materializedViewCount*(panel: KosmoGitDiffPanel): int =
  ## Number of file controls currently attached to the document view.
  for section in panel.sections.values:
    if not section.disclosureButton.isNil:
      inc result
    if not section.textView.isNil:
      inc result

proc requestFilePatch*(panel: KosmoGitDiffPanel, index: int): bool =
  ## Explicitly request a repository file patch without expanding its row.
  if panel.isNil or panel.closed or index notin 0 ..< panel.snapshot.files.len:
    return
  if not panel.repositoryBacked:
    return
  let path = panel.snapshot.files[index].path
  panel.explicitPatchPaths.incl path
  panel.queueFilePatch(path, explicit = true, retry = true)
  result = true

proc textViewForFile*(panel: KosmoGitDiffPanel, index: int): nimkit.TextView =
  ## Return a requested file's text view, materializing and loading it as needed.
  if index in 0 ..< panel.snapshot.files.len:
    let path = panel.snapshot.files[index].path
    panel.forcedDisclosurePaths.clear()
    panel.forcedDisclosurePaths.incl path
    panel.forcedTextPaths.clear()
    panel.forcedTextPaths.incl path
    panel.explicitPatchPaths.incl path
    panel.ensureFileMaterialized(index, forceText = true)
    panel.syncDisclosureButtons()
    return panel.sections[path].textView

proc revealPendingSearch(panel: KosmoGitDiffPanel) =
  if not panel.searchRevealPending or panel.closed or not panel.search.searchVisible():
    return
  let match = panel.pendingSearchMatch
  if match.source notin 0 ..< panel.snapshot.files.len:
    panel.searchRevealPending = false
    return
  let path = panel.snapshot.files[match.source].path
  if not panel.sections.hasKey(path):
    return
  let section = panel.sections[path]
  if section.textView.isNil or not section.ready or section.pending or
      section.textView.layoutManager().isBackgroundLayoutPending():
    return
  panel.searchRevealPending = false
  panel.searchRevealPending = not revealTextMatch(
    section.textView, panel.scrollView, match.range, section.textView.frame().origin
  )

proc searchField*(panel: KosmoGitDiffPanel): nimkit.TextField =
  panel.search.bar.queryField()

proc searchVisible*(panel: KosmoGitDiffPanel): bool =
  panel.search.searchVisible()

proc searchMatchCount*(panel: KosmoGitDiffPanel): int =
  panel.search.searchMatchCount()

protocol KosmoGitDiffHintSurface of KosmoHintSurfaceProtocol:
  method showKosmoHintMode(panel: KosmoGitDiffPanel, args: KosmoHintModeArgs): bool =
    ## Present hint markers over the Git diff summary and every materialized
    ## file section, anchored to the panel's scrollable document. Terminal
    ## insertion is declined; only the focused terminal attaches the insert
    ## hook.
    if panel.isNil or panel.closed or panel.documentView.isNil or
        not args.kosmoHintActionSupported():
      return false
    let workingDirectory =
      if panel.repositoryRootPath.len > 0:
        panel.repositoryRootPath
      else:
        getCurrentDir()
    var hints: seq[KosmoHint]
    if not panel.markdownView.isNil:
      for hint in panel.markdownView.textView().collectTextViewHints(
        args.kind, workingDirectory
      ):
        hints.add hint.kosmoHintInView(
          panel.markdownView.textView(), panel.documentView
        )
    for file in panel.snapshot.files:
      if not panel.sections.hasKey(file.path):
        continue
      let section = panel.sections[file.path]
      if section.textView.isNil or not section.ready or section.pending:
        continue
      for hint in nimkit.TextView(section.textView).collectTextViewHints(
        args.kind, workingDirectory
      ):
        hints.add hint.kosmoHintInView(section.textView, panel.documentView)
    presentKosmoHints(panel.documentView, hints) do(hint: KosmoHint):
      discard runKosmoHintAction(hint, args.action, args.activation)

proc loadSearchPatches(panel: KosmoGitDiffPanel) =
  for file in panel.snapshot.files:
    if not file.requiresExplicitLoad and file.patchState == gdpsUnloaded:
      panel.queueFilePatch(file.path, explicit = false)

proc showSearch*(panel: KosmoGitDiffPanel): bool {.discardable.} =
  # Search ordinary lazy patches too, while retaining the viewer's size limits.
  if panel.isNil or panel.closed:
    return
  panel.loadSearchPatches()
  panel.search.showSearch()

protocol GitDiffReaderPresentation of KosmoReaderPresentationProtocol:
  method readerThemeTarget(panel: KosmoGitDiffPanel): Option[KosmoThemeTarget] =
    some(KosmoThemeTarget.GitDiff)

  method applyReaderStyle(panel: KosmoGitDiffPanel, style: nimkit.MarkdownStyle) =
    panel.markdownStyle = style

proc clearSearchSelections(panel: KosmoGitDiffPanel) =
  for section in panel.sections.values:
    if not section.textView.isNil:
      section.textView.selectedRange = nimkit.initTextRange(0, 0)

protocol GitDiffSearchHost of TextSearchHostProtocol:
  method textSearchSources(panel: KosmoGitDiffPanel): seq[string] =
    for file in panel.snapshot.files:
      result.add file.patch.replace("\r\n", "\n")

  method revealTextSearchMatch(panel: KosmoGitDiffPanel, match: KosmoViewerMatch) =
    if match.source notin 0 ..< panel.snapshot.files.len:
      return
    panel.clearSearchSelections()
    panel.pendingSearchMatch = match
    panel.searchRevealPending = true
    if panel.isFileCollapsed(match.source):
      panel.toggleFile(match.source)
    discard panel.textViewForFile(match.source)
    panel.revealPendingSearch()

  method clearTextSearchMatch(panel: KosmoGitDiffPanel) =
    panel.searchRevealPending = false
    panel.clearSearchSelections()

proc newKosmoGitDiffPanel(
    rootPath: string,
    markdownStyle: nimkit.MarkdownStyle,
    refreshesRepository: bool,
    scopePath = "",
    patchLimits = initGitDiffPatchLimits(),
    grammarSources = none(seq[nimkit.MatterGrammarSource]),
): KosmoGitDiffPanel =
  ## Construct a syntax-highlighted hunk reader with ordinary files expanded.
  startLocalThreadDefault()
  result = KosmoGitDiffPanel(
    markdownView: nimkit.newMarkdownView(),
    refreshButton: newViewerRefreshButton("Refresh Git diff"),
    fromRevisionButton:
      nimkit.newPopupMenuButton("HEAD", nimkit.newMenu("From Revision")),
    toRevisionButton: nimkit.newPopupMenuButton("HEAD", nimkit.newMenu("To Revision")),
    fromHistoryButton: nimkit.newPopupMenuButton("-", nimkit.newMenu("From History")),
    toHistoryButton: nimkit.newPopupMenuButton(
      GitDiffWorkingTreeSymbol, nimkit.newMenu("To Revision State")
    ),
    revisionSeparator: nimkit.newLabel("…"),
    expandButton: nimkit.newButton("+"),
    collapseButton: nimkit.newButton("-"),
    autoRefreshLabel: nimkit.newLabel("Auto-refresh"),
    autoRefreshSwitch: nimkit.newSwitchButton(),
    snapshot: GitDiffSnapshot(rootPath: rootPath, scopePath: scopePath),
    refreshDebounce: GitDiffRefreshDebounceInterval,
    repositoryRootPath: if refreshesRepository: rootPath else: "",
    repositoryScopePath: if refreshesRepository: scopePath else: "",
    disclosureButtons: initTable[string, GitDiffDisclosureButton](),
    snapshotFileIndexes: initTable[string, int](),
    forcedDisclosurePaths: initHashSet[string](),
    forcedTextPaths: initHashSet[string](),
    explicitPatchPaths: initHashSet[string](),
    manuallyExpanded: initHashSet[string](),
    manuallyCollapsed: initHashSet[string](),
    patchLimits:
      initGitDiffPatchLimits(patchLimits.perFileBytes, patchLimits.totalBytes),
    pool: newSigilThreadPool(workers = 1),
    control: newGitDiffControl(),
  )
  result.repositoryBacked = refreshesRepository
  result.comparisonButton = result.toRevisionButton
  if grammarSources.isSome:
    result.matterGrammarSources = grammarSources.get()
  else:
    result.matterGrammarSources = installedVscodeGrammars().viewerGrammarSources()
  result.initViewFields()
  discard result.withProtocol(GitDiffReaderPresentation)
  discard result.withProtocol(KosmoGitDiffHintSurface)
  discard result.withProtocol(GitDiffToolbarFocus)
  discard result.withProtocol(GitDiffSearchHost)
  var weakPanel: BackRef[KosmoGitDiffPanel]
  weakPanel.target = result
  let document = GitDiffDocumentView(panel: weakPanel)
  document.initViewFields()
  discard document.withProtocol(GitDiffDocumentDrawing)
  result.documentView = document
  result.scrollView = nimkit.newScrollView(documentView = document)
  result.scrollView.controlScrollMultiplier = KosmoControlScrollMultiplier
  result.scrollView.hasVerticalScroller = true
  result.scrollView.hasHorizontalScroller = true
  result.scrollView.clipView().connect(
    nimkit.geometryDidChange, result, diffScrollGeometryChanged
  )
  document.addSubview(result.markdownView)
  let summaryScroll = result.markdownView.scrollView()
  summaryScroll.hasVerticalScroller = false
  summaryScroll.hasHorizontalScroller = false
  let forwardSummaryScroll: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    invocation.setResult(true)
  discard summaryScroll.replaceMethod(
    nimkitSelectors.wantsForwardedScrollEvents(), forwardSummaryScroll
  )
  result.clipsToBounds = true
  discard result.withProtocol(GitDiffLayout)
  discard result.withProtocol(GitDiffKeyEquivalents)
  result.markdownStyle = markdownStyle
  result.markdownView.toolTip = rootPath
  result.fromHistoryButton.accessibilityLabel = "Git diff from history"
  result.toHistoryButton.accessibilityLabel = "Git diff to revision or working tree"
  result.revisionSeparator.identifier = "kosmo.gitDiff.revisionSeparator"
  result.revisionSeparator.alignment = nimkit.taCenter
  result.expandButton.addStyleClass(nimkit.ToolbarButtonStyleClass)
  result.collapseButton.addStyleClass(nimkit.ToolbarButtonStyleClass)
  result.expandButton.accessibilityLabel = "Expand all files"
  result.expandButton.toolTip = "Expand all files"
  result.collapseButton.accessibilityLabel = "Collapse all files"
  result.collapseButton.toolTip = "Collapse all files"
  result.autoRefreshSwitch.accessibilityLabel = "Automatically refresh Git diff"
  result.autoRefreshSwitch.toolTip = GitDiffRepositoryAutoRefreshToolTip
  result.autoRefreshSwitch.accessibilityIdentifier = "kosmo.gitDiff.autoRefresh"
  result.search = newKosmoViewerSearch(result, "Git diff")

  let keyEquivalentMethod: nimkit.DynamicMethod = proc(
      self: nimkit.DynamicAgent, invocation: var nimkit.Invocation
  ) =
    let
      event = invocation.argsAs(nimkit.KeyEvent)
      markdownView = nimkit.MarkdownView(self)
    if event.key == nimkit.keyTab and event.modifiers == {} and not weakPanel.isNil and
        weakPanel{}.focusFirstDisclosure():
      invocation.setResult(true)
    elif event.key == nimkit.keyTab and event.modifiers == {nimkit.kmShift} and
        markdownView.window() of nimkit.Window:
      invocation.setResult(
        nimkit.Window(markdownView.window()).selectKeyViewPrecedingView(markdownView)
      )
    else:
      invocation.setResult(not weakPanel.isNil and weakPanel{}.handleReaderKeys(event))
  discard result.markdownView.replaceMethod(
    nimkitSelectors.performKeyEquivalent(), keyEquivalentMethod
  )
  result.markdownView.textView().layoutManager().connect(
    nimkit.layoutDidComplete, result, layoutDisclosureButtons
  )
  result.markdownView.connect(
    nimkit.markdownDidFinishParsing, result, markdownParsingFinished
  )
  for view in [
    nimkit.View(result.fromRevisionButton), result.fromHistoryButton,
    result.revisionSeparator, result.toRevisionButton, result.toHistoryButton,
    result.expandButton, result.collapseButton, result.autoRefreshLabel,
    result.autoRefreshSwitch, result.refreshButton, result.scrollView,
  ]:
    result.addSubview(view)
  result.search.bar.removeFromSuperview()
  result.addSubview(result.search.bar)
  result.focusable = true
  result.syncComparisonControls()
  let refreshAction = nimkit.actionSelector(sig"kosmo.refreshGitDiff")
  result.refreshButton.action = refreshAction
  result.refreshButton.target = nimkit.newActionTarget(refreshAction, result) do(
    panel: KosmoGitDiffPanel, sender: nimkit.DynamicAgent
  ):
    panel.refresh()
  let autoRefreshAction = nimkit.actionSelector(sig"kosmo.toggleGitDiffAutoRefresh")
  result.autoRefreshSwitch.action = autoRefreshAction
  result.autoRefreshSwitch.target = nimkit.newActionTarget(autoRefreshAction, result) do(
    panel: KosmoGitDiffPanel, sender: nimkit.DynamicAgent
  ):
    if not panel.autoRefreshSwitch.on:
      panel.refreshPending = false
  let expandAction = nimkit.actionSelector(sig"kosmo.expandGitDiff")
  result.expandButton.action = expandAction
  result.expandButton.target = nimkit.newActionTarget(expandAction, result) do(
    panel: KosmoGitDiffPanel, sender: nimkit.DynamicAgent
  ):
    panel.expandAllFiles()
  let collapseAction = nimkit.actionSelector(sig"kosmo.collapseGitDiff")
  result.collapseButton.action = collapseAction
  result.collapseButton.target = nimkit.newActionTarget(collapseAction, result) do(
    panel: KosmoGitDiffPanel, sender: nimkit.DynamicAgent
  ):
    panel.forcedDisclosurePaths.clear()
    panel.forcedTextPaths.clear()
    for index, file in panel.snapshot.files:
      panel.collapsed.incl file.path
      panel.manuallyExpanded.excl file.path
      panel.manuallyCollapsed.incl file.path
      let owner = panel.window()
      if owner of nimkit.Window and not panel.sections[file.path].textView.isNil and
          nimkit.Window(owner).firstResponder == panel.sections[file.path].textView:
        panel.forcedDisclosurePaths.clear()
        panel.forcedDisclosurePaths.incl file.path
        panel.ensureFileMaterialized(index)
        discard nimkit.Window(owner).makeFirstResponder(
            panel.sections[file.path].disclosureButton
          )
    panel.scheduleSectionLayout()
  result.pool.start()
  var worker = GitDiffWorker()
  result.worker = worker.moveToThread(result.pool)
  connectThreaded(result.worker, executeDiff, result.worker, executeDiff)
  connectThreaded(result.worker, executeDiffCommand, result.worker, executeDiffCommand)
  connectThreaded(result.worker, executeFileDiff, result.worker, executeFileDiff)
  connectThreaded(
    result.worker, diffFinished, result, KosmoGitDiffPanel.repositoryDiffFinished()
  )
  connectThreaded(
    result.worker,
    fileDiffFinished,
    result,
    KosmoGitDiffPanel.repositoryFileDiffFinished(),
  )
  var highlighter = GitDiffHighlightWorker(
    cacheReservation: newGitDiffByteReservation(result.control, gdrCached)
  )
  result.highlightWorker = highlighter.moveToThread(backgroundWorkerPool())
  connectThreaded(
    result.highlightWorker, highlightDiff, result.highlightWorker, highlightDiff
  )
  connectThreaded(
    result.highlightWorker,
    highlightingFinished,
    result,
    KosmoGitDiffPanel.applyHighlighting(),
  )
  if refreshesRepository:
    result.refresh()
  else:
    result.renderDiff()

proc newKosmoGitDiffPanel*(
    rootPath: string,
    markdownStyle = nimkit.initMarkdownStyle(),
    scopePath = "",
    patchLimits = initGitDiffPatchLimits(),
): KosmoGitDiffPanel =
  ## Construct a repository-backed Git Diff view.
  newKosmoGitDiffPanel(
    rootPath,
    markdownStyle,
    refreshesRepository = true,
    scopePath = scopePath,
    patchLimits = patchLimits,
  )

proc newKosmoGitDiffPanel*(
    snapshot: GitDiffSnapshot,
    markdownStyle = nimkit.initMarkdownStyle(),
    grammarSources = none(seq[nimkit.MatterGrammarSource]),
): KosmoGitDiffPanel =
  ## Construct a Git Diff view from a static snapshot such as piped input.
  result = newKosmoGitDiffPanel(
    snapshot.rootPath,
    markdownStyle,
    refreshesRepository = false,
    grammarSources = grammarSources,
  )
  result.displayDiff(snapshot)

var gitDiffWorkerLifetime {.used.}: BackgroundWorkerLifetime
