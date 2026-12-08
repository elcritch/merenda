## Read the comment thread on a Hacker News item page and lay it out as HTML
## for `HtmlView`.

import std/[htmlparser, strutils, xmltree]

import ./[frontpage, htmlnodes]

const
  MaximumIndent = 8 ## Deeper replies stop indenting so text keeps its width.
  CommentRowStart = "<tr class=\"athing comtr\""

type Comment* = object ## One comment, in thread order.
  id*, user*, age*: string
  depth*: int ## 0 for replies to the story, 1 for replies to those, and so on.
  html*: string ## The comment's text as HTML; empty when deleted or flagged.

func commentsUrl*(id: string): string =
  ## The item page that holds the comments on story `id`.
  HnUrl & "item?id=" & id

proc innerHtml(node: XmlNode): string =
  for child in node:
    result.add $child

func isReplyLink(node: XmlNode): bool =
  ## The "reply" link under each comment, or an element holding only it.
  if node.kind != xnElement:
    return
  if node.hasClass("reply"):
    return true
  node.innerText().strip() == "reply" and (
    node.attr("href").startsWith("reply?") or
    node.findAll("a").len == 1 and node.findAll("a")[0].attr("href").startsWith(
      "reply?"
    )
  )

proc removeReplyLinks(node: XmlNode) =
  ## Drop the "reply" links. `htmlparser` can move them into the comment's
  ## text when it closes the unclosed `<p>` around them late.
  var index = 0
  while index < node.len:
    let child = node[index]
    if child.isReplyLink():
      node.delete(index)
    else:
      if child.kind == xnElement:
        child.removeReplyLinks()
      inc index

proc readDepth(row: XmlNode): int =
  let indent = row.firstWithClass("td", "ind")
  if not indent.isNil:
    try:
      result = parseInt(indent.attr("indent"))
    except ValueError:
      # Older pages give the indent only as a spacer image, 40 pixels a level.
      for image in indent.findAll("img"):
        try:
          result = parseInt(image.attr("width")) div 40
        except ValueError:
          discard

proc readComment(row: XmlNode): Comment =
  result = Comment(id: row.attr("id"), depth: row.readDepth())
  let head = row.firstWithClass("span", "comhead")
  if not head.isNil:
    result.user = head.userName()
    let age = head.firstWithClass("span", "age")
    if not age.isNil:
      result.age = age.innerText()
  let text = row.firstWithClass("div", "commtext")
  if not text.isNil:
    text.removeReplyLinks()
    result.html = text.innerHtml()

iterator commentRows(html: string): string =
  ## Each comment row's markup. The page's nested tables trip up
  ## `htmlparser`, which loses every row after the first when it parses the
  ## whole page, so each row is parsed on its own.
  var start = html.find(CommentRowStart)
  while start >= 0:
    let next = html.find(CommentRowStart, start + CommentRowStart.len)
    yield html[start ..< (if next < 0: html.len else: next)]
    start = next

proc parseComments*(html: string): seq[Comment] =
  ## Read the `comtr` rows of an item page, in the order the page shows them.
  for markup in html.commentRows():
    # A lone row parses as the document root, so check it before its children.
    let root = parseHtml(markup)
    var rows = @[root]
    rows.add root.findAll("tr")
    for row in rows:
      if row.kind == xnElement and row.hasClass("athing") and row.hasClass("comtr"):
        result.add row.readComment()
        break

proc commentsHtml*(story: Story, comments: openArray[Comment]): string =
  ## The thread as HTML: each reply indented under its parent by one quote
  ## level, up to `MaximumIndent`.
  result.add "<h2>" & xmltree.escape(story.title) & "</h2>"
  result.add "<p><em>" & $story.points & " points by " & xmltree.escape(story.user) & " " &
    xmltree.escape(story.age) & "</em></p>"
  if comments.len == 0:
    result.add "<p>No comments yet.</p>"
  for comment in comments:
    let depth = min(comment.depth, MaximumIndent)
    result.add "<blockquote>".repeat(depth)
    result.add "<p><strong>" & xmltree.escape(comment.user) & "</strong> · " &
      xmltree.escape(comment.age) & "</p>"
    result.add (
      if comment.html.len > 0: "<p>" & comment.html & "</p>"
      else: "<p><em>[deleted]</em></p>"
    )
    result.add "</blockquote>".repeat(depth)
