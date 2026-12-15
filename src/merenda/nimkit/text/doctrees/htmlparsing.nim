## Builds a `DocTree` from HTML.
##
## Tree building follows a documented subset of HTML's recovery rules and never
## moves a node once added:
##
## - An open `p` closes when a block starts.
## - `li` closes an open `li` of the same list; `dt` and `dd` close each other;
##   `tr` closes the open row of the same table; `td` and `th` close the open
##   cell of the same row. These rules stop at the nearest list or table, so
##   nested lists and tables stay open.
## - An end tag closes open elements up to its match in scope; an end tag with
##   no match is ignored. Misnested formatting such as `<b><i></b></i>` closes
##   up to the match and does not reopen what it closed, unlike a browser.
## - Scripts, styles, form controls and embedded objects are dropped with
##   their contents.
## - Unknown elements become `dkUnknown` nodes that keep the tag name.
##
## Whitespace collapses outside `pre` and other preformatted elements.

import std/strutils

import ./[docbuilder, htmltokenizer]

export docbuilder

type
  HtmlTag = enum
    htUnknown = ""
    htA = "a"
    htAbbr = "abbr"
    htAddress = "address"
    htArea = "area"
    htArticle = "article"
    htAside = "aside"
    htAudio = "audio"
    htB = "b"
    htBase = "base"
    htBlockquote = "blockquote"
    htBody = "body"
    htBr = "br"
    htButton = "button"
    htCanvas = "canvas"
    htCaption = "caption"
    htCenter = "center"
    htCite = "cite"
    htCode = "code"
    htCol = "col"
    htColgroup = "colgroup"
    htDd = "dd"
    htDel = "del"
    htDetails = "details"
    htDfn = "dfn"
    htDialog = "dialog"
    htDir = "dir"
    htDiv = "div"
    htDl = "dl"
    htDt = "dt"
    htEm = "em"
    htEmbed = "embed"
    htFieldset = "fieldset"
    htFigcaption = "figcaption"
    htFigure = "figure"
    htFooter = "footer"
    htForm = "form"
    htH1 = "h1"
    htH2 = "h2"
    htH3 = "h3"
    htH4 = "h4"
    htH5 = "h5"
    htH6 = "h6"
    htHead = "head"
    htHeader = "header"
    htHgroup = "hgroup"
    htHr = "hr"
    htHtml = "html"
    htI = "i"
    htIframe = "iframe"
    htImg = "img"
    htInput = "input"
    htIns = "ins"
    htKbd = "kbd"
    htLi = "li"
    htLink = "link"
    htListing = "listing"
    htMain = "main"
    htMark = "mark"
    htMenu = "menu"
    htMeta = "meta"
    htNav = "nav"
    htNoembed = "noembed"
    htNoframes = "noframes"
    htNoscript = "noscript"
    htObject = "object"
    htOl = "ol"
    htOptgroup = "optgroup"
    htOption = "option"
    htP = "p"
    htParam = "param"
    htPicture = "picture"
    htPre = "pre"
    htS = "s"
    htSamp = "samp"
    htScript = "script"
    htSearch = "search"
    htSection = "section"
    htSelect = "select"
    htSmall = "small"
    htSource = "source"
    htSpan = "span"
    htStrike = "strike"
    htStrong = "strong"
    htStyle = "style"
    htSub = "sub"
    htSummary = "summary"
    htSup = "sup"
    htSvg = "svg"
    htTable = "table"
    htTbody = "tbody"
    htTd = "td"
    htTemplate = "template"
    htTextarea = "textarea"
    htTfoot = "tfoot"
    htTh = "th"
    htThead = "thead"
    htTitle = "title"
    htTr = "tr"
    htTrack = "track"
    htTt = "tt"
    htU = "u"
    htUl = "ul"
    htVar = "var"
    htVideo = "video"
    htWbr = "wbr"
    htXmp = "xmp"

  HtmlOpen = object
    tag: HtmlTag
    name: string ## The tag name of an unknown element.
    hasNode: bool ## Whether the element added a builder node.
    spaceAfter: bool ## Separate the element from text that follows it.

  HtmlTreeState* = object
    ## Tree-building state, kept between calls to `addHtml` so that HTML split
    ## across several fragments nests as one document.
    open: seq[HtmlOpen]
    openCounts: array[HtmlTag, int32] ## How many of each tag are open.
    dropTag: HtmlTag
    dropDepth: int
    cellButtons: int ## Open buttons inside a table cell, kept for their text.
    rawTag: string ## The element whose raw text a fragment ended inside.
    preformatted: int
    lineStart: bool ## No visible content since the last block boundary.
    pendingSpace: bool ## Collapsed whitespace not yet added.
    trailingSpace: bool ## The last text added ends with a collapsed space.
    skipNewline: bool
    scratch: string

