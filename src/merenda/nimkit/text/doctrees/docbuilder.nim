## Builds a `DocTree` from a stream of open, text and close calls.
##
## Front ends for HTML and Markdown drive one builder, so their elements nest in
## one scope. The builder cuts a chunk once it holds `textBudget` bytes of text
## or `blockBudget` blocks. A cut can fall inside open containers: the builder
## closes them, and the next chunk reopens them flagged `dfContinued`, so every
## chunk's spans stay local to it.

import std/[algorithm, sets, strutils, tables]

import ./doctree

export doctree

type
  OpenNode = object
    node: uint32 ## Index in the current chunk.
    items: uint32 ## List items closed so far, to number a continued list.

  DocBuilder* = object
    textBudget*: int ## Cut a chunk once its text reaches this many bytes.
    blockBudget*: int
      ## Cut a chunk once it holds this many content blocks, such as paragraphs,
      ## headings and tables.
    restartInContainers*: bool
      ## Whether parsing can restart at a cut inside open containers. HTML can;
      ## Markdown cannot.
    sourceOffset*: int ## Where the front end is in the source.
    nodes: seq[DocNode]
    attrs: seq[DocAttr]
    atoms: seq[ImmStr]
    atomIndex: Table[string, uint16]
    text: string
    labels: HashSet[string]
    stack: seq[OpenNode]
    uncuttable: int ## Open nodes a cut cannot fall inside.
    chunks: seq[DocChunk]
    anchors: TrieMap[ImmStr, DocPos]
    chunkId: uint32
    chunkSourceStart: int
    chunkBlocks: int
    chunkRestartable: bool
    inheritedText: int
      ## Text bytes of the attributes a continuation chunk repeated; they do not
      ## count toward the text budget.
    mergeableText: int ## The text node new text may extend, or -1.

const
  DefaultTextBudget* = 32 * 1024
  DefaultBlockBudget* = 64
  CuttableKinds* = {
    dkBlockquote, dkList, dkListItem, dkDefinitionList, dkDefinition, dkDetails,
    dkDivision, dkUnknown,
  } ## Containers a chunk cut may fall inside.
  AtomKeys = {dakClass, dakLanguage, dakTagName}
  ContinuedKeys = {dakClass, dakLanguage, dakStart, dakTagName}
    ## Attributes a continuation repeats: those that change how its contents
    ## render. An id stays with the element's first chunk.
  MaxContinuedValue = 1024 ## Longer values are not repeated.

proc resetChunk(builder: var DocBuilder) =
  builder.nodes = @[]
  builder.attrs = @[]
  builder.atoms = @[ImmStr()]
  builder.atomIndex.clear()
  builder.text = ""
  builder.labels.clear()
  builder.chunkBlocks = 0
  builder.chunkSourceStart = builder.sourceOffset
  builder.inheritedText = 0
  builder.mergeableText = -1

proc initDocBuilder*(
    textBudget = DefaultTextBudget,
    blockBudget = DefaultBlockBudget,
    restartInContainers = true,
    firstChunkId = 0'u32,
): DocBuilder =
  result = DocBuilder(
    textBudget: textBudget,
    blockBudget: blockBudget,
    restartInContainers: restartInContainers,
    chunkId: firstChunkId,
    chunkRestartable: true,
  )
  result.resetChunk()

proc depth*(builder: DocBuilder): int {.inline.} =
  ## The number of open nodes.
  builder.stack.len

proc topNode*(builder: DocBuilder): int =
  ## The index of the innermost open node in the current chunk, or -1.
  if builder.stack.len == 0:
    -1
  else:
    int(builder.stack[^1].node)

proc topKind*(builder: DocBuilder): DocKind =
  ## The kind of the innermost open node. The stack must not be empty.
  builder.nodes[builder.topNode].kind

proc openKind*(builder: DocBuilder, level: int): DocKind =
  ## The kind of the open node `level` steps out from the innermost one.
  builder.nodes[builder.stack[^(level + 1)].node].kind

proc appendText(builder: var DocBuilder, bytes: openArray[char]): uint32 =
  result = uint32(builder.text.len)
  if bytes.len > 0:
    builder.text.setLen(builder.text.len + bytes.len)
    copyMem(addr builder.text[int(result)], unsafeAddr bytes[0], bytes.len)

proc intern(builder: var DocBuilder, value: openArray[char]): int =
  ## The atom for `value`, or -1 when the chunk's atom table is full.
  if value.len == 0:
    return 0
  var key = newString(value.len)
  copyMem(addr key[0], unsafeAddr value[0], value.len)
  result = int(builder.atomIndex.getOrDefault(key))
  if result == 0:
    if builder.atoms.len > int(high(uint16)):
      return -1
    result = builder.atoms.len
    builder.atoms.add toImmStr(key)
    builder.atomIndex[key] = uint16(result)

