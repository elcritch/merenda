## Convert document-style HTML into CommonMark with GFM tables.
##
## Documentation, help pages and articles use about thirty tags: headings,
## paragraphs, lists, definition lists, tables, code and links. Converting them
## lets `MarkdownView` handle layout, links and code highlighting without an
## HTML engine. Scripts, styles and form controls are dropped; other unknown
## elements render their contents and are reported in `unknownTags`.
##
## Element ids become `anchors` that name the first rendered line they label,
## so a viewer can scroll to `page#id` links.
##
## This module is not part of the `merenda/nimkit` umbrella, so only programs
## that convert HTML compile the HTML parser. Import it as
## `merenda/nimkit/text/htmlmarkdown`.

import std/[htmlparser, sequtils, sets, strutils, streams, xmltree]

type
  MarkdownAnchor* = object
    ## An element id and the first line of rendered text it labels.
    id*: string
    text*: string

  MarkdownPage* = object
    markdown*: string
    anchors*: seq[MarkdownAnchor]
    unknownTags*: seq[string] ## Unsupported elements, each listed once.

  Converter = object
    codeLanguage: string
    blocks: seq[string]
    paragraph: string
    pendingIds: seq[string]
    anchors: seq[MarkdownAnchor]
    unknownTags: OrderedSet[string]

const
  HeadingTags = ["h1", "h2", "h3", "h4", "h5", "h6"]
  BlockTags = [
    "address", "article", "aside", "blockquote", "center", "dd", "details", "div", "dl",
    "dt", "figcaption", "figure", "footer", "header", "hr", "li", "main", "nav", "ol",
    "p", "pre", "section", "summary", "table", "ul",
  ]
  SkippedTags = [
    "button", "canvas", "form", "head", "iframe", "input", "label", "link", "meta",
    "noscript", "object", "script", "select", "style", "svg", "template", "textarea",
    "title",
  ]
  TransparentInlineTags = [
    "abbr", "cite", "data", "dfn", "font", "ins", "mark", "q", "s", "samp", "small",
    "span", "strike", "sub", "sup", "time", "u", "wbr",
  ]
  ContainerTags = [
    "address", "article", "aside", "body", "center", "details", "div", "dl", "document",
    "figcaption", "figure", "footer", "header", "html", "main", "nav", "section",
    "summary", "tbody", "tfoot", "thead",
  ]
  MarkdownSpecials = {'\\', '`', '*', '_', '[', ']', '<', '>', '|', '~', '!'}
  CalloutClasses =
    ["admonition", "callout", "caution", "important", "note", "tip", "warning"]
    ## Classes of boxed notes, which read naturally as block quotes.

func isBlock(node: XmlNode): bool =
  node.kind == xnElement and (node.tag in BlockTags or node.tag in HeadingTags)

func collapseWhitespace(text: string): string =
  var lastWasSpace = false
  for character in text:
    if character in Whitespace:
      if not lastWasSpace:
        result.add ' '
      lastWasSpace = true
    else:
      result.add character
      lastWasSpace = false

func escapeMarkdown(text: string): string =
  for character in text:
    if character in MarkdownSpecials:
      result.add '\\'
    result.add character

func escapeLineStart(text: string): string =
  ## Keep paragraph text from reading as a heading, list item or quote.
  result = text
  if result.len > 0 and result[0] in {'#', '+', '-', '=', '>'}:
    result.insert("\\")
  else:
    var digits = 0
    while digits < result.len and result[digits] in Digits:
      inc digits
    if digits > 0 and digits < result.len and result[digits] in {'.', ')'}:
      result.insert("\\", digits)

func plainText(node: XmlNode): string =
  case node.kind
  of xnText, xnCData, xnEntity:
    node.text
  of xnElement:
    if node.tag == "br":
      "\n"
    elif node.tag in SkippedTags:
      ""
    else:
      var text = ""
      for child in node:
        text.add child.plainText()
      text
  else:
    ""

func fenceFor(text: string, marker: char, minimum: int): string =
  var longest, run = 0
  for character in text:
    if character == marker:
      inc run
      longest = max(longest, run)
    else:
      run = 0
  repeat(marker, max(minimum, longest + 1))