const
  VoidTags = {
    htArea, htBase, htBr, htCol, htEmbed, htHr, htImg, htInput, htLink, htMeta, htParam,
    htSource, htTrack, htWbr,
  }
  DroppedTags = {
    htAudio, htButton, htCanvas, htColgroup, htEmbed, htIframe, htInput, htNoembed,
    htNoframes, htObject, htOptgroup, htOption, htScript, htSelect, htStyle, htSvg,
    htTemplate, htTextarea, htTitle, htVideo,
  }
  TransparentTags = {htHtml, htHead, htBody, htForm, htNoscript, htPicture}
  ClosesParagraph = {
    htAddress, htArticle, htAside, htBlockquote, htCenter, htDetails, htDialog, htDir,
    htDiv, htDl, htFieldset, htFigcaption, htFigure, htFooter, htH1, htH2, htH3, htH4,
    htH5, htH6, htHeader, htHgroup, htHr, htListing, htMain, htMenu, htNav, htOl, htP,
    htPre, htSearch, htSection, htSummary, htTable, htUl, htXmp, htLi, htDt, htDd,
  }
  Headings = {htH1 .. htH6}
  Lists = {htUl, htOl, htMenu, htDir}
  TableScope = {htTable, htTd, htTh, htCaption}
  TableTags = {htTable, htThead, htTbody, htTfoot, htTr, htTd, htTh, htCaption}
  PreformattedTags = {htPre, htListing, htXmp}

func htmlTag(name: string): HtmlTag =
  try:
    parseEnum[HtmlTag](name)
  except ValueError:
    htUnknown

func elementKind(tag: HtmlTag): DocKind =
  case tag
  of htP:
    dkParagraph
  of Headings:
    dkHeading
  of htBlockquote:
    dkBlockquote
  of Lists:
    dkList
  of htLi:
    dkListItem
  of htDl:
    dkDefinitionList
  of htDt:
    dkTerm
  of htDd:
    dkDefinition
  of PreformattedTags:
    dkCodeBlock
  of htHr:
    dkThematicBreak
  of htTable:
    dkTable
  of htThead:
    dkTableHead
  of htTbody, htTfoot:
    dkTableBody
  of htTr:
    dkRow
  of htTd, htTh:
    dkCell
  of htCaption, htFigcaption:
    dkCaption
  of htFigure:
    dkFigure
  of htDetails:
    dkDetails
  of htSummary:
    dkSummary
  of htAddress, htArticle, htAside, htCenter, htDialog, htDiv, htFieldset, htFooter,
      htHeader, htHgroup, htMain, htNav, htSearch, htSection:
    dkDivision
  of htA:
    dkLink
  of htEm, htI, htCite, htDfn, htVar:
    dkEmphasis
  of htStrong, htB:
    dkStrong
  of htCode, htTt, htSamp:
    dkCode
  of htS, htStrike, htDel:
    dkStrike
  of htIns, htU:
    dkInsert
  of htMark:
    dkMark
  of htSub:
    dkSubscript
  of htSup:
    dkSuperscript
  of htKbd:
    dkKeyboard
  of htImg:
    dkImage
  of htBr:
    dkHardBreak
  of htSpan:
    dkSpan
  of htSmall:
    dkSmall
  else:
    dkUnknown

proc initHtmlTreeState*(): HtmlTreeState =
  HtmlTreeState(lineStart: true)

func classLanguage(classes: string): string =
  ## A code language named by `language-x`, `lang-x` or Pandoc's `sourceCode x`.
  let words = classes.splitWhitespace()
  for index, word in words:
    for prefix in ["language-", "lang-"]:
      if word.startsWith(prefix) and word.len > prefix.len:
        return word[prefix.len .. ^1]
    if word == "sourceCode" and index + 1 < words.len:
      return words[index + 1]

proc codeLanguage(tokenizer: HtmlTokenizer): string =
  result = tokenizer.attr("data-language")
  if result.len == 0:
    result = classLanguage(tokenizer.attr("class"))

