# Nim port of Mozilla's Readability.js and Readability-readerable.js.
# Copyright (c) 2010 Arc90 Inc
# SPDX-License-Identifier: Apache-2.0
# See READABILITY-LICENSE.md.

## Extracts reader content for the native HtmlView.
## Upstream revision: ab4027a8b37669745016869a37a504727992b2ba. This port uses XmlNode
## trees, so malformed HTML is subject to std/htmlparser's recovery rules.
## It uses the default Readability options and inline visibility attributes.
## Noscript image recovery is omitted. HtmlView cannot run embedded pages
## and players, so each becomes a link to its source; inline SVG is dropped.

import std/[math, options, strtabs, strutils, tables, unicode, uri, xmltree]

import merenda/foundation/urls

import ./[readabilitydom, readabilitymetadata]

export readabilitymetadata.ReaderArticle

type
  ReaderFlag = enum
    StripUnlikely
    WeightClasses
    CleanConditionally

  Candidate = object
    node: XmlNode
    score: float

  CandidateIndex = object
    parents: Table[pointer, XmlNode]
    scores: Table[pointer, float]
    order: seq[XmlNode]

const
  CharacterThreshold = 500
  TopCandidateCount = 5
  Positive = [
    "article", "body", "content", "entry", "hentry", "h-entry", "main", "page",
    "pagination", "post", "text", "blog", "story",
  ]
  Negative = [
    "-ad-", "hidden", "banner", "combx", "comment", "com-", "contact", "footer", "gdpr",
    "masthead", "media", "meta", "outbrain", "promo", "related", "scroll", "share",
    "shoutbox", "sidebar", "skyscraper", "sponsor", "shopping", "tags", "widget",
  ]
  UnlikelyRoles =
    ["menu", "menubar", "complementary", "navigation", "alert", "alertdialog", "dialog"]
  ScoredTags = ["section", "h2", "h3", "h4", "h5", "h6", "p", "td", "pre"]
  PresentationAttributes = [
    "align", "background", "bgcolor", "border", "cellpadding", "cellspacing", "frame",
    "hspace", "rules", "style", "valign", "vspace",
  ]
  VideoTags = ["object", "embed", "iframe"]

proc key(node: XmlNode): pointer {.inline.} =
  cast[pointer](node)

proc classWeight(node: XmlNode, flags: set[ReaderFlag]): int =
  if WeightClasses in flags:
    for marker in [node.attr("class").toLowerAscii(), node.attr("id").toLowerAscii()]:
      if marker.matchesAny(Negative) or "hid" in marker.split(' '):
        result -= 25
      if marker.matchesAny(Positive):
        result += 25

proc initialScore(node: XmlNode, flags: set[ReaderFlag]): float =
  let base =
    case node.tag
    of "div": 5
    of "pre", "td", "blockquote": 3
    of "address", "ol", "ul", "dl", "dd", "dt", "li", "form": -3
    of "h1", "h2", "h3", "h4", "h5", "h6", "th": -5
    else: 0
  float(base + node.classWeight(flags))

proc bylineText(node: XmlNode): string =
  if node.attr("rel") == "author" or "author" in node.attr("itemprop") or
      node.matchString().matchesAny(
        ["byline", "author", "dateline", "writtenby", "p-author"]
      ):
    let text = node.innerText().trimmed()
    if text.textLength() in 1 .. 99:
      for child in node.descendants():
        if "name" in child.attr("itemprop"):
          return child.innerText().trimmed()
      result = text

proc wrapPhrasing(node: XmlNode) =
  var
    children: seq[XmlNode]
    i = 0
  while i < node.len:
    if node[i].phrasing():
      let first = i
      while i < node.len and node[i].phrasing():
        inc i
      let paragraph = newElement("p")
      paragraph.appendPhrasing(node, first, i)
      if paragraph.len > 0:
        children.add paragraph
    else:
      children.add node[i]
      inc i
  node.replace(0 ..< node.len, children)

