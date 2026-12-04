## Repeated workspace and terminal lifetimes, including worker and native handles.
import std/[atomics, monotimes, os, strutils, tempfiles, times, unittest]
import sigils/[core, threadProxies, threads]
import threading/smartptrs
import merenda/nimkit
import merenda/nimkit/app/diagnostics
import merenda/foundation/backgroundworkers
import merenda/services/git/processes
import merenda/kosmo/kosmo
import merenda/services/filesystem/workspacefiles

type
  GitSettlementControl = object
    cancelled, finished: Atomic[bool]
    timedOut: bool

  GitSettlementWorker = ref object of AgentActor

proc runBoundedGit(
  worker: AgentProxy[GitSettlementWorker],
  root: string,
  control: SharedPtr[GitSettlementControl],
) {.signal.}

proc runBoundedGit(
    worker: GitSettlementWorker, root: string, control: SharedPtr[GitSettlementControl]
) {.slot.} =
  let command = runGitCommand(
    root,
    ["hash-object", "--stdin"],
    timeoutMilliseconds = 6_500,
    cancelled = proc(): bool {.gcsafe.} =
      control[].cancelled.load(moAcquire),
  )
  control[].timedOut =
    command.exitCode == -1 and command.output == "Git workspace command timed out"
  control[].finished.store(true, moRelease)

when defined(linux):
  proc descriptorTargets(): seq[string] =
    for kind, path in walkDir("/proc/self/fd"):
      try:
        let target = expandSymlink(path)
        # The directory iterator temporarily opens its own descriptor.
        if not target.endsWith("/fd"):
          result.add path.extractFilename() & " -> " & target
      except OSError:
        discard # A worker can close a descriptor during the snapshot.

proc exerciseDocuments(root: string) =
  let editor = newKosmoEditor(workingDirectory = root)
  defer:
    editor.close()
  doAssert editor.openFile(root / "source.nim").loaded
  let editorView = newKosmoEditorView(editor)
  editorView.frame = rect(0, 0, 640, 360)
  discard editorView.buildRenderScene()
  let panel = newKosmoGitDiffPanel(root)
  defer:
    panel.close()
  panel.frame = rect(0, 0, 640, 360)
  panel.layoutSubtreeIfNeeded()
  doAssert panel.waitForDiff(timeoutMilliseconds = 60_000)
  let markdown = newMarkdownView("# Handles\n\n```nim\nlet value = 2\n```\n")
  doAssert markdown.waitForMarkdownParsing()
  doAssert markdown.waitForMarkdownLayout()
  discard markdown.buildRenderScene()
  for _ in 0 ..< 3:
    panel.refresh()
    doAssert panel.waitForDiff(timeoutMilliseconds = 60_000)
    discard editor.pollGitStatus()
    discard editorView.buildRenderScene()

proc exerciseWorkspace(app: Application, root: string) =
  let manager = newKosmoWindowManager(app)
  defer:
    manager.close()
  let first = newKosmoApplication(manager, filePath = root)
  defer:
    first.window.close()
  let second = newKosmoApplication(manager, filePath = root)
  defer:
    second.window.close()
  first.show()
  second.show()
  discard app.runForFrames(1)
  for index in 0 ..< 5:
    let frontend = if index mod 2 == 0: first else: second
    doAssert frontend.openTerminal(
      initTerminalSpawnOptions(
        command = "printf 'terminal-ready\\n'; IFS= read -r value",
        workingDirectory = root,
      )
    )
    let session = KosmoTerminalView(frontend.editorPane.contentView).session()
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while "terminal-ready" notin session.screen().plainText() and
        getMonoTime() < deadline:
      discard session.poll()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      sleep(1)
    doAssert "terminal-ready" in session.screen().plainText()
  when defined(macosx) or defined(linux):
    doAssert processResourceUsage().childProcesses >= 5
  for _ in 0 ..< 8:
    let status = runGitCommand(root, ["status", "--porcelain"])
    doAssert status.exitCode == 0,
      "Git status failed with exit code " & $status.exitCode & ": " & status.output
  let preview = newMarkdownView("# Lifecycle\n\n**Text** and `code`.")
  doAssert preview.waitForMarkdownParsing()
  doAssert preview.waitForMarkdownLayout()
  discard preview.buildRenders()
  first.fileTree.workspaceFiles.refresh()
  second.fileTree.workspaceFiles.refresh()
  doAssert first.fileTree.workspaceFiles.waitForFiles()
  doAssert second.fileTree.workspaceFiles.waitForFiles()

proc settledUsage(
    app: Application, baseline: ProcessResourceUsage, deadline: MonoTime
): ProcessResourceUsage =
  while true:
    discard app.runForFrames(1)
    discard getCurrentSigilThread().pollAll(NonBlocking)
    result = processResourceUsage()
    if result.childProcesses <= baseline.childProcesses and
        result.fileDescriptors <= baseline.fileDescriptors + 2:
      return
    if getMonoTime() >= deadline:
      return
    sleep(5)

