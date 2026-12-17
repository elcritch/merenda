## Fixpoint is a Hacker News reader with story cards on the left and tabs for
## the selected article and its comments on the right, rendered by `HtmlView`.
##
## The toolbar and the story cards are DirectViews. The cards are virtualized
## rows of a `CollectionView` backed by an `ArrayController`, so selecting a
## card goes through the controller's selection. The list sizes each card to
## its wrapped title. Pages download in the background through
## `UrlAssetLoader`; `parsing/` reads the front page and the comment threads
## and picks each article's readable content. `HtmlView` drops scripts and styles
## and resolves relative links and images against the article's address.
## Links open in the system browser. The left and right arrows step from the
## story list to the article, then to the comments, and back, like Miller
## columns; up and down move within the focused one. `h`, `j`, `k` and `l`
## act as the left, down, up and right arrows. `o` opens the selected story's
## article in the system browser and `c` opens its Hacker News page; a link
## above each article opens it too.
##
## Opened stories are remembered between launches: their titles dim and
## they are marked "read". Each comment's `[–]` folds it and its replies
## down to one line, and `[+N]` unfolds it.
##
## Log in to vote: the arrows beside stories and comments, or `u` for the
## selected story, upvote, and "unvote" takes a vote back. Signed in, the
## Hacker News pages come through `HnAccount` with the session cookie, so
## they carry the reader's vote links.
##
## Build and run with `nim ic -r apps/fixpoint/fixpoint.nim`.
## The Atlas `mermaid` feature enables native diagrams in articles.

import std/[atomics, sets, sugar, tables, times, unicode, xmltree]
import threading/smartptrs

import sigils/[core, reactive, threadProxies, threads]

import merenda/nimkit
import merenda/nimkit/directviews
import merenda/nimkit/mainthread
when defined(merendaNimkitDynlib):
  from merenda_nimkit_viewgeometry import setFrameFromLayout
else:
  from merenda/nimkit/view/viewgeometry import setFrameFromLayout
import merenda/foundation/[backgroundworkers, urls]
import merenda/services/urlassets

import ./hnaccount
import ./parsing/[account, articles, comments, frontpage, readstories]

const
  FixpointName = "Fixpoint"
  SidebarFraction = 0.29'f32 ## The story list's share of the window.
  ArticleSpinnerSize = 32.0'f32
  WindowMargin = 12.0'f32 ## Space between the window's edges and its content.
  FocusRingRoom = 4.0'f32 ## Room in the list's pane for the focus ring around it.
  ToolbarVerticalInset = 10.0'f32
  StoryCardClass = "story-card"
  ReadTitleClass = "read"
  FixpointCss = """
    view.story-card { background: rgba(var(--compact-button-tint-rgb), 0.12); }
    view.story-card:selected { background: var(--text-field-selection-color); }
    text-field.label.read { color: rgba(58%, 58%, 56%, 1); }
  """
    ## Cards and their selection take the theme's colors, and the titles of
    ## stories already read are dimmed.
  ReaderBackground = ContentThemeColor(red: 30, green: 30, blue: 33)
  LightReaderPalette = staticRead("../../data/contentthemes/gitHub-light.toml")
  FigureSpace = "\xE2\x80\x87" ## A space as wide as a digit.
  WheelLine = 10.0'f32
    ## Points per wheel line, as in Cocoa. The host reports trackpad movement
    ## in tenths of a point, so the pages then follow the fingers exactly.
  ReaderFontSize = 16.0'f32
  MinimumReaderFontSize = 9.0'f32
  MaximumReaderFontSize = 28.0'f32
  ReaderThemePickerWidth = 180.0'f32

type
  StoryPageChange = enum
    spRefresh
    spNext
    spBack

  ArticleState = enum
    asNone
    asLoading
    asReady
    asFailed

  HnArticleWorker = ref object of AgentActor
    generation: SharedPtr[Atomic[uint64]]

  HnArticlePane = ref object of View
    viewer: HtmlView
    spinner: ProgressIndicator
    spinnerAnimation: Animation

  FixpointApp = ref object of Responder
    loader: UrlAssetLoader
    account: HnAccount
    stories: ArrayController ## Story ids in front-page order, and the selection.
    storyData: Table[string, Story]
    articleStates: Table[string, ArticleState]
    read: ReadStories ## Stories opened, in this launch or earlier ones.
    votes: Table[string, VoteLinks] ## Votes on offer to the signed-in reader.
    collection: CollectionView
    viewer: HtmlView
    articlePane: HnArticlePane
    comments: HtmlView
    tabs: TabView
    commentsTab: TabViewItem
    loading: Sigil[bool]
    pageNavigation: Sigil[set[StoryPageChange]]
    readerThemeSelection: Sigil[ContentTheme]
    status: Sigil[string]
    user: Sigil[string] ## The signed-in account, or empty.
    articleId: string
    article: UrlAssetHandle
    articleWorker: AgentProxy[HnArticleWorker]
    articleGeneration: SharedPtr[Atomic[uint64]]
    articlePresentation: ArticleState ## Outcome waiting for the viewer to render.
    storyPageHistory: seq[string] ## Visited pages after the front page.
    nextStoryPage: string
    frontPage: UrlAssetHandle
    frontPageUrl: string
    frontPageChange: StoryPageChange
    frontPageRequest: uint64
    commentsUrl: string
    commentsStoryId: string ## The story whose thread the Comments tab shows.
    commentsPage: UrlAssetHandle
    commentsRequest: uint64
    thread: seq[Comment] ## The comments shown, to redraw them after a change.
    threadStoryId: string
    collapsed: HashSet[string] ## Comments folded down to their first line.
    selectedComment: string ## The comment chosen with the keyboard, or empty.
    reselectsComment: bool ## Select `selectedComment` again once the thread redraws.

  HnLinkHandler = ref object of Responder
    browser: FixpointApp

# Browser

proc selectedId(browser: FixpointApp): string =
  browser.stories.selectionController.selectedIdentifier()

func stateMark(state: ArticleState, read: bool): string =
  case state
  of asLoading:
    "loading…"
  of asFailed:
    "failed"
  of asNone, asReady:
    (if read: "read" else: "")

proc setArticleState(browser: FixpointApp, id: string, state: ArticleState) =
  ## Update the mounted card's status. Cards built later read the saved state.
  if browser.articleStates.getOrDefault(id) == state:
    return
  browser.articleStates[id] = state
  let card = browser.collection.viewWithIdentifier("story-" & id)
  if not card.isNil:
    let marker = card.viewWithIdentifier("state")
    if marker of Label:
      Label(marker).stringValue = state.stateMark(id in browser.read)

