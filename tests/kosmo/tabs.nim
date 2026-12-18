import
  std/[monotimes, options, os, osproc, strutils, tempfiles, times, unicode, unittest]

import figdraw
import sigils/threads

import merenda/nimkit
import merenda/kosmo/kosmo
import fixtures/ui
from ../nimkit/fixtures/rendergeometry import resolvedNodes

const
  RepositoryRoot = currentSourcePath().parentDir.parentDir.parentDir
  TestImagePath = RepositoryRoot / "data" / "img1.png"

func center(rect: Rect): Point =
  initPoint(
    rect.origin.x + rect.size.width / 2.0'f32,
    rect.origin.y + rect.size.height / 2.0'f32,
  )

proc hasAccentIndicator(view: View, accent: Color): bool =
  let renders = view.buildRenders()
  if DefaultDrawLevel notin renders:
    return
  for node in renders[DefaultDrawLevel].nodes:
    if node.kind == nkRectangle and node.fill.kind == flColor and
        node.fill.color == accent.rgba:
      return true

proc renderedText(node: Fig): string =
  for glyphIndex in 0 ..< node.textLayout.glyphCount():
    result.add node.textLayout.displayRune(glyphIndex)

proc renderedTexts(view: View): seq[string] =
  let renders = buildRenders(view)
  if DefaultDrawLevel notin renders:
    return
  for node in renders[DefaultDrawLevel].nodes:
    if node.kind == nkText:
      result.add node.renderedText()

