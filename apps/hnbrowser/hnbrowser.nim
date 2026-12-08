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
## Links open in the system browser.
##
## Build and run with `nim ic -r apps/hnbrowser/hnbrowser.nim`.

import std/[tables, times, xmltree]

import sigils/[core, reactive]

import merenda/nimkit
import merenda/nimkit/directviews
import merenda/foundation/urls
import merenda/services/urlassets

import ./parsing/[articles, comments, frontpage]

const
  SidebarFraction = 0.37'f32 ## The story list's share of the window, as in Figuro's.
  SelectedCardColor = color(0.80, 0.52, 0.16, 0.42)
  CardColor = color(0.55, 0.55, 0.50, 0.12)
  ReaderBackground = ContentThemeColor(red: 30, green: 30, blue: 33)
  FigureSpace = "\xE2\x80\x87" ## A space as wide as a digit.

type
  ArticleState = enum
    asNone
    asLoading
    asReady
    asFailed

  HnBrowser = ref object of Responder
    loader: UrlAssetLoader
    stories: ArrayController ## Story ids in front-page order, and the selection.
    storyData: Table[string, Story]
    articleStates: Table[string, ArticleState]
    collection: CollectionView
    viewer: HtmlView
    comments: HtmlView
    tabs: TabView
    commentsTab: TabViewItem
    loading: Sigil[bool]
    status: Sigil[string]
    articleUrl: string
    article: UrlAssetHandle
    commentsUrl: string
    commentsPage: UrlAssetHandle

  HnLinkHandler = ref object of Responder

# Browser

proc selectedId(browser: HnBrowser): string =
  browser.stories.selectionController.selectedIdentifier()

proc setArticleState(browser: HnBrowser, id: string, state: ArticleState) =
  ## Record a story's article state and redraw the cards that show it.
  if browser.articleStates.getOrDefault(id) != state:
    browser.articleStates[id] = state
    browser.collection.reloadData()

proc showComments(browser: HnBrowser, story: Story) =
  ## Download the story's comment thread fresh, since it keeps growing.
  if not browser.commentsPage.isNil:
    browser.loader.cancel(browser.commentsPage)
  browser.commentsUrl = story.id.commentsUrl()
  browser.comments.baseUrl = browser.commentsUrl
  browser.commentsTab.label = "Comments (" & $story.comments & ")"
  browser.comments.html = "<p>Loading comments…</p>"
  discard browser.loader.removeCachedAsset(browser.commentsUrl)
  try:
    browser.commentsPage = browser.loader.load(browser.commentsUrl)
  except CatchableError as error:
    browser.comments.html = errorHtml(error.msg, browser.commentsUrl)

proc showStory(browser: HnBrowser, id: string) =
  let story = browser.storyData[id]
  browser.showComments(story)
  if not browser.article.isNil:
    browser.loader.cancel(browser.article)
  browser.articleUrl = story.url
  browser.viewer.baseUrl = story.url
  browser.viewer.html = "<p>Loading " & xmltree.escape(story.url) & "…</p>"
  if browser.articleStates.getOrDefault(id) != asReady:
    browser.setArticleState(id, asLoading)
  try:
    browser.article = browser.loader.load(story.url)
  except CatchableError as error:
    browser.setArticleState(id, asFailed)
    browser.viewer.html = errorHtml(error.msg, story.url)

proc reload(browser: HnBrowser) =
  if browser.loading{}:
    return
  browser.loading <- true
  browser.status <- "Loading the front page…"
  discard browser.loader.removeCachedAsset(HnUrl)
  browser.loader.load(HnUrl)

proc frontPageDidLoad(browser: HnBrowser, handle: UrlAssetHandle) =
  browser.loading <- false
  let loaded = handle.result()
  if not handle.succeeded():
    browser.status <- "Could not load the front page: " & loaded.errorMessage
    return
  var stories: seq[Story]
  try:
    stories = readFile(loaded.path).parseFrontPage()
  except CatchableError as error:
    browser.status <- "Could not read the front page: " & error.msg
    return
  var items: seq[ModelItem]
  for story in stories:
    browser.storyData[story.id] = story
    items.add modelItem(story.id, title = story.title)
  browser.stories.setItems(items)
  browser.status <- $stories.len & " stories, updated " & now().format("HH:mm")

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
    browser.viewer.html = readFile(loaded.path).articleHtml(loaded.mediaType, story.url)
    browser.setArticleState(id, asReady)
  except CatchableError as error:
    browser.setArticleState(id, asFailed)
    browser.viewer.html = errorHtml(error.msg, story.url)

proc commentsDidLoad(browser: HnBrowser, handle: UrlAssetHandle) =
  let id = browser.selectedId()
  if id notin browser.storyData:
    return
  let loaded = handle.result()
  browser.commentsPage = nil
  if not handle.succeeded():
    if loaded.state != ualsCancelled:
      browser.comments.html = errorHtml(loaded.errorMessage, browser.commentsUrl)
    return
  try:
    let thread = readFile(loaded.path).parseComments()
    browser.commentsTab.label = "Comments (" & $thread.len & ")"
    browser.comments.html = browser.storyData[id].commentsHtml(thread)
  except CatchableError as error:
    browser.comments.html = errorHtml(error.msg, browser.commentsUrl)

