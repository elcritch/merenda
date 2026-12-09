## HTML view behavior shared by the NimKit test runner.
import std/[os, strutils, unicode, unittest]

import figdraw

import merenda/nimkit

const TestImagePath =
  currentSourcePath().parentDir.parentDir.parentDir / "data" / "img1.png"

proc attributesFor(storage: TextStorage, needle: string): TextAttributes =
  let text = storage.stringValue()
  let byteIndex = text.find(needle)
  doAssert byteIndex >= 0, "rendered HTML should contain: " & needle
  storage.attributesAt(text[0 ..< byteIndex].runeLen)

suite "HtmlView":
  test "parses HTML and resolves relative links and images against the base URL":
    let image = newImageResourceFromFile(TestImagePath)
    var requestedUrls: seq[string]
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      requestedUrls.add url
      image
    let view = newHtmlView(
      "<html><head><style>p { color: red }</style>" &
        "<script>var hidden = 1;</script></head><body>" &
        "<h1>Story Title</h1><p>Read <a href=\"/about\">the about page</a>, " &
        "<a href=\"#notes\">the notes</a> or " &
        "<a href=\"https://other.test/x\">elsewhere</a>.</p>" &
        "<img src=\"img/figure.png\" alt=\"Figure\"></body></html>",
      baseUrl = "https://example.test/blog/post.html",
      imageLoader = loader,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownRendering()

    let storage = view.textStorage()
    let text = storage.stringValue()
    check "Story Title" in text
    check "hidden" notin text
    check "color" notin text
    check view.html.startsWith("<html>")
    check view.markdownConfig.syntax == dsHtml
    check storage.attributesFor("the about page").link == "https://example.test/about"
    check storage.attributesFor("the notes").link == "#notes"
    check storage.attributesFor("elsewhere").link == "https://other.test/x"
    check "https://example.test/blog/img/figure.png" in requestedUrls

    view.baseUrl = "https://mirror.test/"
    require view.waitForMarkdownRendering()
    check view.textStorage().attributesFor("the about page").link ==
      "https://mirror.test/about"

    view.html = "<p>Second <em>page</em></p>"
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownRendering()
    check view.textStorage().stringValue().strip() == "Second page"

  test "normalizes and wraps preformatted text, keeping inner indentation and blank lines":
    let
      longLine = "let payload = " & "abcdefghij".repeat(12)
      # Edge blank lines, trailing spaces, tabs and the shared two-space indent go.
      source = "\n    first  \n\n  " & longLine & "\n\tlast\n\n"
      style = initMarkdownStyle()
      view = newHtmlView(
        "<p>A <code><a href='/api'> call </a></code> here.</p><pre>\n<code>" & source &
          "</code></pre><pre>\n  short</pre><p>After the code.</p>",
        baseUrl = "https://example.test/",
        frame = rect(0, 0, 320, 500),
        style = style,
      )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownRendering()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()

    let
      storage = view.textStorage()
      text = storage.stringValue()
      start = text.find(longLine)
    require start >= 0
    let blocks = view.markdownEmbeddedStoragesForTest().code
    require blocks.len == 2
    check blocks[0].stringValue() == "  first\n\n" & longLine & "\n      last"
    check blocks[1].stringValue() == "short"
    check storage.attributesFor("call").link == "https://example.test/api"
    check storage.attributesFor("call").fontName ==
      storage.attributesFor("payload").fontName
    let
      range = initTextRange(text[0 ..< start].runeLen, longLine.runeLen)
      lines = view.textView().selectionRects(range)
      width = view.scrollView().viewportSize().width
    check lines.len > 1
    for line in lines:
      check line.maxX <= width + 0.01'f32
    check view.scrollView().maximumContentOffset().x == 0

    let renders = buildRenders(view)
    require DefaultDrawLevel in renders
    var panels: seq[Rect]
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == style.codeBlockStyle.backgroundColor.rgba:
        panels.add rect(
          node.screenBox.x, node.screenBox.y, node.screenBox.w, node.screenBox.h
        )
    require panels.len == 2
    check abs(panels[0].minX - panels[1].minX) < 0.01'f32
    check abs(panels[0].maxX - panels[1].maxX) < 0.01'f32
    check panels[0].maxY <= panels[1].minY

  test "indents definitions without setting them as quotes, with optional guides":
    const Thread =
      "<p>Top</p><dl><dd><p>Reply</p><blockquote><p>Quoted</p></blockquote></dd></dl>"
    var style = initMarkdownStyle()
    for guides in [false, true]:
      style.definitionGuides = guides
      let view = newHtmlView(Thread, frame = rect(0, 0, 320, 200), style = style)
      require view.waitForMarkdownParsing()
      require view.waitForMarkdownRendering()
      let
        storage = view.textStorage()
        top = storage.attributesFor("Top")
        reply = storage.attributesFor("Reply")
      check reply.paragraphStyle.headIndent > top.paragraphStyle.headIndent
      check reply.foregroundColor == top.foregroundColor
      check storage.attributesFor("Quoted").foregroundColor != reply.foregroundColor
      # The blockquote always has a bar; the definition has one only with guides.
      check view.markdownQuoteBarsForTest().len == (if guides: 2 else: 1)

  test "dims each nested definition guide":
    var style = initMarkdownStyle()
    style.definitionGuides = true
    let view = newHtmlView(
      "<p>a</p><dl><dd><p>b</p><dl><dd><p>c</p></dd></dl><p>d</p></dd></dl>",
      frame = rect(0, 0, 320, 200),
      style = style,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownRendering()
    let bars = view.markdownQuoteBarsForTest()
    require bars.len == 2
    var outer, inner = bars[0]
    if bars[1].range.length > outer.range.length:
      outer = bars[1]
    else:
      inner = bars[1]
    # The outer guide runs past the nested one, through "d".
    check outer.range.length > inner.range.length
    check outer.opacity == 1.0'f32
    check inner.opacity < outer.opacity

  test "sets bold text in a bold face of the system fonts":
    # The macOS system fonts keep every weight in one variable font file.
    # Without the monospaced font's bold face, bold table cells fall back to
    # the proportional font and the table's columns stop lining up.
    when defined(macosx):
      let style = initMarkdownStyle()
      check style.strongFontFace.file.path.len > 0
      check style.strongCodeFontFace.file.path.len > 0

  test "raises footnote numbers with superscript characters":
    let view = newHtmlView(
      "<p>Specs<sup><a href=\"#fn-2\">2</a></sup>, H<sub>2</sub>O and " &
        "1<sup>st</sup>.</p>",
      baseUrl = "https://example.test/",
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownRendering()
    let storage = view.textStorage()
    check storage.stringValue().strip() == "Specs², H₂O and 1st."
    check storage.attributesFor("²").link == "#fn-2"
    # Letters have no script characters everywhere, so they shrink instead.
    check storage.attributesFor("st").fontSize < storage.attributesFor("1").fontSize
