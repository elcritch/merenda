## Read the comment thread on a Hacker News item page and lay it out as HTML
## for `HtmlView`.

import std/[htmlparser, sets, strutils, tables, xmltree]

import ./[account, frontpage, htmlnodes]

const
  MaximumIndent = 8 ## Deeper replies stop indenting so text keeps its width.
  CommentRowStart = "<tr class=\"athing comtr\""
  FigureSpace = "\xE2\x80\x87" ## A nonbreaking space as wide as a digit.

type Comment* = object ## One comment, in thread order.
  id*, user*, age*: string
  depth*: int ## 0 for replies to the story, 1 for replies to those, and so on.
  html*: string ## The comment's text as HTML; empty when deleted or flagged.

func commentsUrl*(id: string): string =
  ## The item page that holds the comments on story `id`.
  HnUrl & "item?id=" & id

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

proc firstText(node: XmlNode): XmlNode =
  ## The first text node with content inside `node`.
  for child in node:
    if child.kind == xnText and child.text.strip().len > 0:
      return child
    if child.kind == xnElement:
      result = child.firstText()
      if not result.isNil:
        return

proc stripLeadingSpace(node: XmlNode, marks: set[char]): bool =
  ## Strip `marks` from the start of `node`'s text, across the separate text
  ## nodes `htmlparser` makes for entities such as `&gt;`. True once text
  ## other than `marks` is reached.
  for child in node:
    if child.kind == xnText:
      child.text = child.text.strip(trailing = false, chars = marks)
      if child.text.len > 0:
        return true
    elif child.kind == xnElement and child.stripLeadingSpace(marks):
      return true

proc removeQuoteMark(paragraph: XmlNode): bool =
  ## Strip the leading `>` with which Hacker News readers quote the comment
  ## they reply to. True when `paragraph` was such a quote.
  let text = paragraph.firstText()
  if not text.isNil and text.text.strip(trailing = false).startsWith('>'):
    discard paragraph.stripLeadingSpace(Whitespace + {'>'})
    result = true

proc addParagraph(html: var string, paragraph: XmlNode) =
  if paragraph.len == 0 or paragraph.innerText().strip().len == 0:
    return
  let quoted = paragraph.removeQuoteMark()
  if quoted:
    html.add "<blockquote>"
  html.add $paragraph
  if quoted:
    html.add "</blockquote>"

proc paragraphsHtml(text: XmlNode): string =
  ## The comment's text as paragraphs, with quoted ones in a `blockquote`.
  ## Hacker News leaves its first paragraph bare and opens each later one
  ## with an unclosed `<p>`.
  var paragraph = newElement("p")
  for child in text:
    if child.kind == xnElement and child.tag in ["p", "pre"]:
      result.addParagraph(paragraph)
      paragraph = newElement("p")
      if child.tag == "pre":
        result.add $child
      else:
        for inner in child:
          paragraph.add inner
        result.addParagraph(paragraph)
        paragraph = newElement("p")
    else:
      paragraph.add child
  result.addParagraph(paragraph)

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
    result.html = text.paragraphsHtml()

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

const
  VoteLinkPrefix* = "#hn-vote-"
    ## Starts the in-page links that vote, such as `#hn-vote-up-123`.
  CommentVoteLinkPrefix* = "#hn-comment-vote-"
    ## Marks the spaces reserved for vote buttons in comment headers.

func linkName(direction: VoteDirection): string =
  case direction
  of vdUp: "up"
  of vdDown: "down"
  of vdUnvote: "unvote"

func voteHref*(direction: VoteDirection, id: string): string =
  VoteLinkPrefix & direction.linkName & "-" & id

func parseVoteHref*(
    link: string, prefix = VoteLinkPrefix
): tuple[direction: VoteDirection, id: string] =
  ## Read the direction and item ID from a vote link with the given prefix.
  if not link.startsWith(prefix):
    return
  let rest = link[prefix.len .. ^1]
  for direction in VoteDirection:
    let name = direction.linkName & "-"
    if rest.startsWith(name):
      return (direction, rest[name.len .. ^1])

const VoteSpace = "\xE2\x80\x83\xE2\x80\x83"
  ## Two em spaces after each arrow keep them apart to click. Unlike plain
  ## spaces, they do not collapse into one.

func voteControls(votes: Table[string, VoteLinks], id: string): string =
  ## Arrows and "unvote" for item `id`, for a signed-in reader's page.
  let links = votes.getOrDefault(id)
  if links.up.len > 0:
    result.add "<a href=\"" & vdUp.voteHref(id) & "\">▲</a>" & VoteSpace
  if links.down.len > 0:
    result.add "<a href=\"" & vdDown.voteHref(id) & "\">▼</a>" & VoteSpace
  if links.unvote.len > 0:
    result.add "<a href=\"" & vdUnvote.voteHref(id) & "\">" &
      (if links.undown: "undown" else: "unvote") & "</a> · "

