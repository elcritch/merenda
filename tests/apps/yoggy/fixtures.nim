## A small DevDocs-format library shared by Yoggy's tests.

import std/[json, os, strutils]

const FixtureFiller = "<p>Padding paragraph so later symbols sit below the fold.</p>"

proc fixturePages*(): JsonNode =
  var strutils = """<h1>std/strutils</h1>
<p>String helpers. See <a href="tables#hash,Table[K,V]">table hashing</a>.</p>
<h2 id="procs">Procs</h2> <dl>"""
  for index in 0 ..< 60:
    strutils.add FixtureFiller
  strutils.add """<div id="toUpperAscii,string"> <dt><pre data-language="nim">func toUpperAscii(s: string): string</pre></dt>
<dd><p>Converts <code>s</code> into upper case.</p></dd></div>
<div id="toUpperAscii,char"> <dt><pre data-language="nim">func toUpperAscii(c: char): char</pre></dt>
<dd><p>Converts a character.</p></dd></div></dl>"""
  %*{
    "index": "<h1>Nim Documentation Overview</h1><p>Start here.</p>",
    "strutils": strutils,
    "tables":
      """<h1>std/tables</h1> <dl><div id="hash,Table[K,V]"> <dt><pre data-language="nim">proc hash[K, V](s: Table[K, V]): Hash</pre></dt><dd>Hashes a table.</dd></div></dl>""",
  }

proc fixtureIndex*(): JsonNode =
  %*{
    "entries": [
      {"name": "strutils", "path": "strutils", "type": "strutils"},
      {
        "name": "toUpperAscii (strutils)",
        "path": "strutils#toUpperAscii%2Cstring",
        "type": "strutils",
      },
      {
        "name": "toUpperAscii (strutils)",
        "path": "strutils#toUpperAscii%2Cchar",
        "type": "strutils",
      },
      {"name": "tables", "path": "tables", "type": "tables"},
      {
        "name": "hash (tables)",
        "path": "tables#hash%2CTable%5BK%2CV%5D",
        "type": "tables",
      },
      {
        "name": "hasKey (tables)",
        "path": "tables#hasKey%2CTable%5BK%2CV%5D%2CK",
        "type": "tables",
      },
    ],
    "types": [
      {"name": "strutils", "slug": "strutils", "count": 2},
      {"name": "tables", "slug": "tables", "count": 2},
    ],
  }

proc writeFixtureDocuments*(directory: string, slug = "nim") =
  ## Write DevDocs' download layout: `<directory>/<slug>/{index,db}.json` and a catalog.
  createDir(directory / slug)
  writeFile(directory / slug / "index.json", $fixtureIndex())
  writeFile(directory / slug / "db.json", $fixturePages())
  writeFile(
    directory / "docs.json", $(%*[{"slug": slug, "name": "Nim", "release": "2.4.2"}])
  )

proc writeFixtureWebsite*(directory: string) =
  ## Write a website page shaped like nim-lang.org's `tut1.html`: navigation
  ## and a footer around the article, with headings that link to themselves.
  createDir(directory)
  writeFile(
    directory / "tut1.html",
    """<html><body><div class="container"><h1 class="title">Nim Tutorial (Part I)</h1>
<div class="row"><div class="three columns"><ul><li>Sidebar link</li></ul></div>
<div class="nine columns" id="content">
<h1><a class="toc-backref" id="the-var-statement" href="#the-var-statement">The var statement</a></h1>
<p>Declare with <tt>var</tt>. See <a href="system.html#len,TOpenArray">len</a>.</p>
</div></div><div class="twelve-columns footer">Made with Nim.</div></div></body></html>""",
  )

proc fileUrl*(path: string): string =
  let urlPath = path.replace('\\', '/')
  # A Windows drive letter needs its own leading slash.
  "file://" & (if urlPath.startsWith('/'): "" else: "/") & urlPath

proc fixtureGuides*(): seq[(string, string)] =
  ## Markdown guides in which `tables` appears in body text above its heading.
  var stdlib = "# Standard Library Guide\n\nUse tables for maps.\n\n"
  for index in 0 ..< 60:
    stdlib.add "Padding paragraph so later sections sit below the fold.\n\n"
  stdlib.add """## tables

Hash tables.

```nim
# not a heading
```

### `Table` constructor

## tables

A repeated heading.
"""
  @[
    ("stdlib", stdlib),
    ("language", "# Language guide\n\nSee [tables](stdlib.md#tables).\n"),
  ]

proc writeFixtureGuides*(directory: string) =
  ## Write a guide folder and the GitHub contents listing that names it.
  createDir(directory)
  var listing = newJArray()
  for (page, markdown) in fixtureGuides():
    writeFile(directory / (page & ".md"), markdown)
    listing.add %*{"name": page & ".md", "type": "file"}
  listing.add %*{"name": "internals", "type": "dir"}
  listing.add %*{"name": "notes.txt", "type": "file"}
  writeFile(directory / "listing.json", $listing)