proc setArticleLoading(browser: FixpointApp, loading: bool) =
  let
    pane = browser.articlePane
    spinner = pane.spinner
  if spinner.hidden() == loading:
    spinner.hidden = not loading
    let app = sharedApplication()
    if loading:
      spinner.startAnimation()
      let animation = newPropertyAnimation[float32](
        DynamicAgent(spinner),
        `animationPhase=`(),
        0.0'f32,
        1.0'f32,
        duration = initDuration(milliseconds = 900),
      )
      animation.loopCount = -1
      animation.cadence = intervalCadence(initDuration(milliseconds = 75))
      pane.spinnerAnimation = animation
      discard app.startAnimation(animation)
    else:
      spinner.stopAnimation()
      discard app.stopAnimation(pane.spinnerAnimation)
      pane.spinnerAnimation = nil

proc extractArticle(
  worker: AgentProxy[HnArticleWorker], generation: uint64, path, mediaType, url: string
) {.signal.}

proc articleExtracted(
  worker: HnArticleWorker, generation: uint64, html, error: string
) {.signal.}

proc extractArticle(
    worker: HnArticleWorker, generation: uint64, path, mediaType, url: string
) {.slot.} =
  # A newer selection can arrive before this worker starts a queued request.
  if generation != worker.generation[].load(moRelaxed):
    return
  var html, error: string
  try:
    html = readFile(path).articleHtml(mediaType, url)
  except CatchableError as failure:
    error = failure.msg
  emit worker.articleExtracted(generation, move html, move error)

proc presentArticle(browser: FixpointApp, html: string, state: ArticleState) =
  browser.articlePresentation = state
  browser.viewer.html = html

proc articleExtracted(
    browser: FixpointApp, generation: uint64, html, error: string
) {.slot.} =
  if generation != browser.articleGeneration[].load(moRelaxed):
    return
  let story = browser.storyData[browser.articleId]
  if error.len > 0:
    browser.presentArticle(errorHtml(error, story.url), asFailed)
  else:
    browser.presentArticle(sourceLinkHtml(story.url, story.site) & html, asReady)

proc articleViewportDidRender(browser: FixpointApp) {.slot.} =
  if browser.articlePresentation != asNone:
    browser.setArticleState(browser.articleId, browser.articlePresentation)
    browser.setArticleLoading(false)

proc articleDidRender(browser: FixpointApp) {.slot.} =
  browser.articlePresentation = asNone

proc articleDidFail(browser: FixpointApp, error: string) {.slot.} =
  if browser.articlePresentation != asNone:
    if browser.articlePresentation == asFailed:
      browser.articleViewportDidRender()
      browser.articleDidRender()
    else:
      let message = (if error.len > 0: error else: "Could not lay out the article")
      browser.presentArticle(errorHtml(message, browser.viewer.baseUrl), asFailed)

proc articleDidParse(browser: FixpointApp, workerThreadId: int) {.slot.} =
  discard workerThreadId
  let error = browser.viewer.markdownParseError()
  if error.len > 0:
    browser.articleDidFail(error)

proc articleDidLoad(browser: FixpointApp, handle: UrlAssetHandle) =
  browser.article = nil
  let loaded = handle.result()
  if handle.succeeded():
    browser.viewer.baseUrl = loaded.effectiveUrl
    let generation = browser.articleGeneration[].load(moRelaxed)
    let kind = (
      if loaded.mediaType == "application/octet-stream":
        initUrl(loaded.effectiveUrl).mediaType()
      else:
        loaded.mediaType
    )
    if kind.isImageMediaType():
      # The downloader caches under the original URL even after redirects.
      # Only the deferred media worker needs to read the image bytes.
      browser.articleExtracted(generation, articleHtml("", kind, loaded.url), "")
      return
    emit browser.articleWorker.extractArticle(
      generation, loaded.path, loaded.mediaType, loaded.effectiveUrl
    )
  else:
    browser.presentArticle(errorHtml(loaded.errorMessage, loaded.url), asFailed)

proc loadArticle(browser: FixpointApp, url: string) =
  try:
    let handle = browser.loader.load(url)
    # Cache hits and immediate failures emit before load returns a handle.
    if handle.isFinished():
      browser.articleDidLoad(handle)
    else:
      browser.article = handle
  except CatchableError as error:
    browser.presentArticle(errorHtml(error.msg, url), asFailed)

proc startComments(browser: FixpointApp)

proc setStoryPageLoading(browser: FixpointApp, loading: bool) =
  browser.loading <- loading
  if not browser.pageNavigation.isNil:
    var available: set[StoryPageChange]
    if not loading:
      if browser.storyPageHistory.len > 0:
        available.incl(spBack)
      if browser.nextStoryPage.len > 0:
        available.incl(spNext)
    browser.pageNavigation <- available

proc restartPendingComments(browser: FixpointApp) =
  if browser.commentsRequest != 0:
    browser.account.cancelPage(browser.commentsRequest)
    browser.commentsRequest = 0
    if browser.tabs.selectedItem() == browser.commentsTab:
      browser.startComments()

proc showArticle(browser: FixpointApp, story: Story) =
  discard browser.articleGeneration[].fetchAdd(1, moRelaxed)
  browser.articlePresentation = asNone
  if browser.articleStates.getOrDefault(browser.articleId) == asLoading:
    browser.setArticleState(browser.articleId, asNone)
  if not browser.article.isNil:
    if browser.viewer.baseUrl != story.url:
      browser.loader.cancel(browser.article)
    browser.article = nil
  browser.articleId = story.id
  browser.viewer.baseUrl = story.url
  browser.viewer.scrollView().scrollTo(initPoint(0, 0))
  browser.viewer.html =
    sourceLinkHtml(story.url, story.site) & "<p>Loading " & xmltree.escape(story.url) &
    "…</p>"
  if browser.articleStates.getOrDefault(story.id) != asReady:
    browser.setArticleState(story.id, asLoading)
  browser.setArticleLoading(true)
  browser.loadArticle(story.url)

proc readVotes(browser: FixpointApp, html: string) =
  ## Take the vote links from a page fetched as the signed-in reader. A page
  ## that names no reader means the session ended.
  if not browser.account.signedIn:
    return
  if html.signedInUser().len == 0:
    browser.account.logOut()
    browser.account.cancelPage(browser.frontPageRequest)
    browser.frontPageRequest = 0
    browser.votes.clear()
    browser.user <- ""
    browser.restartPendingComments()
    browser.setStoryPageLoading(false)
    browser.status <- "The Hacker News session ended. Log in again to vote."
    return
  for id, links in html.parseVoteLinks():
    browser.votes[id] = links

proc renderThread(browser: FixpointApp, keepPlace = false) =
  ## Show the comments, keeping the scroll position when redrawing them.
  if browser.threadStoryId notin browser.storyData:
    return
  let html = browser.storyData[browser.threadStoryId].commentsHtml(
    browser.thread, browser.votes, browser.collapsed
  )
  if keepPlace:
    discard browser.comments.resumeMarkdown(
      html, browser.comments.captureMarkdownViewState(), synchronousLayout = true
    )
  else:
    browser.comments.html = html