proc prepareCandidates(
    parent: XmlNode,
    flags: set[ReaderFlag],
    article: var ReaderArticle,
    removeTitle: var bool,
    inTableOrCode = false,
) =
  var children: seq[XmlNode]
  for child in parent:
    var node = child
    if node.kind == xnElement:
      if node.tag == "script" or not node.visible() or
          (node.attr("aria-modal") == "true" and node.attr("role") == "dialog"):
        continue
      if article.byline.len == 0:
        article.byline = node.bylineText()
        if article.byline.len > 0:
          continue
      if removeTitle and node.tag in ["h1", "h2"] and
          textSimilarity(article.title, node.innerText().trimmed()) > 0.75:
        removeTitle = false
        continue
      if StripUnlikely in flags and (
        node.attr("role") in UnlikelyRoles or
        (not inTableOrCode and node.tag != "a" and node.unlikelyCandidate())
      ):
        continue
      if (node.tag in ["div", "section", "header"] or node.tag in Headings) and
          node.emptyElement():
        continue
      if node.tag == "div":
        node.wrapPhrasing()
        let paragraph = node.singleChild(["p"])
        if not paragraph.isNil and node.linkDensity() < 0.25:
          node = paragraph
        elif node.descendants(BlockTags).len == 0:
          node.tag = "p"
      node.prepareCandidates(
        flags, article, removeTitle, inTableOrCode or node.tag in ["table", "code"]
      )
    children.add node
  if parent.len > 0:
    parent.replace(0 ..< parent.len, children)

proc scoreCandidates(
    parent: XmlNode, index: var CandidateIndex, flags: set[ReaderFlag]
) =
  for node in parent.elements:
    index.parents[node.key()] = parent
    if node.tag in ScoredTags:
      let text = node.plainText()
      let length = text.textLength()
      if length >= 25:
        var score = 2 + min(length div 100, 3)
        for rune in text.runes:
          if int(rune) in
              [0x2C, 0x60C, 0xFE50, 0xFE10, 0xFE11, 0x2E41, 0x2E34, 0x2E32, 0xFF0C]:
            inc score
        var ancestor = parent
        for level, divisor in [1.0, 2.0, 6.0, 9.0, 12.0]:
          let key = ancestor.key()
          if key notin index.scores:
            index.scores[key] = ancestor.initialScore(flags)
            index.order.add ancestor
          index.scores[key] += float(score) / divisor
          if ancestor.tag == "body" or level == 4:
            break
          ancestor = index.parents[key]
    node.scoreCandidates(index, flags)

proc topCandidates(index: var CandidateIndex): seq[Candidate] =
  for node in index.order:
    let key = node.key()
    index.scores[key] *= 1 - node.linkDensity()
    let candidate = Candidate(node: node, score: index.scores[key])
    var rank = 0
    while rank < result.len and candidate.score <= result[rank].score:
      inc rank
    if rank < TopCandidateCount:
      result.insert(candidate, rank)
      if result.len > TopCandidateCount:
        result.setLen(TopCandidateCount)

proc hasAncestor(node, ancestor: XmlNode, index: CandidateIndex): bool =
  var parent = index.parents.getOrDefault(node.key())
  while not parent.isNil:
    if parent == ancestor:
      return true
    parent = index.parents.getOrDefault(parent.key())

proc bestContainer(
    top: seq[Candidate], index: CandidateIndex, flags: set[ReaderFlag]
): XmlNode =
  result = top[0].node
  var parent = index.parents[result.key()]
  while parent.tag != "body" and top.len >= 4:
    var alternatives = 0
    for i in 1 ..< top.len:
      if top[i].score / top[0].score >= 0.75 and top[i].node.hasAncestor(parent, index):
        inc alternatives
    if alternatives >= 3:
      result = parent
      break
    parent = index.parents[parent.key()]

  parent = index.parents[result.key()]
  var lastScore = index.scores.getOrDefault(result.key(), result.initialScore(flags))
  let threshold = lastScore / 3
  while parent.tag != "body":
    if parent.key() in index.scores:
      let score = index.scores[parent.key()]
      if score < threshold:
        break
      if score > lastScore:
        result = parent
        break
      lastScore = score
    parent = index.parents[parent.key()]

  parent = index.parents[result.key()]
  while parent.tag != "body":
    var count = 0
    for child in parent.elements:
      inc count
    if count != 1:
      break
    result = parent
    parent = index.parents[parent.key()]