proc clickMarkdownLink(view: MarkdownView, label: string): bool =
  let index = view.textStorage.stringValue.find(label)
  doAssert index >= 0, "Markdown preview should contain link: " & label
  let caret = view.textView().layoutManager().caretRect(index)
  view.textView().clickTextAtPoint(
    initPoint(caret.origin.x, caret.origin.y + caret.size.height * 0.5'f32)
  )

proc clickMarkdownImage(view: MarkdownView, url: string): bool =
  let storage = view.textStorage
  for index in 0 ..< storage.len:
    let attachment = storage.attributesAt(index).attachment
    if attachment.identifier.len > 0 and attachment.fileUrl == url:
      let caret = view.textView().layoutManager().caretRect(index)
      return view.textView().clickTextAtPoint(
          initPoint(caret.origin.x, caret.origin.y + caret.size.height * 0.5'f32)
        )
  doAssert false, "Markdown preview should contain image: " & url

proc contextMenuIn(view: View): Menu =
  ## Menu of a transient context popup added directly to the view, if any.
  ## Menu bar buttons live one level deeper and never match.
  for child in view.subviews():
    if child of PopupMenuButton:
      return PopupMenuButton(child).menu()

proc contextPopupIn(view: View): PopupMenuButton =
  ## Anchor button of a transient context popup added directly to the view.
  for child in view.subviews():
    if child of PopupMenuButton:
      return PopupMenuButton(child)

proc buttonWithTitle(view: View, title: string): Button =
  if view of Button and Button(view).title == title:
    return Button(view)
  for child in view.subviews():
    result = child.buttonWithTitle(title)
    if not result.isNil:
      return

func rectCenter(rect: Rect): Point =
  initPoint(
    rect.origin.x + rect.size.width / 2.0'f32,
    rect.origin.y + rect.size.height / 2.0'f32,
  )

proc clickModalButton(window: Window, title: string): bool =
  let button = window.contentView().buttonWithTitle(title)
  if button.isNil:
    return
  window.clickAt(button.pointToWindow(button.bounds().rectCenter()))

suite "Kosmo":
  test "recognizes conventional Markdown file extensions":
    for path in ["README.md", "guide.MARKDOWN", "notes.mkd", "manual.mdtext"]:
      check path.isMarkdownFilePath
    for path in ["readme.txt", "markdown.nim", "document.html"]:
      check not path.isMarkdownFilePath

  test "repeated window resizing preserves the chosen file tree width":
    let frontend = newKosmoApplication(newApplication("Kosmo Resize Test"))
    defer:
      frontend.close()
    frontend.contentView.frame = rect(0, 0, 720, 480)
    frontend.contentView.layoutSubtreeIfNeeded()
    for chosenWidth in [128.0'f32, 230.0'f32]:
      frontend.splitView.setPositionOfDivider(0, chosenWidth)
      frontend.contentView.layoutSubtreeIfNeeded()
      let fileTreeWidth = frontend.fileTree.frame().size.width
      check abs(frontend.sidebarPane.frame().size.width - chosenWidth) < 0.01'f32

      for width in [1040.0'f32, 760.0'f32, 1180.0'f32, 820.0'f32, 960.0'f32]:
        frontend.contentView.frame = rect(0, 0, width, 480)
        frontend.contentView.layoutSubtreeIfNeeded()
        check abs(frontend.fileTree.frame().size.width - fileTreeWidth) < 0.01'f32

  test "status bar icons collapse and reopen the sidebar without losing its width":
    let frontend = newKosmoApplication(newApplication("Kosmo Sidebar Status Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.frame = rect(0, 0, 760, 520)
    frontend.contentView.layoutSubtreeIfNeeded()
    frontend.splitView.setPositionOfDivider(0, 187.0'f32)
    frontend.contentView.layoutSubtreeIfNeeded()
    let
      clock = frontend.window.animationScheduler()
      chosenWidth = frontend.sidebarPane.frame().size.width
      bar = frontend.statusLabel.superview()
      accent = frontend.window.effectiveAppearance().resolveColor(
          controlStyle(srDocumentTab), StyleMarkColor, color(0, 0, 0, 1)
        )
      fileButton = bar.buttonWithLabel("Files")
      findButton = bar.buttonWithLabel("Find")
    require not fileButton.isNil
    require not findButton.isNil
    let
      filesPoint = fileButton.pointToWindow(fileButton.bounds().center())
      findPoint = findButton.pointToWindow(findButton.bounds().center())
    check fileButton.hasAccentIndicator(accent)
    check not findButton.hasAccentIndicator(accent)
    check not frontend.splitView.isPaneCollapsed(0)
    require frontend.window.clickAt(filesPoint)
    clock.tick(initDuration(milliseconds = 100))
    frontend.contentView.layoutSubtreeIfNeeded()
    let halfway = frontend.sidebarPane.frame().size.width
    check abs(halfway - chosenWidth / 2) < 1
    check frontend.sidebarPane.splitView.frame().size.width == chosenWidth
    check not fileButton.hasAccentIndicator(accent)

    # Reversing mid-slide should resume at the current width.
    require frontend.window.clickAt(filesPoint)
    frontend.contentView.layoutSubtreeIfNeeded()
    check abs(frontend.sidebarPane.frame().size.width - halfway) < 1
    clock.tick(initDuration(milliseconds = 250))
    frontend.contentView.layoutSubtreeIfNeeded()
    check abs(frontend.sidebarPane.frame().size.width - chosenWidth) < 0.01'f32

    require frontend.window.clickAt(filesPoint)
    clock.tick(initDuration(milliseconds = 250))
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.splitView.isPaneCollapsed(0)
    check frontend.sidebarPane.frame().size.width == 0.0'f32
    check frontend.dockView.frame().minX == 0.0'f32
    check not fileButton.hasAccentIndicator(accent)
    check not findButton.hasAccentIndicator(accent)
    require frontend.window.clickAt(findPoint)
    clock.tick(initDuration(milliseconds = 250))
    frontend.contentView.layoutSubtreeIfNeeded()
    check not frontend.splitView.isPaneCollapsed(0)
    check frontend.sidebarTabs.selectedIndex == 1
    check abs(frontend.sidebarPane.frame().size.width - chosenWidth) < 0.01'f32
    check findButton.hasAccentIndicator(accent)
    require frontend.window.clickAt(findPoint)
    clock.tick(initDuration(milliseconds = 250))
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.splitView.isPaneCollapsed(0)
    require frontend.showFileExplorer()
    clock.tick(initDuration(milliseconds = 100))
    frontend.contentView.layoutSubtreeIfNeeded()
    check abs(frontend.sidebarPane.frame().size.width - chosenWidth / 2) < 1
    clock.tick(initDuration(milliseconds = 150))
    frontend.contentView.layoutSubtreeIfNeeded()
    check not frontend.splitView.isPaneCollapsed(0)
    check frontend.sidebarTabs.selectedIndex == 0
    check abs(frontend.sidebarPane.frame().size.width - chosenWidth) < 0.01'f32

  test "status text stays clear of sidebar icons after resizing and theme changes":
    let frontend = newKosmoApplication(newApplication("Kosmo Status Text Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    let bar = frontend.statusLabel.superview()
    let findButton = bar.buttonWithLabel("Find")
    require not findButton.isNil

    for theme in [initAquaTheme(), initDarkBSDTheme()]:
      frontend.window.setAppearance(initAppearance(theme))
      for width in [760.0'f32, 480.0'f32]:
        frontend.contentView.frame = rect(0, 0, width, 520)
        frontend.contentView.layoutSubtreeIfNeeded()
        frontend.statusLabel.text = "NORMAL · No Name"
        let renders = frontend.statusLabel.buildRenders()
        require DefaultDrawLevel in renders
        var foundText = false
        for node in renders[DefaultDrawLevel].resolvedNodes():
          if node.kind == nkText and node.renderedText() == frontend.statusLabel.text:
            foundText = true
            check node.screenBox.x > findButton.frame().maxX
            check node.screenBox.x + node.screenBox.w <= bar.bounds().maxX
        check foundText

  test "native tabs select, reorder, and close Moe buffers":
    let
      root = createTempDir("merenda-kosmo-native-tabs-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tabs Test"))
    defer:
      frontend.close()
    frontend.contentView.frame = rect(0, 0, 640, 480)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)

    let models = frontend.documentTabs.models()
    check models.len == 2
    check models[0].title == "first.txt"
    check models[1].title == "second.txt"
    check frontend.documentTabs.selectedIdentifier == models[1].identifier
    frontend.documentTabs.selectedIdentifier = models[0].identifier
    check frontend.documentTabs.selectedIdentifier == models[0].identifier
    check frontend.editorView.editor.tabs()[0].active
    check frontend.documentTabs.move(0, 1)
    check frontend.editorView.editor.tabs()[1].title == "first.txt"
    check frontend.documentTabs.closeTab(frontend.documentTabs[1])
    check frontend.editorView.editor.tabs().len == 1
    check frontend.documentTabs.models().len == 1
    check "NORMAL" in frontend.statusLabel.text
    check "second.txt" in frontend.statusLabel.text

  test "status bar shows the active full file path after Git status":
    let
      root = createTempDir("merenda-kosmo-status-path-", "")
      nested = root / "nested"
      filePath = nested / "status.txt"
    createDir(nested)
    writeFile(filePath, "status")
    require execShellCmd("git -C " & quoteShell(root) & " init -qb status-path") == 0
    require execShellCmd(
      "git -C " & quoteShell(root) &
        " -c user.name=Test -c user.email=test@example.test -c commit.gpgsign=false" &
        " commit --allow-empty -qm initial"
    ) == 0
    defer:
      removeFile(filePath)
      removeDir(nested)
      removeDir(root)

    let frontend =
      newKosmoApplication(newApplication("Kosmo Status Path Test"), filePath = root)
    defer:
      frontend.close()
    require frontend.openPath(filePath)

    let deadline = getMonoTime() + initDuration(seconds = 60)
    while "Git: status-path" notin frontend.statusLabel.text and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard frontend.editorView.editor.pollGitStatus()
      frontend.editorView.refresh()
      sleep(10)

    let
      statusText = frontend.statusLabel.text
      gitPosition = statusText.find("Git: status-path")
      pathPosition = statusText.find(absolutePath(filePath))
    check gitPosition >= 0
    check pathPosition > gitPosition
    check statusText.endsWith(absolutePath(filePath))

  test "File menu opens a new blank editor tab":
    let
      frontend = newKosmoApplication(newApplication("Kosmo New Tab Test"))
      fileMenu = frontend.application.mainMenu()[1].submenu()
      newItem = fileMenu[KosmoNewFileAction]
      initialTabCount = frontend.documentTabs.len
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.window.makeFirstResponder(frontend.editorView)

    require not newItem.isNil
    check newItem.perform(Responder(frontend.editorView))
    check frontend.documentTabs.len == initialTabCount + 1
    check frontend.documentTabs.selectedItem().title == "No Name"
    check frontend.editorView.editor.tabs()[^1].filePath.isNone
    check frontend.editorPane.contentView == View(frontend.editorView)
    check frontend.window.firstResponder() == Responder(frontend.editorView)

  test "double clicking a preview tab promotes it":
    let
      root = createTempDir("merenda-kosmo-preview-tab-promotion-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
      thirdPath = root / "third.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    writeFile(thirdPath, "third")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeFile(thirdPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Preview Tab Promotion"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.frame = rect(0, 0, 640, 480)
    frontend.contentView.layoutSubtreeIfNeeded()

    check frontend.editorView.previewFile(firstPath)
    check frontend.editorView.previewFile(secondPath)
    var tabs = frontend.editorView.editor.tabs()
    check tabs.len == 1
    check tabs[0].title == "second.txt"
    check tabs[0].temporary

    check frontend.editorView.previewFile(firstPath)
    tabs = frontend.editorView.editor.tabs()
    check tabs.len == 1
    check tabs[0].title == "first.txt"
    check tabs[0].temporary

    let tabPoint =
      frontend.documentTabs.pointToWindow(frontend.documentTabs.tabRect(0).center())
    check frontend.window.mouseDownAt(tabPoint, clickCount = 2)
    check frontend.window.mouseUpAt(tabPoint, clickCount = 2)
    tabs = frontend.editorView.editor.tabs()
    check tabs.len == 1
    check tabs[0].title == "first.txt"
    check not tabs[0].temporary

    check frontend.window.mouseDownAt(tabPoint, clickCount = 2)
    check frontend.window.mouseUpAt(tabPoint, clickCount = 2)
    check frontend.editorView.editor.tabs().len == 1
    check not frontend.editorView.editor.tabs()[0].temporary

    check frontend.editorView.previewFile(thirdPath)
    tabs = frontend.editorView.editor.tabs()
    check tabs.len == 2
    check tabs[0].title == "first.txt"
    check not tabs[0].temporary
    check tabs[1].title == "third.txt"
    check tabs[1].temporary

  test "Markdown tabs preview live Moe buffers and toggle to syntax":
    let
      root = createTempDir("merenda-kosmo-markdown-tabs-", "")
      markdownPath = root / "README.md"
      textPath = root / "notes.txt"
      source = "# Kosmo\n\n| Feature | State |\n| --- | --- |\n| Preview | Ready |\n"
    writeFile(markdownPath, source)
    writeFile(textPath, "ordinary text")
    defer:
      removeFile(markdownPath)
      removeFile(textPath)
      removeDir(root)

    let app = newApplication("Kosmo Markdown Tabs Test")
    app.setAppearance(initAppearance(initAquaTheme()))
    let frontend = newKosmoApplication(app)
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.frame = rect(0, 0, 720, 480)
    frontend.contentView.layoutSubtreeIfNeeded()

    check frontend.openPath(markdownPath)
    let markdownId = frontend.editorView.editor.tabs()[0].id
    check frontend.editorView.markdownMode(markdownId) == kmmPreview
    check frontend.editorPane.contentView == View(frontend.editorPane.markdownView)
    check frontend.editorPane.markdownView.markdown.strip() == source.strip()
    require frontend.editorPane.markdownView.waitForMarkdownParsing()
    check "Kosmo" in frontend.editorPane.markdownView.textStorage.stringValue()
    check "Preview" in frontend.editorPane.markdownView.textStorage.stringValue()

    let controls = frontend.editorPane.markdownControls
    frontend.editorPane.layoutSubtreeIfNeeded()
    controls.layoutSubtreeIfNeeded()
    check not controls.hidden
    check controls.modeButton.accessibilityLabel == "Edit Markdown source"
    check controls.colorModeButton.title == "Dark"
    check controls.markdownColorMode == kmcmLight
    let originalFontSize = controls.markdownFontSize
    let
      controlsFrame = controls.frame()
      previewFrame = frontend.editorPane.markdownView.frame()
      paneBounds = frontend.editorPane.bounds()
    check abs(controlsFrame.minX) < 0.01'f32
    check abs(controlsFrame.maxX - paneBounds.maxX) < 0.01'f32
    check abs(controlsFrame.minY - frontend.documentTabs.frame().maxY) < 0.01'f32
    check controlsFrame.maxY <= previewFrame.minY
    let controlTitles = View(controls).renderedTexts()
    for title in ["</>", "Dark", "A−", "A+"]:
      check title in controlTitles
    check "…" notin controlTitles
    for button in [
      controls.modeButton, controls.colorModeButton, controls.decreaseFontButton,
      controls.increaseFontButton,
    ]:
      let standardButton = newButton(button.title)
      standardButton.appearance = button.effectiveAppearance()
      standardButton.reservedTitles = button.reservedTitles()
      check abs(button.frame().size.width - standardButton.sizeThatFits().width) <
        0.01'f32

    let lightBackground = frontend.editorPane.markdownView.markdownStyle.backgroundColor
    frontend.window.setAppearance(initAppearance(initDarkBSDTheme()))
    check controls.markdownColorMode == kmcmDark
    check controls.colorModeButton.title == "Light"
    check frontend.editorPane.markdownView.markdownStyle.backgroundColor !=
      lightBackground
    frontend.window.setAppearance(initAppearance(initAquaTheme()))
    check controls.markdownColorMode == kmcmLight
    check controls.colorModeButton.title == "Dark"
    check frontend.editorPane.markdownView.markdownStyle.backgroundColor ==
      lightBackground

    check frontend.window.clickAt(
      controls.colorModeButton.pointToWindow(controls.colorModeButton.bounds().center())
    )
    check controls.markdownColorMode == kmcmDark
    check controls.colorModeButton.title == "Light"
    check "Light" in View(controls).renderedTexts()
    check frontend.editorPane.markdownView.markdownStyle.backgroundColor !=
      lightBackground

    check frontend.window.clickAt(
      controls.increaseFontButton.pointToWindow(
        controls.increaseFontButton.bounds().center()
      )
    )
    check controls.markdownFontSize > originalFontSize
    check frontend.editorPane.markdownView.markdownStyle.bodyFontSize ==
      controls.markdownFontSize
    check frontend.window.clickAt(
      controls.decreaseFontButton.pointToWindow(
        controls.decreaseFontButton.bounds().center()
      )
    )
    check controls.markdownFontSize == originalFontSize

    check frontend.window.clickAt(
      controls.modeButton.pointToWindow(controls.modeButton.bounds().center())
    )
    check frontend.editorView.markdownMode(markdownId) == kmmSyntax
    check frontend.editorPane.contentView == View(frontend.editorView)
    check frontend.editorPane.markdownView.markdown.strip() == source.strip()
    check not controls.hidden
    check controls.modeButton.title == "MD"

    check frontend.editorView.editor.handleKey("i")
    check frontend.editorView.editor.handleTextInput("## Unsaved\n")
    check frontend.editorView.editor.handleKey("Esc")
    frontend.editorView.refresh()
    check "## Unsaved" in frontend.editorView.editor.bufferText(markdownId).get

    check frontend.window.clickAt(
      controls.modeButton.pointToWindow(controls.modeButton.bounds().center())
    )
    check frontend.editorView.markdownMode(markdownId) == kmmPreview
    check frontend.editorPane.contentView == View(frontend.editorPane.markdownView)
    check "## Unsaved" in frontend.editorPane.markdownView.markdown
    check "## Unsaved" notin readFile(markdownPath)

    check frontend.openPath(textPath)
    check frontend.editorPane.contentView == View(frontend.editorView)
    check "## Unsaved" in frontend.editorPane.markdownView.markdown
    check controls.hidden

  test "SVG and Mermaid files can switch between preview and source":
    let
      root = createTempDir("merenda-kosmo-diagram-tabs-", "")
      svgPath = root / "diagram.svg"
      mermaidPath = root / "flow.mmd"
      app = newApplication("Kosmo Diagram Tabs Test")
      frontend = newKosmoApplication(app, monitorsGitStatus = false)
    defer:
      frontend.close()
      removeDir(root)
    writeFile(
      svgPath, "<svg viewBox='0 0 140 40'><text x='6' y='22'>SVG label</text></svg>"
    )
    writeFile(mermaidPath, "flowchart LR\n  A[Mermaid label] --> B[Done]\n")
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.frame = rect(0, 0, 720, 480)
    frontend.contentView.layoutSubtreeIfNeeded()

    for (path, name, label) in [
      (svgPath, "SVG", "SVG label"), (mermaidPath, "Mermaid", "Mermaid label")
    ]:
      require frontend.openPath(path)
      let
        pane = frontend.editorPane
        preview = pane.markdownView
        controls = pane.markdownControls
      require not preview.isNil
      require preview.waitForMarkdownParsing()
      require preview.waitForMarkdownLayout()
      check pane.contentView == View(preview)
      check not controls.hidden
      check controls.modeButton.accessibilityLabel() == "Edit " & name & " source"
      check label in View(preview).renderedTexts()

      let button = controls.modeButton
      discard button.send(performClick(), ActionArgs(sender: button))
      check pane.contentView == View(frontend.editorView)
      check button.accessibilityLabel() == "Preview " & name
      discard button.send(performClick(), ActionArgs(sender: button))
      check pane.contentView == View(preview)

  test "Markdown preview opens local links through Kosmo tabs":
    let
      root = createTempDir("merenda-kosmo-markdown-links-", "")
      docs = root / "docs"
      markdownPath = root / "README.md"
      relativeTarget = docs / "target file.md"
      absoluteTarget = root / "absolute.txt"
      fileUrlTarget = root / "file target.txt"
      imagePath = root / "preview.png"
      fileUrl = "file://" & absolutePath(fileUrlTarget).replace(" ", "%20")
      source = """
[relative](docs/target%20file.md#details)
[absolute]($1#details)
[file URL]($2#details)
[missing](docs/missing.txt)
[fragment](#details)
[web](https://example.test/guide)
[mail](mailto:reader@example.test)
[other](vscode://file/example)
[directory](docs/)
![Local image](preview.png)
"""
        .replace("$1", absolutePath(absoluteTarget))
        .replace("$2", fileUrl)
    createDir(docs)
    writeFile(relativeTarget, "# Relative target\n")
    writeFile(absoluteTarget, "absolute target")
    writeFile(fileUrlTarget, "file URL target")
    copyFile(TestImagePath, imagePath)
    writeFile(markdownPath, source)
    defer:
      removeFile(markdownPath)
      removeFile(relativeTarget)
      removeFile(absoluteTarget)
      removeFile(fileUrlTarget)
      removeFile(imagePath)
      removeDir(docs)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Markdown Links Test"))
    defer:
      frontend.close()
    let initialRoot = frontend.fileTree.rootPath
    frontend.contentView.frame = rect(0, 0, 720, 480)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(markdownPath)
    require frontend.editorPane.markdownView.waitForMarkdownParsing()

    var preview = frontend.editorPane.markdownView
    require preview.waitForMarkdownLayout()
    check not preview.clickMarkdownLink("missing")
    check preview.clickMarkdownLink("fragment")
    check preview.clickMarkdownLink("web")
    check preview.clickMarkdownLink("mail")
    check preview.clickMarkdownLink("other")
    check preview.clickMarkdownLink("directory")
    require preview.clickMarkdownImage("preview.png")
    check frontend.editorPane.contentView of KosmoImageView
    check frontend.documentTabs.selectedItem().title == "preview.png"
    check frontend.editorView.editor.tabs().len == 1
    require frontend.openPath(markdownPath)
    require preview.waitForMarkdownLayout()
    check normalizedPath(frontend.fileTree.rootPath) == normalizedPath(initialRoot)

    check preview.clickMarkdownLink("relative")
    check frontend.editorView.editor.tabs().len == 2
    check frontend.editorView.editor.tabs()[^1].filePath.get ==
      absolutePath(relativeTarget)
    preview = frontend.editorPane.markdownView
    require preview.waitForMarkdownParsing()
    check frontend.editorPane.contentView == View(preview)
    check preview.markdown.strip() == "# Relative target"

    check frontend.openPath(markdownPath)
    preview = frontend.editorPane.markdownView
    require preview.waitForMarkdownParsing()
    require preview.waitForMarkdownLayout()
    check preview.clickMarkdownLink("absolute")
    check frontend.editorView.editor.tabs().len == 3
    check frontend.editorView.editor.tabs()[^1].filePath.get ==
      absolutePath(absoluteTarget)

    check frontend.openPath(markdownPath)
    preview = frontend.editorPane.markdownView
    require preview.waitForMarkdownParsing()
    require preview.waitForMarkdownLayout()
    check preview.clickMarkdownLink("file URL")
    check frontend.editorView.editor.tabs().len == 4
    check frontend.editorView.editor.tabs()[^1].filePath.get ==
      absolutePath(fileUrlTarget)

  test "chat transcript opens file references and web links":
    let
      root = createTempDir("merenda-kosmo-chat-links-", "")
      chatDirectory = root / "nested"
      localPath = chatDirectory / "source file.nim"
      barePath = chatDirectory / "other.nim"
      app = newApplication("Chat links")
      browser = app.recordOpenedUrls()
      manager = newKosmoWindowManager(app)
      previousClaude = getEnv(ClaudeConfigDirectoryEnvironment)
      previousCodex = getEnv(CodexHomeEnvironment)
    createDir(chatDirectory)
    writeFile(localPath, "first\nsecond\nthird\n")
    writeFile(barePath, "first\nsecond\nthird\n")
    putEnv(ClaudeConfigDirectoryEnvironment, root / "claude")
    putEnv(CodexHomeEnvironment, root / "codex")
    defer:
      manager.close()
      putEnv(ClaudeConfigDirectoryEnvironment, previousClaude)
      putEnv(CodexHomeEnvironment, previousCodex)
      removeDir(root)

    let frontend = newKosmoApplication(manager, root, monitorsGitStatus = false)
    frontend.show()
    require frontend.showAgentSessions(root)
    require frontend.editorPane.contentView of KosmoAgentPanel
    let panel = KosmoAgentPanel(frontend.editorPane.contentView)
    require panel.waitForAgentSessions()
    let
      encodedPath = localPath.replace('\\', '/').replace(" ", "%20")
      fileUrl =
        (if encodedPath.startsWith('/'): "file://" else: "file:///") & encodedPath
      source = """
[Relative source](source%20file.nim:2:3)
[Bare source](other.nim:3)
[File URL]($1#L2)
[Web page](https://example.test/guide?q=nim#install)
[Missing file](missing.nim)
""".replace(
        "$1", fileUrl
      )
    var session = AgentSession(provider: apCodex, id: "chat-links", cwd: chatDirectory)
    session.prompts.add AgentPrompt(
      text: "Show the reference material",
      items: @[ChatItem(kind: ciReply, markdown: source)],
    )
    panel.applySessions(@[], session)
    let view = panel.markdownView
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    check not view.clickMarkdownLink("Missing file")
    check view.clickMarkdownLink("Web page")
    check browser.openedUrls == @["https://example.test/guide?q=nim#install"]
    require view.clickMarkdownLink("Relative source")
    check frontend.editorView.editor.tabs()[^1].filePath.get() == localPath
    check frontend.editorView.editor.bufferCursor() ==
      KosmoBufferCursor(line: 1, column: 2)
    require view.clickMarkdownLink("Bare source")
    check frontend.editorView.editor.tabs()[^1].filePath.get() == barePath
    check frontend.editorView.editor.bufferCursor() == KosmoBufferCursor(line: 2)
    require view.clickMarkdownLink("File URL")
    var fileUrlOpened = false
    for tab in frontend.editorView.editor.tabs():
      fileUrlOpened = fileUrlOpened or (tab.active and tab.filePath == some(localPath))
    check fileUrlOpened
    check frontend.editorView.editor.bufferCursor() == KosmoBufferCursor(line: 1)

  test "closing the last Markdown tab releases its rendered images":
    let
      root = createTempDir("merenda-kosmo-markdown-close-", "")
      markdownPath = root / "README.md"
      imagePath = root / "preview.png"
    writeFile(markdownPath, "# Preview\n\n![Preview](preview.png)\n")
    copyFile(TestImagePath, imagePath)
    defer:
      removeFile(markdownPath)
      removeFile(imagePath)
      removeDir(root)

    clearImageCache()
    let frontend = newKosmoApplication(newApplication("Kosmo Markdown Close Test"))
    defer:
      frontend.close()
    check frontend.openPath(markdownPath)
    require frontend.editorPane.markdownView.waitForMarkdownParsing()
    require frontend.editorPane.markdownView.waitForMarkdownLayout()
    let renders = buildRenders(frontend.editorPane.markdownView)
    var
      renderedImageId: ImageId
      foundImage = false
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkImage:
        renderedImageId = node.image.id
        foundImage = true
        break
    require foundImage
    check hasImage(renderedImageId)
    check frontend.documentTabs.len == 1

    check frontend.documentTabs.closeTab(frontend.documentTabs[0])
    check frontend.editorPane.contentView == View(frontend.editorView)
    check frontend.editorPane.markdownView.markdown == ""
    require frontend.editorPane.markdownView.waitForMarkdownParsing()
    discard buildRenders(frontend.editorPane.markdownView)
    check not hasImage(renderedImageId)

  test "application shortcuts save close and cycle the focused editor tabs":
    let
      root = createTempDir("merenda-kosmo-shortcuts-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Shortcuts Test"))
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.window.makeFirstResponder(frontend.editorView)
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)
    check frontend.editorView.editor.tabs()[1].active
    let tabShortcutModifiers =
      frontend.shortcutProfile().primaryModifiers() + {nimkit.kmShift}

    check frontend.window.dispatchKeyDown(
      KeyEvent(
        key: keyLeftBracket,
        keyCode: keyLeftBracket.ord,
        modifiers: tabShortcutModifiers,
      )
    )
    check frontend.editorView.editor.tabs()[0].active
    check frontend.window.dispatchKeyDown(
      KeyEvent(
        key: keyRightBracket,
        keyCode: keyRightBracket.ord,
        modifiers: tabShortcutModifiers,
      )
    )
    check frontend.editorView.editor.tabs()[1].active

    check frontend.editorView.editor.handleKey("i")
    check frontend.editorView.editor.handleTextInput("!")
    check frontend.editorView.editor.handleKey("Esc")
    check frontend.editorView.editor.tabs()[1].modified
    check frontend.application.mainMenu().performKeyEquivalent(
      KeyEvent(key: keyS, keyCode: keyS.ord, modifiers: shortcutModifiers()),
      Responder(frontend.editorView),
    )
    check not frontend.editorView.editor.tabs()[1].modified
    check "!" in readFile(secondPath)

    when defined(macosx) or defined(macos):
      check frontend.window.dispatchKeyDown(
        KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmCommand})
      )
    else:
      check frontend.window.dispatchKeyDown(
        KeyEvent(key: keyF4, keyCode: keyF4.ord, modifiers: {kmControl})
      )
    check frontend.editorView.editor.tabs().len == 1
    check frontend.editorView.editor.tabs()[0].title == "first.txt"

  test "JSON can customize Kosmo application shortcuts":
    let
      root = createTempDir("merenda-kosmo-shortcut-config-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
      bindingsPath = root / "keybindings.json"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    writeFile(bindingsPath, """{"kosmo.nextTab": "ctrl-w ctrl-j"}""")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeFile(bindingsPath)
      removeDir(root)

    let frontend = newKosmoApplication(
      newApplication("Kosmo Shortcut Config Test"), keyBindingsPath = bindingsPath
    )
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.window.makeFirstResponder(frontend.editorView)
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)
    let tabShortcutModifiers =
      frontend.shortcutProfile().primaryModifiers() + {nimkit.kmShift}

    check frontend.window
      .keyBindings()
      .commandFor(
        KeyEvent(
          key: keyRightBracket,
          keyCode: keyRightBracket.ord,
          modifiers: tabShortcutModifiers,
        )
      ).isNone
    check frontend.editorView.editor.tabs()[1].active
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyW, keyCode: keyW.ord, modifiers: {kmControl})
    )
    check frontend.editorView.editor.tabs()[1].active
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: keyJ, keyCode: keyJ.ord, modifiers: {kmControl})
    )
    check frontend.editorView.editor.tabs()[0].active

  test "the primary quit shortcut terminates Kosmo through the application lifecycle":
    let
      app = newApplication("Kosmo Quit Shortcut Test")
      frontend = newKosmoApplication(app)
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.window.makeFirstResponder(frontend.editorView)
    check not app.isTerminating

    check frontend.window.dispatchKeyDown(
      KeyEvent(
        key: keyQ,
        keyCode: keyQ.ord,
        modifiers: frontend.shortcutProfile().primaryModifiers(),
      )
    )
    check app.isTerminating

  test "primary-number shortcuts focus the file browser and editor panels":
    let
      root = createTempDir("merenda-kosmo-panel-shortcuts-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
      frontend = newKosmoApplication(newApplication("Kosmo Panel Shortcuts Test"))
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      frontend.close()
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    check frontend.openPath(firstPath)
    check frontend.openPath(secondPath)

    let
      sourceTabs = frontend.documentTabs
      tabRect = sourceTabs.tabRect(0)
      start = sourceTabs.pointToWindow(
        initPoint(
          tabRect.minX + tabRect.size.width * 0.5'f32,
          tabRect.minY + tabRect.size.height * 0.5'f32,
        )
      )
      drop = frontend.dockView.pointToWindow(
        initPoint(
          frontend.dockView.bounds().maxX - 4.0'f32,
          frontend.dockView.bounds().minY +
            frontend.dockView.bounds().size.height * 0.5'f32,
        )
      )
    check frontend.window.mouseDownAt(start)
    check frontend.window.mouseDraggedAt(drop)
    check frontend.window.mouseUpAt(drop)
    frontend.contentView.layoutSubtreeIfNeeded()

    let groups = frontend.editorGroups()
    require groups.len == 2
    let primaryShortcutModifiers = frontend.shortcutProfile().primaryModifiers()
    check frontend.window.dispatchKeyDown(
      KeyEvent(key: key2, keyCode: key2.ord, modifiers: primaryShortcutModifiers)
    )
    check frontend.window.firstResponder == groups[0].editorView

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: key1, keyCode: key1.ord, modifiers: primaryShortcutModifiers)
    )
    check frontend.sidebarTabs.selectedIndex == 0
    check frontend.window.firstResponder == frontend.fileTree

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: key3, keyCode: key3.ord, modifiers: primaryShortcutModifiers)
    )
    check frontend.window.firstResponder == groups[1].editorView

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: key2, keyCode: key2.ord, modifiers: primaryShortcutModifiers)
    )
    check frontend.window.sendAction(actionSelector(KosmoSplitHorizontalAction))
    frontend.contentView.layoutSubtreeIfNeeded()
    let positionedGroups = frontend.editorGroups()
    require positionedGroups.len == 3

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: key3, keyCode: key3.ord, modifiers: primaryShortcutModifiers)
    )
    check frontend.window.firstResponder == positionedGroups[2].editorView

    check frontend.window.dispatchKeyDown(
      KeyEvent(key: key4, keyCode: key4.ord, modifiers: primaryShortcutModifiers)
    )
    check frontend.window.firstResponder == positionedGroups[1].editorView

