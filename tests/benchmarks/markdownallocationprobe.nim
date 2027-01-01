## Run each sample in a fresh process from an Atlas-configured worktree:
##   nim c -d:release --out:/tmp/markdownmemory tests/benchmarks/markdownallocationprobe.nim
##   /tmp/markdownmemory table view 1000
##   /tmp/markdownmemory rich retained 240
##   /tmp/markdownmemory table retained 240 40000
## The count controls table rows or prose sections. The retained mode measures
## one standalone view after warming fonts and workers. Heap is live malloc
## memory on macOS and peak RSS is the process-wide high-water mark.

import std/[json, monotimes, os, strutils, tables, times]
from figdraw import ArrangedGlyph, arrangedGlyphs, positions, selectionRects
from thetos/box import isEmpty, unsafeGet
import merenda/nimkit
import merenda/nimkit/app/diagnostics
import merenda/nimkit/drawing/renderscenes
import merenda/nimkit/text/markdownparsing

when defined(macosx):
  {.
    emit: """
#include <malloc/malloc.h>
#include <mach/mach.h>
static size_t markdown_bench_heap_bytes(void) {
  vm_address_t *zones = NULL;
  unsigned count = 0;
  if (malloc_get_all_zones(mach_task_self(), NULL, &zones, &count) != KERN_SUCCESS)
    return 0;
  size_t total = 0;
  for (unsigned index = 0; index < count; ++index) {
    malloc_statistics_t stats;
    malloc_zone_statistics((malloc_zone_t *)zones[index], &stats);
    total += stats.size_in_use;
  }
  return total;
}
"""
  .}
  proc heapBytes(): int {.importc: "markdown_bench_heap_bytes", nodecl.}
else:
  proc heapBytes(): int =
    getOccupiedMem()

proc sourceFor(workload: string, count: int): string =
  if workload in ["plain", "rich"]:
    # Identical visible text, with and without inline formatting.
    let paragraph =
      if workload == "rich":
        "Record **temperature**, *pressure* and `wind` at each weather station. " &
          "Check the [instrument guide](manual.md) before taking new readings.\n\n"
      else:
        "Record temperature, pressure and wind at each weather station. " &
          "Check the instrument guide before taking new readings.\n\n"
    result = "# Station log\n\n"
    for index in 1 .. count:
      result.add "## Observation " & $index & "\n\n"
      result.add paragraph.repeat(4)
    return
  result = "# Memory benchmark\n\n"
  if workload == "table":
    result.add "| Name | Status | Value | Description |\n"
    result.add "| :--- | :---: | ---: | :--- |\n"
    for index in 0 ..< count:
      result.add "| Row " & $index & " café | **ready** | " & $index &
        " | A short linked [description](https://example.test) with emoji 😀 |\n"
  else:
    for index in 0 ..< count:
      result.add "## Section " & $index &
        "\n\nA café 😀 paragraph with **strong text** " &
        "and a [link](https://example.test).\n\n```text\nlet value = " & $index &
        "\n```\n\n"

proc report(
    workload, mode, stage: string,
    count, sourceBytes, renderedRunes: int,
    start: MonoTime,
    view: MarkdownView = nil,
) =
  let
    heap = heapBytes()
    usage = processResourceUsage()
    elapsedMs = (getMonoTime() - start).inMilliseconds
  var sample = %*{
    "workload": workload,
    "mode": mode,
    "stage": stage,
    "count": count,
    "sourceBytes": sourceBytes,
    "renderedRunes": renderedRunes,
    "heapBytes": heap,
    "rssBytes": usage.residentBytes,
    "peakRssBytes": usage.peakResidentBytes,
    "elapsedMs": elapsedMs,
  }
  if not view.isNil:
    let owner = view.textView().layoutManager().glyphArrangementResource()
    if not owner.isEmpty:
      sample["glyphCount"] = %owner.unsafeGet().arrangedGlyphs.len
      sample["glyphCapacity"] = %owner.unsafeGet().arrangedGlyphs.capacity
      sample["bytesPerGlyph"] = %sizeof(ArrangedGlyph)
      sample["positionCount"] = %owner.unsafeGet().positions.len
      sample["selectionRectCount"] = %owner.unsafeGet().selectionRects.len
  echo sample