func commentVoteControls(votes: Table[string, VoteLinks], id: string): string =
  ## Figure spaces reserve a single unbroken range for each native button.
  let links = votes.getOrDefault(id)
  for direction in VoteDirection:
    if links.voteUrl(direction).len > 0:
      let width = (if direction == vdUnvote: 8 else: 3)
      result.add "<a href=\"" & CommentVoteLinkPrefix & direction.linkName & "-" & id &
        "\">" & FigureSpace.repeat(width) & "</a> "

const FoldLinkPrefix* = "#hn-fold-"
  ## Starts the in-page links that collapse or expand a comment.

func foldHref*(id: string): string =
  FoldLinkPrefix & id

func parseFoldHref*(link: string): string =
  ## The comment a `foldHref` link folds, or empty when `link` is not one.
  if link.startsWith(FoldLinkPrefix):
    result = link[FoldLinkPrefix.len .. ^1]

const ReplyLinkPrefix* = "#hn-reply-"
  ## Starts the in-page links that reply to a comment.

func replyHref*(id: string): string =
  ReplyLinkPrefix & id

func parseReplyHref*(link: string): string =
  ## The comment a `replyHref` link replies to, or empty when `link` is not one.
  if link.startsWith(ReplyLinkPrefix):
    result = link[ReplyLinkPrefix.len .. ^1]

const
  DraftLinkPrefix* = "#hn-draft-"
    ## Marks the blank lines kept under a comment for the reply being written.
  ReplyBoxLines* = 7 ## Lines kept for the reply box at the reader's text size.

func draftHref*(id: string): string =
  DraftLinkPrefix & id

func replyBoxHtml(id: string, lines: int): string =
  ## Blank lines that keep room under comment `id` for the box that writes a
  ## reply to it. Their link tells the view where to put the box.
  result = "<p><a href=\"" & id.draftHref() & "\">" & FigureSpace
  for line in 1 ..< lines:
    result.add "<br>" & FigureSpace
  result.add "</a></p>"

func replyCount(comments: openArray[Comment], index: int): int =
  ## How many replies, at any depth, follow the comment at `index`.
  for next in index + 1 ..< comments.len:
    if comments[next].depth <= comments[index].depth:
      break
    inc result

proc commentsHtml*(
    story: Story,
    comments: openArray[Comment],
    votes = initTable[string, VoteLinks](),
    collapsed = initHashSet[string](),
    replies = false,
    replyingTo = "",
    replyBoxLines = ReplyBoxLines,
): string =
  ## The thread as HTML: the replies to a comment follow it inside one
  ## definition (`<dd>`), nested up to `MaximumIndent` levels, so a view can
  ## draw one unbroken line beside each comment's replies and show them
  ## apart from the text commenters quote, which is a `blockquote`. `votes`
  ## adds vote links for a signed-in reader. Each comment ends its first
  ## line with a link that folds it; the comments in `collapsed` show only
  ## that line, with the number of replies they hide. `replies` adds a link
  ## to reply to each comment. `replyingTo` keeps `replyBoxLines` blank
  ## lines under that comment's text for the reply being written.
  result.add "<h2>" & xmltree.escape(story.title) & "</h2>"
  result.add "<p>" & votes.voteControls(story.id) & "<em>" & $story.points &
    " points by " & xmltree.escape(story.user) & " " & xmltree.escape(story.age) &
    "</em></p>"
  if comments.len == 0:
    result.add "<p>No comments yet.</p>"
  var
    open = 0 ## Definitions open around the next comment.
    foldedDepth = -1 ## The depth of the collapsed comment being skipped.
  for index, comment in comments:
    if foldedDepth >= 0:
      if comment.depth > foldedDepth:
        continue
      foldedDepth = -1
    let depth = min(comment.depth, MaximumIndent)
    while open > depth:
      result.add "</dd></dl>"
      dec open
    while open < depth:
      result.add "<dl><dd>"
      inc open
    let folded = comment.id in collapsed
    result.add "<p><small>" & votes.commentVoteControls(comment.id) &
      xmltree.escape(comment.user) & " · " & xmltree.escape(comment.age) &
      " · <a href=\"" & comment.id.foldHref() & "\">" &
      (if folded: "[+" & $comments.replyCount(index) & "]" else: "[–]") & "</a>" &
      (if replies: " · <a href=\"" & comment.id.replyHref() & "\">reply</a>"
      else: "") & "</small></p>"
    if folded:
      foldedDepth = comment.depth
    else:
      result.add (
        if comment.html.len > 0: comment.html else: "<p><em>[deleted]</em></p>"
      )
      if replyingTo.len > 0 and comment.id == replyingTo and replyBoxLines > 0:
        result.add replyBoxHtml(comment.id, replyBoxLines)
  result.add "</dd></dl>".repeat(open)
