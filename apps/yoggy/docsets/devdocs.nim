## DevDocs documentation sets: installation, loading, lookup and search.
##
## DevDocs publishes each documentation set as two JSON files: `index.json`
## lists the searchable entries and their modules (`types`), and `db.json`
## maps each page path to cleaned HTML. Yoggy keeps one directory per set,
## named by its DevDocs slug, with a `meta.json` recording its title, release
## and page format. Sets built from Markdown guides use the same layout, with
## Markdown pages in `db.json` instead of HTML.

import std/[algorithm, json, os, strutils, tables, uri]

import merenda/services/[backgroundprocesses, downloads, fuzzymatch]
import merenda/nimkit/text/htmlmarkdown
import ./markdowndocs

const
  DevDocsDocumentsUrl* = "https://documents.devdocs.io"
  DevDocsCatalogUrl* = "https://devdocs.io/docs.json"
  YoggyUserAgent = "Yoggy"
  DocDownloadTimeoutSeconds = 180
  DocDownloadLimitBytes = 512 * 1024 * 1024
  DefaultDocSearchLimit* = 200
  GitHubApiUrl* = "https://api.github.com"
  GitHubRawUrl* = "https://raw.githubusercontent.com"

type
  DocFormat* = enum
    dfHtml ## DevDocs' cleaned HTML.
    dfMarkdown ## Markdown guides.

  DocOnlinePage* = object
    ## A page DevDocs leaves out, downloaded from the set's website instead.
    page*: string ## Page name, and the website's `<page>.html`.
    title*: string ## Index entry title.

  DocSource* = object
    ## Where a documentation set comes from: DevDocs when `repository` is empty,
    ## otherwise the Markdown guides in `directory` of a GitHub repository.
    slug*: string
    name*: string
    repository*: string
    branch*: string
    directory*: string
    onlineUrl*: string
      ## The set's website, ending in `/`. Its pages are `<onlineUrl><page>.html`.
    onlinePages*: seq[DocOnlinePage] ## Website pages installed beside DevDocs'.

  DocEntry* = object ## One searchable symbol or section in a documentation set.
    name*: string
    path*: string ## Page path, optionally followed by `#fragment`.
    kind*: string ## DevDocs entry type; for Nim this is the module.

  DocModule* = object ## A DevDocs entry type, such as a Nim module.
    name*: string
    slug*: string
    count*: int

  DocSet* = ref object ## An installed documentation set.
    slug*: string
    name*: string
    release*: string
    directory*: string
    format*: DocFormat
    entries*: seq[DocEntry]
    modules*: seq[DocModule]
    pages: Table[string, string]
    pagesLoaded: bool

  DocLocation* = object ## A page within a documentation set and an optional anchor.
    page*: string
    fragment*: string

  DocMatch* = object ## A search result: entry `entry` of `docSet`, ranked by `score`.
    docSet*: DocSet
    entry*: int
    score*: int

  DocInstallResult* = object
    docSet*: DocSet
    error*: string

const
  DocOnlinePagesType* = "Tutorials" ## Index type of a set's website pages.
  YoggyDocSources* = [
    DocSource(
      slug: "nim",
      name: "Nim",
      onlineUrl: "https://nim-lang.org/docs/",
      onlinePages: @[
        DocOnlinePage(page: "tut1", title: "Tutorial (part I)"),
        DocOnlinePage(page: "tut2", title: "Tutorial (part II)"),
        DocOnlinePage(page: "tut3", title: "Tutorial (part III)"),
        DocOnlinePage(page: "tools", title: "Tools documentation"),
      ],
    ),
    DocSource(
      slug: "nimony",
      name: "Nimony",
      repository: "nim-lang/nimony",
      branch: "master",
      directory: "doc",
    ),
  ] ## The languages Yoggy offers before anything is installed.

func docSource*(slug: string): DocSource =
  ## Return the known source for `slug`, or a DevDocs source named by its slug.
  for source in YoggyDocSources:
    if source.slug == slug:
      return source
  DocSource(slug: slug, name: slug)

