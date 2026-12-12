import
  std/[monotimes, options, os, osproc, strutils, tempfiles, times, unicode, unittest]
import figdraw
import sigils/[core, threads]
import merenda/nimkit
import merenda/kosmo/kosmo
import merenda/services/filesystem/workspacefiles
from merenda/foundation/mainthreadwork import drainMainThreadWork

proc git(root: string, args: varargs[string]) =
  var arguments = @["-c", "commit.gpgsign=false", "-C", root]
  arguments.add args
  let process = startProcess("git", args = arguments, options = {poUsePath})
  defer:
    process.close()
  doAssert process.waitForExit() == 0

proc initRepository(root: string) =
  git(root, "init", "-q")
  git(root, "config", "core.autocrlf", "false")
  git(root, "config", "user.name", "Kosmo Diff Test")
  git(root, "config", "user.email", "kosmo-test@example.invalid")

proc firstResponderIs(window: Window, expected: Responder): bool =
  window.firstResponder == expected

proc showEditorRepositoryDiff(
    frontend: KosmoApplication, path: string
): KosmoGitDiffPanel =
  frontend.application.activateWindow(frontend.window)
  require frontend.window.makeFirstResponder(frontend.editorView)
  require frontend.openPath(path)
  require frontend.window.makeFirstResponder(frontend.editorView)
  require frontend.window.dispatchKeyDown(
    KeyEvent(
      key: keyD, keyCode: keyD.ord, modifiers: shortcutModifiers() + {nimkit.kmShift}
    )
  )
  result = frontend.gitDiffPanel
  require not result.isNil
  require result.waitForDiff()

proc detachDiffViewer(
    frontend: KosmoApplication, panel: KosmoGitDiffPanel, offset: float32
): Window =
  frontend.contentView.layoutSubtreeIfNeeded()
  let
    tabs = frontend.documentTabs
    index = tabs.find(gitDiffTabIdentifier(panel.snapshot.rootPath))
  require index >= 0
  let
    bounds = tabs.tabRect(index)
    start = tabs.pointToWindow(initPoint(bounds.minX + 30, bounds.minY + 12))
    stop = initPoint(
      frontend.window.frame().size.width + 180 + offset,
      frontend.window.frame().size.height + 180,
    )
    previous = frontend.detachedEditorWindows().len
  require frontend.window.mouseDownAt(start)
  require frontend.window.mouseDraggedAt(stop)
  require frontend.window.mouseUpAt(stop)
  require frontend.detachedEditorWindows().len == previous + 1
  frontend.detachedEditorWindows()[^1]

proc renderedControlText(view: View): string =
  for node in buildRenders(view)[DefaultDrawLevel].nodes:
    if node.kind == nkText:
      for index in 0 ..< node.textLayout.glyphCount():
        result.add node.textLayout.displayRune(index)

proc visibleLoadedDiffTextViewCount(panel: KosmoGitDiffPanel): int =
  for child in panel.documentView.subviews():
    if child of TextView and not child.visibleRect().isEmpty and
        TextView(child).textStorage().len > 100:
      inc result

