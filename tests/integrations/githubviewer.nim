import std/[json, monotimes, os, sequtils, strutils, tempfiles, times, unittest]
import sigils/threads
import merenda/nimkit
import merenda/nimkit/app/diagnostics
import merenda/foundation/mainthreadwork
import merenda/services/git/processes
import merenda/kosmo/kosmo

proc headingDisclosure(panel: KosmoGitHubPanel, title: string): Button =
  for subview in panel.markdownView.textView().subviews():
    if subview of Button and subview.accessibilityRole() == arDisclosureButton and
        subview.accessibilityLabel() == title:
      return Button(subview)

proc mergeButton(
    panel: KosmoGitHubPanel, number: int, mergeMethod: GitHubMergeMethod
): Button =
  let identifier = "kosmo.github.merge." & $number & "." & $mergeMethod
  for view in panel.markdownView.textView().subviews():
    if view of Button and view.accessibilityIdentifier() == identifier:
      return Button(view)

proc buttonWithTitle(view: View, title: string): Button =
  if view of Button and Button(view).title == title:
    return Button(view)
  for child in view.subviews():
    result = child.buttonWithTitle(title)
    if not result.isNil:
      return

proc waitForMarker(path: string): bool =
  let deadline = getMonoTime() + initDuration(seconds = 10)
  while getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    discard drainMainThreadWork()
    if fileExists(path):
      return true
    sleep(1)

when defined(posix):
  template withGitHubLoginProfile(root: untyped, body: untyped) =
    block:
      when defined(macosx):
        let loginShell = findExe("zsh")
      else:
        let loginShell = findExe("bash")
      if loginShell.len == 0:
        skip()
      else:
        let root = createTempDir("kosmo-github-login 'quoted' $(touch INJECTED)-", "")
        var previousEnvironment: seq[tuple[name, value: string, existed: bool]]
        for name in ["SHELL", "PATH", "HOME", "ZDOTDIR"]:
          previousEnvironment.add (name, getEnv(name), existsEnv(name))
        defer:
          for variable in previousEnvironment:
            if variable.existed:
              putEnv(variable.name, variable.value)
            else:
              delEnv(variable.name)
          removeDir(root)
        let bin = root / "profile bin"
        createDir(bin)
        createSymlink(getAppFilename(), bin / "gh")
        let profile =
          "export PATH=" & quoteShell(bin & ":/usr/bin:/bin") & "\n" &
          "export GH_REPO=wrong/project GH_PROMPT_DISABLED=0 GH_PAGER=less\n" & "cd /\n"
        putEnv("SHELL", absolutePath(loginShell))
        when defined(macosx):
          putEnv("ZDOTDIR", root)
          writeFile(root / ".zprofile", profile)
        else:
          writeFile(root / ".bash_profile", profile)
        putEnv("HOME", root)
        putEnv("PATH", "/usr/bin:/bin")
        body