proc showComments(browser: FixpointApp, story: Story) =
  ## Reset the thread for the selected story. Fetch it when its tab is visible.
  if not browser.commentsPage.isNil and browser.commentsPage != browser.article:
    browser.loader.cancel(browser.commentsPage)
  browser.commentsPage = nil
  browser.account.cancelPage(browser.commentsRequest)
  browser.commentsRequest = 0
  browser.commentsUrl = story.id.commentsUrl()
  browser.commentsStoryId = story.id
  browser.selectedComment = ""
  browser.commentsTab.label = "Comments (" & $story.comments & ")"
  browser.thread.setLen(0)
  browser.threadStoryId = ""
  browser.collapsed.clear()

protocol FixpointTabs of TabViewDelegate:
  method didSelectTabViewItem(
      browser: FixpointApp, tabView: TabView, item: TabViewItem
  ) =
    discard tabView
    if item == browser.commentsTab:
      browser.startComments()

proc markRead(browser: FixpointApp, id: string) =
  ## Remember that the reader opened story `id`, for this and later launches.
  if browser.read.incl(id):
    try:
      browser.read.save()
    except CatchableError as error:
      browser.status <- "Could not save the stories read: " & error.msg

proc toggleComment(browser: FixpointApp, id: string) =
  ## Fold a comment and its replies down to its first line, or unfold it.
  if browser.collapsed.missingOrExcl(id):
    browser.collapsed.incl id
  browser.renderThread(keepPlace = true)

proc showStory(browser: FixpointApp, id: string) =
  let story = browser.storyData[id]
  browser.markRead(id)
  browser.showComments(story)
  if story.url == browser.commentsUrl and not browser.account.signedIn:
    # The article and thread share one fresh copy for this selection.
    discard browser.loader.removeCachedAsset(story.url)
  browser.showArticle(story)
  if browser.tabs.selectedItem() == browser.commentsTab:
    browser.startComments()

proc showStoryPage(
    browser: FixpointApp, url, html, error: string, authenticated = false
) =
  defer:
    browser.setStoryPageLoading(false)
  if error.len > 0:
    browser.status <- "Could not load stories: " & error
    return
  var page: StoryPage
  try:
    page = html.parseStoryPage(url)
  except CatchableError as error:
    browser.status <- "Could not read the story list: " & error.msg
    return
  case browser.frontPageChange
  of spRefresh:
    discard
  of spNext:
    browser.storyPageHistory.add url
  of spBack:
    browser.storyPageHistory.setLen(browser.storyPageHistory.len - 1)
  browser.nextStoryPage = page.nextUrl
  var items: seq[ModelItem]
  for story in page.stories:
    browser.storyData[story.id] = story
    items.add modelItem(story.id, title = story.title)
  browser.status <- $page.stories.len & " stories, updated " & now().format("HH:mm")
  if authenticated:
    browser.readVotes(html)
  browser.stories.setItems(items)
  if browser.frontPageChange != spRefresh:
    browser.collection.scrollView().scrollTo(initPoint(0, 0))

proc loadedHtml(handle: UrlAssetHandle): tuple[html, error: string] =
  ## A downloaded page's text, or why there is none.
  let loaded = handle.result()
  if not handle.succeeded():
    return ("", loaded.errorMessage)
  try:
    result.html = readFile(loaded.path)
  except IOError as error:
    result.error = error.msg

proc storyPageDidDownload(browser: FixpointApp, handle: UrlAssetHandle) =
  browser.frontPage = nil
  let (html, error) = handle.loadedHtml()
  browser.showStoryPage(handle.result().url, html, error)

proc loadStoryPage(browser: FixpointApp, url: string, change: StoryPageChange) =
  browser.setStoryPageLoading(true)
  browser.status <- "Loading stories…"
  browser.account.cancelPage(browser.frontPageRequest)
  browser.frontPageRequest = 0
  browser.frontPage = nil
  browser.frontPageUrl = url
  browser.frontPageChange = change
  try:
    if browser.account.signedIn:
      browser.frontPageRequest = browser.account.fetchPage(url)
    else:
      if change != spBack:
        discard browser.loader.removeCachedAsset(url)
      let handle = browser.loader.load(url)
      if handle.isFinished():
        browser.storyPageDidDownload(handle)
      else:
        browser.frontPage = handle
  except CatchableError as error:
    browser.showStoryPage(url, "", error.msg)

proc reload(browser: FixpointApp, sessionChanged = false) =
  if browser.loading{} and not sessionChanged:
    return
  let history = browser.storyPageHistory
  let url = (if history.len == 0: HnUrl else: history[^1])
  browser.loadStoryPage(url, spRefresh)

proc advanceStoryPage(browser: FixpointApp) =
  if not browser.loading{} and browser.nextStoryPage.len > 0:
    browser.loadStoryPage(browser.nextStoryPage, spNext)

proc previousStoryPage(browser: FixpointApp) =
  if browser.loading{} or browser.storyPageHistory.len == 0:
    return
  let history = browser.storyPageHistory
  let url = (if history.len == 1: HnUrl else: history[^2])
  browser.loadStoryPage(url, spBack)

proc showThread(browser: FixpointApp, html, error: string, authenticated = false) =
  let id = browser.commentsStoryId
  if id notin browser.storyData:
    return
  if error.len > 0:
    browser.comments.html = errorHtml(error, browser.commentsUrl)
    return
  try:
    browser.thread = html.parseComments()
    browser.threadStoryId = id
    if authenticated:
      browser.readVotes(html)
    browser.commentsTab.label = "Comments (" & $browser.thread.len & ")"
    browser.renderThread()
  except CatchableError as error:
    browser.comments.html = errorHtml(error.msg, browser.commentsUrl)

proc startComments(browser: FixpointApp) =
  let id = browser.commentsStoryId
  if id notin browser.storyData or id == browser.threadStoryId or
      not browser.commentsPage.isNil or browser.commentsRequest != 0:
    return
  let story = browser.storyData[id]
  let url = browser.commentsUrl
  browser.comments.baseUrl = url
  browser.comments.html = "<p>Loading comments…</p>"
  try:
    if browser.account.signedIn:
      browser.commentsRequest = browser.account.fetchPage(url)
    else:
      # Ask HN articles can share the in-flight response or its cached file.
      if url != story.url:
        discard browser.loader.removeCachedAsset(url)
      let handle = browser.loader.load(url)
      if handle.isFinished():
        let (html, error) = handle.loadedHtml()
        browser.showThread(html, error)
      else:
        browser.commentsPage = handle
  except CatchableError as error:
    browser.comments.html = errorHtml(error.msg, url)