func defaultYoggyLibraryDirectory*(): string =
  ## Return where Yoggy installs documentation sets.
  getDataDir() / "yoggy" / "docsets"

func isDocSlug*(slug: string): bool =
  ## Return whether `slug` names a DevDocs set safely, such as `nim` or `python~3.12`.
  if slug.len == 0 or slug.len > 64 or slug[0] notin {'a' .. 'z', '0' .. '9'}:
    return
  for character in slug:
    if character notin {'a' .. 'z', '0' .. '9', '_', '-', '.', '~'}:
      return
  true

func splitDocPath*(path: string): DocLocation =
  ## Split an entry path such as `hashes#%21%24%2CHash` into its page and anchor.
  let hashIndex = path.find('#')
  if hashIndex < 0:
    result.page = path
  else:
    result.page = path[0 ..< hashIndex]
    result.fragment = decodeUrl(path[hashIndex + 1 .. ^1], decodePlus = false)

func baseName*(entry: DocEntry): string =
  ## Return an entry's name without the module DevDocs appends, as in `hash (hashes)`.
  let suffix = entry.name.rfind(" (")
  if suffix > 0 and entry.name.endsWith(')'):
    entry.name[0 ..< suffix]
  else:
    entry.name

func signatureName*(entry: DocEntry): string =
  ## Return an entry's name with overload parameters and without its module, as
  ## in `hash(string, int, int)`. DevDocs names all overloads `hash (hashes)`.
  let
    base = entry.baseName()
    fragment = splitDocPath(entry.path).fragment
    comma = fragment.find(',')
  if comma < 0:
    base
  else:
    base & "(" & fragment[comma + 1 .. ^1].replace(",", ", ") & ")"

func displayName*(entry: DocEntry): string =
  ## Return a result title that tells overloads apart, as in
  ## `hash(string, int, int) (hashes)`.
  entry.signatureName() & entry.name[entry.baseName().len .. ^1]

proc parseDocIndex(docSet: DocSet, source: string) =
  let root = parseJson(source)
  for item in root{"entries"}.getElems():
    docSet.entries.add DocEntry(
      name: item{"name"}.getStr(),
      path: item{"path"}.getStr(),
      kind: item{"type"}.getStr(),
    )
  for item in root{"types"}.getElems():
    docSet.modules.add DocModule(
      name: item{"name"}.getStr(),
      slug: item{"slug"}.getStr(),
      count: item{"count"}.getInt(),
    )

proc loadDocSet*(directory: string): DocSet =
  ## Load an installed set's index, deferring its pages until first use.
  ## Returns nil when `directory` holds no readable DevDocs index.
  let indexPath = directory / "index.json"
  if not fileExists(indexPath):
    return
  result = DocSet(slug: directory.lastPathPart(), directory: directory)
  try:
    result.parseDocIndex(readFile(indexPath))
  except CatchableError:
    return nil
  result.name = docSource(result.slug).name
  try:
    let meta = parseJson(readFile(directory / "meta.json"))
    result.name = meta{"name"}.getStr(result.name)
    result.release = meta{"release"}.getStr()
    if meta{"format"}.getStr() == "markdown":
      result.format = dfMarkdown
  except CatchableError:
    discard

proc loadDocLibrary*(libraryDirectory = defaultYoggyLibraryDirectory()): seq[DocSet] =
  ## Load every installed documentation set, ordered by name.
  if not dirExists(libraryDirectory):
    return
  for kind, path in walkDir(libraryDirectory):
    if kind in {pcDir, pcLinkToDir}:
      let docSet = loadDocSet(path)
      if not docSet.isNil:
        result.add docSet
  result.sort(
    proc(a, b: DocSet): int =
      cmp(a.name.toLowerAscii(), b.name.toLowerAscii())
  )

proc loadPages(docSet: DocSet) =
  if docSet.pagesLoaded:
    return
  docSet.pagesLoaded = true
  try:
    let root = parseJson(readFile(docSet.directory / "db.json"))
    for path, html in root.pairs:
      docSet.pages[path] = html.getStr()
  except CatchableError:
    discard