suite "GitHub CLI document integration":
  when defined(posix):
    test "desktop launches find gh in the login profile and retain project settings":
      withGitHubLoginProfile(root):
        writeFile(root / "github-test-mode", "success")
        let snapshot = readGitHubSnapshot(root, ghsClosed, {ghikPullRequest})
        check snapshot.errors[ghikPullRequest] == ""
        require snapshot.items.len == 1
        check snapshot.items[0].title == "pr closed"
        let request = parseJson(readFile(root / "pr-request.json"))
        check request["root"].getStr() == expandFilename(root)
        check request["repoOverride"].getStr() == ""
        check request["promptDisabled"].getStr() == "1"
        check request["pager"].getStr() == "cat"
        check request["args"][0].getStr() == "api"
        check "state=closed" in request["args"][1].getStr()
        check not fileExists(root / "INJECTED")

    test "login-shell gh commands remain cancellable and are reaped":
      withGitHubLoginProfile(root):
        writeFile(root / "github-test-mode", "block")
        let before = processResourceUsage()
        let panel = newKosmoGitHubPanel(root)
        defer:
          panel.close()
        require waitForMarker(root / "github-started")
        panel.close()
        check panel.closed
        when defined(macosx) or defined(linux):
          check processResourceUsage().childProcesses == before.childProcesses
        let snapshot =
          readGitHubSnapshot(root, kinds = {ghikIssue}, timeoutMilliseconds = 1000)
        check snapshot.errors[ghikIssue] == "GitHub CLI timed out"
        when defined(macosx) or defined(linux):
          check processResourceUsage().childProcesses == before.childProcesses

  test "project cwd, JSON fields, state, and kind reach gh as separate arguments":
    let root = createTempDir("kosmo-github-project with spaces-", "")
    let hadRepoOverride = existsEnv("GH_REPO")
    let previousRepoOverride = getEnv("GH_REPO")
    defer:
      if hadRepoOverride:
        putEnv("GH_REPO", previousRepoOverride)
      else:
        delEnv("GH_REPO")
      removeDir(root)
    putEnv("GH_REPO", "another/project")
    writeFile(root / "github-test-mode", "success")
    let snapshot = readGitHubSnapshot(
      root,
      ghsClosed,
      {ghikPullRequest},
      itemLimit = 1,
      executable = getAppFilename(),
      openPullRequests = @[9],
    )
    check snapshot.errors[ghikPullRequest] == ""
    check snapshot.items.len == 1
    check snapshot.limitReached == {ghikPullRequest}
    check not fileExists(root / "issue-request.json")
    let request = parseJson(readFile(root / "pr-request.json"))
    check request["root"].getStr() == expandFilename(root)
    check request["promptDisabled"].getStr() == "1"
    check request["repoOverride"].getStr() == ""
    check request["args"][0].getStr() == "api"
    check "state=closed" in request["args"][1].getStr()
    check "per_page=100" in request["args"][1].getStr()
    require snapshot.items[0].jobs.len == 1
    check snapshot.items[0].jobs[0].state == ghjsRunning
    check snapshot.items[0].jobs[0].workflow == "CI"
    check snapshot.items[0].reviewActivity == "1 approved"

  test "partial failures, bad JSON, missing gh, and authentication errors are snapshots":
    let root = createTempDir("kosmo-github-errors-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "partial")
    let partial = readGitHubSnapshot(root, executable = getAppFilename())
    check partial.items.len == 1
    check partial.items[0].kind == ghikPullRequest
    check partial.errors[ghikIssue] == "Issues are disabled for this repository"
    for mode in ["invalid", "auth", "large"]:
      writeFile(root / "github-test-mode", mode)
      let failed = readGitHubSnapshot(
        root, kinds = {ghikIssue}, executable = getAppFilename(), maxOutputBytes = 4096
      )
      check failed.items.len == 0
      check failed.errors[ghikIssue].len > 0
    let beforeDirectory = getCurrentDir()
    let beforeResources = processResourceUsage()
    let missing =
      readGitHubSnapshot(root, kinds = {ghikIssue}, executable = root / "absent-gh")
    check missing.errors[ghikIssue].len > 0
    check getCurrentDir() == beforeDirectory
    when defined(macosx) or defined(linux):
      check processResourceUsage().fileDescriptors == beforeResources.fileDescriptors

  test "rate limits stop subsequent requests in a refresh":
    let root = createTempDir("kosmo-github-rate-limit-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "rate-limit")
    let snapshot = readGitHubSnapshot(root, executable = getAppFilename())
    check snapshot.errors[ghikIssue] == "API rate limit exceeded"
    check snapshot.errors[ghikPullRequest] == "API rate limit exceeded"
    check readFile(root / "issue-request-count") == "1"
    check not fileExists(root / "pr-request-count")

  test "REST pagination skips pull requests in issue pages and collects check runs":
    let root = createTempDir("kosmo-github-pages-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "pages")
    let snapshot = readGitHubSnapshot(
      root, itemLimit = 10, executable = getAppFilename(), openPullRequests = @[9]
    )
    check snapshot.errors[ghikIssue] == ""
    check snapshot.errors[ghikPullRequest] == ""
    require snapshot.items.len == 2
    check snapshot.items[0].kind == ghikIssue
    check snapshot.items[0].number == 101
    require snapshot.items[1].jobs.len == 101
    check snapshot.items[1].jobs[100].state == ghjsPassed
    check parseInt(readFile(root / "issue-request-count")) == 2
    check parseInt(readFile(root / "checks-request-count")) == 3

  test "review activity includes later pages and latest reviewer decisions":
    let root = createTempDir("kosmo-github-review-pages-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "reviews-pages")
    let snapshot = readGitHubSnapshot(
      root,
      kinds = {ghikPullRequest},
      executable = getAppFilename(),
      openPullRequests = @[9],
    )
    require snapshot.items.len == 1
    check snapshot.items[0].reviewActivity == "99 approved · 1 requested changes"
    check readFile(root / "reviews-request-count") == "2"

  test "REST check failures preserve other commit statuses":
    let root = createTempDir("kosmo-github-check-error-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "checks-error")
    let snapshot = readGitHubSnapshot(
      root,
      kinds = {ghikPullRequest},
      executable = getAppFilename(),
      openPullRequests = @[9],
    )
    require snapshot.items.len == 1
    check snapshot.items[0].jobsError == "Checks permission denied"
    require snapshot.items[0].jobs.len == 1
    check snapshot.items[0].jobs[0].name == "external"
    check "Some checks could not be loaded" in snapshot.gitHubMarkdown()

  test "PR merge buttons confirm the selected method, show errors, and refresh":
    let root = createTempDir("kosmo-github-merge-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "success")
    writeFile(
      root / "pr-response.json",
      $(
        %*[
          {
            "number": 9,
            "title": "Open PR",
            "state": "OPEN",
            "url": "https://github.example.com/team/project/pull/9",
            "baseRefName": "main",
          },
          {
            "number": 10,
            "title": "Draft PR",
            "state": "OPEN",
            "isDraft": true,
            "url": "https://github.example.com/team/project/pull/10",
          },
        ]
      ),
    )
    let
      app = newApplication("GitHub merge test")
      window = newWindow("GitHub", frame = rect(0, 0, 640, 540))
      panel = newKosmoGitHubPanel(root, executable = getAppFilename())
    defer:
      panel.close()
      window.close()
    window.setContentView(panel)
    app.addWindow(window)
    panel.layoutSubtreeIfNeeded()
    panel.selectFilter(ghsAll, {ghikPullRequest})
    require panel.waitForGitHub()
    require panel.markdownView.waitForMarkdownLayout()
    check panel.mergeButton(9, GitHubMergeMethod.Merge).isNil
    for title in ["#9 Open PR", "#10 Draft PR"]:
      let heading = panel.headingDisclosure(title)
      require not heading.isNil
      require heading.accessibilityPerformAction(AccessibilityActionExpand)
      require panel.waitForGitHub()
      require panel.markdownView.waitForMarkdownLayout()
    check panel.mergeButton(10, GitHubMergeMethod.Merge).isNil
    let cancelMerge = panel.mergeButton(9, GitHubMergeMethod.Merge)
    require not cancelMerge.isNil
    require cancelMerge.sendAction()
    require not app.modalSession().isNil
    let cancel = app.modalSession().window.contentView().buttonWithTitle("Cancel")
    require not cancel.isNil
    require cancel.sendAction()
    check app.modalSession().isNil
    check not fileExists(root / "merge-request.json")

    let status = panel.subviews().findIt(
        it.accessibilityIdentifier() == "kosmo.github.mergeStatus"
      )
    require status >= 0
    let statusLabel = Label(panel.subviews()[status])
    let choices = [
      (GitHubMergeMethod.Merge, "Create a merge commit"),
      (GitHubMergeMethod.Squash, "Squash and merge"),
      (GitHubMergeMethod.Rebase, "Rebase and merge"),
    ]
    for attempt in 0 .. 3:
      let (mergeMethod, title) = choices[min(attempt, choices.high)]
      if attempt == 2:
        writeFile(root / "github-merge-error", "Required checks are pending")
      let button = panel.mergeButton(9, mergeMethod)
      require not button.isNil
      check button.title == title
      check button.frame().size.width > 0
      require button.sendAction()
      require not app.modalSession().isNil
      let confirm = app.modalSession().window.contentView().buttonWithTitle(title)
      require not confirm.isNil
      require confirm.sendAction()
      check not button.enabled
      require panel.waitForGitHub()
      require panel.markdownView.waitForMarkdownLayout()
      let request = parseJson(readFile(root / "merge-request.json"))
      check request ==
        %(
          @[
            "api",
            "repos/team/project/pulls/9/merge",
            "--hostname",
            "github.example.com",
            "--method",
            "PUT",
            "--raw-field",
            "merge_method=" & $mergeMethod,
            "--raw-field",
            "sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          ]
        )
      if attempt == 2:
        check "Required checks are pending" in statusLabel.text
        check not panel.mergeButton(9, mergeMethod).isNil
        removeFile(root / "github-merge-error")
      else:
        check statusLabel.text == "Merged pull request #9."
        check panel.snapshot.items[0].state == "MERGED"
        check panel.mergeButton(9, mergeMethod).isNil
        if attempt < 2:
          removeFile(root / "github-merged-pr")
          panel.refresh()
          require panel.waitForGitHub()
          require panel.markdownView.waitForMarkdownLayout()

  test "timed out gh commands are terminated and reaped":
    let root = createTempDir("kosmo-github-timeout-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "block")
    let before = processResourceUsage()
    let snapshot = readGitHubSnapshot(
      root,
      kinds = {ghikIssue},
      executable = getAppFilename(),
      timeoutMilliseconds = 200,
    )
    check snapshot.errors[ghikIssue] == "GitHub CLI timed out"
    when defined(macosx) or defined(linux):
      check processResourceUsage().childProcesses == before.childProcesses

  test "filter changes cancel stale reads and closing reaps an active gh":
    let root = createTempDir("kosmo-github-cancel-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "block")
    let panel = newKosmoGitHubPanel(root, executable = getAppFilename())
    defer:
      panel.close()
    require waitForMarker(root / "github-started")
    panel.autoRefreshSwitch.on = true
    panel.scheduleRepositoryRefresh()
    check not panel.pollRepositoryRefresh()
    check readFile(root / "issue-request-count") == "1"
    writeFile(root / "github-test-mode", "success")
    panel.selectFilter(ghsClosed, {ghikPullRequest})
    require panel.waitForGitHub()
    check panel.snapshot.state == ghsClosed
    check panel.snapshot.kinds == {ghikPullRequest}
    require panel.snapshot.items.len == 1
    check panel.snapshot.items[0].title == "pr closed"
    check panel.refreshButton.enabled
    writeFile(root / "github-test-mode", "empty")
    require panel.refreshButton.tryToPerform(
      performClick(), DynamicAgent(panel.refreshButton)
    )
    require panel.waitForGitHub()
    check panel.snapshot.items.len == 0
    removeFile(root / "github-started")
    let before = processResourceUsage()
    writeFile(root / "github-test-mode", "block")
    panel.refresh()
    require waitForMarker(root / "github-started")
    panel.close()
    check panel.closed
    check not panel.loading
    when defined(macosx) or defined(linux):
      check processResourceUsage().childProcesses == before.childProcesses

  test "refresh retains section folds across renamed and reordered PRs":
    let
      root = createTempDir("kosmo-github-folds-", "")
      otherRoot = createTempDir("kosmo-github-other-project-", "")
    defer:
      removeDir(root)
      removeDir(otherRoot)
    writeFile(root / "github-test-mode", "success")
    writeFile(otherRoot / "github-test-mode", "success")
    writeFile(
      root / "pr-response.json",
      $(
        %*[
          {
            "number": 9,
            "title": "First PR",
            "body": "first body",
            "state": "OPEN",
            "url": "https://github.com/o/r/pull/9",
          },
          {
            "number": 10,
            "title": "Second PR",
            "body": "second body",
            "state": "OPEN",
            "url": "https://github.com/o/r/pull/10",
          },
        ]
      ),
    )
    let panel = newKosmoGitHubPanel(root, executable = getAppFilename())
    defer:
      panel.close()
    require panel.waitForGitHub()
    let
      first = panel.headingDisclosure("#9 First PR")
      second = panel.headingDisclosure("#10 Second PR")
      group = panel.headingDisclosure("Pull Requests (2)")
    require not first.isNil
    require not second.isNil
    require not group.isNil
    check first.accessibilityValue() == "collapsed"
    check second.accessibilityValue() == "collapsed"
    check group.accessibilityValue() == "expanded"
    require first.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForGitHub()
    require first.accessibilityPerformAction(AccessibilityActionCollapse)
    require panel.waitForGitHub()
    require second.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForGitHub()
    require group.accessibilityPerformAction(AccessibilityActionCollapse)
    require panel.waitForGitHub()
    writeFile(
      root / "pr-response.json",
      $(
        %*[
          {
            "number": 11,
            "title": "New PR",
            "body": "new body",
            "state": "OPEN",
            "url": "https://github.com/o/r/pull/11",
          },
          {
            "number": 10,
            "title": "Renamed second",
            "body": "second updated",
            "state": "OPEN",
            "url": "https://github.com/o/r/pull/10",
          },
          {
            "number": 9,
            "title": "Renamed first",
            "body": "first updated",
            "state": "OPEN",
            "url": "https://github.com/o/r/pull/9",
          },
        ]
      ),
    )
    panel.refresh()
    require panel.waitForGitHub()
    let refreshedGroup = panel.headingDisclosure("Pull Requests (3)")
    require not refreshedGroup.isNil
    check refreshedGroup.accessibilityValue() == "collapsed"
    check "Renamed first" notin panel.markdownView.textStorage().stringValue()
    check "issue open" in panel.markdownView.textStorage().stringValue()
    require refreshedGroup.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForGitHub()
    let
      renamedFirst = panel.headingDisclosure("#9 Renamed first")
      renamedSecond = panel.headingDisclosure("#10 Renamed second")
      newPR = panel.headingDisclosure("#11 New PR")
    require not renamedFirst.isNil
    require not renamedSecond.isNil
    require not newPR.isNil
    check renamedFirst.accessibilityValue() == "collapsed"
    check renamedSecond.accessibilityValue() == "expanded"
    check newPR.accessibilityValue() == "collapsed"
    check "first updated" notin panel.markdownView.textStorage().stringValue()
    check "second updated" in panel.markdownView.textStorage().stringValue()
    check "new body" notin panel.markdownView.textStorage().stringValue()
    panel.selectFilter(ghsOpen, {ghikIssue})
    require panel.waitForGitHub()
    panel.selectFilter(ghsOpen, {ghikIssue, ghikPullRequest})
    require panel.waitForGitHub()
    check panel.headingDisclosure("#9 Renamed first").accessibilityValue() == "collapsed"
    panel.displayRepository(otherRoot)
    require panel.waitForGitHub()
    let otherFirst = panel.headingDisclosure("#9 pr open")
    require not otherFirst.isNil
    check otherFirst.accessibilityValue() == "collapsed"
    check panel.headingDisclosure("Pull Requests (1)").accessibilityValue() == "expanded"

  test "automatic refresh polls remote job changes and stops when disabled":
    let root = createTempDir("kosmo-github-periodic-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "success")
    let panel = newKosmoGitHubPanel(
      root, executable = getAppFilename(), refreshIntervalMilliseconds = 80
    )
    defer:
      panel.close()
    require panel.waitForGitHub()
    require panel.snapshot.items.len == 2
    check panel.snapshot.items[1].jobsPending
    check not fileExists(root / "checks-request-count")
    let pr = panel.headingDisclosure("#9 pr open")
    require not pr.isNil
    require pr.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForGitHub()
    require panel.snapshot.items[1].jobs.len == 1
    check panel.snapshot.items[1].jobs[0].state == ghjsRunning
    let checksBeforeCollapse = parseInt(readFile(root / "checks-request-count"))
    let expandedPr = panel.headingDisclosure("#9 pr open")
    require not expandedPr.isNil
    require expandedPr.accessibilityPerformAction(AccessibilityActionCollapse)
    require panel.waitForGitHub()
    check not panel.autoRefreshSwitch.on
    require panel.autoRefreshSwitch.tryToPerform(
      performClick(), DynamicAgent(panel.autoRefreshSwitch)
    )
    check panel.autoRefreshSwitch.on
    writeFile(root / "github-job-state", "SUCCESS")
    panel.refresh()
    require panel.waitForGitHub()
    check parseInt(readFile(root / "checks-request-count")) == checksBeforeCollapse
    let reopened = panel.headingDisclosure("#9 pr open")
    require reopened.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForGitHub()
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while getMonoTime() < deadline and
        panel.snapshot.items[1].jobs[0].state != ghjsPassed:
      discard panel.pollRepositoryRefresh()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      sleep(1)
    check panel.snapshot.items[1].jobs[0].state == ghjsPassed
    let pullSection = panel.headingDisclosure("Pull Requests (1)")
    require pullSection.accessibilityPerformAction(AccessibilityActionCollapse)
    require panel.waitForGitHub()
    let checksWhileHidden = parseInt(readFile(root / "checks-request-count"))
    panel.refresh()
    require panel.waitForGitHub()
    check parseInt(readFile(root / "checks-request-count")) == checksWhileHidden
    let closedSection = panel.headingDisclosure("Pull Requests (1)")
    require closedSection.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForGitHub()
    require panel.autoRefreshSwitch.tryToPerform(
      performClick(), DynamicAgent(panel.autoRefreshSwitch)
    )
    require panel.waitForGitHub()
    check "1 passed" in panel.markdownView.markdown()
    let refreshedPR = panel.headingDisclosure("#9 pr open")
    require not refreshedPR.isNil
    check refreshedPR.accessibilityValue() == "expanded"
    require panel.waitForGitHub()
    check "1 passed" in panel.markdownView.textStorage().stringValue()
    let reads = readFile(root / "pr-request-count")
    writeFile(root / "github-job-state", "FAILURE")
    let disabledDeadline = getMonoTime() + initDuration(milliseconds = 200)
    while getMonoTime() < disabledDeadline:
      check not panel.pollRepositoryRefresh()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      sleep(1)
    check readFile(root / "pr-request-count") == reads
    check panel.snapshot.items[1].jobs[0].state == ghjsPassed
    panel.close()
    check not panel.pollRepositoryRefresh()

  test "workspace refresh notifications coalesce and disabling clears pending work":
    let root = createTempDir("kosmo-github-debounce-", "")
    defer:
      removeDir(root)
    writeFile(root / "github-test-mode", "success")
    let panel = newKosmoGitHubPanel(root, executable = getAppFilename())
    defer:
      panel.close()
    require panel.waitForGitHub()
    let reads = parseInt(readFile(root / "pr-request-count"))
    let pr = panel.headingDisclosure("#9 pr open")
    require pr.accessibilityPerformAction(AccessibilityActionExpand)
    require panel.waitForGitHub()
    check parseInt(readFile(root / "pr-request-count")) == reads
    writeFile(root / "github-job-state", "FAILURE")
    panel.autoRefreshSwitch.on = true
    for index in 0 ..< 8:
      panel.scheduleRepositoryRefresh()
    check not panel.pollRepositoryRefresh()
    require panel.waitForGitHub()
    check parseInt(readFile(root / "pr-request-count")) == reads + 1
    require panel.snapshot.items.len == 2
    check panel.snapshot.items[1].jobs[0].state == ghjsFailed
    panel.scheduleRepositoryRefresh()
    let debounceDeadline = getMonoTime() + initDuration(milliseconds = 450)
    while getMonoTime() < debounceDeadline:
      check not panel.pollRepositoryRefresh()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      sleep(1)
    require panel.autoRefreshSwitch.tryToPerform(
      performClick(), DynamicAgent(panel.autoRefreshSwitch)
    )
    check not panel.pollRepositoryRefresh()
    require panel.waitForGitHub()
    check parseInt(readFile(root / "pr-request-count")) == reads + 1

  when defined(posix):
    test "menu and shortcut open each project root in its own reusable tab":
      let root = createTempDir("kosmo-github-menu-", "")
      let project = root / "workspace"
      let otherRoot = root / "second-project"
      let previousPath = getEnv("PATH")
      let previousShell = getEnv("SHELL")
      let hadShell = existsEnv("SHELL")
      defer:
        putEnv("PATH", previousPath)
        if hadShell:
          putEnv("SHELL", previousShell)
        else:
          delEnv("SHELL")
        removeDir(root)
      for path in [project, otherRoot]:
        createDir(path)
      for path in [root, otherRoot]:
        require runGitCommand(path, ["init", "-q"]).exitCode == 0
        writeFile(path / "github-test-mode", "success")
      let sourcePath = project / "source.txt"
      writeFile(sourcePath, "first project")
      createSymlink(getAppFilename(), root / "gh")
      # Keep this menu test independent of the developer's login profile.
      let shell = root / "shell"
      writeFile(shell, "#!/bin/sh\nshift\nexec /bin/sh \"$@\"\n")
      setFilePermissions(shell, {fpUserRead, fpUserWrite, fpUserExec})
      putEnv("SHELL", shell)
      putEnv("PATH", root & PathSep & previousPath)
      let app = newApplication("GitHub menu")
      let frontend =
        newKosmoApplication(app, filePath = project, monitorsGitStatus = false)
      defer:
        frontend.close()
      app.addWindow(frontend.window)
      frontend.window.setContentView(frontend.contentView)
      app.activateWindow(frontend.window)
      let item = app.mainMenu()[1].submenu()[KosmoShowGitHubAction]
      require not item.isNil
      require item.perform(frontend.window)
      let panel = frontend.gitHubPanel
      require not panel.isNil
      require panel.waitForGitHub()
      check panel.snapshot.rootPath == root
      check panel.snapshot.items.len == 2
      check frontend.documentTabs.selectedIdentifier == gitHubTabIdentifier(root)
      require frontend.showGitHub(root)
      check frontend.gitHubPanel == panel
      require panel.waitForGitHub()
      let shortcut = KeyEvent(
        key: keyH, keyCode: keyH.ord, modifiers: shortcutModifiers() + {nimkit.kmShift}
      )
      require frontend.openPath(otherRoot)
      require frontend.openPath(sourcePath)
      require frontend.fileTree.selectItemWithIdentifier(otherRoot)
      require frontend.window.makeFirstResponder(frontend.fileTree)
      require frontend.window.dispatchKeyDown(shortcut)
      # Another root opens beside the first project's tab instead of replacing it.
      let otherPanel = frontend.gitHubPanel
      require not otherPanel.isNil
      check otherPanel != panel
      require otherPanel.waitForGitHub()
      check otherPanel.snapshot.rootPath == otherRoot
      check otherPanel.snapshot.items.len == 2
      check frontend.documentTabs.selectedIdentifier == gitHubTabIdentifier(otherRoot)
      check not panel.closed
      check panel.snapshot.rootPath == root
      require app.performMenuKeyEquivalent(shortcut)
      check frontend.gitHubPanel == otherPanel
      require otherPanel.waitForGitHub()
      check otherPanel.snapshot.rootPath == otherRoot
      require frontend.openPath(sourcePath)
      require frontend.window.makeFirstResponder(frontend.editorView)
      require frontend.window.dispatchKeyDown(shortcut)
      check frontend.gitHubPanel == panel
      check frontend.documentTabs.selectedIdentifier == gitHubTabIdentifier(root)
      require panel.waitForGitHub()
      check panel.snapshot.rootPath == root
      check otherPanel.snapshot.rootPath == otherRoot
      let pr = panel.headingDisclosure("#9 pr open")
      require not pr.isNil
      require pr.accessibilityPerformAction(AccessibilityActionExpand)
      require panel.waitForGitHub()
      require panel.autoRefreshSwitch.tryToPerform(
        performClick(), DynamicAgent(panel.autoRefreshSwitch)
      )
      writeFile(root / "github-job-state", "SUCCESS")
      let automaticDeadline = getMonoTime() + initDuration(seconds = 10)
      while getMonoTime() < automaticDeadline and
          panel.snapshot.items[1].jobs[0].state != ghjsPassed:
        discard getCurrentSigilThread().pollAll(NonBlocking)
        discard drainMainThreadWork()
        sleep(1)
      check panel.snapshot.items[1].jobs[0].state == ghjsPassed
      require panel.autoRefreshSwitch.tryToPerform(
        performClick(), DynamicAgent(panel.autoRefreshSwitch)
      )
      require panel.waitForGitHub()
      app.setAppearance(initAppearance(initMacOSDarkTheme()))
      let expectedStyle =
        frontend.editorPane.markdownControls.markdownPresentationStyle()
      check panel.markdownView.markdownStyle().backgroundColor ==
        expectedStyle.backgroundColor
      check panel.markdownView.markdownStyle().textColor == expectedStyle.textColor
      let closeItem = app.mainMenu()[1].submenu()[KosmoCloseTabAction]
      require closeItem.perform(frontend.window)
      check panel.closed
      check frontend.gitHubPanel == otherPanel
      require frontend.documentTabs.closeTab(gitHubTabIdentifier(otherRoot))
      check otherPanel.closed
      check frontend.gitHubPanel.isNil