proc collectArticle(body: XmlNode, flags: set[ReaderFlag]): XmlNode =
  var index: CandidateIndex
  body.scoreCandidates(index, flags)
  let top = index.topCandidates()
  result = newElement("div")
  if top.len == 0 or top[0].node == body:
    let container = newElement("div")
    for child in body:
      container.add child
    result.add container
  else:
    let
      best = top.bestContainer(index, flags)
      score = index.scores.getOrDefault(best.key(), best.initialScore(flags))
      threshold = max(10.0, score * 0.2)
      className = best.attr("class")
    for sibling in index.parents[best.key()].elements:
      let bonus = (
        if className.len > 0 and className == sibling.attr("class"): score * 0.2
        else: 0.0
      )
      var includeSibling =
        sibling == best or (
          sibling.key() in index.scores and
          index.scores[sibling.key()] + bonus >= threshold
        )
      if not includeSibling and sibling.tag == "p":
        let
          text = sibling.plainText()
          length = text.textLength()
          density = sibling.linkDensity()
        includeSibling =
          (length > 80 and density < 0.25) or
          (length in 1 .. 79 and density == 0 and (text.endsWith('.') or ". " in text))
      if includeSibling:
        if sibling.tag notin ["div", "article", "section", "p", "ol", "ul"]:
          sibling.tag = "div"
        result.add sibling

proc spanSize(node: XmlNode, name: string): int =
  try:
    # Larger dimensions already qualify as data tables.
    result = clamp(parseInt(node.attr(name)), 1, 11)
  except ValueError:
    result = 1

proc isDataTable(table: XmlNode): bool =
  if table.attr("role") == "presentation" or table.attr("datatable") == "0":
    return
  if table.attr("summary").len > 0 or
      table.descendants(["col", "colgroup", "tfoot", "thead", "th"]).len > 0:
    return true
  for caption in table.descendants(["caption"]):
    if caption.len > 0:
      return true
  if table.descendants(["table"]).len == 0:
    var rows, columns: int
    for row in table.descendants(["tr"]):
      rows = min(rows + row.spanSize("rowspan"), 11)
      var size = 0
      for cell in row.descendants(["td"]):
        size = min(size + cell.spanSize("colspan"), 11)
      columns = max(columns, size)
    result =
      rows != 1 and columns != 1 and (rows >= 10 or columns > 4 or rows * columns > 10)

proc discardContainer(
    node: XmlNode, flags: set[ReaderFlag], inFigure, inDataTableOrCode: bool
): bool =
  if inDataTableOrCode or (node.tag == "table" and node.isDataTable()):
    return
  for table in node.descendants(["table"]):
    if table.isDataTable():
      return
  let weight = node.classWeight(flags)
  if weight < 0:
    return true
  let text = node.plainText()
  if text.count(',') >= 10:
    return
  if text.toLower() in [
    "ad", "advertising", "advertisement", "pub", "publicité", "werb", "werbung",
    "广告", "реклама", "anuncio", "loading", "正在加载",
    "загрузка", "chargement", "cargando", "loading…", "loading...",
  ]:
    return true
  let
    length = text.textLength()
    density = node.linkDensity()
    paragraphs = node.descendants(["p"]).len
    images = node.descendants(["img"]).len
    listItems = node.descendants(["li"])
    inputCount = node.descendants(["input"]).len
    embedCount = node.descendants(VideoTags).len
  var
    listLength = 0
    headingLength = 0
  for child in node.descendants(["ul", "ol"]):
    listLength += child.plainText().textLength()
  for child in node.descendants(Headings):
    headingLength += child.plainText().textLength()
  let
    isList = node.tag == "ul" or float(listLength) > float(length) * 0.9
    hasText =
      length > 0 and
      node.descendants(
        ["span", "li", "td", "blockquote", "dl", "div", "ol", "p", "pre", "table", "ul"]
      ).len > 0
    remove =
      (not inFigure and images > 1 and paragraphs * 2 < images) or
      (not isList and listItems.len - 100 > paragraphs) or inputCount > paragraphs div 3 or
      (
        not isList and not inFigure and float(headingLength) < float(length) * 0.9 and
        length < 25 and (images == 0 or images > 2) and density > 0
      ) or (not isList and weight < 25 and density > 0.2) or
      (weight >= 25 and density > 0.5) or (embedCount == 1 and length < 75) or
      embedCount > 1 or (images == 0 and not hasText)
  if remove and isList and images == listItems.len:
    for child in node.elements:
      var count = 0
      for element in child.elements:
        inc count
      if count > 1:
        return true
    return
  result = remove

