## A streaming HTML tokenizer.
##
## `next` reads one token at a time into reused buffers, so tokenizing
## allocates only while a buffer grows. Text and attribute values come out with
## character references decoded and line endings normalized. After a `script`,
## `style` or similar start tag the tokenizer reads raw text up to the matching
## end tag, and after `textarea` or `title` it reads text in which only
## character references are decoded.

import std/[strutils, unicode]

import ./htmlentities

export htmlentities

type
  HtmlTokenKind* = enum
    htkText
    htkStartTag
    htkEndTag
    htkComment

  HtmlTokenizer* = object
    source: string
    pos: int
    rawTag: string ## The element whose raw text comes next, or "".
    rawEscapable: bool
    kind*: HtmlTokenKind
    start*: int ## The source offset where the token starts.
    name*: string ## The tag name in lower case.
    text*: string ## Decoded text, or a comment's contents.
    selfClosing*: bool
    attrNames: seq[string]
    attrValues: seq[string]
    attrCount: int

const
  RawTextTags = ["script", "style", "xmp", "iframe", "noembed", "noframes"]
  EscapableRawTextTags = ["textarea", "title"]
  HtmlSpace = {' ', '\t', '\n', '\f', '\r'}
  MaxAttributes = 256 ## Later attributes of one tag are ignored.

proc initHtmlTokenizer*(source: sink string): HtmlTokenizer =
  HtmlTokenizer(source: source)

proc startRawText*(tokenizer: var HtmlTokenizer, tag: string) =
  ## Read raw text up to `</tag>` next, as after `tag`'s start tag. For HTML
  ## split into fragments, when an earlier fragment ended inside raw text.
  if tag in RawTextTags:
    tokenizer.rawTag = tag
    tokenizer.rawEscapable = false
  elif tag in EscapableRawTextTags:
    tokenizer.rawTag = tag
    tokenizer.rawEscapable = true

proc inRawText*(tokenizer: HtmlTokenizer): bool {.inline.} =
  ## Whether raw text comes next, after a start tag such as `script`.
  tokenizer.rawTag.len > 0

proc attrCount*(tokenizer: HtmlTokenizer): int {.inline.} =
  tokenizer.attrCount

proc attrName*(tokenizer: HtmlTokenizer, index: int): lent string {.inline.} =
  tokenizer.attrNames[index]

proc attrValue*(tokenizer: HtmlTokenizer, index: int): lent string {.inline.} =
  tokenizer.attrValues[index]

proc attr*(tokenizer: HtmlTokenizer, name: string): string =
  ## The current tag's attribute called `name`, or "".
  for index in 0 ..< tokenizer.attrCount:
    if tokenizer.attrNames[index] == name:
      return tokenizer.attrValues[index]

proc hasAttr*(tokenizer: HtmlTokenizer, name: string): bool =
  for index in 0 ..< tokenizer.attrCount:
    if tokenizer.attrNames[index] == name:
      return true

proc decodeCharRef(source: string, pos, last: int, output: var string): int =
  ## Decode the character reference at `source[pos] == '&'`, reading no further
  ## than `last`, into `output` and return the position after it. An unknown
  ## reference is kept as written.
  var index = pos + 1
  if index < last and source[index] == '#':
    inc index
    var
      code = 0
      digits = 0
      hex = false
    if index < last and source[index] in {'x', 'X'}:
      hex = true
      inc index
    while index < last:
      let character = source[index]
      var digit = -1
      if character in Digits:
        digit = ord(character) - ord('0')
      elif hex and character in {'a' .. 'f'}:
        digit = ord(character) - ord('a') + 10
      elif hex and character in {'A' .. 'F'}:
        digit = ord(character) - ord('A') + 10
      if digit < 0:
        break
      code = min(code * (if hex: 16 else: 10) + digit, 0x110000)
      inc digits
      inc index
    if digits == 0:
      output.add '&'
      return pos + 1
    if index < last and source[index] == ';':
      inc index
    if code == 0 or code > 0x10FFFF or code in 0xD800 .. 0xDFFF:
      code = 0xFFFD
    output.add Rune(code)
    return index
  while index < last and source[index] in IdentChars:
    inc index
  let name = source[pos + 1 ..< index]
  if index < last and source[index] == ';':
    let value = namedCharRef(name)
    if value.len > 0:
      output.add value
      return index + 1
  elif name in ["amp", "lt", "gt", "quot", "nbsp"]:
    output.add namedCharRef(name)
    return index
  output.add '&'
  pos + 1

