## Builds a `DocTree` from Markdown.
##
## The parser follows CommonMark 0.29 and, with `gfm`, GitHub's tables,
## strikethrough and task list items. It works in two passes, as CommonMark
## requires: a link may use a reference definition that comes later, so the
## first pass reads the block structure into a small temporary block list and
## collects the definitions, and the second parses each block's inlines and
## writes its nodes into the builder. Raw HTML is kept as text in
## `dkHtmlBlock` and `dkHtml` nodes.
##
## The block pass follows the structure of the CommonMark reference parser
## (commonmark.js), so its behaviour can be checked rule by rule against the
## spec.

import std/[strutils, tables, unicode]

import ./[docbuilder, htmlentities]

export docbuilder

type
  InlineCodeLanguage* = proc(source, link: string): string {.nimcall, gcsafe.}
    ## Optional language hint for a code span and its enclosing link, if any.
    ## Runs on the parser's thread. Return an empty string for ordinary code.

  MarkdownOptions* = object
    inlineCodeLanguage*: InlineCodeLanguage
    gfm*: bool ## GitHub's tables, strikethrough and task list items.

  BlockKind = enum
    bkDocument
    bkBlockquote
    bkList
    bkItem
    bkParagraph
    bkHeading
    bkThematicBreak
    bkCodeBlock
    bkHtmlBlock
    bkTable

  ListData = object
    ordered: bool
    marker: char ## The bullet, or the delimiter after an ordered number.
    start: int
    markerOffset, padding: int

  MdBlock = object
    kind: BlockKind
    open: bool
    lastLineBlank: bool
    tight: bool
    fenced: bool
    fenceChar: char
    level: int8
    htmlType: int8
    parent, firstChild, lastChild, prev, next: int32
    firstLine, lineCount: int32 ## Content lines, for leaves.
    startLine: int
    sourceStart: int
    contentSkip: int ## Content bytes taken by reference definitions.
    fenceLength, fenceOffset: int
    list: ListData
    alignStart, columns: int ## A table's alignments in `alignments`.

  MdLine = object
    first, last: int ## Source bytes of the line's content, without its ending.
    pad: int ## Spaces standing for a partly consumed tab.

  LinkRef = object
    destination, title: string

  ItemKind = enum
    ikText
    ikBracket ## A `[` or `![` that may open a link.
    ikSoftBreak
    ikHardBreak
    ikCode
    ikHtml
    ikDelim ## A run of `*`, `_` or `~`.
    ikLinkOpen
    ikImageOpen
    ikClose ## Closes a link or image.

  Item = object
    kind: ItemKind
    inExtra: bool ## `first .. last` indexes `extra` rather than the subject.
    delimChar: char
    canOpen, canClose: bool
    first, last: int
    count, origCount: int ## Delimiters left and delimiters in the run.
    prevDelim, nextDelim: int ## The delimiter stack, linked through items.
    opens, closes, closesTail: int ## Lists of emphasis marks, or -1.
    pair: int ## The close of a link or image opener.
    destFirst, destLast, titleFirst, titleLast: int ## Ranges in `extra`.

  Mark = object
    kind: DocKind
    next: int

  Bracket = object
    item: int
    index: int ## Where the `[` is in the subject.
    image, active, bracketAfter: bool
    prevDelim: int ## The delimiter stack top when the bracket opened.

  MarkdownParser = object
    source: string
    options: MarkdownOptions
    blocks: seq[MdBlock]
    lines: seq[MdLine]
    alignments: seq[DocAlignment]
    refs: Table[string, LinkRef]
    tip, oldTip, lastMatched: int
    lineNumber: int
    lineStart, lineEnd: int
    offset, column: int
    nextNonspace, nextNonspaceColumn, indent: int
    indented, blank, partiallyConsumedTab, allClosed, lineConsumed: bool
    # Inline state, reused for every block.
    subject: string
    pos: int
    items: seq[Item]
    marks: seq[Mark]
    brackets: seq[Bracket]
    delimTop: int
    extra: string
    dest, title, scratch: string
    base: int ## The builder's source offset where this document starts.

const
  CodeIndent = 4
  AsciiPunctuation = {
    '!', '"', '#', '$', '%', '&', '\'', '(', ')', '*', '+', ',', '-', '.', '/', ':',
    ';', '<', '=', '>', '?', '@', '[', '\\', ']', '^', '_', '`', '{', '|', '}', '~',
  }
  SpaceOrTab = {' ', '\t'}
  WhitespaceChars = {' ', '\t', '\n', '\v', '\f', '\r'}
  AcceptsLines = {bkParagraph, bkCodeBlock, bkHtmlBlock, bkTable}
  ParagraphLike = {bkParagraph, bkTable} ## Blocks that block starts may interrupt.
  BlockTags = [
    "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption",
    "center", "col", "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt",
    "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1",
    "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend",
    "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup",
    "option", "p", "param", "section", "source", "summary", "table", "tbody", "td",
    "tfoot", "th", "thead", "title", "tr", "track", "ul",
  ]
  EmailLocalChars = {
    'a' .. 'z',
    'A' .. 'Z',
    '0' .. '9',
    '.',
    '!',
    '#',
    '$',
    '%',
    '&',
    '\'',
    '*',
    '+',
    '/',
    '=',
    '?',
    '^',
    '_',
    '`',
    '{',
    '|',
    '}',
    '~',
    '-',
  }

proc addRange(output: var string, text: string, first, last: int) =
  ## Add `text[first ..< last]` without a temporary string.
  if last > first:
    let start = output.len
    output.setLen(start + last - first)
    copyMem(addr output[start], unsafeAddr text[first], last - first)

# Character classes ---------------------------------------------------------

func isUnicodeWhitespace(rune: Rune): bool =
  ## Unicode's Zs category, tab, line feed, form feed and carriage return.
  case int(rune)
  of 0x09,
      0x0A,
      0x0C,
      0x0D,
      0x20,
      0xA0,
      0x1680,
      0x2000 .. 0x200A,
      0x202F,
      0x205F,
      0x3000:
    true
  else:
    false

func isUnicodePunctuation(rune: Rune): bool =
  ## ASCII punctuation and the common ranges of Unicode's P categories.
  let code = int(rune)
  if code < 0x80:
    return char(code) in AsciiPunctuation
  case code
  of 0xA1,
      0xA7,
      0xAB,
      0xB6,
      0xB7,
      0xBB,
      0xBF,
      0x37E,
      0x387,
      0x55A .. 0x55F,
      0x589,
      0x58A,
      0x5BE,
      0x5C0,
      0x5C3,
      0x5C6,
      0x5F3,
      0x5F4,
      0x609,
      0x60A,
      0x60C,
      0x60D,
      0x61B,
      0x61E,
      0x61F,
      0x66A .. 0x66D,
      0x6D4,
      0x964,
      0x965,
      0x970,
      0xE4F,
      0xE5A,
      0xE5B,
      0x2010 .. 0x2027,
      0x2030 .. 0x2043,
      0x2045 .. 0x2051,
      0x2053 .. 0x205E,
      0x207D,
      0x207E,
      0x208D,
      0x208E,
      0x2308 .. 0x230B,
      0x2329,
      0x232A,
      0x2768 .. 0x2775,
      0x27C5,
      0x27C6,
      0x27E6 .. 0x27EF,
      0x2983 .. 0x2998,
      0x29D8 .. 0x29DB,
      0x29FC,
      0x29FD,
      0x2CF9 .. 0x2CFC,
      0x2CFE,
      0x2CFF,
      0x2E00 .. 0x2E2E,
      0x2E30 .. 0x2E4F,
      0x3001 .. 0x3003,
      0x3008 .. 0x3011,
      0x3014 .. 0x301F,
      0x3030,
      0x303D,
      0x30A0,
      0x30FB,
      0xFE10 .. 0xFE19,
      0xFE30 .. 0xFE52,
      0xFE54 .. 0xFE61,
      0xFE63,
      0xFE68,
      0xFE6A,
      0xFE6B,
      0xFF01 .. 0xFF03,
      0xFF05 .. 0xFF0A,
      0xFF0C .. 0xFF0F,
      0xFF1A,
      0xFF1B,
      0xFF1F,
      0xFF20,
      0xFF3B .. 0xFF3D,
      0xFF3F,
      0xFF5B,
      0xFF5D,
      0xFF5F .. 0xFF65:
    true
  else:
    false