proc restoreLazyImage(node: XmlNode) =
  if node.attrs.isNil:
    return
  let source = node.attr("src")
  var src, srcset: string
  for name, value in node.attrs:
    if name == "data-src":
      # Image CDNs often negotiate the format at an extensionless URL.
      src = value.strip()
    elif name == "data-srcset":
      srcset = value.strip()
    elif name notin ["src", "srcset", "alt"]:
      let lower = value.strip().toLowerAscii()
      for suffix in [".jpg", ".jpeg", ".png", ".webp", ".avif", ".heic", ".heif"]:
        let pos = lower.find(suffix)
        if pos >= 0:
          let endOfPath = pos + suffix.len
          if endOfPath < lower.len and lower[endOfPath] in Whitespace and
              lower[endOfPath .. ^1].strip().len > 0:
            srcset = value
          elif strutils.splitWhitespace(lower).len == 1:
            src = value
          break
  let placeholder =
    source.startsWith("data:image/") and not source.startsWith("data:image/svg+xml") and
    source.find(";base64,") >= 0 and source.len - source.find(',') - 1 < 133 and
    (src.len > 0 or srcset.len > 0)
  if placeholder:
    node.attrs.del("src")
  if not placeholder and (source.len > 0 or node.attr("srcset") notin ["", "null"]) and
      "lazy" notin node.attr("class").toLowerAscii():
    return
  var image = node
  if node.tag == "figure":
    if (src.len == 0 and srcset.len == 0) or node.descendants(["picture", "img"]).len > 0:
      return
    image = newElement("img")
    node.add image
  if src.len > 0:
    image.attribute("src", src)
  if srcset.len > 0:
    image.attribute("srcset", srcset)

proc cleanStylesAndImages(node: XmlNode) =
  if node.tag == "svg":
    return
  if not node.attrs.isNil:
    for attribute in PresentationAttributes:
      node.attrs.del(attribute)
    if node.tag in ["table", "th", "td", "hr", "pre"]:
      node.attrs.del("width")
      node.attrs.del("height")
  if node.tag in ["img", "figure", "picture"]:
    node.restoreLazyImage()
  for child in node.elements:
    child.cleanStylesAndImages()

proc shareElement(node: XmlNode): bool =
  for word in node.matchString().split(AllChars - (IdentChars - {'_'})):
    if word in ["share", "sharedaddy"]:
      return node.innerText().textLength() < CharacterThreshold

proc unsafeLink(value: string): bool =
  let schemeEnd = value.find(':')
  if schemeEnd >= 0:
    let scheme = value[0 ..< schemeEnd]
      .strip()
      .toLowerAscii()
      .replace("\t")
      .replace("\n")
      .replace("\r")
    result = scheme == "javascript"

proc embedLink(node: XmlNode, inFigure: bool): XmlNode =
  ## A link to what an `iframe`, `embed` or `object` shows, such as an
  ## interactive figure, since HtmlView cannot run it. Nil without a source.
  let source = node.attr(if node.tag == "object": "data" else: "src").strip()
  if source.len == 0 or source.unsafeLink():
    return
  let link = newElement("a")
  link.attrs = {"href": source}.toXmlAttributes()
  link.add newText(
    if inFigure: "Open the interactive figure" else: "Open the embedded content"
  )
  result = newElement("p")
  result.add link

