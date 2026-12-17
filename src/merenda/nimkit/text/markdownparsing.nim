## Parse Markdown or HTML structure first, then stream bounded code-color batches.

import std/[strutils, tables]

import sigils/[core, threads]
import ../../foundation/backgroundworkers
import ./doctrees/[doctree, htmlparsing, markdowntrees]
import ./[markdownmermaid, matterhighlighting, syntaxhighlighting, texttypes]

export doctree, markdowntrees

type
  DocumentSyntax* = enum ## The source language a document view parses.
    dsMarkdown ## CommonMark, optionally with GitHub extensions.
    dsHtml ## HTML pages and fragments.

  MarkdownCodeSource* = tuple[source, language: string]

  MarkdownTree* = ref object
    ## A parsed document and what the worker prepared for it. It does not
    ## change after the worker hands it over, so views can share it.
    document*: DocTree
    codeIndices*: Table[DocPos, int] ## Each code block's highlight index.
    inlineHighlights*: Table[DocPos, seq[SyntaxTokenSpan]]
    mermaidSvgs*: Table[DocPos, string] ## Each rendered Mermaid block's SVG.

  MarkdownParseResult* = object
    generation*: uint64
    tree*: MarkdownTree
    workerThreadId*: int
    errorMessage*: string
    codeCount*: int

  MarkdownHighlightBatch* = object
    generation*: uint64
    codeIndex*: int
    range*: TextRange
    spans*: seq[SyntaxTokenSpan]
    finished*: bool

  MarkdownParseWorker* = ref object of AgentActor
    generation: uint64
    codes: seq[MarkdownCodeSource]
    codeIndex: int
    codeStarted: bool
    highlightJob: MatterHighlightJob
    grammars: MatterGrammarCache
    inlineCache: Table[MarkdownCodeSource, seq[SyntaxTokenSpan]]

const PreformattedTabWidth = 8 ## Browsers' default `tab-size`.

func normalizedPreformatted*(text: string): string =
  ## HTML preformatted text as a reader should see it: tabs expanded, blank
  ## lines at either end and trailing spaces dropped, and the indentation
  ## every line shares removed. Blank lines and indentation inside are kept.
  var lines: seq[string]
  for line in text.splitLines():
    var expanded = ""
    for character in line:
      if character == '\t':
        expanded.add ' '.repeat(
          PreformattedTabWidth - expanded.len mod PreformattedTabWidth
        )
      else:
        expanded.add character
    lines.add expanded.strip(leading = false)
  var
    first = 0
    last = lines.high
  while first <= last and lines[first].len == 0:
    inc first
  while last >= first and lines[last].len == 0:
    dec last
  var indent = int.high
  for index in first .. last:
    if lines[index].len > 0:
      indent = min(indent, lines[index].len - lines[index].strip(trailing = false).len)
  for index in first .. last:
    if index > first:
      result.add '\n'
    result.add lines[index].substr(min(indent, lines[index].len))

proc codeBlockSource*(chunk: DocChunk, index: int): string =
  ## The text a code block renders and highlights. HTML preformatted text is
  ## normalized; Markdown code keeps its text apart from edge newlines.
  result = chunk.innerText(index)
  result = (
    if dfWrapPreformatted in chunk[index].flags: result.normalizedPreformatted()
    else: result.strip(chars = {'\n'})
  )

proc inlineLanguage*(chunk: DocChunk, index: int): string =
  ## Only flatten a single text run. HTML code elements can have nested links.
  if chunk[index].kind == dkCode and dfHasAttrs in chunk[index].flags and
      chunk.subtreeEnd(index) == index + 2 and chunk[index + 1].kind == dkText:
    result = chunk.attr(index, dakLanguage)

proc collectInlineCode(
    worker: MarkdownParseWorker, tree: MarkdownTree, chunk: DocChunk, index: int
) =
  # Inline tokens belong to the surrounding paragraph. Prepare them together
  # so each snippet doesn't need its own worker round trip and re-render.
  let language = chunk.inlineLanguage(index)
  if language.len == 0:
    return
  let key = (source: chunk.text(chunk[index + 1]), language: language)
  if key.source.len > NimkitMatterMaximumLineBytes or '\n' in key.source:
    return
  if key notin worker.inlineCache:
    if worker.inlineCache.len >= 1024:
      worker.inlineCache.clear()
    try:
      var job = worker.grammars.initMatterHighlightJob(key.source, language)
      worker.inlineCache[key] = job.nextMatterHighlightBatch().spans
    except CatchableError:
      worker.inlineCache[key] = @[]
  let pos = DocPos(chunk: chunk.id, node: uint32(index))
  tree.inlineHighlights[pos] = worker.inlineCache[key]

proc collectCode(tree: MarkdownTree, worker: MarkdownParseWorker) =
  ## Number the code blocks for highlighting, sharing one number between
  ## blocks with the same source and language.
  var seen: Table[MarkdownCodeSource, int]
  for chunkIndex in 0 ..< tree.document.len:
    let chunk = tree.document[chunkIndex]
    for index in 0 ..< chunk.len:
      if chunk[index].kind == dkCode:
        worker.collectInlineCode(tree, chunk, index)
      if chunk[index].kind != dkCodeBlock:
        continue
      let key =
        (source: chunk.codeBlockSource(index), language: chunk.attr(index, dakLanguage))
      var codeIndex = seen.getOrDefault(key, -1)
      if codeIndex < 0:
        codeIndex = worker.codes.len
        seen[key] = codeIndex
        worker.codes.add key
      tree.codeIndices[DocPos(chunk: chunk.id, node: uint32(index))] = codeIndex

