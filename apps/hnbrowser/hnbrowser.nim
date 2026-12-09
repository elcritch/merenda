## A Hacker News reader in the layout of Figuro's `hnbrowser` example: a Load
## button across the top, story cards on the left and, on the right, tabs for
## the selected article and its comment thread, both rendered natively by
## `HtmlView`.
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
## Build and run with `nim ic -r apps/hnbrowser/hnbrowser.nim`.

import std/[sets, sugar, tables, times, xmltree]

import sigils/[core, reactive]

import merenda/nimkit
import merenda/nimkit/directviews
import merenda/foundation/urls
import merenda/services/urlassets

import ./hnaccount
import ./parsing/[account, articles, comments, frontpage, readstories]

const
  SidebarFraction = 0.29'f32 ## The story list's share of the window.
  WindowMargin = 12.0'f32 ## Space between the window's edges and its content.
  FocusRingRoom = 4.0'f32 ## Room in the list's pane for the focus ring around it.
  SelectedCardColor = color(0.80, 0.52, 0.16, 0.42)
  CardColor = color(0.55, 0.55, 0.50, 0.12)
  ReadTitleClass = "read"
  ReadTitleCss = "text-field.label.read { color: rgba(58%, 58%, 56%, 1); }"
    ## Dims the titles of stories already read.
  ReaderBackground = ContentThemeColor(red: 30, green: 30, blue: 33)
  FigureSpace = "\xE2\x80\x87" ## A space as wide as a digit.
  WheelLine = 10.0'f32
    ## Points per wheel line, as in Cocoa. The host reports trackpad movement
    ## in tenths of a point, so the pages then follow the fingers exactly.

type
  ArticleState = enum
    asNone
    asLoading
    asReady
    asFailed

  HnBrowser = ref object of Responder
    loader: UrlAssetLoader
    account: HnAccount
    stories: ArrayController ## Story ids in front-page order, and the selection.
    storyData: Table[string, Story]
    articleStates: Table[string, ArticleState]
    read: ReadStories ## Stories opened, in this launch or earlier ones.
    votes: Table[string, VoteLinks] ## Votes on offer to the signed-in reader.
    collection: CollectionView
    viewer: HtmlView
    comments: HtmlView
    tabs: TabView
    commentsTab: TabViewItem
    loading: Sigil[bool]
    status: Sigil[string]
    user: Sigil[string] ## The signed-in account, or empty.
    articleUrl: string
    article: UrlAssetHandle
    commentsUrl: string
    commentsPage: UrlAssetHandle
    thread: seq[Comment] ## The comments shown, to redraw them after a change.
    threadStoryId: string
    collapsed: HashSet[string] ## Comments folded down to their first line.

  HnLinkHandler = ref object of Responder
    browser: HnBrowser

# Browser

proc selectedId(browser: HnBrowser): string =
  browser.stories.selectionController.selectedIdentifier()

proc setArticleState(browser: HnBrowser, id: string, state: ArticleState) =
  ## Record a story's article state and redraw the cards that show it.
  if browser.articleStates.getOrDefault(id) != state:
    browser.articleStates[id] = state
    browser.collection.reloadData()

proc loadHnPage(browser: HnBrowser, url: string): UrlAssetHandle =
  ## Download a Hacker News page fresh. Signed in, it comes through the
  ## account, so it carries the reader's vote links, and arrives through
  ## `accountPageDidLoad` instead of the loader.
  if browser.account.signedIn:
    browser.account.fetchPage(url)
  else:
    discard browser.loader.removeCachedAsset(url)
    result = browser.loader.load(url)

proc readVotes(browser: HnBrowser, html: string) =
  ## Take the vote links from a page fetched as the signed-in reader. A page
  ## that names no reader means the session ended.
  if not browser.account.signedIn:
    return
  if html.signedInUser().len == 0:
    browser.account.logOut()
    browser.votes.clear()
    browser.user <- ""
    browser.loading <- false
    browser.status <- "The Hacker News session ended. Log in again to vote."
    return
  for id, links in html.parseVoteLinks():
    browser.votes[id] = links

proc renderThread(browser: HnBrowser, keepPlace = false) =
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