proc addDecoded(output: var string, source: string, first, last: int, decode: bool) =
  ## Append `source[first ..< last]`, normalizing line endings and decoding
  ## character references when `decode` is set.
  var index = first
  while index < last:
    let character = source[index]
    if character == '\r':
      output.add '\n'
      inc index
      if index < last and source[index] == '\n':
        inc index
    elif character == '&' and decode:
      index = decodeCharRef(source, index, last, output)
    else:
      output.add character
      inc index

proc decodeCharRefs*(text: string): string =
  ## `text` with its character references decoded, as in an attribute value.
  result.addDecoded(text, 0, text.len, decode = true)

proc startsMarkup(source: string, pos: int): bool =
  ## Whether the `<` at `pos` starts a tag, comment or declaration.
  pos + 1 < source.len and (
    source[pos + 1] in Letters or source[pos + 1] in {'!', '?'} or
    (source[pos + 1] == '/' and pos + 2 < source.len and source[pos + 2] in Letters)
  )

proc readName(tokenizer: var HtmlTokenizer) =
  tokenizer.name.setLen(0)
  while tokenizer.pos < tokenizer.source.len and
      tokenizer.source[tokenizer.pos] notin HtmlSpace + {'/', '>'}:
    tokenizer.name.add toLowerAscii(tokenizer.source[tokenizer.pos])
    inc tokenizer.pos

proc skipSpace(tokenizer: var HtmlTokenizer) =
  while tokenizer.pos < tokenizer.source.len and
      tokenizer.source[tokenizer.pos] in HtmlSpace:
    inc tokenizer.pos

proc addAttribute(tokenizer: var HtmlTokenizer, name: string, first, last: int) =
  if tokenizer.attrCount == MaxAttributes:
    return
  for index in 0 ..< tokenizer.attrCount:
    if tokenizer.attrNames[index] == name:
      return # The first of duplicate attributes wins.
  if tokenizer.attrCount == tokenizer.attrNames.len:
    tokenizer.attrNames.add ""
    tokenizer.attrValues.add ""
  let slot = tokenizer.attrCount
  tokenizer.attrNames[slot].setLen(0)
  tokenizer.attrNames[slot].add name
  tokenizer.attrValues[slot].setLen(0)
  tokenizer.attrValues[slot].addDecoded(tokenizer.source, first, last, decode = true)
  inc tokenizer.attrCount

proc readAttributes(tokenizer: var HtmlTokenizer): bool =
  ## Read attributes up to and including `>`. Returns false at the end of input.
  let source = tokenizer.source.len
  var name = ""
  while true:
    tokenizer.skipSpace()
    if tokenizer.pos >= source:
      return false
    let character = tokenizer.source[tokenizer.pos]
    if character == '>':
      inc tokenizer.pos
      return true
    if character == '/':
      inc tokenizer.pos
      if tokenizer.pos < source and tokenizer.source[tokenizer.pos] == '>':
        tokenizer.selfClosing = true
      continue
    name.setLen(0)
    name.add toLowerAscii(character)
    inc tokenizer.pos
    while tokenizer.pos < source and
        tokenizer.source[tokenizer.pos] notin HtmlSpace + {'/', '>', '='}:
      name.add toLowerAscii(tokenizer.source[tokenizer.pos])
      inc tokenizer.pos
    tokenizer.skipSpace()
    if tokenizer.pos < source and tokenizer.source[tokenizer.pos] == '=':
      inc tokenizer.pos
      tokenizer.skipSpace()
      if tokenizer.pos >= source:
        return false
      let quote = tokenizer.source[tokenizer.pos]
      if quote in {'"', '\''}:
        let first = tokenizer.pos + 1
        let last = tokenizer.source.find(quote, first)
        if last < 0:
          return false
        tokenizer.addAttribute(name, first, last)
        tokenizer.pos = last + 1
      else:
        let first = tokenizer.pos
        while tokenizer.pos < source and
            tokenizer.source[tokenizer.pos] notin HtmlSpace + {'>'}:
          inc tokenizer.pos
        tokenizer.addAttribute(name, first, tokenizer.pos)
    else:
      tokenizer.addAttribute(name, tokenizer.pos, tokenizer.pos)

