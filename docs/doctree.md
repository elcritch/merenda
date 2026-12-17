# DocTree · How NimKit stores HTML and Markdown

[`DocTree`](../src/merenda/nimkit/text/doctrees/doctree.nim) is the document
structure that NimKit's `HtmlView` and `MarkdownView` share. For example,
the HTML fragment `<p><em>Nim</em></p>` and the Markdown line `*Nim*` produce
the same tree. This one paragraph contains an emphasis element, which in turn
contains the text “Nim”. A renderer can display both HTMl or markdown using the same code.

The [HTML parser](../src/merenda/nimkit/text/doctrees/htmlparsing.nim) reads
tags and text. The [Markdown parser](../src/merenda/nimkit/text/doctrees/markdowntrees.nim)
recognizes blocks and inline formatting. Each parser tells a
[`DocBuilder`](../src/merenda/nimkit/text/doctrees/docbuilder.nim) when to
open an element, add text and close the element. Calling `finish()` returns
a completed (and immutable) `DocTree`.

```mermaid
flowchart LR
  H["HTML parser"] --> B["DocBuilder"]
  M["Markdown parser"] --> B
  B -->|finish| T["DocTree"]
  T --> R["View renderer"]
  T --> S["Syntax highlighting"]
  classDef model fill:#d5f5ec,stroke:#167563,color:#104c41
  class T model
```