func runeBefore(text: string, pos: int): Rune =
  ## The character ending just before `pos`, or a line feed at the start.
  if pos <= 0:
    return Rune('\n')
  var first = pos - 1
  while first > 0 and pos - first < 4 and (ord(text[first]) and 0xC0) == 0x80:
    dec first
  text.runeAt(first)

func runeFrom(text: string, pos: int): Rune =
  ## The character at `pos`, or a line feed at the end.
  if pos >= text.len:
    Rune('\n')
  else:
    text.runeAt(pos)

# Entities and escapes ------------------------------------------------------

proc matchEntity(text: string, pos: int, output: var string): int =
  ## Decode the entity at `text[pos] == '&'` into `output` and return its
  ## length, or return 0, adding nothing, when there is none.
  var index = pos + 1
  if index < text.len and text[index] == '#':
    inc index
    var
      hex = false
      code = 0
      digits = 0
    if index < text.len and text[index] in {'x', 'X'}:
      hex = true
      inc index
    while index < text.len and digits < (if hex: 6 else: 7):
      let character = text[index]
      if character in Digits:
        code = code * (if hex: 16 else: 10) + ord(character) - ord('0')
      elif hex and character in {'a' .. 'f'}:
        code = code * 16 + ord(character) - ord('a') + 10
      elif hex and character in {'A' .. 'F'}:
        code = code * 16 + ord(character) - ord('A') + 10
      else:
        break
      inc digits
      inc index
    if digits == 0 or index >= text.len or text[index] != ';':
      return 0
    if code == 0 or code > 0x10FFFF or code in 0xD800 .. 0xDFFF:
      code = 0xFFFD
    output.add Rune(code)
    return index + 1 - pos
  let nameStart = index
  if index >= text.len or text[index] notin Letters:
    return 0
  while index < text.len and text[index] in Letters + Digits and index - nameStart < 32:
    inc index
  if index - nameStart < 2 or index >= text.len or text[index] != ';':
    return 0
  let value = namedCharRef(text.toOpenArray(nameStart, index - 1))
  if value.len == 0:
    return 0
  output.add value
  index + 1 - pos

proc addUnescaped(output: var string, text: string, first, last: int) =
  ## Add `text[first ..< last]`, resolving backslash escapes and entities.
  var index = first
  while index < last:
    let character = text[index]
    if character == '\\' and index + 1 < last and text[index + 1] in AsciiPunctuation:
      output.add text[index + 1]
      index += 2
    elif character == '&':
      let used = matchEntity(text.substr(0, last - 1), index, output)
      if used > 0:
        index += used
      else:
        output.add '&'
        inc index
    else:
      output.add character
      inc index

proc unescaped(text: string, first, last: int): string =
  result.addUnescaped(text, first, last)

# Line scanning --------------------------------------------------------------

proc peek(p: MarkdownParser, index: int): char {.inline.} =
  ## The character at `index` in the current line, or NUL past its end.
  if index < p.lineEnd:
    p.source[index]
  else:
    '\0'

proc findNextNonspace(p: var MarkdownParser) =
  var
    index = p.offset
    column = p.column
  while index < p.lineEnd:
    let character = p.source[index]
    if character == ' ':
      inc index
      inc column
    elif character == '\t':
      inc index
      column += 4 - column mod 4
    else:
      break
  p.blank = index >= p.lineEnd
  p.nextNonspace = index
  p.nextNonspaceColumn = column
  p.indent = column - p.column
  p.indented = p.indent >= CodeIndent

proc advanceOffset(p: var MarkdownParser, count: int, columns: bool) =
  var count = count
  while count > 0 and p.offset < p.lineEnd:
    if p.source[p.offset] == '\t':
      let toTab = 4 - p.column mod 4
      if columns:
        p.partiallyConsumedTab = toTab > count
        let advance = min(toTab, count)
        p.column += advance
        if not p.partiallyConsumedTab:
          inc p.offset
        count -= advance
      else:
        p.partiallyConsumedTab = false
        p.column += toTab
        inc p.offset
        dec count
    else:
      p.partiallyConsumedTab = false
      inc p.offset
      inc p.column
      dec count

proc advanceNextNonspace(p: var MarkdownParser) =
  p.offset = p.nextNonspace
  p.column = p.nextNonspaceColumn
  p.partiallyConsumedTab = false

proc addLine(p: var MarkdownParser) =
  var line = MdLine(first: p.offset, last: p.lineEnd)
  if p.partiallyConsumedTab:
    inc line.first # Skip the tab and add the spaces it stood for.
    line.pad = 4 - p.column mod 4
  p.lines.add line
  inc p.blocks[p.tip].lineCount

proc isBlankRange(text: string, first, last: int): bool =
  for index in first ..< last:
    if text[index] notin WhitespaceChars:
      return false
  true

# Block tree -----------------------------------------------------------------

func canContain(parent, child: BlockKind): bool =
  case parent
  of bkDocument, bkBlockquote, bkItem:
    child != bkItem
  of bkList:
    child == bkItem
  else:
    false

proc unlink(p: var MarkdownParser, index: int) =
  let
    parent = p.blocks[index].parent
    prev = p.blocks[index].prev
    next = p.blocks[index].next
  if prev >= 0:
    p.blocks[prev].next = next
  else:
    p.blocks[parent].firstChild = next
  if next >= 0:
    p.blocks[next].prev = prev
  else:
    p.blocks[parent].lastChild = prev

proc addContent(p: MarkdownParser, index: int, output: var string, skipLines = 0) =
  ## Add a leaf's lines, each followed by a line feed.
  let leaf = p.blocks[index]
  for line in leaf.firstLine + skipLines ..< leaf.firstLine + leaf.lineCount:
    let entry = p.lines[line]
    for _ in 0 ..< entry.pad:
      output.add ' '
    if entry.last > entry.first:
      output.addRange(p.source, entry.first, entry.last)
    output.add '\n'

proc lineIsSpaces(p: MarkdownParser, line: int): bool =
  let entry = p.lines[line]
  for index in entry.first ..< entry.last:
    if p.source[index] != ' ':
      return false
  true

proc dropTrailingSpaceLines(p: var MarkdownParser, index: int) =
  while p.blocks[index].lineCount > 0 and
      p.lineIsSpaces(p.blocks[index].firstLine + p.blocks[index].lineCount - 1):
    dec p.blocks[index].lineCount

proc endsWithBlankLine(p: MarkdownParser, index: int): bool =
  var index = index
  while index >= 0:
    if p.blocks[index].lastLineBlank:
      return true
    if p.blocks[index].kind in {bkList, bkItem}:
      index = p.blocks[index].lastChild
    else:
      return false

proc parseReference(p: var MarkdownParser): int

proc finalizeParagraph(p: var MarkdownParser, index: int) =
  p.subject.setLen(0)
  p.addContent(index, p.subject)
  p.pos = p.blocks[index].contentSkip
  while p.pos < p.subject.len and p.subject[p.pos] == '[':
    let used = p.parseReference()
    if used == 0:
      break
  p.blocks[index].contentSkip = p.pos
  if p.blocks[index].lineCount == 0 or
      (p.pos > 0 and p.subject.isBlankRange(p.pos, p.subject.len)):
    p.unlink(index)

proc finalize(p: var MarkdownParser, index: int) =
  let above = p.blocks[index].parent
  p.blocks[index].open = false
  case p.blocks[index].kind
  of bkParagraph:
    p.finalizeParagraph(index)
  of bkCodeBlock:
    if not p.blocks[index].fenced:
      p.dropTrailingSpaceLines(index)
  of bkHtmlBlock:
    p.dropTrailingSpaceLines(index)
  of bkList:
    var item = p.blocks[index].firstChild
    block scan:
      while item >= 0:
        let next = p.blocks[item].next
        if p.endsWithBlankLine(item) and next >= 0:
          p.blocks[index].tight = false
          break scan
        var child = p.blocks[item].firstChild
        while child >= 0:
          if p.endsWithBlankLine(child) and (next >= 0 or p.blocks[child].next >= 0):
            p.blocks[index].tight = false
            break scan
          child = p.blocks[child].next
        item = next
  else:
    discard
  p.tip = above