suite "Kosmo Git diff":
  test "PR comparisons fetch base and PR head without changing the working branch":
    let root = createTempDir("kosmo-pr-diff-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "sample.txt", "base\n")
    git(root, "add", "sample.txt")
    git(root, "commit", "-qm", "Base")
    git(root, "branch", "-M", "main")
    git(root, "checkout", "-qb", "feature")
    writeFile(root / "sample.txt", "PR head\n")
    git(root, "commit", "-qam", "PR change")
    git(root, "update-ref", "refs/pull/8/head", "HEAD")
    git(root, "checkout", "-q", "main")
    writeFile(root / "dirty.txt", "keep my work\n")
    let comparison = GitDiffComparison(
      kind: gdckRevisionRange,
      fromRevision: "refs/kosmo/pull/8/base",
      toRevision: "refs/kosmo/pull/8/head",
      pullRequestRepository: root,
      pullRequestBaseBranch: "main",
      pullRequestHeadBranch: "feature",
      pullRequestNumber: 8,
    )
    let snapshot = readGitDiff(root, comparison = comparison)
    check snapshot.errorMessage == ""
    check snapshot.branch == "main"
    require snapshot.files.len == 1
    check snapshot.files[0].path == "sample.txt"
    check readFile(root / "sample.txt") == "base\n"
    check readFile(root / "dirty.txt") == "keep my work\n"
    git(
      root,
      "config",
      "url." & root & ".insteadOf",
      "https://github.com/owner/project.git",
    )
    let frontend =
      newKosmoApplication(newApplication("PR diff link"), monitorsGitStatus = false)
    defer:
      frontend.close()
    require frontend.showPullRequestDiff(
      root,
      GitHubItem(
        kind: ghikPullRequest,
        number: 8,
        url: "https://github.com/owner/project/pull/8",
        baseBranch: "main",
        headBranch: "feature",
      ),
    )
    require frontend.gitDiffPanel.waitForDiff(timeoutMilliseconds = 60_000)
    check frontend.gitDiffPanel.snapshot.errorMessage == ""
    check frontend.gitDiffPanel.snapshot.comparison.fromRevision ==
      comparison.fromRevision
    check frontend.gitDiffPanel.snapshot.comparison.toRevision == comparison.toRevision
    check frontend.gitDiffPanel.fromRevisionButton.title == "main"
    check frontend.gitDiffPanel.toRevisionButton.title == "feature"
    let checkedOut = frontend.gitDiffPanel.snapshot.branch
    require checkedOut.len > 0
    check frontend.gitDiffPanel.toRevisionButton.toolTip ==
      "Select the ending Git revision\nSelected: feature\nChecked out: " & checkedOut
    git(root, "update-ref", "-d", "refs/pull/8/head")
    let missing = readGitDiff(root, comparison = comparison)
    check "Could not fetch pull request diff" in missing.errorMessage
    check missing.files.len == 0

  test "Punch toolbar actions render their symbols in compact button frames":
    let panel = newKosmoGitDiffPanel(parseGitDiff(""))
    defer:
      panel.close()
    panel.appearance = initAppearance(initPunchTheme())
    require panel.waitForDiff()
    for width in [1000.0'f32, 500.0'f32, 300.0'f32]:
      panel.frame = rect(0, 0, width, 600)
      panel.layoutSubtreeIfNeeded()
      for highlighted in [false, true]:
        for button in [panel.expandButton, panel.collapseButton]:
          button.highlighted = highlighted
          check button.title in button.renderedControlText()
        panel.refreshButton.highlighted = highlighted
        for enabled in [false, true]:
          panel.refreshButton.enabled = enabled
          var icons: int
          for node in buildRenders(panel.refreshButton)[DefaultDrawLevel].nodes:
            if node.kind == nkMtsdfImage:
              inc icons
              check node.screenBox.w > 0
              check node.screenBox.h > 0
            check node.kind != nkText
          check icons > 0

  test "revision controls follow the panel between static and repository diffs":
    let root = createTempDir("kosmo-diff-revision-controls-", "")
    defer:
      removeDir(root)
    initRepository(root)
    let snapshot = parseGitDiff("", root)
    let panel = newKosmoGitDiffPanel(snapshot)
    defer:
      panel.close()
    let separator = panel.viewWithIdentifier("kosmo.gitDiff.revisionSeparator")
    require not separator.isNil
    let controls = [
      View(panel.fromRevisionButton), panel.toRevisionButton, panel.fromHistoryButton,
      panel.toHistoryButton, separator,
    ]
    for control in controls:
      check control.hidden
    panel.displayRepositoryDiff(root)
    require panel.waitForDiff()
    for control in controls:
      check not control.hidden
    panel.displayDiff(snapshot)
    for control in controls:
      check control.hidden

  test "panel key equivalents use the responder selector despite procedure overloads":
    let panel = newKosmoGitDiffPanel(parseGitDiff(""))
    defer:
      panel.close()
    var handlerCalls: int
    panel.keyEquivalentHandler = proc(event: KeyEvent): bool =
      inc handlerCalls
      event.key == keyF2
    check panel.performKeyEquivalentInChain(KeyEvent(key: keyF2))
    check handlerCalls == 1
    check not panel.performKeyEquivalentInChain(KeyEvent(key: keyF3))
    check handlerCalls == 2

  test "diff commands rerun on refresh and poll while auto-refresh is on":
    let root = createTempDir("kosmo-diff-command-", "")
    defer:
      removeDir(root)
    proc writePatch(count: int) =
      var patch: string
      for index in 0 ..< count:
        let path = "file" & $index & ".nim"
        patch.add "diff --git a/" & path & " b/" & path & "\n" &
          "@@ -1 +1 @@\n-let value = 0\n+let value = " & $index & "\n"
      writeFile(root / "changes.patch", patch)

    writePatch(1)
    let panel = newKosmoGitDiffPanel(parseGitDiff("", root))
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    const patchCommand =
      when defined(windows): "type changes.patch" else: "cat changes.patch"
    panel.displayCommandDiff(patchCommand, root)
    require panel.waitForDiff()
    check panel.diffCommand == patchCommand
    check panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path.endsWith("file0.nim")
    check panel.refreshButton.enabled
    check panel.autoRefreshSwitch.enabled
    check not panel.autoRefreshSwitch.on

    writePatch(2)
    check not panel.pollRepositoryRefresh()
    panel.refresh()
    require panel.waitForDiff()
    check panel.snapshot.files.len == 2

    writePatch(3)
    panel.autoRefreshSwitch.on = true
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while panel.snapshot.files.len != 3 and getMonoTime() < deadline:
      discard panel.pollRepositoryRefresh()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      sleep(5)
    check panel.snapshot.files.len == 3
    panel.autoRefreshSwitch.on = false

    const failingCommand =
      when defined(windows): "echo broken>&2 & exit /b 3" else: "echo broken >&2; exit 3"
    panel.displayCommandDiff(failingCommand, root)
    require panel.waitForDiff()
    check panel.snapshot.files.len == 0
    check "exited with status 3: broken" in panel.snapshot.errorMessage

    panel.displayDiff(parseGitDiff("", root))
    check panel.diffCommand.len == 0
    check not panel.autoRefreshSwitch.enabled

  test "piped Git output becomes static per-file diff sections":
    let snapshot = parseGitDiff(
      "diff --git a/src/main.nim b/src/main.nim\n" & "index 1234567..abcdef0 100644\n" &
        "--- a/src/main.nim\n+++ b/src/main.nim\n" &
        "@@ -1,2 +1,2 @@\n-let value = 1\n+let value = 2\n unchanged\n" &
        "diff --git a/assets/logo.bin b/assets/logo.bin\n" &
        "Binary files a/assets/logo.bin and b/assets/logo.bin differ\n",
      getCurrentDir(),
    )
    check snapshot.source == gdsStandardInput
    check snapshot.rootPath == getCurrentDir()
    check snapshot.errorMessage.len == 0
    require snapshot.files.len == 2
    check snapshot.files[0].path == "src/main.nim"
    check snapshot.files[0].additions == 1
    check snapshot.files[0].deletions == 1
    check snapshot.files[1].path == "assets/logo.bin"
    check snapshot.files[1].binary

    let malformed = parseGitDiff("not a diff\n", getCurrentDir())
    check malformed.files.len == 0
    check malformed.errorMessage == "Standard input is not a unified Git diff."

  test "piped diffs open by default except large files":
    let snapshot = parseGitDiff(
      "diff --git a/small.txt b/small.txt\n" & "@@ -0,0 +1 @@\n+small\n" &
        "diff --git a/many.txt b/many.txt\n" & "@@ -0,0 +1,401 @@\n" &
        "+line\n".repeat(401) & "diff --git a/wide.txt b/wide.txt\n" & "@@ -0,0 +1 @@\n+" &
        "x".repeat(GitDiffAutoExpandByteLimit) & "\n"
    )
    let panel = newKosmoGitDiffPanel(snapshot)
    defer:
      panel.close()
    require panel.snapshot.files.len == 3
    check not panel.isFileCollapsed(0)
    check panel.isFileCollapsed(1)
    check panel.isFileCollapsed(2)
    panel.toggleFile(1)
    check not panel.isFileCollapsed(1)

  test "repository diffs collapse large line and byte changes":
    let root = createTempDir("kosmo-diff-auto-expand-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "small.txt", "old\n")
    writeFile(root / "many.txt", "old\n".repeat(201))
    writeFile(root / "wide.txt", "a".repeat(10_300) & "\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(root / "small.txt", "new\n")
    writeFile(root / "many.txt", "new\n".repeat(201))
    writeFile(root / "wide.txt", "b".repeat(10_300) & "\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 800, 600)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    var smallIndex = -1
    var manyIndex = -1
    var wideIndex = -1
    for index, file in panel.snapshot.files:
      case file.path
      of "small.txt":
        smallIndex = index
      of "many.txt":
        manyIndex = index
      of "wide.txt":
        wideIndex = index
      else:
        discard
    require smallIndex >= 0
    require manyIndex >= 0
    require wideIndex >= 0
    check not panel.isFileCollapsed(smallIndex)
    check panel.isFileCollapsed(manyIndex)
    check panel.isFileCollapsed(wideIndex)
    panel.refresh()
    require panel.waitForDiff()
    check panel.isFileCollapsed(wideIndex)
    check panel.snapshot.files[wideIndex].large
    panel.toggleFile(wideIndex)
    require panel.waitForDiff()
    check panel.snapshot.files[wideIndex].patchState == gdpsLoaded
    check "+" & "b".repeat(10_300) in panel.snapshot.files[wideIndex].patch

  test "summary and diff text share NimKit arrow scrolling":
    let
      snapshot = parseGitDiff(
        "diff --git a/source.nim b/source.nim\n@@ -0,0 +1,80 @@\n" &
          "+let value = 1\n".repeat(80)
      )
      panel = newKosmoGitDiffPanel(snapshot)
      window = newWindow("Git diff arrow scrolling", frame = rect(0, 0, 700, 280))
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    require panel.scrollView.maximumContentOffset().y > 64
    let code = panel.textViewForFile(0)
    require not code.isNil
    for target in [panel.markdownView.textView(), code]:
      panel.scrollView.scrollTo(initPoint(0, 0))
      target.selectedRange = initTextRange(0, 0)
      require window.makeFirstResponder(target)
      require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
      check window.animationScheduler().tick(140.ms) == 1
      check panel.scrollView.contentOffset().y == 64
      check panel.markdownView.scrollView().contentOffset().y == 0
      check target.selectedRange() == initTextRange(0, 0)
      require window.dispatchKeyDown(KeyEvent(key: keyArrowUp))
      check window.animationScheduler().tick(140.ms) == 1
      check panel.scrollView.contentOffset().y == 0

  test "summary and expanded files share wheel scrolling":
    let root = createTempDir("kosmo-diff-scroll-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "one.nim", "let value = 1\n".repeat(100))
    writeFile(root / "two.nim", "let other = 2\n")
    let window = newWindow("Git Diff Scrolling", frame = rect(0, 0, 700, 280))
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
      window.close()
    panel.frame = rect(0, 0, 700, 280)
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    require panel.snapshot.errorMessage == ""
    require panel.snapshot.files.len == 2
    panel.layoutSubtreeIfNeeded()
    check not panel.markdownView.scrollView().hasVerticalScroller()
    check panel.markdownView.scrollView().maximumContentOffset().y == 0
    require panel.scrollView.maximumContentOffset().y > 0
    require window.scrollWheelAt(initPoint(100, 150), deltaY = -0.25)
    let normalDistance = panel.scrollView.contentOffset().y
    require normalDistance > 0
    panel.scrollView.contentOffset = initPoint(0, 0)
    require window.scrollWheelAt(
      initPoint(100, 150), deltaY = -0.25, modifiers = {nimkit.kmControl}
    )
    check abs(panel.scrollView.contentOffset().y - normalDistance * 3) < 0.01
    panel.scrollView.contentOffset = initPoint(0, 0)
    require window.scrollWheelAt(initPoint(100, 150), deltaY = -3)
    check panel.scrollView.contentOffset().y > 0
    check panel.markdownView.scrollView().contentOffset().y == 0
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    let code = panel.textViewForFile(0)
    panel.scrollView.contentOffset = initPoint(0, code.frame().origin.y)
    let before = panel.scrollView.contentOffset().y
    require window.scrollWheelAt(initPoint(100, 150), deltaY = -3)
    check panel.scrollView.contentOffset().y > before
    let after = panel.scrollView.contentOffset().y
    require window.scrollWheelAt(initPoint(100, 150), deltaY = 2)
    check panel.scrollView.contentOffset().y < after
    let momentumStart = panel.scrollView.contentOffset().y
    require window.dispatchScrollWheel(
      ScrollEvent(location: initPoint(100, 150), deltaY: -2, momentumPhase: sepBegan)
    )
    require window.dispatchScrollWheel(
      ScrollEvent(location: initPoint(100, 150), deltaY: -2, momentumPhase: sepChanged)
    )
    discard window.dispatchScrollWheel(
      ScrollEvent(location: initPoint(100, 150), momentumPhase: sepEnded)
    )
    check panel.scrollView.contentOffset().y > momentumStart
    panel.scrollView.contentOffset = initPoint(0, 0)
    require window.scrollWheelAt(initPoint(100, 150), deltaY = -3)
    check panel.scrollView.contentOffset().y > 0
    check panel.markdownView.scrollView().contentOffset().y == 0

  test "repository diffs load patches lazily and retain opened views":
    let root = createTempDir("kosmo-diff-lazy-views-", "")
    defer:
      removeDir(root)
    initRepository(root)
    for index in 0 ..< 80:
      writeFile(root / ("file" & $index & ".txt"), "value " & $index & "\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    require panel.snapshot.files.len == 80
    var loadedCount: int
    for index, file in panel.snapshot.files:
      check not panel.isFileCollapsed(index)
      if file.patchState == gdpsLoaded:
        inc loadedCount
    check loadedCount > 0
    check loadedCount < panel.snapshot.files.len
    check panel.materializedViewCount() < panel.snapshot.files.len
    panel.toggleFile(0)
    require panel.waitForDiff()
    check panel.isFileCollapsed(0)
    panel.toggleFile(0)
    require panel.waitForDiff()
    check panel.snapshot.files[0].patchState == gdpsLoaded
    check panel.snapshot.files[0].patch.len > 0
    let
      firstView = panel.textViewForFile(0)
      firstStorage = firstView.textStorage()
    discard panel.textViewForFile(1)
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    panel.scrollView.contentOffset = panel.scrollView.maximumContentOffset()
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    check firstView.superview() == panel.documentView
    check firstView.textStorage() == firstStorage

  test "Git diff metadata caps file rows":
    let root = createTempDir("kosmo-diff-file-limit-", "")
    defer:
      removeDir(root)
    initRepository(root)
    for index in 0 ..< 5:
      writeFile(root / ("file" & $index & ".txt"), "value\n")

    let snapshot = readGitDiff(root, fileLimit = 3)
    check snapshot.errorMessage == ""
    check snapshot.files.len == 3
    check snapshot.fileLimitReached
    for file in snapshot.files:
      check file.patchState == gdpsUnloaded
      check file.patch.len == 0

    let panel = newKosmoGitDiffPanel(snapshot)
    defer:
      panel.close()
    check "Only the first listed files are shown." in panel.markdownView.markdown()

  test "expanding all files materializes every requested diff":
    let root = createTempDir("kosmo-diff-expand-limit-", "")
    defer:
      removeDir(root)
    initRepository(root)
    for index in 0 ..< 80:
      writeFile(root / ("normal-" & $index & ".txt"), "value " & $index & "\n")
    createDir(root / "nifcache")
    writeFile(root / "nifcache" / "generated.nim.c", "generated output\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    require panel.snapshot.files.len == 81

    require panel.expandButton.sendAction()
    require panel.waitForDiff(timeoutMilliseconds = 30000)
    panel.layoutSubtreeIfNeeded()
    check panel.materializedViewCount() == panel.snapshot.files.len * 2
    var foundGenerated = false
    for file in panel.snapshot.files:
      if file.path == "nifcache/generated.nim.c":
        foundGenerated = true
        check file.patchState == gdpsLoaded
        check "+generated output" in file.patch
    check foundGenerated

  test "scrolling opened diffs retains their views and selection":
    let root = createTempDir("kosmo-diff-scroll-lazy-", "")
    defer:
      removeDir(root)
    initRepository(root)
    for index in 0 ..< 48:
      writeFile(root / ("file" & $index & ".txt"), "old line\n".repeat(90))
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    for index in 0 ..< 48:
      writeFile(
        root / ("file" & $index & ".txt"), ("new line " & $index & "\n").repeat(90)
      )

    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 700, 500)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    require panel.expandButton.sendAction()
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    discard panel.buildRenders()
    let
      firstTextView = panel.textViewForFile(0)
      firstStorage = firstTextView.textStorage()
    firstTextView.selectedRange = initTextRange(2, 5)
    discard panel.textViewForFile(panel.snapshot.files.high)
    require panel.waitForDiff()
    let initialHighlightCount = panel.highlightBuildCount()

    panel.scrollView.contentOffset = panel.scrollView.maximumContentOffset()
    var visibleCount: int
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      panel.layoutSubtreeIfNeeded()
      discard panel.buildRenders()
      visibleCount = panel.visibleLoadedDiffTextViewCount()
      if visibleCount > 0:
        break
      sleep(1)
    require visibleCount > 0
    require panel.waitForDiff()
    check firstTextView.superview() == panel.documentView
    check firstTextView.textStorage() == firstStorage
    check firstTextView.selectedRange == initTextRange(2, 5)

    panel.scrollView.contentOffset = initPoint(0, 0)
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    check panel.textViewForFile(0) == firstTextView
    check panel.highlightBuildCount() == initialHighlightCount
    check not panel.isFileCollapsed(0)
    check firstTextView.frame().size.height > 24.0'f32

  test "opened diff views exceed the former cap and detach only on collapse":
    const fileCount = 140
    var patch: string
    for index in 0 ..< fileCount:
      let path = "file" & $index & ".nim"
      patch.add "diff --git a/" & path & " b/" & path & "\n" &
        "@@ -1 +1 @@\n-let value = 0\n+let value = " & $index & "\n"
    let panel = newKosmoGitDiffPanel(parseGitDiff(patch))
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    var views: seq[TextView]
    for index in 0 ..< fileCount:
      views.add panel.textViewForFile(index)
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    check panel.materializedViewCount() == fileCount * 2
    for view in views:
      check view.superview() == panel.documentView
    let
      firstStorage = views[0].textStorage()
      initialHighlightCount = panel.highlightBuildCount()
    views[0].selectedRange = initTextRange(2, 5)

    for fraction in [1.0'f32, 0.0'f32, 0.5'f32]:
      panel.scrollView.contentOffset =
        initPoint(0.0'f32, panel.scrollView.maximumContentOffset().y * fraction)
      require panel.waitForDiff()
      check panel.materializedViewCount() == fileCount * 2
      check views[0].superview() == panel.documentView
      check views[0].textStorage() == firstStorage
      check views[0].selectedRange == initTextRange(2, 5)
      check panel.highlightBuildCount() == initialHighlightCount

    panel.toggleFile(0)
    require panel.waitForDiff()
    check panel.isFileCollapsed(0)
    check views[0].superview().isNil
    check views[^1].superview() == panel.documentView
    panel.toggleFile(0)
    require panel.waitForDiff()
    check "+let value = 0" in panel.textViewForFile(0).textStorage().stringValue()

    require panel.collapseButton.sendAction()
    require panel.waitForDiff()
    for index, view in views:
      check panel.isFileCollapsed(index)
      check view.superview().isNil

  test "scrolling opened sections skips layout and unchanged header invalidation":
    const fileCount = 140
    var patch: string
    for index in 0 ..< fileCount:
      let path = "file" & $index & ".txt"
      patch.add "diff --git a/" & path & " b/" & path & "\n@@ -1 +1 @@\n-old\n+new\n"
    let panel = newKosmoGitDiffPanel(parseGitDiff(patch))
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    require panel.expandButton.sendAction()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    let readyDeadline = getMonoTime() + initDuration(seconds = 60)
    while getMonoTime() < readyDeadline:
      discard panel.buildRenderScene()
      require panel.waitForDiff(timeoutMilliseconds = 60_000)
      if not panel.needsLayout() and not panel.needsDisplay():
        break
    require not panel.needsLayout()
    require not panel.needsDisplay()
    require panel.materializedViewCount() == fileCount * 2
    var headers: seq[tuple[view: View, revision: uint64, frame: Rect]]
    for child in panel.documentView.subviews():
      if child of Button:
        headers.add (child, child.xDisplayRevision, child.frame())
    require headers.len == fileCount * 2
    let
      documentRevision = panel.documentView.xDisplayRevision
      documentFrame = panel.documentView.frame()
      maxOffset = panel.scrollView.maximumContentOffset().y
    require maxOffset > 1
    for offset in [0.25'f32, 0.5'f32, maxOffset, maxOffset / 2, 0.0'f32]:
      panel.scrollView.contentOffset = initPoint(0, offset)
      require panel.waitForDiff(timeoutMilliseconds = 60_000)
      check panel.documentView.xDisplayRevision == documentRevision
      check panel.documentView.frame() == documentFrame
      check panel.materializedViewCount() == fileCount * 2
      for header in headers:
        check header.view.xDisplayRevision == header.revision
        check header.view.frame() == header.frame
        check header.view.superview() == panel.documentView

  test "scrolling collapsed sections materializes nearby headers without relayout":
    const fileCount = 140
    var patch: string
    for index in 0 ..< fileCount:
      let path = "file" & $index & ".txt"
      patch.add "diff --git a/" & path & " b/" & path & "\n@@ -1 +1 @@\n-old\n+new\n"
    let panel = newKosmoGitDiffPanel(parseGitDiff(patch))
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    require panel.collapseButton.sendAction()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    check panel.materializedViewCount() < fileCount
    var foundLast = false
    for child in panel.documentView.subviews():
      if child.accessibilityIdentifier == "kosmo.gitDiff.file." & $(fileCount - 1):
        foundLast = true
    check not foundLast
    panel.scrollView.contentOffset = panel.scrollView.maximumContentOffset()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    var lastHeader: Button
    for child in panel.documentView.subviews():
      if child.accessibilityIdentifier == "kosmo.gitDiff.file." & $(fileCount - 1):
        lastHeader = Button(child)
    require not lastHeader.isNil
    check not lastHeader.visibleRect().isEmpty
    check panel.materializedViewCount() < fileCount
    require lastHeader.sendAction()
    require panel.waitForDiff(timeoutMilliseconds = 60_000)
    check not panel.isFileCollapsed(fileCount - 1)
    check "+new" in panel.textViewForFile(fileCount - 1).stringValue()

  test "collapsing pending highlighting releases the view and finishes loading":
    let panel = newKosmoGitDiffPanel(
      GitDiffSnapshot(
        source: gdsStandardInput,
        files: @[
          GitFileDiff(
            path: "pending.nim",
            patch: "@@ -1 +1 @@\n-old\n+new\n",
            syntaxPatch: "@@ -0,0 +1,10000 @@\n" & "+let value = 1\n".repeat(10000),
          )
        ],
      )
    )
    defer:
      panel.close()
    let view = panel.textViewForFile(0)
    require panel.highlightQueuedBytes() > 0
    panel.toggleFile(0)
    discard drainMainThreadWork()
    require panel.waitForDiff()
    check panel.isFileCollapsed(0)
    check view.superview().isNil

  test "Expand All redraws completed background diff layouts":
    let panel = newKosmoGitDiffPanel(
      parseGitDiff(
        "diff --git a/one.nim b/one.nim\n" & "--- a/one.nim\n+++ b/one.nim\n" &
          "@@ -1 +1 @@\n-let one = 1\n+let one = 2\n" &
          "diff --git a/two.nim b/two.nim\n" & "--- a/two.nim\n+++ b/two.nim\n" &
          "@@ -1 +1 @@\n-let two = 1\n+let two = 2\n"
      )
    )
    defer:
      panel.close()
    panel.frame = rect(0, 0, 700, 600)
    panel.layoutSubtreeIfNeeded()
    require panel.expandButton.sendAction()
    require panel.waitForDiff()

    let textView = panel.textViewForFile(1)
    require panel.waitForDiff()
    let manager = textView.layoutManager()
    panel.layoutSubtreeIfNeeded()
    discard manager.layoutSnapshot()
    panel.layoutSubtreeIfNeeded()
    discard panel.buildRenders()
    manager.invalidateLayout()
    textView.needsDisplay = false
    manager.requestBackgroundLayout(allowUncachedLayout = true)

    require panel.waitForDiff()
    var displayed: string
    for node in textView.buildRenders()[DefaultDrawLevel].nodes:
      if node.kind == nkText:
        for index in 0 ..< node.textLayout.glyphCount():
          displayed.add node.textLayout.displayRune(index)
    check "-let two = 1" in displayed
    check "+let two = 2" in displayed

  test "lazy patch loading uses the canonical repository root":
    let
      root = createTempDir("kosmo-diff-nested-root-", "")
      nested = root / "nested"
      filePath = nested / "source.txt"
    defer:
      removeDir(root)
    createDir(nested)
    initRepository(root)
    writeFile(filePath, "old value\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(filePath, "new value\n")

    let panel = newKosmoGitDiffPanel(nested)
    defer:
      panel.close()
    require panel.waitForDiff()
    require sameFile(panel.snapshot.rootPath, root)
    require panel.snapshot.files.len == 1
    require panel.requestFilePatch(0)
    require panel.waitForDiff()
    check "+new value" in panel.snapshot.files[0].patch

  test "replacing a piped diff refreshes an already materialized section":
    let initial = parseGitDiff(
      "diff --git a/source.nim b/source.nim\n" & "--- a/source.nim\n+++ b/source.nim\n" &
        "@@ -1 +1 @@\n-old value\n+first value\n"
    )
    let updated = parseGitDiff(
      "diff --git a/source.nim b/source.nim\n" & "--- a/source.nim\n+++ b/source.nim\n" &
        "@@ -1 +1 @@\n-old value\n+second value\n"
    )
    let panel = newKosmoGitDiffPanel(initial)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    check "+first value" in panel.textViewForFile(0).textStorage().stringValue()

    panel.displayDiff(updated)
    require panel.waitForDiff()
    let rendered = panel.textViewForFile(0).textStorage().stringValue()
    check "+second value" in rendered
    check "+first value" notin rendered

  test "generated diffs require an explicit patch request":
    let root = createTempDir("kosmo-diff-generated-", "")
    defer:
      removeDir(root)
    initRepository(root)
    createDir(root / "nifcache")
    writeFile(root / "nifcache" / "generated.nim.c", "generated output\n")
    let snapshot = readGitDiff(root)
    var generatedIndex = -1
    for index, file in snapshot.files:
      if file.path == "nifcache/generated.nim.c":
        generatedIndex = index
        check file.requiresExplicitLoad
        check file.patchState == gdpsUnloaded
        check file.patch.len == 0
    require generatedIndex >= 0
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    require panel.waitForDiff()
    check panel.snapshot.files[generatedIndex].patchState == gdpsUnloaded
    require panel.requestFilePatch(generatedIndex)
    require panel.waitForDiff()
    check panel.snapshot.files[generatedIndex].patchState == gdpsLoaded
    check "+generated output" in panel.snapshot.files[generatedIndex].patch

  test "repository patch loading enforces per-file and total byte limits":
    let root = createTempDir("kosmo-diff-limits-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "large.txt", "line\n".repeat(100))
    let perFilePanel = newKosmoGitDiffPanel(
      root, patchLimits = initGitDiffPatchLimits(perFileBytes = 64, totalBytes = 4096)
    )
    defer:
      perFilePanel.close()
    require perFilePanel.waitForDiff()
    require perFilePanel.snapshot.files.len == 1
    require perFilePanel.requestFilePatch(0)
    require perFilePanel.waitForDiff()
    check perFilePanel.snapshot.files[0].patchState == gdpsSkipped
    check "per-file limit" in perFilePanel.snapshot.files[0].errorMessage

    let totalPanel = newKosmoGitDiffPanel(
      root, patchLimits = initGitDiffPatchLimits(perFileBytes = 4096, totalBytes = 1)
    )
    defer:
      totalPanel.close()
    require totalPanel.waitForDiff()
    require totalPanel.requestFilePatch(0)
    require totalPanel.waitForDiff()
    check totalPanel.snapshot.files[0].patchState == gdpsSkipped
    check "byte limit" in totalPanel.snapshot.files[0].errorMessage

  test "Git diff header keeps its height while manually refreshing":
    let root = createTempDir("kosmo-diff-header-height-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "source.txt", "old text\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(root / "source.txt", "new text\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 700, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    let settledHeight = panel.markdownView.frame().size.height
    let settledMarkdown = panel.markdownView.markdown()
    let settledText = panel.markdownView.textView().textStorage().stringValue()
    let reads = panel.repositoryReadCount()
    panel.refresh()
    require panel.waitForDiff()
    check panel.repositoryReadCount() == reads + 1
    check panel.refreshButton.enabled()
    check panel.markdownView.markdown() == settledMarkdown
    check panel.markdownView.textView().textStorage().stringValue() == settledText
    panel.refresh()
    check panel.refreshButton.enabled()
    check panel.markdownView.markdown() == settledMarkdown
    require panel.waitForDiff()
    check panel.markdownView.textView().textStorage().stringValue() == settledText

    writeFile(root / "source.txt", "refreshed text\n")
    panel.refresh()
    check panel.refreshButton.enabled()
    check panel.markdownView.markdown() == settledMarkdown
    require panel.markdownView.waitForMarkdownParsing()
    require panel.markdownView.waitForMarkdownLayout()
    panel.layoutSubtreeIfNeeded()
    check abs(panel.markdownView.frame().size.height - settledHeight) < 0.01'f32

    require panel.waitForDiff()
    panel.layoutSubtreeIfNeeded()
    check abs(panel.markdownView.frame().size.height - settledHeight) < 0.01'f32

  test "standard hunks retain syntax from omitted full-file context":
    let root = createTempDir("kosmo-diff-hunks-", "")
    defer:
      removeDir(root)
    initRepository(root)
    var original = "#[\n"
    for index in 0 ..< 60:
      original.add "comment line " & $index & "\n"
    original.add "]#\n"
    writeFile(root / "source.nim", original)
    git(root, "add", ".")
    git(root, "commit", "-qm", "base")
    writeFile(
      root / "source.nim",
      original.replace("comment line 20\n", "changed twenty\n").replace(
        "comment line 45\n", "changed forty five\n"
      ),
    )
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 700, 500)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    require panel.snapshot.files.len == 1
    check not panel.isFileCollapsed(0)
    require panel.waitForDiff()
    let storage = panel.textViewForFile(0).textStorage()
    let shown = storage.stringValue()
    check "comment line 0\n" notin shown
    check " #[\n" notin shown
    check "+changed twenty" in shown
    check "+changed forty five" in shown
    let at = shown[0 ..< shown.find("changed twenty")].runeLen
    check storage.attributesAt(at).foregroundColor ==
      panel.markdownView.markdownStyle().syntaxTokenColors[stcComment]
    panel.toggleFile(0)
    require panel.waitForDiff()
    check panel.textViewForFile(0).layoutManager().snapshotBuildThreadId() !=
      getThreadId()

  test "file sections retain manual collapse across refresh":
    let root = createTempDir("kosmo-diff-sections-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "one.nim", "let one = 1\n")
    writeFile(root / "two.nim", "let two = 2\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 700, 500)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    check not panel.isFileCollapsed(0)
    check not panel.isFileCollapsed(1)
    require panel.requestFilePatch(1)
    require panel.waitForDiff()
    let retainedAdditions = panel.snapshot.files[1].additions
    require retainedAdditions > 0
    discard panel.textViewForFile(1)
    require panel.waitForDiff()
    let retained = panel.textViewForFile(1).textStorage().stringValue()
    panel.toggleFile(1)
    require panel.waitForDiff()
    writeFile(root / "one.nim", "let one = 3\n")
    panel.refresh()
    require panel.waitForDiff()
    check not panel.isFileCollapsed(0)
    check panel.isFileCollapsed(1)
    check panel.snapshot.files[1].additions == retainedAdditions
    discard panel.textViewForFile(1)
    require panel.waitForDiff()
    check panel.textViewForFile(1).textStorage().stringValue() == retained
  test "closing one diff does not stop shared Markdown and highlighting workers":
    let root = createTempDir("kosmo-diff-shared-workers-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "one.nim", "let one = 1\n")
    let closedPanel = newKosmoGitDiffPanel(root)
    closedPanel.close()
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    let markdown = newMarkdownView("```go\nfunc main() {}\n```")
    require panel.waitForDiff()
    require panel.snapshot.files.len == 1
    discard panel.textViewForFile(0)
    require panel.waitForDiff()
    require markdown.waitForMarkdownParsing()
    check "let one = 1" in panel.textViewForFile(0).textStorage().stringValue()
    require markdown.waitForMarkdownRendering()
    check "func main()" in markdown.textStorage().stringValue()
    check closedPanel.snapshot.files.len == 0

  test "diff highlighting is reused across collapse theme and unchanged refresh":
    let root = createTempDir("kosmo-diff-cache-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "one.nim", "let one = 1\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    let initialCount = panel.highlightBuildCount()
    check initialCount > 0
    check panel.highlightQueuedBytes() == 0
    check panel.highlightCachedBytes() > 0
    check panel.highlightThreadId() != 0
    check panel.highlightThreadId() != getThreadId()
    panel.toggleFile(0)
    require panel.waitForDiff()
    panel.toggleFile(0)
    require panel.waitForDiff()
    let loadedCount = panel.highlightBuildCount()
    check loadedCount == initialCount
    check panel.highlightQueuedBytes() == 0
    check panel.highlightCachedBytes() > 0
    check panel.highlightThreadId() != 0
    var style = panel.markdownView.markdownStyle()
    style.syntaxTokenColors[stcKeyword] = color(0.2, 0.7, 0.3, 1)
    panel.markdownStyle = style
    require panel.waitForDiff()
    check panel.highlightBuildCount() == loadedCount
    panel.refresh()
    require panel.waitForDiff()
    check panel.highlightBuildCount() == loadedCount
    writeFile(root / "one.nim", "let one = 10\n")
    panel.refresh()
    require panel.waitForDiff()
    check panel.highlightBuildCount() == loadedCount + 1

  test "reapplying the current style preserves diff text and selection":
    let panel = newKosmoGitDiffPanel(
      parseGitDiff(
        "diff --git a/source.nim b/source.nim\n" & "--- a/source.nim\n+++ b/source.nim\n" &
          "@@ -1 +1 @@\n-let value = 1\n+let value = 2\n"
      )
    )
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    let
      textView = panel.textViewForFile(0)
      originalText = textView.textStorage().stringValue()
    textView.selectedRange = initTextRange(2, 5)

    panel.markdownStyle = panel.markdownView.markdownStyle()
    require panel.waitForDiff()

    check textView.textStorage().stringValue() == originalText
    check textView.selectedRange == initTextRange(2, 5)

  test "closing active highlighting releases request and cache accounting":
    let
      syntaxPatch = "@@ -1,50000 +1,50000 @@\n" & "+let value = 1\n".repeat(50000)
      panel = newKosmoGitDiffPanel(
        GitDiffSnapshot(
          source: gdsStandardInput,
          rootPath: getCurrentDir(),
          files: @[
            GitFileDiff(
              path: "active.nim",
              patch: "@@ -1,1 +1,1 @@\n-old\n+new\n",
              syntaxPatch: syntaxPatch,
            )
          ],
        )
      )

    discard panel.textViewForFile(0)
    panel.close()
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while (panel.highlightQueuedBytes() > 0 or panel.highlightCachedBytes() > 0) and
        getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      sleep(1)

    check panel.highlightQueuedBytes() == 0
    check panel.highlightCachedBytes() == 0

  test "pending highlighting follows the latest visible patch":
    let
      syntaxPatch = "@@ -1,60000 +1,60000 @@\n" & "+let value = 1\n".repeat(60000)
      first = GitDiffSnapshot(
        source: gdsStandardInput,
        rootPath: getCurrentDir(),
        files: @[
          GitFileDiff(
            path: "source.txt",
            patch: "@@ -1,1 +1,1 @@\n-old\n+first\n",
            syntaxPatch: syntaxPatch,
          )
        ],
      )
      latestPatch = "@@ -1,1 +1,1 @@\n-old\n+latest\n"
      latest = GitDiffSnapshot(
        source: gdsStandardInput,
        rootPath: getCurrentDir(),
        files: @[
          GitFileDiff(path: "source.txt", patch: latestPatch, syntaxPatch: syntaxPatch)
        ],
      )
      panel = newKosmoGitDiffPanel(first)
    defer:
      panel.close()

    discard panel.textViewForFile(0)
    panel.displayDiff(latest)
    require panel.waitForDiff()
    check panel.textViewForFile(0).textStorage().stringValue() == latestPatch

  test "oversized diffs keep configured plain code attributes":
    let
      patch = "@@ -1,1 +1,1 @@\n+" & "x".repeat(1_100_000) & "\n"
      panel = newKosmoGitDiffPanel(
        GitDiffSnapshot(
          source: gdsStandardInput,
          rootPath: getCurrentDir(),
          files: @[GitFileDiff(path: "source.txt", patch: patch, syntaxPatch: patch)],
        )
      )
    defer:
      panel.close()
    require panel.waitForDiff()
    let attributes = panel.textViewForFile(0).textStorage().attributesAt(0)
    check attributes.fontName == panel.markdownView.markdownStyle().codeFontName
    check attributes.foregroundColor == panel.markdownView.markdownStyle().codeColor

  test "new Nim files retain syntax highlighting":
    let panel = newKosmoGitDiffPanel(
      parseGitDiff(
        "diff --git a/windows.nim b/windows.nim\n" &
          "new file mode 100644\n--- /dev/null\n+++ b/windows.nim\n" &
          "@@ -0,0 +1,2 @@\n+import os\n+let answer = 42\n"
      )
    )
    defer:
      panel.close()
    require panel.waitForDiff()
    discard panel.textViewForFile(0)
    require panel.waitForDiff()
    check panel.highlightBuildCount() == 1
    let
      storage = panel.textViewForFile(0).textStorage()
      rendered = storage.stringValue()
      location = rendered.find("+import")
    require location >= 0
    let importIndex = rendered[0 ..< location].runeLen + 1
    check storage.attributesAt(importIndex).foregroundColor ==
      panel.markdownView.markdownStyle().syntaxTokenColors[stcKeyword]

  test "repository changes wait for an explicit refresh by default":
    let root = createTempDir("kosmo-diff-manual-refresh-", "")
    defer:
      removeDir(root)
    initRepository(root)
    for index in 0 ..< 8:
      writeFile(root / ("file" & $index & ".nim"), "let value = 0\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "base")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    require panel.waitForDiff()
    let initialReads = panel.repositoryReadCount()
    check initialReads == 1
    check not panel.autoRefreshSwitch.on

    for index in 0 ..< 8:
      writeFile(root / ("file" & $index & ".nim"), "let value = " & $(index + 1) & "\n")
    check panel.repositoryReadCount() == initialReads
    check panel.snapshot.files.len == 0

    panel.refresh()
    require panel.waitForDiff()
    check panel.repositoryReadCount() == initialReads + 1
    check panel.snapshot.files.len == 8

  test "Matter highlights both file versions independently beneath diff tints":
    let root = createTempDir("kosmo-diff-matter-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "source.nim", "let text = \"\"\"\nold café\n\"\"\"\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(root / "source.nim", "let text = 42\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 600, 500)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    require panel.waitForDiff()
    let
      storage = panel.textViewForFile(0).textStorage()
      text = storage.stringValue()
      style = panel.markdownView.markdownStyle()
    for (needle, token) in [
      ("+let", stcKeyword), ("42", stcNumber), ("old café", stcString)
    ]:
      let location = text.find(needle)
      require location >= 0
      let index = text[0 ..< location].runeLen + (if needle[0] == '+': 1 else: 0)
      check storage.attributesAt(index).foregroundColor == style.syntaxTokenColors[
        token
      ]
      check storage.attributesAt(index).lineBackgroundColor.a > 0

  test "Terraform HCL changes use Matter syntax highlighting":
    let root = createTempDir("kosmo-diff-terraform-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(
      root / "main.hcl", "resource \"aws_instance\" \"web\" {\n  ami = \"ami-old\"\n}\n"
    )
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(
      root / "main.hcl", "resource \"aws_instance\" \"web\" {\n  ami = \"ami-new\"\n}\n"
    )
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    require panel.waitForDiff()
    discard panel.textViewForFile(0)
    require panel.waitForDiff()
    let
      storage = panel.textViewForFile(0).textStorage()
      text = storage.stringValue()
      location = text.find("ami-new")
    require location >= 0
    let index = text[0 ..< location].runeLen
    check storage.attributesAt(index).foregroundColor ==
      panel.markdownView.markdownStyle().syntaxTokenColors[stcString]
    check storage.attributesAt(index).lineBackgroundColor.a > 0

  test "standard hunks include staged unstaged untracked deleted and binary files":
    let root = createTempDir("kosmo-git-diff-", "")
    defer:
      removeDir(root)
    initRepository(root)
    let original = "first line\n" & "context\n".repeat(30) & "old value\nlast line\n"
    writeFile(root / "source.nim", original)
    writeFile(root / "deleted.txt", "deleted content\n")
    writeFile(root / "binary.dat", "\0before")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    git(root, "branch", "-M", "diff-preview")
    writeFile(root / "source.nim", original.replace("old value", "new value"))
    writeFile(root / "staged.txt", "staged content\n")
    git(root, "add", "staged.txt")
    writeFile(root / "new [file].txt", "untracked\n```\n# not a heading\n")
    writeFile(root / "binary.dat", "\0after")
    removeFile(root / "deleted.txt")
    let snapshot = readGitDiff(root)
    check snapshot.errorMessage == ""
    check snapshot.files.len == 5
    check snapshot.branch == "diff-preview"
    for file in snapshot.files:
      check file.patchState == gdpsUnloaded
      check file.patch.len == 0
      check file.syntaxPatch.len == 0
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    require panel.waitForDiff()
    for index in 0 ..< panel.snapshot.files.len:
      require panel.requestFilePatch(index)
    require panel.waitForDiff()
    for file in panel.snapshot.files:
      case file.path
      of "source.nim":
        check file.additions == 1
        check file.deletions == 1
        check " first line" notin file.patch
        check " first line" in file.syntaxPatch
        check " last line" in file.patch
        check "-old value" in file.patch
        check "+new value" in file.patch
      of "deleted.txt":
        check "-deleted content" in file.patch
      of "staged.txt":
        check "+staged content" in file.patch
      of "new [file].txt":
        check file.additions == 3
        check file.deletions == 0
        check "+untracked" in file.patch
      of "binary.dat":
        check file.binary
        check file.additions == 0
        check "Binary files" in file.patch
      else:
        check false

  test "Git diff revision selectors compare branches and the working tree":
    let root = createTempDir("kosmo-git-diff-comparisons-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "base.txt", "base\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "base")
    git(root, "branch", "-M", "main")
    git(root, "checkout", "-qb", "feature")
    writeFile(root / "feature.txt", "feature\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "feature")
    git(root, "branch", "other")
    writeFile(root / "working.txt", "working\n")

    let working = readGitDiff(root)
    check working.comparison.kind == gdckWorkingTree
    check "main" in working.branches
    check "other" in working.branches
    check "feature" in working.branches
    require working.files.len == 1
    check working.files[0].path == "working.txt"

    let branchSnapshot = readGitDiff(
      root, comparison = GitDiffComparison(kind: gdckBranch, branch: "main")
    )
    check branchSnapshot.errorMessage == ""
    check branchSnapshot.comparison.kind == gdckBranch
    check branchSnapshot.comparison.branch == "main"
    require branchSnapshot.files.len == 1
    check branchSnapshot.files[0].path == "feature.txt"

    let
      panel = newKosmoGitDiffPanel(root)
      window = newWindow("Git Diff Comparisons", frame = rect(0, 0, 700, 400))
    defer:
      panel.close()
      window.close()
    panel.frame = rect(0, 0, 700, 400)
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    check panel.fromRevisionButton.title == "feature"
    check panel.toRevisionButton.title == "feature"
    check panel.fromHistoryButton.title == "-"
    check panel.toHistoryButton.title == "^*"
    check panel.toHistoryButton.enabled
    check panel.toHistoryButton.menu().len == 6
    let treeChoice = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.^*"]
    require not treeChoice.isNil
    check treeChoice.title == "^* Working Tree"
    check treeChoice.state == bsOn
    check panel.toRevisionButton.menu(){"kosmo.gitDiff.to.WORKTREE"}.isNil
    let currentBranch =
      panel.toRevisionButton.menu()["kosmo.gitDiff.to.refs/heads/feature"]
    require not currentBranch.isNil
    check currentBranch.state == bsOn
    require currentBranch.perform(window)
    check panel.snapshot.comparison.toWorkingTree or
      panel.snapshot.comparison.kind == gdckWorkingTree
    check panel.fromHistoryButton.menu().len == 5
    for index, title in ["-", "^", "^2", "^3", "Parent commit"]:
      check panel.fromHistoryButton.menu()[index].title == title
    check not panel.fromRevisionButton.hidden
    check not panel.toRevisionButton.hidden
    let fromMenu = panel.fromRevisionButton.menu()
    check fromMenu.items().len == working.branches.len + 1
    for item in fromMenu.items():
      check '^' notin item.title
      check '~' notin item.title
    let mainItem = fromMenu["kosmo.gitDiff.from.refs/heads/main"]
    require not mainItem.isNil
    check mainItem.perform(window)
    require panel.waitForDiff()
    check panel.fromRevisionButton.title == "main"
    check panel.snapshot.comparison.kind == gdckRevisionRange
    check panel.snapshot.comparison.fromRevision == "refs/heads/main"
    check panel.snapshot.comparison.toWorkingTree
    require panel.snapshot.files.len == 2
    check panel.snapshot.files[0].path == "feature.txt"
    check panel.snapshot.files[1].path == "working.txt"

    let otherItem = panel.toRevisionButton.menu()["kosmo.gitDiff.to.refs/heads/other"]
    require not otherItem.isNil
    check otherItem.perform(window)
    require panel.waitForDiff()
    check panel.toRevisionButton.title == "other"
    check panel.toHistoryButton.title == "-"
    check panel.toHistoryButton.enabled
    check not panel.snapshot.comparison.toWorkingTree
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "feature.txt"
    require panel.requestFilePatch(0)
    require panel.waitForDiff()
    check "+feature" in panel.snapshot.files[0].patch

    let workingItem = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.^*"]
    require not workingItem.isNil
    check workingItem.perform(window)
    require panel.waitForDiff()
    let headItem = panel.fromRevisionButton.menu()["kosmo.gitDiff.from.HEAD"]
    require not headItem.isNil
    check headItem.perform(window)
    require panel.waitForDiff()
    check panel.fromRevisionButton.title == "feature"
    check panel.toRevisionButton.title == "feature"
    check panel.toHistoryButton.title == "^*"
    check panel.toHistoryButton.enabled
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "working.txt"
    require panel.requestFilePatch(0)
    require panel.waitForDiff()
    check "+working" in panel.snapshot.files[0].patch
    check panel.toRevisionButton.menu()["kosmo.gitDiff.to.refs/heads/feature"].state ==
      bsOn
    let tip = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.-"]
    require not tip.isNil
    require tip.perform(window)
    require panel.waitForDiff()
    check not panel.snapshot.comparison.toWorkingTree
    check panel.snapshot.comparison.toRevision == "HEAD"
    check panel.toHistoryButton.title == "-"
    check panel.snapshot.files.len == 0
    let tree = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.^*"]
    require tree.perform(window)
    require panel.waitForDiff()
    let parent = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.^"]
    require parent.perform(window)
    require panel.waitForDiff()
    check panel.snapshot.comparison.toRevision == "HEAD^"
    check not panel.snapshot.comparison.toWorkingTree
    check panel.toHistoryButton.title == "^"
    check panel.snapshot.errorMessage == ""

  test "Git diff revision selectors resolve HEAD parents and branch parents":
    let root = createTempDir("kosmo-git-diff-revision-parents-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "base.txt", "base\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "base")
    git(root, "branch", "-M", "main")
    writeFile(root / "main.txt", "main change\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "main change")
    git(root, "checkout", "-qb", "feature")
    writeFile(root / "feature.txt", "feature change\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "feature change")

    let parentSnapshot = readGitDiff(
      root,
      comparison = GitDiffComparison(
        kind: gdckRevisionRange,
        fromRevision: "refs/heads/main^",
        toRevision: "refs/heads/main",
      ),
    )
    check parentSnapshot.errorMessage == ""
    require parentSnapshot.files.len == 1
    check parentSnapshot.files[0].path == "main.txt"
    check GitDiffRevisionChoice(title: "main^", revision: "refs/heads/main^") in
      parentSnapshot.revisions
    check GitDiffRevisionChoice(title: "HEAD^", revision: "HEAD^") in
      parentSnapshot.revisions

    let
      panel = newKosmoGitDiffPanel(root)
      window = newWindow("Git Diff Revision Parents", frame = rect(0, 0, 700, 400))
    defer:
      panel.close()
      window.close()
    panel.frame = rect(0, 0, 700, 400)
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    let mainBranch =
      panel.fromRevisionButton.menu()["kosmo.gitDiff.from.refs/heads/main"]
    require not mainBranch.isNil
    require mainBranch.perform(window)
    require panel.waitForDiff()
    let mainParent = panel.fromHistoryButton.menu()["kosmo.gitDiff.from.history.^"]
    require not mainParent.isNil
    check mainParent.perform(window)
    require panel.waitForDiff()
    check panel.fromRevisionButton.title == "main"
    check panel.fromHistoryButton.title == "^"
    let mainTip = panel.toRevisionButton.menu()["kosmo.gitDiff.to.refs/heads/main"]
    require not mainTip.isNil
    check mainTip.perform(window)
    require panel.waitForDiff()
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "main.txt"
    require panel.requestFilePatch(0)
    require panel.waitForDiff()
    check "+main change" in panel.snapshot.files[0].patch

    let headParent = panel.fromRevisionButton.menu()["kosmo.gitDiff.from.HEAD"]
    require not headParent.isNil
    check headParent.perform(window)
    require panel.waitForDiff()
    check panel.snapshot.comparison.fromRevision == "HEAD^"
    check panel.fromRevisionButton.title == "feature"
    check panel.fromHistoryButton.title == "^"
    let headTip = panel.toRevisionButton.menu()["kosmo.gitDiff.to.HEAD"]
    require not headTip.isNil
    check headTip.perform(window)
    require panel.waitForDiff()
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "feature.txt"

    let secondAncestor = panel.fromHistoryButton.menu()["kosmo.gitDiff.from.history.^2"]
    require not secondAncestor.isNil
    require secondAncestor.perform(window)
    require panel.waitForDiff()
    check panel.snapshot.comparison.fromRevision == "HEAD~2"
    check panel.fromRevisionButton.title == "feature"
    check panel.fromHistoryButton.title == "^2"
    for width in [800.0'f32, 500.0'f32, 300.0'f32]:
      panel.frame = rect(0, 0, width, 600)
      panel.layoutSubtreeIfNeeded()
      check "^2" in panel.fromHistoryButton.renderedControlText()
    check panel.snapshot.errorMessage == ""
    check panel.snapshot.files.len == 2
    let toParent = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.^"]
    require not toParent.isNil
    require toParent.perform(window)
    require panel.waitForDiff()
    check panel.snapshot.comparison.fromRevision == "HEAD~2"
    check panel.snapshot.comparison.toRevision == "HEAD^"
    check panel.toRevisionButton.title == "feature"
    check panel.toHistoryButton.title == "^"
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "main.txt"
    let workingTree = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.^*"]
    require not workingTree.isNil
    require workingTree.perform(window)
    require panel.waitForDiff()
    check panel.toHistoryButton.title == "^*"
    check panel.toHistoryButton.enabled
    let current = panel.fromHistoryButton.menu()["kosmo.gitDiff.from.history.-"]
    require not current.isNil
    require current.perform(window)
    require panel.waitForDiff()
    check panel.snapshot.comparison.fromRevision == "HEAD"
    check panel.fromHistoryButton.title == "-"
    check panel.snapshot.files.len == 0

  test "parent commit selection finds where the branch forked on either side":
    let root = createTempDir("kosmo-git-diff-parent-commit-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "base.txt", "base\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "base")
    git(root, "branch", "-M", "main")
    git(root, "checkout", "-qb", "feature")
    writeFile(root / "feature.txt", "first\n")
    git(root, "add", "feature.txt")
    git(root, "commit", "-qm", "first feature change")
    writeFile(root / "feature.txt", "second\n")
    git(root, "commit", "-qam", "second feature change")
    git(root, "checkout", "-q", "main")
    writeFile(root / "main.txt", "main\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "main advances")
    git(root, "branch", "topic")
    git(root, "checkout", "-q", "feature")
    git(root, "merge", "-q", "--no-edit", "main")
    writeFile(root / "working.txt", "working\n")

    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    panel.frame = rect(0, 0, 300, 600)
    require panel.waitForDiff()
    require panel.fromHistoryButton.menu()["kosmo.gitDiff.from.history.Parent"].perform(
      panel
    )
    require panel.waitForDiff()
    check panel.snapshot.errorMessage == ""
    check panel.fromRevisionButton.title == "feature"
    panel.layoutSubtreeIfNeeded()
    check "Parent" in panel.fromHistoryButton.renderedControlText()
    check panel.toHistoryButton.title == "^*"
    # The fork point is the base commit, so both feature commits and the merged
    # main change appear, and feature.txt shows as newly added.
    require panel.snapshot.files.len == 3
    check panel.snapshot.files[1].path == "main.txt"
    check panel.snapshot.files[2].path == "working.txt"
    require panel.snapshot.files[0].path == "feature.txt"
    check panel.snapshot.files[0].status == gdfsAdded
    require panel.requestFilePatch(0)
    require panel.waitForDiff()
    check "+second" in panel.snapshot.files[0].patch
    check "-first" notin panel.snapshot.files[0].patch

    require panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.Parent"].perform(
      panel
    )
    require panel.waitForDiff()
    check panel.snapshot.errorMessage == ""
    check panel.toHistoryButton.title == "Parent"
    check panel.snapshot.files.len == 0

    # The default branch did not fork from another branch.
    require panel.toRevisionButton.menu()["kosmo.gitDiff.to.refs/heads/main"].perform(
      panel
    )
    require panel.waitForDiff()
    check panel.toRevisionButton.title == "main"
    check panel.toHistoryButton.title == "Parent"
    check "has no parent commit" in panel.snapshot.errorMessage

    require panel.toRevisionButton.menu()["kosmo.gitDiff.to.refs/heads/topic"].perform(
      panel
    )
    require panel.waitForDiff()
    # A branch with no commits of its own sits on its fork point, main's tip.
    check panel.snapshot.errorMessage == ""
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "main.txt"
    check panel.snapshot.files[0].status == gdfsAdded

  test "working tree selection remains available without a branch or initial commit":
    for detached in [false, true]:
      let root = createTempDir("kosmo-git-diff-worktree-state-", "")
      defer:
        removeDir(root)
      initRepository(root)
      if detached:
        writeFile(root / "base.txt", "base\n")
        git(root, "add", ".")
        git(root, "commit", "-qm", "base")
        git(root, "checkout", "--detach", "-q")
      writeFile(root / "working.txt", "working\n")
      let panel = newKosmoGitDiffPanel(root)
      defer:
        panel.close()
      require panel.waitForDiff()
      check panel.toHistoryButton.title == "^*"
      check panel.toHistoryButton.enabled
      let item = panel.toHistoryButton.menu()["kosmo.gitDiff.to.history.^*"]
      require not item.isNil
      check item.state == bsOn
      check item.enabled
      check panel.toHistoryButton.menu()[0].enabled == detached
      check panel.fromHistoryButton.enabled == detached
      if detached:
        check panel.toRevisionButton.title == "HEAD"
      require item.perform(panel)
      require panel.waitForDiff()
      check panel.snapshot.errorMessage == ""
      require panel.snapshot.files.len == 1
      check panel.snapshot.files[0].path == "working.txt"

  test "Git diff revision selectors list branches without ancestry and scroll":
    let root = createTempDir("kosmo-git-diff-comparison-scroll-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "base.txt", "base\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "base")
    git(root, "branch", "-M", "main")
    for index in 0 ..< 11:
      git(root, "branch", "branch-" & align($index, 2, '0'))

    let snapshot = readGitDiff(root)
    check snapshot.errorMessage == ""
    check snapshot.branch == "main"
    check "main" in snapshot.branches
    check snapshot.branches.len == 12

    let
      panel = newKosmoGitDiffPanel(root)
      window = newWindow("Git Diff Comparison Scroll", frame = rect(0, 0, 700, 400))
    defer:
      panel.fromRevisionButton.closePopup()
      panel.close()
      window.close()
    panel.frame = rect(0, 0, 700, 400)
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()

    panel.fromRevisionButton.popupPresentation = ppInline
    panel.fromRevisionButton.openPopup()
    require panel.fromRevisionButton.popupOpen()
    var popup: PopupListView
    for child in panel.subviews():
      if child of PopupListView:
        popup = PopupListView(child)
        break
    require not popup.isNil
    check popup.itemCount() == snapshot.branches.len + 1
    check popup.visibleItemCount() > 0
    check popup.visibleItemCount() < popup.itemCount()
    check popup.firstIndex() == 0

    var mainIndex = -1
    for index in 0 ..< popup.itemCount():
      if popup.itemText(index) == "main":
        mainIndex = index
        break
    require mainIndex >= 0
    let firstRow = popup.popupListItemRect(popup.bounds(), 0)
    let scrollPoint = popup.pointToWindow(
      initPoint(
        firstRow.origin.x + firstRow.size.width / 2.0'f32,
        firstRow.origin.y + firstRow.size.height / 2.0'f32,
      )
    )
    require window.scrollWheelAt(scrollPoint, deltaY = -1.0'f32)
    check popup.firstIndex() > 0
    var attempts: int
    while popup.popupListItemRect(popup.bounds(), mainIndex).isEmpty and
        attempts < popup.itemCount():
      require window.scrollWheelAt(scrollPoint, deltaY = -1.0'f32)
      inc attempts
    check not popup.popupListItemRect(popup.bounds(), mainIndex).isEmpty

  test "empty clean and non-repository states are explicit":
    let root = createTempDir("kosmo-git-diff-empty-", "")
    defer:
      removeDir(root)
    check readGitDiff(root).errorMessage.len > 0
    initRepository(root)
    check readGitDiff(root).files.len == 0
    writeFile(root / "first.txt", "first commit content\n")
    git(root, "add", ".")
    let initial = readGitDiff(root)
    check initial.errorMessage == ""
    require initial.files.len == 1
    check initial.files[0].patchState == gdpsUnloaded
    check initial.files[0].patch.len == 0
    check initial.branch.len > 0
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    require panel.waitForDiff()
    require panel.requestFilePatch(0)
    require panel.waitForDiff()
    check "+first commit content" in panel.snapshot.files[0].patch
    check panel.snapshot.files[0].additions == 1
    git(root, "commit", "-qm", "Initial")
    let clean = readGitDiff(root)
    check clean.errorMessage == ""
    check clean.files.len == 0
    git(root, "checkout", "--detach", "-q")
    check readGitDiff(root).branch.startsWith("Detached HEAD · ")

  test "native file headings collapse and expand retained highlighted sections":
    let root = createTempDir("kosmo-git-diff-panel-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "source.txt", "old text\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(root / "source.txt", "new text\n")
    let panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
    for width in [1000.0'f32, 800.0'f32, 500.0'f32, 300.0'f32]:
      panel.frame = rect(0, 0, width, 600)
      panel.layoutSubtreeIfNeeded()
      let separator = panel.viewWithIdentifier("kosmo.gitDiff.revisionSeparator")
      require separator of Label
      check Label(separator).text == "…"
      check panel.fromRevisionButton.frame().maxX < panel.fromHistoryButton.frame().minX
      check panel.fromHistoryButton.frame().maxX < separator.frame().minX
      check separator.frame().maxX < panel.toRevisionButton.frame().minX or
        separator.frame().maxY <= panel.toRevisionButton.frame().minY
      check panel.toRevisionButton.frame().maxX < panel.toHistoryButton.frame().minX
      check panel.toHistoryButton.frame().maxX < panel.expandButton.frame().minX or
        panel.toHistoryButton.frame().maxY <= panel.expandButton.frame().minY
      check "-" in panel.fromHistoryButton.renderedControlText()
      check "^*" in panel.toHistoryButton.renderedControlText()
      check "…" in separator.renderedControlText()
      check panel.expandButton.frame().maxX < panel.collapseButton.frame().minX
      let autoRefresh = panel.autoRefreshSwitch
      check panel.collapseButton.frame().maxX < autoRefresh.frame().minX
      check autoRefresh.frame().maxX < panel.refreshButton.frame().minX
      check abs(panel.refreshButton.frame().maxX - (width - 12)) <= 0.01'f32
    check panel.refreshButton.icon.len > 0
    check panel.expandButton.title == "+"
    check panel.collapseButton.title == "-"
    panel.frame = rect(0, 0, 800, 600)
    panel.layoutSubtreeIfNeeded()
    for button in [panel.expandButton, panel.collapseButton]:
      check button.title in button.renderedControlText()
    var iconCount = 0
    for node in buildRenders(panel.refreshButton)[DefaultDrawLevel].nodes:
      if node.kind == nkMtsdfImage:
        inc iconCount
        check node.screenBox.w > 0
        check node.screenBox.h > 0
      check node.kind != nkText
    check iconCount > 0
    var label: Label
    for child in panel.subviews():
      if child of Label and Label(child).text == "Auto-refresh":
        label = Label(child)
    require not label.isNil
    check abs(panel.autoRefreshSwitch.frame().minX - label.frame().maxX - 2) < 0.01
    require panel.waitForDiff()
    check panel.snapshot.errorMessage == ""
    require panel.snapshot.files.len == 1
    require panel.collapseButton.sendAction()
    require panel.waitForDiff()
    check panel.isFileCollapsed(0)
    check panel.disclosureButtonForFile(0).accessibilityValue() == "collapsed"
    panel.toggleFile(0)
    require panel.waitForDiff()
    check panel.disclosureButtonForFile(0).accessibilityValue() == "expanded"
    let rendered = panel.textViewForFile(0).textStorage().stringValue()
    check "-old text" in rendered
    check "+new text" in rendered
    let addedIndex = rendered[0 ..< rendered.find("+new text")].runeLen
    let deletedIndex = rendered[0 ..< rendered.find("-old text")].runeLen
    let addedTint = panel
      .textViewForFile(0)
      .textStorage()
      .attributesAt(addedIndex).lineBackgroundColor
    let deletedTint = panel
      .textViewForFile(0)
      .textStorage()
      .attributesAt(deletedIndex).lineBackgroundColor
    check addedTint.a > 0
    check addedTint.g > addedTint.r
    check deletedTint.a > 0
    check deletedTint.r > deletedTint.g
    check panel.disclosureButtonForFile(0).accessibilityPerformAction(
      AccessibilityActionPress
    )
    require panel.waitForDiff()
    check panel.isFileCollapsed(0)
    check panel.textViewForFile(0).hidden
    let collapsedDisclosure = panel.disclosureButtonForFile(0)
    require not collapsedDisclosure.isNil
    check collapsedDisclosure.accessibilityRole() == arDisclosureButton
    check collapsedDisclosure.accessibilityLabel() == "source.txt"
    check collapsedDisclosure.accessibilityValue() == "collapsed"
    check collapsedDisclosure.accessibilitySupportsAction(AccessibilityActionPress)
    check collapsedDisclosure.accessibilitySupportsAction(AccessibilityActionExpand)
    check collapsedDisclosure.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForDiff()
    check not panel.isFileCollapsed(0)
    check "+new text" in panel.textViewForFile(0).textStorage().stringValue()
    let expandedDisclosure = panel.disclosureButtonForFile(0)
    require not expandedDisclosure.isNil
    check expandedDisclosure.accessibilityValue() == "expanded"
    check expandedDisclosure.accessibilitySupportsAction(AccessibilityActionCollapse)
    check expandedDisclosure.performKeyEquivalentInChain(
      KeyEvent(key: keySpace, keyCode: keySpace.ord)
    )
    require panel.waitForDiff()
    check panel.isFileCollapsed(0)
    let keyboardDisclosure = panel.disclosureButtonForFile(0)
    require not keyboardDisclosure.isNil
    check keyboardDisclosure.performKeyEquivalentInChain(
      KeyEvent(key: keyEnter, keyCode: keyEnter.ord)
    )
    require panel.waitForDiff()
    check not panel.isFileCollapsed(0)
    writeFile(root / "source.txt", "refreshed text\n")
    panel.refresh()
    require panel.waitForDiff()
    check "+refreshed text" in panel.snapshot.files[0].patch

  test "diff file links open working files in editor tabs":
    let root = createTempDir("kosmo-diff-open-file-", "")
    defer:
      removeDir(root)
    initRepository(root)
    let
      path = root / "source with spaces.txt"
      deleted = root / "deleted.txt"
    writeFile(path, "original\n")
    writeFile(deleted, "deleted\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(path, "changed\n")
    removeFile(deleted)
    let
      app = newApplication("Open diff file")
      frontend = newKosmoApplication(app, filePath = root, monitorsGitStatus = false)
    defer:
      frontend.close()
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.frame = rect(0, 0, 1000, 700)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    require frontend.showGitDiff(root)
    let panel = frontend.gitDiffPanel
    require panel.waitForDiff()
    var sourceIndex = -1
    var deletedIndex = -1
    for index, file in panel.snapshot.files:
      if file.path == "source with spaces.txt":
        sourceIndex = index
      if file.path == "deleted.txt":
        deletedIndex = index
    require sourceIndex >= 0
    require deletedIndex >= 0
    discard panel.disclosureButtonForFile(deletedIndex)
    let deletedView =
      panel.documentView.viewWithIdentifier("kosmo.gitDiff.openFile." & $deletedIndex)
    require deletedView of Button
    check not Button(deletedView).enabled
    let disclosure = panel.disclosureButtonForFile(sourceIndex)
    let openView =
      panel.documentView.viewWithIdentifier("kosmo.gitDiff.openFile." & $sourceIndex)
    require openView of Button
    let button = Button(openView)
    check button.enabled
    check button.accessibilityLabel() == "Open source with spaces.txt in editor"
    require frontend.window.makeFirstResponder(disclosure)
    require disclosure.performKeyEquivalentInChain(
      KeyEvent(key: keyTab, keyCode: keyTab.ord)
    )
    check frontend.window.firstResponder == button
    require button.performKeyEquivalentInChain(
      KeyEvent(key: keyTab, keyCode: keyTab.ord, modifiers: {kmShift})
    )
    check frontend.window.firstResponder == disclosure
    frontend.contentView.layoutSubtreeIfNeeded()
    let point = button.pointToWindow(initPoint(button.bounds().size.width / 2, 15))
    require frontend.window.clickAt(point)
    check sameFile(frontend.editorView.editor.tabs()[^1].filePath.get, path)
    check frontend.editorPane.contentView == View(frontend.editorView)
    check frontend.documentTabs.find(gitDiffTabIdentifier(root)) >= 0

  test "file header keyboard navigation visits open buttons in both directions":
    let root = createTempDir("kosmo-diff-open-navigation-", "")
    defer:
      removeDir(root)
    writeFile(root / "first.txt", "first")
    writeFile(root / "second.txt", "second")
    let
      patch = """
diff --git a/first.txt b/first.txt
@@ -1 +1 @@
-old
+new
diff --git a/second.txt b/second.txt
@@ -1 +1 @@
-old
+new
"""
      panel = newKosmoGitDiffPanel(parseGitDiff(patch, root))
      window = newWindow("Diff navigation", frame = rect(0, 0, 600, 400))
    defer:
      panel.close()
      window.close()
    panel.onOpenFile = proc(path: string) =
      discard
    window.setContentView(panel)
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    let first = panel.disclosureButtonForFile(0)
    let second = panel.disclosureButtonForFile(1)
    let openFirst = panel.documentView.viewWithIdentifier("kosmo.gitDiff.openFile.0")
    require openFirst of Button
    require Button(openFirst).enabled
    require window.makeFirstResponder(second)
    require second.performKeyEquivalentInChain(
      KeyEvent(key: keyTab, keyCode: keyTab.ord, modifiers: {kmShift})
    )
    check window.firstResponder == openFirst
    require openFirst.performKeyEquivalentInChain(
      KeyEvent(key: keyTab, keyCode: keyTab.ord, modifiers: {kmShift})
    )
    check window.firstResponder == first
    require first.performKeyEquivalentInChain(
      KeyEvent(key: keyTab, keyCode: keyTab.ord)
    )
    check window.firstResponder == openFirst
    require openFirst.performKeyEquivalentInChain(
      KeyEvent(key: keyTab, keyCode: keyTab.ord)
    )
    check window.firstResponder == second

  test "removing a diff file restores focus from its open button":
    let
      root = createTempDir("kosmo-diff-open-focus-", "")
      path = root / "file.txt"
    defer:
      removeDir(root)
    writeFile(path, "content")
    let
      panel = newKosmoGitDiffPanel(
        parseGitDiff(
          "diff --git a/file.txt b/file.txt\n@@ -1 +1 @@\n-old\n+new\n", root
        )
      )
      window = newWindow("Diff focus", frame = rect(0, 0, 600, 400))
    defer:
      panel.close()
      window.close()
    panel.onOpenFile = proc(path: string) =
      discard
    window.setContentView(panel)
    panel.frame = rect(0, 0, 600, 400)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    discard panel.disclosureButtonForFile(0)
    let button = panel.documentView.viewWithIdentifier("kosmo.gitDiff.openFile.0")
    require button of Button
    require Button(button).enabled
    require window.makeFirstResponder(button)
    panel.displayDiff(parseGitDiff("", root))
    require panel.waitForDiff()
    check window.firstResponder == panel.markdownView.textView()
    check button.superview().isNil

  test "File menu exposes the Git diff action":
    let root = createTempDir("kosmo-git-diff-menu-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "menu.txt", "menu diff\n")
    let
      app = newApplication("Kosmo Diff Menu")
      frontend = newKosmoApplication(app, filePath = root, monitorsGitStatus = false)
    defer:
      frontend.close()
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.frame = rect(0, 0, 1000, 700)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    let item = app.mainMenu()[1].submenu()[KosmoShowGitDiffAction]
    require not item.isNil
    check item.title == "Show Git Diff"
    check item.keyEquivalent().key == keyD
    check item.modifierMask() == shortcutModifiers() + {nimkit.kmShift}
    check not item.target.isNil
    check item.perform(frontend.window)
    require not frontend.gitDiffPanel.isNil
    require frontend.gitDiffPanel.waitForDiff()

    check frontend.documentTabs.selectedIdentifier == gitDiffTabIdentifier(root)
    check frontend.editorPane.contentView == View(frontend.gitDiffPanel)
    check frontend.gitDiffPanel.snapshot.files.len == 1
    let diffTabId = gitDiffTabIdentifier(root)
    require not frontend.documentTabs[diffTabId].isNil
    check frontend.documentTabs[diffTabId].title == "Git Diff · " & root.lastPathPart()
    require frontend.showPipedGitDiff("", root)
    require frontend.gitDiffPanel.waitForDiff()
    require not frontend.documentTabs[diffTabId].isNil
    check frontend.documentTabs[diffTabId].title == "Git Diff · stdin"
    require frontend.showGitDiff()
    require frontend.gitDiffPanel.waitForDiff()
    require not frontend.documentTabs[diffTabId].isNil
    check frontend.documentTabs[diffTabId].title == "Git Diff · " & root.lastPathPart()
    require frontend.showGitDiff(root / "menu.txt")
    require frontend.gitDiffPanel.waitForDiff()
    require not frontend.documentTabs[diffTabId].isNil
    check frontend.documentTabs[diffTabId].title == "Git Diff · menu.txt"
    check frontend.gitDiffPanel.snapshot.scopePath == root / "menu.txt"
    require frontend.showGitDiff()
    require frontend.gitDiffPanel.waitForDiff()
    let
      originalTabCount = frontend.documentTabs.len
      originalPanel = frontend.gitDiffPanel
      expectedStyle = frontend.editorPane.markdownControls.markdownPresentationStyle()
      actualStyle = originalPanel.markdownView.markdownStyle()
    check actualStyle.backgroundColor == expectedStyle.backgroundColor
    check actualStyle.textColor == expectedStyle.textColor
    check actualStyle.headingFontSizes[1] == expectedStyle.bodyFontSize
    check actualStyle.syntaxTokenColors[stcString] ==
      expectedStyle.syntaxTokenColors[stcString]
    check actualStyle.syntaxTokenColors[stcKeyword] ==
      expectedStyle.syntaxTokenColors[stcKeyword]
    app.setAppearance(initAppearance(initMacOSDarkTheme()))
    let darkStyle = frontend.editorPane.markdownControls.markdownPresentationStyle()
    check originalPanel.markdownView.markdownStyle().backgroundColor ==
      darkStyle.backgroundColor
    check originalPanel.markdownView.markdownStyle().headingFontSizes[1] ==
      darkStyle.bodyFontSize
    check originalPanel.markdownView.markdownStyle().syntaxTokenColors[stcString] ==
      darkStyle.syntaxTokenColors[stcString]
    check item.perform(frontend.window)
    check frontend.documentTabs.len == originalTabCount
    check frontend.documentTabs.selectedIdentifier == gitDiffTabIdentifier(root)
    require frontend.gitDiffPanel.waitForDiff()
    let closeItem = app.mainMenu()[1].submenu()[KosmoCloseTabAction]
    check closeItem.perform(frontend.window)
    check frontend.gitDiffPanel.isNil
    check not frontend.window.isClosed()
    check frontend.window.dispatchKeyDown(
      KeyEvent(
        key: keyD, keyCode: keyD.ord, modifiers: shortcutModifiers() + {nimkit.kmShift}
      )
    )
    require not frontend.gitDiffPanel.isNil
    check frontend.documentTabs.len == originalTabCount
    check frontend.documentTabs.selectedIdentifier == gitDiffTabIdentifier(root)
    require frontend.gitDiffPanel.waitForDiff()

    let tabIndex = frontend.documentTabs.find(gitDiffTabIdentifier(root))
    require tabIndex >= 0
    let
      tabBounds = frontend.documentTabs.tabRect(tabIndex)
      dragStart = frontend.documentTabs.pointToWindow(
        initPoint(tabBounds.minX + 30, tabBounds.minY + 12)
      )
      dragEnd = initPoint(
        frontend.window.frame().size.width + 180,
        frontend.window.frame().size.height + 180,
      )
      detachedPanel = frontend.gitDiffPanel
    require frontend.window.mouseDownAt(dragStart)
    require frontend.window.mouseDraggedAt(dragEnd)
    require frontend.window.mouseUpAt(dragEnd)
    require frontend.detachedEditorWindows().len == 1
    let detachedWindow = frontend.detachedEditorWindows()[0]
    app.activateWindow(frontend.window)
    check item.perform(frontend.window)
    check app.keyWindow() == detachedWindow
    check frontend.gitDiffPanel == detachedPanel
    detachedWindow.close()
    check frontend.gitDiffPanel.isNil
    check frontend.detachedEditorWindows().len == 0
    app.activateWindow(frontend.window)
    check item.perform(frontend.window)
    require not frontend.gitDiffPanel.isNil
    check frontend.gitDiffPanel != detachedPanel
    check frontend.documentTabs.selectedIdentifier == gitDiffTabIdentifier(root)
    require frontend.gitDiffPanel.waitForDiff()

  test "Git diff tab participates in control-W pane navigation":
    let root = createTempDir("kosmo-git-diff-pane-", "")
    defer:
      removeDir(root)
    initRepository(root)
    writeFile(root / "pane.txt", "pane diff\n")
    let
      app = newApplication("Kosmo Diff Pane Navigation")
      frontend = newKosmoApplication(app, filePath = root, monitorsGitStatus = false)
    defer:
      frontend.close()
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    require frontend.window.makeFirstResponder(frontend.editorView)
    require frontend.window.sendAction(actionSelector(KosmoSplitVerticalAction))
    frontend.contentView.layoutSubtreeIfNeeded()
    require frontend.editorGroups().len == 2
    require frontend.showGitDiff()
    let groups = frontend.editorGroups()
    var
      diffGroup: KosmoEditorGroup
      otherGroup: KosmoEditorGroup
    for group in groups:
      if group.pane.contentView == View(frontend.gitDiffPanel):
        diffGroup = group
      else:
        otherGroup = group
    require not diffGroup.isNil
    require not otherGroup.isNil
    require frontend.window.makeFirstResponder(
      frontend.gitDiffPanel.markdownView.textView()
    )
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    check frontend.window.firstResponder == otherGroup.editorView

  test "keyboard focus reveals disclosure headings in long diffs":
    let root = createTempDir("kosmo-git-diff-disclosure-focus-", "")
    defer:
      removeDir(root)
    initRepository(root)
    let original = "old value\n" & "context line\n".repeat(160)
    writeFile(root / "aardvark.txt", "unchanged first\n")
    writeFile(root / "first.txt", original)
    writeFile(root / "second.txt", "old second\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(root / "first.txt", original.replace("old value", "new value"))
    writeFile(root / "second.txt", "new second\n")
    let
      window = newWindow("Git Diff Disclosure Focus", frame = rect(0, 0, 600, 280))
      panel = newKosmoGitDiffPanel(root)
    defer:
      panel.close()
      window.close()
    panel.frame = rect(0, 0, 600, 280)
    window.setContentView(panel)
    panel.layoutSubtreeIfNeeded()
    require panel.waitForDiff()
    require panel.snapshot.files.len == 2
    let
      firstDisclosure = panel.disclosureButtonForFile(0)
      secondDisclosure = panel.disclosureButtonForFile(1)
      textView = panel.markdownView.textView()
    require not firstDisclosure.isNil
    require not secondDisclosure.isNil
    check secondDisclosure
      .frame()
      .intersection(panel.documentView.visibleRect()).isEmpty
    window.recalculateKeyViewLoop()
    require window.makeFirstResponder(firstDisclosure)
    require window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    check window.firstResponderIs(secondDisclosure)
    check not secondDisclosure
      .frame()
      .intersection(panel.documentView.visibleRect()).isEmpty
    writeFile(root / "aardvark.txt", "new first\n")
    panel.refresh()
    require panel.waitForDiff()
    check window.firstResponderIs(secondDisclosure)
    require panel.snapshot.files.len == 3
    check panel.snapshot.files[0].path == "aardvark.txt"
    let newFirstDisclosure = panel.disclosureButtonForFile(0)
    require not newFirstDisclosure.isNil
    require window.makeFirstResponder(textView)
    window.recalculateKeyViewLoop()
    require window.dispatchKeyDown(KeyEvent(key: keyTab, keyCode: keyTab.ord))
    check window.firstResponderIs(newFirstDisclosure)

suite "Kosmo scoped Git diff":
  test "file and folder scopes survive manual refreshes":
    let root = createTempDir("kosmo-scoped-diff-", "")
    defer:
      removeDir(root)
    initRepository(root)
    createDir(root / "folder")
    createDir(root / "folder-other")
    writeFile(root / "folder" / "one.txt", "old\n")
    writeFile(root / "folder-other" / "other.txt", "old\n")
    git(root, "add", ".")
    git(root, "commit", "-qm", "Initial")
    writeFile(root / "folder" / "one.txt", "new\n")
    writeFile(root / "folder-other" / "other.txt", "new\n")
    let panel = newKosmoGitDiffPanel(root, scopePath = root / "folder")
    defer:
      panel.close()
    require panel.waitForDiff()
    check panel.snapshot.scopePath == root / "folder"
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "folder/one.txt"
    writeFile(root / "folder" / "untracked.txt", "added\n")
    panel.refresh()
    require panel.waitForDiff()
    check panel.snapshot.files.len == 2
    panel.displayRepositoryDiff(root, root / "folder" / "one.txt")
    require panel.waitForDiff()
    require panel.snapshot.files.len == 1
    removeFile(root / "folder" / "one.txt")
    panel.refresh()
    require panel.waitForDiff()
    require panel.snapshot.files.len == 1
    check panel.snapshot.files[0].path == "folder/one.txt"
    require panel.requestFilePatch(0)
    require panel.waitForDiff()
    check panel.snapshot.files[0].deletions == 1
    panel.displayRepositoryDiff(root)
    require panel.waitForDiff()
    check panel.snapshot.files.len == 3

suite "Kosmo editor repository diff":
  test "different projects keep independent detached Git diff viewers":
    let
      workspace = createTempDir("kosmo-independent-diff-viewers-", "")
      first = workspace / "first"
      second = workspace / "second"
    defer:
      removeDir(workspace)
    for root in [first, second]:
      createDir(root)
      initRepository(root)
      writeFile(root / "source.txt", root.lastPathPart() & "\n")
    let
      app = newApplication("Independent Git Diff Viewers")
      frontend = newKosmoApplication(app, first)
    defer:
      frontend.close()
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.frame = rect(0, 0, 1000, 700)
    frontend.contentView.layoutSubtreeIfNeeded()
    require frontend.openPath(second)

    let
      firstPanel = frontend.showEditorRepositoryDiff(first / "source.txt")
      firstWindow = frontend.detachDiffViewer(firstPanel, 0)
      secondPanel = frontend.showEditorRepositoryDiff(second / "source.txt")
    check secondPanel != firstPanel
    check sameFile(firstPanel.snapshot.rootPath, first)
    check sameFile(secondPanel.snapshot.rootPath, second)
    let secondWindow = frontend.detachDiffViewer(secondPanel, 900)
    require frontend.detachedEditorWindows().len == 2

    firstPanel.autoRefreshSwitch.on = true
    secondPanel.autoRefreshSwitch.on = true
    require firstPanel.autoRefreshSwitch.on and secondPanel.autoRefreshSwitch.on
    require frontend.fileTree.workspaceFiles.waitForFiles()
    let
      firstReads = firstPanel.repositoryReadCount()
      secondReads = secondPanel.repositoryReadCount()
    writeFile(first / "new.txt", "first update\n")
    writeFile(second / "new.txt", "second update\n")
    emit frontend.fileTree.workspaceFiles.workspaceRepositoryDidChange()
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while getMonoTime() < deadline:
      if firstPanel.repositoryReadCount() > firstReads and
          secondPanel.repositoryReadCount() > secondReads and
          firstPanel.snapshot.files.len == 2 and secondPanel.snapshot.files.len == 2:
        break
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      emit frontend.fileTree.workspaceFiles.workspacePulse()
      sleep(1)
    check firstPanel.repositoryReadCount() > firstReads
    check secondPanel.repositoryReadCount() > secondReads
    check firstPanel.snapshot.errorMessage == ""
    check secondPanel.snapshot.errorMessage == ""
    require firstPanel.snapshot.files.len == 2
    require secondPanel.snapshot.files.len == 2
    require firstPanel.waitForDiff()
    require secondPanel.waitForDiff()
    firstPanel.autoRefreshSwitch.on = false
    secondPanel.autoRefreshSwitch.on = false

    check frontend.showEditorRepositoryDiff(first / "source.txt") == firstPanel
    check app.keyWindow() == firstWindow
    check sameFile(secondPanel.snapshot.rootPath, second)
    check frontend.showEditorRepositoryDiff(second / "source.txt") == secondPanel
    check app.keyWindow() == secondWindow
    require frontend.showGitDiff()
    check frontend.gitDiffPanel == secondPanel
    require secondPanel.waitForDiff()
    check sameFile(secondPanel.snapshot.rootPath, second)

    require frontend.showGitDiff(first / "source.txt")
    check frontend.gitDiffPanel == firstPanel
    require firstPanel.waitForDiff()
    check firstPanel.snapshot.scopePath == first / "source.txt"
    check secondPanel.snapshot.scopePath.len == 0
    firstWindow.close()
    check frontend.detachedEditorWindows().len == 1
    check frontend.gitDiffPanel == secondPanel
    check frontend.showEditorRepositoryDiff(second / "source.txt") == secondPanel
    check app.keyWindow() == secondWindow
    let reopened = frontend.showEditorRepositoryDiff(first / "source.txt")
    check reopened != firstPanel
    check reopened != secondPanel
    check sameFile(secondPanel.snapshot.rootPath, second)

  test "diff shortcut finds the nearest repository of the selected editor file":
    let workspace = createTempDir("kosmo-active-repository-", "")
    defer:
      removeDir(workspace)
    let
      first = workspace / "first"
      second = workspace / "second"
      nested = second / "nested"
      linked = workspace / "linked"
    for root in [first, second, nested, linked]:
      createDir(root)
      initRepository(root)
      createDir(root / "src")
      writeFile(root / "src" / "file.txt", "file\n")
      writeFile(root / "sibling.txt", "sibling\n")
    writeFile(second / ".git" / "info" / "exclude", "nested/\n")
    git(linked, "init", "-q", "--separate-git-dir", workspace / "metadata")
    require fileExists(linked / ".git")
    let
      app = newApplication("Active Repository Diff")
      frontend = newKosmoApplication(app, first, monitorsGitStatus = false)
    defer:
      frontend.close()
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    app.activateWindow(frontend.window)
    require frontend.openPath(second)
    for root in [second, first, nested, linked]:
      require frontend.openPath(root / "src" / "file.txt")
      require frontend.window.makeFirstResponder(frontend.editorView)
      require frontend.window.dispatchKeyDown(
        KeyEvent(
          key: keyD,
          keyCode: keyD.ord,
          modifiers: shortcutModifiers() + {nimkit.kmShift},
        )
      )
      require not frontend.gitDiffPanel.isNil
      require frontend.gitDiffPanel.waitForDiff()
      check sameFile(frontend.gitDiffPanel.snapshot.rootPath, root)
      check frontend.gitDiffPanel.snapshot.scopePath.len == 0
      var siblingIncluded = false
      for file in frontend.gitDiffPanel.snapshot.files:
        if file.path == "sibling.txt":
          siblingIncluded = true
      checkpoint "root=" & root & " snapshotRoot=" &
        frontend.gitDiffPanel.snapshot.rootPath & " scope=" &
        frontend.gitDiffPanel.snapshot.scopePath & " error=" &
        frontend.gitDiffPanel.snapshot.errorMessage & " files=" &
        $frontend.gitDiffPanel.snapshot.files & " reads=" &
        $frontend.gitDiffPanel.repositoryReadCount()
      check siblingIncluded
      let tab = frontend.documentTabs[gitDiffTabIdentifier(root)]
      require not tab.isNil
      check tab.title == "Git Diff · " & root.lastPathPart()