proc assetDidFinish(browser: FixpointApp, handle: UrlAssetHandle) {.slot.} =
  let url = handle.result().url
  if handle == browser.article:
    if handle.state() == ualsCancelled:
      # Returning to a story can reuse its handle while cancellation is pending.
      browser.loadArticle(url)
    else:
      browser.articleDidLoad(handle)
  if handle == browser.frontPage:
    browser.storyPageDidDownload(handle)
  if handle == browser.commentsPage:
    browser.commentsPage = nil
    if handle.state() == ualsCancelled:
      if browser.tabs.selectedItem() == browser.commentsTab:
        browser.startComments()
    elif not browser.account.signedIn:
      let (html, error) = handle.loadedHtml()
      browser.showThread(html, error)

proc accountPageDidLoad(
    browser: FixpointApp, requestId: uint64, url, html, error: string
) {.slot.} =
  if requestId != 0 and requestId == browser.frontPageRequest and
      url == browser.frontPageUrl:
    browser.frontPageRequest = 0
    browser.showStoryPage(url, html, error, authenticated = true)
  elif requestId == browser.commentsRequest and url == browser.commentsUrl:
    browser.commentsRequest = 0
    browser.showThread(html, error, authenticated = true)

proc storySelectionDidChange(browser: FixpointApp, sender: DynamicAgent) {.slot.} =
  ## Moving the selection only marks a story. Enter or a click opens it.
  discard sender
  # Cards draw their own selection.
  browser.collection.reloadData()

proc storyWasActivated(
    browser: FixpointApp, sender: DynamicAgent, index: int, identifier: string
) {.slot.} =
  discard sender
  discard index
  if identifier in browser.storyData and identifier != browser.articleId:
    browser.showStory(identifier)

# Account

proc vote(browser: FixpointApp, id: string, direction: VoteDirection) =
  let url = browser.votes.getOrDefault(id).voteUrl(direction)
  if url.len > 0:
    browser.status <- "Voting…"
    browser.account.vote(id, url, direction)

proc voteOnSelectedStory(browser: FixpointApp) =
  ## Upvote the selected story, or take back the reader's vote on it.
  let
    id = browser.selectedId()
    links = browser.votes.getOrDefault(id)
  if links.unvote.len > 0:
    browser.vote(id, vdUnvote)
  elif links.up.len > 0:
    browser.vote(id, vdUp)
  elif not browser.account.signedIn:
    browser.status <- "Log in to vote."

proc voteDidFinish(
    browser: FixpointApp, id: string, direction: VoteDirection, error: string
) {.slot.} =
  if error.len > 0:
    browser.status <- error
    return
  let before = browser.votes.getOrDefault(id)
  if before.voteUrl(direction).len == 0:
    return
  browser.votes[id] = before.afterVote(direction)
  if id in browser.storyData:
    # Only upvotes count toward a story's points.
    if direction == vdUp:
      inc browser.storyData[id].points
    elif direction == vdUnvote and not before.undown:
      dec browser.storyData[id].points
    browser.collection.reloadData()
  browser.status <- (
    case direction
    of vdUp: "Upvoted."
    of vdDown: "Downvoted."
    of vdUnvote: "Vote taken back."
  )
  browser.renderThread(keepPlace = true)

proc loginDidFinish(browser: FixpointApp, user, error: string) {.slot.} =
  if user.len == 0:
    browser.status <- error
    return
  browser.user <- user
  browser.status <- (if error.len > 0: error
  else: "Logged in as " & user & ".")
  # Fetch the pages again, now with the reader's vote links.
  browser.reload(sessionChanged = true)
  let id = browser.commentsStoryId
  if id in browser.storyData:
    browser.showComments(browser.storyData[id])
    if browser.tabs.selectedItem() == browser.commentsTab:
      browser.startComments()

proc showLogin(browser: FixpointApp) =
  ## Ask for the account name and password, then log in in the background.
  let
    alert = newAlert(
      "Log in to Hacker News",
      "The password goes only to Hacker News and is not saved.",
      buttons = ["Log in", "Cancel"],
    )
    name = newTextField()
    password = newSecureTextField()
    form = newStackView(laVertical)
  name.placeholder = "User name"
  password.placeholder = "Password"
  form.alignment = svaFill
  form.spacing = 8
  form.addArrangedSubview(name)
  form.addArrangedSubview(password)
  alert.setAccessoryView(form)
  discard alert.contentView()
  discard alert.window.makeFirstResponder(name)
  if sharedApplication().runModal(alert) == 1 and name.stringValue.len > 0:
    browser.status <- "Logging in…"
    browser.account.logIn(name.stringValue, password.stringValue)

proc toggleLogin(browser: FixpointApp) =
  if browser.account.signedIn:
    browser.account.logOut()
    browser.votes.clear()
    browser.user <- ""
    browser.status <- "Logged out."
    browser.collection.reloadData()
    browser.restartPendingComments()
    browser.renderThread(keepPlace = true)
    if browser.loading{}:
      browser.reload(sessionChanged = true)
  else:
    browser.showLogin()

proc openInBrowser(link: string): bool =
  ## Open a web address in the system browser. False for other addresses.
  if initUrl(link).isHttpUrl():
    result = sharedApplication().workspace().openUrl(link).succeeded

protocol HnLinks of TextViewDelegateProtocol:
  method tvClickedLink(
      handler: HnLinkHandler, textView: TextView, link: string, range: TextRange
  ): bool =
    discard range
    if textView == handler.browser.comments.textView():
      let (direction, id) = link.parseVoteHref()
      if id.len > 0:
        handler.browser.vote(id, direction)
        return true
      let commentId = link.parseFoldHref()
      if commentId.len > 0:
        handler.browser.toggleComment(commentId)
        return true
    result = link.openInBrowser()

# Keyboard

proc isInside(responder: Responder, ancestor: View): bool =
  ## True when `responder` is `ancestor` or a view inside it.
  if not (responder of View):
    return
  var view = View(responder)
  while not view.isNil:
    if view == ancestor:
      return true
    view = view.superview()

proc focusedPane(browser: FixpointApp, window: Window): int =
  ## The column holding the focus: 0 for the story list, 1 for the article,
  ## 2 for the comments, or -1 for none of them.
  let focused = window.firstResponder()
  result = (
    if focused.isInside(browser.collection): 0
    elif focused.isInside(browser.viewer): 1
    elif focused.isInside(browser.comments): 2
    else: -1
  )

proc focusPane(browser: FixpointApp, window: Window, pane: int) =
  # Keyboard navigation shows where the focus went.
  if pane == 0:
    discard window.makeFirstResponder(browser.collection, focusVisible = true)
  elif pane in 1 .. 2 and browser.tabs.trySelect(pane - 1):
    let reader = (if pane == 1: browser.viewer else: browser.comments)
    discard window.makeFirstResponder(reader.textView(), focusVisible = true)

