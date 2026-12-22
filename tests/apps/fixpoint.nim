## Fixpoint's Hacker News page parsing.
import std/[os, sets, strutils, tables, tempfiles, unittest]

import fixpoint/parsing/[account, articles, comments, frontpage, readstories]

when defined(features.merenda.mermaid):
  import merenda/nimkit/text

const FrontPage = """
<html><body><table><tr><td><table>
<tr class="athing submission" id="101">
  <td class="title"><span class="rank">1.</span></td>
  <td class="title"><span class="titleline"><a href="https://example.com/post">A Post</a>
  <span class="sitebit comhead"> (<a href="from?site=example.com"><span class="sitestr">example.com</span></a>)</span></span></td>
</tr>
<tr><td colspan="2"></td><td class="subtext"><span class="subline">
  <span class="score" id="score_101">42 points</span> by <a href="user?id=ada">ada</a>
  <span class="age" title="2026-12-08"><a href="item?id=101">3 hours ago</a></span> |
  <a href="item?id=101">17&nbsp;comments</a>
</span></td></tr>
<tr class="spacer"></tr>
<tr class="athing submission" id="102">
  <td class="title"><span class="rank">2.</span></td>
  <td class="title"><span class="titleline"><a href="item?id=102">Ask HN: A question</a></span></td>
</tr>
<tr><td colspan="2"></td><td class="subtext"><span class="subline">
  <span class="score" id="score_102">7 points</span> <a href="item?id=102">discuss</a>
</span></td></tr>
</table></td></tr></table></body></html>
"""

# Rows as an item page nests them, including the reply links' unclosed `<p>`
# that made `htmlparser` drop every row after the first.
const CommentRow = """
<tr class="athing comtr" id="$1"><td><table border="0"><tr>
<td class="ind" indent="$2"><img src="s.gif" height="1" width="$3"></td>
<td class="default"><div><span class="comhead"><a href="user?id=$4">$4</a>
<span class="age" title="2026-12-08"><a href="item?id=$1">$5</a></span></span></div><br>
<div class="comment">$6<div class="reply"><p><font size="1"><u>
<a href="reply?id=$1">reply</a></u></font></div></div></td></tr></table></td></tr>
"""