proc pageHtml*(docSet: DocSet, page: string): string =
  ## Return a page's HTML, or an empty string when the set has no such page.
  if docSet.isNil:
    return
  docSet.loadPages()
  result = docSet.pages.getOrDefault(page)

proc hasPage*(docSet: DocSet, page: string): bool =
  if not docSet.isNil:
    docSet.loadPages()
    result = page in docSet.pages

func isOnlinePage*(source: DocSource, page: string): bool
func webUrl*(source: DocSource, location: DocLocation): string
func withOnlineLinks*(html, pageUrl: string): string

proc pageDocument*(docSet: DocSet, page: string): string =
  ## Return an HTML set's page as the viewer shows it: each API entry links to
  ## the website, and unlabeled code listings, such as those in Nim's
  ## tutorials, are code in the set's language.
  if docSet.isNil or docSet.format != dfHtml:
    return
  result = docSet.pageHtml(page)
  let source = docSource(docSet.slug)
  if source.onlineUrl.len > 0 and not source.isOnlinePage(page):
    result = result.withOnlineLinks(source.webUrl(DocLocation(page: page)))
  result = result.replace(
    "<pre class=\"listing\">",
    "<pre class=\"listing\" data-language=\"" & docSet.slug & "\">",
  )

proc pageMarkdown*(docSet: DocSet, page: string): MarkdownPage =
  ## Return a page as Markdown, with its anchors. HTML sets convert their
  ## `pageDocument`, which keeps the anchors and headings the viewer shows.
  if docSet.isNil:
    return
  case docSet.format
  of dfHtml:
    htmlToMarkdown(docSet.pageDocument(page), codeLanguage = docSet.slug)
  of dfMarkdown:
    markdownDocPage(docSet.pageHtml(page))

proc homePage*(docSet: DocSet): string =
  ## Return the page a set opens at: its `index` overview when it has one,
  ## otherwise its first page.
  if docSet.isNil:
    return
  if docSet.hasPage(MarkdownIndexPage):
    return MarkdownIndexPage
  for entry in docSet.entries:
    let page = splitDocPath(entry.path).page
    if docSet.hasPage(page):
      return page

func resolveDocLink*(current: DocLocation, href: string): DocLocation =
  ## Resolve a link inside a page relative to the page it appears on.
  ## DevDocs links are relative to the set's root: `tables#hash`, or `#anchor`.
  if href.startsWith('#'):
    result.page = current.page
    result.fragment = decodeUrl(href[1 .. ^1], decodePlus = false)
    return
  var path = href.strip()
  while path.startsWith("./") or path.startsWith("../"):
    path = path[path.find('/') + 1 .. ^1]
  result = splitDocPath(path)
  result.page = decodeUrl(result.page, decodePlus = false)
  # Markdown guides link to each other by file name, as in `language.md#types`,
  # and website pages as `tut1.html#procedures`.
  for suffix in [".md", ".html"]:
    if result.page.endsWith(suffix):
      result.page.setLen(result.page.len - suffix.len)

func isOnlinePage*(source: DocSource, page: string): bool =
  ## Return whether `page` is one of the website pages installed with `source`.
  for item in source.onlinePages:
    if item.page == page:
      return true

func onlineLocation*(source: DocSource, href: string): DocLocation =
  ## Return the page and anchor a link to `source`'s website names, or an empty
  ## location when `href` points elsewhere.
  if source.onlineUrl.len > 0 and href.startsWith(source.onlineUrl):
    result = DocLocation().resolveDocLink(href[source.onlineUrl.len .. ^1])

func webUrl*(source: DocSource, location: DocLocation): string =
  ## Return the address of `location` on `source`'s website, or an empty string
  ## when the set has no website.
  if source.onlineUrl.len == 0 or location.page.len == 0:
    return
  result = source.onlineUrl & location.page & ".html"
  if location.fragment.len > 0:
    result.add '#' & encodeUrl(location.fragment, usePlus = false)