proc findRawEnd(tokenizer: HtmlTokenizer): int =
  ## The position of the `</tag` that ends the current raw text, or the end.
  var index = tokenizer.pos
  let tag = tokenizer.rawTag
  while true:
    index = tokenizer.source.find("</", index)
    if index < 0:
      return tokenizer.source.len
    let after = index + 2 + tag.len
    if after <= tokenizer.source.len and
        cmpIgnoreCase(tokenizer.source[index + 2 ..< after], tag) == 0 and (
      after == tokenizer.source.len or tokenizer.source[after] in HtmlSpace + {'/', '>'}
    ):
      return index
    index += 2

proc next*(tokenizer: var HtmlTokenizer): bool =
  ## Read the next token. Returns false at the end of input.
  let source = tokenizer.source.len
  tokenizer.attrCount = 0
  tokenizer.selfClosing = false
  tokenizer.text.setLen(0)
  if tokenizer.rawTag.len > 0:
    let last = tokenizer.findRawEnd()
    tokenizer.start = tokenizer.pos
    tokenizer.kind = htkText
    tokenizer.text.addDecoded(
      tokenizer.source, tokenizer.pos, last, decode = tokenizer.rawEscapable
    )
    tokenizer.pos = last
    tokenizer.rawTag.setLen(0)
    if tokenizer.text.len > 0:
      return true
  while tokenizer.pos < source:
    tokenizer.start = tokenizer.pos
    if tokenizer.source[tokenizer.pos] != '<' or
        not tokenizer.source.startsMarkup(tokenizer.pos):
      var last = tokenizer.pos + 1
      while last < source:
        last = tokenizer.source.find('<', last)
        if last < 0:
          last = source
        elif tokenizer.source.startsMarkup(last):
          break
        else:
          inc last
      tokenizer.kind = htkText
      tokenizer.text.addDecoded(tokenizer.source, tokenizer.pos, last, decode = true)
      tokenizer.pos = last
      return true
    let marker = tokenizer.source[tokenizer.pos + 1]
    if marker == '!' and tokenizer.source.continuesWith("<!--", tokenizer.pos):
      let first = tokenizer.pos + 4
      var stop, after: int
      if tokenizer.source.continuesWith("<!-->", tokenizer.pos):
        (stop, after) = (first, first + 1)
      elif tokenizer.source.continuesWith("<!--->", tokenizer.pos):
        (stop, after) = (first, first + 2)
      else:
        stop = tokenizer.source.find("-->", first)
        after = stop + 3
        if stop < 0:
          (stop, after) = (source, source)
      tokenizer.kind = htkComment
      tokenizer.text.add tokenizer.source[first ..< stop]
      tokenizer.pos = after
      return true
    if marker in {'!', '?'}:
      let last = tokenizer.source.find('>', tokenizer.pos)
      tokenizer.kind = htkComment
      let stop = if last < 0: source else: last
      tokenizer.text.add tokenizer.source[tokenizer.pos + 2 ..< stop]
      tokenizer.pos = stop + 1
      return true
    if marker == '/':
      tokenizer.pos += 2
      tokenizer.readName()
      let last = tokenizer.source.find('>', tokenizer.pos)
      if last < 0:
        tokenizer.pos = source
        return false
      tokenizer.pos = last + 1
      tokenizer.kind = htkEndTag
      return true
    inc tokenizer.pos
    tokenizer.readName()
    if not tokenizer.readAttributes():
      tokenizer.pos = source
      return false
    tokenizer.kind = htkStartTag
    tokenizer.startRawText(tokenizer.name)
    return true
