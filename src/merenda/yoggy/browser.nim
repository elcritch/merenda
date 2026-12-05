## Yoggy's documentation browser: search on the left, the page on the right.

import std/[atomics, os, strutils, unicode]
import threading/smartptrs

import sigils/[core, threadProxies, threads]

import ../foundation/[backgroundworkers, urls]
import ../services/assetcache
import ../nimkit as nimkit
from ../nimkit/view/viewgeometry import setFrameFromLayout
import ./[devdocs, htmlmarkdown]

const
  YoggySearchHeight = 30.0'f32
  YoggyStatusHeight = 24.0'f32
  YoggySidebarWidth = 300.0'f32
  YoggyAnchorMargin = 36.0'f32
    ## Room above an anchor's text for its code box border and language label.
  YoggyDefaultDocSet* = "nim"

type
  YoggyRow = object
    docSet: DocSet
    title: string
    location: DocLocation

  YoggyResultsList = ref object of nimkit.OutlineView
    rows: seq[YoggyRow]

  YoggySearchEditor = ref object of nimkit.FieldEditor
    browser: WeakRef[YoggyBrowser]

  YoggySearchCell = ref object of nimkit.TextFieldCell
    editor: YoggySearchEditor

  YoggySidebar = ref object of nimkit.View
    searchField: nimkit.TextField
    results: YoggyResultsList
    statusLabel: nimkit.Label

  YoggyLinkHandler = ref object of nimkit.Responder
    browser: WeakRef[YoggyBrowser]

  InstallControl = object
    cancelled: Atomic[bool]

  YoggyInstallWorker = ref object of AgentActor
    libraryDirectory: string

  YoggyBrowser* = ref object of nimkit.View ## The root view of a Yoggy window.
    libraryDirectory: string
    library: seq[DocSet]
    splitView: nimkit.SplitView
    sidebar: YoggySidebar
    placedDivider: bool
    searchField: nimkit.TextField
    results: YoggyResultsList
    statusLabel: nimkit.Label
    viewer: nimkit.MarkdownView
    linkHandler: YoggyLinkHandler
    currentSet: DocSet
    current: DocLocation
    currentPage: MarkdownPage
    pendingFragment: string
    installWorker: AgentProxy[YoggyInstallWorker]
    installControl: SharedPtr[InstallControl]
    installing: string

# Results list

protocol YoggyResultsDataSource of nimkit.OutlineViewDataSource:
  method numberOfChildren(
      list: YoggyResultsList, outline: nimkit.OutlineView, parentIdentifier: string
  ): int =
    if parentIdentifier.len == 0:
      result = list.rows.len

  method childIdentifier(
      list: YoggyResultsList,
      outline: nimkit.OutlineView,
      parentIdentifier: string,
      index: int,
  ): string =
    if parentIdentifier.len == 0 and index in 0 ..< list.rows.len:
      result = $index

  method outlineItem(
      list: YoggyResultsList, outline: nimkit.OutlineView, identifier: string
  ): nimkit.OutlineItem =
    let index =
      try:
        parseInt(identifier)
      except ValueError:
        -1
    if index in 0 ..< list.rows.len:
      let row = list.rows[index]
      result = nimkit.initOutlineItem(
        identifier, row.title, leaf = true, tooltip = row.docSet.name
      )

proc selectedRow(list: YoggyResultsList): int =
  try:
    parseInt(list.selectedItemIdentifier())
  except ValueError:
    -1

# Navigation

func docSets*(browser: YoggyBrowser): seq[DocSet] =
  ## Return the installed documentation sets the browser searches.
  browser.library

func currentLocation*(browser: YoggyBrowser): DocLocation =
  ## Return the displayed page and the anchor it was opened at.
  browser.current

func currentMarkdown*(browser: YoggyBrowser): string =
  ## Return the Markdown rendered for the displayed page.
  browser.currentPage.markdown