func onlineDocContent*(html: string): string =
  ## Keep a website page's title and article, without its navigation and footer.
  ## Heading self-links become plain text that keeps their anchors.
  let titleStart = html.find("<h1 class=\"title\"")
  if titleStart >= 0:
    let titleEnd = html.find("</h1>", titleStart)
    if titleEnd >= 0:
      result.add html[titleStart ..< titleEnd + "</h1>".len]
  var article = html
  let content = html.find("id=\"content\"")
  if content >= 0:
    let start = html.find('>', content) + 1
    var finish = html.find("<div class=\"twelve-columns footer\">", start)
    if finish < 0:
      finish = html.len
    article = html[start ..< finish]
  result.add article.multiReplace(
    ("<a class=\"toc-backref\"", "<span class=\"toc-backref\""),
    ("</a></h", "</span></h"),
  )

func decodedAttribute(value: string): string =
  value.multiReplace(
    ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")
  )

func entryId(html: string, term: int): string =
  ## Return the id of the `div` that directly wraps the `dt` at `term`.
  const opening = "<div id=\""
  let start = html.rfind(opening, last = term)
  if start < 0:
    return
  let
    idStart = start + opening.len
    idEnd = html.find('"', idStart)
  if idEnd < 0 or idEnd > term:
    return
  let tagEnd = html.find('>', idEnd)
  if tagEnd < 0 or tagEnd > term or html[tagEnd + 1 ..< term].strip().len > 0:
    return
  html[idStart ..< idEnd].decodedAttribute()

func matchingDefinitionEnd(html: string, start: int): int =
  ## Return where the `dd` opened at `start` closes, counting nested ones.
  var
    depth = 0
    cursor = start
  while true:
    let
      opening = html.find("<dd", cursor)
      closing = html.find("</dd>", cursor)
    if closing < 0:
      return -1
    if opening >= 0 and opening < closing and opening + 3 < html.len and
        html[opening + 3] in {'>', ' '}:
      inc depth
      cursor = opening + 3
    else:
      dec depth
      if depth == 0:
        return closing
      cursor = closing + "</dd>".len

func withOnlineLinks*(html, pageUrl: string): string =
  ## Add an `Online` link after each API entry's description, to the same
  ## entry on the website page at `pageUrl`.
  var position = 0
  while position < html.len:
    let term = html.find("<dt>", position)
    if term < 0:
      break
    let termEnd = html.find("</dt>", term)
    if termEnd < 0:
      break
    let
      id = html.entryId(term)
      afterTerm = termEnd + "</dt>".len
    result.add html[position ..< afterTerm]
    position = afterTerm
    if id.len == 0:
      continue
    let link =
      "<p><em><a href=\"" & pageUrl & "#" & encodeUrl(id, usePlus = false) &
      "\">Online</a></em></p>"
    var next = afterTerm
    while next < html.len and html[next] in Whitespace:
      inc next
    let definitionEnd =
      (if html.continuesWith("<dd>", next): html.matchingDefinitionEnd(next)
      else: -1)
    if definitionEnd >= 0:
      result.add html[position ..< definitionEnd] & link
      position = definitionEnd
    else:
      result.add "<dd>" & link & "</dd>"
  if position < html.len:
    result.add html[position .. ^1]

func entryScore(entry: DocEntry, query: string): int =
  let target = entry.baseName()
  var symbolQuery = query
  # `module.symbol` narrows a search to one module, as in `tables.hash`.
  let dot = query.rfind('.')
  if dot > 0 and dot < query.high:
    if fuzzyMatchScore(entry.kind, query[0 ..< dot]) == low(int):
      return low(int)
    symbolQuery = query[dot + 1 .. ^1]
  result = fuzzyMatchScore(target, symbolQuery, DefaultFuzzyWordBoundaries + {' '})
  if result == low(int):
    return
  let
    lowerName = target.toLowerAscii()
    lowerQuery = symbolQuery.toLowerAscii()
  if lowerName == lowerQuery:
    result += 200
  elif lowerName.startsWith(lowerQuery):
    result += 60
  # Prefer the module named like the query: `hash` in hashes over deques.
  if entry.kind.toLowerAscii().startsWith(lowerQuery):
    result += 20