proc showComments(browser: HnBrowser, story: Story) =
  ## Download the story's comment thread fresh, since it keeps growing.
  if not browser.commentsPage.isNil:
    browser.loader.cancel(browser.commentsPage)
  browser.commentsUrl = story.id.commentsUrl()
  browser.comments.baseUrl = browser.commentsUrl
  browser.commentsTab.label = "Comments (" & $story.comments & ")"
  browser.comments.html = "<p>Loading comments…</p>"
  browser.thread.setLen(0)
  browser.threadStoryId = ""
  browser.collapsed.clear()
  try:
    browser.commentsPage = browser.loadHnPage(browser.commentsUrl)
  except CatchableError as error:
    browser.comments.html = errorHtml(error.msg, browser.commentsUrl)

proc markRead(browser: HnBrowser, id: string) =
  ## Remember that the reader opened story `id`, for this and later launches.
  if browser.read.incl(id):
    try:
      browser.read.save()
    except CatchableError as error:
      browser.status <- "Could not save the stories read: " & error.msg

proc toggleComment(browser: HnBrowser, id: string) =
  ## Fold a comment and its replies down to its first line, or unfold it.
  if browser.collapsed.missingOrExcl(id):
    browser.collapsed.incl id
  browser.renderThread(keepPlace = true)

proc showStory(browser: HnBrowser, id: string) =
  let story = browser.storyData[id]
  browser.markRead(id)
  browser.showComments(story)
  if not browser.article.isNil:
    browser.loader.cancel(browser.article)
  browser.articleUrl = story.url
  browser.viewer.baseUrl = story.url
  browser.viewer.html =
    sourceLinkHtml(story.url, story.site) & "<p>Loading " & xmltree.escape(story.url) &
    "…</p>"
  if browser.articleStates.getOrDefault(id) != asReady:
    browser.setArticleState(id, asLoading)
  try:
    browser.article = browser.loader.load(story.url)
  except CatchableError as error:
    browser.setArticleState(id, asFailed)
    browser.viewer.html = errorHtml(error.msg, story.url)

proc reload(browser: HnBrowser, sessionChanged = false) =
  if browser.loading{} and not sessionChanged:
    return
  browser.loading <- true
  browser.status <- "Loading the front page…"
  discard browser.loadHnPage(HnUrl)

proc showFrontPage(browser: HnBrowser, html, error: string, authenticated = false) =
  browser.loading <- false
  if error.len > 0:
    browser.status <- "Could not load the front page: " & error
    return
  var stories: seq[Story]
  try:
    stories = html.parseFrontPage()
  except CatchableError as error:
    browser.status <- "Could not read the front page: " & error.msg
    return
  var items: seq[ModelItem]
  for story in stories:
    browser.storyData[story.id] = story
    items.add modelItem(story.id, title = story.title)
  browser.status <- $stories.len & " stories, updated " & now().format("HH:mm")
  if authenticated:
    browser.readVotes(html)
  browser.stories.setItems(items)

proc showThread(browser: HnBrowser, html, error: string, authenticated = false) =
  let id = browser.selectedId()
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

proc loadedHtml(handle: UrlAssetHandle): tuple[html, error: string] =
  ## A downloaded page's text, or why there is none.
  let loaded = handle.result()
  if not handle.succeeded():
    return ("", loaded.errorMessage)
  try:
    result.html = readFile(loaded.path)
  except IOError as error:
    result.error = error.msg

proc articleDidLoad(browser: HnBrowser, handle: UrlAssetHandle) =
  let id = browser.selectedId()
  if id notin browser.storyData:
    return
  let
    story = browser.storyData[id]
    loaded = handle.result()
  browser.article = nil
  if not handle.succeeded():
    if loaded.state != ualsCancelled:
      browser.setArticleState(id, asFailed)
      browser.viewer.html = errorHtml(loaded.errorMessage, story.url)
    return
  try:
    browser.viewer.html =
      sourceLinkHtml(story.url, story.site) &
      readFile(loaded.path).articleHtml(loaded.mediaType, story.url)
    browser.setArticleState(id, asReady)
  except CatchableError as error:
    browser.setArticleState(id, asFailed)
    browser.viewer.html = errorHtml(error.msg, story.url)