suite "Fixpoint reader":
  test "reads front-page stories with their subtext":
    let stories = parseFrontPage(FrontPage)
    require stories.len == 2
    check stories[0].id == "101"
    check stories[0].rank == "1"
    check stories[0].title == "A Post"
    check stories[0].url == "https://example.com/post"
    check stories[0].site == "example.com"
    check stories[0].points == 42
    check stories[0].user == "ada"
    check stories[0].age == "3 hours ago"
    check stories[0].comments == 17
    check stories[1].url == HnUrl & "item?id=102"
    check stories[1].points == 7
    check stories[1].comments == 0

  test "resolves the story page's More link":
    let url = HnUrl & "news?p=2"
    let more = "<a class='morelink' rel='next' href='?p=3&amp;next=124'>More</a>"
    let page = parseStoryPage(FrontPage & more, url)
    check page.stories.len == 2
    check page.nextUrl == HnUrl & "news?p=3&next=124"
    check parseStoryPage(FrontPage, url).nextUrl == ""
    check parseStoryPage(
      "<a class='morelink' href='https://example.com/news?p=3'>More</a>", url
    ).nextUrl == ""

  test "keeps an article's text and drops page chrome":
    let page =
      "<html><body><nav><a href='/'>Home</a></nav><div class='sidebar'><p>Ad</p></div>" &
      "<div class='post'><p>" & "Body text. ".repeat(30) & "</p><p>More.</p>" &
      "<aside>Related</aside></div><footer>Copyright</footer></body></html>"
    let content = articleHtml(page, "text/html", "https://example.test/")
    check "Body text." in content
    check "Home" notin content
    check "Related" notin content
    check "Copyright" notin content
    check "Ad" notin content

  test "preserves and renders Mermaid blocks in articles":
    let page =
      "<html><body><article><p>" & "Article text. ".repeat(45) & """</p>
        <div class="diagram mermaid">
graph LR
  A[Plan &amp; build] --> B[Deploy]
</div>
        <pre class="mermaid">
xychart-beta
  x-axis ["Build", "Deploy"]
  y-axis "Seconds" 0 --> 10
  bar [2, 5]
</pre>
        <p>After the diagrams.</p></article></body></html>"""
    let content = articleHtml(page, "text/html", "https://example.test/")
    check content.count("<pre class=\"language-mermaid\">") == 2
    check "graph LR\n  A[Plan &amp; build] --&gt; B[Deploy]" in content
    check "xychart-beta\n  x-axis" in content
    check "After the diagrams." in content

    when defined(features.merenda.mermaid):
      let viewer = newHtmlView(content)
      require viewer.waitForMarkdownParsing()
      var diagrams = 0
      for run in viewer.textStorage().runs:
        if run.attributes.hasAttachment and
            run.attributes.attachment.identifier.startsWith("markdown-mermaid:"):
          check run.attributes.attachment.contentType == "image/svg+xml"
          inc diagrams
      check diagrams == 2

  test "reads every comment in a thread with its depth":
    let page =
      "<html><body><table class=\"comment-tree\">" &
      CommentRow % [
        "1", "0", "0", "ada", "2 hours ago",
        "<div class=\"commtext c00\">First<p>Second <a href=\"item?id=9\">link</a></div>",
      ] &
      CommentRow % [
        "2", "1", "40", "grace", "1 hour ago",
        "<div class=\"commtext c00\">&gt; First<p>A reply</div>",
      ] & CommentRow % ["3", "0", "0", "", "1 hour ago", "<span>[flagged]</span>"] &
      "</table></body></html>"
    let thread = parseComments(page)
    require thread.len == 3
    check thread[0].user == "ada"
    check thread[0].age == "2 hours ago"
    check thread[0].depth == 0
    check "Second" in thread[0].html
    check "reply" notin thread[0].html
    check thread[1].user == "grace"
    check thread[1].depth == 1
    check thread[2].html.len == 0
    let html = Story(title: "A <Post>").commentsHtml(thread)
    check "A &lt;Post&gt;" in html
    # Replies indent without being set as quotes; only quoted text is.
    check "<dl><dd><p><small>grace · 1 hour ago" in html
    check "<blockquote><p>First</p></blockquote><p>A reply</p>" in html
    check "[deleted]" in html

  test "nests each comment's replies in one definition":
    var thread: seq[Comment]
    for (user, depth) in [("a", 0), ("b", 1), ("c", 2), ("d", 1), ("e", 0)]:
      thread.add Comment(user: user, depth: depth, html: "<p>" & user & "</p>")
    let html = Story(title: "Thread").commentsHtml(thread)
    # b and d, both replies to a, share one definition: one unbroken line.
    check html.count("<dl>") == 2
    check "<p>c</p></dd></dl><p><small>d" in html
    check "<p>d</p></dd></dl><p><small>e" in html
    check html.count("<dl>") == html.count("</dl>")

  test "folds a comment and its replies down to its first line":
    var thread: seq[Comment]
    for (id, depth) in [("a", 0), ("b", 1), ("c", 2), ("d", 1), ("e", 0)]:
      thread.add Comment(id: id, user: id, depth: depth, html: "<p>text " & id & "</p>")
    let
      story = Story(title: "Thread")
      open = story.commentsHtml(thread)
      folded = story.commentsHtml(thread, collapsed = ["b"].toHashSet)
    check "<a href=\"#hn-fold-b\">[–]</a>" in open
    # b keeps its first line and counts the one reply it hides; its sibling
    # d and the next thread go on as before.
    check "<a href=\"#hn-fold-b\">[+1]</a>" in folded
    check "text b" notin folded
    check "text c" notin folded
    check "text d" in folded
    check "text e" in folded
    check folded.count("<dl>") == folded.count("</dl>")
    check parseFoldHref("#hn-fold-b") == "b"
    check parseFoldHref("#hn-vote-up-b").len == 0

  test "keeps short Ask HN posts separate from their comments":
    let page =
      "<div class='toptext'>What are you building?</div>" & "<div class='comment'><p>" &
      "A long comment. ".repeat(50) & "</p></div>"
    let content = articleHtml(page, "text/html", HnUrl & "item?id=102")
    check "What are you building?" in content
    check "A long comment." notin content

  test "shows short pages that have no article as they are":
    let content = articleHtml(
      "<html><body><p>Just a short note.</p></body></html>", "text/html",
      "https://example.test/note",
    )
    check "Just a short note." in content
    check "Could not load" notin content

  test "links to the original page by its site or host":
    check sourceLinkHtml("https://example.com/a?b&c", "example.com") ==
      "<p><a href=\"https://example.com/a?b&amp;c\">Open example.com in the browser</a></p>"
    check "Open news.ycombinator.com in the browser" in
      sourceLinkHtml(HnUrl & "item?id=102", "")

  test "shows non-HTML downloads without parsing them":
    check articleHtml("a < b", "text/plain", "https://example.com/a.txt") ==
      "<pre>a &lt; b</pre>"
    check "<img src=\"https://example.com/a.png\">" in
      articleHtml("", "image/png", "https://example.com/a.png")
    check "Open it in the browser" in
      articleHtml("", "application/pdf", "https://example.com/a.pdf")