func inlineCode(text: string): string =
  let code = text.replace('\n', ' ')
  if code.len == 0:
    return
  let fence = fenceFor(code, '`', 1)
  let padding = if code[0] == '`' or code[^1] == '`': " " else: ""
  fence & padding & code & padding & fence

func linkDestination(href: string): string =
  for character in href:
    case character
    of ' ':
      result.add "%20"
    of '(', ')', '<', '>', '\\':
      result.add '\\'
      result.add character
    else:
      result.add character

func wrapEmphasis(text, marker: string): string =
  ## Keep surrounding spaces outside markers, which Markdown requires.
  let inner = text.strip()
  if inner.len == 0:
    return text
  let
    leading = if text[0] == ' ': " " else: ""
    trailing = if text[^1] == ' ': " " else: ""
  leading & marker & inner & marker & trailing

func firstPlainLine(markdown: string): string =
  ## Approximate the first rendered line of a Markdown block, for anchor lookup.
  let lines = markdown.splitLines()
  if lines.len > 1 and lines[0].startsWith("```"):
    return lines[1].strip()
  var index = 0
  while index < lines.len and lines[index].strip().len == 0:
    inc index
  if index >= lines.len:
    return
  var line = lines[index].strip()
  while line.len > 0 and line[0] in {'#', '>', '-', '*'}:
    line = line[1 .. ^1].strip(trailing = false)
  var escaped = false
  for character in line:
    if escaped:
      result.add character
      escaped = false
    elif character == '\\':
      escaped = true
    elif character notin {'*', '`'}:
      result.add character
  result = result.strip()

proc noteIds(state: var Converter, node: XmlNode) =
  for attribute in ["id", "name"]:
    let id = node.attr(attribute)
    if id.len > 0 and (node.tag == "a" or attribute == "id"):
      state.pendingIds.add id

proc addBlock(state: var Converter, markdown: string) =
  let text = markdown.strip(leading = false)
  if text.strip().len == 0:
    return
  let plain = text.firstPlainLine()
  for id in state.pendingIds:
    state.anchors.add MarkdownAnchor(id: id, text: plain)
  state.pendingIds.setLen(0)
  state.blocks.add text

func trimTrailingBreaks(text: string): string =
  ## Drop `<br>` hard breaks that end a block, which Markdown would show as a
  ## literal backslash. An odd run of trailing backslashes ends in a break.
  result = text.strip()
  while true:
    var count = 0
    while count < result.len and result[result.high - count] == '\\':
      inc count
    if count mod 2 == 0:
      break
    result = result[0 ..< result.high].strip()

proc flushParagraph(state: var Converter) =
  let text = state.paragraph.trimTrailingBreaks()
  state.paragraph.setLen(0)
  if text.len > 0:
    state.addBlock(text.escapeLineStart())

proc renderInline(state: var Converter, node: XmlNode): string

proc renderInlineChildren(state: var Converter, node: XmlNode): string =
  for child in node:
    result.add state.renderInline(child)

proc renderInline(state: var Converter, node: XmlNode): string =
  case node.kind
  of xnText, xnCData:
    return node.text.collapseWhitespace().escapeMarkdown()
  of xnEntity:
    return node.text.escapeMarkdown()
  of xnElement:
    discard
  else:
    return
  state.noteIds(node)
  case node.tag
  of "br":
    "\\\n"
  of "code", "tt", "kbd", "var":
    inlineCode(node.plainText())
  of "strong", "b":
    state.renderInlineChildren(node).wrapEmphasis("**")
  of "em", "i":
    state.renderInlineChildren(node).wrapEmphasis("*")
  of "del":
    state.renderInlineChildren(node).wrapEmphasis("~~")
  of "a":
    let
      href = node.attr("href")
      text = state.renderInlineChildren(node).strip()
    if href.len == 0:
      text
    else:
      "[" & (if text.len > 0: text else: href.escapeMarkdown()) & "](" &
        href.linkDestination() & ")"
  of "img":
    node.attr("alt").collapseWhitespace().escapeMarkdown()
  else:
    if node.tag in SkippedTags:
      ""
    elif node.isBlock() or node.tag in ContainerTags:
      # Blocks inside table cells or links flatten to inline text.
      " " & state.renderInlineChildren(node) & " "
    else:
      if node.tag notin TransparentInlineTags:
        state.unknownTags.incl node.tag
      state.renderInlineChildren(node)