proc splitTerminalPane(frontend: KosmoApplication) =
  let terminal = newKosmoTerminalView()
  doAssert frontend.openDocument(
    newKosmoPaneDocument("ownership-terminal", "Terminal", terminal)
  )
  doAssert frontend.window.sendAction(actionSelector(KosmoSplitVerticalAction))
  frontend.contentView.layoutSubtreeIfNeeded()
  doAssert frontend.editorGroups().len == 2
  doAssert frontend.editorGroups()[1].pane.documentTabs.len == 1

proc tabCountNamed(frontend: KosmoApplication, title: string): int =
  for group in frontend.editorGroups():
    group.editorView.refresh()
    for model in group.pane.documentTabs.models():
      if model.title == title:
        inc result

suite "Kosmo pane file ownership":
  test "opening the same preview from another pane reuses its existing tab":
    let
      root = createTempDir("kosmo-pane-existing-", "")
      basePath = root / "base.txt"
      targetPath = root / "target.txt"
      app = newApplication("Pane file ownership")
      frontend = newKosmoApplication(app, filePath = root, monitorsGitStatus = false)
    defer:
      frontend.close()
      removeDir(root)
    writeFile(basePath, "base")
    writeFile(targetPath, "target")
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    require frontend.openPath(basePath)
    frontend.splitTerminalPane()
    frontend.preferEditorPanes = false
    require frontend.showFileExplorer()
    frontend.fileTree.onOpenFile()(targetPath, fodTemporary)
    check frontend.tabCountNamed("target.txt") == 1
    require frontend.window.makeFirstResponder(frontend.editorGroups()[0].editorView)
    require frontend.showFileExplorer()
    frontend.fileTree.onOpenFile()(targetPath, fodTemporary)
    check frontend.tabCountNamed("target.txt") == 1

  test "a preview in another pane preserves the first pane's preview":
    let
      root = createTempDir("kosmo-pane-preview-", "")
      basePath = root / "base.txt"
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
      app = newApplication("Pane file ownership")
      frontend = newKosmoApplication(app, filePath = root, monitorsGitStatus = false)
    defer:
      frontend.close()
      removeDir(root)
    writeFile(basePath, "base")
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    require frontend.openPath(basePath)
    frontend.splitTerminalPane()
    frontend.preferEditorPanes = false
    require frontend.showFileExplorer()
    frontend.fileTree.onOpenFile()(firstPath, fodTemporary)
    check frontend.tabCountNamed("first.txt") == 1
    require frontend.window.makeFirstResponder(frontend.editorGroups()[0].editorView)
    require frontend.showFileExplorer()
    frontend.fileTree.onOpenFile()(secondPath, fodTemporary)
    check frontend.tabCountNamed("first.txt") == 1
    check frontend.tabCountNamed("second.txt") == 1

  test "a first file in a terminal pane does not replace another pane's blank tab":
    let
      root = createTempDir("kosmo-pane-blank-", "")
      targetPath = root / "target.txt"
      app = newApplication("Pane file ownership")
      frontend = newKosmoApplication(app, filePath = root, monitorsGitStatus = false)
    defer:
      frontend.close()
      removeDir(root)
    writeFile(targetPath, "target")
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    frontend.splitTerminalPane()
    frontend.preferEditorPanes = false
    require frontend.showFileExplorer()
    frontend.fileTree.onOpenFile()(targetPath, fodTemporary)
    check frontend.tabCountNamed("target.txt") == 1
    check frontend.editorGroups()[0].pane.documentTabs.models()[0].title == "No Name"

  test "editor tabs prefer panes without terminals when enabled":
    let
      root = createTempDir("kosmo-prefer-editor-pane-", "")
      targetPath = root / "target.txt"
      secondPath = root / "second.txt"
      app = newApplication("Preferred editor pane")
      frontend = newKosmoApplication(app, filePath = root, monitorsGitStatus = false)
    defer:
      frontend.close()
      removeDir(root)
    writeFile(targetPath, "target")
    writeFile(secondPath, "second")
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    frontend.splitTerminalPane()
    let groups = frontend.editorGroups()
    require frontend.preferEditorPanes()
    require frontend.showFileExplorer()
    frontend.fileTree.onOpenFile()(targetPath, fodPermanent)
    check groups[0].pane.documentTabs.models()[0].title == "target.txt"
    check groups[1].pane.documentTabs.len == 1
    require frontend.window.makeFirstResponder(groups[1].pane.contentView)
    require frontend.newEditorTab()
    check groups[0].pane.documentTabs.len == 2
    check groups[1].pane.documentTabs.len == 1

    frontend.preferEditorPanes = false
    require frontend.window.makeFirstResponder(groups[1].pane.contentView)
    require frontend.openPath(secondPath)
    check groups[1].pane.documentTabs.len == 2
    check groups[1].pane.documentTabs.models()[^1].title == "second.txt"

  test "editor tabs fall back to the terminal pane when no other pane exists":
    let frontend = newKosmoApplication(
      newApplication("Terminal fallback"), monitorsGitStatus = false
    )
    defer:
      frontend.close()
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    require frontend.openDocument(
      newKosmoPaneDocument("fallback-terminal", "Terminal", newKosmoTerminalView())
    )
    require frontend.newEditorTab()
    check frontend.editorGroups()[0].pane.documentTabs.len == 3

  test "editor placement checks the selected tab and falls back when all show terminals":
    let
      app = newApplication("Selected terminal pane preference")
      frontend = newKosmoApplication(app, monitorsGitStatus = false)
    defer:
      frontend.close()
    app.addWindow(frontend.window)
    frontend.window.setContentView(frontend.contentView)
    frontend.contentView.layoutSubtreeIfNeeded()
    app.activateWindow(frontend.window)
    frontend.splitTerminalPane()
    let
      groups = frontend.editorGroups()
      first = groups[0].pane.documentTabs
      second = groups[1].pane.documentTabs
      firstEditorId = first.models()[0].identifier
    require frontend.window.makeFirstResponder(groups[0].editorView)
    require frontend.openDocument(
      newKosmoPaneDocument("first-terminal", "Terminal", newKosmoTerminalView())
    )
    first.selectedIdentifier = firstEditorId
    require first.selectedIdentifier == firstEditorId
    check groups[0].pane.contentView == View(groups[0].editorView)
    let initialFirstCount = first.len
    require frontend.newEditorTab()
    check first.len == initialFirstCount + 1
    check second.len == 1

    require frontend.window.makeFirstResponder(groups[1].pane.contentView)
    require frontend.newEditorTab()
    check first.len == initialFirstCount + 2
    check second.len == 1

    first.selectedIdentifier = "first-terminal"
    require first.selectedIdentifier == "first-terminal"
    require frontend.window.makeFirstResponder(groups[1].pane.contentView)
    require frontend.newEditorTab()
    check first.len == initialFirstCount + 2
    check second.len == 2
    check second.models()[^1].title == "No Name"

