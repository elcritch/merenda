## Pick the readable part of an article page for display in an `HtmlView`.

import std/[htmlparser, xmltree]

import merenda/foundation/urls

import ./htmlnodes

const
  PageChromeTags = ["nav", "footer", "aside", "form"]
  MinimumArticleText = 200

proc removePageChrome(node: XmlNode) =
  ## Drop navigation, footers, sidebars and forms.
  var index = 0
  while index < node.len:
    let child = node[index]
    if child.kind == xnElement and child.tag in PageChromeTags:
      node.delete(index)
    else:
      if child.kind == xnElement:
        child.removePageChrome()
      inc index

proc paragraphText(node: XmlNode): int =
  for child in node:
    if child.kind == xnElement and child.tag == "p":
      result += child.innerText().len

proc findDensestBlock(node: XmlNode, best: var XmlNode, bestText: var int) =
  ## The element whose own paragraphs hold the most text.
  let text = node.paragraphText()
  if text > bestText:
    best = node
    bestText = text
  for child in node:
    if child.kind == xnElement:
      child.findDensestBlock(best, bestText)

proc findMainContent*(document: XmlNode): XmlNode =
  ## The element most likely to hold a page's text: its first `article` or
  ## `main`, the Hacker News post text, the block with the most paragraph
  ## text, or else the body. Navigation and other page chrome is removed.
  for tag in ["article", "main"]:
    let found = document.findAll(tag)
    if found.len > 0:
      result = found[0]
      break
  if result.isNil:
    result = document.firstWithClass("div", "toptext")
  if result.isNil:
    var bestText = 0
    document.findDensestBlock(result, bestText)
    if bestText < MinimumArticleText:
      let bodies = document.findAll("body")
      result = (if bodies.len > 0: bodies[0] else: document)
  result.removePageChrome()

proc errorHtml*(message, url: string): string =
  ## A page explaining that `url` could not be shown, with a link to it.
  "<h2>Could not load the article</h2><p>" & xmltree.escape(message) &
    "</p><p><a href=\"" & xmltree.escape(url) & "\">Open it in the browser</a></p>"

proc articleHtml*(source, mediaType, url: string): string =
  ## The HTML to show for a page downloaded from `url`: the main content of
  ## an HTML page, plain text as preformatted text, an image, or a link to
  ## anything else.
  let kind = mediaType.normalizedMediaType()
  if kind == "text/plain":
    return "<pre>" & xmltree.escape(source) & "</pre>"
  if kind.len > 0 and kind notin ["text/html", "application/xhtml+xml"]:
    if kind.isImageMediaType():
      return "<p><img src=\"" & xmltree.escape(url) & "\"></p>"
    return errorHtml("The reader cannot show " & kind & " files.", url)
  $parseHtml(source).findMainContent()