proc renderBlocks(state: var Converter, node: XmlNode)

proc renderNested(state: Converter, node: XmlNode): Converter =
  ## Render `node`'s children as an independent run of blocks.
  result = Converter(codeLanguage: state.codeLanguage)
  result.renderBlocks(node)
  result.flushParagraph()

proc joinedBlocks(nested: Converter, separator = "\n\n"): string =
  nested.blocks.join(separator)

func prefixLines(text, first, rest: string): string =
  var index = 0
  for line in text.splitLines():
    defer:
      inc index
    if index > 0:
      result.add '\n'
    if line.len == 0 and index > 0:
      continue
    result.add(if index == 0: first else: rest)
    result.add line

proc mergeAnchors(state: var Converter, nested: var Converter, text: string) =
  ## Anchors inside nested content point at the enclosing block's first line.
  let plain = text.firstPlainLine()
  for anchor in nested.anchors:
    state.anchors.add MarkdownAnchor(id: anchor.id, text: anchor.text)
  for id in nested.pendingIds:
    state.anchors.add MarkdownAnchor(id: id, text: plain)
  for tag in nested.unknownTags:
    state.unknownTags.incl tag

proc addNestedBlock(state: var Converter, nested: var Converter, text: string) =
  state.mergeAnchors(nested, text)
  state.addBlock(text)

func classes(node: XmlNode): seq[string] =
  node.attr("class").splitWhitespace()

func declaredLanguage(node: XmlNode): string =
  ## Read a code element's language from the conventions documentation sites
  ## use: `data-language="nim"` (DevDocs), `class="language-nim"` or
  ## `class="lang-nim"` (highlight.js, Prism, GitHub) and
  ## `class="sourceCode nim"` (Pandoc).
  result = node.attr("data-language").strip()
  if result.len > 0:
    return
  let names = node.classes()
  for name in names:
    for prefix in ["language-", "lang-"]:
      if name.startsWith(prefix) and name.len > prefix.len:
        return name[prefix.len .. ^1]
  if "sourceCode" in names:
    for name in names:
      if name != "sourceCode":
        return name

func codeLanguage(node: XmlNode): string =
  ## Check a `<pre>` and then the `<code>` elements inside it.
  result = node.declaredLanguage()
  if result.len > 0:
    return
  for child in node:
    if child.kind == xnElement and child.tag == "code":
      result = child.declaredLanguage()
      if result.len > 0:
        return

proc renderCode(state: var Converter, node: XmlNode) =
  var code = node.plainText()
  code.removeSuffix('\n')
  if code.strip().len == 0:
    return
  let
    language = node.codeLanguage()
    resolved = if language.len > 0: language else: state.codeLanguage
    fence = fenceFor(code, '`', 3)
  state.addBlock(fence & resolved & "\n" & code & "\n" & fence)

func parseIntOrZero(text: string): int =
  try:
    parseInt(text.strip())
  except ValueError:
    0

proc renderList(state: var Converter, node: XmlNode, ordered: bool) =
  var
    items: seq[string]
    number = max(parseIntOrZero(node.attr("start")), 1)
    nested = Converter(codeLanguage: state.codeLanguage)
  for child in node:
    if child.kind != xnElement or child.tag != "li":
      continue
    state.noteIds(child)
    var item = state.renderNested(child)
    let
      marker =
        if ordered:
          $number & ". "
        else:
          "- "
      text = item.joinedBlocks().prefixLines(marker, repeat(' ', marker.len))
    for anchor in item.anchors:
      nested.anchors.add anchor
    for id in item.pendingIds:
      nested.anchors.add MarkdownAnchor(id: id, text: text.firstPlainLine())
    for tag in item.unknownTags:
      nested.unknownTags.incl tag
    if text.strip().len > 0:
      items.add text
      inc number
  if items.len > 0:
    state.addNestedBlock(nested, items.join("\n"))