proc settle(view: MarkdownView) =
  doAssert view.waitForMarkdownParsing(60_000)
  doAssert view.markdownParseError().len == 0
  doAssert view.waitForMarkdownLayout(60_000)

proc draw(view: MarkdownView) =
  let scene = view.buildRenderScene()
  scene.acknowledgeRenderGeneration(scene.frameGeneration())
  doAssert scene.viewEntryCount() > 0

proc measureRetained(
    workload: string, count: int, source: string, start: MonoTime, height: int
) =
  template checkpoint(stage: string, length = 0) =
    report(workload, "retained", stage, count, source.len, length, start)

  let frame = rect(0, 0, 800, height.float32)
  # Load the same fonts on the UI and background layout threads before
  # measuring. The release checkpoint catches any further shared cache growth.
  for _ in 0 ..< 2:
    let warmup = newMarkdownView(source, frame = frame, syntaxHighlighter = nil)
    warmup.settle()
    warmup.draw()
  checkpoint("warmed")
  block:
    let view = newMarkdownView("", frame = frame, syntaxHighlighter = nil)
    view.settle()
    view.draw()
    checkpoint("empty")
    view.markdown = source
    view.settle()
    let length = view.textStorage().len
    report(workload, "retained", "layout", count, source.len, length, start, view)
    view.draw()
    view.settle()
    checkpoint("firstRender", length)
    doAssert view.textStorage().len == length and length > 0
    block:
      let scene = view.buildRenderScene()
      let replica = newRenderSceneReplica()
      block:
        var update = scene.newRenderSceneUpdate(0, 0)
        replica.apply(update)
      checkpoint("replica", length)
      doAssert replica.viewEntryCount() == scene.viewEntryCount()
    checkpoint("viewOnly", length)
  checkpoint("released")

when isMainModule:
  if paramCount() notin 3 .. 4 or (paramCount() == 4 and paramStr(2) != "retained") or
      paramStr(1) notin ["table", "prose", "plain", "rich"] or
      paramStr(2) notin ["parse", "storage", "view", "retained"]:
    quit "usage: markdownmemory table|prose|plain|rich parse|storage|view|retained count [height]"
  let
    workload = paramStr(1)
    mode = paramStr(2)
    count = parseInt(paramStr(3))
  if count <= 0:
    quit "count must be positive"
  let start = getMonoTime()
  let source = sourceFor(workload, count)
  report(workload, mode, "source", count, source.len, 0, start)
  case mode
  of "retained":
    let height = (if paramCount() == 4: parseInt(paramStr(4)) else: 600)
    if height <= 0:
      quit "height must be positive"
    measureRetained(workload, count, source, start, height)
  of "parse":
    let root = parseMarkdownTree(source, MarkdownOptions(gfm: true))
    doAssert root.len > 0
    report(workload, mode, "parsed", count, source.len, 0, start)
    doAssert root.len > 0
  of "storage":
    let storage = markdownTextStorage(source, syntaxHighlighter = nil)
    let length = storage.len
    report(workload, mode, "storage", count, source.len, length, start)
    discard stdin.readLine()
    doAssert storage.len == length and length > 0
  of "view":
    var view =
      newMarkdownView(source, frame = rect(0, 0, 800, 600), syntaxHighlighter = nil)
    if not view.waitForMarkdownParsing(60_000):
      quit "Markdown parsing timed out"
    if view.markdownParseError().len > 0:
      quit view.markdownParseError()
    if not view.waitForMarkdownLayout(60_000):
      quit "Markdown layout timed out"
    let length = view.textStorage().len
    report(workload, mode, "layout", count, source.len, length, start)
    block:
      let renders = view.buildRenders()
      report(workload, mode, "firstRender", count, source.len, length, start)
      discard stdin.readLine()
      doAssert not renders.isNil and renders.layers.len > 0
    doAssert view.textStorage().len == length and length > 0
    view.frame = rect(0, 0, 500, 600)
    if not view.waitForMarkdownLayout(60_000):
      quit "Markdown resize timed out"
    let resizedLength = view.textStorage().len
    report(workload, mode, "resized", count, source.len, resizedLength, start)
    doAssert view.textStorage().len == resizedLength and resizedLength > 0
    view = nil
    report(workload, mode, "released", count, source.len, 0, start)
  else:
    discard
