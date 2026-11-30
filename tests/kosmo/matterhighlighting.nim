## Matter highlighting in Kosmo editors and Markdown previews.
import std/[monotimes, options, os, strutils, tempfiles, unicode, unittest]

import celina/core/colors as celinaColors
import sigils/threads

import moepkg/highlight as moeHighlight
import moepkg/syntax/matter_backend as moeMatter
import merenda/kosmo/kosmo
import merenda/kosmo/matterworkers
import merenda/nimkit
when defined(merendaNimkitDynlib):
  from merenda_nimkit_abi import drainMainThreadWork, hasPendingMainThreadWork
else:
  from merenda/foundation/mainthreadwork import
    drainMainThreadWork, hasPendingMainThreadWork
import ../fixtures/nimbindings

type MatterBatchSpy = ref object of Agent
  batches: int

proc rememberMatterBatch(spy: MatterBatchSpy) {.slot.} =
  inc spy.batches

const RepositoryRoot = currentSourcePath().parentDir.parentDir.parentDir

proc runeIndexOf(source, needle: string): int =
  result = -1
  let byteIndex = source.find(needle)
  if byteIndex >= 0:
    result = source[0 ..< byteIndex].runeLen

proc renderedLocation(buffer: RenderBuffer, needle: string): tuple[column, row: int] =
  result = (column: -1, row: -1)
  for row in 0 ..< buffer.height:
    var line: string
    for column in 0 ..< buffer.width:
      line.add buffer.cell(column, row).symbol
    let column = line.runeIndexOf(needle)
    if column >= 0:
      return (column: column, row: row)

proc renderedLocation(
    view: nimkit.MonoTextView, needle: string
): tuple[column, row: int] =
  result = (column: -1, row: -1)
  for row in 0 ..< view.lineCount():
    var line: string
    for column in 0 ..< view.columnCount(row):
      line.add view.cellAt(row, column).text
    let column = line.runeIndexOf(needle)
    if column >= 0:
      return (column: column, row: row)

proc collectMatterBatches(
    highlighting: MatterHighlighting, bufferId: int, requestId: uint64
): seq[matterworkers.MatterHighlightResult] =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    result.add highlighting.takeMatterHighlightResults()
    if highlighting.matterHighlightingReady(bufferId, requestId):
      return
    sleep(1)
  doAssert highlighting.matterHighlightingReady(bufferId, requestId)

proc renderUntilMatterHighlightingReady(
    editor: KosmoEditor, buffer: var RenderBuffer
): bool =
  let deadline = getMonoTime() + initDuration(seconds = 60)
  while not editor.matterHighlightingReady() and getMonoTime() < deadline:
    discard getCurrentSigilThread().pollAll(NonBlocking)
    editor.render(buffer)
    sleep(1)
  editor.render(buffer)
  editor.matterHighlightingReady()

proc renderMoeFile(fileName, source: string, width = 48, height = 16): RenderBuffer =
  let
    root = createTempDir("kosmo-moe-matter-", "")
    path = root / fileName
  writeFile(path, source)
  defer:
    removeFile(path)
    removeDir(root)

  let editor = newKosmoEditor()
  defer:
    editor.close()
  doAssert editor.openFile(path).loaded
  result = newRenderBuffer(width, height)
  doAssert editor.renderUntilMatterHighlightingReady(result)

proc sourceLine(source, needle: string): int =
  let byteIndex = source.find(needle)
  doAssert byteIndex >= 0
  if byteIndex > 0:
    result = source[0 ..< byteIndex].count('\n')

proc renderMoeFileAcross(
    fileName, source: string, needles: openArray[string]
): seq[RenderCell] =
  let
    root = createTempDir("kosmo-moe-matter-", "")
    path = root / fileName
  writeFile(path, source)
  defer:
    removeFile(path)
    removeDir(root)

  let editor = newKosmoEditor()
  defer:
    editor.close()
  doAssert editor.openFile(path).loaded

  var buffer = newRenderBuffer(96, 16)
  for needle in needles:
    doAssert editor.revealLocation(source.sourceLine(needle), 0, true)
    doAssert editor.renderUntilMatterHighlightingReady(buffer)
    let location = buffer.renderedLocation(needle)
    doAssert location.column >= 0
    result.add buffer.cell(location.column, location.row)

template checkDistinctHighlight(fileName, source, firstNeedle, secondNeedle: string) =
  block:
    let
      buffer = renderMoeFile(fileName, source)
      first = buffer.renderedLocation(firstNeedle)
      second = buffer.renderedLocation(secondNeedle)
    require first.column >= 0
    require second.column >= 0
    check buffer.cell(first.column, first.row).style.fg !=
      buffer.cell(second.column, second.row).style.fg

