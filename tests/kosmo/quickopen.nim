import std/[options, os, osproc, tempfiles, times, unicode, unittest]

import figdraw

import merenda/nimkit
import merenda/kosmo/kosmo
from merenda/kosmo/scrolling import KosmoControlScrollMultiplier
import merenda/services/filesystem/workspacefiles
import fixtures/ui

type MeasuringQuickOpenCell = ref object of TextFieldCell
  widthAtFocus: float32

protocol MeasuringQuickOpenCellEditing of CellEditingProtocol:
  method fieldEditorForView(
      cell: MeasuringQuickOpenCell, controlView: View
  ): FieldEditor =
    cell.widthAtFocus = controlView.bounds().size.width

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

suite "Kosmo quick open":
  test "command search survives project updates and preserves the file search mode":
    let
      root = createTempDir("kosmo-quick-open-commands-", "")
      panel = newQuickOpenPanel(root)
      window = newWindow("Quick open commands", frame = rect(0, 0, 640, 500))
      results = panel.resultsView
    defer:
      window.close()
      panel.workspaceFiles.close()
      removeDir(root)
    window.setContentView(panel)
    panel.regularExpression = true
    require panel.present(window, root, nil)
    require panel.isLoading()
    require window.dispatchTextInput(">")
    check panel.boxTitle == "Run Command"
    check not panel.progressIndicator.animating()
    check results.choiceIndex("Select All") >= 0
    require window.dispatchKeyDown(KeyEvent(key: keyBackspace))
    check panel.progressIndicator.animating()
    check results.itemText(0) == "Loading files…"
    require window.dispatchTextInput("> split")
    require results.itemCount() == 2
    check results.itemText(0) == "Split Below"
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    require panel.highlightedIndex() == 1
    writeFile(root / "split.nim", "")
    panel.workspaceFiles.refresh()
    require panel.workspaceFiles.waitForFiles(timeoutMilliseconds = 60_000)
    check not panel.isLoading()
    check panel.highlightedIndex() == 1
    check results.itemText(1) == "Split Right"
    check panel.highlightedFile() == ""

    require window.dispatchTextInput("[")
    check panel.searchError() == ""
    check results.itemText(0) == "No matching commands"
    check not results.itemIsEnabled(0)
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    check panel.isOpen()
    panel.queryField.selectedRange = initTextRange(0, panel.queryField.text().runeLen)
    require window.dispatchTextInput(r"\.nim$")
    check panel.regularExpression
    check panel.boxTitle == "Open File"
    check panel.filteredFiles() == @["split.nim"]

  test "command activation restores the prior editor and uses the configured actions":
    let
      root = createTempDir("kosmo-quick-open-dispatch-", "")
      frontend = newKosmoApplication(
        newApplication("Quick Open command test"),
        filePath = root,
        monitorsGitStatus = false,
      )
      window = frontend.window
      panel = frontend.quickOpenPanel
      results = panel.resultsView
      editor = frontend.editorView.editor
    defer:
      frontend.close()
      removeDir(root)
    window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    require window.makeFirstResponder(frontend.editorView)
    require editor.handleKey("i")
    require editor.handleTextInput("alpha beta")
    require editor.handleKey("Esc")
    require frontend.showQuickOpen()
    require window.dispatchTextInput(">sElAll")
    require results.itemText(0) == "Select All"
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    check not panel.isOpen()
    check window.firstResponder() == frontend.editorView
    check editor.selectedText() == "alpha beta"

    let bindings = root / "shortcuts.json"
    writeFile(bindings, """{"kosmo.newFile": "ctrl-alt-n"}""")
    require frontend.loadKosmoKeyBindings(bindings).applied == 1
    let tabCount = editor.tabs().len
    require window.makeFirstResponder(frontend.fileTree)
    require frontend.showQuickOpen()
    check panel.boxTitle == "Open File"
    require window.dispatchTextInput(">quick open")
    discard window.animationScheduler().tick(initDuration(seconds = 1))
    frontend.contentView.layoutSubtreeIfNeeded()
    require window.clickAt(results.pointToWindow(initPoint(20, 10)))
    # The mouse-up must leave the newly opened picker intact.
    require panel.isOpen()
    check panel.queryField.text == ""
    require window.dispatchTextInput("> KOSMO.newFile")
    require results.itemText(0) == "New File"
    check results.itemKeyEquivalentText(0) == "Ctrl+Option+N"
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    check not panel.isOpen()
    check editor.tabs().len == tabCount + 1

  test "the command target is weak and only receives unhandled actions":
    let
      panel = newQuickOpenPanel()
      window = newWindow("Quick Open fallback", frame = rect(0, 0, 640, 500))
      action = actionSelector(KosmoNewFileAction)
    defer:
      window.close()
      panel.workspaceFiles.close()
    window.setContentView(panel)
    var calls: seq[string]
    block:
      let target = newActionTarget(action) do(sender: DynamicAgent):
        check sender == DynamicAgent(panel)
        check not panel.isOpen()
        calls.add "fallback"
      panel.commandTarget = target
      require panel.present(window, [], nil)
      require window.dispatchTextInput(">new file")
      require window.dispatchKeyDown(KeyEvent(key: keyEnter))
      check calls == @["fallback"]

      require window.addMethod(
        action,
        proc(_: Window, args: ActionArgs) =
          calls.add("window"),
      )
      require panel.present(window, [], nil)
      require window.dispatchTextInput(">new file")
      require window.dispatchKeyDown(KeyEvent(key: keyEnter))
      check calls == @["fallback", "window"]
    check panel.commandTarget().isNil

  test "displayed paths sort alphabetically across roots and break fuzzy ties":
    let
      root = createTempDir("kosmo-quick-open-order-", "")
      panel = newQuickOpenPanel()
    defer:
      panel.workspaceFiles.close()
      removeDir(root)
    let
      first = "able" / "main.nim"
      weaker = "able" / "xmain.nim"
      second = "Beta" / "main.nim"
    createDir(root / "Beta")
    createDir(root / "able")
    for path in [first, weaker, second]:
      writeFile(root / path, "")
    panel.reloadProjectFiles([root / "Beta", root / "able"])
    check panel.projectFiles() == @[first, weaker, second]
    check panel.filteredFiles() == @[first, weaker, second]
    panel.queryField.text = "main"
    check panel.filteredFiles() == @[first, second, weaker]
    panel.regularExpression = true
    check panel.filteredFiles() == @[first, weaker, second]

  test "Control-wheel scrolls through quick open results faster":
    let root = createTempDir("kosmo-quick-open-scroll-", "")
    for index in 0 ..< 32:
      writeFile(root / ("file" & $index & ".nim"), "")
    let
      panel = newQuickOpenPanel(root)
      window = newWindow("Quick open scroll", frame = rect(0, 0, 640, 500))
    defer:
      window.close()
      panel.workspaceFiles.close()
      removeDir(root)
    window.setContentView(panel)
    require panel.present(window, root, nil)
    require panel.waitForProjectFiles()
    panel.layoutSubtreeIfNeeded()

    let
      results = panel.resultsView
      point = results.pointToWindow(initPoint(20, 20))
      start = results.firstIndex()
    require results.itemCount() - results.visibleItemCount() >
      int(KosmoControlScrollMultiplier)
    require window.scrollWheelAt(point, deltaY = -1)
    let normalRows = results.firstIndex() - start
    check normalRows == 1
    require window.scrollWheelAt(point, deltaY = -1, modifiers = {nimkit.kmControl})
    check results.firstIndex() - start - normalRows ==
      normalRows * int(KosmoControlScrollMultiplier)

  test "workspace refresh keeps the scrolled file independent of the highlight":
    let root = createTempDir("kosmo-quick-open-refresh-", "")
    for index in 10 .. 39:
      writeFile(root / ("file" & $index & ".nim"), "")
    let
      panel = newQuickOpenPanel(root)
      window = newWindow("Quick open refresh", frame = rect(0, 0, 640, 500))
      results = panel.resultsView
    defer:
      window.close()
      panel.workspaceFiles.close()
      removeDir(root)
    window.setContentView(panel)
    require panel.present(window, root, nil)
    require panel.waitForProjectFiles()
    panel.layoutSubtreeIfNeeded()
    require window.dispatchTextInput("file")
    let point = results.pointToWindow(initPoint(20, 20))
    require window.scrollWheelAt(point, deltaY = -1, modifiers = {nimkit.kmControl})
    let
      first = results.firstIndex()
      visible = results.itemText(first)
      highlighted = panel.highlightedFile()
    require first > panel.highlightedIndex()

    writeFile(root / visible, "updated")
    panel.workspaceFiles.refresh()
    require panel.workspaceFiles.waitForFiles()
    check results.firstIndex() == first

    writeFile(root / "file00.nim", "")
    panel.workspaceFiles.refresh()
    require panel.workspaceFiles.waitForFiles()
    check results.firstIndex() == first + 1
    check results.itemText(results.firstIndex()) == visible
    check panel.highlightedFile() == highlighted

    removeFile(root / visible)
    panel.reloadProjectFiles()
    check results.firstIndex() == first + 1
    check results.itemText(results.firstIndex()) != visible
    require window.dispatchTextInput("2")
    check results.firstIndex() == 0
    check panel.highlightedIndex() == 0

  test "filename expressions switch from fuzzy matching and report invalid patterns":
    let root = createTempDir("kosmo-quick-open-regex-", "")
    for name in ["a.b", "axb", "λcat.nim", "dog.txt"]:
      writeFile(root / name, "")
    let
      panel = newQuickOpenPanel(root)
      window = newWindow("Quick open regex", frame = rect(0, 0, 640, 360))
    defer:
      window.close()
      panel.workspaceFiles.close()
      removeDir(root)
    panel.reloadProjectFiles()
    require panel.workspaceFiles.waitForFiles(timeoutMilliseconds = 60_000)
    window.setContentView(panel)
    panel.hidden = false
    panel.layoutSubtreeIfNeeded()
    require window.makeFirstResponder(panel.queryField)
    require window.dispatchTextInput("a.b")
    check panel.filteredFiles() == @["a.b"]
    let toggle = panel.buttonWithLabel("Use Reni regular expressions")
    require not toggle.isNil
    toggle.checkVisibleIn(panel)
    require window.clickAt(toggle.pointToWindow(initPoint(14, 14)))
    check panel.regularExpression
    check panel.filteredFiles() == @["a.b", "axb"]
    panel.queryField.selectedRange = initTextRange(0, 3)
    require window.dispatchTextInput(r"(?<=λ)cat\.nim$")
    check panel.filteredFiles() == @["λcat.nim"]
    panel.queryField.selectedRange = initTextRange(0, panel.queryField.text().runeLen)
    require window.dispatchTextInput("[")
    check panel.filteredFiles().len == 0
    check panel.highlightedIndex() == -1
    check panel.searchError().len > 0
    panel.queryField.selectedRange = initTextRange(0, 1)
    require window.dispatchTextInput(r"\.txt$")
    check panel.filteredFiles() == @["dog.txt"]
    check panel.searchError() == ""
    require window.clickAt(toggle.pointToWindow(initPoint(14, 14)))
    check not panel.regularExpression
    check panel.filteredFiles().len == 0

  test "quick open uses the platform primary P shortcut":
    let frontend = newKosmoApplication(newApplication("Kosmo Quick Open Shortcut Test"))
    defer:
      frontend.close()

    let quickOpenItem =
      frontend.application.mainMenu()[1].submenu()[KosmoQuickOpenAction]
    require not quickOpenItem.isNil
    check quickOpenItem.keyEquivalent().key == keyP
    check quickOpenItem.modifierMask() == shortcutModifiers()

  test "project files use fuzzy ranking and exclude Git ignored paths":
    let
      root = createTempDir("merenda-kosmo-quick-open-files-", "")
      sourceDirectory = root / "src"
      testDirectory = root / "tests"
      ignoredDirectory = root / "build"
    createDir(sourceDirectory)
    createDir(testDirectory)
    createDir(ignoredDirectory)
    writeFile(root / ".gitignore", "build/\n")
    writeFile(sourceDirectory / "main.nim", "echo \"main\"\n")
    writeFile(testDirectory / "main_spec.nim", "discard\n")
    writeFile(ignoredDirectory / "main-generated.nim", "discard\n")
    discard execProcess(
      "git",
      workingDir = root,
      args = ["init", "-q"],
      options = {poUsePath, poStdErrToStdOut},
    )
    require dirExists(root / ".git")
    writeFile(root / ".git" / "info" / "exclude", "*.private\n")
    writeFile(root / "credentials.private", "ignored\n")
    defer:
      removeDir(root)

    let files = projectFiles(root)
    check "src/main.nim" in files
    check "tests/main_spec.nim" in files
    check "build/main-generated.nim" notin files
    check "credentials.private" notin files
    check fuzzyFilterFiles(files, "smn")[0] == "src/main.nim"

  test "project files fall back to the filesystem when Git listing fails":
    let root = createTempDir("merenda-kosmo-quick-open-fallback-", "")
    writeFile(root / ".gitignore", "*.private\n")
    writeFile(root / "notes.private", "included by fallback\n")
    writeFile(root / "README.md", "# Fallback\n")
    defer:
      removeDir(root)

    check projectFiles(root) == @[".gitignore", "README.md", "notes.private"]

  test "standalone quick open retains its root for no-argument reloads":
    let root = createTempDir("merenda-kosmo-quick-open-root-", "")
    writeFile(root / "retained.nim", "discard\n")
    let panel = newQuickOpenPanel(root)
    defer:
      panel.workspaceFiles.close()
      removeDir(root)

    check panel.rootPath() == root
    panel.reloadProjectFiles()
    check panel.rootPath() == root
    check panel.projectFiles() == @["retained.nim"]

  test "popup shows its prompt and file choices within the window":
    let
      root = createTempDir("merenda-kosmo-quick-open-layout-", "")
      frontend = newKosmoApplication(newApplication("Kosmo Quick Open Layout Test"))
    for name in ["alpha.nim", "beta.nim", "gamma.nim"]:
      writeFile(root / name, "discard\n")
    defer:
      frontend.close()
      removeDir(root)

    frontend.window.setContentView(frontend.contentView)
    frontend.quickOpenPanel.reloadProjectFiles(root)
    frontend.quickOpenPanel.hidden = false
    for width in [640.0'f32, 1000.0'f32]:
      frontend.contentView.frame = rect(0, 0, width, 700)
      frontend.contentView.layoutSubtreeIfNeeded()
      frontend.quickOpenPanel.checkVisibleIn(frontend.contentView)
      frontend.quickOpenPanel.queryField.checkVisibleIn(frontend.quickOpenPanel)
      let renders = buildRenders(frontend.contentView)
      var texts: seq[string]
      for level, render in renders:
        for node in render.nodes:
          if node.kind == nkText:
            texts.add node.renderedText()
      for expected in ["Open File", "alpha.nim", "beta.nim", "gamma.nim"]:
        check expected in texts

  test "quick open spinner draws on the popup layer":
    let files = newWorkspaceFiles()
    defer:
      files.close()
    let panel = newQuickOpenPanel(files = files)
    let indicator = panel.progressIndicator
    # Render independently of the popup's slide-in animation and file worker.
    indicator.removeFromSuperview()
    indicator.frame = rect(0, 0, 20, 20)
    indicator.startAnimation()
    defer:
      indicator.stopAnimation()
    let renders = buildRenders(indicator)
    var visibleIndicator = false
    for node in renders[PopupDrawLevel].nodes:
      if node.kind == nkDrawable and node.drawOps.len > 0:
        visibleIndicator = true
    check visibleIndicator

  test "quick open query editor follows the field width after presentation and resize":
    let frontend = newKosmoApplication(newApplication("Quick Open Field Width Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    let cell = MeasuringQuickOpenCell()
    cell.initTextFieldCellFields()
    discard cell.withProtocol(MeasuringQuickOpenCellEditing)
    frontend.quickOpenPanel.queryField.setCell(cell)
    frontend.window.frame = rect(0, 0, 1000, 700)
    frontend.contentView.frame = rect(0, 0, 1000, 700)
    frontend.contentView.layoutSubtreeIfNeeded()
    frontend.quickOpenPanel.queryField.frame = rect(0, 0, 40, 30)
    frontend.quickOpenPanel.needsLayout = true
    require frontend.showQuickOpen()
    check cell.widthAtFocus > 200.0'f32
    for width in [1000.0'f32, 640.0'f32, 1100.0'f32]:
      frontend.window.frame = rect(0, 0, width, 700)
      frontend.contentView.frame = rect(0, 0, width, 700)
      frontend.contentView.layoutSubtreeIfNeeded()
      let
        field = frontend.quickOpenPanel.queryField
        editor = field.currentEditor()
      require not editor.isNil
      check field.frame().size.width > 200.0'f32
      check field.frame().size.width >=
        frontend.quickOpenPanel.contentView().bounds().size.width - 45.0'f32
      check editor.frame().size.width >= field.bounds().size.width - 30.0'f32
      require frontend.window.dispatchTextInput("x")
      frontend.contentView.layoutSubtreeIfNeeded()
      discard buildRenders(frontend.contentView)
      check field.frame().size.width >=
        frontend.quickOpenPanel.contentView().bounds().size.width - 45.0'f32

  test "platform primary P filters, selects, opens, and dismisses the file popup":
    let
      root = createTempDir("merenda-kosmo-quick-open-input-", "")
      sourceDirectory = root / "src"
      testDirectory = root / "tests"
      ignoredDirectory = root / "build"
      sourcePath = sourceDirectory / "main.nim"
      testPath = testDirectory / "main_spec.nim"
    createDir(sourceDirectory)
    createDir(testDirectory)
    createDir(ignoredDirectory)
    writeFile(root / ".gitignore", "build/\n")
    writeFile(sourcePath, "echo \"main\"\n")
    writeFile(testPath, "discard\n")
    writeFile(ignoredDirectory / "main-generated.nim", "discard\n")
    discard execProcess(
      "git",
      workingDir = root,
      args = ["init", "-q"],
      options = {poUsePath, poStdErrToStdOut},
    )
    require dirExists(root / ".git")
    let frontend = newKosmoApplication(newApplication("Kosmo Quick Open Input Test"))
    defer:
      frontend.close()
      removeDir(root)

    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    frontend.fileTree.rootPath = root
    check frontend.window.makeFirstResponder(frontend.editorView)

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyP, keyCode: keyP.ord, modifiers: shortcutModifiers())
    )
    check frontend.quickOpenPanel.isOpen()
    check frontend.window.fieldEditorClient() == frontend.quickOpenPanel.queryField
    let loading = frontend.quickOpenPanel.isLoading()
    check frontend.quickOpenPanel.progressIndicator.animating() == loading
    require frontend.quickOpenPanel.waitForProjectFiles()
    check not frontend.quickOpenPanel.progressIndicator.animating()
    check "build/main-generated.nim" notin frontend.quickOpenPanel.projectFiles()

    check frontend.window.dispatchTextInput("mainx")
    check frontend.quickOpenPanel.filteredFiles().len == 0
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyBackspace, keyCode: keyBackspace.ord)
    )
    check frontend.quickOpenPanel.queryField.text() == "main"
    check frontend.quickOpenPanel.filteredFiles() ==
      @["src/main.nim", "tests/main_spec.nim"]
    check frontend.quickOpenPanel.highlightedFile() == "src/main.nim"

    discard generalPasteboard().replaceWithPlainText("before copy")
    frontend.quickOpenPanel.queryField.selectedRange = initTextRange(0, 4)
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyC, keyCode: keyC.ord, modifiers: shortcutModifiers())
    )
    check generalPasteboard().plainText() == "main"
    discard generalPasteboard().replaceWithPlainText("spec")
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyV, keyCode: keyV.ord, modifiers: shortcutModifiers())
    )
    check frontend.quickOpenPanel.queryField.text() == "spec"
    check frontend.quickOpenPanel.filteredFiles() == @["tests/main_spec.nim"]

    let shortcutsPath = root / "shortcuts.json"
    writeFile(shortcutsPath, """{"kosmo.paste": "primary-alt-v"}""")
    let loaded = frontend.loadKosmoKeyBindings(shortcutsPath)
    require loaded.errors.len == 0
    require loaded.applied == 1
    frontend.quickOpenPanel.queryField.selectedRange = initTextRange(0, 4)
    discard generalPasteboard().replaceWithPlainText("main")
    require frontend.window.dispatchKeyDown(
      KeyEvent(
        key: keyV, keyCode: keyV.ord, modifiers: shortcutModifiers() + {kmOption}
      )
    )
    check frontend.quickOpenPanel.queryField.text() == "main"

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord)
    )
    check frontend.quickOpenPanel.highlightedFile() == "tests/main_spec.nim"
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyP, keyCode: keyP.ord, modifiers: shortcutModifiers())
    )
    check frontend.quickOpenPanel.highlightedFile() == "tests/main_spec.nim"
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyEnter, keyCode: keyEnter.ord, text: "\n")
    )
    check not frontend.quickOpenPanel.isOpen()
    check frontend.editorView.editor.tabs()[^1].filePath.get() == testPath

    check frontend.window.makeFirstResponder(frontend.editorView)
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyP, keyCode: keyP.ord, modifiers: shortcutModifiers())
    )
    check frontend.quickOpenPanel.isOpen()
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyEscape, keyCode: keyEscape.ord)
    )
    check not frontend.quickOpenPanel.isOpen()
    check frontend.window.firstResponder() == frontend.editorView
