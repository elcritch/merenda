## HTML view behavior shared by the NimKit test runner.
import std/[hashes, monotimes, os, strutils, times, unicode, unittest]

import figdraw
import sigils/[core, threads]

import merenda/foundation/mainthreadwork
import merenda/nimkit

const TestImagePath =
  currentSourcePath().parentDir.parentDir.parentDir / "data" / "img1.png"

type HtmlLayoutObserver = ref object of Agent
  viewportCount, documentCount: int

proc viewportLaidOut(observer: HtmlLayoutObserver) {.slot.} =
  inc observer.viewportCount

proc documentLaidOut(observer: HtmlLayoutObserver) {.slot.} =
  inc observer.documentCount

proc attributesFor(storage: TextStorage, needle: string): TextAttributes =
  let text = storage.stringValue()
  let byteIndex = text.find(needle)
  doAssert byteIndex >= 0, "rendered HTML should contain: " & needle
  storage.attributesAt(text[0 ..< byteIndex].runeLen)

suite "HtmlView":
  test "small print in a multiline cell keeps the next column aligned":
    # Isolate size changes from the system's choice of italic fallback font.
    var style = initMarkdownStyle()
    style.codeFontName = "JetBrainsMonoNerdFontMono-Regular.ttf.zip"
    style.emphasisCodeFontName = style.codeFontName
    let view = newHtmlView(
      "<table><tr><th>Benchmark<br><small><em>Professional work</em></small></th>" &
        "<td><strong>71.7%</strong><br><em>$15.94</em></td></tr></table>",
      frame = rect(0, 0, 640, 240),
      style = style,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let
      storage = view.textStorage()
      text = storage.stringValue()
      label = storage.attributesFor("Professional work")
    check label.foregroundColor != storage.attributesFor("Benchmark").foregroundColor
    var dividers: seq[float32]
    for index, rune in text.toRunes():
      if rune == "│".runeAt(0):
        let rects = view.textView().selectionRects(initTextRange(index, 1))
        require rects.len == 1
        dividers.add rects[0].minX
    require dividers.len == 2
    check abs(dividers[0] - dividers[1]) < 0.5'f32

  test "HTML tables paint every other body row under a dark theme":
    var style = initMarkdownStyle()
    style.backgroundColor = color(0.1, 0.1, 0.12, 1)
    style.ruleColor = color(0.7, 0.8, 0.9, 1)
    let view = newHtmlView(
      "<table><thead><tr><th>Title</th></tr></thead><tbody>" &
        "<tr><td>First</td></tr><tr><td>Second</td></tr>" &
        "<tr><td>Third</td></tr><tr><td>Fourth</td></tr></tbody></table>",
      frame = rect(0, 0, 360, 240),
      style = style,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let
      storage = view.textStorage()
      stripe = storage.attributesFor("Second").lineBackgroundColor
    require stripe.a > 0
    check storage.attributesFor("Title").lineBackgroundColor.a == 0
    check storage.attributesFor("First").lineBackgroundColor.a == 0
    check storage.attributesFor("Third").lineBackgroundColor.a == 0
    check storage.attributesFor("Fourth").lineBackgroundColor == stripe
    let renders = view.buildRenders()
    require DefaultDrawLevel in renders
    var stripeCount = 0
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == stripe.rgba:
        inc stripeCount
    check stripeCount == 2

  test "short documents lay out on a worker and publish both readiness signals":
    let
      view = newHtmlView(frame = rect(0, 0, 480, 300))
      observer = HtmlLayoutObserver()
    view.connect(markdownDidLayoutFirstViewport, observer, viewportLaidOut)
    view.connect(markdownDidLayoutDocument, observer, documentLaidOut)
    view.html = "<p><a href='https://example.test/'>A short article.</a></p>"
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while view.textStorage().len == 0 and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      if view.textStorage().len == 0:
        sleep(1)
    require view.textStorage().len > 0
    require view.isMarkdownLayoutPending()
    check not view.textView().clickTextAtPoint(initPoint(0, 0))
    require view.waitForMarkdownLayout(60_000)
    let manager = view.textView().layoutManager()
    check manager.snapshotBuildThreadId() != getThreadId()
    check manager.layoutSnapshot().textHash == hash(view.textStorage().stringValue())
    check observer.viewportCount == 1
    check observer.documentCount == 1

  test "the first viewport is selectable while the full document lays out":
    let
      view = newHtmlView(frame = rect(0, 0, 460, 180))
      observer = HtmlLayoutObserver()
      selection = initTextRange(0, 5)
    view.connect(markdownDidLayoutFirstViewport, observer, viewportLaidOut)
    view.connect(markdownDidLayoutDocument, observer, documentLaidOut)
    view.html = repeat("<p>First line of text.</p>", 200) & "<p>End of article.</p>"
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while observer.viewportCount == 0 and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      view.layoutSubtreeIfNeeded()
      if observer.viewportCount == 0:
        sleep(1)

    require observer.viewportCount == 1
    check observer.documentCount == 0
    check view.isMarkdownLayoutPending()
    let
      storage = view.textStorage()
      manager = view.textView().layoutManager()
      prefix = manager.layoutSnapshot()
    check prefix.contentSize.height >= view.scrollView().viewportSize().height
    check prefix.textHash != hash(storage.stringValue())
    require "End of article." in storage.stringValue()
    view.textView().selectedRange = selection
    check view.textView().selectionRects(selection).len > 0
    view.scrollView().scrollTo(initPoint(0, 32))
    require view.scrollView().contentOffset().y > 0

    require view.waitForMarkdownLayout(60_000)
    check observer.viewportCount == 1
    check observer.documentCount == 1
    check manager.layoutSnapshot().textHash == hash(storage.stringValue())
    check view.textStorage() == storage
    check view.textView().selectedRange() == selection
    check view.scrollView().contentOffset().y == 32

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

  test "lays out a loaded inactive tab at the pane width before selection":
    let
      tabs = newTabView(frame = rect(0, 0, 860, 760))
      article = newHtmlView("<p>Article</p>")
      comments = newHtmlView("<p>Loading comments…</p>")
    discard tabs.add(newTabViewItem("Article", article))
    discard tabs.add(newTabViewItem("Comments", comments))
    tabs.layoutSubtreeIfNeeded()
    require comments.superview().isNil

    comments.html = "<p>" & repeat("A comment with words to wrap. ", 220) & "</p>"
    require comments.waitForMarkdownParsing()
    require comments.waitForMarkdownRendering()
    require comments.waitForMarkdownLayout()
    let before = comments.textView().layoutManager().layoutSnapshot()
    check before.containerRect.size.width > 700

    require tabs.trySelect(1)
    discard buildRenders(tabs)
    require comments.waitForMarkdownLayout()
    let after = comments.textView().layoutManager().layoutSnapshot()
    check before.containerRect == after.containerRect
    check before.lineFragments.len == after.lineFragments.len

  test "replaces visible text and its layout together when folding a long thread":
    let
      tail = "<p>" & repeat("The next comment continues. ", 220) & "</p>"
      view = newHtmlView(
        "<p>Parent</p><dl><dd><p>Reply to hide</p></dd></dl>" & tail,
        frame = rect(0, 0, 800, 700),
      )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let manager = view.textView().layoutManager()
    check "Reply to hide" in view.textStorage().stringValue()

    require view.resumeMarkdown(
      "<p>Parent [+1]</p>" & tail,
      view.captureMarkdownViewState(),
      synchronousLayout = true,
    )
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while "Parent [+1]" notin view.textStorage().stringValue() and
        getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      discard drainMainThreadWork()
      sleep(1)
    let folded = view.textStorage().stringValue()
    require "Parent [+1]" in folded
    check "Reply to hide" notin folded
    check manager.layoutSnapshot().textHash == hash(folded)
    check manager.usesBackgroundLayout()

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

  test "renders small print with quiet text and usable links":
    let
      style = initMarkdownStyle()
      view = newHtmlView(
        "<p><small>By Alice <a href=\"#notes\">notes</a></small> " &
          "<a href=\"#body\">body link</a> and normal text.</p>",
        style = style,
      )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownRendering()
    let
      storage = view.textStorage()
      byline = storage.attributesFor("By Alice")
      notes = storage.attributesFor("notes")
      body = storage.attributesFor("normal text")
      bodyLink = storage.attributesFor("body link")
    check byline.fontSize < body.fontSize
    check byline.fontFace == body.fontFace
    check byline.foregroundColor != body.foregroundColor
    check notes.fontSize == byline.fontSize
    check notes.foregroundColor == byline.foregroundColor
    check notes.link == "#notes"
    check notes.underlineStyle == tldsSingle
    check body.fontSize == style.bodyFontSize
    check bodyLink.foregroundColor == style.linkColor
