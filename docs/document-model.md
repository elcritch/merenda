# Document model design

Status: proposed. This guide describes the shared document model that will back
both `HtmlView` and `MarkdownView`. It records the design and the order of
work; it changes as the implementation lands.

## Goals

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

## Before the document model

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

## Model

### Nodes

A chunk stores its nodes as 16-byte values in preorder. There are no refs or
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
    dkImage, dkHtml, dkSpan,
    # Elements kept by name and rendered as their contents
    dkUnknown

  DocFlag* = enum
    dfOrdered, dfLoose, dfHeaderCell, dfHasAttrs, dfContinued, dfPreformatted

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
- The first child of node `i` is `i + 1` when `span > 1`. The next child of the
  same parent is `i + span` while that is below the parent's end. The builder
  guarantees `1 <= span <= parentEnd - i`, and readers use checked arithmetic,
  so a malformed chunk raises instead of reading out of range. The renderer uses
  an explicit stack, so deep nesting cannot overflow the call stack.
- `dfLoose` keeps list looseness from Markdown. A list start above 65,535 goes
  in a `dakStart` attribute.
- `dfPreformatted` marks elements whose whitespace the renderer keeps as
  written: `pre` and code blocks. CSS `white-space` is not interpreted.
- `dkHtmlBlock` and `dkHtml` hold raw HTML from Markdown as a text child,
  until the Markdown front end sends HTML through the HTML tokenizer.

### Attributes

Attributes live in a side table sorted by node index. `dfHasAttrs` says when to
look; most nodes have none.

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

- Repeated short strings (class names, code languages, unknown tag and
  attribute names) are interned in the chunk's atom table. Atoms are per chunk,
  not per document, so building or replacing one chunk never invalidates
  another chunk's atom ids.

### Text

Each chunk owns one text buffer holding only what the renderer reads: decoded
text content and attribute values. Markup is not copied, so an HTML page's tags
and attributes cost nothing beyond the attributes kept. Offsets are local to
the chunk.

Text offsets are not source positions. Where a feature needs to map back to the
source (editing, selection in source), a chunk can carry an optional source map
from node to source offset; documents built for reading leave it empty.

### Chunks and documents

The model type is `DocTree`; `Document` already names NimKit's document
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

- A chunk is one `Box` holding plain sequences and a string. Copying a chunk
  is one atomic increment, and a chunk costs five allocations: the box and its
  four buffers.
- Positions name chunks by id, so inserting a chunk does not move the anchors
  of the chunks after it. The chunk list keeps running totals of each chunk's
  source bytes, text bytes and nodes, so the source offset where a chunk
  starts (`sourceOffset`) and the chunk holding an offset (`chunkAtSource`)
  take O(log n). No chunk stores an absolute offset that edits would shift.
- Duplicate ids resolve the way `getElementById` does: the first occurrence in
  document order wins.
- `restartable` and `linkLabels` exist for incremental parsing later (see
  below). The front ends fill them from the start; they cost a byte and, for
  most chunks, an empty sequence.

#### Chunk boundaries

A chunk closes once it holds about 32 KB of text or 64 top-level blocks. The
cut can fall at any depth, so a page wrapped in `<html><body><main>`, one large
`<div>`, or a long list or quote still splits:

1. The builder closes every open node, which keeps each chunk's spans local to
   that chunk.
2. The next chunk starts by reopening the same ancestors, flagged
   `dfContinued`. They repeat only the attributes that change how their
   contents render (class, language, list start and tag name), and only values
   up to 1 KB. An id stays with the element's first chunk. Repeated attribute
   bytes do not count toward the next chunk's text budget, so a large attribute
   cannot force a cut at every block.
3. The renderer treats a continued node as the same element: it adds no new
   margin, quote bar or bullet, and a continued ordered list resumes numbering
   from the start stored in `extra`.

Storage chunks are not parse units. A chunk is where the builder stopped, not a
place where parsing can restart. Bounding chunks keeps documents made of
thousands of short paragraphs from paying several allocations per paragraph,
and keeps a render cache entry small.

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

`DocBuilder` keeps one stack of open elements, appends nodes in preorder with
`open(kind)`, `text(bytes)` and `close()`, and patches each node's `span` when
it closes. Both front ends drive the same builder, so HTML and Markdown
elements nest in one scope. It cuts chunks as described above, then freezes the
node, attribute, atom and text buffers into the chunk with `move`.

### HTML front end

A streaming tokenizer reads tags, attributes, character references and
comments, and writes straight into the builder without building an intermediate
tree. It handles the raw text of `<script>` and `<style>`, the escapable raw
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

`markdowntrees.nim` is a native parser for CommonMark 0.29 and, with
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

Porting carries more than token traversal: stable heading identities, folds,
syntax highlighting keyed by token pointer today (to become `DocPos`), the
mapping between embedded storage and selection, and Mermaid's generated SVG.

Per-chunk render caching comes later. Its key needs more than the digest:

- the render environment (theme, fonts, width, base URL, image resolution);
- the context entering the chunk (spacing after the previous block, fold state,
  continued ancestors);
- an identity check on a hit, such as the same `ImmVec` storage, so a hash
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
  resolved or not. When a definition is added, changed or removed, only the
  chunks that use its label need their inlines resolved again.

An edit then re-parses from the nearest restartable chunk at or before it,
continues until a new chunk boundary lands on an old one (at the shifted source
offset, with the same state), and splices the new chunks into the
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
