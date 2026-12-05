## DevDocs documentation sets: installation, loading, lookup and search.
##
## DevDocs publishes each documentation set as two JSON files: `index.json`
## lists the searchable entries and their modules (`types`), and `db.json`
## maps each page path to cleaned HTML. Yoggy keeps one directory per set,
## named by its DevDocs slug, with a `meta.json` recording its title and release.

import std/[algorithm, json, os, strutils, tables, uri]

import ../services/[downloads, fuzzymatch]

const
  DevDocsDocumentsUrl* = "https://documents.devdocs.io"
  DevDocsCatalogUrl* = "https://devdocs.io/docs.json"
  YoggyUserAgent = "Yoggy"
  DocDownloadTimeoutSeconds = 180
  DocDownloadLimitBytes = 512 * 1024 * 1024
  DefaultDocSearchLimit* = 200

type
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

func displayName*(entry: DocEntry): string =
  ## Return a result title that tells overloads apart, as in
  ## `hash(string, int, int) (hashes)`. DevDocs names all overloads `hash (hashes)`.
  let fragment = splitDocPath(entry.path).fragment
  let comma = fragment.find(',')
  if comma < 0:
    return entry.name
  let
    base = entry.baseName()
    suffix = entry.name[base.len .. ^1]
  base & "(" & fragment[comma + 1 .. ^1].replace(",", ", ") & ")" & suffix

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
  result.name = result.slug
  try:
    let meta = parseJson(readFile(directory / "meta.json"))
    result.name = meta{"name"}.getStr(result.slug)
    result.release = meta{"release"}.getStr()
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

func resolveDocLink*(current: DocLocation, href: string): DocLocation =
  ## Resolve a link inside a page relative to the page it appears on.
  ## DevDocs links are relative to the set's root: `tables#hash`, or `#anchor`.
  if href.startsWith('#'):
    result.page = current.page
    result.fragment = decodeUrl(href[1 .. ^1], decodePlus = false)
    return
  var path = href
  while path.startsWith("./") or path.startsWith("../"):
    path = path[path.find('/') + 1 .. ^1]
  result = splitDocPath(path)
  result.page = decodeUrl(result.page, decodePlus = false)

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

proc installDevDocs*(
    slug: string,
    libraryDirectory = defaultYoggyLibraryDirectory(),
    documentsUrl = DevDocsDocumentsUrl,
    catalogUrl = DevDocsCatalogUrl,
    cancelled: proc(): bool {.closure, gcsafe.} = nil,
): DocInstallResult =
  ## Download DevDocs set `slug` and replace any installed copy.
  ## Blocks while downloading; call it from a background worker in a GUI.
  if not slug.isDocSlug():
    result.error = "invalid documentation set name: " & slug
    return
  var files: array[2, string]
  for index, name in ["index.json", "db.json"]:
    let response = downloadUrl(
      documentsUrl & "/" & slug & "/" & name,
      YoggyUserAgent,
      timeoutSeconds = DocDownloadTimeoutSeconds,
      maxOutputBytes = DocDownloadLimitBytes,
      cancelled = cancelled,
    )
    if response.exitCode != 0:
      result.error = "could not download " & slug & "/" & name & " from DevDocs"
      return
    try:
      discard parseJson(response.output)
    except CatchableError:
      result.error = "DevDocs returned invalid JSON for " & slug & "/" & name
      return
    files[index] = response.output

  var meta = %*{"slug": slug, "name": slug, "release": "", "source": "devdocs"}
  if catalogUrl.len > 0:
    let catalog = downloadUrl(
      catalogUrl,
      YoggyUserAgent,
      timeoutSeconds = DocDownloadTimeoutSeconds,
      maxOutputBytes = DocDownloadLimitBytes,
      cancelled = cancelled,
    )
    if catalog.exitCode == 0:
      let item = catalog.output.catalogEntry(slug)
      if not item.isNil:
        meta["name"] = %item{"name"}.getStr(slug)
        meta["release"] = %item{"release"}.getStr()

  let
    directory = libraryDirectory / slug
    staging = libraryDirectory / ("." & slug & ".installing")
  try:
    removeDir(staging)
    createDir(staging)
    writeFile(staging / "index.json", files[0])
    writeFile(staging / "db.json", files[1])
    writeFile(staging / "meta.json", meta.pretty())
    removeDir(directory)
    moveDir(staging, directory)
  except CatchableError as error:
    result.error = "could not install " & slug & ": " & error.msg
    return
  result.docSet = loadDocSet(directory)
  if result.docSet.isNil:
    result.error = "installed " & slug & " but could not read its index"