func cellAlignment(tokenizer: HtmlTokenizer): uint16 =
  var align = tokenizer.attr("align").toLowerAscii()
  if align.len == 0:
    let style = tokenizer.attr("style").toLowerAscii()
    let index = style.find("text-align")
    if index >= 0:
      let colon = style.find(':', index)
      if colon >= 0:
        align = style[colon + 1 .. ^1].split(';')[0].strip()
  case align
  of "left", "start":
    uint16(daLeft)
  of "center":
    uint16(daCenter)
  of "right", "end":
    uint16(daRight)
  else:
    uint16(daNone)

proc blockBoundary(state: var HtmlTreeState) =
  state.lineStart = true
  state.pendingSpace = false
  state.trailingSpace = false

proc flushSpace(state: var HtmlTreeState, builder: var DocBuilder) =
  ## Add pending whitespace before an inline element. Opening the element is
  ## not visible content, so whitespace after it still collapses.
  if state.pendingSpace:
    builder.addText(" ")
    state.pendingSpace = false
    state.trailingSpace = true

proc pushOpen(state: var HtmlTreeState, open: sink HtmlOpen) =
  inc state.openCounts[open.tag]
  state.open.add open

func inTableCell(state: HtmlTreeState): bool =
  ## Whether the innermost open table element is a cell.
  for index in countdown(state.open.high, 0):
    case state.open[index].tag
    of htTd, htTh:
      return true
    of htTable, htTr:
      return false
    else:
      discard

proc elementBoundary(state: var HtmlTreeState) =
  ## Start or end a block element. A table cell's blocks share one line of
  ## text, so there the boundary separates their text with a space.
  let separate = not state.lineStart and state.inTableCell()
  state.blockBoundary()
  if separate:
    state.lineStart = false
    state.pendingSpace = true

proc closeTop(state: var HtmlTreeState, builder: var DocBuilder) =
  let open = state.open.pop()
  dec state.openCounts[open.tag]
  if open.hasNode:
    let kind = builder.topKind()
    builder.close()
    if kind in BlockKinds:
      state.elementBoundary()
    elif open.spaceAfter:
      state.pendingSpace = true
  if open.tag in PreformattedTags:
    dec state.preformatted

proc closeTo(state: var HtmlTreeState, builder: var DocBuilder, level: int) =
  ## Close open elements down to and including `state.open[level]`.
  while state.open.len > level:
    state.closeTop(builder)

proc findOpen(
    state: HtmlTreeState, targets, stops: set[HtmlTag], name = "", outermost = false
): int =
  ## The open element matching `targets`, searching outward until one of
  ## `stops`, or -1. With `outermost`, the last match before the stop.
  result = -1
  var anyOpen = false
  for tag in targets:
    if state.openCounts[tag] > 0:
      anyOpen = true
      break
  if not anyOpen:
    return # Skips the scan of a deep stack for the common absent target.
  for level in countdown(state.open.high, 0):
    let open = state.open[level]
    if open.tag in targets and (open.tag != htUnknown or open.name == name):
      result = level
      if not outermost:
        return
    elif open.tag in stops:
      return

proc closeOpen(
    state: var HtmlTreeState,
    builder: var DocBuilder,
    targets, stops: set[HtmlTag],
    outermost = false,
) =
  let level = state.findOpen(targets, stops, outermost = outermost)
  if level >= 0:
    state.closeTo(builder, level)

proc addElementAttrs(
    builder: var DocBuilder, node: int, tag: HtmlTag, tokenizer: HtmlTokenizer
) =
  var id = tokenizer.attr("id")
  if id.len == 0 and tag == htA:
    id = tokenizer.attr("name")
  if id.len > 0:
    builder.addAttr(node, dakId, id)
  let classes = tokenizer.attr("class")
  if classes.len > 0:
    builder.addAttr(node, dakClass, classes)
  case tag
  of htA:
    if tokenizer.hasAttr("href"):
      builder.addAttr(node, dakHref, tokenizer.attr("href"))
  of htImg:
    for (name, key) in [
      ("src", dakSrc), ("alt", dakAlt), ("width", dakWidth), ("height", dakHeight)
    ]:
      if tokenizer.hasAttr(name):
        builder.addAttr(node, key, tokenizer.attr(name))
  of htTd, htTh:
    for name in ["colspan", "rowspan"]:
      if tokenizer.hasAttr(name):
        builder.addAttr(node, dakOther, tokenizer.attr(name), name = name)
  of PreformattedTags, htCode:
    let language = tokenizer.codeLanguage()
    if language.len > 0:
      builder.addAttr(node, dakLanguage, language)
  else:
    discard
  let title = tokenizer.attr("title")
  if title.len > 0:
    builder.addAttr(node, dakTitle, title)