proc columnArrow(event: KeyEvent): Key =
  ## The arrow a plain key stands for: an arrow itself, or `h`, `j`, `k`
  ## and `l` for left, down, up and right. `keyUnknown` for other keys.
  if event.modifiers != {}:
    return
  case event.key
  of keyArrowLeft, keyH: keyArrowLeft
  of keyArrowDown, keyJ: keyArrowDown
  of keyArrowUp, keyK: keyArrowUp
  of keyArrowRight, keyL: keyArrowRight
  else: keyUnknown

proc handleStoryKey(browser: FixpointApp, event: KeyEvent): bool =
  ## `o` opens the selected story's article in the system browser, `c` its
  ## Hacker News page, and `u` upvotes it or takes the vote back.
  let id = browser.selectedId()
  if event.modifiers != {} or id notin browser.storyData:
    return
  case event.key
  of keyO:
    result = browser.storyData[id].url.openInBrowser()
  of keyC:
    result = id.commentsUrl().openInBrowser()
  of keyU:
    browser.voteOnSelectedStory()
    result = true
  else:
    discard

# Reader navigation: Enter steps into the article or thread and selects the
# block or comment nearest the top. While one is selected, up and down move
# between them, Enter folds the selection, and Escape steps back out.

proc readerTopIndex(view: HtmlView): int =
  ## The text index at the top of the part of `view` on screen.
  let offset = view.scrollView().contentOffset()
  view.textView().textIndexAtPoint(initPoint(0, offset.y + 1))

proc clearReaderSelection(view: HtmlView) =
  let textView = view.textView()
  textView.selectedRange = initTextRange(int(textView.selectedRange().location), 0)

proc sendMarkdownKey(view: HtmlView, key: Key): bool =
  view.handleMarkdownNavigationKey(KeyEvent(key: key))

proc enterArticle(browser: FixpointApp): bool =
  ## Select the heading or paragraph at the top of the article.
  let view = browser.viewer
  view.textView().selectedRange = initTextRange(view.readerTopIndex(), 0)
  view.sendMarkdownKey(keyJ)

proc commentAnchors(browser: FixpointApp): seq[tuple[id: string, range: TextRange]] =
  ## The comments shown, in thread order, each from its first line up to the
  ## next comment. A comment's first line ends with the link that folds it.
  let
    storage = browser.comments.textView().textStorage()
    total = storage.len()
    text = storage.stringValue().toRunes()
  var
    starts: seq[tuple[id: string, start: int]]
    index = 0
  while index < total:
    let run = storage.attributeRunAt(index)
    if run.range.length <= 0:
      break
    let id = run.attributes.link.parseFoldHref()
    if id.len > 0 and (starts.len == 0 or starts[^1].id != id):
      var start = min(int(run.range.location), text.len)
      while start > 0 and text[start - 1] != Rune('\n'):
        dec start
      starts.add (id, start)
    index = run.range.maxIndex
  for position, entry in starts:
    var stop = (if position < starts.high: starts[position + 1].start
    else: total)
    while stop > entry.start and stop <= text.len and text[stop - 1] == Rune('\n'):
      dec stop
    result.add (entry.id, initTextRange(entry.start, stop - entry.start))

proc selectedCommentIndex(
    browser: FixpointApp, anchors: openArray[tuple[id: string, range: TextRange]]
): int =
  ## The keyboard's comment, while the text selection still shows it.
  result = -1
  if browser.selectedComment.len == 0:
    return
  let selection = browser.comments.textView().selectedRange()
  for index, anchor in anchors:
    if anchor.id == browser.selectedComment and anchor.range == selection:
      return index

proc selectComment(browser: FixpointApp, id: string, range: TextRange) =
  let view = browser.comments
  browser.selectedComment = id
  view.scrollView().cancelKeyboardScroll()
  view.selectMarkdownRange(range)
  discard view.scrollView().scrollRectToVisible(
      view.textView().characterRect(int(range.location))
    )

proc enterComments(browser: FixpointApp): bool =
  ## Select the first comment that starts on screen, or else the one the
  ## screen is part way through.
  let anchors = browser.commentAnchors()
  if anchors.len == 0:
    return
  let
    view = browser.comments
    top = view.readerTopIndex()
    bottom = view.scrollView().contentOffset().y + view.scrollView().frame().size.height
  var target = anchors.high
  for index, anchor in anchors:
    if int(anchor.range.location) >= top:
      target = index
      let header = view.textView().characterRect(int(anchor.range.location))
      if index > 0 and header.minY >= bottom:
        target = index - 1
      break
  browser.selectComment(anchors[target].id, anchors[target].range)
  true

proc moveCommentSelection(browser: FixpointApp, step: int): bool =
  let
    anchors = browser.commentAnchors()
    current = browser.selectedCommentIndex(anchors)
  if current < 0:
    return
  let target = clamp(current + step, 0, anchors.high)
  browser.selectComment(anchors[target].id, anchors[target].range)
  true

proc reselectComment(browser: FixpointApp) =
  ## Select the keyboard's comment again after the thread is redrawn.
  if browser.selectedComment.len == 0:
    return
  for anchor in browser.commentAnchors():
    if anchor.id == browser.selectedComment:
      browser.selectComment(anchor.id, anchor.range)
      return

proc commentsDidRender(browser: FixpointApp) {.slot.} =
  ## The view then restores its earlier selection in queued work, so select
  ## the comment from work queued after that, once rendering settles.
  if not browser.reselectsComment:
    return
  browser.reselectsComment = false
  let view = browser.comments
  scheduleMainThreadWork(
    proc(): bool =
      if view.isMarkdownRendering() or view.isMarkdownLayoutPending():
        return true
      browser.reselectComment()
  )

proc handleReaderKey(browser: FixpointApp, pane: int, event: KeyEvent): bool =
  ## Enter, Escape, and up and down in the article (`pane` 1) or thread (2).
  if event.modifiers != {} or pane notin 1 .. 2:
    return
  let step =
    case event.key
    of keyArrowDown, keyJ: 1
    of keyArrowUp, keyK: -1
    else: 0
  if pane == 1:
    let selected = browser.viewer.textView().selectedRange().length > 0
    if event.key == keyEnter:
      result = (
        if selected: browser.viewer.sendMarkdownKey(keyEnter)
        else: browser.enterArticle()
      )
    elif selected and event.key == keyEscape:
      browser.viewer.clearReaderSelection()
      result = true
    elif selected and step != 0:
      result = browser.viewer.sendMarkdownKey(if step > 0: keyJ else: keyK)
  else:
    let selected = browser.selectedCommentIndex(browser.commentAnchors()) >= 0
    if event.key == keyEnter:
      if selected:
        browser.reselectsComment = true
        browser.toggleComment(browser.selectedComment)
        browser.reselectComment()
        result = true
      else:
        result = browser.enterComments()
    elif selected and event.key == keyEscape:
      browser.selectedComment = ""
      browser.comments.clearReaderSelection()
      result = true
    elif selected and step != 0:
      result = browser.moveCommentSelection(step)

