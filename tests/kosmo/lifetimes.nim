import std/[importutils, monotimes, options, os, tempfiles, times, unittest]

from moepkg/buffer/core import SearchMatch
import sigils/threads
import merenda/foundation/backrefs
import merenda/nimkit/mainthread
import merenda/nimkit
import merenda/kosmo/kosmo

privateAccess(KosmoEditor)
privateAccess(KosmoMarkdownView)

suite "Kosmo view lifetimes":
  test "closing a terminal tab releases its view even with a saved input handler":
    let frontend = newKosmoApplication(
      newApplication("Terminal tab lifetime"), monitorsGitStatus = false
    )
    defer:
      frontend.close()
      frontend.window.close()
    frontend.window.setContentView(frontend.contentView)
    var terminalRef: BackRef[KosmoTerminalView]
    var savedHandler: proc(event: MonoTextRawEvent): bool {.closure.}
    block:
      let terminal = newKosmoTerminalView()
      terminalRef.target = terminal
      savedHandler = terminal.rawEventHandler()
      require frontend.openDocument(
        newKosmoPaneDocument(
          "lifetime.terminal",
          "Terminal",
          terminal,
          onClose = proc(document: KosmoPaneDocument): bool =
            KosmoTerminalView(document.contentView).close()
            true,
        )
      )
      require frontend.documentTabs.closeTab("lifetime.terminal")
    require terminalRef.isNil
    check not savedHandler(MonoTextRawEvent(kind: mtreKeyDown))

  test "closing Markdown and source tabs releases their document data":
    let
      root = createTempDir("kosmo-document-lifetimes-", "")
      firstPath = root / "first.md"
      secondPath = root / "second.md"
      sourcePath = root / "source.nim"
      frontend = newKosmoApplication(
        newApplication("Document lifetimes"), monitorsGitStatus = false
      )
    defer:
      frontend.close()
      frontend.window.close()
      removeDir(root)
    frontend.window.setContentView(frontend.contentView)
    writeFile(firstPath, "# First preview\n")
    writeFile(secondPath, "# Second preview\n\nSome rendered text.\n")
    writeFile(sourcePath, "echo 42\n")
    require frontend.openPath(firstPath)
    require frontend.editorPane.markdownView.waitForMarkdownParsing()
    let first = frontend.editorPane.markdownView
    require frontend.openPath(secondPath)
    var closedPreview: BackRef[KosmoMarkdownView]
    block:
      let second = frontend.editorPane.markdownView
      require second != first
      closedPreview.target = second
      require second.waitForMarkdownRendering()
      require frontend.documentTabs.closeTab(frontend.documentTabs.selectedIdentifier)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while (not closedPreview.isNil or frontend.isMarkdownPreviewWorkPending()) and
        getMonoTime() < deadline:
      discard first.pollMarkdownParsing()
      first.layoutSubtreeIfNeeded()
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      sleep(1)
    check not frontend.isMarkdownPreviewWorkPending()
    check closedPreview.isNil

    require frontend.openPath(sourcePath)
    let editor = frontend.editorView.editor
    let source = editor.tabs()[^1]
    require source.filePath == some(sourcePath)
    check editor.bufferText(source.id).isSome
    require frontend.documentTabs.closeTab(frontend.documentTabs.selectedIdentifier)
    check editor.bufferText(source.id).isNone

  test "closing Moe releases the engine that owns its remaining buffers":
    proc watchEngine(editor: KosmoEditor): BackRef[View] =
      let ownedByEngine = newView()
      result.target = ownedByEngine
      # The callback must own the witness through a local capture.
      editor.editor.commandLineParser.optionsIgnoreCase = proc(
          pattern: string, match: SearchMatch
      ): bool =
        ownedByEngine.hidden()

    let
      editor = newKosmoEditor("A buffer still open at shutdown")
      sentinel = editor.watchEngine()
    require not sentinel.isNil
    editor.close()
    check sentinel.isNil

  test "closing a mounted window releases its editor, tabs, preview, and file tree":
    let app = newApplication("Window view lifetime")
    let manager = newKosmoWindowManager(app)
    defer:
      manager.close()
    var
      window: BackRef[Window]
      pane: BackRef[KosmoEditorPane]
      editor: BackRef[KosmoEditorView]
      tabs: BackRef[DocumentTabs]
      preview: BackRef[KosmoMarkdownView]
      files: BackRef[FileTree]
      savedTabs: DocumentTabs
      savedButton: Button
      savedSearch: TextSearchController
    block:
      let frontend = newKosmoApplication(manager)
      app.addWindow(frontend.window)
      frontend.window.setContentView(frontend.contentView)
      frontend.contentView.layoutSubtreeIfNeeded()
      window.target = frontend.window
      pane.target = frontend.editorPane
      editor.target = frontend.editorView
      tabs.target = frontend.documentTabs
      preview.target = frontend.editorPane.markdownView
      files.target = frontend.fileTree
      savedTabs = frontend.documentTabs
      savedButton = frontend.editorPane.markdownControls.modeButton
      savedSearch = frontend.editorPane.markdownView.search
      check savedButton.target() == DynamicAgent(frontend.editorPane.markdownControls)
      require not files.isNil
      frontend.window.close()
      require frontend.window.isClosed()
    discard app.runForFrames(1)
    check app.windows().len == 0
    check window.isNil
    check pane.isNil
    check editor.isNil
    check not savedTabs.performKeyEquivalentInChain(KeyEvent(key: keyTab))
    savedTabs = nil
    check tabs.isNil
    check savedButton.target().isNil
    check not savedButton.sendAction()
    # Markdown retirement can retain the preview until worker cancellation completes.
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while not preview.isNil and getMonoTime() < deadline:
      discard app.runForFrames(1)
      sleep(1)
    require preview.isNil
    check not savedSearch.showSearch()
    savedSearch.dismissSearch()
    savedSearch.close()
    check files.isNil
