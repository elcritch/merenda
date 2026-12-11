# Nim port of Mozilla's Readability.js.
# Copyright (c) 2010 Arc90 Inc
# SPDX-License-Identifier: Apache-2.0
# See READABILITY-LICENSE.md.

import std/[htmlparser, strtabs, strutils, unicode, xmltree]

import merenda/nimkit/text/doctrees/htmltokenizer

from ./htmlnodes import hasClass

const
  VoidTags = [
    "area", "base", "basefont", "br", "col", "embed", "frame", "hr", "img", "input",
    "isindex", "link", "meta", "param", "source", "track", "wbr",
  ]
  DroppedTags = ["script", "style", "noscript", "template", "svg"]
  Headings* = ["h1", "h2", "h3", "h4", "h5", "h6"]
  BlockTags* = ["blockquote", "dl", "div", "img", "ol", "p", "pre", "table", "ul"]
  Unlikely = [
    "-ad-", "ai2html", "banner", "breadcrumbs", "combx", "comment", "community",
    "cover-wrap", "disqus", "extra", "footer", "gdpr", "header", "legends", "menu",
    "related", "remark", "replies", "rss", "shoutbox", "sidebar", "skyscraper",
    "social", "sponsor", "supplemental", "ad-break", "agegate", "pagination", "pager",
    "popup", "yom-remote",
  ]
  MaybeCandidate =
    ["and", "article", "body", "column", "content", "main", "mathjax", "shadow"]
  PhrasingTags = [
    "abbr", "audio", "b", "bdo", "br", "button", "cite", "code", "data", "datalist",
    "dfn", "em", "embed", "i", "img", "input", "kbd", "label", "mark", "math", "meter",
    "object", "output", "progress", "q", "ruby", "samp", "select", "small", "span",
    "strong", "sub", "sup", "textarea", "time", "var", "wbr",
  ]
  JsSpaces = [
    Rune(9),
    Rune(10),
    Rune(11),
    Rune(12),
    Rune(13),
    Rune(32),
    Rune(0xA0),
    Rune(0x1680),
    Rune(0x2000),
    Rune(0x2001),
    Rune(0x2002),
    Rune(0x2003),
    Rune(0x2004),
    Rune(0x2005),
    Rune(0x2006),
    Rune(0x2007),
    Rune(0x2008),
    Rune(0x2009),
    Rune(0x200A),
    Rune(0x2028),
    Rune(0x2029),
    Rune(0x202F),
    Rune(0x205F),
    Rune(0x3000),
    Rune(0xFEFF),
  ]

func tagName*(node: XmlNode): string =
  if node.kind == xnElement:
    result = node.tag

iterator elements*(node: XmlNode): XmlNode =
  ## A text-only HTML response can have a text node at the root.
  if node.kind == xnElement:
    for child in node:
      if child.kind == xnElement:
        yield child

proc collectElements(node: XmlNode, tags: openArray[string], found: var seq[XmlNode]) =
  for child in node.elements:
    if tags.len == 0 or child.tag in tags:
      found.add child
    child.collectElements(tags, found)

proc descendants*(node: XmlNode, tags: openArray[string] = []): seq[XmlNode] =
  node.collectElements(tags, result)

proc firstElement*(node: XmlNode, tag: string): XmlNode =
  if node.tagName == tag:
    return node
  for child in node.elements:
    result = child.firstElement(tag)
    if not result.isNil:
      return

proc attribute*(node: XmlNode, key, value: string) =
  if node.attrs.isNil:
    node.attrs = newStringTable(modeCaseSensitive)
  node.attrs[key] = value

proc cloneTree*(node: XmlNode): XmlNode =
  if node.kind == xnElement:
    result = newElement(node.tag)
    if not node.attrs.isNil:
      for key, value in node.attrs:
        result.attribute(key, value)
    for child in node:
      result.add child.cloneTree()
  else:
    # Text nodes are shared between attempts and treated as immutable.
    result = node

proc markupName(name: string): bool =
  if name.len == 0:
    return
  for ch in name:
    if ch notin IdentChars + {'-', ':', '.'}:
      return
  result = true

proc addAttribute(markup: var string, name, value: string, forXmlParser = false) =
  markup.add " " & name & "=\""
  if forXmlParser:
    # parsexml collapses literal whitespace within quoted attributes.
    for ch in value:
      case ch
      of ' ':
        markup.add "&#32;"
      of '\t':
        markup.add "&#9;"
      of '\n':
        markup.add "&#10;"
      of '\r':
        markup.add "&#13;"
      of '<':
        markup.add "&lt;"
      of '>':
        markup.add "&gt;"
      of '&':
        markup.add "&amp;"
      of '"':
        markup.add "&quot;"
      else:
        markup.add ch
  else:
    markup.addEscaped value
  markup.add '"'