proc markdownTreePayload*(tree: MarkdownTree): uint64 =
  ## The bytes a parsed document holds, not counting allocator capacity.
  if tree.isNil:
    return
  result = uint64(sizeof(tree[]))
  for chunkIndex in 0 ..< tree.document.len:
    let data {.cursor.} = tree.document[chunkIndex].data
    result +=
      uint64(
        sizeof(DocChunkData) + data.nodes.len * sizeof(DocNode) +
          data.attrs.len * sizeof(DocAttr) + data.text.len
      )
    for atom in data.atoms:
      result += uint64(sizeof(ImmStr) + atom.len)
    for label in data.linkLabels:
      result += uint64(sizeof(ImmStr) + label.len)
  result += uint64(tree.codeIndices.len * (sizeof(DocPos) + sizeof(int)))
  for spans in tree.inlineHighlights.values:
    result +=
      uint64(sizeof(DocPos) + sizeof(spans) + spans.len * sizeof(SyntaxTokenSpan))
  for svg in tree.mermaidSvgs.values:
    result += uint64(sizeof(DocPos) + sizeof(string) + svg.len)

proc requestMarkdownParse*(
  worker: AgentProxy[MarkdownParseWorker],
  generation: uint64,
  source: string,
  syntax: DocumentSyntax,
  options: MarkdownOptions,
  highlightMatter, prepareMermaid: bool,
  grammarSources: seq[MatterGrammarSource],
) {.signal.}

proc markdownParseFinished*(
  worker: MarkdownParseWorker, parseResult: sink MarkdownParseResult
) {.signal.}

proc continueMarkdownHighlight*(
  worker: AgentProxy[MarkdownParseWorker], generation: uint64
) {.signal.}

proc cancelMarkdownHighlight*(
  worker: AgentProxy[MarkdownParseWorker], generation: uint64
) {.signal.}

proc markdownHighlightReady*(
  worker: MarkdownParseWorker, batch: sink MarkdownHighlightBatch
) {.signal.}

proc markdownHighlightCancelled*(
  worker: MarkdownParseWorker, generation: uint64
) {.signal.}

proc cancelMarkdownHighlight(worker: MarkdownParseWorker, generation: uint64) {.slot.} =
  if worker.generation == generation:
    worker.codes.setLen(0)
    worker.highlightJob = default(MatterHighlightJob)
    worker.codeStarted = false
  emit worker.markdownHighlightCancelled(generation)

proc continueMarkdownHighlight(
    worker: MarkdownParseWorker, generation: uint64
) {.slot.} =
  if generation != worker.generation or worker.codeIndex >= worker.codes.len:
    return
  var batch =
    MarkdownHighlightBatch(generation: generation, codeIndex: worker.codeIndex)
  var codeFinished = false
  try:
    if not worker.codeStarted:
      worker.highlightJob = worker.grammars.initMatterHighlightJob(
        move worker.codes[worker.codeIndex].source,
        worker.codes[worker.codeIndex].language,
      )
      worker.codes[worker.codeIndex] = default(MarkdownCodeSource)
      worker.codeStarted = true
    var parsed = worker.highlightJob.nextMatterHighlightBatch()
    batch.range = parsed.range
    batch.spans = move parsed.spans
    codeFinished = parsed.completed
  except CatchableError:
    # Keep the parsed document even if a code grammar fails.
    codeFinished = true
  if codeFinished:
    worker.codes[worker.codeIndex] = default(MarkdownCodeSource)
    inc worker.codeIndex
    worker.codeStarted = false
    worker.highlightJob = default(MatterHighlightJob)
  batch.finished = worker.codeIndex >= worker.codes.len
  if batch.finished:
    worker.codes.setLen(0)
  emit worker.markdownHighlightReady(move batch)

proc requestMarkdownParse(
    worker: MarkdownParseWorker,
    generation: uint64,
    source: string,
    syntax: DocumentSyntax,
    options: MarkdownOptions,
    highlightMatter, prepareMermaid: bool,
    grammarSources: seq[MatterGrammarSource],
) {.slot.} =
  worker.cancelMarkdownHighlight(worker.generation)
  if worker.grammars.setGrammarSources(grammarSources):
    worker.inlineCache.clear()
  worker.generation = generation
  worker.codeIndex = 0
  var parseResult =
    MarkdownParseResult(generation: generation, workerThreadId: getThreadId())
  try:
    let document =
      case syntax
      of dsMarkdown:
        parseMarkdownTree(source, options)
      of dsHtml:
        parseHtmlTree(source)
    let tree = MarkdownTree(document: document)
    when MarkdownMermaidEnabled:
      if prepareMermaid:
        tree.mermaidSvgs = tree.document.renderMermaidDiagrams()
    if highlightMatter:
      tree.collectCode(worker)
      parseResult.codeCount = worker.codes.len
    parseResult.tree = tree
  except CatchableError as error:
    worker.codes.setLen(0)
    parseResult.errorMessage = error.msg
  # The worker built the tree and keeps no references to it after this
  # signal. Transfer that ownership back to the view thread.
  emit worker.markdownParseFinished(move parseResult)

proc newMarkdownParseWorker*(): AgentProxy[MarkdownParseWorker] =
  var worker = MarkdownParseWorker()
  result = worker.moveToThread(backgroundWorkerPool())
  connectThreaded(result, requestMarkdownParse, result, requestMarkdownParse)
  connectThreaded(result, continueMarkdownHighlight, result, continueMarkdownHighlight)
  connectThreaded(result, cancelMarkdownHighlight, result, cancelMarkdownHighlight)

var markdownWorkerLifetime {.used.}: BackgroundWorkerLifetime
