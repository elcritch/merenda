## A compact document tree shared by HTML and Markdown views.
##
## A `DocTree` is a list of immutable chunks. Each chunk stores its nodes as
## 16-byte values in preorder, with a side table of attributes and one text
## buffer, so a document costs a few allocations per chunk rather than several
## per node. Chunks are shared by reference count, so the parse worker, the UI
## thread and the highlighter can hold the same chunk without copying it.
##
## A node's subtree is the `span` nodes starting at it: its first child is the
## next node, and each child's next sibling follows that child's subtree.
## See `docs/doctree.md` for an illustrated walkthrough.

import std/[hashes, options, strutils, unicode]

import thetos/[box, immstr, measuredvec, triemap]

export box, immstr, measuredvec, triemap

type
  DocKind* = enum ## The element vocabulary, after HTML.
    # Blocks
    dkParagraph
    dkHeading
    dkBlockquote
    dkList
    dkListItem
    dkDefinitionList
    dkTerm
    dkDefinition
    dkCodeBlock
    dkThematicBreak
    dkTable
    dkTableHead
    dkTableBody
    dkRow
    dkCell
    dkFigure
    dkCaption
    dkDetails
    dkSummary
    dkDivision
    dkHtmlBlock ## Raw HTML from Markdown, kept as its text child.
    dkFrontMatter
    # Inlines
    dkText
    dkSoftBreak
    dkHardBreak
    dkLink
    dkEmphasis
    dkStrong
    dkCode
    dkStrike
    dkInsert
    dkMark
    dkSubscript
    dkSuperscript
    dkKeyboard
    dkImage
    dkHtml ## Inline raw HTML from Markdown, kept as its text child.
    dkSpan
    dkSmall ## Small print or a side comment.
    # Elements kept by name, rendered as their contents.
    dkUnknown

  DocFlag* = enum
    dfOrdered ## An ordered list.
    dfLoose ## A list whose items are separated by blank lines.
    dfHeaderCell ## A table header cell.
    dfHasAttrs ## The node has entries in the attribute table.
    dfContinued ## The node continues an element from the previous chunk.
    dfPreformatted ## Whitespace inside is kept as written.
    dfWrapPreformatted ## HTML preformatted blocks wrap to the document width.

  DocNode* = object ## One element or text run. 16 bytes.
    kind*: DocKind
    flags*: set[DocFlag]
    extra*: uint16 ## By kind: heading level, cell alignment, list start, task state.
    span*: uint32 ## Nodes in this subtree, including this one.
    textStart*, textLen*: uint32 ## Byte range in the chunk's text.

  DocAttrKey* = enum
    dakId
    dakClass
    dakHref
    dakTitle
    dakSrc
    dakAlt
    dakWidth
    dakHeight
    dakLanguage
    dakStart
    dakTagName
    dakOther ## Named by the attribute's `name` atom.

  DocAttrValue* = enum
    davText ## `valueStart`/`valueLen` is a byte range in the chunk's text.
    davAtom ## `valueStart` indexes the chunk's atoms.

  DocAttr* = object ## One attribute of one node. 16 bytes.
    node*: uint32
    key*: DocAttrKey
    value*: DocAttrValue
    name*: uint16 ## The atom naming a `dakOther` attribute; 0 otherwise.
    valueStart*, valueLen*: uint32

  DocAlignment* = enum
    daNone
    daLeft
    daCenter
    daRight

  DocTaskState* = enum
    dtsNone
    dtsOpen
    dtsDone
    dtsPartial

  DocChunkData* = object
    id*: uint32 ## Stable while the chunk lives; positions name chunks by id.
    nodes*: seq[DocNode]
    attrs*: seq[DocAttr] ## Sorted by node.
    atoms*: seq[ImmStr] ## Interned strings; atom 0 is empty.
    text*: string
    sourceLen*: uint32 ## Bytes of source this chunk was built from.
    digest*: uint64 ## Content hash, for render caches.
    restartable*: bool ## Parsing can restart at this chunk's start.
    linkLabels*: seq[ImmStr] ## Reference labels used here, normalized and sorted.

  DocChunk* = object ## An immutable chunk. Copies share it; reading needs no lock.
    storage: Box[DocChunkData]

  DocChunkSize* = object
    ## How much of the document a chunk covers; `DocTree` keeps running totals.
    source*: int ## Bytes of source.
    text*: int ## Bytes of text.
    nodes*: int

  DocPos* = object ## A node, named by its chunk's id and its index there.
    chunk*: uint32
    node*: uint32

  DocTree* = object
    chunks*: MeasuredVec[DocChunk, DocChunkSize]
    anchors*: TrieMap[ImmStr, DocPos] ## Element ids; the first occurrence wins.
    generation*: uint64

  DocTreeError* = object of ValueError ## A chunk's spans are inconsistent.