proc nestedScriptInComment(text: string): bool =
  let comment = text.rfind("<!--")
  if comment >= 0 and text.rfind("-->") < comment:
    let start = text.toLowerAscii().find("<script", comment + 4)
    if start >= 0:
      let stop = start + "<script".len
      result = stop < text.len and text[stop] in Whitespace + {'/', '>'}

proc normalizeMermaidBlocks(node: XmlNode) =
  if node.kind != xnElement:
    return
  if node.tag in ["div", "pre"] and node.hasClass("mermaid"):
    # Keep diagram source and line breaks through Readability's cleanup.
    let source = node.innerText()
    node.tag = "pre"
    node.attribute("class", "language-mermaid")
    if node.len > 0:
      node.replace(0 ..< node.len, [newText(source)])
  else:
    for child in node.elements:
      child.normalizeMermaidBlocks()

proc parseReaderHtml*(html: string): XmlNode =
  ## Normalize raw-text elements and attributes before htmlparser builds the tree.
  ## In particular, markup inside a script must never mis-nest the following article.
  var tokenizer = initHtmlTokenizer(html)
  var
    droppedTag = ""
    dropDepth = 0
    doubleEscapedScript = false
    keepLinkedData = false
    markup = newStringOfCap(html.len)
  while tokenizer.next():
    let name = tokenizer.name
    case tokenizer.kind
    of htkStartTag:
      if dropDepth > 0:
        if name == droppedTag and not (name == "svg" and tokenizer.selfClosing):
          inc dropDepth
      elif name in DroppedTags:
        if name != "svg" or not tokenizer.selfClosing:
          droppedTag = name
          dropDepth = 1
          keepLinkedData =
            name == "script" and tokenizer.attr("type") == "application/ld+json"
          if keepLinkedData:
            markup.add "<script type='application/ld+json'>"
      elif name.markupName:
        markup.add '<' & name
        for i in 0 ..< tokenizer.attrCount:
          let attrName = tokenizer.attrName(i)
          if attrName.markupName:
            markup.addAttribute(attrName, tokenizer.attrValue(i), forXmlParser = true)
        markup.add '>'
        # The stdlib's void-element set omits input, embed and track.
        if name in VoidTags and htmlTag(name) notin SingleTags:
          markup.add "</" & name & ">"
    of htkEndTag:
      if dropDepth > 0:
        if name == droppedTag:
          if name == "script" and doubleEscapedScript:
            doubleEscapedScript = false
            tokenizer.startRawText(name)
          else:
            dec dropDepth
            if dropDepth == 0 and keepLinkedData:
              markup.add "</script>"
              keepLinkedData = false
      elif name.markupName and name notin VoidTags and name notin DroppedTags:
        markup.add "</" & name & ">"
    of htkText:
      if dropDepth == 0 or keepLinkedData:
        markup.addEscaped tokenizer.text
      if droppedTag == "script" and dropDepth > 0:
        doubleEscapedScript = tokenizer.text.nestedScriptInComment()
    of htkComment:
      discard
  if keepLinkedData:
    markup.add "</script>"
  result = parseHtml(markup)
  result.normalizeMermaidBlocks()

proc addHtml*(markup: var string, node: XmlNode) =
  ## Serialize without pretty-printing whitespace or XML-style empty HTML elements.
  case node.kind
  of xnElement:
    if node.tag in DroppedTags:
      return
    markup.add '<' & node.tag
    if not node.attrs.isNil:
      for key, value in node.attrs:
        if key.markupName and not key.startsWith("on"):
          markup.addAttribute(key, value)
    markup.add '>'
    if node.tag notin VoidTags:
      # htmlparser retains the first newline. HtmlView applies the HTML pre rule.
      for child in node:
        markup.addHtml(child)
      markup.add "</" & node.tag & ">"
  of xnText, xnCData, xnVerbatimText:
    markup.addEscaped node.text
  else:
    discard

func trimmed*(text: string): string =
  unicode.strip(text, runes = JsSpaces)

func textLength*(text: string): int =
  ## JavaScript string length counts UTF-16 code units.
  for rune in text.runes:
    result += (if int(rune) > 0xFFFF: 2 else: 1)

