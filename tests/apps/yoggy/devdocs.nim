import std/[os, sequtils, strutils, tempfiles, unittest]

import merenda/nimkit/text/htmlmarkdown
import yoggy/docsets/[devdocs, markdowndocs]
import ./fixtures

suite "Yoggy DevDocs library":
  test "installs a set from a DevDocs mirror and finds its entries":
    let
      root = createTempDir("yoggy-install-", "")
      mirror = root / "mirror"
      library = root / "library"
    defer:
      removeDir(root)
    writeFixtureDocuments(mirror)
    writeFixtureWebsite(mirror / "website")

    check installDevDocs("../escape", library).error.len > 0
    let missing = installDevDocs(
      "python", library, mirror.fileUrl(), (mirror / "docs.json").fileUrl()
    )
    check missing.error.len > 0
    check not dirExists(library / "python")

    let installed = installDevDocs(
      "nim",
      library,
      mirror.fileUrl(),
      (mirror / "docs.json").fileUrl(),
      onlineUrl = (mirror / "website").fileUrl() & "/",
    )
    require installed.error.len == 0
    let sets = loadDocLibrary(library)
    require sets.len == 1
    let nim = sets[0]
    check (nim.slug, nim.name, nim.release) == ("nim", "Nim", "2.4.2")
    check nim.hasPage("tables")
    check not nim.hasPage("missing")

    # The website's tutorial joins the set without its navigation; the
    # tutorials the website lacks are skipped.
    check nim.modules.len == 3
    check nim.modules[^1].name == DocOnlinePagesType
    check nim.hasPage("tut1")
    check not nim.hasPage("tut2")
    check searchDocs(sets, "tutorial").anyIt(it.entryOf().path == "tut1")
    let tutorial = nim.pageMarkdown("tut1")
    check tutorial.markdown.startsWith("# Nim Tutorial (Part I)")
    check "Sidebar" notin tutorial.markdown
    check "Made with Nim" notin tutorial.markdown
    check "# The var statement\n" in tutorial.markdown
    check MarkdownAnchor(id: "the-var-statement", text: "The var statement") in
      tutorial.anchors

    # Each API entry ends with a link to the same entry online.
    let strutils = nim.pageMarkdown("strutils").markdown
    check strutils.count("[Online](") == 2
    check "*[Online](https://nim-lang.org/docs/strutils.html#toUpperAscii%2Cchar)*" in
      strutils
    check strutils.find("Converts a character.") < strutils.find("toUpperAscii%2Cchar)")
    check "[Online](" notin tutorial.markdown

    # Exact names outrank prefix matches; `module.symbol` narrows to one module.
    var titles: seq[string]
    for match in searchDocs(sets, "has"):
      titles.add match.entryOf().displayName()
    check titles == @["hash(Table[K, V]) (tables)", "hasKey(Table[K, V], K) (tables)"]
    check searchDocs(sets, "hasKey")[0].entryOf().baseName() == "hasKey"
    check searchDocs(sets, "strutils.hash").len == 0
    check searchDocs(sets, "  ").len == 0
    let overloads = searchDocs(sets, "strutils.toUpper")
    require overloads.len == 2
    check overloads[0].entryOf().displayName() == "toUpperAscii(string) (strutils)"

  test "installs Markdown guides as a set with heading entries and a contents page":
    let
      root = createTempDir("yoggy-guides-", "")
      guides = root / "guides"
      library = root / "library"
    defer:
      removeDir(root)
    writeFixtureGuides(guides)
    let installed = installMarkdownDocs(
      docSource("nimony"),
      library,
      listingUrl = (guides / "listing.json").fileUrl(),
      rawUrl = guides.fileUrl(),
    )
    require installed.error.len == 0
    let nimony = loadDocLibrary(library)[0]
    check (nimony.slug, nimony.name, nimony.format) == ("nimony", "Nimony", dfMarkdown)
    check not nimony.hasPage("notes.txt") and not nimony.hasPage("internals")

    # Headings in code blocks are not entries; repeated headings get unique ids.
    var paths: seq[string]
    for entry in nimony.entries:
      paths.add entry.path
    check paths ==
      @[
        "language", "stdlib", "stdlib#tables", "stdlib#table-constructor",
        "stdlib#tables-1",
      ]
    let tables = searchDocs([nimony], "tables")[0].entryOf()
    check (tables.name, tables.kind) == ("tables", "Standard Library Guide")

    check nimony.homePage() == MarkdownIndexPage
    let contents = nimony.pageMarkdown(MarkdownIndexPage).markdown
    check contents.startsWith("# Nimony Documentation\n")
    check "- [Language guide](language)" in contents
    let stdlib = nimony.pageMarkdown("stdlib")
    check MarkdownAnchor(id: "table-constructor", text: "Table constructor") in
      stdlib.anchors
    check DocLocation(page: "language").resolveDocLink("stdlib.md#tables") ==
      DocLocation(page: "stdlib", fragment: "tables")

  test "entry paths and page links resolve to a page and its anchor":
    check splitDocPath("tables#hash%2CTable%5BK%2CV%5D") ==
      DocLocation(page: "tables", fragment: "hash,Table[K,V]")
    let current = DocLocation(page: "strutils", fragment: "old")
    check current.resolveDocLink("#toUpperAscii,char") ==
      DocLocation(page: "strutils", fragment: "toUpperAscii,char")
    check current.resolveDocLink("tables#hash,Table[K,V]") ==
      DocLocation(page: "tables", fragment: "hash,Table[K,V]")
    check current.resolveDocLink("../compiler/ast") == DocLocation(page: "compiler/ast")
    check current.resolveDocLink(" system.html#len,TOpenArray") ==
      DocLocation(page: "system", fragment: "len,TOpenArray")

  test "links to a set's website map to its installed pages and back":
    let nim = docSource("nim")
    check nim.onlineLocation("https://nim-lang.org/docs/tut2.html#generics") ==
      DocLocation(page: "tut2", fragment: "generics")
    check nim.isOnlinePage("tut2")
    check not nim.isOnlinePage("system")
    check nim.onlineLocation("https://example.com/docs/tut2.html").page.len == 0
    check nim.webUrl(DocLocation(page: "system", fragment: "len,TOpenArray")) ==
      "https://nim-lang.org/docs/system.html#len%2CTOpenArray"
    check docSource("nimony").webUrl(DocLocation(page: "system")).len == 0