const
  BlockKinds* = {dkParagraph .. dkFrontMatter}
  InlineKinds* = {dkText .. dkSmall}
  LeafKinds* = {dkText, dkSoftBreak, dkHardBreak, dkThematicBreak, dkImage}

static:
  doAssert sizeof(DocKind) == 1
  doAssert sizeof(set[DocFlag]) == 1
  doAssert sizeof(DocNode) == 16
  doAssert offsetOf(DocNode, span) == 4
  doAssert offsetOf(DocNode, textStart) == 8
  doAssert sizeof(DocAttr) == 16
  doAssert offsetOf(DocAttr, valueStart) == 8

proc initDocChunk*(data: sink DocChunkData): DocChunk =
  ## Freeze chunk data. `DocBuilder` makes chunks; this is for tools and tests.
  DocChunk(storage: box(data))

proc isEmpty*(chunk: DocChunk): bool {.inline.} =
  chunk.storage.isEmpty

proc data*(chunk: DocChunk): lent DocChunkData {.inline.} =
  ## The chunk's contents. Raises `ValueError` for an empty chunk.
  chunk.storage[]

proc id*(chunk: DocChunk): uint32 {.inline.} =
  chunk.storage[].id

proc len*(chunk: DocChunk): int {.inline.} =
  ## The number of nodes.
  if chunk.storage.isEmpty:
    0
  else:
    chunk.storage.unsafeGet().nodes.len

proc `[]`*(chunk: DocChunk, index: int): lent DocNode {.inline.} =
  chunk.storage[].nodes[index]

proc sameChunk*(a, b: DocChunk): bool {.inline.} =
  ## Whether `a` and `b` share storage, not only content.
  sameBox(a.storage, b.storage)

proc `+`*(a, b: DocChunkSize): DocChunkSize =
  DocChunkSize(
    source: a.source + b.source, text: a.text + b.text, nodes: a.nodes + b.nodes
  )

proc measure*(chunk: DocChunk): DocChunkSize =
  ## The chunk's share of the document, for the running totals of `DocTree`.
  if chunk.storage.isEmpty:
    return
  DocChunkSize(
    source: int(chunk.storage.unsafeGet().sourceLen),
    text: chunk.storage.unsafeGet().text.len,
    nodes: chunk.storage.unsafeGet().nodes.len,
  )

template textOf*(chunk: DocChunk, node: DocNode): untyped =
  ## The node's text as an `openArray[char]`, without copying.
  toOpenArray(
    chunk.storage[].text, int(node.textStart), int(node.textStart + node.textLen) - 1
  )

proc text*(chunk: DocChunk, node: DocNode): string =
  ## A copy of the node's text.
  result = newString(int(node.textLen))
  if node.textLen > 0:
    copyMem(
      addr result[0], unsafeAddr chunk.storage[].text[int(node.textStart)], result.len
    )

proc atom*(chunk: DocChunk, index: int): lent ImmStr {.inline.} =
  chunk.storage[].atoms[index]

proc checkedEnd(chunk: DocChunk, index, limit: int): int =
  let span = int(chunk[index].span)
  result = index + span
  if span < 1 or result > limit:
    raise newException(
      DocTreeError, "node " & $index & " has span " & $span & " beyond " & $limit
    )