proc handleColumnKey(browser: FixpointApp, window: Window, event: KeyEvent): bool =
  ## Move like Miller columns: left and right step between the story list,
  ## the article and the comments; up and down move within the focused one.
  if browser.focusedPane(window) >= 0 and browser.handleStoryKey(event):
    return true
  if browser.handleReaderKey(browser.focusedPane(window), event):
    return true
  let arrow = event.columnArrow()
  if arrow != keyUnknown and browser.focusedPane(window) >= 0:
    # Navigating with keys shows the focus, even after a click hid it.
    discard window.makeFirstResponder(window.firstResponder(), focusVisible = true)
  if arrow in {keyArrowLeft, keyArrowRight}:
    let pane = browser.focusedPane(window)
    if pane >= 0:
      browser.focusPane(window, pane + (if arrow == keyArrowRight: 1 else: -1))
      # At either end the key does nothing, rather than letting the list
      # treat it as up or down.
      result = true
  elif arrow != keyUnknown and arrow != event.key:
    # Replay `j` and `k` as the arrows, which the column handles itself.
    result = window.dispatchKeyDown(KeyEvent(key: arrow, repeated: event.repeated))

proc handleColumnKeys(browser: FixpointApp, view: View, window: Window) =
  ## Route column keys pressed in `view` before it handles them. Arrows reach
  ## `interceptKeyEquivalent` first; typed letters reach `keyDown` first.
  for selector in [interceptKeyEquivalent(), keyDown()]:
    capture selector:
      var previous: DynamicMethod
      let keys: DynamicMethod = proc(self: DynamicAgent, invocation: var Invocation) =
        if browser.handleColumnKey(window, invocation.argsAs(KeyEvent)):
          invocation.setResult(true)
        elif not previous.isNil:
          previous(self, invocation)
      previous = view.replaceMethod(selector, keys)

# Views

func rankText(story: Story): string =
  ## Pad one-digit ranks so every title starts in the same column.
  (if story.rank.len < 2: FigureSpace else: "") & story.rank & "."

proc storyCard(row: DirectView, browser: FixpointApp, id: string) =
  ## One story: its rank and title, then votes, comments, site and whether
  ## its article has loaded. A signed-in reader gets a button to upvote it
  ## or take the vote back.
  let
    story = browser.storyData.getOrDefault(id)
    selected = browser.stories.selectionController.isSelected(id)
    state = browser.articleStates.getOrDefault(id)
    read = id in browser.read
    links = browser.votes.getOrDefault(id)
    voteDirection = (if links.unvote.len > 0: vdUnvote else: vdUp)
  row.addStyleClass(StoryCardClass)
  row.setWidgetState(ssSelected, selected)
  row.cornerRadius = 6
  row.viewBody:
    HStack:
      this.identifier = "story-" & id
      this.distribution = svdNatural
      # Keep the rank on the title's first line when the title wraps.
      this.alignment = svaLeading
      this.spacing = 8
      this.edgeInsets = insets(6, 10)
      Label(identifier = "rank"):
        this.stringValue = story.rankText()
      VStack:
        this.arrangedSizing = svspFillAvailableWidth
        this.distribution = svdNatural
        this.alignment = svaFill
        this.spacing = 3
        # Long titles wrap, and the list grows their card to fit.
        Label(identifier = "title", wraps = true):
          this.stringValue = story.title
          if read and not selected:
            this.addStyleClass(ReadTitleClass)
          else:
            this.removeStyleClass(ReadTitleClass)
        HStack:
          this.distribution = svdNatural
          this.spacing = 18
          if links.voteUrl(voteDirection).len > 0:
            Button(
              (if voteDirection == vdUp: "▲" else: "unvote"),
              identifier = "vote",
              focusable = false,
            ):
              this.addStyleClass(CompactButtonStyleClass)
              let label = (if voteDirection == vdUp: "Upvote" else: "Undo upvote")
              this.accessibilityLabel = label
              this.toolTip = label
              this.onAction(browser, (id, voteDirection)) do(
                this: Button,
                receiver: FixpointApp,
                vote: tuple[id: string, direction: VoteDirection]
              ):
                receiver.vote(vote.id, vote.direction)
          Label(identifier = "upvotes", labelStyle = lsStatus):
            this.stringValue = $story.points & " upvotes"
          Label(identifier = "comments", labelStyle = lsStatus):
            this.stringValue = $story.comments & " comments"
          if story.site.len > 0:
            Label(identifier = "site", labelStyle = lsStatus):
              # In a narrow list only the site gives up its width.
              this.arrangedSizing = svspFillAvailableWidth
              this.stringValue = story.site
          Label(identifier = "state", labelStyle = lsStatus):
            this.stringValue = state.stateMark(read)

proc accountControls(browser: FixpointApp): DirectView =
  result = newDirectView()
  result.viewBody:
    HStack:
      this.distribution = svdFill
      this.alignment = svaCenter
      this.spacing = 8
      this.edgeInsets = insets(ToolbarVerticalInset, 4)
      Label(identifier = "title", labelStyle = lsTitle):
        this.stringValue = FixpointName
        this.alignment = taLeft
        this.arrangedSizing = svspFillAvailableWidth
      Button("Log in", identifier = "login", focusable = false):
        this.bindValue("user", browser.user) do(button: Button, value: string):
          button.title = (if value.len > 0: "Log out " & value
          else: "Log in")
        this.onAction(browser) do(this: Button, receiver: FixpointApp):
          receiver.toggleLogin()

proc storyPageControls(browser: FixpointApp): DirectView =
  result = newDirectView()
  result.viewBody:
    HStack:
      this.distribution = svdNatural
      this.alignment = svaCenter
      this.spacing = 8
      this.edgeInsets = insets(0, 8)
      Label(identifier = "status", labelStyle = lsStatus):
        this.setCompressionPriority(LayoutPriorityLow, laHorizontal)
        this.bindValue("status", browser.status) do(label: Label, value: string):
          label.stringValue = value
      Button("↻", identifier = "refresh", focusable = false):
        this.accessibilityLabel = "Refresh story list"
        this.toolTip = "Refresh story list"
        this.addStyleClass(ToolbarButtonStyleClass)
        this.bindValue("loading", browser.loading) do(button: Button, busy: bool):
          button.enabled = not busy
        this.onAction(browser) do(this: Button, receiver: FixpointApp):
          receiver.reload()
      Button("Back", identifier = "previous-page", focusable = false):
        this.accessibilityLabel = "Previous story page"
        this.bindValue("paging", browser.pageNavigation) do(
          button: Button, available: set[StoryPageChange]
        ):
          button.enabled = spBack in available
        this.onAction(browser) do(this: Button, receiver: FixpointApp):
          receiver.previousStoryPage()
      Button("Next", identifier = "next-page", focusable = false):
        this.accessibilityLabel = "Next story page"
        this.bindValue("paging", browser.pageNavigation) do(
          button: Button, available: set[StoryPageChange]
        ):
          button.enabled = spNext in available
        this.onAction(browser) do(this: Button, receiver: FixpointApp):
          receiver.advanceStoryPage()