proc assetDidFinish(browser: HnBrowser, handle: UrlAssetHandle) {.slot.} =
  let url = handle.result().url
  if url == HnUrl:
    browser.frontPageDidLoad(handle)
    return
  # An Ask HN story's article is its comments page, so both may match.
  if url == browser.articleUrl:
    browser.articleDidLoad(handle)
  if url == browser.commentsUrl:
    browser.commentsDidLoad(handle)

proc storySelectionDidChange(browser: HnBrowser, sender: DynamicAgent) {.slot.} =
  discard sender
  # Cards draw their own selection.
  browser.collection.reloadData()
  let id = browser.selectedId()
  if id in browser.storyData and browser.storyData[id].url != browser.articleUrl:
    browser.showStory(id)

protocol HnLinks of TextViewDelegateProtocol:
  method tvClickedLink(
      handler: HnLinkHandler, textView: TextView, link: string, range: TextRange
  ): bool =
    discard textView
    discard range
    if initUrl(link).isHttpUrl():
      result = sharedApplication().workspace().openUrl(link).succeeded

# Views

func rankText(story: Story): string =
  ## Pad one-digit ranks so every title starts in the same column.
  (if story.rank.len < 2: FigureSpace else: "") & story.rank & "."

func stateMark(state: ArticleState): string =
  case state
  of asNone: ""
  of asLoading: "loading…"
  of asReady: "read"
  of asFailed: "failed"

proc storyCard(row: DirectView, browser: HnBrowser, id: string) =
  ## One story: its rank and title, then votes, comments, site and whether
  ## its article has loaded.
  let
    story = browser.storyData.getOrDefault(id)
    selected = browser.stories.selectionController.isSelected(id)
    state = browser.articleStates.getOrDefault(id)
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
        HStack:
          this.distribution = svdNatural
          this.spacing = 18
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
            this.stringValue = state.stateMark()

proc toolbar(browser: HnBrowser): DirectView =
  ## A wide Load button centered across the window, with the status beside it.
  result = newDirectView()
  result.viewBody:
    HStack:
      this.distribution = svdFillEqually
      this.alignment = svaCenter
      this.spacing = 16
      this.edgeInsets = insets(12, 16)
      Label(identifier = "title", labelStyle = lsTitle):
        this.stringValue = "Hacker News"
        this.alignment = taLeft
      Button("Load", identifier = "load", focusable = false):
        this.bindValue("loading", browser.loading) do(button: Button, value: bool):
          button.title = (if value: "Loading…" else: "Load")
        this.onAction(browser) do(this: Button, receiver: HnBrowser):
          receiver.reload()
      Label(identifier = "status", labelStyle = lsStatus):
        this.bindValue("status", browser.status) do(label: Label, value: string):
          label.stringValue = value

proc readerStyle(): MarkdownStyle =
  ## A dark reading theme that matches the window instead of white paper.
  var palette = initContentPalette()
  palette.background = ReaderBackground
  result = initMarkdownStyle()
  result.applyContentTheme(initContentTheme("Reader", palette, "reader"))
  result.bodyFontSize = 16
  result.documentInsets = insets(18, 28)

proc newHnBrowser(): HnBrowser =
  result = HnBrowser(
    loader: newUrlAssetLoader("merenda-hn-browser"),
    stories: newArrayController(),
    collection: newCollectionView(),
    viewer: newHtmlView(style = readerStyle()),
    comments: newHtmlView(style = readerStyle()),
    tabs: newTabView(),
    loading: newSigil(false),
    status: newSigil(""),
  )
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
  result.loader.connect(urlAssetDidFinish, result, assetDidFinish)
  result.stories.selectionController.connect(
    selectionControllerDidChange, result, storySelectionDidChange
  )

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
  linkHandler = HnLinkHandler()
  split = newSplitView(laHorizontal)
  root = newStackView(laVertical)

initResponder(linkHandler)
discard linkHandler.withProtocol(HnLinks)
browser.viewer.textView().delegate = linkHandler
browser.comments.textView().delegate = linkHandler
browser.viewer.html = "<p>Select a story to read it here.</p>"
browser.comments.html = "<p>Select a story to read its comments here.</p>"

split.addPane(browser.collection, minSize = 320.0)
split.addPane(browser.tabs, minSize = 360.0)
split.restoreState(SplitViewState(fractions: @[SidebarFraction, 1 - SidebarFraction]))
root.alignment = svaFill
root.addArrangedSubview(browser.toolbar())
root.addArrangedSubview(split, svspFillAvailableSpace)

window.minSize = initSize(760.0, 480.0)
browser.reload()
app.runWindow(window, root, browser.collection)
rows.close()
browser.loader.close()