proc subtreeEnd*(chunk: DocChunk, index: int): int =
  ## The index after the node's subtree.
  chunk.checkedEnd(index, chunk.len)

proc innerText*(chunk: DocChunk, index: int): string =
  ## The text inside a node, with line breaks as newlines.
  for descendant in index ..< chunk.subtreeEnd(index):
    case chunk[descendant].kind
    of dkText:
      result.add chunk.text(chunk[descendant])
    of dkSoftBreak, dkHardBreak:
      result.add '\n'
    else:
      discard

iterator children*(chunk: DocChunk, parent: int): int =
  ## The indexes of the node's direct children. Raises `DocTreeError` when a
  ## span leaves its parent.
  let parentEnd = chunk.subtreeEnd(parent)
  var child = parent + 1
  while child < parentEnd:
    let next = chunk.checkedEnd(child, parentEnd)
    yield child
    child = next

iterator roots*(chunk: DocChunk): int =
  ## The indexes of the chunk's top-level nodes.
  let count = chunk.len
  var index = 0
  while index < count:
    let next = chunk.checkedEnd(index, count)
    yield index
    index = next

proc validate*(chunk: DocChunk) =
  ## Raise `DocTreeError` unless every span nests inside its parent.
  var stack: seq[int] ## Subtree ends of the open ancestors.
  for index in 0 ..< chunk.len:
    while stack.len > 0 and index >= stack[^1]:
      discard stack.pop()
    let limit =
      if stack.len > 0:
        stack[^1]
      else:
        chunk.len
    stack.add chunk.checkedEnd(index, limit)

proc firstAttr(chunk: DocChunk, node: int): int =
  ## The first attribute index whose node is at least `node`.
  var
    low = 0
    high = chunk.storage[].attrs.len
  while low < high:
    let middle = (low + high) div 2
    if int(chunk.storage[].attrs[middle].node) < node:
      low = middle + 1
    else:
      high = middle
  low

iterator attrs*(chunk: DocChunk, node: int): lent DocAttr =
  ## The node's attributes.
  if dfHasAttrs in chunk[node].flags:
    let count = chunk.storage[].attrs.len
    var index = chunk.firstAttr(node)
    while index < count and int(chunk.storage[].attrs[index].node) == node:
      yield chunk.storage[].attrs[index]
      inc index

proc attrValue*(chunk: DocChunk, attr: DocAttr): string =
  ## The attribute's value as a string.
  case attr.value
  of davText:
    result = chunk.text(DocNode(textStart: attr.valueStart, textLen: attr.valueLen))
  of davAtom:
    result = $chunk.atom(int(attr.valueStart))

proc attrName*(chunk: DocChunk, attr: DocAttr): string =
  ## The attribute's HTML name.
  case attr.key
  of dakOther:
    $chunk.atom(int(attr.name))
  of dakTagName:
    "tag"
  of dakLanguage:
    "data-language"
  else:
    ($attr.key)[3 .. ^1].toLowerAscii()

proc hasAttr*(chunk: DocChunk, node: int, key: DocAttrKey): bool =
  for attr in chunk.attrs(node):
    if attr.key == key:
      return true

proc attr*(chunk: DocChunk, node: int, key: DocAttrKey): string =
  ## The node's attribute value, or "" when it has none.
  for attr in chunk.attrs(node):
    if attr.key == key:
      return chunk.attrValue(attr)

proc attr*(chunk: DocChunk, node: int, name: string): string =
  ## The value of the node's `dakOther` attribute called `name`, or "".
  for attr in chunk.attrs(node):
    if attr.key == dakOther and chunk.atom(int(attr.name)) == name:
      return chunk.attrValue(attr)

proc listStart*(chunk: DocChunk, node: int): int =
  ## The first item number of an ordered list.
  let start = chunk.attr(node, dakStart)
  if start.len > 0:
    try:
      return parseInt(start)
    except ValueError:
      discard
  int(chunk[node].extra)

proc alignment*(node: DocNode): DocAlignment =
  ## A table cell's alignment.
  if node.extra <= uint16(high(DocAlignment)):
    DocAlignment(node.extra)
  else:
    daNone

