## Writes a `DocTree` as HTML in the form of the CommonMark reference
## renderer, so Markdown parsing can be checked against the spec's examples.
## For tests only: it reads single-chunk documents.

import std/strutils

import merenda/nimkit/text/doctrees/doctree

proc addEscaped(output: var string, text: string) =
  for character in text:
    case character
    of '&':
      output.add "&amp;"
    of '<':
      output.add "&lt;"
    of '>':
      output.add "&gt;"
    of '"':
      output.add "&quot;"
    else:
      output.add character

proc normalizeUri(uri: string): string =
  ## Percent-encode the bytes the reference renderer encodes, keeping
  ## existing escapes.
  const Safe =
    Letters + Digits + {
      ';', '/', '?', ':', '@', '&', '=', '+', '$', ',', '-', '_', '.', '!', '~', '*',
      '\'', '(', ')', '#',
    }
  var index = 0
  while index < uri.len:
    let character = uri[index]
    if character in Safe:
      result.add character
    elif character == '%' and index + 2 < uri.len and uri[index + 1] in HexDigits and
        uri[index + 2] in HexDigits:
      result.add uri[index .. index + 2]
      index += 2
    else:
      result.add '%' & toHex(ord(character), 2)
    inc index

proc cr(output: var string) =
  if output.len > 0 and output[^1] != '\n':
    output.add '\n'

proc childText(chunk: DocChunk, index: int): string =
  for child in chunk.children(index):
    result.add chunk.text(chunk[child])

proc writeNode(chunk: DocChunk, index: int, output: var string, tight: bool)

proc writeChildren(chunk: DocChunk, index: int, output: var string, tight = false) =
  for child in chunk.children(index):
    chunk.writeNode(child, output, tight)

proc writeNode(chunk: DocChunk, index: int, output: var string, tight: bool) =
  let node = chunk[index]
  case node.kind
  of dkText:
    output.addEscaped chunk.text(node)
  of dkSoftBreak:
    output.add '\n'
  of dkHardBreak:
    output.add "<br />\n"
  of dkParagraph:
    if tight:
      chunk.writeChildren(index, output)
    else:
      output.cr()
      output.add "<p>"
      chunk.writeChildren(index, output)
      output.add "</p>"
      output.cr()
  of dkHeading:
    output.cr()
    output.add "<h" & $node.extra & ">"
    chunk.writeChildren(index, output)
    output.add "</h" & $node.extra & ">"
    output.cr()
  of dkCodeBlock:
    output.cr()
    let language = chunk.attr(index, dakLanguage)
    if language.len > 0:
      output.add "<pre><code class=\"language-"
      output.addEscaped language
      output.add "\">"
    else:
      output.add "<pre><code>"
    output.addEscaped chunk.childText(index)
    output.add "</code></pre>"
    output.cr()
  of dkHtmlBlock:
    output.cr()
    output.add chunk.childText(index)
    output.cr()
  of dkThematicBreak:
    output.cr()
    output.add "<hr />"
    output.cr()
  of dkBlockquote:
    output.cr()
    output.add "<blockquote>"
    output.cr()
    chunk.writeChildren(index, output)
    output.cr()
    output.add "</blockquote>"
    output.cr()
  of dkList:
    let tag = if dfOrdered in node.flags: "ol" else: "ul"
    output.cr()
    output.add "<" & tag
    if dfOrdered in node.flags and chunk.listStart(index) != 1:
      output.add " start=\"" & $chunk.listStart(index) & "\""
    output.add ">"
    output.cr()
    chunk.writeChildren(index, output, tight = dfLoose notin node.flags)
    output.cr()
    output.add "</" & tag & ">"
    output.cr()
  of dkListItem:
    output.add "<li>"
    chunk.writeChildren(index, output, tight)
    output.add "</li>"
    output.cr()
  of dkEmphasis, dkStrong, dkStrike:
    let tag =
      case node.kind
      of dkEmphasis: "em"
      of dkStrong: "strong"
      else: "del"
    output.add "<" & tag & ">"
    chunk.writeChildren(index, output)
    output.add "</" & tag & ">"
  of dkCode:
    output.add "<code>"
    output.addEscaped chunk.childText(index)
    output.add "</code>"
  of dkHtml:
    output.add chunk.childText(index)
  of dkLink:
    output.add "<a href=\""
    output.addEscaped normalizeUri(chunk.attr(index, dakHref))
    output.add "\""
    if chunk.hasAttr(index, dakTitle):
      output.add " title=\""
      output.addEscaped chunk.attr(index, dakTitle)
      output.add "\""
    output.add ">"
    chunk.writeChildren(index, output)
    output.add "</a>"
  of dkImage:
    output.add "<img src=\""
    output.addEscaped normalizeUri(chunk.attr(index, dakSrc))
    output.add "\" alt=\""
    output.addEscaped chunk.attr(index, dakAlt)
    output.add "\""
    if chunk.hasAttr(index, dakTitle):
      output.add " title=\""
      output.addEscaped chunk.attr(index, dakTitle)
      output.add "\""
    output.add " />"
  else:
    chunk.writeChildren(index, output)

proc writeHtml*(tree: DocTree): string =
  for chunk in tree.chunks:
    for root in chunk.roots:
      chunk.writeNode(root, result, tight = false)