proc addChild(p: var MarkdownParser, kind: BlockKind): int =
  while not canContain(p.blocks[p.tip].kind, kind):
    p.finalize(p.tip)
  let parent = p.tip
  result = p.blocks.len
  p.blocks.add MdBlock(
    kind: kind,
    open: true,
    tight: true,
    parent: int32(parent),
    firstChild: -1,
    lastChild: -1,
    prev: p.blocks[parent].lastChild,
    next: -1,
    firstLine: int32(p.lines.len),
    startLine: p.lineNumber,
    sourceStart: p.lineStart,
  )
  let last = p.blocks[parent].lastChild
  if last >= 0:
    p.blocks[last].next = int32(result)
  else:
    p.blocks[parent].firstChild = int32(result)
  p.blocks[parent].lastChild = int32(result)
  p.tip = result

proc closeUnmatchedBlocks(p: var MarkdownParser) =
  if not p.allClosed:
    while p.oldTip != p.lastMatched:
      let parent = p.blocks[p.oldTip].parent
      p.finalize(p.oldTip)
      p.oldTip = parent
    p.allClosed = true

# HTML scanning ----------------------------------------------------------------

proc scanTagName(text: string, pos, last: int): int =
  ## The end of a tag name starting at `pos`, or -1.
  if pos >= last or text[pos] notin Letters:
    return -1
  result = pos + 1
  while result < last and text[result] in Letters + Digits + {'-'}:
    inc result

proc skipWhitespace(text: string, pos, last: int): int =
  result = pos
  while result < last and text[result] in WhitespaceChars:
    inc result

proc scanOpenTag(text: string, pos, last: int): int =
  ## The end of an open tag at `text[pos] == '<'`, or -1.
  var index = scanTagName(text, pos + 1, last)
  if index < 0:
    return -1
  while true:
    let afterSpace = skipWhitespace(text, index, last)
    if afterSpace == index or afterSpace >= last or
        text[afterSpace] notin Letters + {'_', ':'}:
      index = afterSpace
      break
    index = afterSpace + 1
    while index < last and text[index] in Letters + Digits + {'_', '.', ':', '-'}:
      inc index
    let beforeValue = skipWhitespace(text, index, last)
    if beforeValue < last and text[beforeValue] == '=':
      var value = skipWhitespace(text, beforeValue + 1, last)
      if value >= last:
        return -1
      let quote = text[value]
      if quote in {'"', '\''}:
        let close = text.find(quote, value + 1)
        if close < 0 or close >= last:
          return -1
        index = close + 1
      else:
        let first = value
        while value < last and
            text[value] notin {'"', '\'', '=', '<', '>', '`', '\0' .. ' '}:
          inc value
        if value == first:
          return -1
        index = value
  if index < last and text[index] == '/':
    inc index
  if index < last and text[index] == '>':
    return index + 1
  -1

proc scanCloseTag(text: string, pos, last: int): int =
  ## The end of a closing tag at `text[pos] == '<'`, or -1.
  if pos + 1 >= last or text[pos + 1] != '/':
    return -1
  let name = scanTagName(text, pos + 2, last)
  if name < 0:
    return -1
  let index = skipWhitespace(text, name, last)
  if index < last and text[index] == '>':
    index + 1
  else:
    -1

proc findIn(text, pattern: string, pos, last: int): int =
  result = text.find(pattern, pos)
  if result < 0 or result + pattern.len > last:
    result = -1

proc scanHtmlTag(text: string, pos, last: int): int =
  ## The end of the raw HTML tag, comment, declaration, processing
  ## instruction or CDATA section at `text[pos] == '<'`, or -1.
  if pos + 1 >= last:
    return -1
  case text[pos + 1]
  of '/':
    scanCloseTag(text, pos, last)
  of '?':
    let close = text.findIn("?>", pos + 2, last)
    if close < 0:
      -1
    else:
      close + 2
  of '!':
    if text.continuesWith("<!--", pos):
      let first = pos + 4
      if text.continuesWith("-->", first):
        return first + 3
      if first < last and text[first] == '>':
        return -1
      if text.continuesWith("->", first):
        return -1
      let dashes = text.findIn("--", first, last)
      if dashes < 0 or dashes + 2 >= last or text[dashes + 2] != '>':
        return -1
      dashes + 3
    elif text.continuesWith("<![CDATA[", pos):
      let close = text.findIn("]]>", pos + 9, last)
      if close < 0:
        -1
      else:
        close + 3
    elif pos + 2 < last and text[pos + 2] in Letters:
      var index = pos + 2
      while index < last and text[index] in Letters:
        inc index
      if index >= last or text[index] notin WhitespaceChars:
        return -1
      let close = text.find('>', index)
      if close < 0 or close >= last:
        -1
      else:
        close + 1
    else:
      -1
  else:
    scanOpenTag(text, pos, last)

proc htmlBlockStart(p: MarkdownParser, pos: int, kind: int): bool =
  ## Whether the line at `pos` starts an HTML block of type `kind`.
  let rest = p.lineEnd
  template startsWithTag(names: openArray[string], allowSlash: bool): bool =
    var matched = false
    var index = pos + 1
    if allowSlash and index < rest and p.source[index] == '/':
      inc index
    let nameEnd = scanTagName(p.source, index, rest)
    if nameEnd > 0 and p.source.substr(index, nameEnd - 1).toLowerAscii() in names:
      matched =
        nameEnd >= rest or p.source[nameEnd] in WhitespaceChars + {'>'} or
        (allowSlash and p.source.continuesWith("/>", nameEnd))
    matched

  case kind
  of 1:
    startsWithTag(["script", "pre", "style"], false)
  of 2:
    p.source.continuesWith("<!--", pos)
  of 3:
    p.source.continuesWith("<?", pos)
  of 4:
    p.source.continuesWith("<!", pos) and pos + 2 < rest and
      p.source[pos + 2] in {'A' .. 'Z'}
  of 5:
    p.source.continuesWith("<![CDATA[", pos)
  of 6:
    startsWithTag(BlockTags, true)
  else:
    var close = scanOpenTag(p.source, pos, rest)
    if close < 0:
      close = scanCloseTag(p.source, pos, rest)
    close >= 0 and p.source.isBlankRange(close, rest)

proc htmlBlockEnds(p: MarkdownParser, kind, first, last: int): bool =
  let line = p.source.substr(first, last - 1)
  case kind
  of 1:
    let lower = line.toLowerAscii()
    "</script>" in lower or "</pre>" in lower or "</style>" in lower
  of 2:
    "-->" in line
  of 3:
    "?>" in line
  of 4:
    '>' in line
  of 5:
    "]]>" in line
  else:
    false

# Tables -----------------------------------------------------------------------

proc tableCells(text: string, first, last: int): seq[(int, int)] =
  ## The trimmed cells of a table row, split at unescaped pipes.
  var
    a = first
    b = last
  while a < b and text[a] in WhitespaceChars:
    inc a
  while b > a and text[b - 1] in WhitespaceChars:
    dec b
  if a < b and text[a] == '|':
    inc a
  if b > a and text[b - 1] == '|':
    var slashes = 0
    while b - 2 - slashes >= a and text[b - 2 - slashes] == '\\':
      inc slashes
    if slashes mod 2 == 0:
      dec b
  var
    start = a
    index = a
  while index < b:
    if text[index] == '\\':
      index += 2
      continue
    if text[index] == '|':
      result.add (start, index)
      start = index + 1
    inc index
  result.add (start, b)
  for cell in result.mitems:
    while cell[0] < cell[1] and text[cell[0]] in WhitespaceChars:
      inc cell[0]
    while cell[1] > cell[0] and text[cell[1] - 1] in WhitespaceChars:
      dec cell[1]

proc delimiterRow(p: MarkdownParser, aligns: var seq[DocAlignment]): bool =
  ## Parse the current line as a table's delimiter row.
  if p.source.findIn("|", p.nextNonspace, p.lineEnd) < 0:
    return false
  for (first, last) in tableCells(p.source, p.nextNonspace, p.lineEnd):
    var
      a = first
      b = last
    let left = a < b and p.source[a] == ':'
    if left:
      inc a
    let right = b > a and p.source[b - 1] == ':'
    if right:
      dec b
    if a >= b:
      return false
    for index in a ..< b:
      if p.source[index] != '-':
        return false
    aligns.add(
      if left and right:
        daCenter
      elif right:
        daRight
      elif left:
        daLeft
      else:
        daNone
    )
  aligns.len > 0

# Block starts ------------------------------------------------------------------

