## Compares the memory a parsed document holds as a `DocTree`, as an
## `std/htmlparser` tree and as a nim-markdown token tree.
##
## Usage: doctree_memory MARKDOWN_FILE [DEVDOCS_DB_JSON [PAGE]]
##
## The Markdown file is measured as nim-markdown tokens and as a `DocTree`, then
## rendered to HTML and measured as an `XmlNode` tree and as a `DocTree`. A DevDocs `db.json`
## adds one of its pages (the largest unless `PAGE` is given) as HTML.
## Memory is read from the system allocator, so build with `-d:useMalloc`
## (the project default) on macOS or Linux. Each parse runs once to warm up
## before it is measured; times are for the measured run. Held memory is what
## the structure returns to the allocator when it is destroyed.

{.warning[Deprecated]: off.}

import std/[htmlparser, json, monotimes, os, strformat, strutils, times, xmltree]

import markdown as markdownParser
import merenda/nimkit/text/doctrees/[htmlparsing, markdowntrees]

when defined(macosx):
  type MallocStatistics {.importc: "malloc_statistics_t", header: "<malloc/malloc.h>".} = object
    blocks_in_use: cuint
    size_in_use: csize_t
    max_size_in_use: csize_t
    size_allocated: csize_t

  proc mallocZoneStatistics(
    zone: pointer, stats: ptr MallocStatistics
  ) {.importc: "malloc_zone_statistics", header: "<malloc/malloc.h>".}

  proc heapUsage(): tuple[bytes, blocks: int] =
    var stats: MallocStatistics
    mallocZoneStatistics(nil, addr stats)
    (int(stats.size_in_use), int(stats.blocks_in_use))

elif defined(linux):
  type MallInfo2 {.importc: "struct mallinfo2", header: "<malloc.h>".} = object
    uordblks: csize_t

  proc mallinfo2(): MallInfo2 {.importc, header: "<malloc.h>".}

  proc heapUsage(): tuple[bytes, blocks: int] =
    (int(mallinfo2().uordblks), 0)

else:
  proc heapUsage(): tuple[bytes, blocks: int] =
    (0, 0)

type Measurement = object
  label: string
  bytes, blocks: int
  milliseconds: float
  note: string

template measure(
    name: string, results: var seq[Measurement], held, body, inspect: untyped
) =
  ## Measure what `body` holds: the memory and allocations it returns when
  ## destroyed. Freeing gives a steadier figure than the growth after
  ## building, which includes memory the allocator caches. `inspect` runs
  ## with the result bound to `held` before it is destroyed.
  block:
    discard body # Warm up, so one-time allocations are not counted.
    let started = getMonoTime()
    var held = body
    let
      elapsed = (getMonoTime() - started).inNanoseconds.float / 1e6
      built = heapUsage()
    inspect
    held = default(typeof(held))
    let freed = heapUsage()
    results.add Measurement(
      label: name,
      bytes: built.bytes - freed.bytes,
      blocks: built.blocks - freed.blocks,
      milliseconds: elapsed,
    )

proc treeStats(tree: DocTree): string =
  var nodes, text, attrs = 0
  for chunk in tree.chunks:
    nodes += chunk.len
    text += chunk.data.text.len
    attrs += chunk.data.attrs.len
  &"{tree.len} chunks, {nodes} nodes, {attrs} attributes, {text} text bytes, " &
    &"{tree.anchors.len} anchors"

proc report(title: string, sourceLen: int, results: seq[Measurement]) =
  echo &"\n{title}: {sourceLen} source bytes"
  echo &"""  {"structure":<24} {"held bytes":>12} {"x source":>9} {"blocks":>9} {"ms":>8}"""
  for result in results:
    let ratio = result.bytes.float / sourceLen.float
    echo &"  {result.label:<24} {result.bytes:>12} {ratio:>9.2f} {result.blocks:>9} {result.milliseconds:>8.1f}"
  for result in results:
    if result.note.len > 0:
      echo "  ", result.label, ": ", result.note

proc measureHtml(html: string, results: var seq[Measurement]) =
  measure("std/htmlparser XmlNode", results, tree, parseHtml(html)):
    doAssert tree != nil
  var note = ""
  measure("DocTree", results, tree, parseHtmlTree(html)):
    note = tree.treeStats()
  results[^1].note = note

proc parseTokens(source: string, html: var string): markdownParser.Document =
  ## Parse into tokens, keeping the HTML nim-markdown renders on the way.
  result = markdownParser.Document()
  html = markdownParser.markdown(source, markdownParser.initGfmConfig(), result)

proc main() =
  let arguments = commandLineParams()
  if arguments.len == 0:
    quit("Usage: doctree_memory MARKDOWN_FILE [DEVDOCS_DB_JSON [PAGE]]")
  let markdownSource = readFile(arguments[0])
  var
    html = ""
    results: seq[Measurement]
  measure("nim-markdown tokens", results, root, parseTokens(markdownSource, html)):
    doAssert root != nil
  results[^1].note = "parse and render to HTML; cycles make held memory a lower bound"
  var note = ""
  measure(
    "DocTree",
    results,
    tree,
    parseMarkdownTree(markdownSource, MarkdownOptions(gfm: true)),
  ):
    note = tree.treeStats()
  results[^1].note = note
  report(arguments[0].extractFilename & " (Markdown)", markdownSource.len, results)
  results = @[]
  measureHtml(html, results)
  report(arguments[0].extractFilename & " rendered to HTML", html.len, results)
  if arguments.len > 1:
    let pages = parseFile(arguments[1])
    var name =
      if arguments.len > 2:
        arguments[2]
      else:
        ""
    if name.len == 0:
      for page, content in pages.pairs:
        if name.len == 0 or content.getStr.len > pages[name].getStr.len:
          name = page
    let page = pages[name].getStr
    results = @[]
    measureHtml(page, results)
    report("DevDocs page " & name, page.len, results)

main()