proc changeReaderFontSize(browser: FixpointApp, step: float32) =
  let current = browser.viewer.markdownStyle().bodyFontSize
  let size = clamp(current + step, MinimumReaderFontSize, MaximumReaderFontSize)
  if size == current:
    return
  for view in [browser.viewer, browser.comments]:
    var style = view.markdownStyle()
    let scale = size / style.bodyFontSize
    style.bodyFontSize = size
    for heading in style.headingFontSizes.mitems:
      heading *= scale
    view.markdownStyle = style

proc readerTheme(light = false): ContentTheme =
  if light:
    return initContentTheme(
      "GitHub Light", parseContentPalette(LightReaderPalette), "reader-light"
    )
  var palette = initContentPalette()
  palette.background = ReaderBackground
  initContentTheme("Dark", palette, "reader-dark")

func isDarkReaderTheme(theme: ContentTheme): bool =
  let background = theme.palette.background.toColor()
  0.2126'f32 * background.r + 0.7152'f32 * background.g + 0.0722'f32 * background.b <
    0.5'f32

proc setReaderTheme(browser: FixpointApp, theme: ContentTheme) =
  browser.viewer.contentTheme = theme
  browser.comments.contentTheme = theme
  browser.readerThemeSelection <- theme

proc readerThemeItem(browser: WeakRef[FixpointApp], theme: ContentTheme): MenuItem =
  let action = actionSelector("fixpoint.setReaderTheme")
  result = newMenuItem(theme.name, action)
  result.identifier = theme.identifier
  result.validates = false
  result.target = newActionTarget(action) do(sender: DynamicAgent):
    discard sender
    if not browser.isNil:
      browser[].setReaderTheme(theme)

proc readerThemeMenu(browser: FixpointApp): Menu =
  result = newMenu("Reader themes")
  let
    owner = browser.unsafeWeakRef()
    dark = readerTheme()
    light = readerTheme(light = true)
  discard result.add(readerThemeItem(owner, dark))
  discard result.add(readerThemeItem(owner, light))
  for theme in discoverContentThemes(installBundledContentThemes()):
    if theme.kind == ctkFile and theme.name != light.name:
      discard result.add(readerThemeItem(owner, theme))

proc showReaderThemeSelection(picker: PopupMenuButton, theme: ContentTheme) =
  picker.title = theme.name
  let items = picker.menu()
  for index in 0 ..< items.len():
    let item = items[index]
    item.state = (if item.identifier() == theme.identifier: bsOn else: bsOff)

proc showReaderColorMode(button: Button, theme: ContentTheme) =
  if theme.isDarkReaderTheme():
    button.icon = sunIcon()
    button.accessibilityLabel = "Switch to light reader"
  else:
    button.icon = moonIcon()
    button.accessibilityLabel = "Switch to dark reader"
  button.toolTip = button.accessibilityLabel()

proc readerControls(browser: FixpointApp): DirectView =
  if browser.readerThemeSelection.isNil:
    browser.readerThemeSelection = newSigil(readerTheme())
  let menu = browser.readerThemeMenu()
  result = newDirectView()
  result.viewBody:
    HStack:
      this.distribution = svdFill
      this.alignment = svaFill
      this.spacing = 8
      this.edgeInsets = insets(ToolbarVerticalInset, 4)
      View:
        this.arrangedSizing = svspFillAvailableWidth
      PopupMenuButton(
        "", menu, rect(0, 0, ReaderThemePickerWidth, 28), identifier = "themes"
      ):
        this.accessibilityLabel = "Reader theme"
        this.toolTip = "Reader theme"
        this.bindValue("theme", browser.readerThemeSelection, showReaderThemeSelection)
      Button("", identifier = "reader-color-mode", focusable = false):
        this.bindValue("theme", browser.readerThemeSelection, showReaderColorMode)
        this.onAction(browser) do(this: Button, receiver: FixpointApp):
          receiver.setReaderTheme(
            readerTheme(receiver.readerThemeSelection{}.isDarkReaderTheme())
          )
      Button("A-", identifier = "decrease-font", focusable = false):
        this.accessibilityLabel = "Decrease reader text size"
        this.onAction(browser) do(this: Button, receiver: FixpointApp):
          receiver.changeReaderFontSize(-1)
      Button("A+", identifier = "increase-font", focusable = false):
        this.accessibilityLabel = "Increase reader text size"
        this.onAction(browser) do(this: Button, receiver: FixpointApp):
          receiver.changeReaderFontSize(1)

proc readerStyle(): MarkdownStyle =
  ## A dark reading theme that matches the window instead of white paper.
  result = initMarkdownStyle()
  result.applyContentTheme(readerTheme())
  result.bodyFontSize = ReaderFontSize
  result.documentInsets = insets(18, 28)

proc threadStyle(): MarkdownStyle =
  ## The reading theme with a line beside each level of replies.
  result = readerStyle()
  result.definitionGuides = true

protocol HnArticlePaneLayout of ViewLayoutProtocol:
  method layoutSubviews(pane: HnArticlePane) =
    let bounds = pane.bounds()
    pane.viewer.setFrameFromLayout(bounds)
    pane.spinner.setFrameFromLayout(
      rect(
        bounds.origin.x + (bounds.size.width - ArticleSpinnerSize) / 2,
        bounds.origin.y + (bounds.size.height - ArticleSpinnerSize) / 2,
        ArticleSpinnerSize,
        ArticleSpinnerSize,
      )
    )

proc newHnArticlePane(viewer: HtmlView): HnArticlePane =
  let spinner = newProgressIndicator()
  spinner.indeterminate = true
  spinner.progressIndicatorStyle = pisSpinning
  spinner.accessibilityLabel = "Loading article"
  spinner.hidden = true
  result = HnArticlePane(viewer: viewer, spinner: spinner)
  result.initViewFields()
  discard result.withProtocol(HnArticlePaneLayout)
  result.addSubview(viewer)
  result.addSubview(spinner)