proc parseListMarker(p: var MarkdownParser, container: int, data: var ListData): bool =
  if p.indent >= 4:
    return false
  var index = p.nextNonspace
  let first = p.peek(index)
  data = ListData(markerOffset: p.indent)
  var markerLen = 0
  if first in {'*', '+', '-'}:
    data.marker = first
    markerLen = 1
  elif first in Digits:
    var digits = 0
    var number = 0
    while digits < 9 and p.peek(index) in Digits:
      number = number * 10 + ord(p.peek(index)) - ord('0')
      inc digits
      inc index
    let delimiter = p.peek(index)
    if delimiter notin {'.', ')'}:
      return false
    if p.blocks[container].kind == bkParagraph and number != 1:
      return false
    data.ordered = true
    data.start = number
    data.marker = delimiter
    markerLen = digits + 1
  else:
    return false
  let after = p.peek(p.nextNonspace + markerLen)
  if after notin {'\0', ' ', '\t'}:
    return false
  if p.blocks[container].kind == bkParagraph and
      p.source.isBlankRange(p.nextNonspace + markerLen, p.lineEnd):
    return false
  p.advanceNextNonspace()
  p.advanceOffset(markerLen, true)
  let
    spacesStartColumn = p.column
    spacesStartOffset = p.offset
  while true:
    p.advanceOffset(1, true)
    if not (p.column - spacesStartColumn < 5 and p.peek(p.offset) in SpaceOrTab):
      break
  let
    blankItem = p.peek(p.offset) == '\0'
    spacesAfterMarker = p.column - spacesStartColumn
  if spacesAfterMarker >= 5 or spacesAfterMarker < 1 or blankItem:
    data.padding = markerLen + 1
    p.column = spacesStartColumn
    p.offset = spacesStartOffset
    if p.peek(p.offset) in SpaceOrTab:
      p.advanceOffset(1, true)
  else:
    data.padding = markerLen + spacesAfterMarker
  true

proc startBlock(p: var MarkdownParser, container: int): int =
  ## Try each block start in CommonMark's order. Returns 0 when none
  ## matched, 1 for a container and 2 for a leaf.
  let first = p.peek(p.nextNonspace)
  # Block quote.
  if not p.indented and first == '>':
    p.advanceNextNonspace()
    p.advanceOffset(1, false)
    if p.peek(p.offset) in SpaceOrTab:
      p.advanceOffset(1, true)
    p.closeUnmatchedBlocks()
    discard p.addChild(bkBlockquote)
    return 1
  # ATX heading.
  if not p.indented and first == '#':
    var index = p.nextNonspace
    while p.peek(index) == '#':
      inc index
    let level = index - p.nextNonspace
    if level <= 6 and p.peek(index) in {'\0', ' ', '\t'}:
      while p.peek(index) in SpaceOrTab:
        inc index
      p.advanceNextNonspace()
      p.advanceOffset(index - p.nextNonspace, false)
      p.closeUnmatchedBlocks()
      let heading = p.addChild(bkHeading)
      p.blocks[heading].level = int8(level)
      var last = p.lineEnd
      while last > p.offset and p.source[last - 1] in SpaceOrTab:
        dec last
      var hashes = last
      while hashes > p.offset and p.source[hashes - 1] == '#':
        dec hashes
      if hashes < last:
        if p.source.isBlankRange(p.offset, hashes):
          last = p.offset
        elif p.source[hashes - 1] in SpaceOrTab:
          last = hashes
      p.lines.add MdLine(first: p.offset, last: max(p.offset, last))
      p.blocks[heading].lineCount = 1
      p.advanceOffset(p.lineEnd - p.offset, false)
      return 2
  # Fenced code block.
  if not p.indented and first in {'`', '~'}:
    var index = p.nextNonspace
    while p.peek(index) == first:
      inc index
    let length = index - p.nextNonspace
    if length >= 3 and (first == '~' or p.source.findIn("`", index, p.lineEnd) < 0):
      p.closeUnmatchedBlocks()
      let code = p.addChild(bkCodeBlock)
      p.blocks[code].fenced = true
      p.blocks[code].fenceLength = length
      p.blocks[code].fenceChar = first
      p.blocks[code].fenceOffset = p.indent
      p.advanceNextNonspace()
      p.advanceOffset(length, false)
      return 2
  # HTML block.
  if not p.indented and first == '<':
    for kind in 1 .. 7:
      if p.htmlBlockStart(p.nextNonspace, kind) and (
        kind < 7 or (
          p.blocks[container].kind notin ParagraphLike and
          not (not p.allClosed and not p.blank and p.blocks[p.tip].kind == bkParagraph)
        )
      ):
        p.closeUnmatchedBlocks()
        let html = p.addChild(bkHtmlBlock)
        p.blocks[html].htmlType = int8(kind)
        return 2
  # Table (GitHub): a delimiter row under a paragraph's last line.
  if p.options.gfm and not p.indented and container == p.tip and
      p.blocks[container].kind == bkParagraph and first in {'|', ':', '-'}:
    var aligns: seq[DocAlignment]
    let header = p.lines.high
    if p.delimiterRow(aligns) and
        p.blocks[container].firstLine + p.blocks[container].lineCount - 1 == header and
        tableCells(p.source, p.lines[header].first, p.lines[header].last).len ==
        aligns.len:
      dec p.blocks[container].lineCount
      let table = p.addChild(bkTable)
      p.blocks[table].firstLine = int32(header)
      p.blocks[table].lineCount = 1
      p.blocks[table].sourceStart = p.lines[header].first
      p.blocks[table].alignStart = p.alignments.len
      p.blocks[table].columns = aligns.len
      p.alignments.add aligns
      p.lineConsumed = true
      p.advanceOffset(p.lineEnd - p.offset, false)
      return 2
  # Setext heading.
  if not p.indented and p.blocks[container].kind == bkParagraph and first in {'=', '-'}:
    var index = p.nextNonspace
    while p.peek(index) == first:
      inc index
    if p.source.isBlankRange(index, p.lineEnd):
      p.closeUnmatchedBlocks()
      p.subject.setLen(0)
      p.addContent(container, p.subject)
      p.pos = p.blocks[container].contentSkip
      while p.pos < p.subject.len and p.subject[p.pos] == '[':
        if p.parseReference() == 0:
          break
      p.blocks[container].contentSkip = p.pos
      if p.pos < p.subject.len:
        p.blocks[container].kind = bkHeading
        p.blocks[container].level = (if first == '=': 1 else: 2)
        p.advanceOffset(p.lineEnd - p.offset, false)
        return 2
  # Thematic break.
  if not p.indented and first in {'*', '-', '_'}:
    var
      count = 0
      index = p.nextNonspace
      valid = true
    while index < p.lineEnd:
      let character = p.source[index]
      if character == first:
        inc count
      elif character notin SpaceOrTab:
        valid = false
        break
      inc index
    if valid and count >= 3:
      p.closeUnmatchedBlocks()
      discard p.addChild(bkThematicBreak)
      p.advanceOffset(p.lineEnd - p.offset, false)
      return 2
  # List item.
  if not p.indented or p.blocks[container].kind == bkList:
    var data: ListData
    if p.parseListMarker(container, data):
      p.closeUnmatchedBlocks()
      let tip = p.blocks[p.tip]
      if tip.kind != bkList or tip.list.ordered != data.ordered or
          tip.list.marker != data.marker:
        let list = p.addChild(bkList)
        p.blocks[list].list = data
      let item = p.addChild(bkItem)
      p.blocks[item].list = data
      return 1
  # Indented code block.
  if p.indented and p.blocks[p.tip].kind notin ParagraphLike and not p.blank:
    p.advanceOffset(CodeIndent, true)
    p.closeUnmatchedBlocks()
    discard p.addChild(bkCodeBlock)
    return 2
  0

proc continueBlock(p: var MarkdownParser, index: int): int =
  ## 0 when the block continues, 1 when it does not, and 2 when the line
  ## closed a fence and is used up.
  case p.blocks[index].kind
  of bkDocument, bkList:
    0
  of bkBlockquote:
    if not p.indented and p.peek(p.nextNonspace) == '>':
      p.advanceNextNonspace()
      p.advanceOffset(1, false)
      if p.peek(p.offset) in SpaceOrTab:
        p.advanceOffset(1, true)
      0
    else:
      1
  of bkItem:
    let width = p.blocks[index].list.markerOffset + p.blocks[index].list.padding
    if p.blank:
      if p.blocks[index].firstChild < 0:
        return 1
      p.advanceNextNonspace()
    elif p.indent >= width:
      p.advanceOffset(width, true)
    else:
      return 1
    0
  of bkHeading, bkThematicBreak:
    1
  of bkCodeBlock:
    if p.blocks[index].fenced:
      let fenceChar = p.blocks[index].fenceChar
      if p.indent <= 3 and p.peek(p.nextNonspace) == fenceChar:
        var close = p.nextNonspace
        while p.peek(close) == fenceChar:
          inc close
        var rest = close
        while p.peek(rest) == ' ':
          inc rest
        if close - p.nextNonspace >= p.blocks[index].fenceLength and rest >= p.lineEnd:
          p.finalize(index)
          return 2
      var skip = p.blocks[index].fenceOffset
      while skip > 0 and p.peek(p.offset) in SpaceOrTab:
        p.advanceOffset(1, true)
        dec skip
    elif p.indent >= CodeIndent:
      p.advanceOffset(CodeIndent, true)
    elif p.blank:
      p.advanceNextNonspace()
    else:
      return 1
    0
  of bkHtmlBlock:
    if p.blank and p.blocks[index].htmlType in {6, 7}: 1 else: 0
  of bkParagraph, bkTable:
    if p.blank: 1 else: 0