proc startTag(
    state: var HtmlTreeState, builder: var DocBuilder, tokenizer: HtmlTokenizer
) =
  let tag = htmlTag(tokenizer.name)
  # Only foreign elements such as `svg` close themselves with `/>`; HTML
  # ignores the slash, so `<script/>` still starts a script.
  let closesItself = tag in VoidTags or (tokenizer.selfClosing and tag == htSvg)
  if state.dropDepth > 0:
    if tag == state.dropTag and not closesItself:
      inc state.dropDepth
    return
  let inCell = state.inTableCell()
  # A button in a table cell is usually a sortable header or a row's name,
  # so keep its text; elsewhere buttons are controls and are dropped.
  if tag == htButton and inCell:
    inc state.cellButtons
    return
  # Inline content hidden from screen readers is decoration or layout
  # padding, such as icons and invisible digits that align numbers.
  let hidden =
    tag notin ClosesParagraph + TableTags and tokenizer.attr("aria-hidden") == "true"
  if tag in DroppedTags or hidden:
    if not closesItself:
      state.dropTag = tag
      state.dropDepth = 1
    return
  # Images in a table cell's button are its icons; images with empty `alt`
  # text are decoration. Neither fits in a row of text.
  if tag == htImg and inCell and (
    state.cellButtons > 0 or
    (tokenizer.hasAttr("alt") and tokenizer.attr("alt").strip().len == 0)
  ):
    return
  if tag in TransparentTags or tag == htWbr:
    return
  if tag in ClosesParagraph:
    state.closeOpen(builder, {htP}, TableScope + {htButton})
  case tag
  of htLi:
    state.closeOpen(builder, {htLi}, Lists + TableScope)
  of htDt, htDd:
    state.closeOpen(builder, {htDt, htDd}, {htDl} + TableScope)
  of htTr:
    state.closeOpen(builder, {htTr, htTd, htTh}, {htTable}, outermost = true)
  of htTd, htTh:
    state.closeOpen(builder, {htTd, htTh}, {htTr, htTable}, outermost = true)
  of htThead, htTbody, htTfoot:
    state.closeOpen(
      builder,
      {htThead, htTbody, htTfoot, htTr, htTd, htTh},
      {htTable},
      outermost = true,
    )
  of Headings:
    if state.open.len > 0 and state.open[^1].tag in Headings:
      state.closeTop(builder)
  of htA:
    state.closeOpen(builder, {htA}, TableScope)
  else:
    discard
  # Code directly inside a code block adds no node; its language moves up.
  if tag == htCode and state.open.len > 0 and state.open[^1].tag in PreformattedTags:
    let language = tokenizer.codeLanguage()
    if language.len > 0 and not builder.hasAttr(builder.topNode, dakLanguage):
      builder.addAttr(builder.topNode, dakLanguage, language)
    state.pushOpen HtmlOpen(tag: tag)
    return
  var kind = elementKind(tag)
  # Utility CSS strikes text through with a class instead of `<s>`, as for
  # an old price shown beside a new one.
  let struck =
    kind in {dkSpan, dkUnknown} and
    "line-through" in tokenizer.attr("class").splitWhitespace()
  if struck:
    kind = dkStrike
  var
    flags: set[DocFlag]
    extra = 0'u16
    largeStart = ""
  case tag
  of Headings:
    extra = uint16(ord(tag) - ord(htH1) + 1)
  of htOl:
    flags.incl dfOrdered
    extra = 1
    let start = tokenizer.attr("start").strip()
    if start.len > 0:
      try:
        let number = parseInt(start)
        if number in 0 .. int(high(uint16)):
          extra = uint16(number)
        else:
          largeStart = start
      except ValueError:
        discard
  of htTh:
    flags.incl dfHeaderCell
    extra = tokenizer.cellAlignment()
  of htTd:
    extra = tokenizer.cellAlignment()
  of PreformattedTags:
    flags = {dfPreformatted, dfWrapPreformatted}
  else:
    discard
  if kind in BlockKinds:
    state.elementBoundary()
  else:
    state.flushSpace(builder)
  let node = builder.open(kind, flags, extra)
  if kind == dkUnknown:
    builder.addAttr(node, dakTagName, tokenizer.name)
  builder.addElementAttrs(node, tag, tokenizer)
  if largeStart.len > 0:
    builder.addAttr(node, dakStart, largeStart)
  if tag in VoidTags or (tag == htUnknown and tokenizer.selfClosing):
    builder.close()
    if kind in BlockKinds or tag == htBr:
      state.blockBoundary()
    elif kind == dkImage:
      state.lineStart = false
      state.trailingSpace = false
    return
  state.pushOpen HtmlOpen(
    tag: tag,
    name: (if tag == htUnknown: tokenizer.name else: ""),
    hasNode: true,
    spaceAfter: struck,
  )
  if tag in PreformattedTags:
    inc state.preformatted
    state.skipNewline = true