proc openContextTabs(frontend: KosmoApplication, paths: openArray[string]) =
  frontend.window.setContentView(frontend.contentView)
  frontend.contentView.frame = rect(0, 0, 640, 480)
  frontend.contentView.layoutSubtreeIfNeeded()
  for path in paths:
    require frontend.openPath(path)

suite "Kosmo tab context menu":
  test "right clicking an etab opens a menu with close options":
    let
      root = createTempDir("kosmo-tab-context-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Test"))
    defer:
      frontend.close()
    frontend.openContextTabs([firstPath, secondPath])

    let tabs = frontend.editorView.documentTabs
    require tabs.len == 2
    let tabPoint = tabs.pointToWindow(tabs.tabRect(0).center())
    require frontend.window.rightMouseDownAt(tabPoint)
    let menu = frontend.contentView.contextMenuIn()
    require not menu.isNil
    check menu.title == "Tab Actions"
    require menu.items().len == 5
    check menu.items()[0].title == "Close"
    check menu.items()[1].title == "Close others"
    check menu.items()[2].isSeparatorItem()
    check menu.items()[3].title == "Duplicate right"
    check menu.items()[4].title == "Duplicate below"
    for index in [0, 1, 3, 4]:
      check menu.items()[index].enabled
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyEscape, keyCode: keyEscape.ord)
    )
    check not frontend.window.hasActiveTransientSession()
    check frontend.editorView.editor.tabs().len == 2

  test "right clicking the strip outside an etab opens no menu":
    let
      root = createTempDir("kosmo-tab-context-empty-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Empty"))
    defer:
      frontend.close()
    frontend.openContextTabs([firstPath, secondPath])

    let tabs = frontend.editorView.documentTabs
    require tabs.len == 2
    let emptyPoint = tabs.pointToWindow(
      initPoint(tabs.bounds().maxX - 4.0'f32, tabs.bounds().minY + 17.0'f32)
    )
    check not frontend.window.rightMouseDownAt(emptyPoint)
    check frontend.contentView.contextMenuIn().isNil
    check frontend.editorView.editor.tabs().len == 2

  test "the close option closes the clicked etab, not the selection":
    let
      root = createTempDir("kosmo-tab-context-close-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Close"))
    defer:
      frontend.close()
    frontend.openContextTabs([firstPath, secondPath])

    let tabs = frontend.editorView.documentTabs
    require tabs.len == 2
    check tabs.selectedItem().title == "second.txt"
    let tabPoint = tabs.pointToWindow(tabs.tabRect(0).center())
    require frontend.window.rightMouseDownAt(tabPoint)
    let menu = frontend.contentView.contextMenuIn()
    require not menu.isNil
    require menu.items()[0].perform(frontend.window)
    check frontend.editorView.editor.tabs().len == 1
    check frontend.editorView.editor.tabs()[0].title == "second.txt"
    check tabs.models().len == 1
    check tabs.selectedItem().title == "second.txt"
    # A click outside the popup dismisses it after the close moved the focus.
    discard frontend.window.clickAt(
      tabs.pointToWindow(initPoint(tabs.bounds().maxX - 4.0'f32, 17.0'f32))
    )
    check not frontend.window.hasActiveTransientSession()

  test "the close-others option keeps the clicked etab":
    let
      root = createTempDir("kosmo-tab-context-others-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
      thirdPath = root / "third.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    writeFile(thirdPath, "third")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeFile(thirdPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Others"))
    defer:
      frontend.close()
    frontend.openContextTabs([firstPath, secondPath, thirdPath])

    let tabs = frontend.editorView.documentTabs
    require tabs.len == 3
    let tabPoint = tabs.pointToWindow(tabs.tabRect(0).center())
    require frontend.window.rightMouseDownAt(tabPoint)
    let menu = frontend.contentView.contextMenuIn()
    require not menu.isNil
    let closeOthers = menu.menuItemForAction("kosmo.editorTabs.closeOthers")
    require not closeOthers.isNil
    require closeOthers.perform(frontend.window)
    check frontend.editorView.editor.tabs().len == 1
    check frontend.editorView.editor.tabs()[0].title == "first.txt"
    check tabs.models().len == 1
    check tabs.selectedItem().title == "first.txt"
    check frontend.editorView.editor.tabs()[0].active
    discard frontend.window.clickAt(
      tabs.pointToWindow(initPoint(tabs.bounds().maxX - 4.0'f32, 17.0'f32))
    )
    check not frontend.window.hasActiveTransientSession()

  test "the close-others option closes only tabs in the clicked split":
    let
      root = createTempDir("kosmo-tab-context-splits-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
      thirdPath = root / "third.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    writeFile(thirdPath, "third")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeFile(thirdPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Splits"))
    defer:
      frontend.close()
    frontend.openContextTabs([firstPath, secondPath, thirdPath])
    require frontend.window.makeFirstResponder(frontend.editorView)
    require frontend.window.sendAction(actionSelector(KosmoSplitHorizontalAction))
    frontend.contentView.layoutSubtreeIfNeeded()

    let groups = frontend.editorGroups()
    require groups.len == 2
    let tabs = groups[0].editorView.documentTabs
    let otherTabs = groups[1].editorView.documentTabs
    require tabs.len == 2
    require otherTabs.len == 1
    check tabs[0].title == "first.txt"
    check tabs[1].title == "second.txt"
    check otherTabs[0].title == "third.txt"
    let tabPoint = tabs.pointToWindow(tabs.tabRect(0).center())
    require frontend.window.rightMouseDownAt(tabPoint)
    let menu = frontend.contentView.contextMenuIn()
    require not menu.isNil
    let closeOthers = menu.menuItemForAction("kosmo.editorTabs.closeOthers")
    require not closeOthers.isNil
    check closeOthers.enabled
    require closeOthers.perform(frontend.window)
    check frontend.editorGroups().len == 2
    require tabs.len == 1
    require otherTabs.len == 1
    check tabs[0].title == "first.txt"
    check otherTabs[0].title == "third.txt"
    check groups[0].editorView.editor.tabs().len == 2
    # Performing the item leaves the popup open; a click outside dismisses it.
    discard frontend.window.clickAt(
      tabs.pointToWindow(initPoint(tabs.bounds().maxX - 4.0'f32, 17.0'f32))
    )
    check not frontend.window.hasActiveTransientSession()

    # The remaining tab in the other split cannot enable the action here.
    require frontend.window.rightMouseDownAt(tabPoint)
    let nextMenu = frontend.contentView.contextMenuIn()
    require not nextMenu.isNil
    let nextCloseOthers = nextMenu.menuItemForAction("kosmo.editorTabs.closeOthers")
    require not nextCloseOthers.isNil
    check not nextCloseOthers.enabled
    require frontend.window.dispatchKeyDown(
      KeyEvent(key: keyEscape, keyCode: keyEscape.ord)
    )
    check not frontend.window.hasActiveTransientSession()

  test "the duplicate options create splits of the clicked etab":
    let
      root = createTempDir("kosmo-tab-context-duplicate-", "")
      firstPath = root / "first.txt"
      secondPath = root / "second.txt"
    writeFile(firstPath, "first")
    writeFile(secondPath, "second")
    defer:
      removeFile(firstPath)
      removeFile(secondPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Duplicate"))
    defer:
      frontend.close()
    frontend.openContextTabs([firstPath, secondPath])

    let tabs = frontend.editorView.documentTabs
    require tabs.len == 2
    check tabs.selectedItem().title == "second.txt"
    let tabPoint = tabs.pointToWindow(tabs.tabRect(0).center())
    require frontend.window.rightMouseDownAt(tabPoint)
    let menu = frontend.contentView.contextMenuIn()
    require not menu.isNil
    let duplicateRight = menu.menuItemForAction("kosmo.editorTabs.duplicateRight")
    let duplicateBelow = menu.menuItemForAction("kosmo.editorTabs.duplicateBelow")
    require not duplicateRight.isNil
    require not duplicateBelow.isNil
    check duplicateRight.enabled
    check duplicateBelow.enabled

    # Duplicating the clicked etab opens it in a new split to the right and
    # keeps the original pane's tabs.
    require duplicateRight.perform(frontend.window)
    frontend.contentView.layoutSubtreeIfNeeded()
    var groups = frontend.editorGroups()
    require groups.len == 2
    check groups[0].pane.documentTabs.models().len == 2
    check groups[1].pane.documentTabs.models().len == 1
    check groups[1].pane.documentTabs.models()[0].title == "first.txt"
    check groups[1].pane.documentTabs.selectedItem().title == "first.txt"
    check groups[0].pane.documentTabs.selectedItem().title == "second.txt"

    # Duplicating below opens another split of the same etab below its pane.
    require duplicateBelow.perform(frontend.window)
    frontend.contentView.layoutSubtreeIfNeeded()
    groups = frontend.editorGroups()
    require groups.len == 3
    check groups[0].pane.documentTabs.models().len == 2
    check groups[1].pane.documentTabs.models()[0].title == "first.txt"
    check groups[2].pane.documentTabs.models()[0].title == "first.txt"
    check groups[2].pane.documentTabs.selectedItem().title == "first.txt"
    check frontend.editorView.editor.tabs().len == 2
    discard frontend.window.clickAt(
      tabs.pointToWindow(initPoint(tabs.bounds().maxX - 4.0'f32, 17.0'f32))
    )
    check not frontend.window.hasActiveTransientSession()

  test "close others resumes after an accepted unsaved changes confirmation":
    let
      root = createTempDir("kosmo-tab-context-confirm-", "")
      keepPath = root / "keep.txt"
      dirtyPath = root / "dirty.txt"
      lastPath = root / "last.txt"
    writeFile(keepPath, "keep")
    writeFile(dirtyPath, "dirty")
    writeFile(lastPath, "last")
    defer:
      removeFile(keepPath)
      removeFile(dirtyPath)
      removeFile(lastPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Confirm"))
    defer:
      frontend.close()
    frontend.openContextTabs([keepPath, dirtyPath, lastPath])

    let tabs = frontend.editorView.documentTabs
    require tabs.len == 3
    # Select the middle tab and modify it so its close defers to the
    # confirmation.
    require frontend.window.makeFirstResponder(frontend.editorView)
    tabs.selectedIndex = 1
    require tabs.selectedIndex == 1
    require frontend.editorView.editor.handleKey("i")
    require frontend.editorView.editor.handleTextInput("!")
    require frontend.editorView.editor.handleKey("Esc")
    check frontend.editorView.editor.tabs()[1].modified

    # Close others on the first tab: the dirty tab defers to the sheet while
    # the last tab waits for the batch to resume. Activate the item through
    # the popup's own handling so the popup closes right after the action,
    # exactly like a click on the item.
    let tabPoint = tabs.pointToWindow(tabs.tabRect(0).center())
    require frontend.window.rightMouseDownAt(tabPoint)
    let popupButton = frontend.contentView.contextPopupIn()
    require not popupButton.isNil
    let menu = frontend.contentView.contextMenuIn()
    require not menu.isNil
    let closeOthers = menu.menuItemForAction("kosmo.editorTabs.closeOthers")
    require not closeOthers.isNil
    let othersIndex = menu.items().find(closeOthers)
    require othersIndex == 1
    require popupButton.dispatchPopupKeyDown(
      KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord)
    )
    require popupButton.dispatchPopupKeyDown(
      KeyEvent(key: keyEnter, keyCode: keyEnter.ord)
    )
    check frontend.contentView.contextPopupIn().isNil

    # Accepting the confirmation closes the dirty tab and resumes the batch.
    let session = frontend.application.modalSession()
    require not session.isNil
    check session.window.title == "Unsaved Changes"
    require session.window.clickModalButton("Discard")
    check frontend.application.modalSession().isNil
    check frontend.editorView.editor.tabs().len == 1
    check frontend.editorView.editor.tabs()[0].title == "keep.txt"
    check tabs.selectedItem().title == "keep.txt"
    check frontend.editorView.editor.tabs()[0].active
    # The menu stays open while the sheet was up; a click outside dismisses it.
    discard frontend.window.clickAt(
      tabs.pointToWindow(initPoint(tabs.bounds().maxX - 4.0'f32, 17.0'f32))
    )
    check not frontend.window.hasActiveTransientSession()

    # Cancelling a confirmation stops the batch and keeps the tabs open.
    require frontend.openPath(dirtyPath)
    require frontend.window.makeFirstResponder(frontend.editorView)
    require frontend.editorView.editor.handleKey("i")
    require frontend.editorView.editor.handleTextInput("?")
    require frontend.editorView.editor.handleKey("Esc")
    check frontend.editorView.editor.tabs()[1].modified
    require frontend.window.rightMouseDownAt(tabPoint)
    let nextMenu = frontend.contentView.contextMenuIn()
    require not nextMenu.isNil
    let nextCloseOthers = nextMenu.menuItemForAction("kosmo.editorTabs.closeOthers")
    require not nextCloseOthers.isNil
    require nextCloseOthers.perform(frontend.window)
    let cancelledSession = frontend.application.modalSession()
    require not cancelledSession.isNil
    require cancelledSession.window.clickModalButton("Cancel")
    check frontend.application.modalSession().isNil
    check frontend.editorView.editor.tabs().len == 2
    check frontend.editorView.editor.tabs()[1].modified
    check tabs.selectedItem().title == "dirty.txt"

  test "close others keeps a dirty tab when closing is disabled":
    let
      root = createTempDir("kosmo-tab-context-eligibility-", "")
      keepPath = root / "keep.txt"
      dirtyPath = root / "dirty.txt"
      lastPath = root / "last.txt"
    writeFile(keepPath, "keep")
    writeFile(dirtyPath, "dirty")
    writeFile(lastPath, "last")
    defer:
      removeFile(keepPath)
      removeFile(dirtyPath)
      removeFile(lastPath)
      removeDir(root)

    let frontend = newKosmoApplication(newApplication("Kosmo Tab Context Eligibility"))
    defer:
      frontend.close()
    frontend.openContextTabs([keepPath, dirtyPath, lastPath])

    let tabs = frontend.editorView.documentTabs
    require tabs.len == 3
    # Select the middle tab and modify it so a close would defer to the
    # confirmation when the tab is eligible.
    require frontend.window.makeFirstResponder(frontend.editorView)
    tabs.selectedIndex = 1
    require tabs.selectedIndex == 1
    require frontend.editorView.editor.handleKey("i")
    require frontend.editorView.editor.handleTextInput("!")
    require frontend.editorView.editor.handleKey("Esc")
    check frontend.editorView.editor.tabs()[1].modified
    let dirtyIdentifier = tabs[1].identifier()
    let tabPoint = tabs.pointToWindow(tabs.tabRect(0).center())

    # With closing disabled for the strip, the Close menu item is disabled and
    # the popup initially highlights "Close others". Activating it neither
    # prompts nor closes and the batch stops.
    block stripClosingDisabled:
      tabs.allowsClosing = false
      require frontend.window.rightMouseDownAt(tabPoint)
      let popupButton = frontend.contentView.contextPopupIn()
      require not popupButton.isNil
      # The Close menu item uses the same eligibility check as the close
      # operation and is disabled while closing is unavailable.
      let menu = frontend.contentView.contextMenuIn()
      require not menu.isNil
      let closeItem = menu.menuItemForAction("kosmo.editorTabs.close")
      require not closeItem.isNil
      check not closeItem.enabled
      require popupButton.dispatchPopupKeyDown(
        KeyEvent(key: keyEnter, keyCode: keyEnter.ord)
      )
      check frontend.application.modalSession().isNil
      check tabs.len == 3
      check tabs[1].identifier() == dirtyIdentifier
      check frontend.editorView.editor.tabs()[1].modified
      tabs.allowsClosing = true

    # With the dirty tab item not closeable, the clicked etab is still
    # closeable, so the Close menu item stays enabled; activating the
    # highlighted "Close others" keeps every tab because the batch stops at
    # the etab that is not closeable.
    block dirtyTabNotCloseable:
      let item = tabs[dirtyIdentifier]
      require not item.isNil
      item.closeable = false
      require frontend.window.rightMouseDownAt(tabPoint)
      let popupButton = frontend.contentView.contextPopupIn()
      require not popupButton.isNil
      # The same eligibility check keeps the Close menu item enabled for the
      # clicked etab, which is closeable, even though the dirty etab is not.
      let menu = frontend.contentView.contextMenuIn()
      require not menu.isNil
      let closeItem = menu.menuItemForAction("kosmo.editorTabs.close")
      require not closeItem.isNil
      check closeItem.enabled
      require popupButton.dispatchPopupKeyDown(
        KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord)
      )
      require popupButton.dispatchPopupKeyDown(
        KeyEvent(key: keyEnter, keyCode: keyEnter.ord)
      )
      check frontend.application.modalSession().isNil
      check tabs.len == 3
      check frontend.editorView.editor.tabs()[1].modified