proc maybeSpecial(p: MarkdownParser, character: char): bool =
  character in {'#', '`', '~', '*', '+', '_', '=', '<', '>', '-', '0' .. '9'} or
    (p.options.gfm and character in {'|', ':'})

proc incorporateLine(p: var MarkdownParser) =
  var
    allMatched = true
    container = 0
  p.oldTip = p.tip
  p.offset = p.lineStart
  p.column = 0
  p.blank = false
  p.partiallyConsumedTab = false
  p.lineConsumed = false
  inc p.lineNumber
  while true:
    let last = p.blocks[container].lastChild
    if last < 0 or not p.blocks[last].open:
      break
    container = last
    p.findNextNonspace()
    case p.continueBlock(container)
    of 0:
      discard
    of 1:
      allMatched = false
    else:
      return
    if not allMatched:
      container = p.blocks[container].parent
      break
  p.allClosed = container == p.oldTip
  p.lastMatched = container
  var matchedLeaf = p.blocks[container].kind in AcceptsLines - ParagraphLike
  while not matchedLeaf:
    p.findNextNonspace()
    if not p.indented and not p.maybeSpecial(p.peek(p.nextNonspace)):
      p.advanceNextNonspace()
      break
    case p.startBlock(container)
    of 1:
      container = p.tip
    of 2:
      container = p.tip
      matchedLeaf = true
    else:
      p.advanceNextNonspace()
      break
  if not p.allClosed and not p.blank and p.blocks[p.tip].kind == bkParagraph:
    p.addLine() # A lazy continuation line.
    return
  p.closeUnmatchedBlocks()
  if p.blank and p.blocks[container].lastChild >= 0:
    p.blocks[p.blocks[container].lastChild].lastLineBlank = true
  let kind = p.blocks[container].kind
  let lastLineBlank =
    p.blank and
    not (
      kind == bkBlockquote or (kind == bkCodeBlock and p.blocks[container].fenced) or (
        kind == bkItem and p.blocks[container].firstChild < 0 and
        p.blocks[container].startLine == p.lineNumber
      )
    )
  var up = container
  while up >= 0:
    p.blocks[up].lastLineBlank = lastLineBlank
    up = p.blocks[up].parent
  if kind in AcceptsLines:
    if not p.lineConsumed:
      p.addLine()
    if kind == bkHtmlBlock and p.blocks[container].htmlType in 1 .. 5 and
        p.htmlBlockEnds(p.blocks[container].htmlType, p.offset, p.lineEnd):
      p.finalize(container)
  elif p.offset < p.lineEnd and not p.blank:
    discard p.addChild(bkParagraph)
    p.advanceNextNonspace()
    p.addLine()

proc parseBlocks(p: var MarkdownParser) =
  p.blocks.add MdBlock(
    kind: bkDocument,
    open: true,
    parent: -1,
    firstChild: -1,
    lastChild: -1,
    prev: -1,
    next: -1,
  )
  p.tip = 0
  var start = 0
  while start < p.source.len:
    var stop = start
    while stop < p.source.len and p.source[stop] notin {'\n', '\r'}:
      inc stop
    p.lineStart = start
    p.lineEnd = stop
    p.incorporateLine()
    start = stop
    if start < p.source.len:
      if p.source[start] == '\r' and start + 1 < p.source.len and
          p.source[start + 1] == '\n':
        start += 2
      else:
        inc start
  while p.tip >= 0:
    p.finalize(p.tip)

# Inline parsing -----------------------------------------------------------------

proc addItem(p: var MarkdownParser, kind: ItemKind, first, last: int, inExtra = false) =
  p.items.add Item(
    kind: kind,
    inExtra: inExtra,
    first: first,
    last: last,
    prevDelim: -1,
    nextDelim: -1,
    opens: -1,
    closes: -1,
    closesTail: -1,
    pair: -1,
  )

proc addTextItem(p: var MarkdownParser, first, last: int) =
  ## Add subject text, extending the previous text item when it is adjacent.
  if p.items.len > 0:
    let previous = addr p.items[^1]
    if previous.kind == ikText and not previous.inExtra and previous.last == first:
      previous.last = last
      return
  p.addItem(ikText, first, last)

proc addExtraItem(p: var MarkdownParser, kind: ItemKind, text: string) =
  let first = p.extra.len
  p.extra.add text
  p.addItem(kind, first, p.extra.len, inExtra = true)

proc itemText(p: MarkdownParser, item: Item): string =
  if item.inExtra:
    p.extra.substr(item.first, item.last - 1)
  else:
    p.subject.substr(item.first, item.last - 1)

proc skipSpnl(p: var MarkdownParser) =
  ## Skip spaces, at most one line feed, and spaces.
  while p.pos < p.subject.len and p.subject[p.pos] == ' ':
    inc p.pos
  if p.pos < p.subject.len and p.subject[p.pos] == '\n':
    inc p.pos
    while p.pos < p.subject.len and p.subject[p.pos] == ' ':
      inc p.pos

proc parseLinkLabel(p: var MarkdownParser): int =
  ## The length of the link label at `pos`, brackets included, advancing past
  ## it; 0 when there is none.
  if p.pos >= p.subject.len or p.subject[p.pos] != '[':
    return 0
  var index = p.pos + 1
  while index < p.subject.len:
    case p.subject[index]
    of '\\':
      index += 2
      continue
    of '[':
      return 0
    of ']':
      if index - p.pos - 1 > 999:
        return 0
      result = index + 1 - p.pos
      p.pos = index + 1
      return
    else:
      inc index
  0

proc parseLinkDestination(p: var MarkdownParser): bool =
  ## Read a link destination into `dest`, advancing past it.
  p.dest.setLen(0)
  if p.pos < p.subject.len and p.subject[p.pos] == '<':
    var index = p.pos + 1
    while index < p.subject.len:
      let character = p.subject[index]
      if character == '\\' and index + 1 < p.subject.len and p.subject[index + 1] != '\n':
        index += 2
      elif character == '>':
        p.dest.addUnescaped(p.subject, p.pos + 1, index)
        p.pos = index + 1
        return true
      elif character in {'<', '\n'}:
        return false
      else:
        inc index
    return false
  let start = p.pos
  var openParens = 0
  while p.pos < p.subject.len:
    let character = p.subject[p.pos]
    if character == '\\' and p.pos + 1 < p.subject.len and
        p.subject[p.pos + 1] in AsciiPunctuation:
      p.pos += 2
    elif character == '(':
      inc p.pos
      inc openParens
    elif character == ')':
      if openParens < 1:
        break
      inc p.pos
      dec openParens
    elif character in WhitespaceChars or ord(character) < 0x20:
      break
    else:
      inc p.pos
  if p.pos == start and (p.pos >= p.subject.len or p.subject[p.pos] != ')'):
    return false
  if openParens != 0:
    p.pos = start
    return false
  p.dest.addUnescaped(p.subject, start, p.pos)
  true

proc parseLinkTitle(p: var MarkdownParser): bool =
  ## Read a link title into `title`, advancing past it.
  p.title.setLen(0)
  if p.pos >= p.subject.len:
    return false
  let opening = p.subject[p.pos]
  let closing =
    case opening
    of '"':
      '"'
    of '\'':
      '\''
    of '(':
      ')'
    else:
      return false
  var index = p.pos + 1
  while index < p.subject.len:
    let character = p.subject[index]
    if character == '\\' and index + 1 < p.subject.len:
      index += 2
      continue
    if character == closing:
      p.title.addUnescaped(p.subject, p.pos + 1, index)
      p.pos = index + 1
      return true
    if opening == '(' and character == '(':
      return false
    inc index
  false