func tableCell(text: string): string =
  ## Inline rendering already escaped `|`; cells must stay on one line.
  text.replace("\\\n", " ").replace('\n', ' ').strip()

proc renderTable(state: var Converter, node: XmlNode) =
  var rows: seq[seq[string]]
  proc collect(state: var Converter, parent: XmlNode, rows: var seq[seq[string]]) =
    for child in parent:
      if child.kind != xnElement:
        continue
      case child.tag
      of "tr":
        var row: seq[string]
        for cell in child:
          if cell.kind == xnElement and cell.tag in ["td", "th"]:
            row.add state.renderInlineChildren(cell).tableCell()
        if row.len > 0:
          rows.add row
      of "thead", "tbody", "tfoot":
        state.collect(child, rows)
      of "caption":
        state.addBlock("*" & state.renderInlineChildren(child).strip() & "*")
      else:
        discard

  state.collect(node, rows)
  if rows.len == 0:
    return
  var columns = 0
  for row in rows:
    columns = max(columns, row.len)
  var lines: seq[string]
  for index, row in rows:
    var cells = row
    while cells.len < columns:
      cells.add ""
    lines.add "| " & cells.join(" | ") & " |"
    if index == 0:
      lines.add "|" & repeat(" --- |", columns)
  state.addBlock(lines.join("\n"))

proc renderQuote(state: var Converter, node: XmlNode) =
  var nested = state.renderNested(node)
  let text = nested.joinedBlocks().prefixLines("> ", "> ")
  state.addNestedBlock(nested, text)

proc renderTerm(state: var Converter, node: XmlNode) =
  ## A `dt` is usually a signature in a `pre`; otherwise it is a bold term.
  for child in node:
    if child.kind == xnElement and child.tag == "pre":
      state.renderBlocks(node)
      return
  let text = state.renderInlineChildren(node).strip()
  if text.len > 0:
    state.addBlock(text.wrapEmphasis("**"))

proc renderElement(state: var Converter, node: XmlNode) =
  if node.tag in SkippedTags:
    return
  if not node.isBlock() and node.tag notin ContainerTags:
    state.paragraph.add state.renderInline(node)
    return
  state.flushParagraph()
  state.noteIds(node)
  case node.tag
  of "h1", "h2", "h3", "h4", "h5", "h6":
    let
      level = ord(node.tag[1]) - ord('0')
      text = state.renderInlineChildren(node).strip()
    if text.len > 0:
      state.addBlock(repeat('#', level) & " " & text)
  of "p":
    state.paragraph = state.renderInlineChildren(node)
    state.flushParagraph()
  of "pre":
    state.renderCode(node)
  of "ul":
    state.renderList(node, ordered = false)
  of "ol":
    state.renderList(node, ordered = true)
  of "dt":
    state.renderTerm(node)
  of "table":
    state.renderTable(node)
  of "blockquote":
    state.renderQuote(node)
  of "hr":
    state.addBlock("---")
  of "div":
    if node.classes().anyIt(it in CalloutClasses):
      state.renderQuote(node)
    else:
      state.renderBlocks(node)
  else:
    state.renderBlocks(node)
  state.flushParagraph()

proc renderBlocks(state: var Converter, node: XmlNode) =
  for child in node:
    case child.kind
    of xnElement:
      state.renderElement(child)
    of xnText, xnCData, xnEntity:
      state.paragraph.add state.renderInline(child)
    else:
      discard

proc htmlToMarkdown*(html: string, codeLanguage = ""): MarkdownPage =
  ## Convert an HTML document or fragment. `codeLanguage` labels code blocks
  ## whose markup does not declare a language.
  var state = Converter(codeLanguage: codeLanguage)
  let root = parseHtml(newStringStream(html))
  if root.kind == xnElement and root.tag notin ContainerTags:
    state.renderElement(root)
  else:
    state.renderBlocks(root)
  state.flushParagraph()
  result.markdown = state.blocks.join("\n\n") & "\n"
  result.anchors = state.anchors
  for tag in state.unknownTags:
    result.unknownTags.add tag
