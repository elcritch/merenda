## The Hacker News reader's page parsing.
import std/[strutils, unittest]

import ../../apps/hnbrowser/parsing/[articles, comments, frontpage]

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

suite "Hacker News reader":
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
    check "<dl><dd><p><strong>grace</strong>" in html
    check "<blockquote><p>First</p></blockquote><p>A reply</p>" in html
    check "[deleted]" in html

  test "nests each comment's replies in one definition":
    var thread: seq[Comment]
    for (user, depth) in [("a", 0), ("b", 1), ("c", 2), ("d", 1), ("e", 0)]:
      thread.add Comment(user: user, depth: depth, html: "<p>" & user & "</p>")
    let html = Story(title: "Thread").commentsHtml(thread)
    # b and d, both replies to a, share one definition: one unbroken line.
    check html.count("<dl>") == 2
    check "<p>c</p></dd></dl><p><strong>d" in html
    check "<p>d</p></dd></dl><p><strong>e" in html
    check html.count("<dl>") == html.count("</dl>")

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