proc matchLineEnd(p: var MarkdownParser): bool =
  ## Skip spaces up to a line feed or the end, or return false.
  var index = p.pos
  while index < p.subject.len and p.subject[index] == ' ':
    inc index
  if index >= p.subject.len:
    p.pos = index
    return true
  if p.subject[index] == '\n':
    p.pos = index + 1
    return true
  false

proc parseReference(p: var MarkdownParser): int =
  ## Parse a link reference definition at `pos` and return its length, or 0.
  let start = p.pos
  let labelLen = p.parseLinkLabel()
  if labelLen == 0:
    return 0
  let label = normalizeLinkLabel(p.subject.toOpenArray(start + 1, start + labelLen - 2))
  if p.pos >= p.subject.len or p.subject[p.pos] != ':':
    p.pos = start
    return 0
  inc p.pos
  p.skipSpnl()
  if not p.parseLinkDestination():
    p.pos = start
    return 0
  let beforeTitle = p.pos
  p.skipSpnl()
  var hasTitle = false
  if p.pos != beforeTitle:
    hasTitle = p.parseLinkTitle()
  if not hasTitle:
    p.title.setLen(0)
    p.pos = beforeTitle
  if not p.matchLineEnd():
    if not hasTitle:
      p.pos = start
      return 0
    p.title.setLen(0)
    p.pos = beforeTitle
    if not p.matchLineEnd():
      p.pos = start
      return 0
  if label.len == 0:
    p.pos = start
    return 0
  if label notin p.refs:
    p.refs[label] = LinkRef(destination: p.dest, title: p.title)
  p.pos - start

proc pushDelimiter(p: var MarkdownParser, item: int) =
  p.items[item].prevDelim = p.delimTop
  if p.delimTop >= 0:
    p.items[p.delimTop].nextDelim = item
  p.delimTop = item

proc removeDelimiter(p: var MarkdownParser, item: int) =
  let
    prev = p.items[item].prevDelim
    next = p.items[item].nextDelim
  if prev >= 0:
    p.items[prev].nextDelim = next
  if next >= 0:
    p.items[next].prevDelim = prev
  else:
    p.delimTop = prev
  p.items[item].prevDelim = -1
  p.items[item].nextDelim = -1

proc handleDelim(p: var MarkdownParser, character: char) =
  let start = p.pos
  while p.pos < p.subject.len and p.subject[p.pos] == character:
    inc p.pos
  let count = p.pos - start
  p.addItem(ikDelim, start, p.pos)
  let item = p.items.high
  p.items[item].delimChar = character
  p.items[item].count = count
  p.items[item].origCount = count
  if character == '~' and count > 2:
    return # Only one or two tildes strike through.
  let
    before = p.subject.runeBefore(start)
    after = p.subject.runeFrom(p.pos)
    afterSpace = isUnicodeWhitespace(after)
    afterPunct = isUnicodePunctuation(after)
    beforeSpace = isUnicodeWhitespace(before)
    beforePunct = isUnicodePunctuation(before)
    leftFlanking = not afterSpace and (not afterPunct or beforeSpace or beforePunct)
    rightFlanking = not beforeSpace and (not beforePunct or afterSpace or afterPunct)
  if character == '_':
    p.items[item].canOpen = leftFlanking and (not rightFlanking or beforePunct)
    p.items[item].canClose = rightFlanking and (not leftFlanking or afterPunct)
  else:
    p.items[item].canOpen = leftFlanking
    p.items[item].canClose = rightFlanking
  if p.items[item].canOpen or p.items[item].canClose:
    p.pushDelimiter(item)

proc addMark(p: var MarkdownParser, opener, closer: int, kind: DocKind) =
  ## Record an emphasis opening at the end of `opener` and closing at the start
  ## of `closer`. Later matches wrap earlier ones.
  p.marks.add Mark(kind: kind, next: p.items[opener].opens)
  p.items[opener].opens = p.marks.high
  p.marks.add Mark(kind: kind, next: -1)
  if p.items[closer].closesTail >= 0:
    p.marks[p.items[closer].closesTail].next = p.marks.high
  else:
    p.items[closer].closes = p.marks.high
  p.items[closer].closesTail = p.marks.high

proc processEmphasis(p: var MarkdownParser, stackBottom: int) =
  if p.delimTop == stackBottom:
    return
  var openersBottom: array[3, array[6, int]]
  for row in openersBottom.mitems:
    for slot in row.mitems:
      slot = stackBottom
  var closer = p.delimTop
  while closer >= 0 and p.items[closer].prevDelim != stackBottom:
    closer = p.items[closer].prevDelim
  while closer >= 0:
    let closing = p.items[closer]
    if not closing.canClose:
      closer = closing.nextDelim
      continue
    let
      character = closing.delimChar
      row =
        case character
        of '*': 0
        of '_': 1
        else: 2
      slot =
        if character == '~':
          closing.origCount
        else:
          (if closing.canOpen: 3 else: 0) + closing.origCount mod 3
    var
      opener = closing.prevDelim
      found = false
    while opener >= 0 and opener != stackBottom and opener != openersBottom[row][slot]:
      let opening = p.items[opener]
      if opening.delimChar == character and opening.canOpen:
        if character == '~':
          if opening.origCount == closing.origCount:
            found = true
            break
        elif not (
          (closing.canOpen or opening.canClose) and closing.origCount mod 3 != 0 and
          (opening.origCount + closing.origCount) mod 3 == 0
        ):
          found = true
          break
      opener = opening.prevDelim
    let oldCloser = closer
    if found:
      let used =
        if character == '~':
          closing.count
        elif closing.count >= 2 and p.items[opener].count >= 2:
          2
        else:
          1
      let kind =
        if character == '~':
          dkStrike
        elif used == 2:
          dkStrong
        else:
          dkEmphasis
      p.items[opener].count -= used
      p.items[closer].count -= used
      p.addMark(opener, closer, kind)
      var between = p.items[closer].prevDelim
      while between >= 0 and between != opener:
        let previous = p.items[between].prevDelim
        p.removeDelimiter(between)
        between = previous
      if p.items[opener].count == 0:
        p.removeDelimiter(opener)
      if p.items[closer].count == 0:
        let next = p.items[closer].nextDelim
        p.removeDelimiter(closer)
        closer = next
    else:
      closer = closing.nextDelim
      openersBottom[row][slot] = p.items[oldCloser].prevDelim
      if not p.items[oldCloser].canOpen:
        p.removeDelimiter(oldCloser)
  while p.delimTop >= 0 and p.delimTop != stackBottom:
    p.removeDelimiter(p.delimTop)

proc parseCloseBracket(p: var MarkdownParser, builder: var DocBuilder) =
  inc p.pos
  let startPos = p.pos
  if p.brackets.len == 0:
    p.addTextItem(startPos - 1, startPos)
    return
  let opener = p.brackets[^1]
  if not opener.active:
    p.addTextItem(startPos - 1, startPos)
    p.brackets.setLen(p.brackets.len - 1)
    return
  var matched = false
  let savePos = p.pos
  if p.pos < p.subject.len and p.subject[p.pos] == '(':
    inc p.pos
    p.skipSpnl()
    if p.parseLinkDestination():
      let afterDest = p.pos
      p.skipSpnl()
      p.title.setLen(0)
      if p.pos > afterDest and p.subject[p.pos - 1] in WhitespaceChars:
        if not p.parseLinkTitle():
          p.title.setLen(0)
      p.skipSpnl()
      if p.pos < p.subject.len and p.subject[p.pos] == ')':
        inc p.pos
        matched = true
    if not matched:
      p.pos = savePos
  if not matched:
    let beforeLabel = p.pos
    let labelLen = p.parseLinkLabel()
    var
      labelFirst = -1
      labelLast = -1
    if labelLen > 2:
      (labelFirst, labelLast) = (beforeLabel + 1, beforeLabel + labelLen - 1)
    elif not opener.bracketAfter and startPos - 1 - (opener.index + 1) <= 999:
      (labelFirst, labelLast) = (opener.index + 1, startPos - 1)
    if labelLen == 0:
      p.pos = savePos
    if labelFirst >= 0:
      let label = normalizeLinkLabel(p.subject.toOpenArray(labelFirst, labelLast - 1))
      if label.len > 0:
        builder.useLinkLabel(label)
        if label in p.refs:
          let reference = p.refs[label]
          p.dest = reference.destination
          p.title = reference.title
          matched = true
  if not matched:
    p.brackets.setLen(p.brackets.len - 1)
    p.pos = startPos
    p.addTextItem(startPos - 1, startPos)
    return
  let open = opener.item
  p.items[open].kind = if opener.image: ikImageOpen else: ikLinkOpen
  p.items[open].destFirst = p.extra.len
  p.extra.add p.dest
  p.items[open].destLast = p.extra.len
  p.items[open].titleFirst = p.extra.len
  p.extra.add p.title
  p.items[open].titleLast = p.extra.len
  p.addItem(ikClose, p.pos, p.pos)
  p.items[open].pair = p.items.high
  p.processEmphasis(opener.prevDelim)
  p.brackets.setLen(p.brackets.len - 1)
  if not opener.image:
    for bracket in p.brackets.mitems:
      if not bracket.image:
        bracket.active = false

