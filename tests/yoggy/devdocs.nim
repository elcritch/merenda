import std/[os, tempfiles, unittest]

import merenda/yoggy/devdocs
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

    check installDevDocs("../escape", library).error.len > 0
    let missing = installDevDocs(
      "python", library, mirror.fileUrl(), (mirror / "docs.json").fileUrl()
    )
    check missing.error.len > 0
    check not dirExists(library / "python")

    let installed =
      installDevDocs("nim", library, mirror.fileUrl(), (mirror / "docs.json").fileUrl())
    require installed.error.len == 0
    let sets = loadDocLibrary(library)
    require sets.len == 1
    let nim = sets[0]
    check (nim.slug, nim.name, nim.release) == ("nim", "Nim", "2.4.2")
    check nim.modules.len == 2
    check nim.hasPage("tables")
    check not nim.hasPage("missing")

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

  test "entry paths and page links resolve to a page and its anchor":
    check splitDocPath("tables#hash%2CTable%5BK%2CV%5D") ==
      DocLocation(page: "tables", fragment: "hash,Table[K,V]")
    let current = DocLocation(page: "strutils", fragment: "old")
    check current.resolveDocLink("#toUpperAscii,char") ==
      DocLocation(page: "strutils", fragment: "toUpperAscii,char")
    check current.resolveDocLink("tables#hash,Table[K,V]") ==
      DocLocation(page: "tables", fragment: "hash,Table[K,V]")
    check current.resolveDocLink("../compiler/ast") == DocLocation(page: "compiler/ast")