proc endTag(state: var HtmlTreeState, builder: var DocBuilder, name: string) =
  let tag = htmlTag(name)
  if state.dropDepth > 0:
    if tag == state.dropTag:
      dec state.dropDepth
    return
  if tag == htBr:
    state.flushSpace(builder)
    builder.leaf(dkHardBreak)
    state.blockBoundary()
    return
  if tag == htButton and state.cellButtons > 0:
    dec state.cellButtons
    return
  if tag in TransparentTags + VoidTags + DroppedTags:
    return
  let stops =
    case tag
    of htTable:
      {}
    of htTd, htTh, htTr, htThead, htTbody, htTfoot, htCaption:
      {htTable}
    of htLi:
      Lists + TableScope
    else:
      TableScope
  let level = state.findOpen({tag}, stops, name = name)
  if level >= 0:
    state.closeTo(builder, level)

proc addText(state: var HtmlTreeState, builder: var DocBuilder, text: string) =
  if state.dropDepth > 0 or text.len == 0:
    return
  if state.preformatted > 0:
    var first = 0
    if state.skipNewline and text[0] == '\n':
      first = 1
    state.skipNewline = false
    if first < text.len:
      builder.addText(text.toOpenArray(first, text.high))
    return
  state.skipNewline = false
  state.scratch.setLen(0)
  for character in text:
    if character in {' ', '\t', '\n', '\f', '\r'}:
      if not state.lineStart and not state.trailingSpace:
        state.pendingSpace = true
    else:
      if state.pendingSpace:
        state.scratch.add ' '
        state.pendingSpace = false
      state.scratch.add character
      state.lineStart = false
      state.trailingSpace = false
  builder.addText(state.scratch)

proc addHtml*(builder: var DocBuilder, state: var HtmlTreeState, html: string) =
  ## Add an HTML fragment. Elements left open stay open for the next fragment
  ## until `closeHtml`.
  let base = builder.sourceOffset
  var tokenizer = initHtmlTokenizer(html)
  if state.rawTag.len > 0:
    tokenizer.startRawText(state.rawTag)
  while tokenizer.next():
    builder.sourceOffset = base + tokenizer.start
    case tokenizer.kind
    of htkText:
      state.addText(builder, tokenizer.text)
    of htkStartTag:
      state.skipNewline = false
      state.startTag(builder, tokenizer)
      if tokenizer.inRawText:
        state.rawTag = tokenizer.name
    of htkEndTag:
      state.skipNewline = false
      if tokenizer.name == state.rawTag:
        state.rawTag.setLen(0)
      state.endTag(builder, tokenizer.name)
    of htkComment:
      state.skipNewline = false
  builder.sourceOffset = base + html.len

proc closeHtml*(builder: var DocBuilder, state: var HtmlTreeState) =
  ## Close the elements that HTML fragments left open.
  state.closeTo(builder, 0)
  state.dropDepth = 0
  state.rawTag.setLen(0)

proc parseHtmlTree*(
    html: string, textBudget = DefaultTextBudget, blockBudget = DefaultBlockBudget
): DocTree =
  ## Build a document from an HTML page or fragment.
  var
    builder = initDocBuilder(textBudget, blockBudget)
    state = initHtmlTreeState()
  builder.addHtml(state, html)
  builder.closeHtml(state)
  builder.finish()