suite "Kosmo Matter highlighting":
  test "installed VS Code file types select their root grammar asynchronously":
    let
      rootPath = "/kosmo/config/grammars/toy/syntaxes/toy.tmLanguage.json"
      sources = @[
        moeMatter.MatterGrammarSource(
          path: rootPath,
          content:
            """{"scopeName":"source.toy","patterns":[{"match":"\\b(fizz)\\b","name":"keyword.control.toy"}]}""",
        )
      ]
      fileTypes = @[
        MatterGrammarFileType(
          identifier: "toy:toy",
          languageId: "toy",
          rootPath: rootPath,
          extensions: @[".toy", ".toy.multi"],
          fileNames: @["Toyfile"],
        )
      ]
      highlighting = newMatterHighlighting(sources, fileTypes)
      requestId = highlighting.requestMatterHighlight(
        7, 1, "α😀 fizz value", moeHighlight.SourceLanguage.langNone,
        "/work/example.toy.multi",
      )
      deadline = getMonoTime() + initDuration(seconds = 60)
    defer:
      highlighting.close()

    while not highlighting.matterHighlightingReady(7, requestId) and
        getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      sleep(1)
    require highlighting.matterHighlightingReady(7, requestId)
    let completed = highlighting.takeMatterHighlightResults()
    require completed.len == 1
    check completed[0].errorMessage == ""
    var keywordFound: bool
    for segment in completed[0].segments:
      if segment.color == moeHighlight.EditorColorPairIndex.keyword:
        keywordFound = true
        check segment.firstColumn == 3
        check segment.lastColumn == 6
    check keywordFound

  when defined(merendaTests):
    test "byte spans map to rune columns across malformed and empty ranges":
      let
        line = "aé😀z\xE2\x82"
        spans = @[
          moeMatter.MatterSpan(
            firstByte: 2, lastByte: 6, category: moeMatter.mccKeyword
          ),
          moeMatter.MatterSpan(
            firstByte: 7, lastByte: 10, category: moeMatter.mccString
          ),
        ]
        result =
          matterLineSegmentsForTest(line, moeHighlight.SourceLanguage.langNim, spans)
      require result.len == 4
      check (result[0].firstColumn, result[0].lastColumn) == (0, 0)
      check result[0].color == moeHighlight.EditorColorPairIndex.default
      check (result[1].firstColumn, result[1].lastColumn) == (1, 1)
      check result[1].color == moeHighlight.EditorColorPairIndex.keyword
      check (result[2].firstColumn, result[2].lastColumn) == (2, 2)
      check result[2].color == moeHighlight.EditorColorPairIndex.default
      check (result[3].firstColumn, result[3].lastColumn) == (3, 4)
      check result[3].color == moeHighlight.EditorColorPairIndex.stringLit

      let emptyThenEarlier = matterLineSegmentsForTest(
        line,
        moeHighlight.SourceLanguage.langNim,
        [
          moeMatter.MatterSpan(firstByte: 7, lastByte: 7),
          moeMatter.MatterSpan(
            firstByte: 1, lastByte: 3, category: moeMatter.mccKeyword
          ),
        ],
      )
      require emptyThenEarlier.len == 4
      check (emptyThenEarlier[0].firstColumn, emptyThenEarlier[0].lastColumn) == (0, 2)
      check (emptyThenEarlier[1].firstColumn, emptyThenEarlier[1].lastColumn) == (0, 0)
      check (emptyThenEarlier[2].firstColumn, emptyThenEarlier[2].lastColumn) == (1, 1)
      check (emptyThenEarlier[3].firstColumn, emptyThenEarlier[3].lastColumn) == (2, 4)

  test "oversized malformed Unicode lines use bounded plain highlighting":
    let
      rootPath = "/kosmo/config/grammars/toy/syntaxes/plain.tmLanguage.json"
      sources = @[
        moeMatter.MatterGrammarSource(
          path: rootPath, content: """{"scopeName":"source.toy","patterns":[]}"""
        )
      ]
      fileTypes = @[
        MatterGrammarFileType(
          identifier: "toy:plain",
          languageId: "toy",
          rootPath: rootPath,
          extensions: @[".toy"],
        )
      ]
      highlighting = newMatterHighlighting(sources, fileTypes)
    defer:
      highlighting.close()
    let
      line = "é".repeat((KosmoMatterMaximumLineBytes div 2) + 1) & "\xE2\x82"
      requestId = highlighting.requestMatterHighlight(
        87, 1, line, moeHighlight.SourceLanguage.langNone, "large.toy"
      )
      batches = highlighting.collectMatterBatches(87, requestId)
    require batches.len == 1
    check batches[0].errorMessage == ""
    require batches[0].segments.len == 1
    check batches[0].segments[0].firstColumn == 0
    check batches[0].segments[0].lastColumn == line.len div 2 - 1
    check batches[0].segments[0].color == moeHighlight.EditorColorPairIndex.default

  when defined(merendaTests):
    test "source handoffs coalesce before fetching and continue after cancellation":
      let
        rootPath = "/kosmo/config/grammars/toy/syntaxes/queue.tmLanguage.json"
        sources = @[
          moeMatter.MatterGrammarSource(
            path: rootPath, content: """{"scopeName":"source.toy","patterns":[]}"""
          )
        ]
        fileTypes = @[
          MatterGrammarFileType(
            identifier: "toy:queue",
            languageId: "toy",
            rootPath: rootPath,
            extensions: @[".toy"],
          )
        ]
      var fetched: seq[(int, int)]
      let highlighting = newMatterHighlighting(
        sources,
        fileTypes,
        sourceProvider = proc(bufferId, version: int): Option[string] =
          fetched.add (bufferId, version)
          if bufferId == 3:
            none(string)
          elif bufferId == 4:
            raise newException(ValueError, "provider failed")
          else:
            some("latest source"),
      )
      defer:
        highlighting.close()
      highlighting.pauseMatterDispatchForTest(true)
      var firstDispatched: uint64
      for version in 1 .. 200:
        firstDispatched = highlighting.requestMatterHighlightFromProvider(
          1, version, moeHighlight.SourceLanguage.langNone, "buffer.toy"
        )
      var stats = highlighting.matterDispatchStatsForTest()
      check stats.queued == 1
      check stats.queuedBytes == 0
      check stats.dispatched == 0
      check fetched.len == 0
      highlighting.pauseMatterDispatchForTest(false)
      check fetched == @[(1, 200)]
      check highlighting.matterDispatchStatsForTest().inFlight == 1
      let missing = highlighting.requestMatterHighlightFromProvider(
        3, 4, moeHighlight.SourceLanguage.langNone, "buffer.toy"
      )
      let failed = highlighting.requestMatterHighlightFromProvider(
        4, 5, moeHighlight.SourceLanguage.langNone, "buffer.toy"
      )
      let unsupported = highlighting.requestMatterHighlightFromProvider(
        5, 5, moeHighlight.SourceLanguage.langNone, "missing.unknown"
      )
      discard highlighting.requestMatterHighlight(
        6,
        1,
        "x".repeat(2 * 1024 * 1024),
        moeHighlight.SourceLanguage.langNone,
        "buffer.toy",
      )
      check highlighting.matterDispatchStatsForTest().queuedBytes == 2 * 1024 * 1024
      discard highlighting.requestMatterHighlight(
        6, 2, "x", moeHighlight.SourceLanguage.langNone, "buffer.toy"
      )
      check highlighting.matterDispatchStatsForTest().queuedBytes == 1
      highlighting.cancelMatterHighlight(6)
      check highlighting.matterDispatchStatsForTest().queuedBytes == 0
      let other = highlighting.requestMatterHighlightFromProvider(
        2, 5, moeHighlight.SourceLanguage.langNone, "buffer.toy"
      )
      let latest = highlighting.requestMatterHighlightFromProvider(
        1, 201, moeHighlight.SourceLanguage.langNone, "buffer.toy"
      )
      stats = highlighting.matterDispatchStatsForTest()
      check stats.queued == 5
      check stats.queuedBytes == 0
      check stats.inFlight == 1
      let deadline = getMonoTime() + initDuration(seconds = 60)
      var completed: seq[matterworkers.MatterHighlightResult]
      while getMonoTime() < deadline and
          not (
            highlighting.matterHighlightingReady(1, latest) and
            highlighting.matterHighlightingReady(2, other) and
            highlighting.matterHighlightingReady(3, missing) and
            highlighting.matterHighlightingReady(4, failed) and
            highlighting.matterHighlightingReady(5, unsupported)
          )
      :
        discard getCurrentSigilThread().pollAll(NonBlocking)
        completed.add highlighting.takeMatterHighlightResults()
        sleep(1)
      completed.add highlighting.takeMatterHighlightResults()
      require highlighting.matterHighlightingReady(1, latest)
      require highlighting.matterHighlightingReady(2, other)
      require highlighting.matterHighlightingReady(3, missing)
      require highlighting.matterHighlightingReady(4, failed)
      require highlighting.matterHighlightingReady(5, unsupported)
      check fetched == @[(1, 200), (3, 4), (4, 5), (5, 5), (2, 5), (1, 201)]
      stats = highlighting.matterDispatchStatsForTest()
      check stats.dispatched == 4
      check stats.maxInFlight == 1
      var sawMissing, sawFailure, sawUnsupported: bool
      for batch in completed:
        if batch.requestId == missing:
          sawMissing = batch.finished and batch.errorMessage.len > 0
        elif batch.requestId == failed:
          sawFailure = batch.finished and batch.errorMessage == "provider failed"
        elif batch.requestId == unsupported:
          sawUnsupported = batch.finished and batch.errorMessage.len > 0
        check batch.requestId != firstDispatched
      check sawMissing
      check sawFailure
      check sawUnsupported

    test "missing source completion remains asynchronous":
      let
        highlighting = newMatterHighlighting(
          @[],
          sourceProvider = proc(bufferId, version: int): Option[string] =
            none(string),
        )
        spy = MatterBatchSpy()
      defer:
        highlighting.close()
      highlighting.connect(matterHighlightCompleted, spy, rememberMatterBatch)
      let requestId = highlighting.requestMatterHighlightFromProvider(
        8, 1, moeHighlight.SourceLanguage.langNone, "missing.toy"
      )
      check spy.batches == 0
      check not highlighting.matterHighlightingReady(8, requestId)
      let completed = highlighting.collectMatterBatches(8, requestId)
      require completed.len == 1
      check completed[0].finished
      check completed[0].errorMessage.len > 0
      check spy.batches == 1

    test "source provider can replace or close requests synchronously":
      var
        highlighting: MatterHighlighting
        calls: seq[int]
      highlighting = newMatterHighlighting(
        @[],
        sourceProvider = proc(bufferId, version: int): Option[string] =
          calls.add version
          if version == 1:
            discard highlighting.requestMatterHighlightFromProvider(
              bufferId, 2, moeHighlight.SourceLanguage.langNone, "missing.toy"
            )
          elif version == 2:
            highlighting.close()
          some("must not be transferred"),
      )
      discard highlighting.requestMatterHighlightFromProvider(
        5, 1, moeHighlight.SourceLanguage.langNone, "missing.toy"
      )
      check calls == @[1, 2]
      let stats = highlighting.matterDispatchStatsForTest()
      check stats.queued == 0
      check stats.inFlight == 0
      check stats.dispatched == 0

  when not defined(KosmoMatterMaximumLineBytes) or
      KosmoMatterMaximumLineBytes >= NimBindingMaximumLineBytes:
    test "Matter worker parses generated Nim native declarations":
      let editor = newKosmoEditor()
      defer:
        editor.close()
      let
        highlighting = editor.matterHighlightingController()
        requestId = highlighting.requestMatterHighlight(
          1, 1, NimBindingDeclarations, moeHighlight.SourceLanguage.langNim,
          "bindings.nim",
        )
      let completed = highlighting.collectMatterBatches(1, requestId)
      require completed.len > 0
      var segments: seq[moeHighlight.ColorSegment]
      for batch in completed:
        check batch.requestId == requestId
        check batch.errorMessage == ""
        segments.add batch.segments

      let declarations = NimBindingDeclarations.split('\n')
      for row, declaration in declarations:
        if declaration.len == 0:
          continue
        checkpoint "Declaration: " & declaration
        var keywordHighlighted: bool
        for segment in segments:
          if segment.firstRow == row and segment.firstColumn == 0 and
              segment.lastColumn >= 3 and
              segment.color == moeHighlight.EditorColorPairIndex.keyword:
            keywordHighlighted = true
            break
        check keywordHighlighted

  test "Matter streams bounded rows with multiline state and replaces stale work":
    let editor = newKosmoEditor()
    defer:
      editor.close()
    let
      highlighting = editor.matterHighlightingController()
      source = "#[\n" & "é 😀 comment\n".repeat(160) & "]#\nlet tail = 1\n"
      requestId = highlighting.requestMatterHighlight(
        91, 1, source, moeHighlight.SourceLanguage.langNim, "stream.nim"
      )
      deadline = getMonoTime() + initDuration(seconds = 60)
    var first: seq[matterworkers.MatterHighlightResult]
    while first.len == 0 and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      first = highlighting.takeMatterHighlightResults()
      if first.len == 0:
        sleep(1)
    require first.len == 1
    check first[0].firstRow == 0
    check first[0].endRow <= MatterHighlightBatchLines
    check first[0].endRow > 0
    check not first[0].finished
    check not highlighting.matterHighlightingReady(91, requestId)
    let remaining = highlighting.collectMatterBatches(91, requestId)
    var frontier = first[0].endRow
    var crossedBoundary = false
    for batch in remaining:
      check batch.firstRow == frontier
      check batch.endRow - batch.firstRow <= MatterHighlightBatchLines
      check batch.workerThreadId != getThreadId()
      check batch.errorMessage == ""
      for segment in batch.segments:
        if segment.firstRow == 100:
          crossedBoundary = true
          check segment.color == moeHighlight.EditorColorPairIndex.comment
      frontier = batch.endRow
    check crossedBoundary
    check frontier == source.count('\n') + 1
    require remaining.len > 0
    check remaining[^1].finished

    let spy = MatterBatchSpy()
    highlighting.connect(matterHighlightCompleted, spy, rememberMatterBatch)
    discard highlighting.requestMatterHighlight(
      91, 2, source, moeHighlight.SourceLanguage.langNim, "stream.nim"
    )
    let queuedDeadline = getMonoTime() + initDuration(seconds = 60)
    while spy.batches == 0 and getMonoTime() < queuedDeadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      if spy.batches == 0:
        sleep(1)
    require spy.batches == 1
    # Supersede an observed, unconsumed batch. Its queued colors and retained
    # continuation must be discarded together.
    let replacement = highlighting.requestMatterHighlight(
      91, 3, "let replacement = 2", moeHighlight.SourceLanguage.langNim, "stream.nim"
    )
    let replaced = highlighting.collectMatterBatches(91, replacement)
    require replaced.len == 1
    check replaced[0].requestId == replacement
    check replaced[0].contentVersion == 3
    check replaced[0].finished
    check replaced[0].endRow == 1

  test "bounded Matter highlighting honors cancellation":
    var checks = 0
    let highlighted = matterSyntaxHighlighterBounded(
      "let value = 1\n",
      "nim",
      cancelled = proc(): bool =
        inc checks
        true,
    )
    check highlighted.spans.len == 0
    check checks > 0
    check not highlighted.completed

  test "Moe paints completed rows while later batches are still pending":
    let
      root = createTempDir("kosmo-moe-stream-", "")
      path = root / "stream.nim"
    writeFile(
      path,
      "proc answer = discard # é https://a.test\n" & "# pending\n".repeat(512) &
        "# https://example.test/late\n",
    )
    defer:
      removeFile(path)
      removeDir(root)
    let editor = newKosmoEditor()
    defer:
      editor.close()
    let
      highlighting = editor.matterHighlightingController()
      spy = MatterBatchSpy()
    highlighting.connect(matterHighlightCompleted, spy, rememberMatterBatch)
    require editor.openFile(path).loaded
    var buffer = newRenderBuffer(48, 12)
    editor.render(buffer)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while spy.batches == 0 and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      if spy.batches == 0:
        sleep(1)
    require spy.batches == 1
    editor.render(buffer)
    require not editor.matterHighlightingReady()
    let location = buffer.renderedLocation("answer")
    require location.column >= 0
    let partialColor = buffer.cell(location.column, location.row).style.fg
    let earlyUri = buffer.renderedLocation("https://a.test")
    require earlyUri.column >= 0
    check celinaColors.Underline in
      buffer.cell(earlyUri.column, earlyUri.row).style.modifiers
    require editor.renderUntilMatterHighlightingReady(buffer)
    check buffer.cell(location.column, location.row).style.fg == partialColor
    check celinaColors.Underline in
      buffer.cell(earlyUri.column, earlyUri.row).style.modifiers
    discard editor.handleKey("G")
    editor.render(buffer)
    let lateUri = buffer.renderedLocation("https://example.test/late")
    require lateUri.column >= 0
    check celinaColors.Underline in
      buffer.cell(lateUri.column, lateUri.row).style.modifiers

  test "Moe editors use Matter highlighting by default":
    let
      root = createTempDir("kosmo-moe-matter-", "")
      path = root / "matter-default.nim"
    writeFile(path, "proc answer = discard\nproc explicit() = discard\n")
    defer:
      removeFile(path)
      removeDir(root)

    let editor = newKosmoEditor()
    defer:
      editor.close()
    require editor.openFile(path).loaded

    var buffer = newRenderBuffer(32, 8)
    require editor.renderUntilMatterHighlightingReady(buffer)
    let
      keyword = buffer.renderedLocation("proc")
      parameterless = buffer.renderedLocation("answer")
      explicit = buffer.renderedLocation("explicit")
    require keyword.column >= 0
    require parameterless.column >= 0
    require explicit.column >= 0
    check buffer.cell(parameterless.column, parameterless.row).style.fg ==
      buffer.cell(explicit.column, explicit.row).style.fg
    check buffer.cell(parameterless.column, parameterless.row).style.fg !=
      buffer.cell(keyword.column, keyword.row).style.fg

  test "HTML tags, attributes, strings and text differ in every bundled Moe theme":
    let
      root = createTempDir("kosmo-html-colors-", "")
      path = root / "preferences.html"
      source =
        "<nk-window id=\"workspace\">\n" &
        "<span class=\"muted\">Plain text</span>\n</nk-window>\n"
      editor = newKosmoEditor()
    writeFile(path, source)
    defer:
      editor.close()
      removeDir(root)
    require editor.openFile(path).loaded
    let themes = discoverContentThemes(installBundledContentThemes(root / "cache"))
    require themes.len == 26
    var buffer = newRenderBuffer(64, 8)
    for theme in themes:
      checkpoint(theme.name)
      require editor.applyMoeTheme(theme).applied
      require editor.renderUntilMatterHighlightingReady(buffer)
      var colors: seq[celinaColors.ColorValue]
      for needle in ["nk-window", "id", "workspace", "Plain text"]:
        let location = buffer.renderedLocation(needle)
        require location.column >= 0
        colors.add buffer.cell(location.column, location.row).style.fg
      for first in 0 ..< colors.len:
        for second in first + 1 ..< colors.len:
          check colors[first] != colors[second]
      let
        tag = buffer.renderedLocation("span")
        attribute = buffer.renderedLocation("class")
      require tag.column >= 0
      require attribute.column >= 0
      check buffer.cell(tag.column, tag.row).style.fg == colors[0]
      check buffer.cell(attribute.column, attribute.row).style.fg == colors[1]

  test "bundled grammar captures preserve pragma and string colors through workers":
    for (fileName, source, needles) in [
      (
        "pragma.c",
        "#pragma once\n#pragma mark - Section\n",
        @["pragma", "once", "Section"],
      ),
      (
        "pragma.cpp",
        "#pragma GCC diagnostic push\n",
        @["pragma", "GCC", "diagnostic", "push"],
      ),
      ("format.c", "printf(\"value %d\\n\", x);\n", @["value", "%d"]),
      ("format.go", "fmt.Printf(\"value %d\\n\", x)\n", @["value", "%d"]),
      ("regexp.js", "const pattern = /[a-z]\\d/;\n", @["/", "a-z"]),
      ("regexp.ts", "const pattern = /[a-z]\\d/;\n", @["/", "a-z"]),
      ("regexp.py", "pattern = r\"[a-z]+(?P<group>x)\"\n", @["a-z", "group", "x"]),
    ]:
      checkpoint(fileName)
      let cells = renderMoeFileAcross(fileName, source, needles)
      for cell in cells:
        check cell.style.fg == cells[0].style.fg

  test "Moe highlights NIF files using the bundled grammar":
    for fileName in ["matter.nif", "matter.NIF"]:
      checkDistinctHighlight(
        fileName, "(.nif27)\n(call write.1.sys \"Kosmo\" 42)\n", "Kosmo", "42"
      )
      checkDistinctHighlight(
        fileName, "(.nif27)\n(call write.1.sys \"Kosmo\" 42)\n", "call", "write.1.sys"
      )

  test "Moe highlights JavaScript files":
    checkDistinctHighlight("matter.js", "const answer = \"kosmo\";\n", "const", "kosmo")

  test "Moe highlights Python files":
    checkDistinctHighlight(
      "matter.py", "def answer():\n  return \"kosmo\"\n", "def", "kosmo"
    )

  test "Moe highlights Terraform HCL files":
    checkDistinctHighlight(
      "root.hcl",
      "# =============================================================================\n" &
        "# Root Terragrunt Configuration\n" &
        "# =============================================================================\n" &
        "# This is the root terragrunt.hcl that all environments include.\n" &
        "# It defines the common S3 backend pattern and generates the AWS provider block.\n" &
        "\n" & "terragrunt_version_constraint = \">= 1.1.2, < 2.0.0\"\n",
      "Root",
      "1.1.2",
    )

  test "Moe highlights Markdown headings and inline code":
    checkDistinctHighlight(
      "matter.md", "# Matter heading\nUse `kosmo` here.\n", "Matter heading", "Use"
    )
    checkDistinctHighlight(
      "matter.md", "# Matter heading\nUse `kosmo` here.\n", "Use", "kosmo"
    )

  test "Moe highlights Nim inside Markdown fences":
    checkDistinctHighlight(
      "matter.md", "```nim\nproc answer() =\n  let value = 42\n```\n", "proc", "answer"
    )

  test "Moe keeps Markdown highlighting after a long HTML line":
    let
      longHtml = "<div>" & "x".repeat(KosmoMatterMaximumLineBytes) & "</div>"
      source = "# Before\n" & longHtml & "\n# After\nNative Nim\n"
      buffer = renderMoeFile("matter.md", source, KosmoMatterMaximumLineBytes + 16, 8)
    let
      heading = buffer.renderedLocation("Before")
      body = buffer.renderedLocation("Native Nim")
      recovered = buffer.renderedLocation("After")
    require heading.column >= 0
    require body.column >= 0
    require recovered.column >= 0
    check buffer.cell(heading.column, heading.row).style.fg !=
      buffer.cell(body.column, body.row).style.fg
    check buffer.cell(recovered.column, recovered.row).style.fg !=
      buffer.cell(body.column, body.row).style.fg

  test "Moe resumes Markdown block highlighting after a list":
    let
      source =
        "# Before\n\n- first item\n- second item\n\n---\n\n## After list\nPlain body\n"
      buffer = renderMoeFile("matter.md", source, 48, 16)
      opening = buffer.renderedLocation("Before")
      closing = buffer.renderedLocation("After list")
      body = buffer.renderedLocation("Plain body")
    require opening.column >= 0
    require closing.column >= 0
    require body.column >= 0
    check buffer.cell(closing.column, closing.row).style.fg ==
      buffer.cell(opening.column, opening.row).style.fg
    check buffer.cell(closing.column, closing.row).style.fg !=
      buffer.cell(body.column, body.row).style.fg

  test "Moe preserves fenced Markdown backgrounds after Matter":
    let
      source = "# Heading\n```sh\necho $HOME\n```\n## After shell\nPlain body\n"
      buffer = renderMoeFile("matter.md", source, 48, 16)
      opening = buffer.renderedLocation("Heading")
      code = buffer.renderedLocation("echo $HOME")
      closing = buffer.renderedLocation("After shell")
      plain = buffer.renderedLocation("Plain body")
    require opening.column >= 0
    require code.column >= 0
    require closing.column >= 0
    require plain.column >= 0
    check buffer.cell(code.column, code.row).style.bg !=
      buffer.cell(plain.column, plain.row).style.bg
    check buffer.cell(buffer.width - 1, code.row).style.bg !=
      buffer.cell(buffer.width - 1, plain.row).style.bg
    check buffer.cell(closing.column, closing.row).style.fg ==
      buffer.cell(opening.column, opening.row).style.fg

  test "Markdown fence recovery matches the opening delimiter":
    let
      source = "# Before\n\n````text\n```\n~~~\n````\n## After fence\nPlain body\n"
      buffer = renderMoeFile("matter.md", source, 48, 16)
      opening = buffer.renderedLocation("Before")
      closing = buffer.renderedLocation("After fence")
      body = buffer.renderedLocation("Plain body")
    require opening.column >= 0
    require closing.column >= 0
    require body.column >= 0
    check buffer.cell(closing.column, closing.row).style.fg ==
      buffer.cell(opening.column, opening.row).style.fg
    check buffer.cell(closing.column, closing.row).style.fg !=
      buffer.cell(body.column, body.row).style.fg

  test "Moe completes Matter highlighting through the end of README":
    let
      source = readFile(RepositoryRoot / "README.md")
      rendered = renderMoeFileAcross(
        "README.md",
        source,
        [
          "## How it looks", "desktop GUI toolkit", "## Try Merenda",
          "## A few small apps", "### Hello, Merenda",
          "### A button that does something",
          "### A Markdown reader in a handful of lines",
          "### A table with model–view–presenter",
          "### Change a view's behavior with a protocol", "### Slide between panels",
          "## Kosmo", "## Explore more",
        ],
      )
    require rendered.len == 12
    for index in 2 ..< rendered.len:
      check rendered[index].style.fg != rendered[1].style.fg

  when KosmoMatterMaximumLineBytes > 128:
    test "Moe highlights the complete workflow YAML sequence":
      let source = readFile(RepositoryRoot / ".github/workflows/build-full.yml")
      let rendered = renderMoeFileAcross(
        "build-full.yml",
        source,
        ["on:", "jobs:", "runs-on:", "steps:", "uses:", "Compile Examples"],
      )
      require rendered.len == 6
      for index in 1 .. 4:
        check rendered[0].style.fg == rendered[index].style.fg
      check rendered[5].style.fg != rendered[0].style.fg

  test "Moe ends YAML block scalars on dedent":
    for indicator in [">-", "|", ">", "|+"]:
      let
        source =
          "jobs:\n  nimargs: " & indicator &
          "\n    --opt:none\n    -d:Example=96\n  # after scalar\n  steps:\n  - uses: actions/checkout@v5\n"
        rendered = renderMoeFileAcross(
          "build.yml", source, ["jobs:", "--opt:none", "steps:", "uses:"]
        )
      require rendered.len == 4
      check rendered[0].style.fg != rendered[1].style.fg
      check rendered[0].style.fg == rendered[2].style.fg
      check rendered[0].style.fg == rendered[3].style.fg

  test "Moe resumes YAML after dense GitHub Actions expressions":
    let
      source =
        "name: tests (${{ matrix.os }}, ${{ matrix.version }}, ${{ matrix.ui }})\n" &
        "timeout-minutes: 40\n" & "display: x11\n"
      rendered =
        renderMoeFileAcross("build.yml", source, ["name:", "timeout-minutes:", "x11"])
    require rendered.len == 3
    check rendered[1].style.fg != rendered[2].style.fg

  test "Moe resumes YAML after an over-limit mapping value":
    let
      source =
        "jobs:\n  steps:\n  - uses: action/example@v1\n" & "    key: " &
        "x".repeat(KosmoMatterMaximumLineBytes) &
        "\n\n  - name: After skipped value\n    timeout-minutes: 40\n"
      rendered = renderMoeFileAcross(
        "build.yml", source, ["After skipped value", "timeout-minutes:", "40"]
      )
    require rendered.len == 3
    check rendered[0].style.fg != rendered[1].style.fg
    check rendered[1].style.fg != rendered[2].style.fg

  test "Moe keeps Matter YAML highlighting after edit and save":
    let
      root = createTempDir("kosmo-moe-matter-", "")
      path = root / "build.yml"
      source = "jobs:\n  timeout-minutes: 40\n"
    writeFile(path, source)
    defer:
      removeFile(path)
      removeDir(root)

    let editor = newKosmoEditor()
    defer:
      editor.close()
    require editor.openFile(path).loaded

    var buffer = newRenderBuffer(48, 12)
    require editor.renderUntilMatterHighlightingReady(buffer)
    let initial = buffer.renderedLocation("jobs:")
    require initial.column >= 0
    let initialColor = buffer.cell(initial.column, initial.row).style.fg

    require editor.handleKey("i")
    require editor.handleTextInput("# touched\n")
    require editor.handleKey("Esc")
    require editor.renderUntilMatterHighlightingReady(buffer)
    let edited = buffer.renderedLocation("jobs:")
    require edited.column >= 0
    check buffer.cell(edited.column, edited.row).style.fg == initialColor

    require editor.save().saved
    require editor.renderUntilMatterHighlightingReady(buffer)
    let saved = buffer.renderedLocation("jobs:")
    require saved.column >= 0
    check buffer.cell(saved.column, saved.row).style.fg == initialColor

  test "Moe retains Matter colours while an edited snapshot is pending":
    let
      root = createTempDir("kosmo-moe-matter-", "")
      path = root / "pending.nim"
    writeFile(path, "proc answer = discard\n" & "# tail\n".repeat(256))
    defer:
      removeFile(path)
      removeDir(root)

    let editor = newKosmoEditor()
    defer:
      editor.close()
    require editor.openFile(path).loaded

    var buffer = newRenderBuffer(48, 12)
    require editor.renderUntilMatterHighlightingReady(buffer)
    let initial = buffer.renderedLocation("answer")
    require initial.column >= 0
    let initialColor = buffer.cell(initial.column, initial.row).style.fg

    # More than one batch is required, so the old projection must survive
    # while the newly edited version streams in.
    require editor.handleKey("i")
    require editor.handleTextInput(" ")
    require editor.handleKey("Esc")
    editor.render(buffer)
    require not editor.matterHighlightingReady()

    let retained = buffer.renderedLocation("answer")
    require retained.column >= 0
    check buffer.cell(retained.column, retained.row).style.fg == initialColor

    require editor.handleKey("i")
    require editor.handleTextInput("# touched\n")
    require editor.handleKey("Esc")
    editor.render(buffer)
    require not editor.matterHighlightingReady()

    let shifted = buffer.renderedLocation("answer")
    require shifted.column >= 0
    check buffer.cell(shifted.column, shifted.row).style.fg == initialColor

    require editor.renderUntilMatterHighlightingReady(buffer)

  test "Markdown fence backgrounds stay visible throughout edited Matter snapshots":
    let
      prefixLines = MatterHighlightBatchLines * 2
      root = createTempDir("kosmo-moe-fence-flicker-", "")
      path = root / "pending.md"
      source =
        "Plain prefix\n".repeat(prefixLines) & "```sh\necho stable\n\n```\nPlain tail\n" &
        "tail\n".repeat(256)
    writeFile(path, source)
    defer:
      removeFile(path)
      removeDir(root)
    let editor = newKosmoEditor()
    defer:
      editor.close()
    require editor.openFile(path).loaded
    # Observe fence shading independently of the cursor-line overlay.
    require editor.handleKey(":")
    require editor.handleTextInput("set nocursorline")
    require editor.handleKey("Enter")
    var buffer = newRenderBuffer(48, 16)
    require editor.renderUntilMatterHighlightingReady(buffer)
    require editor.revealLocation(prefixLines + 1, 0, true)
    editor.render(buffer)
    let
      initialCode = buffer.renderedLocation("stable")
      initialPlain = buffer.renderedLocation("Plain tail")
    require initialCode.column >= 0
    require initialPlain.column >= 0
    let
      codeBg = buffer.cell(buffer.width - 1, initialCode.row).style.bg
      plainBg = buffer.cell(buffer.width - 1, initialPlain.row).style.bg
    require codeBg != plainBg

    template checkBackgrounds() =
      block:
        let
          code = buffer.renderedLocation("stable")
          plain = buffer.renderedLocation("Plain tail")
        require code.column >= 0
        require plain.column >= 0
        check buffer.cell(code.column, code.row).style.bg == codeBg
        # Include the empty code row, both fences, and the trailing fill.
        for row in code.row - 1 .. plain.row - 1:
          check buffer.cell(buffer.width - 1, row).style.bg == codeBg
        check buffer.cell(plain.column, plain.row).style.bg == plainBg
        check buffer.cell(buffer.width - 1, plain.row).style.bg == plainBg

    template finishWithStableBackgrounds() =
      block:
        let deadline = getMonoTime() + initDuration(seconds = 60)
        while not editor.matterHighlightingReady() and getMonoTime() < deadline:
          editor.render(buffer)
          checkBackgrounds()
          sleep(1)
        require editor.matterHighlightingReady()
        editor.render(buffer)
        checkBackgrounds()

    # The block is beyond the first batch: check the frame before any new
    # results and every frame while the replacement prefix streams in.
    require editor.handleKey("i")
    require editor.handleTextInput(" ")
    editor.render(buffer)
    require not editor.matterHighlightingReady()
    checkBackgrounds()
    finishWithStableBackgrounds()

    require editor.handleTextInput("# inserted\n")
    editor.render(buffer)
    require not editor.matterHighlightingReady()
    checkBackgrounds()
    finishWithStableBackgrounds()

    require editor.handleKey("Esc")
    require editor.handleKey("u")
    editor.render(buffer)
    checkBackgrounds()
    finishWithStableBackgrounds()

    # Edits above the fence must shift its entire background with the text.
    require editor.revealLocation(0, 0, true)
    require editor.handleKey("i")
    require editor.handleTextInput("New prose\n")
    require editor.handleKey("Esc")
    require editor.revealLocation(prefixLines + 2, 0, true)
    editor.render(buffer)
    checkBackgrounds()
    finishWithStableBackgrounds()
    require editor.handleKey("u")
    require editor.revealLocation(prefixLines + 1, 0, true)
    editor.render(buffer)
    checkBackgrounds()
    finishWithStableBackgrounds()

    # Retained states are replaced when delimiters change. Removing the
    # closing fence extends the block into prose; undo restores the boundary.
    require editor.revealLocation(prefixLines + 3, 0, true)
    require editor.handleKey("d")
    require editor.handleKey("d")
    require editor.renderUntilMatterHighlightingReady(buffer)
    let extended = buffer.renderedLocation("Plain tail")
    require extended.column >= 0
    check buffer.cell(buffer.width - 1, extended.row).style.bg == codeBg
    require editor.handleKey("u")
    require editor.renderUntilMatterHighlightingReady(buffer)
    checkBackgrounds()

    require editor.revealLocation(prefixLines, 0, true)
    require editor.handleKey("d")
    require editor.handleKey("d")
    require editor.renderUntilMatterHighlightingReady(buffer)
    let unfenced = buffer.renderedLocation("stable")
    require unfenced.column >= 0
    check buffer.cell(unfenced.column, unfenced.row).style.bg == plainBg
    check buffer.cell(buffer.width - 1, unfenced.row).style.bg == plainBg

  test "Matter completion refreshes the retained editor grid":
    let
      root = createTempDir("kosmo-moe-matter-view-", "")
      path = root / "delayed.yml"
    writeFile(path, "jobs:\n  runs-on: ubuntu-latest\n")
    defer:
      removeFile(path)
      removeDir(root)

    discard drainMainThreadWork()
    let
      editor = newKosmoEditor()
      view = newKosmoEditorView(editor)
    defer:
      editor.close()
    view.frame = rect(0, 0, 640, 240)
    require view.openFile(path)

    let location = nimkit.MonoTextView(view).renderedLocation("jobs:")
    require location.column >= 0
    let sentinel = nimkit.initMonoTextCell(
      "!", foregroundColor = nimkit.color(1.0, 0.0, 1.0, 1.0), hasForegroundColor = true
    )
    view.setCell(location.row, location.column, sentinel)

    let deadline = getMonoTime() + initDuration(seconds = 5)
    while view.cellAt(location.row, location.column).text == "!" and
        getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      if hasPendingMainThreadWork():
        discard drainMainThreadWork()
      sleep(1)
    let refreshed = view.cellAt(location.row, location.column)
    require refreshed.text == "j"
    check refreshed.foregroundColor != sentinel.foregroundColor
    check editor.matterHighlightingReady()

  test "application frames finish multiple Matter batches in a retained grid":
    let
      root = createTempDir("kosmo-moe-matter-frames-", "")
      path = root / "batched.nif"
      lastLine = MatterHighlightBatchLines * 2 + 1
    writeFile(path, "\n".repeat(lastLine) & "(call tail.1.sys \"Kosmo\" 42)\n")
    defer:
      removeFile(path)
      removeDir(root)

    let
      app = newApplication("Kosmo Matter Frame Test")
      editor = newKosmoEditor()
      view = newKosmoEditorView(editor)
      spy = MatterBatchSpy()
    defer:
      editor.close()
    connect(
      editor.matterHighlightingController(),
      matterHighlightCompleted,
      spy,
      MatterBatchSpy.rememberMatterBatch(),
    )
    view.frame = rect(0, 0, 640, 240)
    require view.openFile(path)
    require editor.revealLocation(lastLine, 0, true)
    view.refresh()
    let
      tag = nimkit.MonoTextView(view).renderedLocation("call")
      symbol = nimkit.MonoTextView(view).renderedLocation("tail.1.sys")
    require tag.column >= 0
    require symbol.column >= 0
    require spy.batches == 0

    template tailHighlighted(): bool =
      view.cellAt(tag.row, tag.column).foregroundColor !=
        view.cellAt(symbol.row, symbol.column).foregroundColor

    require not tailHighlighted()
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while not tailHighlighted() and getMonoTime() < deadline:
      discard app.runForFrames(1)
      sleep(1)
    check tailHighlighted()
    check spy.batches >= 3

  test "queued Matter refresh retains a released editor view":
    let
      root = createTempDir("kosmo-moe-matter-lifetime-", "")
      path = root / "released.yml"
    writeFile(path, "jobs:\n  runs-on: ubuntu-latest\n")
    defer:
      removeFile(path)
      removeDir(root)

    discard drainMainThreadWork()
    let editor = newKosmoEditor()
    defer:
      editor.close()
    var view = newKosmoEditorView(editor)
    view.frame = rect(0, 0, 640, 240)
    require view.openFile(path)

    let deadline = getMonoTime() + initDuration(seconds = 5)
    while not hasPendingMainThreadWork() and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      sleep(1)
    require hasPendingMainThreadWork()
    view = nil
    check drainMainThreadWork() > 0
    check editor.matterHighlightingReady()

  when KosmoMatterMaximumLineBytes > 128:
    test "Matter supplies fenced backgrounds before native parsing reaches EOF":
      let
        prefixLines = 2050
        source = "plain\n".repeat(prefixLines) & "```sh\necho ready\n```\nPlain tail\n"
        root = createTempDir("kosmo-moe-matter-large-", "")
        path = root / "large.md"
      writeFile(path, source)
      defer:
        removeFile(path)
        removeDir(root)

      let editor = newKosmoEditor()
      defer:
        editor.close()
      require editor.openFile(path).loaded
      var buffer = newRenderBuffer(48, 12)
      editor.render(buffer)

      let deadline = getMonoTime() + initDuration(seconds = 60)
      while not editor.matterHighlightingReady() and getMonoTime() < deadline:
        sleep(1)
      require editor.matterHighlightingReady()
      require editor.revealLocation(prefixLines + 1, 0, true)
      editor.render(buffer)
      let
        code = buffer.renderedLocation("echo ready")
        plain = buffer.renderedLocation("Plain tail")
      require code.column >= 0
      require plain.column >= 0
      check buffer.cell(buffer.width - 1, code.row).style.bg !=
        buffer.cell(buffer.width - 1, plain.row).style.bg

  test "Moe covers long UTF-8 lines and resumes Markdown highlighting":
    let
      longLine =
        "# " & "é".repeat(KosmoMatterMaximumLineBytes div "é".len + 1) & " END"
      buffer = renderMoeFile(
        "long.md", longLine & "\n# Recovered\nPlain body\n", longLine.runeLen + 8, 8
      )
      first = buffer.renderedLocation("é")
      last = buffer.renderedLocation("END")
      heading = buffer.renderedLocation("Recovered")
      body = buffer.renderedLocation("Plain body")
    require first.column >= 0
    require last.column >= 0
    require heading.column >= 0
    require body.column >= 0
    check buffer.cell(first.column, first.row).style.fg ==
      buffer.cell(body.column, body.row).style.fg
    check buffer.cell(last.column, last.row).style.fg ==
      buffer.cell(body.column, body.row).style.fg
    check buffer.cell(heading.column, heading.row).style.fg !=
      buffer.cell(body.column, body.row).style.fg

  test "Moe preserves fenced state across an over-limit line":
    let
      longCode = "x".repeat(KosmoMatterMaximumLineBytes + 1)
      source =
        "# Before\n```sh\n" & longCode & "\necho after\n```\n## After\nPlain body\n"
      buffer =
        renderMoeFile("long-fence.md", source, KosmoMatterMaximumLineBytes + 16, 12)
      before = buffer.renderedLocation("Before")
      longLine = buffer.renderedLocation(longCode)
      code = buffer.renderedLocation("echo after")
      after = buffer.renderedLocation("After")
      body = buffer.renderedLocation("Plain body")
    require before.column >= 0
    require longLine.column >= 0
    require code.column >= 0
    require after.column >= 0
    require body.column >= 0
    check buffer.cell(buffer.width - 1, longLine.row).style.bg !=
      buffer.cell(buffer.width - 1, body.row).style.bg
    check buffer.cell(buffer.width - 1, code.row).style.bg !=
      buffer.cell(buffer.width - 1, body.row).style.bg
    check buffer.cell(after.column, after.row).style.fg ==
      buffer.cell(before.column, before.row).style.fg
    check buffer.cell(after.column, after.row).style.fg !=
      buffer.cell(body.column, body.row).style.fg

  test "queued Matter refresh is cancelled when a workspace closes":
    let
      root = createTempDir("kosmo-moe-matter-close-", "")
      path = root / "closing.yml"
      frontend = newKosmoApplication(
        newApplication("Kosmo Matter Close Test"), root, monitorsGitStatus = false
      )
      view = frontend.editorView
    writeFile(path, "jobs:\n  runs-on: ubuntu-latest\n")
    defer:
      frontend.close()
      removeFile(path)
      removeDir(root)

    discard drainMainThreadWork()
    view.frame = rect(0, 0, 640, 240)
    require view.openFile(path)
    let location = nimkit.MonoTextView(view).renderedLocation("jobs:")
    require location.column >= 0

    let deadline = getMonoTime() + initDuration(seconds = 5)
    while not hasPendingMainThreadWork() and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      sleep(1)
    require hasPendingMainThreadWork()

    let sentinel = nimkit.initMonoTextCell(
      "!", foregroundColor = nimkit.color(1.0, 0.0, 1.0, 1.0), hasForegroundColor = true
    )
    view.setCell(location.row, location.column, sentinel)
    frontend.close()
    check drainMainThreadWork() > 0
    check view.cellAt(location.row, location.column).text == "!"

  test "Markdown previews use Matter for fenced code":
    let frontend = newKosmoApplication(
      newApplication("Kosmo Matter Highlighting Test"), monitorsGitStatus = false
    )
    defer:
      frontend.close()

    let preview = frontend.editorPane.markdownView
    preview.markdown = "```go\nfunc main() {}\n```"
    require preview.waitForMarkdownParsing()
    require preview.waitForMarkdownRendering()
    let funcIndex = preview.textStorage().stringValue().runeIndexOf("func")
    require funcIndex >= 0
    check preview.textStorage().attributesAt(funcIndex).foregroundColor ==
      preview.markdownStyle().syntaxTokenColors[stcKeyword]