func resultTitles*(browser: YoggyBrowser): seq[string] =
  ## Return the titles listed in the results, top first.
  for row in browser.results.rows:
    result.add row.title

func searchField*(browser: YoggyBrowser): nimkit.TextField =
  browser.searchField

func viewer*(browser: YoggyBrowser): nimkit.MarkdownView =
  browser.viewer

proc setStatus(browser: YoggyBrowser, text: string) =
  browser.statusLabel.text = text

proc anchorTextIndex(browser: YoggyBrowser, fragment: string): int =
  ## Locate an anchor's rendered text, as a character index into the viewer.
  result = -1
  var text = ""
  for anchor in browser.currentPage.anchors:
    if anchor.id == fragment:
      text = anchor.text
      break
  if text.len == 0:
    return
  let
    rendered = browser.viewer.textView().stringValue()
    byteIndex = rendered.find(text)
  if byteIndex >= 0:
    result = rendered[0 ..< byteIndex].runeLen()

proc scrollToFragment(browser: YoggyBrowser): bool =
  ## Scroll the pending anchor to the top once its text has been laid out.
  let index = browser.anchorTextIndex(browser.pendingFragment)
  if index < 0:
    return
  # Size the document first; the offset is clamped to the current content height.
  browser.viewer.layoutSubtreeIfNeeded()
  let
    scrollView = browser.viewer.scrollView()
    target = browser.viewer.textView().characterRect(index)
    offset = max(target.minY - YoggyAnchorMargin, 0.0'f32)
  scrollView.contentOffset = nimkit.initPoint(0, offset)
  # Anchors near the end of a page stop at the bottom instead of the top.
  let reachable = min(offset, scrollView.maximumContentOffset().y)
  result = scrollView.contentOffset().y >= reachable - 1.0'f32

proc revealPendingAnchor(browser: YoggyBrowser) =
  ## Scroll to the pending anchor once the page is parsed, rendered and laid out.
  ## Called again from the viewer's parse and layout signals until it succeeds,
  ## since scrolling a viewer without a window or size would clamp to the top.
  if browser.pendingFragment.len == 0:
    return
  let viewer = browser.viewer
  if viewer.window().isNil or viewer.scrollView().viewportSize().height <= 0 or
      viewer.isMarkdownParsing() or viewer.isMarkdownRendering() or
      viewer.isMarkdownLayoutPending():
    return
  if browser.scrollToFragment():
    browser.pendingFragment = ""

proc viewerDidFinishParsing(browser: YoggyBrowser, workerThreadId: int) {.slot.} =
  discard workerThreadId
  browser.revealPendingAnchor()

proc viewerLayoutDidComplete(
    browser: YoggyBrowser, snapshot: nimkit.TextLayoutSnapshot
) {.slot.} =
  discard snapshot
  browser.revealPendingAnchor()

proc showLocation*(
    browser: YoggyBrowser, docSet: DocSet, location: DocLocation
): bool {.discardable.} =
  ## Display a page, scrolling to `location.fragment` once it renders.
  if docSet.isNil or not docSet.hasPage(location.page):
    return
  if docSet != browser.currentSet or location.page != browser.current.page:
    browser.currentSet = docSet
    browser.currentPage =
      htmlToMarkdown(docSet.pageHtml(location.page), codeLanguage = docSet.slug)
    browser.viewer.markdown = browser.currentPage.markdown
    browser.viewer.scrollView().contentOffset = nimkit.initPoint(0, 0)
  browser.current = location
  browser.pendingFragment = location.fragment
  browser.setStatus(docSet.name & " › " & location.page)
  browser.revealPendingAnchor()
  true

proc showSelectedResult(browser: YoggyBrowser) =
  let index = browser.results.selectedRow()
  if index in 0 ..< browser.results.rows.len:
    let row = browser.results.rows[index]
    discard browser.showLocation(row.docSet, row.location)

proc followLink*(browser: YoggyBrowser, href: string): bool =
  ## Open a link from the displayed page: web links in the system browser,
  ## documentation links in this window.
  let url = urls.initUrl(href)
  if url.isHttpUrl():
    let application = nimkit.sharedApplication()
    return application.workspace().openUrl(url).succeeded
  if browser.currentSet.isNil:
    return
  result =
    browser.showLocation(browser.currentSet, browser.current.resolveDocLink(href))

proc reloadResults(browser: YoggyBrowser) =
  let query = browser.searchField.stringValue()
  var rows: seq[YoggyRow]
  let labelSets = browser.library.len > 1
  if query.strip().len == 0:
    for docSet in browser.library:
      for entry in docSet.entries:
        if '#' notin entry.path:
          rows.add YoggyRow(
            docSet: docSet,
            title: entry.name & (if labelSets: "  —  " & docSet.name else: ""),
            location: splitDocPath(entry.path),
          )
  else:
    for match in searchDocs(browser.library, query):
      let entry = match.entryOf()
      rows.add YoggyRow(
        docSet: match.docSet,
        title:
          entry.displayName() & (if labelSets: "  —  " & match.docSet.name
          else: ""),
        location: splitDocPath(entry.path),
      )
  browser.results.rows = rows
  browser.results.reloadOutlineData()
  if rows.len > 0:
    browser.results.selectedItemIdentifier = "0"
    browser.results.scrollItemToVisible(0)
  if browser.installing.len == 0:
    browser.setStatus(
      if browser.library.len == 0:
        "No documentation installed"
      elif rows.len == 0:
        "No matches"
      else:
        $rows.len & (if rows.len == 1: " result" else: " results")
    )

proc moveSelection(browser: YoggyBrowser, delta: int) =
  let count = browser.results.rows.len
  if count == 0:
    return
  let next = clamp(browser.results.selectedRow() + delta, 0, count - 1)
  browser.results.selectedItemIdentifier = $next
  browser.results.scrollItemToVisible(next)
  browser.showSelectedResult()

proc search*(browser: YoggyBrowser, query: string) =
  ## Replace the search text, list the matches and show the best one.
  browser.searchField.stringValue = query
  browser.reloadResults()
  browser.showSelectedResult()

proc reloadLibrary*(browser: YoggyBrowser) =
  ## Reload the installed documentation sets from disk.
  browser.library = loadDocLibrary(browser.libraryDirectory)
  browser.reloadResults()

proc searchTextDidChange(browser: YoggyBrowser, sender: nimkit.DynamicAgent) {.slot.} =
  discard sender
  browser.reloadResults()
  browser.showSelectedResult()

proc resultSelectionDidChange(
    browser: YoggyBrowser, sender: nimkit.DynamicAgent
) {.slot.} =
  discard sender
  browser.showSelectedResult()

protocol YoggySearchCellEditing of nimkit.CellEditingProtocol:
  method fieldEditorForView(
      cell: YoggySearchCell, controlView: nimkit.View
  ): nimkit.FieldEditor =
    discard controlView
    cell.editor

protocol YoggySearchMovement of nimkit.TextEditingCommandProtocol:
  method moveUp(editor: YoggySearchEditor, args: nimkit.ActionArgs) =
    discard args
    if not editor.browser.isNil:
      editor.browser[].moveSelection(-1)

  method moveDown(editor: YoggySearchEditor, args: nimkit.ActionArgs) =
    discard args
    if not editor.browser.isNil:
      editor.browser[].moveSelection(1)

protocol YoggySearchActivation of nimkit.KeyViewCommandProtocol:
  method insertNewline(editor: YoggySearchEditor, args: nimkit.ActionArgs) =
    ## Return moves reading focus to the page.
    discard args
    if not editor.browser.isNil:
      let
        browser = editor.browser[]
        owner = browser.window()
      if owner of nimkit.Window:
        discard nimkit.Window(owner).makeFirstResponder(browser.viewer.textView())

protocol YoggyLinkDelegate of nimkit.TextViewDelegateProtocol:
  method tvClickedLink(
      handler: YoggyLinkHandler,
      textView: nimkit.TextView,
      link: string,
      range: nimkit.TextRange,
  ): bool =
    discard textView
    discard range
    if not handler.browser.isNil:
      result = handler.browser[].followLink(link)

# Installation

proc installRequested(
  worker: AgentProxy[YoggyInstallWorker],
  slug: string,
  control: SharedPtr[InstallControl],
) {.signal.}

proc installFinished(worker: YoggyInstallWorker, slug, error: string) {.signal.}

proc installRequested(
    worker: YoggyInstallWorker, slug: string, control: SharedPtr[InstallControl]
) {.slot.} =
  let outcome = installDevDocs(
    slug,
    worker.libraryDirectory,
    cancelled = proc(): bool {.gcsafe.} =
      control[].cancelled.load(moAcquire),
  )
  emit worker.installFinished(slug, outcome.error)

proc installFinished(browser: YoggyBrowser, slug, error: string) {.slot.} =
  browser.installing = ""
  if error.len > 0:
    browser.setStatus(error)
    return
  browser.reloadLibrary()
  browser.setStatus("Installed " & slug)

proc installDocSet*(browser: YoggyBrowser, slug: string): bool {.discardable.} =
  ## Download a DevDocs set in the background, then search it.
  if browser.installing.len > 0 or not slug.isDocSlug():
    return
  if browser.installWorker.isNil:
    startLocalThreadDefault()
    var worker = YoggyInstallWorker(libraryDirectory: browser.libraryDirectory)
    browser.installWorker = worker.moveToThread(backgroundWorkerPool())
    connectThreaded(
      browser.installWorker, installRequested, browser.installWorker, installRequested
    )
    connectThreaded(
      browser.installWorker, installFinished, browser, YoggyBrowser.installFinished()
    )
  browser.installing = slug
  browser.installControl = newSharedPtr(InstallControl)
  browser.installControl[].cancelled.store(false, moRelaxed)
  browser.setStatus("Downloading " & slug & " documentation from DevDocs…")
  emit browser.installWorker.installRequested(slug, browser.installControl)
  true

proc close*(browser: YoggyBrowser) =
  ## Cancel background work owned by the browser.
  if not browser.installControl.isNil:
    browser.installControl[].cancelled.store(true, moRelease)
  if not browser.installWorker.isNil:
    browser.installWorker.disconnect(installFinished, browser)
    browser.installWorker = nil

# Appearance

proc usesDarkAppearance(view: nimkit.View): bool =
  let
    appearance = view.effectiveAppearance()
    context = nimkit.controlStyle(nimkit.srView)
    fallback = appearance.resolveColor(
      context, nimkit.StyleBackgroundColor, nimkit.color(1.0, 1.0, 1.0, 1.0)
    )
    background = appearance
      .resolveFill(context, nimkit.fill(fallback), nimkit.StyleBackgroundFill)
      .centerColor()
  0.2126'f32 * background.r + 0.7152'f32 * background.g + 0.0722'f32 * background.b <
    0.5'f32

proc applyReaderTheme*(browser: YoggyBrowser) =
  ## Color pages with a bundled reader theme that matches the window's appearance.
  let name =
    if browser.usesDarkAppearance(): "gitHub-dark.toml" else: "gitHub-light.toml"
  try:
    let directory =
      nimkit.installBundledContentThemes(assetCacheDirectory("yoggy") / "themes")
    browser.viewer.contentTheme = nimkit.loadContentTheme(directory / name)
  except CatchableError:
    discard

# Construction

protocol YoggySidebarLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(sidebar: YoggySidebar) =
    let
      bounds = sidebar.bounds()
      width = bounds.size.width
    sidebar.searchField.setFrameFromLayout(
      nimkit.rect(8, 8, max(width - 16, 0), YoggySearchHeight - 4)
    )
    sidebar.results.setFrameFromLayout(
      nimkit.rect(
        0,
        YoggySearchHeight + 8,
        width,
        max(bounds.size.height - YoggySearchHeight - 8 - YoggyStatusHeight, 0),
      )
    )
    sidebar.statusLabel.setFrameFromLayout(
      nimkit.rect(
        8,
        max(bounds.size.height - YoggyStatusHeight, 0),
        max(width - 16, 0),
        YoggyStatusHeight,
      )
    )

protocol YoggyBrowserLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(browser: YoggyBrowser) =
    let bounds = browser.bounds()
    browser.splitView.setFrameFromLayout(bounds)
    if not browser.placedDivider and bounds.size.width > 0:
      browser.splitView.setPositionOfDivider(
        0, min(YoggySidebarWidth, bounds.size.width * 0.4'f32)
      )
      browser.placedDivider = true

proc newSearchField(browser: YoggyBrowser): nimkit.TextField =
  let editor = YoggySearchEditor(browser: browser.unsafeWeakRef())
  editor.initFieldEditorFields()
  discard editor.withProtocol(YoggySearchMovement)
  discard editor.withProtocol(YoggySearchActivation)
  let cell = YoggySearchCell(editor: editor)
  cell.initTextFieldCellFields()
  discard cell.withProtocol(YoggySearchCellEditing)
  result = nimkit.newTextField()
  result.setCell(cell)
  result.autoresizingMaskConstraints = true
  result.placeholder = "Search documentation"
  result.accessibilityLabel = "Search documentation"

proc newYoggyBrowser*(libraryDirectory = defaultYoggyLibraryDirectory()): YoggyBrowser =
  ## Create a browser over the documentation sets installed in `libraryDirectory`.
  result = YoggyBrowser(libraryDirectory: libraryDirectory)
  result.initViewFields()
  discard result.withProtocol(YoggyBrowserLayout)

  result.searchField = result.newSearchField()
  result.results = YoggyResultsList()
  result.results.initOutlineViewFields()
  discard result.results.withProtocol(YoggyResultsDataSource)
  result.results.outlineDataSource = result.results
  result.results.outlineColumn().title = "Results"
  result.results.selectionMode = nimkit.tsmSingle
  result.results.accessibilityLabel = "Search results"
  result.statusLabel = nimkit.newStatusLabel("")

  result.sidebar = YoggySidebar(
    searchField: result.searchField,
    results: result.results,
    statusLabel: result.statusLabel,
  )
  result.sidebar.initViewFields()
  discard result.sidebar.withProtocol(YoggySidebarLayout)
  for child in [nimkit.View(result.searchField), result.results, result.statusLabel]:
    result.sidebar.addSubview(child)

  result.viewer = nimkit.newMarkdownView()
  result.linkHandler = YoggyLinkHandler(browser: result.unsafeWeakRef())
  nimkit.initResponder(result.linkHandler)
  discard result.linkHandler.withProtocol(YoggyLinkDelegate)
  result.viewer.textView().delegate = result.linkHandler

  result.splitView = nimkit.newSplitView(nimkit.laHorizontal)
  result.splitView.addPane(result.sidebar, minSize = 180.0'f32, maxSize = 520.0'f32)
  result.splitView.addPane(result.viewer, minSize = 320.0'f32)
  result.addSubview(result.splitView)

  result.searchField.connect(nimkit.textDidChange, result, searchTextDidChange)
  result.results.connect(nimkit.selectionDidChange, result, resultSelectionDidChange)
  result.viewer.connect(nimkit.markdownDidFinishParsing, result, viewerDidFinishParsing)
  result.viewer.textView().layoutManager().connect(
    nimkit.layoutDidComplete, result, viewerLayoutDidComplete
  )
  result.reloadLibrary()
