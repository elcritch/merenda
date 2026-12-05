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

proc fileUrl*(path: string): string =
  "file://" & path.replace('\\', '/')