[Document structure](#document-structure) · [Walk a tree](#walk-a-tree) ·
[Read attributes and text](#attributes) ·
[Find a position](#chunks-and-documents) · [Follow a split list](#chunk-boundaries) ·
[Design notes](#design-notes)

## Document structure

A **`DocTree`** holds an ordered sequence of **chunks** and an index of
named anchors. A renderer visits the chunks in sequence to display the whole
document. To find the target of a link like `#hello`, it can look up `hello`
in the anchor index and get a chunk id and a node index within that chunk.

```mermaid
flowchart TD
  T["DocTree"] --> C["Ordered chunks"]
  T --> A["Anchor index"]
  C --> C0["Chunk 0"]
  C --> C1["Chunk 1"]
  A -->|hello| P["DocPos(0, 0)"]
  classDef model fill:#d5f5ec,stroke:#167563,color:#104c41
  class T,C0 model
```

Here the anchor `hello` refers to the first node in chunk 0. To read that
node, we only need the data in that chunk. Each **`DocChunk`** has its own
node array, attribute table, text buffer and table of reusable strings
called *atoms*. Once the builder finishes a chunk, its contents are immutable.
The parse worker and UI can share the same storage.

The four fields that hold a chunk's content look like this in simplified Nim.

```nim
DocChunkData = object
  nodes: seq[DocNode]
  attrs: seq[DocAttr]
  atoms: seq[ImmStr]
  text: string
```

Inside chunk 0, each arrow leads from a record to the data it references.
The links are integer indexes or byte ranges.

```mermaid
flowchart TD
  subgraph Chunk["Chunk 0 · DocChunkData"]
    D["Attribute table"] -->|node| N["Node array"]
    N -->|textStart + textLen| B["Text buffer"]
    D -->|valueStart + valueLen| B
    D -->|valueStart| S["Atom table"]
    D -->|name| S
  end
  classDef bytes fill:#d5f5ec,stroke:#167563,color:#104c41
  classDef atom fill:#fff0cd,stroke:#ac671b,color:#693906
  class B bytes
  class S atom
```

A **`DocNode`** represents one element or one run of text. A paragraph can
have several children, including text and emphasis. The emphasis can in turn
have a text child of its own. A node with no parent in the chunk is a *root*.
A chunk can contain several roots.

Each **`DocAttr`** stores the index of its owner in `node`. Its value kind
determines which arrow to follow from `valueStart`. For `davText`, read
`valueLen` bytes starting there in the same buffer that holds the text runs.
For `davAtom`, look up that index in the atom table. A custom attribute
(`dakOther`) also uses the atom table for its `name`.

### Inside one chunk

Consider the HTML fragment we'll walk through below.

```html
<p id="hello" class="note">Hi <em>Nim</em>!</p><hr>
```

The chunk stores the text runs and the paragraph's id together in one
string, `chunk.data.text`. Its contents are `helloHi Nim!`. Each arrow
shows **start + length** in bytes. The four boxes in the buffer show
adjacent ranges of the same string. The `␣` marks the space after `Hi`.

```mermaid
flowchart TD
  I["attrs[0] · id"] -->|0 + 5| ID
  H["nodes[1] · text"] -->|5 + 3| HI
  N["nodes[3] · text"] -->|8 + 3| NIM
  X["nodes[4] · text"] -->|11 + 1| EX
  subgraph Buffer["12 bytes"]
    ID["hello"]
    HI["Hi␣"]
    NIM["Nim"]
    EX["!"]
  end
  classDef bytes fill:#d5f5ec,stroke:#167563,color:#104c41
  class ID,HI,NIM,EX bytes
```

For example, `nodes[3]` has `textStart = 8` and `textLen = 3`. Reading
bytes 8 through 10 gives `Nim`.

**Where are `nodes[0]` and `nodes[2]`?** They describe the paragraph and
the emphasis inside it. Both have `textLen = 0`. Their `span` fields tell
us which nodes belong to each element. In the diagram, `N[i]` means
`chunk.data.nodes[i]`. The arrows follow array order, and the nested boxes
show the two spans.

```mermaid
flowchart LR
  subgraph Para["Paragraph · span 5"]
    P["N[0]<br/>p"] --> H("N[1]<br/>Hi␣")
    subgraph Em["Emphasis · span 2"]
      E["N[2]<br/>em"] --> N("N[3]<br/>Nim")
    end
    H --> E
    N --> X("N[4]<br/>!")
  end
  X --> R["N[5]<br/>hr"]
  classDef bytes fill:#d5f5ec,stroke:#167563,color:#104c41
  class H,N,X bytes
```

`chunk.innerText(2)` reads just the text at index 3, giving `"Nim"`.
`chunk.innerText(0)` joins the runs at 1, 3 and 4 to get `"Hi Nim!"`.
The horizontal rule at index 5 falls outside both spans.

### How a flat array represents nesting

The builder writes each parent first, followed by all its descendants in
order. This is called **preorder**. It keeps a node and its descendants
together in one contiguous range, called its *subtree*.

Each node's **`span`** counts the nodes in that range, including the node
itself. A text node has span 1 regardless of how many bytes it contains.
An emphasis node wrapping a single text node has span 2.

For a node at index `i`, the first child is at `i + 1` if the span exceeds 1.
Adding the full span to `i` gives the first index **after** the subtree.
If that index is still inside the parent, it points to the next sibling.
Otherwise the parent's children are exhausted. The same rule lets a reader
step from one root to the next, stopping at the chunk's length.

### How attributes find their owner and value

The paragraph at `nodes[0]` carries the flag `dfHasAttrs`. Each row in
`chunk.data.attrs` records its owner's node index in `node`. Both rows
below belong to the same paragraph, but they locate their values differently.

```mermaid
flowchart TD
  I["attrs[0] · id"] -->|davText| T["text[0 ..< 5] · hello"]
  I -->|node = 0| P["nodes[0] · Paragraph"]
  K["attrs[1] · class"] -->|node = 0| P
  K -->|davAtom| A["atoms[1] · note"]
  classDef bytes fill:#d5f5ec,stroke:#167563,color:#104c41
  classDef atom fill:#fff0cd,stroke:#ac671b,color:#693906
  class T bytes
  class A atom
```

- **`davText`** uses `valueStart` and `valueLen` just like a text node uses
  `textStart` and `textLen`. The id occupies the first five bytes above.
- **`davAtom`** uses `valueStart` as an index into `chunk.data.atoms`.
  Here index 1 holds `note`. Another element with the same class in this
  chunk can reuse index 1. Atom 0 holds the empty string.

All these indexes and byte offsets are local to the chunk. A different
chunk can use atom 1 for an entirely different string.

## Walk a tree

This example parses a paragraph and a horizontal rule. Run it from a Nim
file in the repository to see the same compact outline used in the
[document tree tests](../tests/nimkit/doctrees.nim).

```nim
import std/strutils
import merenda/nimkit/text/doctrees/htmlparsing

let html = """<p id="hello" class="note">Hi <em>Nim</em>!</p><hr>"""
let tree = parseHtmlTree(html)
let chunk = tree[0]
chunk.validate()
echo tree.outline

for i in chunk.children(0):
  echo i, " ", chunk[i].kind, " ", chunk.innerText(i).escape
```

```text
(paragraph id="hello" class="note" "Hi " (emphasis "Nim") "!") (thematicbreak)
1 dkText "Hi "
2 dkEmphasis "Nim"
4 dkText "!"
```

**Why does the loop skip index 3?** The numbers below are indexes in
`chunk.data.nodes`. The paragraph and the rule are both roots. The chunk
itself takes no node slot.

```mermaid
flowchart TD
  C["Chunk 0"] --> P["0 · Paragraph"]
  C --> R["5 · Thematic break"]
  P --> H("1 · Hi")
  P --> E["2 · Emphasis"]
  P --> X("4 · !")
  E --> N("3 · Nim")
  classDef run fill:#d5f5ec,stroke:#167563,color:#104c41
  class H,N,X run
```

Here are the same six nodes in storage order. Each range excludes its upper
bound, so the paragraph at index 0 spans nodes 0 through 4. Adding its span
of 5 lands on the horizontal rule.

| Index | Kind | Span | Subtree | Own text |
| ---: | --- | ---: | --- | --- |
| 0 | `dkParagraph` | 5 | `0 ..< 5` | |
| 1 | `dkText` | 1 | `1 ..< 2` | `"Hi "` |
| 2 | `dkEmphasis` | 2 | `2 ..< 4` | |
| 3 | `dkText` | 1 | `3 ..< 4` | `"Nim"` |
| 4 | `dkText` | 1 | `4 ..< 5` | `"!"` |
| 5 | `dkThematicBreak` | 1 | `5 ..< 6` | |

`children(0)` starts at index 1. At each child it jumps to
`subtreeEnd(i) = i + int(chunk[i].span)`. For emphasis, that gives
`2 + 2 = 4`. The text at 3 belongs to emphasis, so the next direct child
is the exclamation mark.

```mermaid
flowchart LR
  H("1 · Hi") -->|+1| E["2 · Emphasis"]
  E -->|+2| X("4 · !")
  X -->|+1| F["5 · Stop"]
  E -.-> N("3 · Nim")
  classDef skipped fill:#f1f3f6,stroke:#788392,color:#455465,stroke-dasharray:4 3
  class N,F skipped
```

The solid arrows trace the loop. It stops at the paragraph's exclusive end,
before the rule. Use `chunk.roots` to visit just 0 and 5, or
`0 ..< chunk.subtreeEnd(0)` to visit the whole paragraph, including 3.

`subtreeEnd` checks the span against the chunk. `children` also checks each
child against the parent's end. To check **all** levels at once, `validate`
walks the array with a stack of open subtree ends. A zero span or a subtree
that runs past its enclosing range raises `DocTreeError`.

### Nodes

Each node takes 16 bytes. The first four describe the element, the next
four hold its span, and the final eight locate its own text. There are no
pointers between nodes.

```nim
type
  DocKind* = enum ## HTML's element vocabulary; fits in a uint8.
    # Blocks
    dkParagraph, dkHeading, dkBlockquote, dkList, dkListItem,
    dkDefinitionList, dkTerm, dkDefinition, dkCodeBlock, dkThematicBreak,
    dkTable, dkTableHead, dkTableBody, dkRow, dkCell, dkFigure, dkCaption,
    dkDetails, dkSummary, dkDivision, dkHtmlBlock, dkFrontMatter,
    # Inlines
    dkText, dkSoftBreak, dkHardBreak, dkLink, dkEmphasis, dkStrong, dkCode,
    dkStrike, dkInsert, dkMark, dkSubscript, dkSuperscript, dkKeyboard,
    dkImage, dkHtml, dkSpan, dkSmall,
    # Elements kept by name and rendered as their contents
    dkUnknown

  DocFlag* = enum
    dfOrdered, dfLoose, dfHeaderCell, dfHasAttrs, dfContinued, dfPreformatted,
    dfWrapPreformatted

  DocNode* = object ## 16 bytes.
    kind*: DocKind
    flags*: set[DocFlag]
    extra*: uint16 ## By kind: heading level, cell alignment, list start,
                   ## task state (none, open, done, partial).
    span*: uint32 ## Nodes in this subtree, including this one.
    textStart*, textLen*: uint32 ## Byte range in the chunk's text.
```

- `DocKind`, `DocAttrKey` and `set[DocFlag]` are one byte each, and both
  records are 16 bytes (checked on Nim 2.2.12, arm64). The module asserts the
  sizes and field offsets statically.
- `dfLoose` keeps list looseness from Markdown. A list start above 65,535 goes
  in a `dakStart` attribute.
- `dfPreformatted` marks elements whose whitespace the renderer keeps as
  written: `pre` and code blocks. CSS `white-space` is not interpreted.
- `dkHtmlBlock` and `dkHtml` hold raw HTML from Markdown as a text child,
  preserving the source for the renderer.

### Attributes

The paragraph has two attributes. Its `dfHasAttrs` flag tells `attrs(0)`
to binary-search the sorted attribute table for the first entry for node 0,
then scan until the node index changes. On a node without the flag the
iterator skips the search.

`chunk.attr(0, dakId)` returns `"hello"` and `chunk.attr(0, dakClass)`
returns `"note"`. Both calls hide the storage choice. Use the string overload
for a `dakOther` name such as `chunk.attr(i, "colspan")`. A missing key and
an empty value both return `""`. Use `hasAttr` to distinguish them for enum keys.

```nim
type
  DocAttrKey* = enum
    dakId, dakClass, dakHref, dakTitle, dakSrc, dakAlt, dakWidth, dakHeight,
    dakLanguage, dakStart, dakTagName, dakOther

  DocAttrValue* = enum
    davText ## valueStart/valueLen is a byte range in the chunk's text.
    davAtom ## valueStart indexes the chunk's atoms.

  DocAttr* = object ## 16 bytes.
    node*: uint32
    key*: DocAttrKey
    value*: DocAttrValue
    name*: uint16 ## Atom holding the attribute's name for dakOther, else 0.
    valueStart*, valueLen*: uint32
```

The builder interns class values, code languages and unknown tag names in
the [chunk's atom table](#how-attributes-find-their-owner-and-value).
For a `dakOther` attribute, `name` indexes the atom holding the attribute's
name, while `valueStart` and `valueLen` locate its value in the text buffer.

### Text

The example's **51 source bytes** produce the **12-byte buffer** shown
[inside the chunk](#inside-one-chunk). Offsets count bytes even when a
character takes several. Choose a reader according to how much text you need.

| To read | Use | Result in the example |
| --- | --- | --- |
| A borrowed byte range | `chunk.textOf(chunk[3])` | An `openArray[char]` over `"Nim"` |
| A string copy | `chunk.text(chunk[3])` | `"Nim"` |
| An element's own bytes | `chunk.text(chunk[2])` | `""` |
| Text throughout a subtree | `chunk.innerText(0)` | `"Hi Nim!"` |

`innerText` collects `dkText` runs and emits a newline for each soft or hard
break. It skips attribute bytes and adds no separators between blocks.

### Chunks and documents

`tree.len` counts chunks. `tree[i].len` counts nodes in one chunk. The
`MeasuredVec` behind `tree.chunks` totals source bytes, buffer bytes and
nodes independently. Parse the same fragment with a one-block budget and
the builder cuts just before `<hr>`.

```nim
let split = parseHtmlTree(html, blockBudget = 1)
doAssert split.chunkAtSource(48) == (1, 47)
doAssert split.sourceOffset(1) == 47
doAssert split.chunkAtSource(html.len) == (split.len, html.len)
```

| Chunk index | Source range | Buffer bytes | Local nodes |
| ---: | --- | ---: | --- |
| 0 | `0 ..< 47` | 12 | 0–4, the paragraph |
| 1 | `47 ..< 51` | 0 | 0, the rule |

Choose the lookup that matches what you have.

- **From a source byte**, `split.chunkAtSource(48)` returns
  `(index: 1, start: 47)`. The reverse lookup `split.sourceOffset(1)` gives
  `47`. At the end, `split.chunkAtSource(51)` returns `(2, 51)`, one past the last
  chunk. These lookups locate a chunk. They cannot tell you a node's exact
  source range.
- **From an element id**, `split.anchor("hello")` returns an `Option[DocPos]`.
  The first nonempty occurrence wins. A position pairs a **chunk id** with
  a **local node index**. To access the node, resolve `pos.chunk` with
  `split.chunkIndex(pos.chunk)` first. This scans the chunks and returns
  `-1` if the id is absent. A chunk keeps its id if it moves in the sequence.

NimKit uses `DocTree` for the parsed model and `Document` for its document
window class.

```nim
type
  DocChunkData* = object
    id*: uint32 ## Stable while the chunk lives; positions name chunks by id.
    nodes*: seq[DocNode]
    attrs*: seq[DocAttr] ## Sorted by node.
    atoms*: seq[ImmStr] ## Atom 0 is empty.
    text*: string
    sourceLen*: uint32 ## Bytes of source this chunk was built from.
    digest*: uint64 ## Content hash, for render caches.
    restartable*: bool ## Parsing can restart at this chunk's start.
    linkLabels*: seq[ImmStr] ## Reference labels used here, normalized and sorted.

  DocChunk* = object ## Immutable; copies share it.
    storage: Box[DocChunkData]

  DocChunkSize* = object ## A chunk's measure, totaled by the chunk list.
    source*, text*, nodes*: int

  DocPos* = object
    chunk*: uint32 ## A chunk id, not an index.
    node*: uint32

  DocTree* = object
    chunks*: MeasuredVec[DocChunk, DocChunkSize]
    anchors*: TrieMap[ImmStr, DocPos] ## Element ids; the first occurrence wins.
    generation*: uint64
```

Copying a `DocChunk` shares its boxed storage. `sameChunk(a, b)` tests
whether two handles share that storage. `digestOf` hashes text, nodes,
attributes and atoms, so separately built chunks can have the same digest.
The source length, chunk id and restart metadata are outside that hash.

#### Chunk boundaries

A long list can span many chunks, but **every node's span ends within its
own chunk**. Take an ordered list starting at 3 with three paragraphs, one
per item. With `blockBudget = 2`, opening the third item triggers a cut.

```mermaid
flowchart TD
  C0["Chunk 0"] --> L["List · start 3"]
  C0 -.->|cut| C1["Chunk 1"]
  L --> A["Item 3"]
  L --> B["Item 4"]
  A --> PA("Paragraph A")
  B --> PB("Paragraph B")
  C1 --> R["+List · start 5"]
  R --> C["Item 5"]
  C --> PC("Paragraph C")
  classDef continued fill:#fff0cd,stroke:#ac671b,color:#693906
  class R continued
```

The dashed arrow marks the cut. The builder reopens the list as the root
of chunk 1, advancing its start by the two completed items. In
`tree.outline`, a vertical bar separates chunks and a plus sign marks a node
with `dfContinued`.

```text
(list#3 (listitem (paragraph "A")) (listitem (paragraph "B"))) | (+list#5 (listitem (paragraph "C")))
```

The default budgets are 32 KiB of text or 64 content blocks. A budget is a
trigger, so a long paragraph can exceed it. Before opening the next block,
the builder checks that every open ancestor belongs to `CuttableKinds`.
Containers such as lists, divisions and block quotes allow a cut.

1. The builder closes every open node, which keeps each chunk's spans local to
   that chunk.
2. The next chunk starts by reopening the same ancestors, flagged
   `dfContinued`. The builder carries over class, language and tag name
   values up to 1 KiB. An id stays with the first chunk. Repeated attribute
   bytes do not count toward the next chunk's text budget, so a large attribute
   cannot force a cut at every block.
3. The renderer adds no new margin, quote bar or bullet for the continued
   node. A continued ordered list resumes numbering from
   `chunk.listStart(index)`, which reads a valid `dakStart` first and falls
   back to `extra`.

The [renderer](../src/merenda/nimkit/text/markdownviews.nim) joins these
fragments in `rootBlocks` and `childBlocks`. Walking `chunk.roots` alone
still gives two list roots across the two chunks. Whether parsing can
restart at that boundary is a [separate question](#incremental-parsing).

## Design notes

The original goals below include work still in progress. See the
[implementation roadmap](#order-of-work) for the status of each phase.

### Goals

- Render HTML and Markdown with one renderer. HTML is the base vocabulary;
  Markdown maps into it, the way CommonMark defines Markdown by its HTML output.
- Render inline and block HTML inside Markdown (`<kbd>`, `<details>`, `<sub>`,
  `<br>`, `<a name>`, HTML tables) instead of showing it as muted code.
- Keep large documents small in memory.
- Share documents between the parse worker, the UI thread and the syntax
  highlighter without copying or locking.
- Give anchors (`id` attributes) exact positions, so a view can scroll to
  `page#id` without searching rendered text.
- Leave room for incremental re-parsing and re-rendering later, without
  promising it in the first version.

The MarkdownView API may change where that helps.

### Before the document model

`MarkdownView` parsed with nim-markdown on a worker thread, moved the token tree
to the UI thread, and a `MarkdownBuilder` (about 2,000 lines in
`nimkit/text/markdownviews.nim`) walked the tokens to build attributed text plus
presentations for code blocks, tables, quotes, images and headings. Each
nim-markdown token was a `ref object` holding its own `doc` string and a linked
list of children: several heap allocations and roughly 100 or more bytes per
node before text. nim-markdown also rendered an HTML string that the view
discarded. Raw HTML renders only for `<img>` and `<svg>`; other HTML is shown
as muted code. A change re-renders the whole document, incrementally across
frames.

`nimkit/text/htmlmarkdown` converts HTML to Markdown text through
`std/htmlparser`, whose `XmlNode` tree allocates per element and keeps a string
table of attributes per element. Yoggy converts DevDocs pages this way and then
parses the Markdown again, and locates anchors by searching the rendered text.

### Why these thetos types

| Type | Used for | Why |
|---|---|---|
| `Box[DocChunkData]` | A chunk | One reference count for the whole chunk. The builder moves its buffers in without copying, and `[]` returns `lent`, so the renderer reads text slices with `toOpenArray`. `sameBox` confirms a render cache hit by identity. |
| `MeasuredVec[DocChunk, DocChunkSize]` | The chunk list | Running totals map offsets to chunks in O(log n), and `splice` shares unchanged chunks with the previous version, which stays valid for a render in progress. |
| `ImmStr` | Atoms, anchor keys, link labels | One allocation and O(1) copies. Its hash is computed lazily and cached. |
| `TrieMap[ImmStr, DocPos]` | Anchor index | Persistent, so later versions can update it without copying. `ImmStrSlice` probes it without copying a fragment out of a link. |

Freezing keeps a buffer's spare capacity, so the builder shrinks a buffer
first when its slack exceeds a quarter of its length.

`MeasuredVec`, `ImmStrSlice`, `ImmStrBuilder`, `sameBox` and the
single-allocation `ImmVec` were added to thetos for this model
([elcritch/thetos#32](https://github.com/elcritch/thetos/pull/32)).

Not used:

- `Box`, `TrieRecord` or `TrieVec` per node: a reference count per node is the
  overhead this design removes.
- `ImmVec` per chunk buffer: one `Box` for the chunk needs one reference count
  instead of four.
- `ImmStr` for chunk text: it has no `openArray` view, which the renderer and
  scanners need. Slices of it suit the API edge instead, where text must
  outlive a chunk.
- `FlexStr` for node text: its byte indexing is O(log n). It suits an editor's
  source buffer, not text that is only read.
- `thetos/local`: documents cross from the parse worker to the UI thread, so
  they need atomic counts. Chunks are immutable once built, so the atomic cost
  falls only on copies and destruction.

### Memory

`tools/doctree_memory.nim` measures what each structure holds after parsing:
the memory and allocations it returns to the allocator when destroyed
(Nim 2.2.12, `--mm:arc`, macOS arm64, system allocator):

| Input | Structure | Held | × source | Allocations |
|---|---|---|---|---|
| Nim manual, 279 KB Markdown | nim-markdown tokens | ≥ 2.3 MB | ≥ 8.2 | ≥ 29,642 |
| | `DocTree` | 0.50 MB | 1.8 | 220 |
| Nim manual as HTML, 322 KB | `std/htmlparser` tree | 4.3 MB | 13.2 | 37,304 |
| | `DocTree` | 0.47 MB | 1.5 | 484 |
| DevDocs `compiler/theindex`, 1.3 MB HTML | `std/htmlparser` tree | 52 MB | 38.9 | 218,211 |
| | `DocTree` | 1.95 MB | 1.5 | 6,293 |

The token figures are lower bounds: nim-markdown's children are doubly
linked lists, whose cycles ARC does not free. Building a `DocTree` from HTML
takes less time than building an `std/htmlparser` tree (2.4 ms and 13.6 ms for
the manual's HTML). Parsing the manual's Markdown into a `DocTree` takes
1.8 ms in a release build; nim-markdown takes about 480 ms to parse it and
render HTML.

### Threads

Atomic counts make chunks safe to share, but do not publish a document by
themselves. The worker hands each finished document to the UI thread as a
`sink` argument of a threaded signal, as `MarkdownView` does today, with the
same generation numbers and cancellation. The UI thread owns the view's current
document; the highlighter receives copies of chunks. The parser keeps no
global state, so it needs no lock.

## Building

[`DocBuilder`](../src/merenda/nimkit/text/doctrees/docbuilder.nim) keeps a
stack of open elements. `open(kind)` appends a node and pushes its index.
`addText(bytes)` appends a text run or extends the preceding run in the same
parent. `close()` pops the index and sets `span` to the current node count
minus that index. In the walkthrough, closing emphasis sets its span to
`4 - 2 = 2`. When the chunk is ready, the builder moves its node, attribute,
atom and text buffers into immutable storage.

### HTML front end

The [HTML parser](../src/merenda/nimkit/text/doctrees/htmlparsing.nim) streams
tags, attributes, character references and comments from the
[tokenizer](../src/merenda/nimkit/text/doctrees/htmltokenizer.nim) into the
builder without building an intermediate tree. The tokenizer handles the raw
text of `<script>` and `<style>`, the escapable raw
text of `<textarea>` and `<title>`, and void elements (`br`, `img`, `hr`,
`input`, `meta`, `link`, `wbr`, `source`, `col`, `area`, `base`, `embed`,
`param`, `track`).

Tree building supports a documented subset of HTML's recovery rules. It never
reparents finished nodes, so spans stay append-only:

- An open `p` closes when a block starts.
- `li` closes an open `li` in the same list; `dt` and `dd` close each other;
  `tr` closes an open `tr` in the same table; `td` and `th` close an open cell
  in the same row. Each rule looks only as far as the nearest list or table, so
  nested lists and tables are not closed by mistake.
- An end tag closes open elements up to its match within the current scope; an
  end tag with no match is ignored.
- Misnested formatting such as `<b><i></b></i>` closes up to the match and does
  not reopen what it closed. Browsers reopen it; the difference is rare in
  documentation.
- Scripts, styles, form controls and their contents are dropped.
- Unknown elements become `dkUnknown` nodes, with the tag name interned, and
  render as their contents.

Whitespace collapses outside `pre`, code and other preformatted elements. This
front end replaces the deprecated `std/htmlparser`.

### Markdown front end

[`markdowntrees.nim`](../src/merenda/nimkit/text/doctrees/markdowntrees.nim)
is a native parser for CommonMark 0.29 and, with
`MarkdownOptions(gfm: true)`, GitHub's tables, strikethrough and task list
items (`[ ]`, `[x]`, and `[-]` for partial). It replaced nim-markdown in
`MarkdownView`, and it passes all 649 examples of the CommonMark 0.29 spec, which
`tests/nimkit/markdowntrees.nim` checks through a test-only HTML writer.

It works in two passes, as CommonMark requires, because a link may use a
reference definition that comes later in the document:

1. The block pass follows the structure of the CommonMark reference parser
   (commonmark.js): each line continues or closes the open containers, then
   may start new blocks. It records a small temporary list of blocks, with
   each leaf's lines as byte ranges in the source, and collects reference
   definitions. GitHub tables start when a delimiter row follows a
   paragraph's last line.
2. The emission pass walks the blocks in order. It parses each leaf's inlines
   with CommonMark's delimiter and bracket algorithms into a flat item list,
   records emphasis as open and close marks on delimiter items so no node
   ever moves, and writes the nodes into the builder.

Character references use the full HTML5 table in `htmlentities.nim`, shared
with the HTML tokenizer. The parser records, per chunk, the link labels it
looked up, resolved or not, and marks chunks that start between top-level
blocks as restartable. nim-markdown has no footnotes, and neither does this
parser yet, so the model has no footnote nodes.

For now raw HTML stays text: an HTML block becomes a `dkHtmlBlock` node and
inline HTML a `dkHtml` node, each holding its source as a text child, which is
how `MarkdownView` shows raw HTML today. Phase 4 sends it through the HTML
tokenizer into the same builder, with scope rules for where HTML elements may
stay open:

- HTML opened inside a paragraph or other inline content closes when that
  content ends.
- HTML opened in a block-level HTML token stays open across the following
  Markdown blocks in the same container until its end tag or until the
  container closes. This covers the common `<details>`, blank line, Markdown,
  blank line, `</details>` pattern, which CommonMark parses as three sibling
  blocks.

Mermaid fences stay code blocks with their language. Front matter is not
parsed yet; it will become a `dkFrontMatter` node.

## Rendering

One renderer walks chunks and produces attributed text and presentations (code
blocks, tables, quotes, images, headings, navigation items), ported from
`MarkdownBuilder`. Anchors map to rendered character ranges as chunks render.

The [parse worker](../src/merenda/nimkit/text/markdownparsing.nim) keys
code block indexes, inline highlights and Mermaid SVGs by `DocPos`. For
example, the renderer can retrieve the diagram for a particular code fence
using its chunk id and local node index.

Per-chunk render caching comes later. Its key needs more than the digest:

- the render environment (theme, fonts, width, base URL, image resolution);
- the context entering the chunk (spacing after the previous block, fold state,
  continued ancestors);
- an identity check on a hit, such as `sameChunk`, so a hash
  collision cannot show the wrong content.

Cached output is chunk-local; document offsets are composed when chunks are
assembled.

### Tables

Tables render in one of two ways:

- **Tab stops.** When every cell fits on one line and the table fits the
  table width limit, each row is one paragraph in the body font. Cells are
  measured in points, and tab stops place them: left stops at a column's
  start, centered stops at its middle, right stops at its end. A rule
  character sits on a centered stop in each gap, and a last stop past the
  table's edge carries a row's shading across the table. Text layout
  (harfbuzzy) resolves the stops.
- **Character grid.** Otherwise, the table falls back to a monospaced grid.
  Cells are padded with spaces, cells too wide for their column wrap onto more
  lines, and tables wider than the limit scroll sideways in an embedded view.

Tab stops cannot keep a wrapped cell in its column, since a continuation line
starts at the paragraph's indent. Cells with images or line breaks therefore
still use the grid.

A full table layout would replace both. The text would reserve a placeholder
as tall as the table, as images do, and a table view would lay out each cell
in its own rect: columns fitted in points, rows as tall as their tallest
wrapped cell, images in cells, and borders and stripes drawn as rectangles.
That costs a second layout pass, since row heights depend on the width. It
also needs cell text kept in the parent storage, hidden under the grid, so
selection, copy and find still see the table.

## Views

Today [`HtmlView`](../src/merenda/nimkit/text/htmlviews.nim) subclasses
`MarkdownView`. The proposed split would give each syntax its own subclass.

- A shared base view holds today's `MarkdownView` machinery: scroll and text
  views, presentations, content themes, the background parse and incremental
  application.
- `HtmlView` adds `html=` and a base URL for links and images.
- `MarkdownView` adds `markdown=`, front matter and Mermaid.
- The base view gains `scrollToAnchor(id)` and `anchors`. `MarkdownStyle`
  becomes `DocumentStyle`, and the `markdown*` signals become `document*`.

## Incremental parsing

The first version re-parses the whole document on every change and rebuilds the
anchor map, as `MarkdownView` does now. Chunk-local re-parsing is not sound for
Markdown in general:

- a link reference definition changes links anywhere in the document;
- an edit can merge lists, change their looseness, or let a lazy continuation
  line join a different block;
- an unclosed fence extends through every later chunk.

The model records what incremental parsing will need:

- **Restart points.** A chunk is `restartable` when the parser's state at its
  start is fully described by the chunk itself. For HTML that is always true:
  the state is the stack of open elements, which the chunk's continued
  ancestors already record (plus the tokenizer being outside raw text, which a
  cut never splits). For Markdown it is true when the chunk starts a top-level
  block with no list, quote, fence or HTML block open.
- **Link label uses.** Each Markdown chunk lists the reference labels it uses,
  including unresolved ones. `normalizeLinkLabel` turns `"  Foo   Bar "` and
  `"foo bar"` into the same key. The builder stores the unique keys in sorted
  order so a change to a definition can be traced to the chunks that use it.

The proposed algorithm starts at the nearest restartable chunk at or
before the edit. It continues until a new chunk boundary lands on an old one
at the shifted source offset with the same state, then splices the chunks into the
`MeasuredVec`. The editor's own source buffer would be a thetos `FlexStr`, separate
from the read-only document, and chunks built for editing would carry their
source map.

Re-parsing the slice between two restart points needs the parser to take the
document's existing link definitions and a starting source offset; the native
parser keeps both in one object, so this is a small change. This is the last
step, after the model has settled.

## Order of work

1. Done: move `htmlmarkdown` into `nimkit/text`.
2. Done: model and builder in `nimkit/text/doctrees/`, covering continuation
   chunks, attributes, atoms, span validation and static size checks. Then the
   HTML tokenizer and its supported subset, tested with malformed and
   cross-block HTML. Add memory benchmarks of the whole pipeline: retained
   capacity, atoms, token trees and rendered storage, compared with nim-markdown
   and `std/htmlparser` on the Nim manual and a DevDocs page.
3. Done: a native CommonMark and GitHub Markdown parser that writes into the
   builder, passing the CommonMark 0.29 examples. Also done: `MarkdownBuilder`
   renders a `DocTree`, joining containers that continue across chunks and
   treating loose inline HTML content as paragraphs. On this repository's
   Markdown and 271 dependency documents it matches the nim-markdown path
   exactly, except where nim-markdown departs from CommonMark (soft breaks
   after images, empty link text, lazy continuation lines, emphasis before
   punctuation, pipes in table code spans). `MarkdownView`'s worker, render
   job, highlighting and Mermaid now use `DocTree`, and nim-markdown is gone.
   `MarkdownParserConfig` is a plain value naming a dialect.
4. Started: `HtmlView` subclasses `MarkdownView`, whose worker parses HTML
   when `MarkdownParserConfig.syntax` is `dsHtml`; `baseUrl` resolves relative
   links and images. Still to do: HTML inside Markdown and the shared base view
   with `DocumentStyle` and `document*` signals. Update the tests that expect
   raw HTML shown as muted code.
5. Yoggy on `HtmlView` with anchors by id; `htmlmarkdown` rewritten as a
   document-to-Markdown writer.
6. Per-chunk render caching, then incremental parsing.