proc taskState*(node: DocNode): DocTaskState =
  ## A list item's task checkbox.
  if node.extra <= uint16(high(DocTaskState)):
    DocTaskState(node.extra)
  else:
    dtsNone

proc hash*(position: DocPos): Hash =
  hash((position.chunk, position.node))

proc len*(tree: DocTree): int {.inline.} =
  ## The number of chunks.
  tree.chunks.len

proc `[]`*(tree: DocTree, index: int): lent DocChunk {.inline.} =
  tree.chunks[index]

proc chunkIndex*(tree: DocTree, id: uint32): int =
  ## The index of the chunk with `id`, or -1.
  for index, chunk in tree.chunks.pairs:
    if chunk.id == id:
      return index
  -1

proc anchor*(tree: DocTree, id: string): Option[DocPos] =
  ## Where the element with `id` is.
  tree.anchors.get(id)

proc sourceOffset*(tree: DocTree, index: int): int =
  ## The source offset where the chunk at `index` starts. O(log n).
  tree.chunks.sumBefore(index).source

proc chunkAtSource*(tree: DocTree, offset: int): tuple[index, start: int] =
  ## The chunk holding source byte `offset`, and the offset where it starts.
  ## Past the end, the index is the number of chunks. O(log n).
  let found = tree.chunks.seek(
    proc(sum: DocChunkSize): bool =
      sum.source > offset
  )
  (found.index, found.before.source)

proc normalizeLinkLabel*(label: openArray[char]): string =
  ## CommonMark's label matching form: trimmed, inner whitespace collapsed,
  ## case folded. `ß` folds to `ss`, so `ẞ` matches `SS`.
  var
    space = false
    index = 0
  while index < label.len:
    let character = label[index]
    if character in Whitespace:
      space = result.len > 0
      inc index
      continue
    if space:
      result.add ' '
      space = false
    if ord(character) < 0x80:
      result.add toLowerAscii(character)
      inc index
    else:
      var rune: Rune
      fastRuneAt(label, index, rune, true)
      let lower = unicode.toLower(rune)
      if lower == Rune(0xDF):
        result.add "ss"
      else:
        result.add lower

proc outlineNode(chunk: DocChunk, index: int, output: var string) =
  let node = chunk[index]
  if node.kind == dkText:
    output.addQuoted chunk.text(node)
    return
  output.add '('
  if dfContinued in node.flags:
    output.add '+'
  output.add ($node.kind)[2 .. ^1].toLowerAscii()
  case node.kind
  of dkHeading:
    output.add $node.extra
  of dkList:
    if dfOrdered in node.flags:
      output.add "#" & $chunk.listStart(index)
  else:
    discard
  for attr in chunk.attrs(index):
    output.add " " & chunk.attrName(attr) & "="
    output.addQuoted chunk.attrValue(attr)
  for child in chunk.children(index):
    output.add ' '
    chunk.outlineNode(child, output)
  output.add ')'

proc outline*(chunk: DocChunk): string =
  ## A compact S-expression of the chunk, for tests and debugging.
  ## Continued nodes are marked `+`.
  for index in chunk.roots:
    if result.len > 0:
      result.add ' '
    chunk.outlineNode(index, result)

proc outline*(tree: DocTree): string =
  ## The outlines of all chunks, separated by ` | `.
  for chunk in tree.chunks.items:
    if result.len > 0:
      result.add " | "
    result.add chunk.outline()

proc digestOf*(data: DocChunkData): uint64 =
  ## A hash of the chunk's nodes, attributes and text.
  var h: Hash = 0
  h = h !& hash(data.text)
  if data.nodes.len > 0:
    h = h !& hashData(unsafeAddr data.nodes[0], data.nodes.len * sizeof(DocNode))
  if data.attrs.len > 0:
    h = h !& hashData(unsafeAddr data.attrs[0], data.attrs.len * sizeof(DocAttr))
  for atom in data.atoms:
    h = h !& hash(atom)
  cast[uint64](!$h)