proc stopArticleLoading(browser: FixpointApp) =
  discard browser.articleGeneration[].fetchAdd(1, moRelaxed)
  browser.article = nil
  browser.articlePresentation = asNone
  browser.setArticleLoading(false)
  browser.articleWorker.disconnect(articleExtracted, browser)
  browser.articleWorker = nil
  browser.tabs.delegate = DynamicAgent(nil)

proc newFixpointApp(
    loader = newUrlAssetLoader(
      # Use the original cache directory so downloaded articles carry over.
      "merenda-hn-browser",
      maximumResponseHeaderBytes = HnMaximumResponseHeaderBytes,
    )
): FixpointApp =
  result = FixpointApp(
    loader: loader,
    account: newHnAccount(),
    stories: newArrayController(),
    collection: newCollectionView(),
    viewer: newHtmlView(style = readerStyle(), urlAssetLoader = loader),
    comments: newHtmlView(style = threadStyle(), urlAssetLoader = loader),
    tabs: newTabView(),
    articleGeneration: newSharedPtr(Atomic[uint64]()),
    loading: newSigil(false),
    pageNavigation: newSigil[set[StoryPageChange]]({}),
    status: newSigil(""),
    read: loadReadStories(),
  )
  result.user = newSigil(result.account.user)
  result.viewer.defersMedia = true
  result.comments.defersMedia = true
  initResponder(result)
  result.articlePane = newHnArticlePane(result.viewer)
  result.tabs.add(newTabViewItem("Article", result.articlePane, "article"))
  result.commentsTab =
    result.tabs.add(newTabViewItem("Comments", result.comments, "comments"))
  discard result.withProtocol(FixpointTabs)
  result.tabs.delegate = result
  result.collection.collectionLayout = newCollectionViewLayout(
    clkList,
    itemSize = initSize(240, 56),
    minimumLineSpacing = 4,
    edgeInsets = insets(6),
    usesAutomaticItemHeights = true,
  )
  for scrollView in [
    result.collection.scrollView(),
    result.viewer.scrollView(),
    result.comments.scrollView(),
  ]:
    scrollView.lineScroll = WheelLine
  result.viewer.scrollView().controlScrollMultiplier = 3.0'f32
  result.loader.connect(urlAssetDidFinish, result, assetDidFinish)
  var worker = HnArticleWorker(generation: result.articleGeneration)
  result.articleWorker = worker.moveToThread(backgroundWorkerPool())
  connectThreaded(
    result.articleWorker, extractArticle, result.articleWorker, extractArticle
  )
  connectThreaded(
    result.articleWorker, articleExtracted, result, FixpointApp.articleExtracted()
  )
  result.viewer.connect(
    markdownDidLayoutFirstViewport, result, articleViewportDidRender
  )
  result.viewer.connect(markdownDidLayoutDocument, result, articleDidRender)
  result.comments.connect(markdownDidLayoutDocument, result, commentsDidRender)
  result.viewer.connect(markdownDocumentLayoutDidFail, result, articleDidFail)
  result.viewer.connect(markdownDidFinishParsing, result, articleDidParse)
  result.account.connect(accountDidFetchPage, result, accountPageDidLoad)
  result.account.connect(accountDidVote, result, voteDidFinish)
  result.account.connect(accountDidLogIn, result, loginDidFinish)
  result.stories.selectionController.connect(
    selectionControllerDidChange, result, storySelectionDidChange
  )
  result.collection.connect(collectionItemWasActivated, result, storyWasActivated)

proc applyFixpointStyles(window: Window, appearance: Appearance) =
  ## Layer Fixpoint's styles over the application's theme, again whenever
  ## Merenda Settings changes it.
  let styled = parseCssTheme(FixpointCss, appearance.theme)
  if styled.diagnostics.len == 0:
    var themed = appearance
    themed.theme = styled.theme
    window.setAppearance(themed)

proc browserContent(browser: FixpointApp): StackView =
  let
    split = newSplitView(laHorizontal)
    listPane = newStackView(laVertical)
    readerPane = newStackView(laVertical)

  # Reserve room for the story list's focus ring.
  listPane.alignment = svaFill
  listPane.edgeInsets = insets(FocusRingRoom)
  listPane.addArrangedSubview(browser.accountControls())
  listPane.addArrangedSubview(browser.collection, svspFillAvailableSpace)
  readerPane.alignment = svaFill
  readerPane.edgeInsets = insets(FocusRingRoom)
  readerPane.addArrangedSubview(browser.readerControls())
  readerPane.addArrangedSubview(browser.tabs, svspFillAvailableSpace)
  split.addPane(listPane, minSize = 320.0)
  split.addPane(readerPane, minSize = 360.0)
  split.restoreState(SplitViewState(fractions: @[SidebarFraction, 1 - SidebarFraction]))

  result = newStackView(laVertical)
  result.alignment = svaFill
  result.spacing = 4
  result.edgeInsets = insets(0, WindowMargin, WindowMargin, WindowMargin)
  result.addArrangedSubview(split, svspFillAvailableSpace)
  result.addArrangedSubview(browser.storyPageControls())

when not defined(merendaTests):
  const FixpointIconPng = staticRead("fixpoint-icon.png")
  let
    app = sharedApplication()
    window = newWindow(FixpointName, frame = rect(120, 80, 1280, 860))
    browser = newFixpointApp()
    rows = newCollectionRows(
      browser.collection,
      browser.stories,
      proc(row: DirectView, controller: ArrayController, id: string) =
        discard controller
        row.storyCard(browser, id),
    )
    linkHandler = HnLinkHandler(browser: browser)
    root = browser.browserContent()

  app.icon = newImageResourceFromData(FixpointIconPng, name = "fixpoint-icon")
  initResponder(linkHandler)
  discard linkHandler.withProtocol(HnLinks)
  browser.viewer.textView().delegate = linkHandler
  browser.comments.textView().delegate = linkHandler
  browser.viewer.html = "<p>Select a story to read it here.</p>"
  browser.comments.html = "<p>Select a story to read its comments here.</p>"

  for view in [
    View(browser.collection), browser.viewer.textView(), browser.comments.textView()
  ]:
    browser.handleColumnKeys(view, window)

  window.applyFixpointStyles(app.effectiveAppearance())
  let appearanceObserver = sharedNotificationCenter().observe(
      nkApplicationAppearanceDidChange,
      proc(notification: Notification) =
        discard notification
        window.applyFixpointStyles(app.effectiveAppearance()),
      sender = DynamicAgent(app),
    )

  window.minSize = initSize(760.0, 480.0)
  browser.reload()
  app.runWindow(window, root, browser.collection)
  sharedNotificationCenter().removeObserver(appearanceObserver)
  rows.close()
  browser.stopArticleLoading()
  browser.account.close()
  browser.loader.close()