suite "Workspace resource lifetimes":
  when defined(macosx) or defined(linux):
    test "repeated editor diff and Markdown lifetimes keep descriptor counts bounded":
      let root = createTempDir("merenda-document-handles-", "")
      defer:
        removeDir(root)
      require runGitCommand(root, ["init", "-q"]).exitCode == 0
      writeFile(root / "source.nim", "let value = 1\n")
      require runGitCommand(root, ["add", "."]).exitCode == 0
      require runGitCommand(
        root,
        [
          "-c", "user.name=Kosmo Test", "-c", "user.email=test@example.invalid", "-c",
          "commit.gpgsign=false", "commit", "-qm", "Initial",
        ],
      ).exitCode == 0
      writeFile(root / "source.nim", "let value = 2\n")
      exerciseDocuments(root)
      discard getCurrentSigilThread().pollAll(NonBlocking)
      let baseline = processResourceUsage()
      require baseline.fileDescriptors >= 0
      require baseline.childProcesses >= 0
      let deadline = getMonoTime() + initDuration(seconds = 60)
      for _ in 0 ..< 8:
        require getMonoTime() < deadline
        exerciseDocuments(root)
        discard getCurrentSigilThread().pollAll(NonBlocking)
        let current = processResourceUsage()
        checkpoint "baseline: " & $baseline & "; after close: " & $current
        require current.fileDescriptors >= 0
        require current.childProcesses >= 0
        check current.fileDescriptors <= baseline.fileDescriptors + 2
        check current.childProcesses <= baseline.childProcesses

    test "repeated two-window five-terminal sessions release process resources":
      let root = createTempDir("merenda-resource-lifetimes-", "")
      defer:
        removeDir(root)
      require runGitCommand(root, ["init", "-q"]).exitCode == 0
      writeFile(root / "example.md", "# Example\n")
      let app = newApplication("Resource lifetime test")
      # Warm native font, watcher, renderer, and shared-worker infrastructure.
      exerciseWorkspace(app, root)
      discard app.runForFrames(1)
      discard getCurrentSigilThread().pollAll(NonBlocking)
      require app.windows.len == 0
      let baseline = processResourceUsage()
      when defined(linux):
        let baselineDescriptors = descriptorTargets()
      require baseline.fileDescriptors >= 0
      require baseline.childProcesses >= 0
      require baseline.threads > 0
      let deadline = getMonoTime() + initDuration(seconds = 60)
      for _ in 0 ..< 6:
        require getMonoTime() < deadline
        exerciseWorkspace(app, root)
        let current = settledUsage(app, baseline, deadline)
        checkpoint "baseline: " & $baseline & "; after close: " & $current
        require current.childProcesses >= 0
        require current.fileDescriptors >= 0
        require current.threads > 0
        check app.windows.len == 0
        check current.childProcesses <= baseline.childProcesses
        when defined(linux):
          if current.fileDescriptors > baseline.fileDescriptors + 2:
            checkpoint "baseline descriptors: " & $baselineDescriptors
            checkpoint "remaining descriptors: " & $descriptorTargets()
        check current.fileDescriptors <= baseline.fileDescriptors + 2
        # Native drivers create housekeeping threads lazily; record their count
        # rather than treating it as an owned-worker count.

    test "resource settlement waits for bounded in-flight Git cleanup":
      let root = createTempDir("merenda-git-settlement-", "")
      defer:
        removeDir(root)
      require runGitCommand(root, ["init", "-q"]).exitCode == 0
      let app = newApplication("Git settlement test")
      let deadline = getMonoTime() + initDuration(seconds = 60)
      let timer = backgroundTimerThread()
      var baseline = processResourceUsage()
      while (getThreadId(timer.toSigilThread()[]) < 0 or baseline.childProcesses != 0) and
          getMonoTime() < deadline:
        discard app.runForFrames(1)
        sleep(1)
        baseline = processResourceUsage()
      require getThreadId(timer.toSigilThread()[]) >= 0
      require baseline.childProcesses == 0
      require baseline.fileDescriptors >= 0
      let control = newSharedPtr(GitSettlementControl())
      var actor = GitSettlementWorker()
      let worker = actor.moveToThread(backgroundWorkerPool())
      connectThreaded(worker, runBoundedGit, worker, runBoundedGit)
      defer:
        control[].cancelled.store(true, moRelease)
        let cleanupDeadline = getMonoTime() + initDuration(seconds = 10)
        while not control[].finished.load(moAcquire) and getMonoTime() < cleanupDeadline:
          discard app.runForFrames(1)
          sleep(1)
        doAssert control[].finished.load(moAcquire)
      # Git waits for stdin until its allowed deadline; no shell or sleep child
      # is needed. Observe the running subprocess before testing settlement.
      emit worker.runBoundedGit(root, control)
      while processResourceUsage().childProcesses <= baseline.childProcesses and
          not control[].finished.load(moAcquire) and getMonoTime() < deadline:
        discard app.runForFrames(1)
        sleep(1)
      require processResourceUsage().childProcesses > baseline.childProcesses
      let started = getMonoTime()
      let current = settledUsage(app, baseline, deadline)
      checkpoint "settlement elapsed: " & $(getMonoTime() - started) & "; baseline: " &
        $baseline & "; after settlement: " & $current
      while not control[].finished.load(moAcquire) and getMonoTime() < deadline:
        discard app.runForFrames(1)
        sleep(1)
      require control[].finished.load(moAcquire)
      check control[].timedOut
      check current.childProcesses <= baseline.childProcesses
      check current.fileDescriptors <= baseline.fileDescriptors + 2
