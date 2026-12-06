import std/[options, strutils, unittest]

import merenda/nimkit/text/doctrees/[htmlparsing, htmltokenizer]

proc tokens(html: string): seq[string] =
  var tokenizer = initHtmlTokenizer(html)
  while tokenizer.next():
    case tokenizer.kind
    of htkText:
      result.add "text:" & tokenizer.text
    of htkComment:
      result.add "comment:" & tokenizer.text
    of htkEndTag:
      result.add "/" & tokenizer.name
    of htkStartTag:
      var token = tokenizer.name
      for index in 0 ..< tokenizer.attrCount:
        token.add " " & tokenizer.attrName(index) & "=" & tokenizer.attrValue(index)
      if tokenizer.selfClosing:
        token.add " /"
      result.add token

proc outline(html: string): string =
  parseHtmlTree(html).outline

suite "HTML tokenizer":
  test "tags, attributes and character references":
    check tokens(
      """<A HREF="x?a=1&amp;b=2" title='it&#39;s' data-x=plain hidden href=dup>""" &
        """a &lt; b &copy; &#x1F600; &bogus; AT&T<br/></a>"""
    ) ==
      @[
        "a href=x?a=1&b=2 title=it's data-x=plain hidden=",
        "text:a < b © 😀 &bogus; AT&T", "br /", "/a",
      ]

  test "comments, declarations and a lone angle bracket":
    check tokens("<!DOCTYPE html><!-- note --><p>1 < 2</p>") ==
      @["comment:DOCTYPE html", "comment: note ", "p", "text:1 < 2", "/p"]

  test "raw text ends only at its own end tag":
    check tokens("<script>if (a<b) x = '</p>'</script ><textarea>&lt;b&gt;</textarea>") ==
      @[
        "script", "text:if (a<b) x = '</p>'", "/script", "textarea", "text:<b>",
        "/textarea",
      ]

  test "line endings are normalized":
    check tokens("a\r\nb\rc") == @["text:a\nb\nc"]

suite "HTML documents":
  test "paragraphs and list items close implicitly; nested lists stay open":
    check outline("<p>one<p>two<ul><li>a<ul><li>b</ul><li>c</ul>") ==
      """(paragraph "one") (paragraph "two") (list (listitem "a" (list (listitem "b"))) (listitem "c"))"""

  test "table rows and cells close implicitly":
    check outline(
      "<table><thead><tr><th align=right>H<th>I<tbody><tr><td>1<td>2<tr><td>3</table>"
    ) ==
      "(table (tablehead (row (cell \"H\") (cell \"I\"))) " &
      "(tablebody (row (cell \"1\") (cell \"2\")) (row (cell \"3\"))))"
    let tree = parseHtmlTree("<table><tr><th style='text-align: center'>H</table>")
    check tree[0][2].alignment == daCenter
    check dfHeaderCell in tree[0][2].flags

  test "definition terms and descriptions close each other":
    check outline("<dl><dt>term<dd>desc<dt>next</dl>") ==
      """(definitionlist (term "term") (definition "desc") (term "next"))"""

  test "misnested and unmatched end tags":
    check outline("<p><b>bold <i>both</b> plain</i></p></div>") ==
      """(paragraph (strong "bold " (emphasis "both")) " plain")"""

  test "dropped elements, unknown elements and transparent wrappers":
    check outline(
      "<html><head><title>T</title><style>p{}</style></head><body>" &
        "<p>a<script>x()</script><abbr title=t>b</abbr><select><option>o</select></p>" &
        "</body></html>"
    ) == """(paragraph "a" (unknown tag="abbr" title="t" "b"))"""

  test "whitespace collapses outside preformatted text":
    check outline("<p>  a \n <em>b</em>  c  </p>\n<pre>\n  x\n  y</pre>") ==
      """(paragraph "a " (emphasis "b") " c") (codeblock "  x\n  y")"""

  test "code inside pre gives the block its language":
    let tree = parseHtmlTree("""<pre><code class="language-nim">echo 1</code></pre>""")
    check tree.outline == """(codeblock data-language="nim" "echo 1")"""

  test "ids and legacy anchors become anchors":
    let tree = parseHtmlTree("""<h2 id="top">T</h2><p><a name="old">x</a></p>""")
    check tree.anchor("top") == some(DocPos(chunk: 0, node: 0))
    check tree.anchor("old") == some(DocPos(chunk: 0, node: 3))

  test "a page wrapped in containers still splits into chunks":
    var html = "<div class=page><ol start=7>"
    for index in 0 ..< 3:
      html.add "<li><p>item " & $index & "</p>"
    html.add "</ol></div>"
    let tree = parseHtmlTree(html, blockBudget = 2)
    check tree.outline ==
      """(division class="page" (list#7 (listitem (paragraph "item 0")) (listitem (paragraph "item 1"))))""" &
      """ | (+division class="page" (+list#9 (listitem (paragraph "item 2"))))"""
    check tree[1].data.restartable
    check tree.sourceOffset(1) == html.find("<li><p>item 2")