proc cleanPass(
    parent: XmlNode,
    tags: openArray[string],
    flags: set[ReaderFlag],
    depth = 0,
    inFigure = false,
    inDataTableOrCode = false,
) =
  var children: seq[XmlNode]
  let protected =
    inDataTableOrCode or parent.tag == "code" or
    (parent.tag == "table" and parent.isDataTable())
  for i in 0 ..< parent.len:
    let node = parent[i]
    if node.kind == xnElement:
      let tag = node.tag
      if tags.len == 0:
        if tag in VideoTags:
          let link = node.embedLink(inFigure or parent.tag == "figure")
          if not link.isNil:
            children.add link
          continue
        if tag in
            ["footer", "link", "aside", "nav", "input", "textarea", "select", "button"] or
            (depth > 0 and node.shareElement()) or
            (tag in ["h1", "h2"] and node.classWeight(flags) < 0):
          continue
      node.cleanPass(
        tags, flags, depth + 1, inFigure or parent.tag == "figure", protected
      )
      if tag in tags and
          node.discardContainer(flags, inFigure or parent.tag == "figure", protected):
        continue
    children.add node
  if parent.len > 0:
    parent.replace(0 ..< parent.len, children)

proc tidyArticle(parent: XmlNode) =
  var children: seq[XmlNode]
  for i in 0 ..< parent.len:
    var node = parent[i]
    if node.kind == xnElement:
      node.tidyArticle()
      case node.tag
      of "h1":
        node.tag = "h2"
      of "p":
        if node.innerText().trimmed().len == 0 and node.descendants(["img"]).len == 0:
          continue
      of "br":
        let next = parent.nextNonBlank(i + 1)
        if next < parent.len and parent[next].tagName == "p":
          continue
      of "table":
        let
          body = node.singleChild(["tbody"])
          row = (if body.isNil: node else: body).singleChild(["tr"])
        if not row.isNil:
          let cell = row.singleChild(["td"])
          if not cell.isNil:
            var inlineContent = true
            for child in cell:
              if not child.phrasing():
                inlineContent = false
                break
            cell.tag = (if inlineContent: "p" else: "div")
            node = cell
      else:
        discard
    children.add node
  if parent.len > 0:
    parent.replace(0 ..< parent.len, children)

proc cleanArticle(root: XmlNode, flags: set[ReaderFlag]) =
  root.cleanStylesAndImages()
  if CleanConditionally in flags:
    for tag in ["form", "fieldset"]:
      root.cleanPass([tag], flags)
  root.cleanPass([], flags)
  if CleanConditionally in flags:
    for tag in ["table", "ul", "div"]:
      root.cleanPass([tag], flags)
  root.tidyArticle()

proc absoluteUrl(value, base, url: string): string =
  if base != url and value.startsWith('#'):
    $combine(parseUri(base), parseUri(value))
  else:
    value.resolvedAgainst(base)

proc resolveSrcset(value, base, url: string): string =
  # A data URI can contain commas. A URL token ends at whitespace, and only
  # its trailing commas (or commas in the descriptor) delimit candidates.
  var i = 0
  while i < value.len:
    if value[i] in Whitespace + {','}:
      result.add value[i]
      inc i
    else:
      let start = i
      while i < value.len and value[i] notin Whitespace:
        inc i
      var stop = i
      while stop > start and value[stop - 1] == ',':
        dec stop
      result.add value[start ..< stop].absoluteUrl(base, url)
      result.add value[stop ..< i]
      if stop == i:
        while i < value.len and value[i] != ',':
          result.add value[i]
          inc i

proc postProcess(parent: XmlNode, base, url: string) =
  var children: seq[XmlNode]
  for child in parent:
    var node = child
    if node.kind == xnElement:
      node.postProcess(base, url)
      if node.tag == "a":
        let href = node.attr("href")
        if href.unsafeLink():
          if node.len == 1 and node[0].kind == xnText:
            children.add node[0]
            continue
          node.tag = "span"
          node.attrs.del("href")
        elif href.len > 0:
          node.attribute("href", href.absoluteUrl(base, url))
      elif node.tag in ["img", "picture", "figure", "video", "audio", "source"]:
        for name in ["src", "poster", "srcset"]:
          let value = node.attr(name)
          if value.len > 0:
            node.attribute(
              name,
              (
                if name == "srcset": value.resolveSrcset(base, url)
                else: value.absoluteUrl(base, url)
              ),
            )
      if node.tag in ["div", "section"] and not node.attr("id").startsWith(
        "readability"
      ):
        if node.emptyElement():
          continue
        var nested = node.singleChild(["div", "section"])
        if not nested.isNil:
          if not node.attrs.isNil:
            for name, value in node.attrs:
              nested.attribute(name, value)
          node = nested
      if not node.attrs.isNil:
        # Keep the page class and code languages used by the native renderer.
        let words = strutils.splitWhitespace(node.attr("class"))
        var classes: seq[string]
        for i, name in words:
          if name == "page" or (
            node.tag in ["pre", "code"] and
            (name.startsWith("language-") or name.startsWith("lang-"))
          ):
            classes.add name
          elif name == "sourceCode" and node.tag in ["pre", "code"] and i < words.high:
            classes.add name
            classes.add words[i + 1]
        if classes.len > 0:
          node.attribute("class", classes.join(" "))
        else:
          node.attrs.del("class")
    children.add node
  if parent.len > 0:
    parent.replace(0 ..< parent.len, children)