proc plainText*(node: XmlNode): string =
  let text = node.innerText().trimmed()
  var
    first: Rune
    spaces = 0
  for rune in text.runes:
    if rune in JsSpaces:
      if spaces == 0:
        first = rune
      inc spaces
    else:
      case spaces
      of 0:
        discard
      of 1:
        result.add first
      else:
        result.add ' '
      spaces = 0
      result.add rune

func matchesAny*(text: string, signs: openArray[string]): bool =
  for sign in signs:
    if sign in text:
      return true

func matchString*(node: XmlNode): string =
  (node.attr("class") & " " & node.attr("id")).toLowerAscii()

func unlikelyCandidate*(node: XmlNode): bool =
  let marker = node.matchString()
  marker.matchesAny(Unlikely) and not marker.matchesAny(MaybeCandidate)

func visible*(node: XmlNode, checkVisibility = true): bool =
  if (not node.attrs.isNil and node.attrs.hasKey("hidden")) or
      (node.attr("aria-hidden") == "true" and "fallback-image" notin node.attr("class")):
    return
  for declaration in node.attr("style").toLowerAscii().split(';'):
    let colon = declaration.find(':')
    if colon >= 0:
      let
        name = strutils.strip(declaration[0 ..< colon])
        value = strutils.strip(declaration[colon + 1 .. ^1].split('!', maxsplit = 1)[0])
      if (name == "display" and value == "none") or
          (checkVisibility and name == "visibility" and value == "hidden"):
        return
  result = true

proc linkDensity*(node: XmlNode): float =
  let length = node.plainText().textLength()
  if length > 0:
    for link in node.descendants(["a"]):
      let href = link.attr("href")
      let weight = (if href.len > 1 and href[0] == '#': 0.3 else: 1.0)
      result += float(link.plainText().textLength()) * weight
    result /= float(length)

proc whitespace*(node: XmlNode): bool =
  node.tagName == "br" or (node.kind == xnText and node.text.trimmed().len == 0)

proc phrasing*(node: XmlNode): bool =
  let tag = node.tagName
  if node.kind == xnText or tag in PhrasingTags:
    return true
  if tag in ["a", "del", "ins"]:
    for child in node:
      if not child.phrasing():
        return
    return true

proc singleChild*(node: XmlNode, tags: openArray[string]): XmlNode =
  for child in node:
    if child.kind == xnElement:
      if not result.isNil or child.tag notin tags:
        return nil
      result = child
    elif child.kind == xnText and child.text.len > 0 and child.text[^1] notin Whitespace and
        child.text.trimmed().len > 0:
      return nil

proc emptyElement*(node: XmlNode): bool =
  if node.innerText().trimmed().len == 0:
    var elementCount = 0
    for child in node.elements:
      inc elementCount
    result = elementCount == 0 or elementCount == node.descendants(["br", "hr"]).len

proc appendPhrasing*(paragraph, parent: XmlNode, first, last: int) =
  var
    start = first
    stop = last
  while start < stop and parent[start].whitespace():
    inc start
  while stop > start and parent[stop - 1].whitespace():
    dec stop
  for i in start ..< stop:
    paragraph.add parent[i]

proc nextNonBlank*(node: XmlNode, index: int): int =
  result = index
  while result < node.len and node[result].kind != xnElement and
      node[result].innerText().trimmed().len == 0:
    inc result

proc prepareBreaks*(node: XmlNode) =
  var i = 0
  while i < node.len:
    let child = node[i]
    if child.kind == xnElement:
      if child.tag == "font":
        child.tag = "span"
      if child.tag == "br":
        var
          next = node.nextNonBlank(i + 1)
          afterBreaks = i + 1
        while next < node.len and node[next].tagName == "br":
          afterBreaks = next + 1
          next = node.nextNonBlank(afterBreaks)
        if afterBreaks > i + 1:
          let paragraph = newElement("p")
          var stop = afterBreaks
          while stop < node.len and node[stop].phrasing():
            if node[stop].tagName == "br":
              next = node.nextNonBlank(stop + 1)
              if next < node.len and node[next].tagName == "br":
                break
            inc stop
          paragraph.appendPhrasing(node, afterBreaks, stop)
          node.replace(i ..< stop, [paragraph])
          if node.tag == "p":
            node.tag = "div"
      elif child.tag notin ["pre", "listing", "xmp"]:
        child.prepareBreaks()
    inc i
