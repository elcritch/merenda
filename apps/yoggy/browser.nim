## Yoggy's documentation browser: search on the left, the page on the right.

import std/[algorithm, atomics, os, sequtils, strutils, unicode]
import threading/smartptrs

import sigils/[core, threadProxies, threads]

import merenda/foundation/[backgroundworkers, urls]
import merenda/services/assetcache
import merenda/nimkit as nimkit
when defined(merendaNimkitDynlib):
  from merenda_nimkit_viewgeometry import setFrameFromLayout
else:
  from merenda/nimkit/view/viewgeometry import setFrameFromLayout
import merenda/nimkit/text/htmlmarkdown
import ./docsets/[devdocs, markdowndocs]

const
  YoggyControlInset = 8.0'f32
  YoggyControlHeight = 26.0'f32
  YoggyControlSpacing = 8.0'f32
  YoggyStatusHeight = 24.0'f32
  YoggySpinnerSize = 32.0'f32
  YoggyToolbarHeight = YoggyControlInset * 2 + YoggyControlHeight
  YoggyThemeButtonWidth = 180.0'f32
  YoggySizeButtonWidth = 32.0'f32
  YoggySectionsMaxWidth = 320.0'f32
  YoggySectionDepth = 3 ## Deepest heading level listed in the sections menu.
  YoggySectionPrompt = "Go to section…"
  YoggySectionRows = 16
  YoggyTextScales = [0.7'f32, 0.8, 0.9, 1.0, 1.1, 1.25, 1.4, 1.6, 1.8, 2.0]
  YoggyDefaultTextScale = 3 ## Index of 1.0 in `YoggyTextScales`.
  YoggyModuleColumn = "module"
  YoggySidebarWidth = 300.0'f32
  YoggyAnchorMargin = 36.0'f32
    ## Room above an anchor's text for its code box border and language label.
  YoggyDefaultDocSet* = "nim"
  YoggyControlScrollMultiplier* = 3.0'f32
    ## How much faster the wheel scrolls while Control is held, as in Kosmo.

type
  YoggyTarget = object
    ## Rendered text to scroll to, skipping `occurrence` earlier whole-line matches.
    text: string
    occurrence: int

  YoggyRow = object
    docSet: DocSet
    title: string
    module: string
    location: DocLocation

  YoggyResultsList = ref object of nimkit.OutlineView
    rows: seq[YoggyRow]

  YoggySearchEditor = ref object of nimkit.FieldEditor
    browser: WeakRef[YoggyBrowser]

  YoggySearchCell = ref object of nimkit.TextFieldCell
    editor: YoggySearchEditor

  YoggySidebar = ref object of nimkit.View
    languageButton: nimkit.PopupMenuButton
    searchField: nimkit.TextField
    results: YoggyResultsList
    statusLabel: nimkit.Label

  YoggySectionBox = ref object of nimkit.ComboBox
    ## Lists the page's sections; typing narrows the list, as in `proc`.
    browser: WeakRef[YoggyBrowser]
    options: nimkit.ComboBoxOptionList
    filter: string

  YoggyPage = ref object of nimkit.View
    ## The reading pane: a toolbar above the viewer, and a spinner over the
    ## viewer while documentation downloads.
    sectionBox: YoggySectionBox
    themeButton: nimkit.PopupMenuButton
    colorModeButton: nimkit.Button
    smallerButton: nimkit.Button
    largerButton: nimkit.Button
    viewer: nimkit.MarkdownView
    spinner: nimkit.ProgressIndicator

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
    languageButton: nimkit.PopupMenuButton
    languageSlug: string
    searchField: nimkit.TextField
    results: YoggyResultsList
    statusLabel: nimkit.Label
    viewer: nimkit.MarkdownView
    page: YoggyPage
    linkHandler: YoggyLinkHandler
    currentSet: DocSet
    current: DocLocation
    currentPage: MarkdownPage
    pendingTarget: YoggyTarget
    readingTarget: YoggyTarget ## The anchor or section last scrolled to.
    sections: seq[YoggyTarget]
    themeDirectory: string
    themeName: string ## A bundled theme file, or empty to follow the appearance.
    textScaleIndex: int
    baseBodyFontSize: float32
    baseHeadingFontSizes: array[6, float32]
    installWorker: AgentProxy[YoggyInstallWorker]
    installControl: SharedPtr[InstallControl]
    installing: string
    installTarget: DocLocation ## A website page to show once its set reinstalls.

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
        identifier,
        row.title,
        cells = [nimkit.tableCell(YoggyModuleColumn, nimkit.toObj(row.module))],
        leaf = true,
        tooltip = row.title,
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

func resultModules*(browser: YoggyBrowser): seq[string] =
  ## Return the module column of the results, top first.
  for row in browser.results.rows:
    result.add row.module

func language*(browser: YoggyBrowser): string =
  ## Return the slug of the documentation set being searched, such as `nim`.
  browser.languageSlug

func selectedSet(browser: YoggyBrowser): DocSet =
  for docSet in browser.library:
    if docSet.slug == browser.languageSlug:
      return docSet

func languageInstalled*(browser: YoggyBrowser): bool =
  ## Return whether the selected language's documentation is installed.
  not browser.selectedSet().isNil

func searchField*(browser: YoggyBrowser): nimkit.TextField =
  browser.searchField

func viewer*(browser: YoggyBrowser): nimkit.MarkdownView =
  browser.viewer

func sectionBox*(browser: YoggyBrowser): nimkit.ComboBox =
  ## Return the toolbar box that lists the page's sections.
  browser.page.sectionBox

proc `busy=`(browser: YoggyBrowser, busy: bool) =
  ## Show or hide the page's spinner.
  let spinner = browser.page.spinner
  if spinner.hidden() != busy:
    return
  spinner.hidden = not busy
  if busy:
    spinner.startAnimation()
  else:
    spinner.stopAnimation()

proc busy*(browser: YoggyBrowser): bool =
  ## Return whether the page shows the download spinner.
  not browser.page.spinner.hidden()

proc setStatus(browser: YoggyBrowser, text: string) =
  browser.statusLabel.text = text

func anchorTarget(page: MarkdownPage, fragment: string): YoggyTarget =
  ## Locate an anchor by its rendered text; repeated texts are told apart by
  ## how many earlier anchors share them.
  for anchor in page.anchors:
    if anchor.id == fragment:
      result.text = anchor.text
      break
  if result.text.len == 0:
    return
  for anchor in page.anchors:
    if anchor.id == fragment:
      break
    if anchor.text == result.text:
      inc result.occurrence

proc targetTextIndex(browser: YoggyBrowser, target: YoggyTarget): int =
  ## Locate a target's rendered text, as a character index into the viewer.
  ## Headings and signatures render on lines of their own, so a whole-line match
  ## is preferred over the same words in body text.
  result = -1
  if target.text.len == 0:
    return
  let rendered = browser.viewer.textView().stringValue()
  var
    byteIndex = -1
    start = 0
    remaining = target.occurrence
  while byteIndex < 0:
    let found = rendered.find(target.text, start)
    if found < 0:
      break
    let
      after = found + target.text.len
      wholeLine =
        (found == 0 or rendered[found - 1] == '\n') and
        (after == rendered.len or rendered[after] == '\n')
    if wholeLine:
      if remaining == 0:
        byteIndex = found
      else:
        dec remaining
    start = found + 1
  if byteIndex < 0:
    byteIndex = rendered.find(target.text)
  if byteIndex >= 0:
    result = rendered[0 ..< byteIndex].runeLen()

proc scrollToTarget(browser: YoggyBrowser): bool =
  ## Scroll the pending target to the top once its text has been laid out.
  let index = browser.targetTextIndex(browser.pendingTarget)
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

proc revealPendingTarget(browser: YoggyBrowser) =
  ## Scroll to the pending target once the page is parsed, rendered and laid out.
  ## Called again from the viewer's parse and layout signals until it succeeds,
  ## since scrolling a viewer without a window or size would clamp to the top.
  if browser.pendingTarget.text.len == 0:
    return
  let viewer = browser.viewer
  if viewer.window().isNil or viewer.scrollView().viewportSize().height <= 0 or
      viewer.isMarkdownParsing() or viewer.isMarkdownRendering() or
      viewer.isMarkdownLayoutPending():
    return
  if browser.scrollToTarget():
    browser.pendingTarget = YoggyTarget()

proc viewerDidFinishParsing(browser: YoggyBrowser, workerThreadId: int) {.slot.} =
  discard workerThreadId
  browser.revealPendingTarget()

proc viewerLayoutDidComplete(
    browser: YoggyBrowser, snapshot: nimkit.TextLayoutSnapshot
) {.slot.} =
  discard snapshot
  browser.revealPendingTarget()

func pageSections(page: MarkdownPage): seq[(int, YoggyTarget)] =
  ## List a page's headings down to `YoggySectionDepth`, with their levels.
  var seen: seq[string]
  for heading in page.markdown.markdownHeadings():
    let occurrence = seen.count(heading.text)
    seen.add heading.text
    if heading.level <= YoggySectionDepth:
      result.add (
        heading.level, YoggyTarget(text: heading.text, occurrence: occurrence)
      )

proc jumpToSection*(browser: YoggyBrowser, index: int): bool {.discardable.} =
  ## Scroll the page to entry `index` of its sections menu.
  if index notin 0 ..< browser.sections.len:
    return
  browser.pendingTarget = browser.sections[index]
  browser.readingTarget = browser.pendingTarget
  browser.revealPendingTarget()
  true

func sectionTitles*(browser: YoggyBrowser): seq[string] =
  ## Return the headings listed in the section box, top first.
  for target in browser.sections:
    result.add target.text

proc showSectionText(box: YoggySectionBox, text: string) =
  ## Show `text` in the box without recording it as an undoable choice.
  let manager = box.findUndoManager()
  if manager.isNil:
    box.stringValue = text
  else:
    manager.disableUndoRegistration()
    defer:
      manager.enableUndoRegistration()
    box.stringValue = text

proc filterSections(box: YoggySectionBox, filter: string) =
  ## Narrow the listed sections to those containing `filter` and show them.
  box.filter = filter
  box.optionFilterText = filter
  box.showSectionText(if filter.len > 0: filter else: YoggySectionPrompt)
  if box.numberOfItems() > 0:
    box.openPopup()
    box.highlightedIndex = 0
  else:
    box.closePopup()

protocol YoggySectionTyping of nimkit.ResponderEventProtocol:
  method keyDown(box: YoggySectionBox, event: nimkit.KeyEvent): bool =
    ## Printable keys and Backspace edit the filter; other keys navigate the list.
    let plain = event.modifiers - {nimkit.kmShift} == {}
    if plain and event.key == nimkit.keyBackspace and box.filter.len > 0:
      var runes = box.filter.toRunes()
      runes.setLen(runes.len - 1)
      box.filterSections($runes)
      return true
    if plain and event.key == nimkit.keyEscape and box.filter.len > 0:
      box.filterSections("")
      box.closePopup()
      return true
    if plain and event.text.len > 0 and event.text[0] >= ' ' and
        event.key notin {nimkit.keyEnter, nimkit.keyTab}:
      box.filterSections(box.filter & event.text)
      return true
    box.performNext(nimkit.keyDown, event).get(false)

protocol YoggySectionInput of nimkit.TextInputProtocol:
  method insertText(box: YoggySectionBox, text: string) =
    box.filterSections(box.filter & text)

proc sectionWasChosen(browser: YoggyBrowser, sender: nimkit.DynamicAgent) {.slot.} =
  discard sender
  let
    box = browser.page.sectionBox
    index =
      try:
        parseInt(box.selectedOptionIdentifier())
      except ValueError:
        -1
  if index < 0:
    return
  box.filter = ""
  box.optionFilterText = ""
  box.showSectionText(browser.sections[index].text)
  browser.jumpToSection(index)

proc newSectionBox(browser: YoggyBrowser): YoggySectionBox =
  result = YoggySectionBox(
    browser: browser.unsafeWeakRef(), options: nimkit.newComboBoxOptionList()
  )
  nimkit.initComboBoxFields(result)
  result.editable = false
  result.dataSource = result.options
  result.maxVisibleItems = YoggySectionRows
  result.controlScrollRows = int(YoggyControlScrollMultiplier)
  # Inline, the list stays in this window, so typed text reaches the box.
  result.popupPresentation = nimkit.ppInline
  discard nimkit.DynamicAgent(result).pushMethods(YoggySectionTyping.init())
  discard result.withProtocol(YoggySectionInput)
  result.accessibilityLabel = "Go to section"
  result.toolTip = "Choose a section, or type to search the page's sections"

proc reloadSections(browser: YoggyBrowser) =
  let box = browser.page.sectionBox
  box.closePopup()
  box.filter = ""
  box.optionFilterText = ""
  box.options.clear()
  browser.sections.setLen(0)
  for (level, target) in browser.currentPage.pageSections():
    box.options.add nimkit.initComboBoxOption(
      $browser.sections.len,
      repeat("\u2003", level - 1) & target.text,
      searchText = target.text,
    )
    browser.sections.add target
  box.reloadData()
  box.showSectionText(YoggySectionPrompt)
  box.enabled = browser.sections.len > 0

proc showLocation*(
    browser: YoggyBrowser, docSet: DocSet, location: DocLocation
): bool {.discardable.} =
  ## Display a page, scrolling to `location.fragment` once it renders.
  if docSet.isNil or not docSet.hasPage(location.page):
    return
  browser.busy = false
  if docSet != browser.currentSet or location.page != browser.current.page:
    browser.currentSet = docSet
    browser.currentPage = docSet.pageMarkdown(location.page)
    if docSet.format == dfHtml:
      # Native HTML keeps entries' descriptions indented under their
      # signatures, as the documentation's own pages show them.
      browser.viewer.markdownConfig = nimkit.initMarkdownParserConfig(syntax = dsHtml)
      browser.viewer.markdown = docSet.pageDocument(location.page)
    else:
      browser.viewer.markdownConfig = nimkit.initMarkdownParserConfig()
      browser.viewer.markdown = browser.currentPage.markdown
    browser.viewer.scrollView().contentOffset = nimkit.initPoint(0, 0)
    browser.reloadSections()
  browser.current = location
  browser.pendingTarget = browser.currentPage.anchorTarget(location.fragment)
  browser.readingTarget = browser.pendingTarget
  browser.setStatus(docSet.name & " › " & location.page)
  browser.revealPendingTarget()
  true

proc showMessage(browser: YoggyBrowser, markdown: string, busy = false) =
  ## Replace the page with a message, with a spinner while `busy`.
  browser.currentSet = nil
  browser.current = DocLocation()
  browser.currentPage = MarkdownPage(markdown: markdown)
  browser.pendingTarget = YoggyTarget()
  browser.readingTarget = YoggyTarget()
  browser.viewer.markdownConfig = nimkit.initMarkdownParserConfig()
  browser.viewer.markdown = markdown
  browser.viewer.scrollView().contentOffset = nimkit.initPoint(0, 0)
  browser.reloadSections()
  browser.busy = busy

proc showHome*(browser: YoggyBrowser): bool {.discardable.} =
  ## Show the selected language's overview page.
  let docSet = browser.selectedSet()
  if not docSet.isNil:
    result = browser.showLocation(docSet, DocLocation(page: docSet.homePage()))

proc showSelectedResult(browser: YoggyBrowser) =
  let index = browser.results.selectedRow()
  if index in 0 ..< browser.results.rows.len:
    let row = browser.results.rows[index]
    discard browser.showLocation(row.docSet, row.location)

proc openWebLink(href: string): bool =
  let application = nimkit.sharedApplication()
  application.workspace().openUrl(urls.initUrl(href)).succeeded

proc installDocSet*(browser: YoggyBrowser, slug: string): bool {.discardable.}

proc followLink*(browser: YoggyBrowser, href: string): bool =
  ## Open a link from the displayed page. Documentation links, including links
  ## to website pages the set installs such as Nim's tutorials, open in this
  ## window; other web links open in the system browser.
  let docSet = browser.currentSet
  if urls.initUrl(href).isHttpUrl():
    if not docSet.isNil:
      let
        source = docSource(docSet.slug)
        location = source.onlineLocation(href)
      if source.isOnlinePage(location.page):
        if docSet.hasPage(location.page):
          return browser.showLocation(docSet, location)
        # Sets installed before Yoggy added website pages download them again.
        if browser.installDocSet(docSet.slug):
          browser.installTarget = location
          return true
    return openWebLink(href)
  if docSet.isNil:
    return
  let location = browser.current.resolveDocLink(href)
  result = browser.showLocation(docSet, location)
  if not result and href.strip().split('#')[0].endsWith(".html"):
    # Website pages link to pages DevDocs leaves out, such as Nim's index.
    let web = docSource(docSet.slug).webUrl(location)
    if web.len > 0:
      result = openWebLink(web)

proc reloadResults(browser: YoggyBrowser) =
  ## List the selected language's pages, or its matches for the search text.
  let
    query = browser.searchField.stringValue()
    docSet = browser.selectedSet()
  var rows: seq[YoggyRow]
  if docSet.isNil:
    discard
  elif query.strip().len == 0:
    for entry in docSet.entries:
      if '#' notin entry.path:
        rows.add YoggyRow(
          docSet: docSet,
          title: entry.name,
          module: if entry.kind == entry.name: "" else: entry.kind,
          location: splitDocPath(entry.path),
        )
  else:
    for match in searchDocs([docSet], query):
      let entry = match.entryOf()
      rows.add YoggyRow(
        docSet: docSet,
        title: entry.signatureName(),
        module: entry.kind,
        location: splitDocPath(entry.path),
      )
  browser.results.rows = rows
  browser.results.reloadOutlineData()
  # Browsing keeps the open page; searching opens the best match.
  if rows.len > 0 and query.strip().len > 0:
    browser.results.selectedItemIdentifier = "0"
    browser.results.scrollItemToVisible(0)
  else:
    browser.results.selectedItemIdentifiers = @[]
  if browser.installing.len == 0:
    browser.setStatus(
      if docSet.isNil:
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

proc languageChoices(browser: YoggyBrowser): seq[DocSource] =
  ## Offer the known languages, then any other installed sets.
  for source in YoggyDocSources:
    result.add source
  for docSet in browser.library:
    if docSource(docSet.slug).repository.len == 0 and
        docSet.slug notin YoggyDocSources.mapIt(it.slug):
      result.add DocSource(slug: docSet.slug, name: docSet.name)

func languageTitle(browser: YoggyBrowser, source: DocSource): string =
  result = source.name
  for docSet in browser.library:
    if docSet.slug == source.slug and docSet.release.len > 0:
      result.add " " & docSet.release

proc selectLanguage*(browser: YoggyBrowser, slug: string)

proc newLanguageItem(
    browser: WeakRef[YoggyBrowser], title, slug: string
): nimkit.MenuItem =
  # A separate call gives each callback its own captured slug.
  let action = nimkit.actionSelector("yoggy.selectLanguage." & slug)
  result = nimkit.newMenuItem(title, action)
  result.target = nimkit.newActionTarget(action) do(sender: nimkit.DynamicAgent):
    discard sender
    if not browser.isNil:
      let owner = browser[].window()
      browser[].selectLanguage(slug)
      if owner of nimkit.Window:
        discard nimkit.Window(owner).makeFirstResponder(browser[].searchField)
  result.validates = false

proc reloadLanguageMenu(browser: YoggyBrowser) =
  let menu = browser.languageButton.menu()
  menu.clear()
  var name = browser.languageSlug
  for source in browser.languageChoices():
    let
      installed = browser.library.anyIt(it.slug == source.slug)
      title = browser.languageTitle(source)
      item = menu.add(
        newLanguageItem(
          browser.unsafeWeakRef(),
          if installed:
            title
          else:
            title & " (download)",
          source.slug,
        )
      )
    item.state = if source.slug == browser.languageSlug: nimkit.bsOn else: nimkit.bsOff
    if source.slug == browser.languageSlug:
      browser.languageButton.title = title
      name = source.name
  browser.searchField.placeholder = "Search " & name
  browser.searchField.accessibilityLabel = "Search " & name & " documentation"

proc selectLanguage*(browser: YoggyBrowser, slug: string) =
  ## Search another language's documentation and show its overview,
  ## downloading the documentation first when it is not installed.
  browser.languageSlug = slug
  browser.reloadLanguageMenu()
  browser.reloadResults()
  if browser.languageInstalled():
    if browser.searchField.stringValue().strip().len > 0:
      browser.showSelectedResult()
    else:
      browser.showHome()
  else:
    let name = docSource(slug).name
    browser.showMessage(
      "# Downloading " & name & " documentation\n\n" & "Yoggy is downloading the " & name &
        " documentation. It opens here when the download finishes.",
      busy = true,
    )
    if browser.installing.len == 0:
      browser.installDocSet(slug)

proc reloadLibrary*(browser: YoggyBrowser) =
  ## Reload the installed documentation sets from disk.
  browser.library = loadDocLibrary(browser.libraryDirectory)
  if browser.languageSlug.len == 0:
    browser.languageSlug = YoggyDefaultDocSet
    if not browser.languageInstalled() and browser.library.len > 0:
      browser.languageSlug = browser.library[0].slug
  browser.reloadLanguageMenu()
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
  let outcome = installDocSource(
    slug,
    worker.libraryDirectory,
    cancelled = proc(): bool {.gcsafe.} =
      control[].cancelled.load(moAcquire),
  )
  emit worker.installFinished(slug, outcome.error)

proc installFinished(browser: YoggyBrowser, slug, error: string) {.slot.} =
  browser.installing = ""
  defer:
    browser.installTarget = DocLocation()
  let name = docSource(slug).name
  if error.len > 0:
    browser.setStatus(error)
    if slug == browser.languageSlug:
      browser.showMessage(
        "# Could not download " & name & " documentation\n\n" & error & "\n\nChoose " &
          name & " from the language menu to try again."
      )
  else:
    browser.reloadLibrary()
    if slug == browser.languageSlug:
      browser.selectLanguage(slug)
      if browser.installTarget.page.len > 0:
        discard browser.showLocation(browser.selectedSet(), browser.installTarget)
    browser.setStatus("Installed " & name & " documentation")
  # Another language may have been chosen while this one downloaded.
  if not browser.languageInstalled() and browser.languageSlug != slug:
    browser.selectLanguage(browser.languageSlug)

proc installDocSet*(browser: YoggyBrowser, slug: string): bool {.discardable.} =
  ## Download a documentation set in the background, then search it.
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
  browser.setStatus("Downloading " & docSource(slug).name & " documentation…")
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

func themeTitle(fileName: string): string =
  ## Title a theme file for the menu: `gitHub-dark.toml` becomes `GitHub Dark`.
  for word in fileName.changeFileExt("").split('-'):
    if result.len > 0:
      result.add ' '
    result.add word.capitalizeAscii()

proc themeFiles(browser: YoggyBrowser): seq[string] =
  if browser.themeDirectory.len == 0:
    return
  for kind, path in walkDir(browser.themeDirectory):
    if kind in {pcFile, pcLinkToFile} and path.endsWith(".toml"):
      result.add path.extractFilename()
  result.sort()

proc reloadThemeMenu(browser: YoggyBrowser)

proc usesDarkReaderTheme*(browser: YoggyBrowser): bool =
  ## Return whether the page currently shows a dark reader theme.
  let background = browser.viewer.markdownStyle().backgroundColor
  if background.a <= 0.0'f32:
    return browser.usesDarkAppearance()
  0.2126'f32 * background.r + 0.7152'f32 * background.g + 0.0722'f32 * background.b <
    0.5'f32

proc showColorMode(browser: YoggyBrowser) =
  let button = browser.page.colorModeButton
  if browser.usesDarkReaderTheme():
    button.icon = sunIcon()
    button.accessibilityLabel = "Switch to a light reader theme"
  else:
    button.icon = moonIcon()
    button.accessibilityLabel = "Switch to a dark reader theme"
  button.toolTip = button.accessibilityLabel()

proc applyReaderTheme*(browser: YoggyBrowser) =
  ## Color pages with the chosen reader theme, or with a GitHub theme that
  ## matches the window's appearance when none is chosen.
  if browser.themeDirectory.len == 0:
    try:
      browser.themeDirectory =
        nimkit.installBundledContentThemes(assetCacheDirectory("yoggy") / "themes")
    except CatchableError:
      return
    browser.reloadThemeMenu()
  let name =
    if browser.themeName.len > 0:
      browser.themeName
    elif browser.usesDarkAppearance():
      "gitHub-dark.toml"
    else:
      "gitHub-light.toml"
  try:
    browser.viewer.contentTheme = nimkit.loadContentTheme(browser.themeDirectory / name)
  except CatchableError:
    discard
  browser.showColorMode()

func readerTheme*(browser: YoggyBrowser): string =
  ## Return the chosen theme file, or an empty string when following the appearance.
  browser.themeName

proc `readerTheme=`*(browser: YoggyBrowser, fileName: string) =
  ## Choose a bundled theme file, such as `dracula.toml`; empty follows the appearance.
  browser.themeName = fileName
  browser.applyReaderTheme()
  browser.reloadThemeMenu()

proc toggleColorMode*(browser: YoggyBrowser) =
  ## Switch between light and dark reader themes. A theme with a `-dark` or
  ## `-light` counterpart switches to it; any other theme switches to GitHub's.
  let
    dark = browser.usesDarkReaderTheme()
    (current, wanted) = (if dark: ("-dark", "-light") else: ("-light", "-dark"))
    name = browser.themeName.changeFileExt("")
  if name.endsWith(current):
    let counterpart = name[0 ..< name.len - current.len] & wanted & ".toml"
    if fileExists(browser.themeDirectory / counterpart):
      browser.readerTheme = counterpart
      return
  browser.readerTheme = "gitHub" & wanted & ".toml"

proc newThemeItem(
    browser: WeakRef[YoggyBrowser], title, fileName: string
): nimkit.MenuItem =
  # A separate call gives each callback its own captured file name.
  let action = nimkit.actionSelector("yoggy.theme." & fileName)
  result = nimkit.newMenuItem(title, action)
  result.target = nimkit.newActionTarget(action) do(sender: nimkit.DynamicAgent):
    discard sender
    if not browser.isNil:
      browser[].readerTheme = fileName

proc reloadThemeMenu(browser: YoggyBrowser) =
  let
    button = browser.page.themeButton
    menu = button.menu()
  menu.clear()
  var choices = @[("Automatic", "")]
  for fileName in browser.themeFiles():
    choices.add (fileName.themeTitle(), fileName)
  for (title, fileName) in choices:
    let item = menu.add(newThemeItem(browser.unsafeWeakRef(), title, fileName))
    item.validates = false
    item.state = if fileName == browser.themeName: nimkit.bsOn else: nimkit.bsOff
    if fileName == browser.themeName:
      button.title = title

func textScale*(browser: YoggyBrowser): float32 =
  ## Return the page's text size relative to the default.
  YoggyTextScales[browser.textScaleIndex]

proc changeTextSize*(browser: YoggyBrowser, steps: int): bool {.discardable.} =
  ## Make the page's text `steps` sizes larger, or smaller when negative.
  let index = clamp(browser.textScaleIndex + steps, 0, YoggyTextScales.high)
  if index == browser.textScaleIndex:
    return
  browser.textScaleIndex = index
  let scale = browser.textScale()
  var style = browser.viewer.markdownStyle()
  style.bodyFontSize = browser.baseBodyFontSize * scale
  for level, size in browser.baseHeadingFontSizes:
    style.headingFontSizes[level] = size * scale
  browser.viewer.markdownStyle = style
  browser.page.smallerButton.enabled = index > 0
  browser.page.largerButton.enabled = index < YoggyTextScales.high
  # Keep the reader's place: the symbol or section last opened stays in view.
  browser.pendingTarget = browser.readingTarget
  browser.revealPendingTarget()
  true

# Construction

protocol YoggySidebarLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(sidebar: YoggySidebar) =
    let
      bounds = sidebar.bounds()
      width = bounds.size.width
      controlWidth = max(width - 2 * YoggyControlInset, 0)
      searchTop = YoggyControlInset + YoggyControlHeight + YoggyControlSpacing
      resultsTop = searchTop + YoggyControlHeight + YoggyControlSpacing
    sidebar.languageButton.setFrameFromLayout(
      nimkit.rect(
        YoggyControlInset, YoggyControlInset, controlWidth, YoggyControlHeight
      )
    )
    sidebar.searchField.setFrameFromLayout(
      nimkit.rect(YoggyControlInset, searchTop, controlWidth, YoggyControlHeight)
    )
    sidebar.results.setFrameFromLayout(
      nimkit.rect(
        0,
        resultsTop,
        width,
        max(bounds.size.height - resultsTop - YoggyStatusHeight, 0),
      )
    )
    sidebar.statusLabel.setFrameFromLayout(
      nimkit.rect(
        YoggyControlInset,
        max(bounds.size.height - YoggyStatusHeight, 0),
        controlWidth,
        YoggyStatusHeight,
      )
    )

protocol YoggyPageLayout of nimkit.ViewLayoutProtocol:
  method layoutSubviews(page: YoggyPage) =
    let
      bounds = page.bounds()
      width = bounds.size.width
      top = YoggyControlInset
      largerX = width - YoggyControlInset - YoggySizeButtonWidth
      smallerX = largerX - 4 - YoggySizeButtonWidth
      colorModeX = smallerX - YoggyControlSpacing - YoggySizeButtonWidth
      themeX = colorModeX - 4 - YoggyThemeButtonWidth
      sectionsWidth = clamp(
        themeX - YoggyControlSpacing - YoggyControlInset, 0, YoggySectionsMaxWidth
      )
      viewerHeight = max(bounds.size.height - YoggyToolbarHeight, 0)
    page.sectionBox.setFrameFromLayout(
      nimkit.rect(YoggyControlInset, top, sectionsWidth, YoggyControlHeight)
    )
    page.themeButton.setFrameFromLayout(
      nimkit.rect(max(themeX, 0), top, YoggyThemeButtonWidth, YoggyControlHeight)
    )
    page.colorModeButton.setFrameFromLayout(
      nimkit.rect(max(colorModeX, 0), top, YoggySizeButtonWidth, YoggyControlHeight)
    )
    page.smallerButton.setFrameFromLayout(
      nimkit.rect(max(smallerX, 0), top, YoggySizeButtonWidth, YoggyControlHeight)
    )
    page.largerButton.setFrameFromLayout(
      nimkit.rect(max(largerX, 0), top, YoggySizeButtonWidth, YoggyControlHeight)
    )
    page.viewer.setFrameFromLayout(
      nimkit.rect(0, YoggyToolbarHeight, width, viewerHeight)
    )
    page.spinner.setFrameFromLayout(
      nimkit.rect(
        (width - YoggySpinnerSize) / 2,
        YoggyToolbarHeight + (viewerHeight - YoggySpinnerSize) / 2,
        YoggySpinnerSize,
        YoggySpinnerSize,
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

proc newTextSizeButton(
    browser: WeakRef[YoggyBrowser], title, label: string, steps: int
): nimkit.Button =
  result = nimkit.newButton(title)
  result.addStyleClass(nimkit.ToolbarButtonStyleClass)
  result.accessibilityLabel = label
  result.toolTip = label
  result.action = nimkit.actionSelector("yoggy.textSize." & $steps)
  result.target = nimkit.newActionTarget(result.action) do(sender: nimkit.DynamicAgent):
    discard sender
    if not browser.isNil:
      browser[].changeTextSize(steps)

proc newColorModeButton(browser: WeakRef[YoggyBrowser]): nimkit.Button =
  result = nimkit.newButton("")
  result.addStyleClass(nimkit.ToolbarButtonStyleClass)
  result.action = nimkit.actionSelector("yoggy.toggleColorMode")
  result.target = nimkit.newActionTarget(result.action) do(sender: nimkit.DynamicAgent):
    discard sender
    if not browser.isNil:
      browser[].toggleColorMode()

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
  result.results.outlineColumn().title = "Name"
  result.results.outlineColumn().sizingPolicy = nimkit.tcspFlexible
  result.results.addColumn(
    nimkit.newTableColumn(
      YoggyModuleColumn,
      "Module",
      width = 96.0,
      minWidth = 60.0,
      sizingPolicy = nimkit.tcspFlexible,
    )
  )
  result.results.columnSizing = nimkit.tvcsFill
  result.results.rowHeight = 24.0'f32
  result.results.usesAlternatingRowBackgrounds = false
  result.results.showsRowSeparators = false
  result.results.selectionMode = nimkit.tsmSingle
  result.results.accessibilityLabel = "Search results"
  result.results.scrollView().controlScrollMultiplier = YoggyControlScrollMultiplier
  result.statusLabel = nimkit.newStatusLabel("")
  result.languageButton = nimkit.newPopupMenuButton("", nimkit.newMenu("Language"))
  result.languageButton.accessibilityLabel = "Documentation language"
  result.languageButton.toolTip = "Documentation language"
  result.languageButton.controlScrollRows = int(YoggyControlScrollMultiplier)

  result.sidebar = YoggySidebar(
    languageButton: result.languageButton,
    searchField: result.searchField,
    results: result.results,
    statusLabel: result.statusLabel,
  )
  result.sidebar.initViewFields()
  discard result.sidebar.withProtocol(YoggySidebarLayout)
  for child in [
    nimkit.View(result.languageButton), result.searchField, result.results,
    result.statusLabel,
  ]:
    result.sidebar.addSubview(child)

  result.viewer = nimkit.newMarkdownView()
  result.viewer.scrollView().controlScrollMultiplier = YoggyControlScrollMultiplier
  result.linkHandler = YoggyLinkHandler(browser: result.unsafeWeakRef())
  nimkit.initResponder(result.linkHandler)
  discard result.linkHandler.withProtocol(YoggyLinkDelegate)
  result.viewer.textView().delegate = result.linkHandler

  result.splitView = nimkit.newSplitView(nimkit.laHorizontal)
  result.splitView.addPane(result.sidebar, minSize = 180.0'f32, maxSize = 520.0'f32)
  let spinner = nimkit.newProgressIndicator()
  spinner.indeterminate = true
  spinner.progressIndicatorStyle = nimkit.pisSpinning
  spinner.accessibilityLabel = "Downloading documentation"
  spinner.hidden = true
  result.page = YoggyPage(
    sectionBox: result.newSectionBox(),
    themeButton: nimkit.newPopupMenuButton("Automatic", nimkit.newMenu("Theme")),
    colorModeButton: newColorModeButton(result.unsafeWeakRef()),
    smallerButton:
      newTextSizeButton(result.unsafeWeakRef(), "A−", "Smaller text", steps = -1),
    largerButton:
      newTextSizeButton(result.unsafeWeakRef(), "A+", "Larger text", steps = 1),
    viewer: result.viewer,
    spinner: spinner,
  )
  result.page.initViewFields()
  discard result.page.withProtocol(YoggyPageLayout)
  result.page.sectionBox.enabled = false
  result.page.themeButton.accessibilityLabel = "Reader theme"
  result.page.themeButton.toolTip = "Reader theme"
  result.page.themeButton.controlScrollRows = int(YoggyControlScrollMultiplier)
  result.showColorMode()
  for child in [
    nimkit.View(result.page.sectionBox), result.page.themeButton,
    result.page.colorModeButton, result.page.smallerButton, result.page.largerButton,
    result.viewer, spinner,
  ]:
    result.page.addSubview(child)
  result.textScaleIndex = YoggyDefaultTextScale
  result.baseBodyFontSize = result.viewer.markdownStyle().bodyFontSize
  result.baseHeadingFontSizes = result.viewer.markdownStyle().headingFontSizes
  result.splitView.addPane(result.page, minSize = 320.0'f32)
  result.addSubview(result.splitView)

  result.searchField.connect(nimkit.textDidChange, result, searchTextDidChange)
  result.results.connect(nimkit.selectionDidChange, result, resultSelectionDidChange)
  result.page.sectionBox.connect(nimkit.selectionDidChange, result, sectionWasChosen)
  result.viewer.connect(nimkit.markdownDidFinishParsing, result, viewerDidFinishParsing)
  result.viewer.textView().layoutManager().connect(
    nimkit.layoutDidComplete, result, viewerLayoutDidComplete
  )
  result.reloadLibrary()
  result.showHome()