proc parseBackticks(p: var MarkdownParser) =
  let start = p.pos
  while p.pos < p.subject.len and p.subject[p.pos] == '`':
    inc p.pos
  let
    ticks = p.pos - start
    afterOpen = p.pos
  var index = afterOpen
  while true:
    let run = p.subject.find('`', index)
    if run < 0:
      break
    var stop = run
    while stop < p.subject.len and p.subject[stop] == '`':
      inc stop
    if stop - run == ticks:
      p.scratch.setLen(0)
      for at in afterOpen ..< run:
        p.scratch.add(
          if p.subject[at] == '\n':
            ' '
          else:
            p.subject[at]
        )
      if p.scratch.len >= 2 and p.scratch[0] == ' ' and p.scratch[^1] == ' ' and
          not p.scratch.isBlankRange(0, p.scratch.len):
        p.scratch = p.scratch[1 ..^ 2]
      p.addExtraItem(ikCode, p.scratch)
      p.pos = stop
      return
    index = stop
  p.pos = afterOpen
  p.addTextItem(start, afterOpen)

proc scanAutolink(p: MarkdownParser, email: var bool): int =
  ## The end of an autolink at `pos`, or -1.
  let text = p.subject
  var index = p.pos + 1
  if index < text.len and text[index] in Letters:
    var scheme = index + 1
    while scheme < text.len and text[scheme] in Letters + Digits + {'.', '+', '-'}:
      inc scheme
    let schemeLen = scheme - index
    if schemeLen in 2 .. 32 and scheme < text.len and text[scheme] == ':':
      var stop = scheme + 1
      while stop < text.len and text[stop] notin {'<', '>', '\0' .. ' '}:
        inc stop
      if stop < text.len and text[stop] == '>':
        email = false
        return stop + 1
  while index < text.len and text[index] in EmailLocalChars:
    inc index
  if index == p.pos + 1 or index >= text.len or text[index] != '@':
    return -1
  inc index
  while true:
    let labelStart = index
    while index < text.len and text[index] in Letters + Digits + {'-'}:
      inc index
    let labelLen = index - labelStart
    if labelLen == 0 or labelLen > 63 or text[labelStart] == '-' or
        text[index - 1] == '-':
      return -1
    if index < text.len and text[index] == '.':
      inc index
      continue
    break
  if index < text.len and text[index] == '>':
    email = true
    return index + 1
  -1

proc parseInline(p: var MarkdownParser, builder: var DocBuilder) =
  let character = p.subject[p.pos]
  case character
  of '\n':
    inc p.pos
    var hard = false
    if p.items.len > 0 and p.items[^1].kind == ikText and not p.items[^1].inExtra and
        p.items[^1].last > p.items[^1].first and p.subject[p.items[^1].last - 1] == ' ':
      var stop = p.items[^1].last
      while stop > p.items[^1].first and p.subject[stop - 1] == ' ':
        dec stop
      hard = p.items[^1].last - stop >= 2
      p.items[^1].last = stop
    p.addItem(if hard: ikHardBreak else: ikSoftBreak, p.pos, p.pos)
    while p.pos < p.subject.len and p.subject[p.pos] == ' ':
      inc p.pos
  of '\\':
    inc p.pos
    if p.pos < p.subject.len and p.subject[p.pos] == '\n':
      inc p.pos
      p.addItem(ikHardBreak, p.pos, p.pos)
      while p.pos < p.subject.len and p.subject[p.pos] == ' ':
        inc p.pos
    elif p.pos < p.subject.len and p.subject[p.pos] in AsciiPunctuation:
      p.addItem(ikText, p.pos, p.pos + 1)
        # Not merged, so it cannot start a delimiter run.
      inc p.pos
    else:
      p.addTextItem(p.pos - 1, p.pos)
  of '`':
    p.parseBackticks()
  of '*', '_':
    p.handleDelim(character)
  of '~':
    if p.options.gfm:
      p.handleDelim(character)
    else:
      p.addTextItem(p.pos, p.pos + 1)
      inc p.pos
  of '[':
    p.addItem(ikBracket, p.pos, p.pos + 1)
    if p.brackets.len > 0:
      p.brackets[^1].bracketAfter = true
    p.brackets.add Bracket(
      item: p.items.high, index: p.pos, active: true, prevDelim: p.delimTop
    )
    inc p.pos
  of '!':
    if p.pos + 1 < p.subject.len and p.subject[p.pos + 1] == '[':
      p.addItem(ikBracket, p.pos, p.pos + 2)
      if p.brackets.len > 0:
        p.brackets[^1].bracketAfter = true
      p.brackets.add Bracket(
        item: p.items.high,
        index: p.pos + 1,
        image: true,
        active: true,
        prevDelim: p.delimTop,
      )
      p.pos += 2
    else:
      p.addTextItem(p.pos, p.pos + 1)
      inc p.pos
  of ']':
    p.parseCloseBracket(builder)
  of '<':
    var email = false
    let stop = p.scanAutolink(email)
    if stop > 0:
      p.dest.setLen(0)
      if email:
        p.dest.add "mailto:"
      p.dest.addRange(p.subject, p.pos + 1, stop - 1)
      p.addItem(ikLinkOpen, p.pos, p.pos)
      let open = p.items.high
      p.items[open].destFirst = p.extra.len
      p.extra.add p.dest
      p.items[open].destLast = p.extra.len
      p.items[open].titleFirst = p.extra.len
      p.items[open].titleLast = p.extra.len
      p.addItem(ikText, p.pos + 1, stop - 1)
      p.addItem(ikClose, stop, stop)
      p.items[open].pair = p.items.high
      p.pos = stop
    else:
      let close = scanHtmlTag(p.subject, p.pos, p.subject.len)
      if close > 0:
        p.addItem(ikHtml, p.pos, close)
        p.pos = close
      else:
        p.addTextItem(p.pos, p.pos + 1)
        inc p.pos
  of '&':
    p.scratch.setLen(0)
    let used = matchEntity(p.subject, p.pos, p.scratch)
    if used > 0:
      p.addExtraItem(ikText, p.scratch)
      p.pos += used
    else:
      p.addTextItem(p.pos, p.pos + 1)
      inc p.pos
  else:
    var stop = p.pos + 1
    while stop < p.subject.len and
        p.subject[stop] notin {'\n', '`', '[', ']', '\\', '!', '<', '&', '*', '_', '~'}:
      inc stop
    p.addTextItem(p.pos, stop)
    p.pos = stop

proc addPlainText(p: MarkdownParser, first, last: int, output: var string) =
  ## The text of `items[first ..< last]` without markup, for image alt text.
  for index in first ..< last:
    let item = p.items[index]
    case item.kind
    of ikText, ikBracket, ikCode, ikHtml:
      output.add p.itemText(item)
    of ikDelim:
      for _ in 0 ..< item.count:
        output.add item.delimChar
    of ikSoftBreak, ikHardBreak:
      output.add '\n'
    else:
      discard

