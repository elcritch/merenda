import std/[importutils, monotimes, options, os, strutils, tempfiles, unittest]

include ../../apps/hnbrowser/hnbrowser

privateAccess(HnAccount)
privateAccess(UrlAssetHandle)

suite "Hacker News reader interaction":
  test "cached articles load asynchronously and superseded results leave the new article loading":
    let
      root = createTempDir("merenda-hn-article-", "")
      loader = newUrlAssetLoader("hn-article-test", cacheDirectory = root)
      browser = newHnBrowser(loader)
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
    writeFile(loader.cachedAssetPath(second.url), "<p>Second article</p>")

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

  test "article readiness updates the card without rebuilding the list":
    let
      root = createTempDir("merenda-hn-article-card-", "")
      loader = newUrlAssetLoader("hn-article-card-test", cacheDirectory = root)
      browser = newHnBrowser(loader)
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
      browser = newHnBrowser(loader)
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
      browser = HnBrowser(
        viewer: newHtmlView(style = readerStyle()),
        comments: newHtmlView(style = threadStyle()),
      )
      controls = browser.readerControls()
      decrease = Button(controls.viewWithIdentifier("decrease-font"))
      increase = Button(controls.viewWithIdentifier("increase-font"))
      heading = browser.viewer.markdownStyle().headingFontSizes[0]
    defer:
      controls.clear()
    require increase.sendAction()
    check browser.viewer.markdownStyle().bodyFontSize == ReaderFontSize + 1
    check browser.comments.markdownStyle().bodyFontSize == ReaderFontSize + 1
    check browser.viewer.markdownStyle().headingFontSizes[0] > heading
    require decrease.sendAction()
    check browser.viewer.markdownStyle().bodyFontSize == ReaderFontSize
    browser.changeReaderFontSize(100)
    require increase.sendAction()
    check browser.viewer.markdownStyle().bodyFontSize == MaximumReaderFontSize
    browser.changeReaderFontSize(-100)
    require decrease.sendAction()
    check browser.comments.markdownStyle().bodyFontSize == MinimumReaderFontSize

  test "handles vote and fold links only from the comments view":
    let browser = HnBrowser(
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

  test "the Comments tab ignores an old request for the same story":
    let
      root = createTempDir("merenda-hn-comment-selection-", "")
      loader = newUrlAssetLoader("hn-comments-test", cacheDirectory = root)
      browser = newHnBrowser(loader)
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
      browser = newHnBrowser(loader)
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
    const configEnv = (when defined(windows): "APPDATA" else: "XDG_CONFIG_HOME")
    let
      root = createTempDir("merenda-hn-pages-", "")
      session = root / "merenda-hn-browser" / "session"
      previousConfig = getEnv(configEnv)
      hadConfig = existsEnv(configEnv)
      loader = newUrlAssetLoader("hn-browser-test", cacheDirectory = root / "cache")
    putEnv(configEnv, root)
    defer:
      loader.close()
      if hadConfig:
        putEnv(configEnv, previousConfig)
      else:
        delEnv(configEnv)
      removeDir(root)
    let browser = HnBrowser(
      loader: loader,
      account: HnAccount(),
      stories: newArrayController(),
      loading: newSigil(true),
      status: newSigil(""),
      user: newSigil(""),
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
      page & "<a id='me' href='user?id=ada'>ada</a>",
      "",
    )
    check browser.account.signedIn
    check not browser.loading{}

    browser.reload()
    browser.accountPageDidLoad(browser.frontPageRequest, HnUrl, page, "")
    check not browser.account.signedIn
    check browser.user{}.len == 0
    check not fileExists(session)