proc appendBody(node, body, content: XmlNode, reached: var bool) =
  for child in node:
    if child == body:
      reached = true
      for item in child:
        content.add item
    elif reached:
      if child.tagName notin ["head", "title", "meta", "base", "link"]:
        content.add child
    elif child.tagName in ["document", "html", "head"]:
      child.appendBody(body, content, reached)

proc articleBody(document: XmlNode): XmlNode =
  let body = document.firstElement("body")
  if not body.isNil:
    if document == body:
      return body
    # htmlparser may end the body early at a mismatched close tag. The
    # top-level elements it recovered after that still belong to the body.
    result = newElement("body")
    var reached = false
    document.appendBody(body, result, reached)
    if reached:
      return
    return body

  result = newElement("body")
  let html = document.firstElement("html")
  let root = (if html.isNil: document else: html)
  if root.tagName in ["html", "document"]:
    for child in root:
      if child.tagName notin ["head", "title", "meta", "base", "link"]:
        result.add child
  elif root.tagName notin ["head", "title", "meta", "base", "link"]:
    result.add root

proc readArticle*(html: string, url = ""): Option[ReaderArticle] =
  ## Extract the article and its metadata. Returns none for pages without text.
  let document = parseReaderHtml(html)
  var article = document.readMetadata()
  var base = url
  let baseElement = document.firstElement("base")
  if not baseElement.isNil and baseElement.attr("href").len > 0:
    base = baseElement.attr("href").resolvedAgainst(url)

  let body = document.articleBody()
  body.prepareBreaks()
  var
    flags = {StripUnlikely, WeightClasses, CleanConditionally}
    longest: XmlNode
    length = 0
  for attempt in 0 .. 3:
    let page = body.cloneTree()
    var removeTitle = true
    page.prepareCandidates(flags, article, removeTitle)
    let candidate = page.collectArticle(flags)
    candidate.cleanArticle(flags)
    let size = candidate.plainText().textLength()
    if size > length:
      longest = candidate
      length = size
    if size >= CharacterThreshold:
      break
    case attempt
    of 0:
      flags.excl StripUnlikely
    of 1:
      flags.excl WeightClasses
    of 2:
      flags.excl CleanConditionally
    else:
      discard

  if longest.isNil:
    return none(ReaderArticle)

  let page = newElement("div")
  page.attribute("id", "readability-page-1")
  page.attribute("class", "page")
  for child in longest:
    page.add child
  let root = newXmlTree("div", [page])
  root.postProcess(base, url)
  if article.excerpt.len == 0:
    let paragraph = page.firstElement("p")
    if not paragraph.isNil:
      article.excerpt = paragraph.innerText().trimmed()
  article.textLength = page.innerText().textLength()
  article.content.addHtml(page)
  some(article)

proc readerableScore(node: XmlNode, inList = false): float =
  if node.kind != xnElement:
    return
  let
    tag = node.tag
    candidate =
      (tag in ["p", "pre", "article"] and (tag != "p" or not inList)) or
      (tag == "div" and not node.child("br").isNil)
  if candidate and node.visible(checkVisibility = false) and not node.unlikelyCandidate():
    let length = node.innerText().trimmed().textLength()
    if length >= 140:
      result += sqrt(float(length - 140))
  for child in node.elements:
    result += child.readerableScore(inList or tag == "li")
    if result > 20:
      return

proc isProbablyReaderable*(html: string): bool =
  ## Quickly estimate whether a page contains enough prose for reader view.
  parseReaderHtml(html).readerableScore() > 20
