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
## Build and run with `nim ic -r apps/hnbrowser/hnbrowser.nim`.

import std/[sugar, tables, times, xmltree]

import sigils/[core, reactive]

import merenda/nimkit
import merenda/nimkit/directviews
import merenda/foundation/urls
import merenda/services/urlassets

import ./parsing/[articles, comments, frontpage]

const
  SidebarFraction = 0.29'f32 ## The story list's share of the window.
  WindowMargin = 12.0'f32 ## Space between the window's edges and its content.
  FocusRingRoom = 4.0'f32 ## Room in the list's pane for the focus ring around it.
  SelectedCardColor = color(0.80, 0.52, 0.16, 0.42)
  CardColor = color(0.55, 0.55, 0.50, 0.12)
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
    browser.viewer.html =
      sourceLinkHtml(story.url, story.site) &
      readFile(loaded.path).articleHtml(loaded.mediaType, story.url)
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

proc openInBrowser(link: string): bool =
  ## Open a web address in the system browser. False for other addresses.
  if initUrl(link).isHttpUrl():
    result = sharedApplication().workspace().openUrl(link).succeeded

protocol HnLinks of TextViewDelegateProtocol:
  method tvClickedLink(
      handler: HnLinkHandler, textView: TextView, link: string, range: TextRange
  ): bool =
    discard textView
    discard range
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

proc openSelectedStory(browser: HnBrowser, event: KeyEvent): bool =
  ## `o` opens the selected story's article in the system browser and `c`
  ## its Hacker News page.
  let id = browser.selectedId()
  if event.modifiers != {} or id notin browser.storyData:
    return
  case event.key
  of keyO:
    result = browser.storyData[id].url.openInBrowser()
  of keyC:
    result = id.commentsUrl().openInBrowser()
  else:
    discard

proc handleColumnKey(browser: HnBrowser, window: Window, event: KeyEvent): bool =
  ## Move like Miller columns: left and right step between the story list,
  ## the article and the comments; up and down move within the focused one.
  if browser.focusedPane(window) >= 0 and browser.openSelectedStory(event):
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

proc threadStyle(): MarkdownStyle =
  ## The reading theme with a line beside each level of replies.
  result = readerStyle()
  result.definitionGuides = true

proc newHnBrowser(): HnBrowser =
  result = HnBrowser(
    loader: newUrlAssetLoader("merenda-hn-browser"),
    stories: newArrayController(),
    collection: newCollectionView(),
    viewer: newHtmlView(style = readerStyle()),
    comments: newHtmlView(style = threadStyle()),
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
  for scrollView in [
    result.collection.scrollView(),
    result.viewer.scrollView(),
    result.comments.scrollView(),
  ]:
    scrollView.lineScroll = WheelLine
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

window.minSize = initSize(760.0, 480.0)
browser.reload()
app.runWindow(window, root, browser.collection)
rows.close()
browser.loader.close()