proc shrink[T](items: var seq[T]) =
  if items.capacity - items.len > items.len div 4:
    items = @items

proc shrink(text: var string) =
  if text.capacity - text.len > text.len div 4:
    text = text.substr(0)

proc freezeChunk(builder: var DocBuilder) =
  var labels = newSeqOfCap[ImmStr](builder.labels.len)
  for label in builder.labels:
    labels.add toImmStr(label)
  labels.sort(cmp)
  builder.nodes.shrink()
  builder.attrs.shrink()
  builder.text.shrink()
  var data = DocChunkData(
    id: builder.chunkId,
    nodes: move builder.nodes,
    attrs: move builder.attrs,
    atoms: move builder.atoms,
    text: move builder.text,
    sourceLen: uint32(builder.sourceOffset - builder.chunkSourceStart),
    restartable: builder.chunkRestartable,
    linkLabels: labels,
  )
  data.digest = data.digestOf()
  builder.chunks.add initDocChunk(data)
  inc builder.chunkId
  builder.resetChunk()

proc addAttrValue(
    builder: var DocBuilder,
    node: int,
    key: DocAttrKey,
    value: openArray[char],
    name: openArray[char],
): bool =
  ## Returns false, adding nothing, when a `dakOther` name cannot be interned.
  ## A value that cannot be interned is kept as text instead.
  var attr = DocAttr(node: uint32(node), key: key)
  if key == dakOther:
    let atom = builder.intern(name)
    if atom < 0:
      return false
    attr.name = uint16(atom)
  let atom =
    if key in AtomKeys:
      builder.intern(value)
    else:
      -1
  if atom >= 0:
    attr.value = davAtom
    attr.valueStart = uint32(atom)
  else:
    attr.value = davText
    attr.valueStart = builder.appendText(value)
    attr.valueLen = uint32(value.len)
  builder.attrs.add attr
  builder.nodes[node].flags.incl dfHasAttrs
  builder.mergeableText = -1
  true

proc addAttr*(
    builder: var DocBuilder,
    node: int,
    key: DocAttrKey,
    value: openArray[char],
    name: openArray[char] = "",
): bool {.discardable.} =
  ## Give `node` an attribute; `name` names a `dakOther` attribute. Attributes
  ## are kept in node order, so this returns false, adding nothing, when a later
  ## node already has attributes, or when the chunk has run out of atoms for
  ## attribute names. An `id` becomes an anchor unless an earlier element took
  ## it.
  if node notin 0 ..< builder.nodes.len or
      (builder.attrs.len > 0 and int(builder.attrs[^1].node) > node):
    return false
  if not builder.addAttrValue(node, key, value, name):
    return false
  if key == dakId and dfContinued notin builder.nodes[node].flags and value.len > 0:
    let id = toImmStr(value)
    if id notin builder.anchors:
      builder.anchors[id] = DocPos(chunk: builder.chunkId, node: uint32(node))
  true

proc hasAttr*(builder: DocBuilder, node: int, key: DocAttrKey): bool =
  ## Whether `node` in the current chunk has an attribute with `key`.
  for index in countdown(builder.attrs.high, 0):
    let attr = builder.attrs[index]
    if int(attr.node) < node:
      return false
    if int(attr.node) == node and attr.key == key:
      return true

proc useLinkLabel*(builder: var DocBuilder, label: openArray[char]) =
  ## Record that the current chunk uses the reference link `label`.
  let normalized = normalizeLinkLabel(label)
  if normalized.len > 0:
    builder.labels.incl normalized

proc attrValue(builder: DocBuilder, attr: DocAttr): string =
  case attr.value
  of davText:
    builder.text.substr(int(attr.valueStart), int(attr.valueStart + attr.valueLen) - 1)
  of davAtom:
    $builder.atoms[int(attr.valueStart)]

proc full(builder: DocBuilder): bool =
  builder.nodes.len > builder.stack.len and (
    builder.text.len - builder.inheritedText >= builder.textBudget or
    builder.chunkBlocks >= builder.blockBudget
  )

