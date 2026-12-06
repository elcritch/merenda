import std/[options, strutils, unittest]

import merenda/nimkit/text/doctrees/docbuilder

proc paragraph(builder: var DocBuilder, text: string) =
  builder.open(dkParagraph)
  builder.addText(text)
  builder.close()

suite "Document trees":
  test "spans nest children and adjacent text merges only within one parent":
    var builder = initDocBuilder()
    builder.open(dkParagraph)
    builder.addText("hello ")
    builder.open(dkEmphasis)
    builder.addText("big ")
    builder.addText("world")
    builder.close()
    builder.addText("!")
    builder.close()
    builder.leaf(dkThematicBreak)
    let tree = builder.finish()
    check tree.len == 1
    check tree.outline ==
      """(paragraph "hello " (emphasis "big world") "!") (thematicbreak)"""
    let chunk = tree[0]
    chunk.validate()
    var roots: seq[DocKind]
    for index in chunk.roots:
      roots.add chunk[index].kind
    check roots == @[dkParagraph, dkThematicBreak]
    var children: seq[DocKind]
    for index in chunk.children(0):
      children.add chunk[index].kind
    check children == @[dkText, dkEmphasis, dkText]

  test "attributes keep text, atoms and other names, and ids become anchors":
    var builder = initDocBuilder()
    let first = builder.open(dkHeading, extra = 2)
    check builder.addAttr(first, dakId, "intro")
    check builder.addAttr(first, dakClass, "title wide")
    check builder.addAttr(first, dakOther, "2", name = "colspan")
    builder.addText("Intro")
    builder.close()
    let second = builder.open(dkParagraph)
    check builder.addAttr(second, dakId, "intro")
    check builder.addAttr(second, dakClass, "title wide")
    check not builder.addAttr(first, dakTitle, "too late")
    builder.close()
    let tree = builder.finish()
    let chunk = tree[0]
    check chunk.attr(0, dakClass) == "title wide"
    check chunk.attr(0, "colspan") == "2"
    check chunk.attr(0, dakTitle) == ""
    check not chunk.hasAttr(0, dakTitle)
    check chunk.data.atoms.len == 3 # The empty atom, the class and the name.
    check tree.anchor("intro") == some(DocPos(chunk: 0, node: 0))
    check tree.anchor("missing").isNone

  test "chunks close at a block boundary once a budget is reached":
    var builder = initDocBuilder(blockBudget = 2)
    for index in 0 ..< 5:
      builder.sourceOffset = index * 10
      builder.paragraph("p" & $index)
    builder.sourceOffset = 50
    let tree = builder.finish()
    check tree.outline ==
      """(paragraph "p0") (paragraph "p1") | (paragraph "p2") (paragraph "p3") | (paragraph "p4")"""
    var lengths: seq[uint32]
    for chunk in tree.chunks:
      check chunk.data.restartable
      lengths.add chunk.data.sourceLen
    check lengths == @[20'u32, 20, 10]
    check tree.sourceOffset(2) == 40
    check tree.chunkAtSource(25) == (1, 20)
    check tree.chunkAtSource(50) == (3, 50)
    check tree.chunks.total == DocChunkSize(source: 50, text: 10, nodes: 10)
    check tree.chunkIndex(tree[2].id) == 2

  test "a cut inside containers reopens them and continues list numbering":
    var builder = initDocBuilder(blockBudget = 2, restartInContainers = false)
    let division = builder.open(dkDivision)
    builder.addAttr(division, dakId, "main")
    builder.addAttr(division, dakClass, "page")
    builder.open(dkList, {dfOrdered}, extra = 3)
    for index in 0 ..< 3:
      builder.open(dkListItem)
      builder.paragraph("item " & $index)
      builder.close()
    builder.close()
    builder.close()
    let tree = builder.finish()
    check tree.outline ==
      """(division id="main" class="page" (list#3 (listitem (paragraph "item 0")) (listitem (paragraph "item 1"))))""" &
      """ | (+division class="page" (+list#5 (listitem (paragraph "item 2"))))"""
    check not tree[1].data.restartable
    check tree.anchor("main") == some(DocPos(chunk: 0, node: 0))
    for chunk in tree.chunks:
      chunk.validate()

  test "continuations repeat only short rendering attributes":
    var builder = initDocBuilder(blockBudget = 1)
    let division = builder.open(dkDivision)
    builder.addAttr(division, dakId, "main")
    builder.addAttr(division, dakClass, "page")
    builder.addAttr(division, dakTitle, "tip")
    let quote = builder.open(dkBlockquote)
    builder.addAttr(quote, dakClass, "x".repeat(2000))
    for index in 0 ..< 2:
      builder.paragraph("p" & $index)
    builder.close()
    builder.close()
    let tree = builder.finish()
    check tree.len == 2
    check tree[1].outline ==
      """(+division class="page" (+blockquote (paragraph "p1")))"""

  test "a full atom table keeps values as text and refuses new names":
    var builder = initDocBuilder()
    builder.open(dkParagraph)
    var last = 0
    for index in 0 ..< 65540:
      last = builder.open(dkSpan)
      check builder.addAttr(last, dakClass, "c" & $index)
      builder.close()
    check not builder.addAttr(last, dakOther, "v", name = "fresh")
    builder.close()
    let tree = builder.finish()
    check tree[0].attr(last, dakClass) == "c65539"
    check tree[0].attr(1, dakClass) == "c0"

  test "paragraphs and other leaves of the cut are never split":
    var builder = initDocBuilder(textBudget = 4)
    builder.open(dkParagraph)
    builder.addText("long paragraph text")
    builder.open(dkStrong)
    builder.addText("more")
    builder.close()
    builder.close()
    builder.paragraph("next")
    let tree = builder.finish()
    check tree.len == 2

  test "a span that leaves its parent is reported":
    let chunk = initDocChunk(
      DocChunkData(
        nodes: @[
          DocNode(kind: dkParagraph, span: 2),
          DocNode(kind: dkEmphasis, span: 3),
          DocNode(kind: dkText, span: 1),
        ]
      )
    )
    expect DocTreeError:
      chunk.validate()
    expect DocTreeError:
      for child in chunk.children(0):
        discard child

  test "link labels are normalized and sorted per chunk":
    var builder = initDocBuilder()
    builder.useLinkLabel("  Foo   Bar ")
    builder.useLinkLabel("alpha")
    builder.useLinkLabel("foo bar")
    builder.paragraph("x")
    let tree = builder.finish()
    var labels: seq[string]
    for label in tree[0].data.linkLabels:
      labels.add $label
    check labels == @["alpha", "foo bar"]