suite "Hacker News account":
  test "reads vote links only when the page carries the reader's token":
    let page =
      "<a id='up_1' class='clicky' href='vote?id=1&amp;how=up&amp;auth=t1&amp;goto=news'>" &
      "<div class='votearrow'></div></a>" &
      "<a id='up_2' class='clicky nosee' href='vote?id=2&amp;how=up&amp;auth=t2'></a>" &
      "<a id='down_2' class='clicky nosee' href='vote?id=2&amp;how=down&amp;auth=t2'></a>" &
      "<a id='un_2' class='clicky' href='vote?id=2&amp;how=un&amp;auth=t2'>undown</a>" &
      "<a id='up_3' href='vote?id=3&amp;how=up&amp;goto=news'></a>" &
      "<a id=\"me\" href=\"user?id=ada\">ada</a> (<span id=\"karma\">1234</span>)"
    let votes = parseVoteLinks(page)
    check votes["1"].up == HnUrl & "vote?id=1&how=up&auth=t1&goto=news"
    check votes["1"].unvote.len == 0
    # Hidden arrows mean the reader has voted; the vote can be taken back.
    check votes["2"].up.len == 0
    check votes["2"].down.len == 0
    check votes["2"].unvote == HnUrl & "vote?id=2&how=un&auth=t2"
    check votes["2"].undown
    let restored = votes["2"].afterVote(vdUnvote)
    check restored.up == HnUrl & "vote?id=2&how=up&auth=t2"
    check restored.down == HnUrl & "vote?id=2&how=down&auth=t2"
    check restored.unvote.len == 0
    check not restored.undown
    # Readers who are not signed in see arrows without a token.
    check "3" notin votes
    check page.signedInUser() == "ada"
    check page.signedInKarma() == "1234"
    check "<a id='me'>ada</a>".signedInKarma().len == 0

  test "restores the original vote choices after unvoting":
    let links = VoteLinks(
      up: HnUrl & "vote?id=1&how=up&auth=t", down: HnUrl & "vote?id=1&how=down&auth=t"
    )
    let voted = links.afterVote(vdDown)
    check voted.up.len == 0
    check voted.down.len == 0
    check voted.unvote == HnUrl & "vote?id=1&how=un&auth=t"
    check voted.undown
    check voted.afterVote(vdUnvote) == links

    let upOnly = VoteLinks(up: links.up)
    check upOnly.afterVote(vdUp).afterVote(vdUnvote) == upOnly

  test "keeps the session cookie and the account it names":
    let cookie =
      sessionCookie(["user=ada%20l&abc123; Path=/; Secure; HttpOnly", "other=1"])
    check cookie == "user=ada%20l&abc123"
    check cookie.sessionUser() == "ada l"
    check sessionCookie(["other=1"]).len == 0
    check loginForm("ada", "p&w=1") == "acct=ada&pw=p%26w%3D1&goto=news"
    check "wrong" in loginFailure("<html>Bad login.</html>")

  test "puts a vote link beside the story and reserves vote button space in comments":
    let
      story = Story(id: "1", title: "Post")
      thread = [Comment(id: "2", user: "ada"), Comment(id: "3", user: "grace")]
      votes = {
        "1": VoteLinks(unvote: HnUrl & "vote?id=1&how=un&auth=t"),
        "2": VoteLinks(up: HnUrl & "vote?id=2&how=up&auth=t", down: "d"),
      }.toTable
      html = story.commentsHtml(thread, votes)
    check "<a href=\"#hn-vote-unvote-1\">unvote</a>" in html
    check "<p><small><a href=\"#hn-comment-vote-up-2\">\u2007\u2007\u2007</a> " &
      "<a href=\"#hn-comment-vote-down-2\">\u2007\u2007\u2007</a> ada" in html
    check "<p><small>grace" in html
    check "#hn-reply-" notin html
    let signedIn = story.commentsHtml(thread, votes, replies = true)
    check "<a href=\"#hn-fold-3\">[–]</a> · <a href=\"#hn-reply-3\">reply</a>" in
      signedIn
    check parseReplyHref(replyHref("3")) == "3"
    check parseReplyHref(foldHref("3")).len == 0
    check parseVoteHref("#hn-vote-down-2") == (vdDown, "2")
    check parseVoteHref("#hn-comment-vote-down-2", CommentVoteLinkPrefix) ==
      (vdDown, "2")
    check parseVoteHref("#notes").id.len == 0

  test "posts a reply with the reply page's hidden fields":
    check replyUrl("22", "11") == HnUrl & "reply?id=22&goto=item%3Fid%3D11%2322"
    let page =
      "<form method=\"get\" action=\"//hn.algolia.com/\">" &
      "<input type=\"hidden\" name=\"q\" value=\"search\"></form>" &
      "<form action=\"comment\" method=\"post\">" &
      "<input type=\"hidden\" name=\"parent\" value=\"22\">" &
      "<input type=\"hidden\" name=\"goto\" value=\"item?id=11#22\">" &
      "<input type=\"hidden\" name=\"hmac\" value=\"a1&amp;b2\">" &
      "<textarea name=\"text\"></textarea><input type=\"submit\" value=\"reply\">" &
      "</form><input type=\"hidden\" name=\"after\" value=\"form\">"
    let fields = page.replyFormFields()
    check fields == @[("parent", "22"), ("goto", "item?id=11#22"), ("hmac", "a1&b2")]
    check fields.replyForm("Yes & no\nmaybe") ==
      "parent=22&goto=item%3Fid%3D11%2322&hmac=a1%26b2&text=Yes+%26+no%0Amaybe"
    # A login page in place of the reply page offers no form.
    check "<form action=\"login\" method=\"post\"></form>".replyFormFields().len == 0
    check replyPosted(302, "item?id=11#22")
    check replyPosted(303, HnUrl & "item?id=11")
    check not replyPosted(302, "/login?goto=item?id=11")
    check not replyPosted(302, HnUrl & "login")
    check not replyPosted(302, "")
    check "too fast" in "<html>You're posting too fast.</html>".replyFailure()

  test "keeps blank lines for a reply under the comment answered":
    let
      story = Story(id: "1", title: "Post")
      thread = [
        Comment(id: "2", user: "ada", html: "<p>First</p>"),
        Comment(id: "3", user: "grace", depth: 1, html: "<p>Second</p>"),
      ]
      html = story.commentsHtml(thread, replyingTo = "2", replyBoxLines = 3)
      draft = html.find(draftHref("2"))
    check draftHref("2") notin story.commentsHtml(thread)
    # The lines follow the comment's text, ahead of its replies.
    require draft >= 0
    check html.find("<p>First</p>") < draft
    check draft < html.find("<dl><dd>")
    check html.count("<br>") == 2
    # A folded comment hides its text, so it keeps no lines either.
    check draftHref("2") notin
      story.commentsHtml(thread, collapsed = ["2"].toHashSet, replyingTo = "2")

suite "Hacker News stories read":
  test "remembers stories read across launches, forgetting the oldest":
    let directory = createTempDir("merenda-hn-read-", "")
    defer:
      removeDir(directory)
    let path = directory / "nested" / "read-stories"
    var read = loadReadStories(path)
    check read.len == 0
    check read.incl("101")
    check not read.incl("101")
    read.incl("102")
    read.save(path)
    let loaded = loadReadStories(path)
    check "101" in loaded
    check "102" in loaded
    check "103" notin loaded
    # Lines that are not story ids are ignored.
    check parseReadStories("7\n\nnot-an-id\n8\n").len == 2

    var many: ReadStories
    for id in 1 .. MaximumReadStories + 2:
      many.incl $id
    check many.len == MaximumReadStories
    check "1" notin many
    check "2" notin many
    check "3" in many