proc searchDocs*(
    sets: openArray[DocSet], query: string, limit = DefaultDocSearchLimit
): seq[DocMatch] =
  ## Rank entries across `sets` by fuzzy match against `query`, best first.
  ## Ties keep the sets' entry order. An empty query returns no matches.
  let trimmed = query.strip()
  if trimmed.len == 0:
    return
  for docSet in sets:
    for index, entry in docSet.entries:
      let score = entry.entryScore(trimmed)
      if score != low(int):
        result.add DocMatch(docSet: docSet, entry: index, score: score)
  result.sort(
    proc(a, b: DocMatch): int =
      cmp(b.score, a.score)
  )
  if result.len > limit:
    result.setLen(limit)

func entryOf*(match: DocMatch): DocEntry =
  match.docSet.entries[match.entry]

proc catalogEntry(catalog, slug: string): JsonNode =
  try:
    for item in parseJson(catalog).getElems():
      if item{"slug"}.getStr() == slug:
        return item
  except CatchableError:
    discard

proc download(
    url: string, cancelled: proc(): bool {.closure, gcsafe.}
): BackgroundCommandResult =
  downloadUrl(
    url,
    YoggyUserAgent,
    timeoutSeconds = DocDownloadTimeoutSeconds,
    maxOutputBytes = DocDownloadLimitBytes,
    cancelled = cancelled,
  )

proc writeDocSet(
    libraryDirectory, slug, index, pages: string, meta: JsonNode
): DocInstallResult =
  ## Replace set `slug` with the given files, staging them beside it first.
  let
    directory = libraryDirectory / slug
    staging = libraryDirectory / ("." & slug & ".installing")
  try:
    removeDir(staging)
    createDir(staging)
    writeFile(staging / "index.json", index)
    writeFile(staging / "db.json", pages)
    writeFile(staging / "meta.json", meta.pretty())
    removeDir(directory)
    moveDir(staging, directory)
  except CatchableError as error:
    result.error = "could not install " & slug & ": " & error.msg
    return
  result.docSet = loadDocSet(directory)
  if result.docSet.isNil:
    result.error = "installed " & slug & " but could not read its index"

proc addOnlinePages(
    index, pages: var string,
    source: DocSource,
    onlineUrl: string,
    cancelled: proc(): bool {.closure, gcsafe.},
) =
  ## Add the website pages DevDocs leaves out, such as Nim's tutorials, and
  ## list them under `DocOnlinePagesType`. A page that fails to download is
  ## skipped, since the rest of the set is still useful.
  var
    indexRoot = parseJson(index)
    pagesRoot = parseJson(pages)
    added = 0
  for item in source.onlinePages:
    if pagesRoot.hasKey(item.page):
      continue
    let response = download(onlineUrl & item.page & ".html", cancelled)
    if response.exitCode != 0 or response.output.len == 0:
      continue
    pagesRoot[item.page] = %onlineDocContent(response.output)
    indexRoot["entries"].add %*{
      "name": item.title, "path": item.page, "type": DocOnlinePagesType
    }
    inc added
  if added > 0:
    indexRoot["types"].add %*{
      "name": DocOnlinePagesType,
      "slug": DocOnlinePagesType.toLowerAscii(),
      "count": added,
    }
    index = $indexRoot
    pages = $pagesRoot