proc assetDidFinish(browser: HnBrowser, handle: UrlAssetHandle) {.slot.} =
  let url = handle.result().url
  if url == HnUrl:
    if not browser.account.signedIn:
      let (html, error) = handle.loadedHtml()
      browser.showFrontPage(html, error)
    return
  # An Ask HN story's article is its comments page, so both may match.
  if url == browser.articleUrl:
    browser.articleDidLoad(handle)
  if url == browser.commentsUrl:
    browser.commentsPage = nil
    if not browser.account.signedIn and handle.result().state != ualsCancelled:
      let (html, error) = handle.loadedHtml()
      browser.showThread(html, error)

proc accountPageDidLoad(browser: HnBrowser, url, html, error: string) {.slot.} =
  if url == HnUrl:
    browser.showFrontPage(html, error, authenticated = true)
  elif url == browser.commentsUrl:
    browser.showThread(html, error, authenticated = true)

proc storySelectionDidChange(browser: HnBrowser, sender: DynamicAgent) {.slot.} =
  discard sender
  # Cards draw their own selection.
  browser.collection.reloadData()
  let id = browser.selectedId()
  if id in browser.storyData and browser.storyData[id].url != browser.articleUrl:
    browser.showStory(id)

# Account

proc vote(browser: HnBrowser, id: string, direction: VoteDirection) =
  let url = browser.votes.getOrDefault(id).voteUrl(direction)
  if url.len > 0:
    browser.status <- "Voting…"
    browser.account.vote(id, url, direction)

proc voteOnSelectedStory(browser: HnBrowser) =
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
    browser: HnBrowser, id: string, direction: VoteDirection, error: string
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

proc loginDidFinish(browser: HnBrowser, user, error: string) {.slot.} =
  if user.len == 0:
    browser.status <- error
    return
  browser.user <- user
  browser.status <- (if error.len > 0: error
  else: "Logged in as " & user & ".")
  # Fetch the pages again, now with the reader's vote links.
  browser.reload(sessionChanged = true)
  let id = browser.selectedId()
  if id in browser.storyData:
    browser.showComments(browser.storyData[id])

proc showLogin(browser: HnBrowser) =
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

proc toggleLogin(browser: HnBrowser) =
  if browser.account.signedIn:
    browser.account.logOut()
    browser.votes.clear()
    browser.user <- ""
    browser.status <- "Logged out."
    browser.collection.reloadData()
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

proc focusedPane(browser: HnBrowser, window: Window): int =
  ## The column holding the focus: 0 for the story list, 1 for the article,
  ## 2 for the comments, or -1 for none of them.
  let focused = window.firstResponder()
  result = (
    if focused.isInside(browser.collection): 0
    elif focused.isInside(browser.viewer): 1
    elif focused.isInside(browser.comments): 2
    else: -1
  )

proc focusPane(browser: HnBrowser, window: Window, pane: int) =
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

proc handleStoryKey(browser: HnBrowser, event: KeyEvent): bool =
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

proc handleColumnKey(browser: HnBrowser, window: Window, event: KeyEvent): bool =
  ## Move like Miller columns: left and right step between the story list,
  ## the article and the comments; up and down move within the focused one.
  if browser.focusedPane(window) >= 0 and browser.handleStoryKey(event):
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

proc handleColumnKeys(browser: HnBrowser, view: View, window: Window) =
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

func stateMark(state: ArticleState, read: bool): string =
  case state
  of asLoading:
    "loading…"
  of asFailed:
    "failed"
  of asNone, asReady:
    (if read: "read" else: "")

proc storyCard(row: DirectView, browser: HnBrowser, id: string) =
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
  row.backgroundColor = (if selected: SelectedCardColor else: CardColor)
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
                receiver: HnBrowser,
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

