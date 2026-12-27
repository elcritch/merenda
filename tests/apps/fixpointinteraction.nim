import std/[importutils, monotimes, options, os, strutils, tempfiles, unittest]
from std/unicode import runeLen

include fixpoint/fixpoint

privateAccess(HnAccount)
privateAccess(UrlAssetHandle)

proc waitForReader(view: HtmlView): bool =
  ## Wait for `view` to parse, render and lay out text after an HTML change.
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while getMonoTime() < deadline:
    discard view.waitForMarkdownParsing()
    discard view.waitForMarkdownRendering()
    discard view.waitForMarkdownLayout()
    if view.textView().textStorage().len() > 0 and not view.isMarkdownParsing() and
        not view.isMarkdownRendering():
      return true
    sleep(1)

const ConfigEnvironment = (when defined(windows): "APPDATA" else: "XDG_CONFIG_HOME")

suite "Fixpoint reader interaction":
  test "opens the existing Hacker News session and read history":
    let
      root = createTempDir("merenda-fixpoint-state-", "")
      state = root / "merenda-hn-browser"
      previousConfig = getEnv(ConfigEnvironment)
      hadConfig = existsEnv(ConfigEnvironment)
    putEnv(ConfigEnvironment, root)
    defer:
      if hadConfig:
        putEnv(ConfigEnvironment, previousConfig)
      else:
        delEnv(ConfigEnvironment)
      removeDir(root)

    createDir(state)
    writeFile(state / "session", "user=ada&session")
    writeFile(state / "read-stories", "101\n")
    let
      loader = newUrlAssetLoader("fixpoint-state-test", cacheDirectory = root / "cache")
      browser = newFixpointApp(loader)
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()

    check browser.user{} == "ada"
    check "101" in browser.read

  test "Control-scroll triples the article's wheel movement":
    let
      root = createTempDir("merenda-hn-article-scroll-", "")
      loader = newUrlAssetLoader("hn-article-scroll-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      scroll = browser.viewer.scrollView()
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      removeDir(root)
    let
      normal = scroll.scrollWheelDelta(ScrollEvent(deltaY: -1))
      fast = scroll.scrollWheelDelta(ScrollEvent(deltaY: -1, modifiers: {kmControl}))
    check normal.y == WheelLine
    check fast.y == normal.y * 3

  test "cached articles load asynchronously and superseded results leave the new article loading":
    let
      root = createTempDir("merenda-hn-article-", "")
      loader = newUrlAssetLoader("hn-article-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      first = Story(id: "101", url: "https://example.com/first.html")
      second = Story(id: "102", url: "https://example.com/second.html")
      invalid = Story(id: "103", url: "file:///unavailable.html")
      spinner = browser.articlePane.spinner
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      removeDir(root)
    for story in [first, second, invalid]:
      browser.storyData[story.id] = story
    writeFile(loader.cachedAssetPath(first.url), "<p>First article</p>")
    # Exercise the extractor and loading indicator with a text-only page.
    writeFile(loader.cachedAssetPath(second.url), "Second article")

    browser.showArticle(first)
    let firstGeneration = browser.articleGeneration[].load(moRelaxed)
    require spinner.animating
    check not spinner.hidden()
    check "Loading " in browser.viewer.html()
    let scheduler = sharedApplication().animationScheduler()
    discard scheduler.tick(initDuration(milliseconds = 225))
    check spinner.animationPhase > 0

    browser.showArticle(second)
    browser.articleExtracted(firstGeneration, "<p>First article</p>", "")
    check spinner.animating
    check "Loading " in browser.viewer.html()
    let deadline = getMonoTime() + initDuration(seconds = 10)
    while spinner.animating and getMonoTime() < deadline:
      discard browser.viewer.pollMarkdownParsing()
      discard browser.viewer.textView().layoutManager().layoutSnapshot()
      if spinner.animating:
        sleep(1)
    check not spinner.animating
    check spinner.hidden()
    let stoppedPhase = spinner.animationPhase
    discard scheduler.tick(initDuration(milliseconds = 225))
    check spinner.animationPhase == stoppedPhase
    check "Second article" in browser.viewer.html()
    check browser.articleStates.getOrDefault(first.id) == asNone
    check browser.articleStates.getOrDefault(second.id) == asReady

    browser.showArticle(invalid)
    require spinner.animating
    let errorDeadline = getMonoTime() + initDuration(seconds = 10)
    while spinner.animating and getMonoTime() < errorDeadline:
      discard browser.viewer.pollMarkdownParsing()
      discard browser.viewer.textView().layoutManager().layoutSnapshot()
      if spinner.animating:
        sleep(1)
    check not spinner.animating
    check spinner.hidden()
    check "Could not load the article" in browser.viewer.html()
    check browser.articleStates.getOrDefault(invalid.id) == asFailed

  test "a redirected image story reuses the original download":
    let
      root = createTempDir("merenda-hn-image-", "")
      loader = newUrlAssetLoader("hn-image-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      story = Story(id: "101", url: "https://example.test/image")
      path = loader.cachedAssetPath(story.url)
      destination = "https://cdn.example.test/photo.heic"
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      removeDir(root)
    browser.storyData[story.id] = story
    copyFile(
      currentSourcePath().parentDir.parentDir.parentDir / "data" / "img1.png", path
    )
    writeFile(path & ".media-type", "application/octet-stream")
    writeFile(path & ".response-url", destination)
    browser.showArticle(story)
    require browser.viewer.waitForReader()
    check browser.viewer.baseUrl == destination
    check "<img src=\"" & story.url & "\">" in browser.viewer.html()
    check loader.pendingCount() == 0

  test "article readiness updates the card without rebuilding the list":
    let
      root = createTempDir("merenda-hn-article-card-", "")
      loader = newUrlAssetLoader("hn-article-card-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      selection = browser.stories.selectionController()
      first = Story(id: "first", title: "First story")
      second = Story(id: "second", title: "Second story")
    var builds = 0
    let rows = newCollectionRows(
      browser.collection,
      browser.stories,
      proc(row: DirectView, controller: ArrayController, id: string) =
        discard controller
        inc builds
        row.storyCard(browser, id),
    )
    defer:
      rows.close()
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      removeDir(root)
    selection.disconnect(selectionControllerDidChange, browser)
    for story in [first, second]:
      browser.storyData[story.id] = story
    browser.read.incl(first.id)
    browser.articleStates[first.id] = asLoading
    browser.articleId = first.id
    browser.collection.frame = rect(0, 0, 350, 240)
    browser.stories.setItems([modelItem(first.id), modelItem(second.id)])
    rows.flushBindings()
    browser.collection.layoutSubtreeIfNeeded()
    let card = browser.collection.viewWithIdentifier("story-" & first.id)
    require not card.isNil
    let marker = card.viewWithIdentifier("state")
    require marker of Label
    check Label(marker).stringValue() == "loading…"

    builds = 0
    browser.articlePresentation = asReady
    browser.articleViewportDidRender()
    check browser.articleStates[first.id] == asReady
    check Label(marker).stringValue() == "read"
    check builds == 0

  test "story cards take their selection color from every bundled theme":
    let
      clear = fill(color(0, 0, 0, 0))
      card = controlStyle(srView, classes = @[StoryCardClass])
      selected = controlStyle(srView, {ssSelected}, classes = @[StoryCardClass])
    for name in [
      "aqua", "banner", "darkbsd", "macos", "macos-dark", "macos-adaptive", "peachy",
      "punch", "seafoam", "seafoam-dark", "synthwave83", "windows11", "windows11-dark",
      "gtk4", "gtk4-dark",
    ]:
      checkpoint(name)
      let
        base = initThemeByName(name)
        styled = parseCssTheme(FixpointCss, base)
        selection = base.resolveColor(
          controlStyle(srTextView), StyleSelectionColor, color(0, 0, 0)
        )
      check styled.diagnostics.len == 0
      check styled.theme.resolveFill(selected, clear, StyleBackgroundFill) ==
        fill(selection)
      check styled.theme.resolveFill(card, clear, StyleBackgroundFill) != clear

  test "story page buttons follow More and return to the previous page":
    const
      firstPage =
        "<a id='me' href='user?id=ada'>ada</a>" &
        "<table><tr class='athing' id='101'><td><span class='titleline'>" &
        "<a href='https://example.com/first'>First</a></span></td></tr></table>" &
        "<a class='morelink' href='news?p=2&amp;next=102'>More</a>"
      secondPage =
        "<a id='me' href='user?id=ada'>ada</a>" &
        "<table><tr class='athing' id='102'><td><span class='titleline'>" &
        "<a href='https://example.com/second'>Second</a></span></td></tr></table>"
      secondUrl = HnUrl & "news?p=2&next=102"
    let
      root = createTempDir("merenda-hn-pagination-", "")
      loader = newUrlAssetLoader("hn-pagination-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      controls = browser.storyPageControls()
      back = Button(controls.viewWithIdentifier("previous-page"))
      next = Button(controls.viewWithIdentifier("next-page"))
    browser.account.close()
    browser.account = HnAccount(cookie: "user=ada&session")
    defer:
      controls.clear()
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      removeDir(root)
    check not back.enabled()
    check not next.enabled()
    browser.reload()
    browser.accountPageDidLoad(browser.frontPageRequest, HnUrl, firstPage, "")
    controls.flushBindings()
    check next.enabled()

    require next.sendAction()
    let failed = browser.frontPageRequest
    require failed != 0
    check browser.frontPageUrl == secondUrl
    controls.flushBindings()
    check not next.enabled()
    browser.accountPageDidLoad(failed, secondUrl, "", "Temporary failure")
    controls.flushBindings()
    check browser.storyPageHistory.len == 0
    check next.enabled()

    require next.sendAction()
    let current = browser.frontPageRequest
    browser.accountPageDidLoad(failed, secondUrl, secondPage, "")
    check browser.loading{}
    browser.accountPageDidLoad(current, secondUrl, secondPage, "")
    controls.flushBindings()
    check browser.storyPageHistory == @[secondUrl]
    check browser.stories.sourceLen() == 1
    for item in browser.stories.sourceItems():
      check item.identifier == "102"
    check back.enabled()
    check not next.enabled()

    require back.sendAction()
    check browser.frontPageUrl == HnUrl
    browser.accountPageDidLoad(browser.frontPageRequest, HnUrl, firstPage, "")
    controls.flushBindings()
    check browser.storyPageHistory.len == 0
    check browser.stories.sourceLen() == 1
    for item in browser.stories.sourceItems():
      check item.identifier == "101"
    check not back.enabled()
    check next.enabled()

  test "reader text controls resize both tabs and keep sizes in range":
    let
      thread = Story(title: "Thread").commentsHtml(
        [
          Comment(
            id: "101", user: "ada", age: "1 hour ago", html: "<p>Example reply.</p>"
          )
        ]
      )
      browser = FixpointApp(
        viewer: newHtmlView(style = readerStyle()),
        comments: newHtmlView(thread, style = threadStyle()),
        replyBox: newHnReplyBox(),
      )
      controls = browser.readerControls()
      decrease = Button(controls.viewWithIdentifier("decrease-font"))
      increase = Button(controls.viewWithIdentifier("increase-font"))
      colorMode = Button(controls.viewWithIdentifier("reader-color-mode"))
      picker = PopupMenuButton(controls.viewWithIdentifier("themes"))
      heading = browser.viewer.markdownStyle().headingFontSizes[0]
    defer:
      controls.clear()
    proc checkBylineFontSize(bodySize: float32) =
      require browser.comments.waitForMarkdownParsing()
      require browser.comments.waitForMarkdownRendering()
      let storage = browser.comments.textStorage()
      let text = storage.stringValue()
      let bylineIndex = text.find("ada")
      let bodyIndex = text.find("Example reply.")
      require bylineIndex >= 0 and bodyIndex >= 0
      check storage.attributesAt(text[0 ..< bylineIndex].runeLen()).fontSize ==
        bodySize * 0.875'f32
      check storage.attributesAt(text[0 ..< bodyIndex].runeLen()).fontSize == bodySize

    check picker.title() == "Dark"
    check colorMode.icon.len == sunIcon().len
    checkBylineFontSize(ReaderFontSize)
    require increase.sendAction()
    check browser.viewer.markdownStyle().bodyFontSize == ReaderFontSize + 1
    check browser.comments.markdownStyle().bodyFontSize == ReaderFontSize + 1
    check browser.viewer.markdownStyle().headingFontSizes[0] > heading
    checkBylineFontSize(ReaderFontSize + 1)
    require colorMode.sendAction()
    controls.flushBindings()
    check picker.title() == "GitHub Light"
    check colorMode.icon.len == moonIcon().len
    check browser.viewer.markdownStyle().backgroundColor.r > 0.5'f32
    check browser.comments.markdownStyle().backgroundColor ==
      browser.viewer.markdownStyle().backgroundColor
    check browser.viewer.markdownStyle().bodyFontSize == ReaderFontSize + 1
    let themes = picker.menu()
    var dracula: MenuItem
    for index in 0 ..< themes.len():
      if themes[index].title() == "Dracula":
        dracula = themes[index]
    require not dracula.isNil
    require dracula.perform(browser)
    controls.flushBindings()
    check picker.title() == "Dracula"
    check dracula.state() == bsOn
    check themes[1].state() == bsOff
    check colorMode.icon.len == sunIcon().len
    check browser.viewer.markdownStyle().backgroundColor.r < 0.5'f32
    check browser.comments.markdownStyle().backgroundColor ==
      browser.viewer.markdownStyle().backgroundColor
    require decrease.sendAction()
    check browser.viewer.markdownStyle().bodyFontSize == ReaderFontSize
    checkBylineFontSize(ReaderFontSize)
    browser.changeReaderFontSize(100)
    require increase.sendAction()
    check browser.viewer.markdownStyle().bodyFontSize == MaximumReaderFontSize
    browser.changeReaderFontSize(-100)
    require decrease.sendAction()
    check browser.comments.markdownStyle().bodyFontSize == MinimumReaderFontSize

  test "article and comment margins adapt to the available reader width":
    let browser = newFixpointApp()
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      browser.loader.close()
    check browser.commentsTab.view() == browser.commentsPane
    for pane in [browser.articlePane, browser.commentsPane]:
      for (width, padding) in [
        (500.0'f32, 0.0'f32),
        (650.0'f32, 25.0'f32),
        (1000.0'f32, 100.0'f32),
        (500.0'f32, 0.0'f32),
      ]:
        pane.frame = rect(0, 0, width, 400)
        pane.layoutSubtreeIfNeeded()
        let frame = pane.viewer.frame()
        check frame.origin.x == padding
        check frame.size.width == width - 2 * padding
        check frame.size.height == 400.0'f32
      check pane.backgroundColor() == pane.viewer.markdownStyle().backgroundColor
    let spinnerFrame = browser.articlePane.spinner.frame()
    check spinnerFrame.origin.x + spinnerFrame.size.width / 2 == 250.0'f32
    browser.readerThemeSelection = newSigil(readerTheme())
    browser.setReaderTheme(readerTheme(light = true))
    for pane in [browser.articlePane, browser.commentsPane]:
      check pane.backgroundColor() == pane.viewer.markdownStyle().backgroundColor
      check pane.backgroundColor() ==
        readerTheme(light = true).palette.background.toColor()

  test "reader tools sit above the article and paging sits below the story list":
    let
      browser = FixpointApp(
        collection: newCollectionView(),
        tabs: newTabView(),
        loading: newSigil(false),
        pageNavigation: newSigil[set[StoryPageChange]]({spNext}),
        status: newSigil("30 stories, updated 14:35"),
        user: newSigil("reader"),
        karma: newSigil("1234"),
      )
      root = browser.browserContent()
    let heading = Label(root.viewWithIdentifier("title"))
    require not heading.isNil
    check heading.stringValue() == "Fixpoint"

    proc controlRect(identifier: string): Rect =
      let control = root.viewWithIdentifier(identifier)
      require not control.isNil
      control.rectToView(control.bounds(), root)

    for width in [760.0'f32, 1280.0'f32]:
      root.frame = rect(0, 0, width, 640)
      root.layoutSubtreeIfNeeded()
      check root.viewWithIdentifier("load").isNil
      let
        storyList = browser.collection.rectToView(browser.collection.bounds(), root)
        reader = browser.tabs.rectToView(browser.tabs.bounds(), root)
        login = controlRect("login")
        karma = controlRect("karma")
        themes = controlRect("themes")
        colorMode = controlRect("reader-color-mode")
        increase = controlRect("increase-font")
        status = controlRect("status")
        refresh = controlRect("refresh")
        back = controlRect("previous-page")
        next = controlRect("next-page")
      check login.maxX <= storyList.maxX
      check karma.size.width > 0 and karma.maxX < login.minX
      check themes.minX >= reader.minX
      check themes.size.width >= 160.0'f32
      check themes.maxX < colorMode.minX
      check themes.size.height >= colorMode.size.height - 1.0'f32
      check increase.maxX <= reader.maxX
      check increase.maxY <= reader.minY
      check status.minY >= storyList.maxY
      check status.maxX < refresh.minX
      check refresh.maxX < back.minX
      check back.maxX < next.minX

  test "handles vote and fold links only from the comments view":
    let browser = FixpointApp(
      account: HnAccount(cookie: "user=ada&session"),
      viewer: newHtmlView(),
      comments: newHtmlView(),
      status: newSigil(""),
      votes: {"101": VoteLinks(up: HnUrl & "vote?id=101&how=up&auth=token")}.toTable,
    )
    let handler = HnLinkHandler(browser: browser)
    initResponder(handler)
    discard handler.withProtocol(HnLinks)

    for link in [vdUp.voteHref("101"), foldHref("101")]:
      check not handler
        .trySendLocal(
          tvClickedLink(),
          (textView: browser.viewer.textView(), link: link, range: TextRange()),
        )
        .get()
    check browser.account.pending.len == 0
    check "101" notin browser.collapsed

    for link in [vdUp.voteHref("101"), foldHref("101")]:
      check handler
        .trySendLocal(
          tvClickedLink(),
          (textView: browser.comments.textView(), link: link, range: TextRange()),
        )
        .get()
    check browser.account.pending.len == 1
    check "101" in browser.collapsed

  test "Enter or a click opens a story, while moving the selection does not":
    let
      root = createTempDir("merenda-hn-activation-", "")
      loader = newUrlAssetLoader("hn-activation-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      selection = browser.stories.selectionController()
      first = Story(id: "201", url: "https://example.com/first.html")
      second = Story(id: "202", url: "https://example.com/second.html")
      rows = newCollectionRows(
        browser.collection,
        browser.stories,
        proc(row: DirectView, controller: ArrayController, id: string) =
          discard controller
          row.storyCard(browser, id),
      )
    defer:
      rows.close()
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      removeDir(root)
    for story in [first, second]:
      browser.storyData[story.id] = story
      writeFile(loader.cachedAssetPath(story.url), "<p>Article " & story.id & "</p>")
    browser.collection.frame = rect(0, 0, 350, 240)
    browser.stories.setItems([modelItem(first.id), modelItem(second.id)])
    rows.flushBindings()

    selection.selectIdentifier(second.id)
    check browser.selectedId() == second.id
    check browser.articleId.len == 0

    browser.collection.activateItemAtIndex(1)
    check browser.articleId == second.id
    check browser.commentsStoryId == second.id
    check browser.read.contains(second.id)

  test "right opens the selected story and clears its unread dot":
    let
      root = createTempDir("merenda-hn-right-arrow-", "")
      previousConfig = getEnv(ConfigEnvironment)
      hadConfig = existsEnv(ConfigEnvironment)
    putEnv(ConfigEnvironment, root)
    defer:
      if hadConfig:
        putEnv(ConfigEnvironment, previousConfig)
      else:
        delEnv(ConfigEnvironment)
      removeDir(root)
    let
      loader = newUrlAssetLoader("hn-right-arrow-test", cacheDirectory = root / "cache")
      browser = newFixpointApp(loader)
      window = newWindow("Fixpoint navigation", rect(0, 0, 900, 600))
      first = Story(id: "201", title: "First", url: "https://example.com/first.html")
      second = Story(id: "202", title: "Second", url: "https://example.com/second.html")
      rows = newCollectionRows(
        browser.collection,
        browser.stories,
        proc(row: DirectView, controller: ArrayController, id: string) =
          discard controller
          row.storyCard(browser, id),
      )
    defer:
      rows.close()
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      window.close()
    for story in [first, second]:
      browser.storyData[story.id] = story
      writeFile(loader.cachedAssetPath(story.url), "<p>Article " & story.id & "</p>")
    window.setContentView(browser.browserContent())
    browser.handleColumnKeys(browser.collection, window)
    browser.stories.setItems([modelItem(first.id), modelItem(second.id)])
    rows.flushBindings()
    window.contentView().layoutSubtreeIfNeeded()
    browser.stories.selectionController.selectIdentifier(second.id)
    rows.flushBindings()
    browser.collection.layoutSubtreeIfNeeded()
    let
      firstCard = browser.collection.viewWithIdentifier("story-" & first.id)
      secondCard = browser.collection.viewWithIdentifier("story-" & second.id)
    require not firstCard.isNil and not secondCard.isNil
    let
      firstDot = Label(firstCard.viewWithIdentifier("unread"))
      secondDot = Label(secondCard.viewWithIdentifier("unread"))
    require not firstDot.isNil and not secondDot.isNil
    check firstDot.stringValue() == "•"
    check secondDot.stringValue() == "•"
    check browser.articleId.len == 0
    require window.makeFirstResponder(browser.collection)
    require window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord)
    )
    check browser.articleId == second.id
    check browser.commentsStoryId == second.id
    check second.id in browser.read
    check first.id notin browser.read
    check firstDot.stringValue() == "•"
    check secondDot.stringValue() == FigureSpace
    check window.firstResponder() == browser.viewer.textView()
    let generation = browser.articleGeneration[].load(moRelaxed)
    require window.makeFirstResponder(browser.collection)
    require window.dispatchKeyDown(KeyEvent(key: keyL, keyCode: keyL.ord))
    check browser.articleGeneration[].load(moRelaxed) == generation
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while browser.articleStates.getOrDefault(second.id) != asReady and
        getMonoTime() < deadline:
      discard browser.viewer.pollMarkdownParsing()
      discard browser.viewer.textView().layoutManager().layoutSnapshot()
      sleep(1)
    check browser.articleStates.getOrDefault(second.id) == asReady
    check "Article 202" in browser.viewer.html()
    check second.id in loadReadStories()

  test "Enter or right selects comments, arrows follow the thread and Enter folds":
    let browser = newFixpointApp()
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      browser.loader.close()
    let story = Story(id: "300", title: "Thread")
    browser.storyData[story.id] = story
    browser.threadStoryId = story.id
    for (id, depth) in [("a", 0), ("b", 1), ("c", 2), ("d", 0)]:
      browser.thread.add Comment(
        id: id, user: "user-" & id, depth: depth, html: "<p>text " & id & "</p>"
      )
    browser.comments.frame = rect(0, 0, 600, 800)
    browser.renderThread()
    require browser.comments.waitForReader()
    let anchors = browser.commentAnchors()
    require anchors.len == 4
    let text = browser.comments.textView().textStorage()
    check "user-a" in text.substring(anchors[0].range)
    check "text a" in text.substring(anchors[0].range)
    check "text b" notin text.substring(anchors[0].range)

    proc press(key: Key): bool =
      browser.handleReaderKey(2, KeyEvent(key: key))

    check not press(keyArrowDown) # Arrows scroll until Enter selects a comment.
    check not press(keyArrowLeft) # Left still steps back to the article.
    require press(keyArrowRight)
    check browser.selectedComment == "a"
    # The comment shows as a bar in the margin, not highlighted text.
    check browser.comments.textView().selectionDisplay == tsdMarginBar
    require press(keyArrowLeft)
    check browser.selectedComment.len == 0
    check browser.comments.textView().selectionDisplay == tsdHighlight
    require press(keyEnter)
    check browser.selectedComment == "a"
    for expected in ["b", "c", "d", "d"]:
      require press(keyArrowDown)
      check browser.selectedComment == expected
    for expected in ["c", "b"]:
      require press(keyK)
      check browser.selectedComment == expected

    require press(keyEnter)
    check "b" in browser.collapsed
    require browser.comments.waitForReader()
    let reselected = getMonoTime() + initDuration(seconds = 60)
    while browser.selectedCommentIndex(browser.commentAnchors()) < 0 and
        getMonoTime() < reselected:
      discard browser.comments.pollMarkdownParsing()
      sleep(1)
    check browser.selectedComment == "b"
    check browser.selectedCommentIndex(browser.commentAnchors()) >= 0
    # The folded comment's reply is hidden, so down goes on to d.
    require press(keyArrowDown)
    check browser.selectedComment == "d"

    require press(keyEscape)
    check browser.selectedComment.len == 0
    check browser.comments.textView().selectedRange().length == 0

  test "the reply box opens in the thread under its comment and keeps its draft":
    let browser = newFixpointApp()
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      browser.loader.close()
    # Signed in without a request: the test never posts.
    browser.account.cookie = "user=reader&token"
    let story = Story(id: "400", title: "Thread")
    browser.storyData[story.id] = story
    browser.threadStoryId = story.id
    for (id, depth) in [("a", 0), ("b", 1), ("c", 0)]:
      browser.thread.add Comment(
        id: id, user: "user-" & id, depth: depth, html: "<p>text " & id & "</p>"
      )
    browser.comments.frame = rect(0, 0, 600, 800)
    browser.renderThread()
    require browser.comments.waitForReader()

    proc textIndex(text: string): int =
      let shown = browser.comments.textView().textStorage().stringValue()
      shown[0 ..< shown.find(text)].runeLen

    proc placedBox(): Rect =
      require browser.comments.waitForReader()
      browser.comments.layoutSubtreeIfNeeded()
      browser.replyBox.frame()

    let box = browser.replyBox
    browser.openReply("b")
    check box.parentId == "b"
    check box.superview() == browser.comments.textView()
    let
      frame = placedBox()
      textView = browser.comments.textView()
      header = textView.characterRect(textIndex("user-b"))
    check not box.isHidden()
    # The box lies between the comment's text and the next comment, at the
    # comment's indent.
    check frame.minY >= textView.characterRect(textIndex("text b")).maxY
    check frame.maxY <= textView.characterRect(textIndex("user-c")).minY
    check abs(frame.minX - header.minX) < 1
    check frame.size.height >= ReplyBoxHeight * 0.8

    box.editor.stringValue = "Not yet"
    require browser.handleReplyKey(KeyEvent(key: keyEscape))
    check box.parentId.len == 0
    check box.superview().isNil
    check browser.replyDrafts["b"] == "Not yet"
    require browser.comments.waitForReader()
    check browser.draftRange().length == 0

    browser.openReply("b")
    check box.editor.stringValue == "Not yet"
    browser.postingReplies.incl "b"
    browser.closeReply()
    browser.openReply("b")
    check not box.editor.editable()
    check not box.post.enabled
    browser.replyDidFinish("b", story.id, "Hacker News did not take the reply.")
    check box.editor.editable()
    check "kept" in browser.status{}
    browser.replyDidFinish("b", story.id, "")
    check box.parentId.len == 0
    check "b" notin browser.replyDrafts

  test "Enter selects article blocks, arrows step through them and Enter folds":
    let browser = newFixpointApp()
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      browser.loader.close()
    browser.viewer.frame = rect(0, 0, 600, 800)
    browser.viewer.html =
      "<h2>Opening</h2><p>First paragraph.</p><h2>Closing</h2><p>Last paragraph.</p>"
    require browser.viewer.waitForReader()
    let textView = browser.viewer.textView()

    proc press(key: Key): bool =
      browser.handleReaderKey(1, KeyEvent(key: key))

    proc selectedText(): string =
      textView.textStorage().substring(textView.selectedRange())

    check not press(keyArrowDown)
    require press(keyEnter)
    check "Opening" in selectedText()
    check textView.selectionDisplay == tsdMarginBar
    require press(keyArrowDown)
    check "First paragraph." in selectedText()
    require press(keyArrowDown)
    check "Closing" in selectedText()
    require press(keyArrowUp)
    check "First paragraph." in selectedText()

    require press(keyEnter)
    require browser.viewer.waitForReader()
    let shown = textView.textStorage().stringValue()
    check "First paragraph." notin shown
    check "Last paragraph." in shown

    require press(keyEscape)
    check textView.selectedRange().length == 0
    check textView.selectionDisplay == tsdHighlight

  test "the Comments tab ignores an old request for the same story":
    let
      root = createTempDir("merenda-hn-comment-selection-", "")
      loader = newUrlAssetLoader("hn-comments-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      first = Story(id: "111", url: "https://example.com/first")
      second = Story(id: "222", url: "https://example.com/second")
      selection = browser.stories.selectionController()
    browser.account.close()
    browser.account = HnAccount(cookie: "user=ada&session")
    defer:
      browser.stopArticleLoading()
      loader.close()
      removeDir(root)
    selection.disconnect(selectionControllerDidChange, browser)
    browser.stories.setItems([modelItem(first.id), modelItem(second.id)])
    for story in [first, second]:
      browser.storyData[story.id] = story
    selection.selectIdentifier(first.id)
    browser.showComments(first)
    check browser.account.pending.len == 0
    browser.tabs.selectedItem = browser.commentsTab
    let original = browser.commentsRequest
    require original != 0

    selection.selectIdentifier(second.id)
    browser.showComments(second)
    browser.startComments()
    selection.selectIdentifier(first.id)
    browser.showComments(first)
    browser.startComments()
    let current = browser.commentsRequest
    require current > original
    check original notin browser.account.pending

    let page = "<a id='me' href='user?id=ada'>ada</a>"
    browser.accountPageDidLoad(original, first.id.commentsUrl(), page, "")
    check browser.commentsRequest == current
    check "Loading comments" in browser.comments.html()
    browser.accountPageDidLoad(current, first.id.commentsUrl(), page, "")
    check browser.threadStoryId == first.id
    check "No comments yet." in browser.comments.html()

  test "the visible Ask HN thread retries a cancelled shared download":
    let
      root = createTempDir("merenda-hn-comment-retry-", "")
      loader = newUrlAssetLoader("hn-comments-test", cacheDirectory = root)
      browser = newFixpointApp(loader)
      story = Story(id: "103", url: "103".commentsUrl())
      selection = browser.stories.selectionController()
    defer:
      browser.stopArticleLoading()
      browser.account.close()
      loader.close()
      removeDir(root)
    browser.account.cookie = ""
    selection.disconnect(selectionControllerDidChange, browser)
    browser.stories.setItems([modelItem(story.id)])
    browser.storyData[story.id] = story
    selection.selectIdentifier(story.id)
    browser.showComments(story)
    browser.articleId = story.id
    let cancelled =
      UrlAssetHandle(xResult: UrlAssetResult(url: story.url, state: ualsCancelled))
    browser.article = cancelled
    browser.commentsPage = cancelled
    browser.tabs.selectedItem = browser.commentsTab
    writeFile(loader.cachedAssetPath(story.url), "<p>An Ask HN post.</p>")

    browser.assetDidFinish(cancelled)
    check browser.commentsPage.isNil
    check browser.threadStoryId == story.id
    check "No comments yet." in browser.comments.html()

  test "an anonymous front page can finish after logging in":
    let
      root = createTempDir("merenda-hn-pages-", "")
      session = root / "merenda-hn-browser" / "session"
      previousConfig = getEnv(ConfigEnvironment)
      hadConfig = existsEnv(ConfigEnvironment)
      loader = newUrlAssetLoader("hn-browser-test", cacheDirectory = root / "cache")
    putEnv(ConfigEnvironment, root)
    defer:
      loader.close()
      if hadConfig:
        putEnv(ConfigEnvironment, previousConfig)
      else:
        delEnv(ConfigEnvironment)
      removeDir(root)
    let browser = FixpointApp(
      loader: loader,
      account: HnAccount(),
      stories: newArrayController(),
      loading: newSigil(true),
      status: newSigil(""),
      user: newSigil(""),
      karma: newSigil(""),
      replyBox: newHnReplyBox(),
    )
    let page = "<html><body></body></html>"
    writeFile(loader.cachedAssetPath(HnUrl), page)
    let anonymous = loader.load(HnUrl)
    require anonymous.succeeded()
    browser.frontPage = anonymous

    let cookie = "user=ada&session"
    createDir(session.parentDir())
    writeFile(session, cookie)
    browser.account.cookie = cookie
    browser.loginDidFinish("ada", "")
    check browser.account.pending.len == 1
    browser.assetDidFinish(anonymous)
    check browser.account.signedIn
    check browser.user{} == "ada"
    check browser.loading{}
    check fileExists(session)

    browser.accountPageDidLoad(
      browser.frontPageRequest,
      HnUrl,
      page & "<a id='me' href='user?id=ada'>ada</a> (<span id='karma'>42</span>)",
      "",
    )
    check browser.account.signedIn
    check not browser.loading{}
    check browser.karma{} == "42"

    browser.reload()
    browser.accountPageDidLoad(browser.frontPageRequest, HnUrl, page, "")
    check not browser.account.signedIn
    check browser.user{}.len == 0
    check browser.karma{}.len == 0
    check not fileExists(session)