proc installDevDocs*(
    slug: string,
    libraryDirectory = defaultYoggyLibraryDirectory(),
    documentsUrl = DevDocsDocumentsUrl,
    catalogUrl = DevDocsCatalogUrl,
    onlineUrl = docSource(slug).onlineUrl,
    cancelled: proc(): bool {.closure, gcsafe.} = nil,
): DocInstallResult =
  ## Download DevDocs set `slug` and replace any installed copy, adding the
  ## website pages its source lists from `onlineUrl`.
  ## Blocks while downloading; call it from a background worker in a GUI.
  if not slug.isDocSlug():
    result.error = "invalid documentation set name: " & slug
    return
  var files: array[2, string]
  for index, name in ["index.json", "db.json"]:
    let response = download(documentsUrl & "/" & slug & "/" & name, cancelled)
    if response.exitCode != 0:
      result.error = "could not download " & slug & "/" & name & " from DevDocs"
      return
    try:
      discard parseJson(response.output)
    except CatchableError:
      result.error = "DevDocs returned invalid JSON for " & slug & "/" & name
      return
    files[index] = response.output
  if onlineUrl.len > 0:
    files[0].addOnlinePages(files[1], docSource(slug), onlineUrl, cancelled)

  var meta =
    %*{"slug": slug, "name": docSource(slug).name, "release": "", "source": "devdocs"}
  if catalogUrl.len > 0:
    let catalog = download(catalogUrl, cancelled)
    if catalog.exitCode == 0:
      let item = catalog.output.catalogEntry(slug)
      if not item.isNil:
        meta["name"] = %item{"name"}.getStr(slug)
        meta["release"] = %item{"release"}.getStr()
  writeDocSet(libraryDirectory, slug, files[0], files[1], meta)

func gitHubListingUrl*(source: DocSource): string =
  ## Return the GitHub API URL listing a source's guide directory.
  GitHubApiUrl & "/repos/" & source.repository & "/contents/" & source.directory &
    "?ref=" & source.branch

func gitHubRawUrl*(source: DocSource): string =
  ## Return the URL that a guide's file name is appended to for download.
  GitHubRawUrl & "/" & source.repository & "/" & source.branch & "/" & source.directory

proc installMarkdownDocs*(
    source: DocSource,
    libraryDirectory = defaultYoggyLibraryDirectory(),
    listingUrl = source.gitHubListingUrl(),
    rawUrl = source.gitHubRawUrl(),
    cancelled: proc(): bool {.closure, gcsafe.} = nil,
): DocInstallResult =
  ## Download the Markdown guides a GitHub directory listing names and install
  ## them as set `source.slug`. Subdirectories are skipped.
  ## Blocks while downloading; call it from a background worker in a GUI.
  if not source.slug.isDocSlug():
    result.error = "invalid documentation set name: " & source.slug
    return
  let listing = download(listingUrl, cancelled)
  if listing.exitCode != 0:
    result.error = "could not list " & source.name & " documentation"
    return
  var names: seq[string]
  try:
    for item in parseJson(listing.output).getElems():
      let name = item{"name"}.getStr()
      if item{"type"}.getStr() == "file" and name.endsWith(".md") and '/' notin name and
          not name.startsWith('.'):
        names.add name
  except CatchableError:
    result.error = "invalid " & source.name & " documentation listing"
    return
  if names.len == 0:
    result.error = "no " & source.name & " documentation found"
    return
  var guides: seq[(string, string)]
  for name in names:
    let response = download(rawUrl & "/" & name, cancelled)
    if response.exitCode != 0:
      result.error = "could not download " & source.name & " guide " & name
      return
    guides.add (name[0 ..< name.len - ".md".len], response.output)
  let
    (index, pages) = markdownDocIndex(guides, source.name & " Documentation")
    meta = %*{
      "slug": source.slug,
      "name": source.name,
      "release": "",
      "source": source.repository,
      "format": "markdown",
    }
  writeDocSet(libraryDirectory, source.slug, $index, $pages, meta)

proc installDocSource*(
    slug: string,
    libraryDirectory = defaultYoggyLibraryDirectory(),
    cancelled: proc(): bool {.closure, gcsafe.} = nil,
): DocInstallResult =
  ## Install `slug` from its known source, or from DevDocs when it has none.
  let source = docSource(slug)
  if source.repository.len > 0:
    installMarkdownDocs(source, libraryDirectory, cancelled = cancelled)
  else:
    installDevDocs(slug, libraryDirectory, cancelled = cancelled)
