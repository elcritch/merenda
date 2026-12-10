## Pick the readable part of an article page for display in an `HtmlView`.

import std/[options, uri, xmltree]

import merenda/foundation/urls

import ./[htmlnodes, readability, readabilitydom]

proc errorHtml*(message, url: string): string =
  ## A page explaining that `url` could not be shown, with a link to it.
  "<h2>Could not load the article</h2><p>" & xmltree.escape(message) &
    "</p><p><a href=\"" & xmltree.escape(url) & "\">Open it in the browser</a></p>"

proc sourceLinkHtml*(url, site: string): string =
  ## A line above the article that opens the original page in the browser.
  ## `site` names it; when empty, the address's host does.
  let name = (if site.len > 0: site else: parseUri(url).hostname)
  "<p><a href=\"" & xmltree.escape(url) & "\">Open " & xmltree.escape(name) &
    " in the browser</a></p>"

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
  let address = parseUri(url)
  if address.hostname == "news.ycombinator.com" and address.path == "/item":
    # An Ask HN post can be a single line above a long comment thread.
    let post = source.parseReaderHtml().firstWithClass("div", "toptext")
    if not post.isNil:
      result.addHtml(post)
      return
  else:
    let article = source.readArticle(url)
    if article.isSome:
      let reader = article.get()
      if reader.title.len > 0:
        result.add "<h1>" & xmltree.escape(reader.title) & "</h1>"
      if reader.byline.len > 0:
        result.add "<p><em>" & xmltree.escape(reader.byline) & "</em></p>"
      result.add reader.content
      return
  # Readability finds no article on short pages, such as a personal page
  # under 500 characters. Show the page as it is rather than nothing.
  let document = source.parseReaderHtml()
  let body = document.firstElement("body")
  result.addHtml(if body.isNil: document else: body)
  if document.plainText().trimmed().len == 0:
    result = errorHtml("The page has no text to show.", url)