proc toolbar(browser: HnBrowser): DirectView =
  ## A wide Load button centered across the window, with the status and the
  ## login button beside it.
  result = newDirectView()
  result.viewBody:
    HStack:
      this.distribution = svdFillEqually
      this.alignment = svaCenter
      this.spacing = 16
      # With the window margin, the title lines up with the cards' text.
      this.edgeInsets = insets(12, 4)
      Label(identifier = "title", labelStyle = lsTitle):
        this.stringValue = "Hacker News"
        this.alignment = taLeft
      Button("Load", identifier = "load", focusable = false):
        this.bindValue("loading", browser.loading) do(button: Button, value: bool):
          button.title = (if value: "Loading…" else: "Load")
        this.onAction(browser) do(this: Button, receiver: HnBrowser):
          receiver.reload()
      HStack:
        this.distribution = svdNatural
        this.alignment = svaCenter
        this.spacing = 12
        Label(identifier = "status", labelStyle = lsStatus):
          this.arrangedSizing = svspFillAvailableWidth
          this.bindValue("status", browser.status) do(label: Label, value: string):
            label.stringValue = value
        Button("Log in", identifier = "login", focusable = false):
          this.bindValue("user", browser.user) do(button: Button, value: string):
            button.title = (if value.len > 0: "Log out " & value
            else: "Log in")
          this.onAction(browser) do(this: Button, receiver: HnBrowser):
            receiver.toggleLogin()

proc readerStyle(): MarkdownStyle =
  ## A dark reading theme that matches the window instead of white paper.
  var palette = initContentPalette()
  palette.background = ReaderBackground
  result = initMarkdownStyle()
  result.applyContentTheme(initContentTheme("Reader", palette, "reader"))
  result.bodyFontSize = 16
  result.documentInsets = insets(18, 28)

proc threadStyle(): MarkdownStyle =
  ## The reading theme with a line beside each level of replies.
  result = readerStyle()
  result.definitionGuides = true

proc newHnBrowser(): HnBrowser =
  result = HnBrowser(
    loader: newUrlAssetLoader("merenda-hn-browser"),
    account: newHnAccount(),
    stories: newArrayController(),
    collection: newCollectionView(),
    viewer: newHtmlView(style = readerStyle()),
    comments: newHtmlView(style = threadStyle()),
    tabs: newTabView(),
    loading: newSigil(false),
    status: newSigil(""),
    read: loadReadStories(),
  )
  result.user = newSigil(result.account.user)
  initResponder(result)
  result.tabs.add(newTabViewItem("Article", result.viewer, "article"))
  result.commentsTab =
    result.tabs.add(newTabViewItem("Comments", result.comments, "comments"))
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
  result.loader.connect(urlAssetDidFinish, result, assetDidFinish)
  result.account.connect(accountDidFetchPage, result, accountPageDidLoad)
  result.account.connect(accountDidVote, result, voteDidFinish)
  result.account.connect(accountDidLogIn, result, loginDidFinish)
  result.stories.selectionController.connect(
    selectionControllerDidChange, result, storySelectionDidChange
  )

when not defined(merendaTests):
  let
    app = sharedApplication()
    window = newWindow("Hacker News", frame = rect(120, 80, 1280, 860))
    browser = newHnBrowser()
    rows = newCollectionRows(
      browser.collection,
      browser.stories,
      proc(row: DirectView, controller: ArrayController, id: string) =
        discard controller
        row.storyCard(browser, id),
    )
    linkHandler = HnLinkHandler(browser: browser)
    split = newSplitView(laHorizontal)
    root = newStackView(laVertical)
    listPane = newStackView(laVertical)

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

  # The pane clips what lies outside it, as the focus ring around the list does.
  listPane.alignment = svaFill
  listPane.edgeInsets = insets(FocusRingRoom)
  listPane.addArrangedSubview(browser.collection, svspFillAvailableSpace)
  split.addPane(listPane, minSize = 320.0)
  split.addPane(browser.tabs, minSize = 360.0)
  split.restoreState(SplitViewState(fractions: @[SidebarFraction, 1 - SidebarFraction]))
  root.alignment = svaFill
  root.edgeInsets = insets(0, WindowMargin, WindowMargin, WindowMargin)
  root.addArrangedSubview(browser.toolbar())
  root.addArrangedSubview(split, svspFillAvailableSpace)

  var appearance = app.effectiveAppearance()
  let readTitles = parseCssTheme(ReadTitleCss, appearance.theme)
  if readTitles.diagnostics.len == 0:
    appearance.theme = readTitles.theme
    app.setAppearance(appearance)

  window.minSize = initSize(760.0, 480.0)
  browser.reload()
  app.runWindow(window, root, browser.collection)
  rows.close()
  browser.account.close()
  browser.loader.close()