proc cut(builder: var DocBuilder) =
  ## Close the open nodes into a chunk and reopen them in the next one.
  type Ancestor = object
    node: DocNode
    items: uint32
    attrs: seq[(DocAttrKey, string)]

  var ancestors = newSeq[Ancestor](builder.stack.len)
  for level, open in builder.stack:
    ancestors[level].node = builder.nodes[int(open.node)]
    ancestors[level].items = open.items
  for attr in builder.attrs:
    let valueLen =
      case attr.value
      of davText:
        int(attr.valueLen)
      of davAtom:
        builder.atoms[int(attr.valueStart)].len
    if attr.key notin ContinuedKeys or valueLen > MaxContinuedValue or
        dfHasAttrs notin builder.nodes[int(attr.node)].flags:
      continue
    for level, open in builder.stack:
      if open.node == attr.node:
        ancestors[level].attrs.add (attr.key, builder.attrValue(attr))
  for open in builder.stack:
    let index = int(open.node)
    builder.nodes[index].span = uint32(builder.nodes.len - index)
  builder.freezeChunk()
  builder.chunkRestartable = builder.stack.len == 0 or builder.restartInContainers
  for level, ancestor in ancestors:
    var node = ancestor.node
    node.flags = node.flags - {dfHasAttrs} + {dfContinued}
    node.span = 1
    node.textStart = 0
    node.textLen = 0
    let numbered = node.kind == dkList and dfOrdered in node.flags
    var start = 0
    if numbered:
      start = int(node.extra)
      for (key, value) in ancestor.attrs:
        if key == dakStart:
          try:
            start = parseInt(value)
          except ValueError:
            discard
      start =
        if start > high(int) - int(ancestor.items):
          high(int)
        else:
          start + int(ancestor.items)
    let startInExtra = start in 0 .. int(high(uint16))
    if numbered:
      node.extra =
        if startInExtra:
          uint16(start)
        else:
          0
    let index = builder.nodes.len
    builder.nodes.add node
    builder.stack[level] = OpenNode(node: uint32(index))
    for (key, value) in ancestor.attrs:
      if key != dakStart:
        discard builder.addAttrValue(index, key, value, "")
    if numbered and not startInExtra:
      discard builder.addAttrValue(index, dakStart, $start, "")
  builder.inheritedText = builder.text.len

proc open*(
    builder: var DocBuilder, kind: DocKind, flags: set[DocFlag] = {}, extra = 0'u16
): int {.discardable.} =
  ## Open a node and return its index in the current chunk. A block may first
  ## cut the chunk, so indexes of open nodes can change across a block open.
  if kind in BlockKinds and builder.uncuttable == 0 and builder.full():
    builder.cut()
  result = builder.nodes.len
  builder.nodes.add DocNode(kind: kind, flags: flags, extra: extra, span: 1)
  builder.stack.add OpenNode(node: uint32(result))
  if kind notin CuttableKinds:
    inc builder.uncuttable
  builder.mergeableText = -1

proc close*(builder: var DocBuilder) =
  ## Close the innermost open node.
  let
    open = builder.stack.pop()
    index = int(open.node)
    kind = builder.nodes[index].kind
  builder.nodes[index].span = uint32(builder.nodes.len - index)
  if kind notin CuttableKinds:
    dec builder.uncuttable
  if builder.stack.len > 0:
    if kind == dkListItem:
      inc builder.stack[^1].items
  if kind in BlockKinds - CuttableKinds and
      (builder.stack.len == 0 or builder.topKind() in CuttableKinds):
    inc builder.chunkBlocks # Content blocks count; the containers around them do not.
  builder.mergeableText = -1

proc leaf*(
    builder: var DocBuilder, kind: DocKind, flags: set[DocFlag] = {}, extra = 0'u16
): int {.discardable.} =
  ## Add a node without children and return its index.
  result = builder.open(kind, flags, extra)
  builder.close()

proc addText*(builder: var DocBuilder, text: openArray[char]) =
  ## Add a text run, extending the previous one when it directly precedes it.
  if text.len == 0:
    return
  let merge = builder.mergeableText
  if merge >= 0 and
      int(builder.nodes[merge].textStart + builder.nodes[merge].textLen) ==
      builder.text.len:
    discard builder.appendText(text)
    builder.nodes[merge].textLen += uint32(text.len)
  else:
    let start = builder.appendText(text)
    builder.mergeableText = builder.nodes.len
    builder.nodes.add DocNode(
      kind: dkText, span: 1, textStart: start, textLen: uint32(text.len)
    )

proc setExtra*(builder: var DocBuilder, node: int, extra: uint16) =
  ## Change a node's kind-specific value, such as a heading level.
  builder.nodes[node].extra = extra

proc includeFlags*(builder: var DocBuilder, node: int, flags: set[DocFlag]) =
  builder.nodes[node].flags.incl flags

proc finish*(builder: var DocBuilder): DocTree =
  ## Close any open nodes and return the document.
  while builder.stack.len > 0:
    builder.close()
  if builder.nodes.len > 0:
    builder.freezeChunk()
  result.chunks = toMeasuredVec[DocChunk, DocChunkSize](builder.chunks)
  result.anchors = move builder.anchors
  builder.chunks = @[]
