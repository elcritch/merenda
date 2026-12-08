## The Hacker News reader's page parsing.
import std/[htmlparser, strutils, unittest, xmltree]

import ../../apps/hnbrowser/parsing/[articles, frontpage]

const FrontPage = """
<html><body><table><tr><td><table>
<tr class="athing submission" id="101">
  <td class="title"><span class="rank">1.</span></td>
  <td class="title"><span class="titleline"><a href="https://example.com/post">A Post</a>
  <span class="sitebit comhead"> (<a href="from?site=example.com"><span class="sitestr">example.com</span></a>)</span></span></td>
</tr>
<tr><td colspan="2"></td><td class="subtext"><span class="subline">
  <span class="score" id="score_101">42 points</span> by <a href="user?id=ada" class="hnuser">ada</a>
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
    let content = $parseHtml(page).findMainContent()
    check "Body text." in content
    check "Home" notin content
    check "Related" notin content
    check "Copyright" notin content
    check "Ad" notin content

  test "shows non-HTML downloads without parsing them":
    check articleHtml("a < b", "text/plain", "https://example.com/a.txt") ==
      "<pre>a &lt; b</pre>"
    check "<img src=\"https://example.com/a.png\">" in
      articleHtml("", "image/png", "https://example.com/a.png")
    check "Open it in the browser" in
      articleHtml("", "application/pdf", "https://example.com/a.pdf")