proc emitInlines(p: MarkdownParser, builder: var DocBuilder) =
  var index = 0
  var link = ""
  while index < p.items.len:
    let item = p.items[index]
    case item.kind
    of ikText, ikBracket:
      if item.inExtra:
        builder.addText(p.extra.toOpenArray(item.first, item.last - 1))
      else:
        builder.addText(p.subject.toOpenArray(item.first, item.last - 1))
    of ikSoftBreak:
      builder.leaf(dkSoftBreak)
    of ikHardBreak:
      builder.leaf(dkHardBreak)
    of ikCode, ikHtml:
      let node = builder.open(if item.kind == ikCode: dkCode else: dkHtml)
      let text = p.itemText(item)
      if item.kind == ikCode and not p.options.inlineCodeLanguage.isNil:
        let language = p.options.inlineCodeLanguage(text, link)
        if language.len > 0:
          builder.addAttr(node, dakLanguage, language)
      builder.addText(text)
      builder.close()
    of ikDelim:
      var mark = item.closes
      while mark >= 0:
        builder.close()
        mark = p.marks[mark].next
      if item.count > 0:
        builder.addText(p.subject.toOpenArray(item.first, item.first + item.count - 1))
      mark = item.opens
      while mark >= 0:
        builder.open(p.marks[mark].kind)
        mark = p.marks[mark].next
    of ikLinkOpen:
      if not p.options.inlineCodeLanguage.isNil:
        link = p.extra[item.destFirst ..< item.destLast]
      let node = builder.open(dkLink)
      builder.addAttr(
        node, dakHref, p.extra.toOpenArray(item.destFirst, item.destLast - 1)
      )
      if item.titleLast > item.titleFirst:
        builder.addAttr(
          node, dakTitle, p.extra.toOpenArray(item.titleFirst, item.titleLast - 1)
        )
    of ikImageOpen:
      var alt = ""
      p.addPlainText(index + 1, item.pair, alt)
      let node = builder.leaf(dkImage)
      builder.addAttr(
        node, dakSrc, p.extra.toOpenArray(item.destFirst, item.destLast - 1)
      )
      builder.addAttr(node, dakAlt, alt)
      if item.titleLast > item.titleFirst:
        builder.addAttr(
          node, dakTitle, p.extra.toOpenArray(item.titleFirst, item.titleLast - 1)
        )
      index = item.pair
    of ikClose:
      link.setLen(0)
      builder.close()
    inc index

proc addInlines(p: var MarkdownParser, builder: var DocBuilder) =
  ## Parse `subject` as inline content and add its nodes.
  p.items.setLen(0)
  p.marks.setLen(0)
  p.brackets.setLen(0)
  p.extra.setLen(0)
  p.delimTop = -1
  p.pos = 0
  while p.pos < p.subject.len:
    p.parseInline(builder)
  p.processEmphasis(-1)
  p.emitInlines(builder)

proc setSubject(p: var MarkdownParser, index: int) =
  ## The block's inline content, trimmed.
  p.scratch.setLen(0)
  p.addContent(index, p.scratch)
  var
    first = p.blocks[index].contentSkip
    last = p.scratch.len
  while first < last and p.scratch[first] in WhitespaceChars:
    inc first
  while last > first and p.scratch[last - 1] in WhitespaceChars:
    dec last
  p.subject = p.scratch.substr(first, last - 1)

# Emission ------------------------------------------------------------------------

proc taskState(p: var MarkdownParser, item: int): DocTaskState =
  ## A GitHub task list marker at the start of the item's first paragraph,
  ## which it then skips.
  let child = p.blocks[item].firstChild
  if child < 0 or p.blocks[child].kind != bkParagraph:
    return dtsNone
  p.setSubject(child)
  let text = p.subject
  if text.len < 4 or text[0] != '[' or text[2] != ']' or text[3] notin WhitespaceChars:
    return dtsNone
  result =
    case text[1]
    of ' ': dtsOpen
    of 'x', 'X': dtsDone
    of '-': dtsPartial
    else: dtsNone
  if result != dtsNone:
    # The subject is trimmed, so the marker sits after any leading spaces.
    var skip = p.blocks[child].contentSkip
    p.scratch.setLen(0)
    p.addContent(child, p.scratch)
    while skip < p.scratch.len and p.scratch[skip] in WhitespaceChars:
      inc skip
    p.blocks[child].contentSkip = skip + 3

proc emitTableRow(
    p: var MarkdownParser, builder: var DocBuilder, table: int, line: int, header: bool
) =
  let entry = p.lines[line]
  let cells = tableCells(p.source, entry.first, entry.last)
  builder.open(dkRow)
  for column in 0 ..< p.blocks[table].columns:
    let align = p.alignments[p.blocks[table].alignStart + column]
    builder.open(
      dkCell, (if header: {dfHeaderCell} else: {}), extra = uint16(ord(align))
    )
    if column < cells.len:
      p.subject.setLen(0)
      var index = cells[column][0]
      while index < cells[column][1]:
        if p.source[index] == '\\' and index + 1 < cells[column][1] and
            p.source[index + 1] == '|':
          p.subject.add '|'
          index += 2
        else:
          p.subject.add p.source[index]
          inc index
      p.addInlines(builder)
    builder.close()
  builder.close()

proc emitBlock(p: var MarkdownParser, builder: var DocBuilder, index: int) =
  builder.sourceOffset = p.base + p.blocks[index].sourceStart
  template children() =
    var child = p.blocks[index].firstChild
    while child >= 0:
      p.emitBlock(builder, child)
      child = p.blocks[child].next

  case p.blocks[index].kind
  of bkDocument:
    children()
  of bkBlockquote:
    builder.open(dkBlockquote)
    children()
    builder.close()
  of bkList:
    let data = p.blocks[index].list
    var
      flags: set[DocFlag]
      extra = 0'u16
    if data.ordered:
      flags.incl dfOrdered
      if data.start <= int(high(uint16)):
        extra = uint16(data.start)
    if not p.blocks[index].tight:
      flags.incl dfLoose
    let node = builder.open(dkList, flags, extra)
    if data.ordered and data.start > int(high(uint16)):
      builder.addAttr(node, dakStart, $data.start)
    children()
    builder.close()
  of bkItem:
    let task =
      if p.options.gfm:
        p.taskState(index)
      else:
        dtsNone
    builder.open(dkListItem, extra = uint16(ord(task)))
    children()
    builder.close()
  of bkParagraph, bkHeading:
    let isHeading = p.blocks[index].kind == bkHeading
    builder.open(
      if isHeading: dkHeading else: dkParagraph,
      extra = (if isHeading: uint16(p.blocks[index].level) else: 0'u16),
    )
    p.setSubject(index)
    p.addInlines(builder)
    builder.close()
  of bkThematicBreak:
    builder.leaf(dkThematicBreak)
  of bkCodeBlock:
    let node = builder.open(dkCodeBlock, {dfPreformatted})
    var skip = 0
    if p.blocks[index].fenced and p.blocks[index].lineCount > 0:
      skip = 1
      let line = p.lines[p.blocks[index].firstLine]
      var
        first = line.first
        last = line.last
      while first < last and p.source[first] in WhitespaceChars:
        inc first
      while last > first and p.source[last - 1] in WhitespaceChars:
        dec last
      let info = unescaped(p.source, first, last)
      let words = strutils.splitWhitespace(info)
      if words.len > 0:
        builder.addAttr(node, dakLanguage, words[0])
    p.scratch.setLen(0)
    p.addContent(index, p.scratch, skip)
    builder.addText(p.scratch)
    builder.close()
  of bkHtmlBlock:
    builder.open(dkHtmlBlock)
    p.scratch.setLen(0)
    p.addContent(index, p.scratch)
    if p.scratch.len > 0:
      p.scratch.setLen(p.scratch.len - 1) # The last line feed.
    builder.addText(p.scratch)
    builder.close()
  of bkTable:
    builder.open(dkTable)
    let first = int(p.blocks[index].firstLine)
    builder.open(dkTableHead)
    p.emitTableRow(builder, index, first, header = true)
    builder.close()
    if p.blocks[index].lineCount > 1:
      builder.open(dkTableBody)
      for line in first + 1 ..< first + int(p.blocks[index].lineCount):
        p.emitTableRow(builder, index, line, header = false)
      builder.close()
    builder.close()

proc addMarkdown*(
    builder: var DocBuilder, markdown: string, options = MarkdownOptions()
) =
  ## Add a Markdown document's blocks to `builder`.
  var p = MarkdownParser(options: options, delimTop: -1)
  p.source =
    if '\0' in markdown:
      markdown.replace("\0", "�")
    else:
      markdown
  p.parseBlocks()
  p.base = builder.sourceOffset
  p.emitBlock(builder, 0)
  builder.sourceOffset = p.base + p.source.len

proc parseMarkdownTree*(
    markdown: string,
    options = MarkdownOptions(),
    textBudget = DefaultTextBudget,
    blockBudget = DefaultBlockBudget,
): DocTree =
  ## Build a document from Markdown.
  var builder = initDocBuilder(textBudget, blockBudget, restartInContainers = false)
  builder.addMarkdown(markdown, options)
  builder.finish()
