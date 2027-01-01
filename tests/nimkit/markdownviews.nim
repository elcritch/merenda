## Markdown view behavior shared by the NimKit test runner.
import
  std/
    [algorithm, monotimes, os, strformat, strutils, tempfiles, times, unicode, unittest]

import figdraw
import sigils/threads
from thetos/box import `[]`, unsafeGet

import pkg/pixie

import merenda/nimkit
from merenda/nimkit/drawing/renderscenes import viewCaptureGeneration
import merenda/foundation/mainthreadwork
import merenda/nimkit/text/doctrees/[htmlparsing, markdowntrees]
import ../fixtures/nimbindings

type
  MarkdownParseCompletionSpy = ref object of Agent
    completions: int

  MarkdownOwnerRetentionSpy = ref object of Agent
    notifications: int

  MarkdownSelectionSwitchSpy = ref object of Agent
    view: MarkdownView
    switched: bool

  MarkdownNestedResumeSpy = ref object of Agent
    view: MarkdownView
    owner: MarkdownDocumentOwner
    state: MarkdownViewState
    armed, resumed: bool

  MarkdownLinkSpy = ref object of DynamicAgent
    links: seq[string]

protocol MarkdownLinkSpyMethods of TextViewDelegateProtocol:
  method tvClickedLink(
      spy: MarkdownLinkSpy, textView: TextView, link: string, range: TextRange
  ): bool =
    spy.links.add link
    true

proc rememberOwnerRetention(spy: MarkdownOwnerRetentionSpy) {.slot.} =
  inc spy.notifications

proc switchMarkdownOnSelection(
    spy: MarkdownSelectionSwitchSpy, ranges: seq[TextRange]
) {.slot.} =
  if not spy.switched and ranges.len > 0 and ranges[0] == initTextRange(1, 3):
    spy.switched = true
    spy.view.markdown = "# Replacement\n\nNew document"

proc resumeDuringCostChange(spy: MarkdownNestedResumeSpy) {.slot.} =
  if spy.armed:
    spy.armed = false
    spy.resumed = spy.view.resumeMarkdown(spy.owner, spy.state)

proc rememberMarkdownParseCompletion(
    spy: MarkdownParseCompletionSpy, workerThreadId: int
) {.slot.} =
  discard workerThreadId
  inc spy.completions

const
  RepositoryRoot = currentSourcePath().parentDir.parentDir.parentDir
  RepositoryReadme = RepositoryRoot / "README.md"
  TestImagePath = RepositoryRoot / "data" / "img1.png"
  ReadmeAsyncTimeoutMilliseconds = 60_000

proc runeIndexOf(text, needle: string): int =
  let
    total = text.runeLen
    length = needle.runeLen
  if length == 0:
    return 0
  if length > total:
    return -1
  for index in 0 .. total - length:
    if text.runeSubStr(index, length) == needle:
      return index
  -1

proc attributesFor(storage: TextStorage, needle: string): TextAttributes =
  let index = storage.stringValue().runeIndexOf(needle)
  doAssert index >= 0, "rendered Markdown should contain: " & needle
  storage.attributesAt(index)

proc tableScrollViews(view: MarkdownView): seq[ScrollView] =
  for subview in view.textView().subviews():
    if subview of ScrollView:
      let
        scrollView = ScrollView(subview)
        documentView = scrollView.documentView()
      if documentView of TextView and
          documentView.accessibilityLabel() == "Markdown table":
        result.add scrollView

proc codeBlockScrollViews(view: MarkdownView, includeHidden = false): seq[ScrollView] =
  for subview in view.textView().subviews():
    if subview of ScrollView:
      let
        scrollView = ScrollView(subview)
        documentView = scrollView.documentView()
      if documentView of TextView and
          documentView.accessibilityLabel() == "Markdown code block" and
          (includeHidden or not scrollView.hidden):
        result.add scrollView

proc textRangeRect(textView: TextView, range: TextRange): Rect =
  for selectionRect in textView.selectionRects(range):
    if result.isEmpty:
      result = selectionRect
    else:
      result = result.union(selectionRect)

proc markdownHeadingDisclosure(view: MarkdownView, title: string): Button =
  for subview in view.textView().subviews():
    if subview of Button:
      let button = Button(subview)
      if button.accessibilityRole() == arDisclosureButton and
          button.accessibilityLabel() == title:
        return button

proc translatedRenderRect(list: RenderList, index: int): Rect =
  let node = list.nodes[index]
  var
    x = node.screenBox.x
    y = node.screenBox.y
    parent = node.parent
  while parent != (-1).FigIdx:
    let ancestor = list.nodes[parent.int]
    if ancestor.kind == nkTransform:
      x += ancestor.transform.translation.x
      y += ancestor.transform.translation.y
    parent = ancestor.parent
  rect(x, y, node.screenBox.w, node.screenBox.h)

proc rendersDisclosureArrow(root, disclosure: View, expanded: bool): bool =
  let renders = root.buildRenders()
  if DefaultDrawLevel notin renders:
    return
  let
    list = renders[DefaultDrawLevel]
    disclosureRect = disclosure.rectToView(disclosure.bounds(), root)
  var bars: set[1 .. 3]
  for index, node in list.nodes:
    if node.kind != nkRectangle:
      continue
    let renderedRect = list.translatedRenderRect(index)
    if not disclosureRect.contains(
      initPoint(
        renderedRect.origin.x + renderedRect.size.width * 0.5'f32,
        renderedRect.origin.y + renderedRect.size.height * 0.5'f32,
      )
    ):
      continue
    let
      length = if expanded: renderedRect.size.width else: renderedRect.size.height
      thickness = if expanded: renderedRect.size.height else: renderedRect.size.width
    if abs(thickness - 1.0'f32) < 0.01'f32:
      if abs(length - 7.0'f32) < 0.01'f32:
        bars.incl 1
      elif abs(length - 5.0'f32) < 0.01'f32:
        bars.incl 2
      elif abs(length - 3.0'f32) < 0.01'f32:
        bars.incl 3
  bars == {1, 2, 3}

proc unavailableMarkdownImage(url: string): ImageResource =
  discard url

suite "nimkit markdown views":
  test "ATX and setext headings use every configured heading level":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
# ATX one
## ATX two
### ATX three
#### ATX four
##### ATX five
###### ATX six

Setext one
==========

Setext two
----------
"""
      )
      rendered = storage.stringValue()

    for level in 1 .. 6:
      let attributes = storage.attributesFor(
        "ATX " & ["one", "two", "three", "four", "five", "six"][level - 1]
      )
      check attributes.fontSize == style.headingFontSizes[level - 1]
      check attributes.foregroundColor == style.headingColor
    check storage.attributesFor("Setext one").fontSize == style.headingFontSizes[0]
    check storage.attributesFor("Setext two").fontSize == style.headingFontSizes[1]
    check rendered.contains("ATX one\n\nATX two")

  test "static headings cannot hide later messages even with saved folds":
    var style = initMarkdownStyle()
    style.staticHeadings = true
    let view = newMarkdownView(frame = rect(0, 0, 480, 320), style = style)
    view.updateMarkdown(
      "## Results\n\nFirst reply\n\nNext message",
      headingIdentifiers = ["result"],
      initiallyCollapsedHeadings = ["result"],
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard view.buildRenders()
    check view.markdownHeadingDisclosure("Results").isNil
    check view.textStorage().attributesFor("Results").fontSize ==
      style.headingFontSizes[1]
    check "Next message" in view.textStorage().stringValue()

  test "heading disclosures collapse their Markdown section hierarchy":
    let view = newMarkdownView(
      """
# Parent

parent body

## Child

child body

# Sibling

sibling body
""",
      frame = rect(0, 0, 480, 320),
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard view.buildRenders()
    let
      parent = view.markdownHeadingDisclosure("Parent")
      child = view.markdownHeadingDisclosure("Child")
      sibling = view.markdownHeadingDisclosure("Sibling")
      parentRange = initTextRange(
        view.textStorage().stringValue().runeIndexOf("Parent"), "Parent".runeLen
      )
      parentTextRect = view.textView().textRangeRect(parentRange)
    require not parent.isNil
    require not child.isNil
    require not sibling.isNil
    check parent.accessibilityValue() == "expanded"
    check parent.accessibilitySupportsAction(AccessibilityActionCollapse)
    check parent.frame().maxX <= parentTextRect.minX
    check view.rendersDisclosureArrow(parent, expanded = true)

    check parent.accessibilityPerformAction(AccessibilityActionCollapse)
    require view.waitForMarkdownRendering()
    require view.waitForMarkdownLayout()
    let collapsed = view.textStorage().stringValue()
    check "parent body" notin collapsed
    check "Child" notin collapsed
    check "child body" notin collapsed
    check "Sibling" in collapsed
    check "sibling body" in collapsed
    check view.markdownHeadingDisclosure("Parent") == parent
    check parent.accessibilityValue() == "collapsed"
    check view.rendersDisclosureArrow(parent, expanded = false)

    check parent.accessibilityPerformAction(AccessibilityActionExpand)
    require view.waitForMarkdownRendering()
    let restoredChild = view.markdownHeadingDisclosure("Child")
    require not restoredChild.isNil
    var headingOrder: seq[string]
    for subview in view.textView().subviews():
      if subview of Button and subview.accessibilityRole() == arDisclosureButton:
        headingOrder.add subview.accessibilityLabel()
    check headingOrder == @["Parent", "Child", "Sibling"]
    check restoredChild.accessibilityPerformAction(AccessibilityActionCollapse)
    require view.waitForMarkdownRendering()
    check "parent body" in view.textStorage().stringValue()
    check "child body" notin view.textStorage().stringValue()
    check "sibling body" in view.textStorage().stringValue()

    var style = view.markdownStyle
    style.headingColor = color(0.7, 0.2, 0.3, 1.0)
    view.markdownStyle = style
    require view.waitForMarkdownRendering()
    check "child body" notin view.textStorage().stringValue()

    view.markdown = "# Replacement\n\nreplacement body"
    check not parent.accessibilityPerformAction(AccessibilityActionCollapse)
    require view.waitForMarkdownParsing()
    let replacement = view.markdownHeadingDisclosure("Replacement")
    require not replacement.isNil
    check replacement.accessibilityValue() == "expanded"
    check "replacement body" in view.textStorage().stringValue()

  test "heading text can toggle sections without intercepting body links":
    func glyphCenter(glyph: Rect): Point =
      initPoint(
        glyph.origin.x + glyph.size.width * 0.5'f32,
        glyph.origin.y + glyph.size.height * 0.5'f32,
      )

    let view = newMarkdownView(
      "# A long heading that wraps across several lines in the narrow viewport\n\n" &
        "[Body link](https://example.com)\n\nsection body",
      frame = rect(0, 0, 220, 480),
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let
      textView = view.textView()
      title = "A long heading that wraps across several lines in the narrow viewport"
      button = view.markdownHeadingDisclosure(title)
      lastCharacter = title.runeLen - 1
      lastGlyph = textView.characterRect(lastCharacter)
      point = lastGlyph.glyphCenter()
    require not button.isNil
    check lastGlyph.origin.y > textView.characterRect(0).origin.y
    check not view.headingsToggleOnClick
    check textView.hitTest(point) == textView
    view.headingsToggleOnClick = true
    require view.waitForMarkdownLayout()
    check textView.hitTest(point) == button
    require textView.clickAt(point)
    require view.waitForMarkdownRendering()
    require view.waitForMarkdownLayout()
    check button.accessibilityValue() == "collapsed"
    check "section body" notin view.textStorage().stringValue()
    # The vertical scroller can disappear and rewrap the heading after collapse.
    let collapsedPoint = textView.characterRect(lastCharacter).glyphCenter()
    require textView.hitTest(collapsedPoint) == button
    require textView.clickAt(collapsedPoint)
    require view.waitForMarkdownRendering()
    require view.waitForMarkdownLayout()
    check button.accessibilityValue() == "expanded"
    let expandedText = view.textStorage().stringValue()
    check "section body" in expandedText
    let linkIndex = expandedText.runeIndexOf("Body link")
    require linkIndex >= 0
    check textView.hitTest(textView.characterRect(linkIndex).glyphCenter()) == textView
    view.headingsToggleOnClick = false
    require view.waitForMarkdownLayout()
    check textView.hitTest(textView.characterRect(lastCharacter).glyphCenter()) ==
      textView

  test "stable heading identities preserve nested folds across refreshed content":
    let view = newMarkdownView(frame = rect(0, 0, 480, 320))
    view.updateMarkdown(
      "# Parent\n\nparent body\n\n## Child\n\nchild body\n\n# Sibling\n\nsibling body",
      ["parent", "child", "sibling"],
    )
    require view.waitForMarkdownParsing()
    let
      parent = view.markdownHeadingDisclosure("Parent")
      child = view.markdownHeadingDisclosure("Child")
    require not parent.isNil
    require not child.isNil
    require child.accessibilityPerformAction(AccessibilityActionCollapse)
    require view.waitForMarkdownRendering()
    require parent.accessibilityPerformAction(AccessibilityActionCollapse)
    require view.waitForMarkdownRendering()

    view.updateMarkdown(
      "# Obsolete\n\nobsolete body", ["obsolete"], preserveHeadingState = true
    )
    view.updateMarkdown(
      "# Renamed sibling\n\nupdated sibling body\n\n# Renamed parent\n\n" &
        "updated parent body\n\n## New child\n\nnew child body\n\n" &
        "## Renamed child\n\nupdated child body",
      ["sibling", "parent", "new-child", "child"],
      preserveHeadingState = true,
    )
    check not parent.accessibilityPerformAction(AccessibilityActionExpand)
    require view.waitForMarkdownParsing()
    let
      refreshedParent = view.markdownHeadingDisclosure("Renamed parent")
      sibling = view.markdownHeadingDisclosure("Renamed sibling")
    require not refreshedParent.isNil
    require not sibling.isNil
    check refreshedParent.accessibilityValue() == "collapsed"
    check sibling.accessibilityValue() == "expanded"
    check "updated sibling body" in view.textStorage().stringValue()
    check "updated parent body" notin view.textStorage().stringValue()
    check "Renamed child" notin view.textStorage().stringValue()
    require refreshedParent.accessibilityPerformAction(AccessibilityActionExpand)
    require view.waitForMarkdownRendering()
    let refreshedChild = view.markdownHeadingDisclosure("Renamed child")
    require not refreshedChild.isNil
    check refreshedChild.accessibilityValue() == "collapsed"
    check "updated parent body" in view.textStorage().stringValue()
    check "new child body" in view.textStorage().stringValue()
    check "updated child body" notin view.textStorage().stringValue()

    view.updateMarkdown(
      "# Renamed parent\n\nparent refreshed again\n\n## Renamed child\n\nchild refreshed again",
      ["parent", "child"],
      preserveHeadingState = true,
    )
    require view.waitForMarkdownParsing()
    check view.markdownHeadingDisclosure("Renamed parent").accessibilityValue() ==
      "expanded"
    check view.markdownHeadingDisclosure("Renamed child").accessibilityValue() ==
      "collapsed"
    check "parent refreshed again" in view.textStorage().stringValue()
    check "child refreshed again" notin view.textStorage().stringValue()

  test "initial heading folds apply only to unseen identities and reset with a document":
    let view = newMarkdownView(frame = rect(0, 0, 480, 320))
    view.updateMarkdown(
      "# Group\n\n## First\n\nfirst body\n\n## Second\n\nsecond body",
      ["group", "first", "second"],
      initiallyCollapsedHeadings = ["first", "second"],
    )
    require view.waitForMarkdownParsing()
    check view.markdownHeadingDisclosure("Group").accessibilityValue() == "expanded"
    check view.markdownHeadingDisclosure("First").accessibilityValue() == "collapsed"
    check "first body" notin view.textStorage().stringValue()
    require view.markdownHeadingDisclosure("First").accessibilityPerformAction(
      AccessibilityActionExpand
    )
    require view.waitForMarkdownRendering()
    view.updateMarkdown(
      "# Group\n\n## Second\n\nsecond body",
      ["group", "second"],
      preserveHeadingState = true,
      initiallyCollapsedHeadings = ["second"],
    )
    require view.waitForMarkdownParsing()
    view.updateMarkdown(
      "# Group\n\n## Renamed first\n\nfirst body\n\n## Second\n\nsecond body\n\n" &
        "## New item\n\nnew body",
      ["group", "first", "second", "new"],
      preserveHeadingState = true,
      initiallyCollapsedHeadings = ["first", "second", "new"],
    )
    require view.waitForMarkdownParsing()
    check view.markdownHeadingDisclosure("Renamed first").accessibilityValue() ==
      "expanded"
    check view.markdownHeadingDisclosure("Second").accessibilityValue() == "collapsed"
    check view.markdownHeadingDisclosure("New item").accessibilityValue() == "collapsed"
    check "first body" in view.textStorage().stringValue()
    check "new body" notin view.textStorage().stringValue()
    view.updateMarkdown(
      "# Other group\n\n## First\n\nfresh body",
      ["group", "first"],
      initiallyCollapsedHeadings = ["first"],
    )
    require view.waitForMarkdownParsing()
    check view.markdownHeadingDisclosure("Other group").accessibilityValue() ==
      "expanded"
    check view.markdownHeadingDisclosure("First").accessibilityValue() == "collapsed"
    check "fresh body" notin view.textStorage().stringValue()

  test "paragraphs, soft breaks, hard breaks, escapes, and entities render as text":
    let
      source =
        "first line\nsoft continuation" & "  \n" &
        "hard continuation\\\nbackslash continuation\n\n" &
        "Escaped \\*stars\\* &amp; &copy; &#169;."
      storage = markdownTextStorage(source)
      rendered = storage.stringValue()

    check rendered ==
      "first line soft continuation\nhard continuation\nbackslash continuation\n\n" &
      "Escaped *stars* & © ©."

  test "emphasis, strong text, nested emphasis, code, and strikethrough are attributed":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        "Plain *emphasis*, **strong**, ***both***, `code`, and ~~removed~~."
      )
      rendered = storage.stringValue()
      emphasis = storage.attributesFor("emphasis")
      strong = storage.attributesFor("strong")
      both = storage.attributesFor("both")

    check rendered == "Plain emphasis, strong, both, code, and removed."
    check emphasis.foregroundColor == style.emphasisColor
    check emphasis.fontName == style.emphasisFontName
    check strong.foregroundColor == style.strongColor
    check strong.fontName == style.strongFontName
    check strong.fontSize == style.bodyFontSize
    check both.fontName == style.strongFontName
    check both.fontSize == style.bodyFontSize
    check storage.attributesFor("code").fontName == style.codeFontName
    check storage.attributesFor("removed").hasStrikethrough()

  test "Markdown attributes retain exact regular italic and bold faces":
    var style = initMarkdownStyle()
    let
      regular = initSystemTypeface("/fonts/Interface-Regular.ttf")
      italic = initSystemTypeface("/fonts/Interface-Italic.ttf")
      bold = initSystemTypeface("/fonts/Interface-Bold.ttf")
      code = initSystemTypeface("/fonts/Monospace-Regular.ttf")
    style.bodyFontName = "Interface"
    style.bodyFontFace = regular
    style.emphasisFontName = "Interface"
    style.emphasisFontFace = italic
    style.strongFontName = "Interface"
    style.strongFontFace = bold
    style.codeFontName = "Monospace"
    style.codeFontFace = code
    let storage =
      markdownTextStorage("Plain *emphasis*, **strong**, and `code`.", style = style)

    check storage.attributesFor("Plain").fontFace == regular
    check storage.attributesFor("emphasis").fontFace == italic
    check storage.attributesFor("strong").fontFace == bold
    check storage.attributesFor("code").fontFace == code

  test "inline, reference, URI, and email links retain native link metadata":
    let storage = markdownTextStorage(
      """
[inline](https://example.test/inline "Inline")

<https://example.test/auto> and <reader@example.test>

[reference][guide]

[guide]: https://example.test/reference "Guide"
"""
    )
    let rendered = storage.stringValue()

    check rendered ==
      "inline\n\nhttps://example.test/auto and reader@example.test\n\nreference"
    check storage.attributesFor("inline").link == "https://example.test/inline"
    check storage.attributesFor("inline").underlineStyle == tldsSingle
    check storage.attributesFor("https://example.test/auto").link ==
      "https://example.test/auto"
    check storage.attributesFor("reader@example.test").link ==
      "mailto:reader@example.test"
    check storage.attributesFor("reference").link == "https://example.test/reference"

  test "muted actions remain clickable alongside standard Markdown links":
    var style = initMarkdownStyle()
    style.mutedLinkPrefix = "reader:"
    let storage = markdownTextStorage(
      "[Expand](reader:details) and [docs](https://example.test/)", style
    )
    let action = storage.attributesFor("Expand")
    check action.link == "reader:details"
    check action.underlineStyle == tldsNone
    check action.foregroundColor == style.mutedColor
    check storage.attributesFor("docs").underlineStyle == tldsSingle

  test "HTML link clicks use glyph and rendered image bounds":
    const
      TextUrl = "https://example.test/article"
      ImageUrl = "https://example.test/image.png"
    let
      image = newImageResourceFromFile(TestImagePath)
      view = newHtmlView(
        frame = rect(0, 0, 420, 300),
        imageLoader = proc(url: string): ImageResource =
          image,
      )
      textView = view.textView()
      spy = MarkdownLinkSpy()
    discard spy.withProtocol(MarkdownLinkSpyMethods)
    textView.delegate = spy
    view.defersMedia = true
    view.html =
      "<p><a href=\"" & TextUrl & "\">Linked text</a></p>" & "<img src=\"" & ImageUrl &
      "\" width=\"180\" height=\"100\">"
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()

    let
      textRect = textView.characterRect(0)
      textY = textRect.minY + textRect.size.height / 2
      textHit = initPoint(textRect.minX + textRect.size.width / 2, textY)
      textMiss = initPoint(textRect.minX - 2, textY)
    check textView.linkAtPoint(textHit).link == TextUrl
    check textView.clickTextAtPoint(textHit)
    check not textView.clickTextAtPoint(textMiss)
    check textView.textContextMenuRequest(textMiss).link.len == 0

    let renders = buildRenders(view)
    var images: seq[Rect]
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkImage:
        images.add rect(
          textView.pointFromView(initPoint(node.screenBox.x, node.screenBox.y), view),
          initSize(node.screenBox.w, node.screenBox.h),
        )
    require images.len == 1
    let
      frame = images[0]
      imageY = frame.minY + frame.size.height / 2
      imageHit = initPoint(frame.maxX - 2, imageY)
      placeholderHit = initPoint(frame.minX - 2, imageY)
      imageMiss = initPoint(frame.maxX + 2, imageY)
    check textView.linkAtPoint(imageHit).link == ImageUrl
    check textView.attachmentAtPoint(imageHit).attachment.fileUrl == ImageUrl
    check textView.clickTextAtPoint(imageHit)
    check not textView.clickTextAtPoint(placeholderHit)
    check not textView.clickTextAtPoint(imageMiss)
    check textView.textContextMenuRequest(imageMiss).link.len == 0
    check spy.links == @[TextUrl, ImageUrl]

  test "inline and reference images render linked, styled alt text":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
![Inline *alt*](assets/image.png "Preview")

![Reference image][logo]

[logo]: https://example.test/logo.webp "Logo"
"""
      )
      rendered = storage.stringValue()
      inline = storage.attributesFor("Inline")
      reference = storage.attributesFor("Reference image")

    check rendered == "▧ Inline alt\n\n▧ Reference image"
    check inline.link == "assets/image.png"
    check reference.link == "https://example.test/logo.webp"
    check storage.attributesFor("▧").foregroundColor == style.linkColor
    check reference.foregroundColor == style.linkColor

  test "local Markdown images render as native image attachments":
    var style = initMarkdownStyle()
    style.maximumImageSize = initSize(60.0'f32, 40.0'f32)
    let view = newMarkdownView(
      "![Image preview](img1.png \"Preview title\")\n\n> ![Quoted](img1.png)",
      frame = rect(0, 0, 320, 240),
      style = style,
      imageBasePath = TestImagePath.parentDir,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    check view.markdownParseError() == ""
    let
      storage = view.textStorage()
      renders = buildRenders(view)

    var attachments: seq[TextAttachment]
    for run in storage.runs:
      if run.attributes.hasAttachment:
        attachments.add run.attributes.attachment
    require attachments.len == 2
    let attachment = attachments[0]
    check attachment.identifier == "markdown-image:img1.png"
    check attachment.contentType == "image/png"
    check attachment.fileName == "img1.png"
    check attachment.fileUrl == "img1.png"
    check attachment.size == initSize(40.0'f32, 40.0'f32)
    check attachment.metadata ==
      @[
        TextMetadataItem(key: "alt", value: "Image preview"),
        TextMetadataItem(key: "title", value: "Preview title"),
      ]
    require DefaultDrawLevel in renders

    var imageCount = 0
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkImage:
        inc imageCount
        check node.screenBox.w == 40.0'f32
        check node.screenBox.h == 40.0'f32
    check imageCount == 2

  test "Markdown opens linked and embedded SVGs in the same vector viewer":
    let root = createTempDir("merenda-markdown-svg-", "")
    defer:
      removeDir(root)
    let markup = """
<svg viewBox="0 0 120 40"><text x="6" y="23">Vector text</text></svg>
""".strip()
    writeFile(root / "diagram.svg", markup)
    let view = newMarkdownView(
      "![Vector](diagram.svg)\n\n<img src='diagram.svg' alt='HTML vector'>\n\n" & markup &
        "\n\n```svg\n" & markup & "\n```\n",
      frame = rect(0, 0, 420, 400),
      imageBasePath = root,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let renders = buildRenders(view)
    var fileAttachments, embeddedAttachments, viewers, nativeLabels: int
    for run in view.textStorage().runs:
      if run.attributes.hasAttachment:
        let attachment = run.attributes.attachment
        check attachment.contentType == "image/svg+xml"
        if attachment.fileUrl == "diagram.svg":
          inc fileAttachments
        elif attachment.identifier.startsWith("markdown-svg:"):
          inc embeddedAttachments
    for subview in view.textView().subviews():
      if subview of SvgView:
        inc viewers
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkText:
        var label = ""
        for glyphIndex in 0 ..< node.textLayout.glyphCount():
          label.add node.textLayout.displayRune(glyphIndex)
        if label == "Vector text":
          inc nativeLabels
    check fileAttachments == 2
    check embeddedAttachments == 2
    check viewers == 4
    check nativeLabels == 4

  when defined(features.merenda.mermaid):
    test "Mermaid fences draw native SVG text and unsupported fences keep their source":
      let view = newMarkdownView(
        "Before\n\n```mermaid\nflowchart LR\n" &
          "  A[Build & test] --> B[Deploy]\n```\n\n" &
          "> ```mermaid\n> sequenceDiagram\n> Alice->>Bob: Hello\n> ```\n\n" &
          "```mermaid\nunsupportedDiagram\n```\n\nAfter",
        frame = rect(0, 0, 640, 700),
      )
      require view.waitForMarkdownParsing()
      require view.waitForMarkdownLayout()
      check view.markdownParseError() == ""
      let
        storage = view.textStorage()
        rendered = storage.stringValue()
        renders = buildRenders(view)
      check rendered.startsWith("Before\n")
      check rendered.endsWith("After")
      check rendered.contains("unsupportedDiagram")
      check not rendered.contains("[mermaid]")
      check not rendered.contains("A[Build & test]")
      check not rendered.contains("Alice->>Bob")

      var attachments: seq[TextAttachment]
      for run in storage.runs:
        if run.attributes.hasAttachment:
          attachments.add run.attributes.attachment
      require attachments.len == 2
      for attachment in attachments:
        check attachment.identifier.startsWith("markdown-mermaid:")
        check attachment.contentType == "image/svg+xml"
        check attachment.fileUrl == ""
        check attachment.size.width > 0
        check attachment.size.height > 0

      require DefaultDrawLevel in renders
      var labels: seq[string]
      for node in renders[DefaultDrawLevel].nodes:
        if node.kind == nkText:
          var label = ""
          for glyphIndex in 0 ..< node.textLayout.glyphCount():
            label.add node.textLayout.displayRune(glyphIndex)
          labels.add label
      check "Build & test" in labels
      check "Deploy" in labels
      check "Hello" in labels

    test "Mermaid diagrams zoom, pan and fit through their clipped preview":
      let
        view = newMarkdownView(
          "```mermaid\nflowchart LR\n  A[Build] --> B[Deploy]\n```\n",
          frame = rect(0, 0, 640, 480),
        )
        window = newWindow("Mermaid zoom", frame = rect(0, 0, 640, 480))
      window.setContentView(view)
      require view.waitForMarkdownParsing()
      require view.waitForMarkdownLayout()
      discard buildRenders(view)

      var
        canvas: View
        fitButton, zoomButton: Button
      for preview in view.textView().subviews():
        for child in preview.subviews():
          case child.accessibilityLabel()
          of "Mermaid diagram":
            canvas = child
          of "Fit diagram to preview":
            fitButton = Button(child)
          of "Zoom in on diagram":
            zoomButton = Button(child)
          else:
            discard
      require not canvas.isNil and not fitButton.isNil and not zoomButton.isNil
      check canvas.clipsToBounds()

      proc labelTransform(): TransformStyle =
        let nodes = buildRenders(view)[DefaultDrawLevel].nodes
        for node in nodes:
          if node.kind == nkText and node.parent != (-1).FigIdx:
            var label = ""
            for index in 0 ..< node.textLayout.glyphCount():
              label.add node.textLayout.displayRune(index)
            if label == "Deploy" and nodes[node.parent.int].kind == nkTransform:
              return nodes[node.parent.int].transform
        raise newException(ValueError, "Diagram label was not drawn")

      let
        fitted = labelTransform()
        origin = canvas.pointToWindow(initPoint(0, 0))
        point =
          origin.offset(canvas.bounds.size.width / 2, canvas.bounds.size.height / 2)
      check window.scrollWheelAt(point, deltaY = 2, modifiers = {kmControl})
      let zoomed = labelTransform()
      check zoomed.matrix[0, 0] > fitted.matrix[0, 0]
      check window.scrollWheelAt(point, deltaX = 1, deltaY = -1)
      let scrolled = labelTransform()
      check scrolled.translation.x < zoomed.translation.x
      check scrolled.translation.y < zoomed.translation.y

      let draggedPoint = point.offset(8, 8)
      check window.mouseDownAt(point)
      check window.mouseDraggedAt(draggedPoint)
      check window.mouseUpAt(draggedPoint)
      let dragged = labelTransform()
      check dragged.translation.x > scrolled.translation.x
      check dragged.translation.y > scrolled.translation.y

      discard fitButton.send(performClick(), ActionArgs(sender: fitButton))
      let reset = labelTransform()
      check reset.matrix[0, 0] == fitted.matrix[0, 0]
      check reset.translation == fitted.translation
      discard zoomButton.send(performClick(), ActionArgs(sender: zoomButton))
      check labelTransform().matrix[0, 0] > fitted.matrix[0, 0]

  test "Markdown downsamples decoded images to their maximum display size":
    clearImageCache()
    let
      messages = newImageMessageSubscription()
      sourceImage = newImageResource(newImage(2000, 1000), name = "large-markdown")
    var style = initMarkdownStyle()
    style.maximumImageSize = initSize(100.0'f32, 100.0'f32)
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      discard url
      sourceImage
    let view =
      newMarkdownView("![Large](asset:large)", style = style, imageLoader = loader)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard buildRenders(view)

    var
      message: ImageMsg
      uploadedWidth, uploadedHeight: int
    while messages.tryRecvImageMsg(message):
      if message.kind == ImkPutPixie:
        uploadedWidth = message.pimg.width
        uploadedHeight = message.pimg.height
    check uploadedWidth == 100
    check uploadedHeight == 50
    check not hasImage(sourceImage.imageId())

  test "HTML img tags render through the Markdown image loader":
    const
      ImageUrl =
        "https://github.com/user-attachments/assets/" &
        "f0a429f0-c5b5-49a4-819b-32d2cc454ac7"
      ImageAlt = "merenda-github-banner-robot-chocolate"
      InlineImageUrl = "https://example.test/banner?a=1&b=2"
    let image = newImageResourceFromFile(TestImagePath)
    var requestedUrls: seq[string]
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      requestedUrls.add url
      image
    var style = initMarkdownStyle()
    style.maximumImageSize = initSize(300.0'f32, 300.0'f32)
    let view = newMarkdownView(
      "<img width=\"2172\" height=\"724\" alt=\"" & ImageAlt & "\" src=\"" & ImageUrl &
        "\" />\n\nInline <IMG alt='Inline &amp; banner' " &
        "src='https://example.test/banner?a=1&amp;b=2'> image.",
      style = style,
      imageLoader = loader,
    )

    require view.waitForMarkdownParsing()
    check view.markdownParseError() == ""
    check requestedUrls == @[ImageUrl, InlineImageUrl]

    var attachments: seq[TextAttachment]
    for run in view.textStorage().runs:
      if run.attributes.hasAttachment:
        attachments.add run.attributes.attachment
    require attachments.len == 2
    let attachment = attachments[0]
    check attachment.fileUrl == ImageUrl
    check abs(attachment.size.width - 300.0'f32) < 0.01'f32
    check abs(attachment.size.height - 100.0'f32) < 0.01'f32
    check attachment.metadata ==
      @[
        TextMetadataItem(key: "alt", value: ImageAlt),
        TextMetadataItem(key: "title", value: ""),
      ]
    check attachments[1].fileUrl == InlineImageUrl
    check attachments[1].metadata ==
      @[
        TextMetadataItem(key: "alt", value: "Inline & banner"),
        TextMetadataItem(key: "title", value: ""),
      ]

  test "adjacent HTML img tags render as separate attachments":
    const
      ModernUrl =
        "https://github.com/user-attachments/assets/" &
        "4289a99e-be27-4e06-9d42-3d1a57e82987"
      AquaUrl =
        "https://github.com/user-attachments/assets/" &
        "f2d8143b-e6ac-4ce0-b2eb-90b5c2fa0183"
    let image = newImageResourceFromFile(TestImagePath)
    var requestedUrls: seq[string]
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      requestedUrls.add url
      image
    let view = newMarkdownView(
      "<img width=\"800\" alt=\"modern macos\" src=\"" & ModernUrl & "\" />\n" &
        "<img width=\"400\" alt=\"aqua macosx\" src=\"" & AquaUrl & "\" />",
      imageLoader = loader,
    )

    require view.waitForMarkdownParsing()
    check requestedUrls == @[ModernUrl, AquaUrl]
    let attachments = view.textView().attachmentPresentations()
    require attachments.len == 2
    check attachments[0].attachment.fileUrl == ModernUrl
    check attachments[1].attachment.fileUrl == AquaUrl

  test "Markdown images use consistent block spacing":
    let image = newImageResourceFromFile(TestImagePath)
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      discard url
      image
    var style = initMarkdownStyle()
    style.maximumImageSize = initSize(640.0'f32, 420.0'f32)
    let view = newMarkdownView(
      "# Heading\n\n" &
        "<img width=\"2172\" height=\"724\" alt=\"first\" src=\"asset:first\" />\n\n" &
        "After first.\n\n" &
        "<img width=\"300\" height=\"100\" alt=\"second\" src=\"asset:second\" />\n" &
        "<img width=\"300\" height=\"100\" alt=\"third\" src=\"asset:third\" />\n\n" &
        "After adjacent.",
      frame = rect(0, 0, 760, 1000),
      style = style,
      imageLoader = loader,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let renders = buildRenders(view)
    var imageFrames: seq[Rect]
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkImage:
        imageFrames.add rect(
          node.screenBox.x, node.screenBox.y, node.screenBox.w, node.screenBox.h
        )
    require imageFrames.len == 3

    let storage = view.textStorage()
    proc renderedTextFrame(text: string): Rect =
      let index = storage.stringValue().runeIndexOf(text)
      require index >= 0
      for selectionRect in view.textView().selectionRects(
        initTextRange(index, text.runeLen)
      ):
        if result.isEmpty:
          result = selectionRect
        else:
          result = result.union(selectionRect)

    let
      firstParagraph = renderedTextFrame("After first.")
      adjacentParagraph = renderedTextFrame("After adjacent.")
      firstParagraphGap = firstParagraph.minY - imageFrames[0].maxY
      adjacentImageGap = imageFrames[2].minY - imageFrames[1].maxY
      adjacentParagraphGap = adjacentParagraph.minY - imageFrames[2].maxY
    check abs(firstParagraphGap - 12.0'f32) <= 3.0'f32
    check abs(adjacentImageGap - 12.0'f32) <= 2.0'f32
    check abs(adjacentParagraphGap - 12.0'f32) <= 3.0'f32

  test "custom image loaders are cached across Markdown style changes":
    let image = newImageResourceFromFile(TestImagePath)
    var requestedUrls: seq[string]
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      requestedUrls.add url
      if url == "asset:logo": image else: nil
    let view = newMarkdownView(
      "![Generated logo](asset:logo)",
      frame = rect(0, 0, 320, 180),
      imageLoader = loader,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    check view.markdownParseError() == ""

    discard buildRenders(view)
    var style = view.markdownStyle
    style.bodyFontSize += 1.0'f32
    view.markdownStyle = style
    require view.waitForMarkdownRendering()
    discard buildRenders(view)

    check requestedUrls == @["asset:logo"]
    check view.textView().attachmentPresentations().len == 1

  test "replacing Markdown releases images that the new document does not use":
    clearImageCache()
    let
      first = newImageResourceFromFile(TestImagePath, name = "markdown-first")
      second = newImageResourceFromFile(TestImagePath, name = "markdown-second")
    var requestedUrls: seq[string]
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      requestedUrls.add(url)
      case url
      of "asset:first": first
      of "asset:second": second
      else: nil
    let view = newMarkdownView(
      "![First](asset:first)", frame = rect(0, 0, 320, 180), imageLoader = loader
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    check hasImage(first.imageId())

    view.markdown = "![Second](asset:second)"
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    check not hasImage(first.imageId())
    check hasImage(second.imageId())
    check requestedUrls == @["asset:first", "asset:second"]

    var style = view.markdownStyle
    style.bodyFontSize += 1.0'f32
    view.markdownStyle = style
    require view.waitForMarkdownRendering()
    discard buildRenders(view)
    check requestedUrls == @["asset:first", "asset:second"]

    view.markdown = ""
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    check not hasImage(second.imageId())

    view.markdown = "![First](asset:first)"
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    check requestedUrls == @["asset:first", "asset:second", "asset:first"]

  test "parses on a Sigils pool worker and applies the AST on the owning thread":
    let ownerThreadId = getThreadId()
    var imageLoaderThreadId = -1
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      discard url
      imageLoaderThreadId = getThreadId()
    let view = newMarkdownView(
      "# Worker parse\n\n" & "paragraph\n\n".repeat(500) & "![Missing](asset:missing)",
      imageLoader = loader,
    )

    check view.isMarkdownParsing()
    require view.waitForMarkdownParsing()
    check view.markdownParseError() == ""
    check view.markdownParseWorkerThreadId() != ownerThreadId
    check imageLoaderThreadId == ownerThreadId
    check view.textStorage().stringValue().startsWith("Worker parse\n\nparagraph")

  test "an in-flight parse retains its view through owner-thread delivery":
    let spy = MarkdownParseCompletionSpy()
    block:
      var view = newMarkdownView("# Retained parse")
      view.connect(markdownDidFinishParsing, spy, rememberMarkdownParseCompletion)
      check view.isMarkdownParsing()
      view = nil

    let driver = newMarkdownView("")
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while spy.completions == 0 and getMonoTime() < deadline:
      discard driver.pollMarkdownParsing()
      if spy.completions == 0:
        sleep(1)

    check spy.completions == 1
    require driver.waitForMarkdownParsing()

  test "shared pool safely parses multiple Markdown views alongside synchronous callers":
    var views: seq[MarkdownView]
    for index in 0 ..< 8:
      views.add newMarkdownView(
        "# Document " & $index & "\n\n" &
          "Paragraph with **bold**, `code`, and [link](https://example.com).\n\n".repeat(
            100
          )
      )
    for index, view in views:
      let synchronous = markdownTextStorage("# Synchronous " & $index & "\n\n**text**")
      check synchronous.stringValue().startsWith("Synchronous " & $index)
      require view.waitForMarkdownParsing()
      check view.markdownParseError() == ""
      check view.textStorage().stringValue().startsWith("Document " & $index)

  test "pooled delimiter-heavy AST handoffs remain owned":
    var views: seq[MarkdownView]
    for _ in 0 ..< 8:
      views.add newMarkdownView("")

    for generation in 0 ..< 8:
      for index, view in views:
        var source = &"# Ownership {generation}:{index}\n\n"
        for line in 0 ..< 32:
          case (generation + index + line) mod 4
          of 0:
            source.add "***one _two_*** unmatched_*\n\n"
          of 1:
            source.add "__three *four **five** six*__\n\n"
          of 2:
            source.add "*seven **eight _nine_** ten*\n\n"
          else:
            source.add "_eleven_ **twelve** ***thirteen***_\n\n"
        view.markdown = move source

      for index, view in views:
        require view.waitForMarkdownParsing()
        check view.markdownParseError() == ""
        check view.textStorage().stringValue().startsWith(
          &"Ownership {generation}:{index}"
        )

  test "applies large Markdown ASTs in resumable owner-thread chunks":
    var source: string
    for index in 0 ..< 256:
      source.add "Paragraph " & $index & " with **incremental rendering**.\n\n"
    let view = newMarkdownView(source)
    let deadline = getMonoTime() + initDuration(seconds = 5)
    while not view.isMarkdownRendering() and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      if not view.isMarkdownRendering():
        sleep(1)

    require view.isMarkdownRendering()
    check view.markdownRenderChunkCount() >= 1
    check view.textStorage().stringValue() == ""
    discard view.pollMarkdownParsing()
    check view.isMarkdownRendering()
    check view.textStorage().stringValue() == ""

    require view.waitForMarkdownParsing()
    check view.markdownRenderChunkCount() > 1
    check view.markdownMaximumRenderChunkDuration().inNanoseconds > 0
    check view.textStorage().stringValue().startsWith("Paragraph 0 with incremental")
    check view.textStorage().stringValue().endsWith(
      "Paragraph 255 with incremental rendering."
    )

  test "unordered, ordered, nested, and multi-block lists retain their structure":
    let storage = markdownTextStorage(
      """
- first
  - nested one
  - nested two
- multi-line item
  remains one paragraph
- last

3. third
4. fourth

- paragraph one

  paragraph two
"""
    )
    let rendered = storage.stringValue()

    check rendered.contains(
      "• first\n  • nested one\n  • nested two\n• multi-line item remains one paragraph\n• last"
    )
    check rendered.contains("3. third\n4. fourth")
    check rendered.contains("• paragraph one\n  paragraph two")

  test "task lists render Unicode checkboxes and preserve inline styling":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        "- [ ] Todo é\n- [x] **Done** and [link](https://example.com)\n" &
          "- [X] Checked\n- [-] Cancelled\n- ordinary"
      )
    check storage.stringValue() ==
      "☐ Todo é\n☑ Done and link\n☑ Checked\n☒ Cancelled\n• ordinary"
    check storage.attributesFor("Done").fontName == style.strongFontName
    check storage.attributesFor("link").link == "https://example.com"
    check storage.attributesFor("☐").foregroundColor == style.mutedColor
    check storage.attributesFor("Todo").foregroundColor == style.textColor

  test "nested and ordered tasks retain numbering and continuation indentation":
    let storage = markdownTextStorage(
      "- [ ] Parent\n  - [x] Child\n\n    More details\n\n" &
        "3. [-] Cancelled\n\n   Follow up\n4. [ ] Next"
    )
    check storage.stringValue().contains("☐ Parent\n  ☑ Child\n    More details")
    check storage.stringValue().contains(
      "3. ☒ Cancelled\n     Follow up\n4. ☐ Next"
    )

  test "background task-list layout resolves missing checkbox glyphs":
    var style = initMarkdownStyle()
    style.bodyFontName = "JetBrainsMonoNerdFontMono-Regular.ttf.zip"
    let view = newMarkdownView(
      "- [ ] Pending\n- [x] Done\n- [-] Cancelled\n\n" &
        "Background content. ".repeat(256),
      style = style,
      frame = rect(0, 0, 360, 180),
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let manager = view.textView().layoutManager()
    check manager.snapshotBuildThreadId() != getThreadId()
    let layout = manager.glyphArrangementResource()[]
    var checkboxCount = 0
    for glyph in layout.arrangedGlyphs:
      if glyph.rune in [Rune(0x2610), Rune(0x2611), Rune(0x2612)]:
        inc checkboxCount
        check glyph.glyphId != FontGlyphId(0)
        check not getTypefaceSource(getFigFont(glyph.fontId).typefaceId).name.contains(
          "JetBrainsMonoNerdFontMono"
        )
    check checkboxCount == 3

  test "task markers only replace a list item's initial literal marker":
    let storage = markdownTextStorage(
      "[ ] paragraph\n\n- \\[ ] escaped\n- [x]word\n- [z] unknown\n" &
        "- `[x]` code\n- [x](https://example.com) link\n- body [x] later\n\n" &
        "  [ ] later paragraph\n\n```\n- [x] fenced\n```"
    )
    let rendered = storage.stringValue()
    check rendered.contains("[ ] paragraph")
    check rendered.contains("• [ ] escaped")
    check rendered.contains("• [x]word")
    check rendered.contains("• [z] unknown")
    check rendered.contains("• [x] code")
    check rendered.contains("• x link")
    check rendered.contains("• body [x] later\n  [ ] later paragraph")
    check rendered.contains("- [x] fenced")
    check not rendered.contains("☐")
    check not rendered.contains("☑")
    check not rendered.contains("☒")

  test "task rendering keeps the parsed tree reusable for style changes":
    let view = newMarkdownView(
      "- [x] **Done**\n- [ ] [pending](https://example.com)\n- [-] Cancelled\n\n" &
        "[x]: https://example.com/reference"
    )
    require view.waitForMarkdownParsing()
    let expected = "☑ Done\n☐ pending\n☒ Cancelled"
    check view.textStorage().stringValue() == expected
    var style = view.markdownStyle
    style.mutedColor = color(0.7, 0.2, 0.1)
    view.markdownStyle = style
    require view.waitForMarkdownRendering()
    check view.textStorage().stringValue() == expected
    check view.textStorage().attributesFor("☑").foregroundColor == style.mutedColor
    check view.textStorage().attributesFor("pending").link == "https://example.com"

  test "block quotes indent wrapped lines and thematic breaks use the configured rule":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
> first line
> second line
>
> second paragraph

---
"""
      )
      rendered = storage.stringValue()

    check rendered.startsWith("first line second line\n\nsecond paragraph")
    check "│" notin rendered
    check rendered.endsWith(style.thematicBreak)
    for text in ["first line", "second paragraph"]:
      let paragraph = storage.attributesFor(text)
      check paragraph.foregroundColor == style.quoteColor
      check paragraph.paragraphStyle.firstLineHeadIndent > 0
      check paragraph.paragraphStyle.headIndent ==
        paragraph.paragraphStyle.firstLineHeadIndent
    check storage.attributesFor(style.thematicBreak).paragraphStyle.headIndent == 0

  test "justified Markdown style justifies only paragraph text":
    var style = initMarkdownStyle()
    style.justifiesParagraphs = true
    let
      source =
        "# Title words\n\nBody paragraph text.\n\n> Quoted text.\n\n- Listed item\n\n```\ncode line\n```\n"
      justified = markdownTextStorage(source, style)
      natural = markdownTextStorage(source)
    for text in ["Body paragraph", "Quoted text"]:
      check justified.attributesFor(text).paragraphStyle.alignment == taJustified
      check natural.attributesFor(text).paragraphStyle.alignment == taLeft
    for text in ["Title words", "code line"]:
      check justified.attributesFor(text).paragraphStyle.alignment == taLeft
    let listed = justified.stringValue().runeIndexOf("Listed item")
    require listed > 0
    # The marker leads the list item's paragraph, so it keeps natural alignment.
    check justified.attributesAt(listed - 2).paragraphStyle.alignment == taLeft

  test "list item wrapped lines hang under the item text":
    let storage = markdownTextStorage(
      "- bullet text\n  - nested text\n\n1. ordered text\n\n- [ ] task text\n\nafter"
    )
    for text in ["bullet text", "nested text", "ordered text", "task text"]:
      let paragraph = storage.attributesFor(text).paragraphStyle
      check paragraph.headIndent > paragraph.firstLineHeadIndent
    let
      bullet = storage.attributesFor("bullet text").paragraphStyle.headIndent
      nested = storage.attributesFor("nested text").paragraphStyle.headIndent
      marker = storage.attributesAt(0).paragraphStyle.headIndent
    check nested > bullet
    # The marker leads the paragraph, so its style must carry the hanging indent.
    check marker == bullet
    check storage.attributesFor("after").paragraphStyle.headIndent == 0

  test "wrapped list items align continuation lines with their text":
    let
      storage = markdownTextStorage(
        "- " & "wrapping list item words ".repeat(12).strip() & "\n"
      )
      layout = textLayout(rect(0, 0, 220, 2000), storage, wrap = true)
    require layout.lines.len > 2
    proc firstInkX(line: Slice[int]): float32 =
      result = high(float32)
      for index in line:
        let glyph = layout.arrangedGlyphs[index]
        if not glyph.isWhitespace and glyph.rune != "•".runeAt(0):
          return glyph.pos[0]

    let textStart = firstInkX(layout.lines[0])
    for line in layout.lines[1 .. ^1]:
      check abs(firstInkX(line) - textStart) <= 1.0

  test "nested Unicode block quotes indent each level":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage("> outer é\n>\n> > inner 😀\n\nafter")
      rendered = storage.stringValue()
      outer = storage.attributesFor("outer é").paragraphStyle.headIndent
      inner = storage.attributesFor("inner 😀").paragraphStyle.headIndent
    check rendered.contains("outer é")
    check rendered.contains("inner 😀")
    check outer > 0
    check abs(inner - outer * 2) < 0.01'f32
    check storage.attributesFor("after").paragraphStyle.headIndent == 0
    check storage.attributesFor("inner 😀").foregroundColor == style.quoteColor

  test "block quotes draw one rule-colored bar per level beside wrapped text":
    var style = initMarkdownStyle()
    style.ruleColor = color(0.9, 0.1, 0.6, 1)
    let view = newMarkdownView(
      "> " & "wrapped quote text ".repeat(40) & "\n>\n> > nested\n\nafter",
      frame = rect(0, 0, 360, 600),
      style = style,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let renders = buildRenders(view)
    require DefaultDrawLevel in renders
    var bars: seq[Rect]
    for index, node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == style.ruleColor.rgba:
        bars.add renders[DefaultDrawLevel].translatedRenderRect(index)
    require bars.len == 2
    bars.sort(
      proc(left, right: Rect): int =
        cmp(left.minX, right.minX)
    )
    let
      textView = view.textView()
      text = textView.textStorage().stringValue()
      wrappedLines = textView.selectionRects(
        initTextRange(0, text[0 ..< text.find("nested")].runeLen)
      )
    check wrappedLines.len > 2
    check bars[0].minX < bars[1].minX
    check bars[0].size.height > bars[1].size.height
    for line in wrappedLines:
      let lineRect = textView.rectToView(line, view)
      if lineRect.size.width > 0:
        check lineRect.minX > bars[0].maxX

  test "highlighted code converts only multibyte token endpoints":
    let highlighter: SyntaxHighlighter = proc(
        source, language: string
    ): seq[SyntaxTokenSpan] =
      discard source
      discard language
      @[SyntaxTokenSpan(range: initTextRange(1, 1), tokenClass: stcKeyword)]
    let
      style = initMarkdownStyle()
      storage =
        markdownTextStorage("```custom\né😀z\n```", syntaxHighlighter = highlighter)
    check storage.attributesFor("😀").foregroundColor ==
      style.syntaxTokenColors[stcKeyword]
    check storage.attributesFor("é").foregroundColor == style.codeColor

  test "inline, fenced, and indented code use the monospace presentation":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
Use `inline()` here.

```nim
echo "fenced"
```

    echo "indented"
"""
      )
      rendered = storage.stringValue()

    check rendered.contains("Use inline() here.")
    check rendered.contains("echo \"fenced\"")
    check "[nim]" notin rendered
    check rendered.contains("echo \"indented\"")
    check storage.attributesFor("inline()").fontName == style.codeFontName
    check storage.attributesFor("echo \"fenced\"").fontName == style.codeFontName
    check storage.attributesFor("echo \"indented\"").fontName == style.codeFontName
    check storage.attributesFor("inline()").foregroundColor == style.codeColor
    check storage.attributesFor("\"fenced\"").foregroundColor ==
      style.syntaxTokenColors[stcString]
    check storage.attributesFor("echo \"indented\"").foregroundColor == style.codeColor

  test "code block languages show as faint click-through tags at the top right":
    let view =
      newMarkdownView("```nim\nlet value = 1\n```\n", frame = rect(0, 0, 480, 320))
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard view.buildRenders()
    let source = view.textStorage().stringValue()
    check "[nim]" notin source
    let labels = view.markdownCodeLanguageLabelsForTest()
    require labels.len == 1
    let
      tag = labels[0]
      codeRect = view.textView().textRangeRect(
          initTextRange(source.runeIndexOf("let value"), "let value = 1".runeLen)
        )
      center = initPoint(tag.frame.maxX - 4, tag.frame.minY + tag.frame.size.height / 2)
    check tag.language == "nim"
    check tag.frame.minX <= codeRect.minX
    # The fitted block grows so the tag sits beside its code, not over it.
    check tag.frame.maxX >= codeRect.maxX + 12
    check abs(tag.frame.minY - codeRect.minY) <= 2
    check tag.color.a < view.markdownStyle.mutedColor.a
    check view.textView().hitTest(center) != tag.label

  test "code blocks keep a clear gap from neighboring code blocks and text":
    let view = newMarkdownView(
      "Intro text\n\n```nim\nlet one = 1\n```\n\n```nim\nlet two = 2\n```\n",
      frame = rect(0, 0, 480, 320),
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let
      source = view.textStorage().stringValue()
      padding = view.markdownStyle.codeBlockStyle.padding
      textView = view.textView()
      intro = textView.textRangeRect(
        initTextRange(source.runeIndexOf("Intro"), "Intro text".runeLen)
      )
      one = textView.textRangeRect(
        initTextRange(source.runeIndexOf("let one"), "let one = 1".runeLen)
      )
      two = textView.textRangeRect(
        initTextRange(source.runeIndexOf("let two"), "let two = 2".runeLen)
      )
    # Panels extend by their padding, so measure the gap between panels.
    check two.minY - padding.top - (one.maxY + padding.bottom) >= 12
    check one.minY - padding.top - intro.maxY >= 12

  test "code block panels line up with the surrounding text":
    # The panel's edge, not the code inside it, sits on the text column, in
    # both a fenced block and a wrapping HTML pre block with a blank line.
    for (source, config) in [
      ("Intro text\n\n```nim\nlet one = 1\n```\n", initMarkdownParserConfig()),
      (
        "<p>Intro text</p><pre>let one = 1\n\nlet two = 2</pre>",
        initMarkdownParserConfig(syntax = dsHtml),
      ),
    ]:
      let view = newMarkdownView(source, frame = rect(0, 0, 480, 320), config = config)
      require view.waitForMarkdownParsing()
      require view.waitForMarkdownLayout()
      view.layoutSubtreeIfNeeded()
      let
        padding = view.markdownStyle.codeBlockStyle.padding
        fragments = view.textView().layoutManager().lineFragments()
        panels = view.markdownCodePanelsForTest()
      require fragments.len > 2
      require panels.len == 1
      let intro = fragments[0].usedRect
      check abs(panels[0].minX - intro.minX) <= 0.5
      check abs(fragments[^1].usedRect.minX - (intro.minX + padding.left)) <= 0.5

  test "syntax highlighters receive only language-tagged fenced code":
    var
      calls = 0
      highlightedSource = ""
      highlightedLanguage = ""
    let highlighter: SyntaxHighlighter = proc(
        source, language: string
    ): seq[SyntaxTokenSpan] =
      inc calls
      highlightedSource = source
      highlightedLanguage = language
      result.add SyntaxTokenSpan(
        range: initTextRange(0, "fencedToken".runeLen), tokenClass: stcKeyword
      )
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
# headingToken

`inlineToken`

```custom
fencedToken value
```

    indentedToken
""",
        syntaxHighlighter = highlighter,
      )

    check calls == 1
    check highlightedSource == "fencedToken value"
    check highlightedLanguage == "custom"
    check storage.attributesFor("headingToken").foregroundColor == style.headingColor
    check storage.attributesFor("inlineToken").foregroundColor == style.codeColor
    check storage.attributesFor("fencedToken").foregroundColor ==
      style.syntaxTokenColors[stcKeyword]
    check storage.attributesFor("indentedToken").foregroundColor == style.codeColor

  test "diff backgrounds span code rows while preserving syntax palette colors":
    let highlighter: SyntaxHighlighter = proc(
        source, language: string
    ): seq[SyntaxTokenSpan] =
      @[
        SyntaxTokenSpan(
          range: initTextRange(0, source.runeLen),
          tokenClass: stcOther,
          changeKind: sckAdded,
        )
      ]
    var style = initMarkdownStyle()
    style.syntaxTokenColors[stcOther] = color(0.3, 0.4, 0.8, 1)
    for width in [8, 160]:
      let view = newMarkdownView(
        "```diff\n+é\n+" & "x".repeat(width) & "\n```",
        frame = rect(0, 0, 400, 240),
        style = style,
        syntaxHighlighter = highlighter,
      )
      require view.waitForMarkdownParsing()
      require view.waitForMarkdownLayout()
      let
        attributes = view.textStorage().attributesFor("+é")
        renders = buildRenders(view)
      check attributes.foregroundColor == style.syntaxTokenColors[stcOther]
      check attributes.lineBackgroundColor.a > 0
      require DefaultDrawLevel in renders
      var tintedRows = 0
      for node in renders[DefaultDrawLevel].nodes:
        if node.kind == nkRectangle and node.fill.kind == flColor and
            node.fill.color == attributes.lineBackgroundColor.rgba:
          inc tintedRows
          check node.screenBox.w > 200
      check tintedRows >= 2

  test "Matter maps TextMate scopes and language aliases to neutral rune spans":
    let
      source = "proc answer = 42\n#[ first\ncontinued ]#\necho \"κόσμος\""
      spans = matterSyntaxHighlighter(source, "nims")

    check spans.syntaxTokenAt(source.runeIndexOf("proc")) == stcKeyword
    check spans.syntaxTokenAt(source.runeIndexOf("answer")) == stcIdentifier
    check spans.syntaxTokenAt(source.runeIndexOf("42")) == stcNumber
    check spans.syntaxTokenAt(source.runeIndexOf("continued")) == stcComment
    check spans.syntaxTokenAt(source.runeIndexOf("\"κόσμος\"")) == stcString
    check matterSyntaxHighlighter("value", "not-a-language").len == 0
    check matterSyntaxHighlighter(
      "let value = \"" & "x".repeat(NimkitMatterMaximumLineBytes), "nim"
    ).len == 0

    let crlf = "é😀\r\nlet answer = 1"
    check matterSyntaxHighlighter(crlf, "nim").syntaxTokenAt(4) == stcKeyword

  when not defined(NimkitMatterMaximumLineBytes) or
      NimkitMatterMaximumLineBytes >= NimBindingMaximumLineBytes:
    test "Matter highlights generated Nim native declarations through importc strings":
      let highlighted = matterSyntaxHighlighterBounded(NimBindingDeclarations, "nim")
      check highlighted.completed
      var offset: int
      for declaration in NimBindingDeclarations.splitLines():
        if declaration.len > 0:
          check highlighted.spans.syntaxTokenAt(offset) == stcKeyword
          check highlighted.spans.syntaxTokenAt(offset + 5) == stcIdentifier
          check highlighted.spans.syntaxTokenAt(offset + declaration.find('"') + 1) ==
            stcString
        offset += declaration.len + 1

  test "Markdown uses Matter for fenced languages outside SynEdit's classifier":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage("```go\nfunc main() {}\n```")

    check storage.attributesFor("func").foregroundColor ==
      style.syntaxTokenColors[stcKeyword]

  test "resumable Matter matches whole-source Unicode and multiline classification":
    let source = "#[\r\n" & "é 😀 comment\r\n".repeat(150) & "]#\r\nlet tail = 42"
    var
      cache: MatterGrammarCache
      job = cache.initMatterHighlightJob(source, "nim")
      spans: seq[SyntaxTokenSpan]
      frontier, batches: int
      finished: bool
    while not finished:
      let batch = job.nextMatterHighlightBatch()
      check int(batch.range.location) == frontier
      check batch.range.length > 0
      spans.add batch.spans
      frontier = batch.range.maxIndex
      finished = batch.completed
      inc batches
    check batches >= 3
    check frontier == source.runeLen
    let expected = matterSyntaxHighlighter(source, "nim")
    for index in 0 ..< source.runeLen:
      check spans.syntaxTokenAt(index) == expected.syntaxTokenAt(index)

  test "a Matter job retains its grammar after its cache is released":
    proc startJob(): MatterHighlightJob =
      var cache: MatterGrammarCache
      cache.initMatterHighlightJob("#[\né 😀\n]#\nlet value = 42", "nim")

    var job = startJob()
    var spans: seq[SyntaxTokenSpan]
    var finished: bool
    while not finished:
      let batch = job.nextMatterHighlightBatch()
      spans.add batch.spans
      finished = batch.completed
    check spans.syntaxTokenAt(3) == stcComment
    check spans.syntaxTokenAt(10) == stcKeyword

  test "Markdown displays code before streaming colors and preserves its storage":
    let
      style = initMarkdownStyle()
      code = "#[\n" & "é 😀 comment\n".repeat(150) & "]#\nlet tail = 42"
      source =
        "# Visible first\n\n```nim\n" & code & "\n```\n\n> > ```nim\n> > " &
        code.replace("\n", "\n> > ") & "\n> > ```"
      view = newMarkdownView(source)
      spy = MarkdownParseCompletionSpy()
      deadline = getMonoTime() + initDuration(seconds = 60)
    view.connect(markdownDidFinishParsing, spy, rememberMarkdownParseCompletion)
    while view.textStorage().len == 0 and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      if view.textStorage().len == 0:
        sleep(1)
    require view.textStorage().len > 0
    require view.isMarkdownParsing()
    check spy.completions == 0
    let storage = view.textStorage()
    let manager = view.textView().layoutManager()
    manager.usesBackgroundLayout = false
    let layoutSource = manager.glyphArrangementResource()[].sourceRunes
    check storage.attributesFor("let tail").foregroundColor == style.codeColor
    view.textView().selectedRange = initTextRange(0, 7)
    require view.waitForMarkdownParsing(60_000)
    check spy.completions == 1
    check view.textStorage() == storage
    check manager.hasValidLayout()
    check manager.glyphArrangementResource()[].sourceRunes.sameUtf8Runes(layoutSource)
    check view.textView().selectedRange == initTextRange(0, 7)
    check storage.attributesFor("let tail").foregroundColor ==
      style.syntaxTokenColors[stcKeyword]
    check storage.attributesFor("é 😀 comment").foregroundColor ==
      style.syntaxTokenColors[stcComment]
    let
      rendered = storage.stringValue()
      quotedKeyword = rendered[0 ..< rendered.rfind("let tail")].runeLen
    check storage.attributesAt(quotedKeyword).paragraphStyle.headIndent >
      storage.attributesFor("let tail").paragraphStyle.headIndent
    check storage.attributesAt(quotedKeyword).foregroundColor ==
      style.syntaxTokenColors[stcKeyword]

  test "streamed Markdown colors preserve embedded storage and horizontal scrolling":
    let
      code = "let payload = \"" & "abcdefghij".repeat(6) & "\"\n"
      view = newMarkdownView(
        "```nim\n" & code.repeat(160) & "```", frame = rect(0, 0, 240, 240)
      )
      deadline = getMonoTime() + initDuration(seconds = 60)
    while view.textStorage().len == 0 and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      if view.textStorage().len == 0:
        sleep(1)
    require view.textStorage().len > 0
    require view.isMarkdownParsing()
    # Build layout without polling colors so the embedded presentation exists
    # before the first batch is applied.
    view.textView().layoutManager().usesBackgroundLayout = false
    discard buildRenders(view)
    view.layoutSubtreeIfNeeded()
    let scrolls = view.codeBlockScrollViews()
    require scrolls.len == 1
    let
      scroll = scrolls[0]
      embedded = TextView(scroll.documentView()).textStorage()
    scroll.contentOffset = initPoint(scroll.maximumContentOffset().x, 0)
    let offset = scroll.contentOffset()
    require offset.x > 0
    require view.waitForMarkdownParsing(60_000)
    discard buildRenders(view)
    require view.codeBlockScrollViews().len == 1
    check view.codeBlockScrollViews()[0] == scroll
    check TextView(scroll.documentView()).textStorage() == embedded
    check scroll.contentOffset() == offset
    check embedded.attributesFor("let payload").foregroundColor ==
      view.markdownStyle.syntaxTokenColors[stcKeyword]

  test "a theme change during streaming uses cached spans and the new palette":
    let view = newMarkdownView("```nim\n" & "let item = 1\n".repeat(256) & "```")
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while view.textStorage().len == 0 and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      if view.textStorage().len == 0:
        sleep(1)
    require view.textStorage().len > 0
    require view.isMarkdownParsing()
    var style = view.markdownStyle
    style.syntaxTokenColors[stcKeyword] = color(0.13, 0.71, 0.29, 1.0)
    view.markdownStyle = style
    require view.waitForMarkdownParsing(60_000)
    check view.textStorage().attributesFor("let item").foregroundColor ==
      style.syntaxTokenColors[stcKeyword]
    let last = view.textStorage().len - "let item = 1".runeLen
    check view.textStorage().attributesAt(last).foregroundColor ==
      style.syntaxTokenColors[stcKeyword]

  test "Markdown cancels streamed colors when source or classifier changes":
    let view = newMarkdownView("```nim\n" & "let old = 1\n".repeat(256) & "```")
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while view.textStorage().len == 0 and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      if view.textStorage().len == 0:
        sleep(1)
    require view.textStorage().len > 0
    require view.isMarkdownParsing()
    view.markdown = "# Replacement\n\n```nim\nlet fresh = 2\n```"
    view.syntaxHighlighter = nil
    require view.waitForMarkdownParsing(60_000)
    check view.textStorage().stringValue() == "Replacement\n\nlet fresh = 2"
    check view.textStorage().attributesFor("let fresh").foregroundColor ==
      view.markdownStyle.codeColor

  test "repeated nested code blocks retain correct colors across rerenders":
    let source = """
# First

```nim
let shared = 1
```

> ```nim
> let shared = 1
> ```

- ```nim
  let shared = 1
  ```

# Folded

```go
let shared = 1
```
"""
    let view = newMarkdownView(source)
    require view.waitForMarkdownParsing(60_000)

    proc codeColors(): seq[Color] =
      let rendered = view.textStorage().stringValue()
      var offset = 0
      while offset < rendered.runeLen:
        let found = rendered.runeSubStr(offset).runeIndexOf("let shared")
        if found < 0:
          break
        offset += found
        result.add view.textStorage().attributesAt(offset).foregroundColor
        offset += "let shared".runeLen

    var style = view.markdownStyle()
    let originalColors = codeColors()
    require originalColors.len == 4
    for index in 0 .. 2:
      check originalColors[index] == style.syntaxTokenColors[stcKeyword]
    check originalColors[3] != style.syntaxTokenColors[stcKeyword]

    let folded = view.markdownHeadingDisclosure("Folded")
    require not folded.isNil
    require folded.accessibilityPerformAction(AccessibilityActionCollapse)
    require view.waitForMarkdownRendering(60_000)
    check codeColors().len == 3
    style.syntaxTokenColors[stcKeyword] = color(0.17, 0.62, 0.29, 1)
    view.markdownStyle = style
    require view.waitForMarkdownRendering(60_000)
    require folded.accessibilityPerformAction(AccessibilityActionExpand)
    require view.waitForMarkdownRendering(60_000)
    let restoredColors = codeColors()
    require restoredColors.len == 4
    for index in 0 .. 2:
      check restoredColors[index] == style.syntaxTokenColors[stcKeyword]
    check restoredColors[3] != style.syntaxTokenColors[stcKeyword]

    var calls: seq[string]
    view.syntaxHighlighter = proc(source, language: string): seq[SyntaxTokenSpan] =
      calls.add language
    require view.waitForMarkdownParsing(60_000)
    check calls.count("nim") == 3
    check calls.count("go") == 1

  test "Markdown viewer receives Matter colors from its parse worker":
    let view = newMarkdownView("```nim\nlet obsolete = 1\n```")
    view.markdown = "```go\nfunc main() {}\n```"
    require view.waitForMarkdownParsing()
    check view.markdownParseWorkerThreadId() != getThreadId()
    check view.markdownParseError() == ""
    check "obsolete" notin view.textStorage().stringValue()
    check view.textStorage().attributesFor("func").foregroundColor ==
      view.markdownStyle().syntaxTokenColors[stcKeyword]
    var style = view.markdownStyle()
    style.syntaxTokenColors[stcKeyword] = color(0.2, 0.6, 0.3, 1)
    view.markdownStyle = style
    require view.waitForMarkdownParsing()
    check view.textStorage().attributesFor("func").foregroundColor ==
      style.syntaxTokenColors[stcKeyword]
    var customThreadId = 0
    view.syntaxHighlighter = proc(source, language: string): seq[SyntaxTokenSpan] =
      customThreadId = getThreadId()
    require view.waitForMarkdownParsing()
    check customThreadId == getThreadId()
    view.syntaxHighlighter = matterSyntaxHighlighter
    require view.waitForMarkdownParsing()
    check view.textStorage().attributesFor("func").foregroundColor ==
      style.syntaxTokenColors[stcKeyword]

  test "unknown fenced languages retain the ordinary code color":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
```not-a-language
mystery value
```
"""
      )

    check storage.attributesFor("mystery").foregroundColor == style.codeColor

  test "fenced and indented code blocks render outlined background panels":
    var style = initMarkdownStyle()
    style.codeBlockStyle = MarkdownBlockStyle(
      backgroundColor: color(0.14, 0.22, 0.32, 0.94),
      outlineColor: color(0.52, 0.66, 0.82, 1.0),
      outlineWidth: 2.0'f32,
      cornerRadius: 9.0'f32,
      padding: insets(7.0'f32, 10.0'f32),
    )
    let source = """
Before `inline`.

```nim
echo "fenced"
```

    echo "indented"
"""
    let view = newMarkdownView(source, frame = rect(0, 0, 520, 320), style = style)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    check view.markdownParseError() == ""
    let
      storage = view.textStorage()
      renders = buildRenders(view)

    check storage.attributesFor("inline").backgroundColor.a == 0.0'f32
    check storage.attributesFor("echo \"fenced\"").backgroundColor ==
      style.codeBlockStyle.backgroundColor
    check storage.attributesFor("echo \"indented\"").backgroundColor ==
      style.codeBlockStyle.backgroundColor
    require DefaultDrawLevel in renders

    var panelCount = 0
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == style.codeBlockStyle.backgroundColor.rgba:
        inc panelCount
        check node.stroke.weight == style.codeBlockStyle.outlineWidth
        check node.stroke.fill.kind == flColor
        check node.stroke.fill.color == style.codeBlockStyle.outlineColor.rgba
        check node.corners[dcTopLeft] == 9'u16
        check node.screenBox.w > 20.0'f32
        check node.screenBox.h > 20.0'f32
    check panelCount == 2

  test "selecting text retains unchanged Markdown underlays":
    let
      root = newView(frame = rect(0, 0, 520, 320))
      view = newMarkdownView(
        "Before.\n\n```nim\necho \"selected\"\n```", frame = rect(0, 0, 520, 320)
      )
    root.addSubview(view)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    root.layoutSubtreeIfNeeded()
    discard root.buildRenderScene()

    view.textView().selectedRange = initTextRange(0, 6)
    discard root.buildRenderScene()

  test "large documents retain only buffered visible text lines":
    var source: string
    for index in 0 ..< 240:
      source.add &"paragraph {index:03}\n\n"
    let view = newMarkdownView(source, frame = rect(0, 0, 360, 180))
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()

    let
      scene = view.buildRenderScene()
      totalLines = view.textView().layoutManager().lineCount()
    var firstRendered: seq[string]
    for node in scene.materialize()[DefaultDrawLevel].nodes:
      if node.kind == nkText:
        var text: string
        for glyphIndex in 0 ..< node.textLayout.glyphCount():
          text.add node.textLayout.displayRune(glyphIndex)
        firstRendered.add text

    check totalLines > 200
    check firstRendered.len < totalLines div 3
    check firstRendered.join().contains("paragraph 000")
    check not firstRendered.join().contains("paragraph 239")

    view.scrollView().contentOffset = view.scrollView().maximumContentOffset()
    discard view.buildRenderScene()
    var lastRendered: seq[string]
    for node in scene.materialize()[DefaultDrawLevel].nodes:
      if node.kind == nkText:
        var text: string
        for glyphIndex in 0 ..< node.textLayout.glyphCount():
          text.add node.textLayout.displayRune(glyphIndex)
        lastRendered.add text

    check lastRendered.len < totalLines div 3
    check not lastRendered.join().contains("paragraph 000")
    check lastRendered.join().contains("paragraph 239")

    view.textView().selectedRange = initTextRange(0, view.textStorage().len)
    discard view.buildRenderScene()
    var selectionRectCount = 0
    for node in scene.materialize()[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == view.selectionColor().rgba:
        inc selectionRectCount
    check selectionRectCount < totalLines div 3

  test "whole-document rendering keeps offscreen text and embedded views across jumps":
    let
      source =
        "First paragraph.\n\n" & "More prose.\n\n".repeat(80) &
        "![Photo](img1.png)\n\n| Key | Value |\n| --- | --- |\n| LastCell | 42 |\n\n" &
        "```nim\necho \"" & "wide ".repeat(40) & "\"\n```\n\nFinal paragraph."
      view = newMarkdownView(
        source, frame = rect(0, 0, 420, 200), imageBasePath = TestImagePath.parentDir
      )
      scroll = view.scrollView()
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let scene = view.buildRenderScene()
    check not view.rendersEntireDocument()
    check view.markdownTableGridCellsForTest().len == 0
    check view.codeBlockScrollViews().len == 0

    # Switch while a scroll prefetch is queued. It must not evict the new views.
    scroll.contentOffset = initPoint(0, scroll.viewportSize().height * 0.75'f32)
    view.rendersEntireDocument = true
    require view.waitForMarkdownLayout()
    discard view.buildRenderScene()
    let
      cells = view.markdownTableGridCellsForTest()
      code = view.codeBlockScrollViews()
      document = view.textView().renderViewId()
      captured = scene.viewCaptureGeneration(document)
    require cells.len == 4
    require code.len == 1
    check code[0].visibleRect().isEmpty
    var
      text: string
      images = 0
    for node in scene.materialize()[DefaultDrawLevel].nodes:
      if node.kind == nkImage:
        inc images
      elif node.kind == nkText:
        for glyphIndex in 0 ..< node.textLayout.glyphCount():
          text.add node.textLayout.displayRune(glyphIndex)
    check images == 1
    check "First paragraph." in text
    check "Final paragraph." in text
    check text.count("LastCell") == 1

    for offset in [scroll.maximumContentOffset(), initPoint(0, 0)]:
      scroll.contentOffset = offset
      discard view.buildRenderScene()
      check scene.viewCaptureGeneration(document) == captured
      check view.markdownTableGridCellsForTest() == cells
      check view.codeBlockScrollViews() == code

    view.rendersEntireDocument = false
    require view.waitForMarkdownLayout()
    discard view.buildRenderScene()
    check view.markdownTableGridCellsForTest().len == 0
    check view.codeBlockScrollViews().len == 0

  test "small scrolls reuse buffered lines until cumulative movement leaves the buffer":
    let
      view =
        newMarkdownView("One paragraph.\n\n".repeat(120), frame = rect(0, 0, 360, 180))
      scroll = view.scrollView()
    require view.waitForMarkdownParsing()
    discard view.buildRenderScene()
    require view.waitForMarkdownLayout()
    let
      scene = view.buildRenderScene()
      document = view.textView().renderViewId()
      captured = scene.viewCaptureGeneration(document)
      height = scroll.viewportSize().height
    for step in 1 .. 3:
      let y = height * step.float32 / 4
      scroll.contentOffset = initPoint(0, y)
      discard view.buildRenderScene()
      check scroll.contentOffset.y == y
      check scene.viewCaptureGeneration(document) == captured

    # Compare against the original draw, even when each step is small.
    scroll.contentOffset = initPoint(0, height * 1.25)
    discard view.buildRenderScene()
    check scene.viewCaptureGeneration(document) > captured

  test "tall documents refresh at the edge of the drawn padding":
    let
      view =
        newMarkdownView("One paragraph.\n\n".repeat(240), frame = rect(0, 0, 720, 960))
      scroll = view.scrollView()
    require view.waitForMarkdownParsing()
    discard view.buildRenderScene()
    require view.waitForMarkdownLayout()
    let
      scene = view.buildRenderScene()
      document = view.textView().renderViewId()
      captured = scene.viewCaptureGeneration(document)
    require scroll.viewportSize().height > 720
    scroll.contentOffset = initPoint(0, 360)
    discard view.buildRenderScene()
    check scene.viewCaptureGeneration(document) == captured
    # The next line must be ready even though we moved less than one screen.
    scroll.contentOffset = initPoint(0, 361)
    discard view.buildRenderScene()
    check scene.viewCaptureGeneration(document) > captured

  test "scrolling retains line colors and applies display-only edits":
    let
      view = newMarkdownView(
        "First line\n\n" & "Another paragraph.\n\n".repeat(80),
        frame = rect(0, 0, 360, 180),
      )
      scroll = view.scrollView()
    require view.waitForMarkdownParsing()
    discard view.buildRenderScene()
    require view.waitForMarkdownLayout()

    proc firstLineFill(): Fill =
      for node in view.buildRenders()[DefaultDrawLevel].nodes:
        if node.kind == nkText:
          return node.textLayout.spanColors[0]
      raise newException(AssertionDefect, "expected the first text line to render")

    let initialFill = firstLineFill()
    scroll.contentOffset = initPoint(0, 12)
    check firstLineFill() == initialFill

    let storage = view.textStorage()
    var attributes = storage.attributesAt(0)
    attributes.foregroundColor = color(0.8, 0.2, 0.4, 1.0)
    storage.setAttributes(initTextRange(0, "First line".len), attributes)
    let updatedFill = fill(attributes.foregroundColor.rgba)
    check updatedFill != initialFill
    check firstLineFill() == updatedFill
    scroll.contentOffset = initPoint(0, 24)
    check firstLineFill() == updatedFill

  test "a range tint preserves mixed colors and follows live highlighting without reflow":
    let view = newMarkdownView("üser reply", frame = rect(0, 0, 360, 180))
    require view.waitForMarkdownParsing()
    discard view.buildRenderScene()
    require view.waitForMarkdownLayout()
    let
      text = view.textView()
      storage = view.textStorage()
      manager = text.layoutManager()
      layout = manager.glyphArrangementResource()
      reply = initTextRange(5, 5)
      suffix = initTextRange(7, 3)
    proc lineColors(): seq[ColorRGBA] =
      for node in view.buildRenders()[DefaultDrawLevel].nodes:
        if node.kind == nkText:
          for span in node.textLayout.spanColors:
            result.add span.color
          break

    var attributes = storage.attributesAt(0)
    attributes.foregroundColor = color(0.8, 0.4, 0.2, 1)
    storage.setAttributes(initTextRange(0, 10), attributes)
    let original = attributes.foregroundColor.rgba
    require lineColors() == @[original]
    text.setTextTint(reply, color(1, 1, 1, 0))
    check lineColors() == @[original, color(0.8, 0.4, 0.2, 0).rgba]
    text.setTextTint(reply, color(0.5, 1, 0.25, 0.5))
    let tinted = color(0.4, 0.4, 0.05, 0.5).rgba
    check lineColors() == @[original, tinted]
    check storage.attributesAt(5).foregroundColor.rgba == original

    # A syntax worker can supply another foreground while the fade is running.
    attributes.foregroundColor = color(0.2, 0.6, 0.8, 0.5)
    storage.setAttributes(suffix, attributes)
    check lineColors() == @[original, tinted, color(0.1, 0.6, 0.2, 0.25).rgba]
    text.clearTextTint()
    check lineColors() == @[original, attributes.foregroundColor.rgba]
    check unsafeAddr(manager.glyphArrangementResource().unsafeGet()) ==
      unsafeAddr(layout.unsafeGet())

  test "fitting code blocks do not allocate embedded text views":
    let view =
      newMarkdownView("```nim\nlet count = 42\n```", frame = rect(0, 0, 600, 240))
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard view.buildRenderScene()
    check view.codeBlockScrollViews(includeHidden = true).len == 0
    view.frame = rect(0, 0, 120, 240)
    view.layoutSubtreeIfNeeded()
    discard view.buildRenderScene()
    check view.codeBlockScrollViews().len == 1
    view.frame = rect(0, 0, 600, 240)
    view.layoutSubtreeIfNeeded()
    discard view.buildRenderScene()
    check view.codeBlockScrollViews(includeHidden = true).len == 0

  test "a scroll submits the existing code views before prefetching one strip":
    let
      source = ("```text\n" & "wide code ".repeat(20) & "\n```\n\n").repeat(60)
      view = newMarkdownView(source, frame = rect(0, 0, 320, 640))
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard view.buildRenderScene()
    let
      initial = view.codeBlockScrollViews()
      height = view.scrollView().viewportSize().height
    require initial.len > 0
    view.scrollView().contentOffset = initPoint(0, height * 0.75'f32)
    discard view.buildRenderScene()
    check view.codeBlockScrollViews() == initial

    discard drainMainThreadWork()
    view.layoutSubtreeIfNeeded()
    let mounted = view.codeBlockScrollViews()
    require mounted.len > initial.len
    for index in initial.len ..< mounted.len:
      let frame = mounted[index].frame()
      check frame.minY > view.textView().visibleRect().maxY
      check frame.minY < height * 2.5'f32

  test "offscreen code and table scroll views are created near the viewport":
    let source =
      "introductory paragraph\n\n".repeat(160) & "```text\n" & "wide code ".repeat(80) &
      "\n```\n\n" & "| A | B | C | D | E | F | G | H | I | J | K | L |\n" &
      "| - | - | - | - | - | - | - | - | - | - | - | - |\n" &
      "| CPU | CPU | CPU | CPU | CPU | CPU | CPU | CPU | CPU | CPU | CPU | CPU |"
    let view = newMarkdownView(source, frame = rect(0, 0, 300, 180))
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard view.buildRenderScene()

    check view.codeBlockScrollViews(includeHidden = true).len == 0
    check view.tableScrollViews().len == 0

    # A jump must not wait for an earlier speculative batch to drain.
    let scroll = view.scrollView()
    scroll.contentOffset = initPoint(0, scroll.viewportSize().height * 0.75'f32)
    scroll.contentOffset = scroll.maximumContentOffset()
    discard view.buildRenderScene()

    check view.codeBlockScrollViews(includeHidden = true).len == 1
    check view.tableScrollViews().len == 1

  test "code block panels in ordered lists do not overlap item labels":
    var style = initMarkdownStyle()
    style.codeBlockStyle.padding = insets(7.0'f32, 10.0'f32)
    let source = """
1. Install dependencies:

   ```bash
   atlas install
   ```

2. Build:

   ```bash
   nim build
   ```

3. Run tests:

   ```bash
   nim test
   ```
"""
    let view = newMarkdownView(source, frame = rect(0, 0, 520, 480), style = style)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let renders = buildRenders(view)
    require DefaultDrawLevel in renders

    var panelFrames: seq[Rect]
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == style.codeBlockStyle.backgroundColor.rgba:
        panelFrames.add rect(
          node.screenBox.x, node.screenBox.y, node.screenBox.w, node.screenBox.h
        )
    panelFrames.sort(
      proc(left, right: Rect): int =
        cmp(left.minY, right.minY)
    )
    require panelFrames.len == 3

    let storage = view.textStorage()
    proc renderedTextFrame(text: string): Rect =
      let index = storage.stringValue().runeIndexOf(text)
      require index >= 0
      for selectionRect in view.textView().selectionRects(
        initTextRange(index, text.runeLen)
      ):
        if result.isEmpty:
          result = selectionRect
        else:
          result = result.union(selectionRect)

    let labels = ["Install dependencies:", "Build:", "Run tests:"]
    for index, label in labels:
      let labelFrame = renderedTextFrame(label)
      check panelFrames[index].minY >= labelFrame.maxY
      if index < labels.high:
        let nextLabelFrame = renderedTextFrame(labels[index + 1])
        check nextLabelFrame.minY >= panelFrames[index].maxY

  test "wide fenced and indented code blocks scroll within the Markdown document":
    let
      longLine = "let payload = \"" & "abcdefghij".repeat(18) & "\""
      style = initMarkdownStyle()
      source =
        "A prose paragraph that should wrap to the Markdown viewport while code " &
        "blocks below retain their source lines. ".repeat(3) & "\n\n```nim\n" & longLine &
        "\n```\n\nBetween blocks.\n\n    " & longLine
      view = newMarkdownView(source, frame = rect(0, 0, 320, 320), style = style)
    require view.waitForMarkdownParsing()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()

    let
      codeScrollViews = view.codeBlockScrollViews()
      rendered = view.textStorage().stringValue()
      codeStart = rendered.runeIndexOf(longLine)
      paragraphStop = rendered.runeIndexOf("\n\n")
    require codeScrollViews.len == 2
    require codeStart >= 0
    require paragraphStop > 0
    for codeScrollView in codeScrollViews:
      check codeScrollView.hasHorizontalScroller
      check codeScrollView.maximumContentOffset().x > 0.0'f32
      let expectedRightEdge =
        view.textView().bounds().maxX - style.codeBlockStyle.outlineWidth
      check abs(codeScrollView.frame().maxX - expectedRightEdge) <= 0.001'f32
      let
        codeTextView = TextView(codeScrollView.documentView())
        localCodeRect =
          codeTextView.textRangeRect(initTextRange(0, codeTextView.textStorage().len))
      check localCodeRect.maxY <= codeScrollView.viewportSize().height + 0.001'f32
    check view.scrollView().maximumContentOffset().x == 0.0'f32
    let
      sourceCodeAttributes = view.textStorage().attributesFor("payload")
      localCodeAttributes = TextView(codeScrollViews[0].documentView())
        .textStorage()
        .attributesFor("payload")
    check localCodeAttributes == sourceCodeAttributes

    let
      paragraphRects = view.textView().selectionRects(initTextRange(0, paragraphStop))
      codeRects =
        view.textView().selectionRects(initTextRange(codeStart, longLine.runeLen))
      viewportWidth = view.scrollView().viewportSize().width
    check paragraphRects.len > 1
    for rect in paragraphRects:
      check rect.maxX <= viewportWidth + 0.001'f32
    check codeRects.len == 1
    check codeRects[0].maxX > viewportWidth

    codeScrollViews[0].contentOffset =
      initPoint(codeScrollViews[0].maximumContentOffset().x, 0.0'f32)
    check codeScrollViews[0].contentOffset().x > 0.0'f32
    check codeScrollViews[1].contentOffset().x == 0.0'f32
    check view.scrollView().contentOffset().x == 0.0'f32

    var fittingWidth = 0.0'f32
    for codeScrollView in codeScrollViews:
      fittingWidth = max(fittingWidth, codeScrollView.documentSize().width)
    view.frame = rect(0, 0, fittingWidth + 100.0'f32, 320)
    view.layoutSubtreeIfNeeded()

    check view.codeBlockScrollViews(includeHidden = true).len == 0

  test "raw inline and block HTML remain inert and visibly muted":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
Press <kbd>Enter</kbd>.

<section>literal block</section>
"""
      )
      rendered = storage.stringValue()

    check rendered == "Press <kbd>Enter</kbd>.\n\n<section>literal block</section>"
    check storage.attributesFor("<kbd>").foregroundColor == style.mutedColor
    check storage.attributesFor("<kbd>").fontName == style.codeFontName
    check storage.attributesFor("<section>").foregroundColor == style.mutedColor

  test "GFM tables render headers, body cells, escaped pipes, and inline styles":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        """
| Left | Center | Right |
| :--- | :----: | ----: |
| **bold** | `code` | [link](https://example.test) |
| a \| pipe | middle | tail |
"""
      )
      rendered = storage.stringValue()
      header = storage.attributesFor("Left")
      bold = storage.attributesFor("bold")

    # Cells that fit on one line are placed by tab stops in the body font.
    check rendered.contains("Left\t│\tCenter\t│\tRight\t\n─")
    check rendered.contains("bold\t│\tcode\t│\tlink\t")
    check rendered.contains("a | pipe\t│\tmiddle\t│\ttail\t")
    let stops = storage.attributesFor("tail").paragraphStyle.tabStops
    check stops.len == 5
    check stops[1].alignment == taCenter
    check stops[3].alignment == taRight
    check header.fontName == style.strongFontName
    check header.foregroundColor == style.headingColor
    check header.underlineStyle == tldsNone
    check bold.fontName == style.strongFontName
    check bold.foregroundColor == style.strongColor
    check storage.attributesFor("code").fontName == style.codeFontName
    check storage.attributesFor("link").link == "https://example.test"
    check storage.attributesFor("│").foregroundColor == style.ruleColor

  test "GFM table columns line up at measured positions in the body font":
    let view = newMarkdownView(
      "| Name | Qty | Price |\n|:--|:-:|--:|\n" &
        "| Apple | 1 | $1.50 |\n| Watermelon | 12 | $10.25 |\n| Fig | 300 | $0.10 |\n",
      frame = rect(0, 0, 640, 320),
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let cells = view.markdownTableGridCellsForTest()
    require cells.len == 12
    proc cell(index: int): Rect =
      let textView = cells[index]
      textView.rectToView(
        textView.textRangeRect(initTextRange(0, textView.textStorage().len)), view
      )

    let
      first = cell(0)
      middle = cell(1)
      last = cell(2)
    for row in 1 .. 3:
      let quantity = cell(3 * row + 1)
      check abs(cell(3 * row).minX - first.minX) <= 0.5
      check abs(quantity.minX + quantity.maxX - middle.minX - middle.maxX) <= 1.0
      check abs(cell(3 * row + 2).maxX - last.maxX) <= 0.5
    # Columns never overlap: the widest name still ends before the next column.
    check cell(6).maxX < cell(7).minX

  test "document selections follow the aligned glyphs of Markdown table cells":
    let view = newMarkdownView(
      "Prose before the table.\n\n| Metric name | Numeric result |\n|--|--:|\n" &
        "| Réponse | 85.4 ms |\n| Another measurement | 103.22 ms |\n\nAfter.",
      frame = rect(0, 0, 640, 400),
    )
    var tint = color(0.13, 0.57, 0.34, 0.45)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let cells = view.markdownTableGridCellsForTest()
    require cells.len == 6
    let textView = view.textView()
    textView.selectionColor = tint

    proc selectionBands(): seq[Rect] =
      let list = view.buildRenders()[DefaultDrawLevel]
      for index, node in list.nodes:
        if node.kind == nkRectangle and node.fill.kind == flColor and
            node.fill.color == tint.rgba:
          result.add list.translatedRenderRect(index)

    let rendered = textView.textStorage().stringValue()
    let start = rendered.runeIndexOf("85.4")
    require start >= 0
    textView.selectedRange = initTextRange(start + 1, 3)
    check textView.selectedText() == "5.4"
    let
      expected = cells[3].selectionRects(initTextRange(1, 3))
      actual = selectionBands()
    require expected.len == 1
    require actual.len == 1
    let expectedFrame = cells[3].rectToView(expected[0], view)
    check abs(actual[0].minX - expectedFrame.minX) <= 0.5
    check abs(actual[0].minY - expectedFrame.minY) <= 0.5
    check abs(actual[0].maxX - expectedFrame.maxX) <= 0.5
    check cells[3].selectedRange().length == 0
    tint = color(0.31, 0.24, 0.87, 0.5)
    textView.selectionColor = tint
    check selectionBands() == actual

    textView.selectedRange = initTextRange(0, 5)
    let prose = selectionBands()
    require prose.len == 1
    check prose[0].maxY < actual[0].minY
    textView.selectedRange = initTextRange(0, 0)
    check selectionBands().len == 0

  test "GFM table Unicode styling and attachments survive cell wrapping":
    let image = newImageResourceFromFile(TestImagePath)
    let loader: MarkdownImageLoader = proc(url: string): ImageResource =
      image
    let view = newMarkdownView(
      "| Name | Details |\n| --- | --- |\n" &
        "| café 😀 | [linked Ω](https://example.test) ![Alt](asset:logo) |",
      frame = rect(0, 0, 320, 240),
      imageLoader = loader,
    )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    let storage = view.textStorage()
    check storage.stringValue().contains("café 😀")
    check storage.attributesFor("linked Ω").link == "https://example.test"
    var attachments = 0
    for run in storage.runs:
      if run.attributes.hasAttachment:
        inc attachments
        check run.attributes.attachment.identifier == "markdown-image:asset:logo"
    check attachments == 1
    let renders = buildRenders(view)
    require DefaultDrawLevel in renders
    var images = 0
    for node in renders[DefaultDrawLevel].nodes:
      if node.kind == nkImage:
        inc images
    check images == 1

  test "GFM tables share bounded columns and wrap long cells":
    let
      storage = markdownTextStorage(
        """
| Mode | Shortcut | Notes |
| :--- | :------: | ----: |
| Normal | Ctrl+Shift+P | Opens the command palette and keeps this deliberately long explanation inside the visible Markdown viewport instead of extending the document horizontally. |
"""
      )
      lines = storage.stringValue().splitLines()
      tableWidth = lines[0].runeLen
    var foundContinuation = false

    check lines.len > 4
    check tableWidth <= 100
    for line in lines:
      check line.runeLen == tableWidth
      let cells = line.split(" │ ")
      if cells.len == 3 and cells[0].strip().len == 0 and cells[1].strip().len == 0 and
          cells[2].strip().len > 0:
        foundContinuation = true
    check foundContinuation

  test "GFM table wrapping preserves short phrases and whole words":
    # Force the wrapping grid even when the body font has narrow glyphs.
    let
      longWord = "uninterrupted_identifier_".repeat(8)
      source = "| Metric | Value |\n| - | - |\n| CPU p95 | " & longWord & " |"
      lines = markdownTextStorage(source).stringValue().splitLines()

    require lines.len == 3
    check lines[0].runeLen == lines[2].runeLen
    check lines[2] == "CPU p95 │ " & longWord

  test "GFM tables use a smaller font than Markdown body text":
    let
      style = initMarkdownStyle()
      storage = markdownTextStorage(
        "Body prose.\n\n| Metric | Value |\n| - | - |\n| CPU p95 | 42 ms |",
        style = style,
      )

    check storage.attributesFor("Body prose").fontSize == style.bodyFontSize
    let tableSize = storage.attributesFor("CPU p95").fontSize
    check tableSize > 0
    check tableSize < style.bodyFontSize
    check storage.attributesFor("Metric").fontSize == tableSize

  test "wide GFM tables scroll independently while the Markdown document fits":
    let
      link = "https://example.test/table"
      source =
        "A deliberately long paragraph that should continue to use wrapped text " &
        "layout even when the table below needs horizontal overflow. ".repeat(4) & "\n\n" &
        "| [A](" & link & ") | B | C | D | E | F | G | H |\n" &
        "| - | - | - | - | - | - | - | - |\n" &
        "| CPU p95 | CPU p95 | CPU p95 | CPU p95 | CPU p95 | CPU p95 | " &
        "CPU p95 | CPU p95 |\n" &
        "| memory | memory | memory | memory | memory | memory | memory | memory |"
      view = newMarkdownView(source, frame = rect(0, 0, 300, 240))
      linkSpy = MarkdownLinkSpy()
    discard linkSpy.withProtocol(MarkdownLinkSpyMethods)
    view.textView().delegate = linkSpy
    require view.waitForMarkdownParsing()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()

    check view.wraps
    let
      tableScrollViews = view.tableScrollViews()
      rendered = view.textStorage().stringValue()
      paragraphStop = rendered.runeIndexOf("\n\n")
      tableStart = paragraphStop + 2
      tableLineLength = rendered.runeSubStr(tableStart).runeIndexOf("\n")

    check not view.scrollView().hasHorizontalScroller
    check view.scrollView().maximumContentOffset().x == 0.0'f32
    check view.textView().frame().size.width <=
      view.scrollView().viewportSize().width + 0.001'f32
    require tableScrollViews.len == 1
    let
      tableScrollView = tableScrollViews[0]
      tableTextView = TextView(tableScrollView.documentView())
      linkIndex = tableTextView.textStorage().stringValue().runeIndexOf("A")
    require linkIndex >= 0
    let
      linkRect = tableTextView.characterRect(linkIndex)
      linkY = linkRect.minY + linkRect.size.height / 2
    check tableTextView.linkAtPoint(
      initPoint(linkRect.minX + linkRect.size.width / 2, linkY)
    ).link == link
    check tableTextView.linkAtPoint(initPoint(linkRect.minX - 2, linkY)).link.len == 0
    check tableTextView.openLinkAtIndex(linkIndex)
    check linkSpy.links == @[link]
    check tableScrollView.hasHorizontalScroller
    check tableScrollView.maximumContentOffset().x > 0.0'f32
    check abs(tableScrollView.frame().maxX - view.textView().bounds().maxX) <= 0.001'f32

    tableScrollView.contentOffset =
      initPoint(tableScrollView.maximumContentOffset().x, 0.0'f32)
    check tableScrollView.contentOffset().x > 0.0'f32
    check view.scrollView().contentOffset().x == 0.0'f32

    require paragraphStop > 0
    require tableLineLength > 0
    let
      paragraphRects = view.textView().selectionRects(initTextRange(0, paragraphStop))
      tableRects =
        view.textView().selectionRects(initTextRange(tableStart, tableLineLength))
      viewportWidth = view.scrollView().viewportSize().width
      tableRange = initTextRange(tableStart, rendered.runeLen - tableStart)
      mainTableRect = view.textView().textRangeRect(tableRange)
      localTableRect =
        tableTextView.textRangeRect(initTextRange(0, tableTextView.textStorage().len))

    check tableTextView.textStorage().stringValue() == rendered.runeSubStr(tableStart)
    check tableTextView.textStorage().attributesFor("CPU p95") ==
      view.textStorage().attributesFor("CPU p95")
    let stripe = tableTextView.textStorage().attributesFor("memory").lineBackgroundColor
    require stripe.a > 0
    let tableRenders = tableTextView.buildRenders()
    require DefaultDrawLevel in tableRenders
    var stripeCount = 0
    for node in tableRenders[DefaultDrawLevel].nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == stripe.rgba:
        inc stripeCount
    check stripeCount == 1

    check paragraphRects.len > 1
    for rect in paragraphRects:
      check rect.maxX <= viewportWidth + 0.001'f32
    check tableRects.len == 1
    check tableRects[0].maxX > viewportWidth
    check tableScrollView.frame().origin.y <= mainTableRect.minY + 0.001'f32
    check tableScrollView.frame().origin.y + tableScrollView.viewportSize().height >=
      mainTableRect.maxY - 0.001'f32
    check localTableRect.maxY <= tableScrollView.viewportSize().height + 0.001'f32

    view.markdown = "The replacement document has no table."
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    check view.tableScrollViews().len == 0
    check view.scrollView().maximumContentOffset().x == 0.0'f32

  test "compact GFM tables stay within the Markdown viewport":
    let view = newMarkdownView(
      "| Metric | Value |\n| - | - |\n| CPU | 42% |", frame = rect(0, 0, 420, 200)
    )
    require view.waitForMarkdownParsing()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()

    check view.scrollView().maximumContentOffset().x == 0.0'f32
    check view.tableScrollViews().len == 0

  test "table scroller hides once the resized panel contains the table":
    var
      headers: seq[string]
      dividers: seq[string]
      values: seq[string]
    for index in 0 ..< 20:
      headers.add "Column " & $index
      dividers.add "---"
      values.add "CPU p95"
    let
      source =
        "| " & headers.join(" | ") & " |\n| " & dividers.join(" | ") & " |\n| " &
        values.join(" | ") & " |"
      view = newMarkdownView(source, frame = rect(0, 0, 300, 200))
    require view.waitForMarkdownParsing()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()

    let narrowScrollViews = view.tableScrollViews()
    require narrowScrollViews.len == 1
    require narrowScrollViews[0].maximumContentOffset().x > 0.0'f32
    let fittingWidth = narrowScrollViews[0].documentSize().width + 100.0'f32

    view.frame = rect(0, 0, fittingWidth, 200)
    require view.waitForMarkdownRendering()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()

    for fittingScrollView in view.tableScrollViews():
      check fittingScrollView.maximumContentOffset().x <= 0.001'f32
      check fittingScrollView.horizontalScroller().hidden
      check abs(
        fittingScrollView.frame().size.height -
          fittingScrollView.documentView().frame().size.height
      ) <= 0.001'f32

  test "each overflowing GFM table gets its own horizontal scroll view":
    let
      wideTable =
        "| A | B | C | D | E | F | G | H |\n" & "| - | - | - | - | - | - | - | - |\n" &
        "| CPU p95 | CPU p95 | CPU p95 | CPU p95 | CPU p95 | CPU p95 | " &
        "CPU p95 | CPU p95 |"
      view = newMarkdownView(
        wideTable & "\n\nBetween the tables.\n\n" & wideTable,
        frame = rect(0, 0, 300, 320),
      )
    require view.waitForMarkdownParsing()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()

    let tableScrollViews = view.tableScrollViews()
    require tableScrollViews.len == 2
    for tableScrollView in tableScrollViews:
      check tableScrollView.maximumContentOffset().x > 0.0'f32
    tableScrollViews[0].contentOffset =
      initPoint(tableScrollViews[0].maximumContentOffset().x, 0.0'f32)
    check tableScrollViews[0].contentOffset().x > 0.0'f32
    check tableScrollViews[1].contentOffset().x == 0.0'f32
    check view.scrollView().maximumContentOffset().x == 0.0'f32

  test "GFM tables use most of the viewport before wrapping cells":
    let fontPath = RepositoryRoot / "deps/figdraw/data/HackNerdFont-Regular.ttf"
    require fileExists(fontPath)
    let monospace = initSystemTypeface(fontPath)
    var style = initMarkdownStyle()
    style.codeFontFace = monospace
    style.strongCodeFontFace = monospace
    let
      source = """
| Operation, 100 rows | P0 (ms) | P7 (ms) |
| --- | ---: | ---: |
| Full rebuilt no-op / full direct recomposition | 1.066 | 0.507 |
| Title update (full P0 vs one-row P7 binding) | 1.064 | 0.0086 |
"""
      view = newMarkdownView(source, frame = rect(0, 0, 800, 400), style = style)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownRendering()
    let lines = view.textStorage().stringValue().splitLines()
    require lines.len == 3
    check lines[1].contains("Full rebuilt no-op / full direct recomposition")
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let cells = view.markdownTableGridCellsForTest()
    require cells.len == 9
    check cells[3].layoutManager().lineCount() == 1

  test "GFM table body rows paint alternating stripes within the table width":
    let
      style = initMarkdownStyle()
      view = newMarkdownView(
        "| Name | Value |\n| - | - |\n| first | 1 |\n| second | 2 |\n| third | 3 |",
        frame = rect(0, 0, 480, 300),
        style = style,
      )
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let cells = view.markdownTableGridCellsForTest()
    require cells.len == 8
    var stripe = style.ruleColor
    stripe.a *= 0.20'f32
    let
      firstCell = cells[4].rectToView(cells[4].bounds(), view)
      lastCell = cells[5].rectToView(cells[5].bounds(), view)
      renders = view.buildRenders()
    require DefaultDrawLevel in renders
    let list = renders[DefaultDrawLevel]
    var stripes, rules: seq[Rect]
    for index, node in list.nodes:
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == stripe.rgba:
        stripes.add list.translatedRenderRect(index)
      if node.kind == nkRectangle and node.fill.kind == flColor and
          node.fill.color == style.ruleColor.rgba:
        rules.add list.translatedRenderRect(index)
    require stripes.len == 1
    check abs(stripes[0].minX - firstCell.minX) < 1.0'f32
    check abs(stripes[0].maxX - lastCell.maxX) < 1.0'f32
    check stripes[0].size.width < view.bounds().size.width * 0.5'f32
    check stripes[0].minY <= firstCell.minY
    check stripes[0].maxY >= firstCell.maxY
    require rules.len == 2
    check not rules[0].intersection(rules[1]).isEmpty

  test "GFM tables reflow once the Markdown viewport settles":
    let
      source = """
| Mode | Shortcut | Notes |
| :--- | :------: | :---- |
| Normal | Ctrl+Shift+P | Opens the command palette and keeps a deliberately long explanation constrained to the current Markdown viewport. |
"""
      view = newMarkdownView(source, frame = rect(0, 0, 360, 240))
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let narrowCells = view.markdownTableGridCellsForTest()
    require narrowCells.len == 6
    let narrowLineCount = narrowCells[5].layoutManager().lineCount()
    check narrowLineCount > 1

    # Crosses the first whole-word wrap threshold even with wide fallback fonts.
    view.frame = rect(0, 0, 600, 240)
    require view.isMarkdownRendering()
    view.frame = rect(0, 0, 1_600, 240)
    require view.waitForMarkdownRendering()
    require view.waitForMarkdownLayout()
    view.layoutSubtreeIfNeeded()
    let wideCells = view.markdownTableGridCellsForTest()
    require wideCells.len == 6
    check wideCells[5].layoutManager().lineCount() < narrowLineCount

    view.frame = rect(0, 0, 360, 240)
    require view.isMarkdownRendering()
    discard view.suspendMarkdown()
    check not view.isMarkdownRendering()

  test "CommonMark and GFM configurations select their extension syntax":
    let
      commonMark = initMarkdownParserConfig(mddCommonMark)
      gfm = initMarkdownParserConfig(mddGitHub)
      source = "~~removed~~\n\n| A | B |\n| - | - |\n| 1 | 2 |"
      commonStorage = markdownTextStorage(source, config = commonMark)
      gfmStorage = markdownTextStorage(source, config = gfm)

    check commonStorage.stringValue().contains("~~removed~~")
    check commonStorage.stringValue().contains("| A | B |")
    check not gfmStorage.stringValue().contains("~~removed~~")
    check gfmStorage.stringValue().contains("A\t│\tB\t")

  test "empty and Unicode documents produce valid native text storage":
    let
      style = initMarkdownStyle()
      empty = markdownTextStorage("")
      unicode =
        markdownTextStorage("# Καλημέρα 🌍\n\nПривет **мир**")

    check empty.stringValue() == ""
    check empty.len == 0
    check unicode.stringValue() == "Καλημέρα 🌍\n\nПривет мир"
    check unicode.attributesFor("мир").fontName == style.strongFontName

  test "markdown view is reusable, read-only, selectable, and styleable":
    let view = newMarkdownView("# First", frame = rect(0, 0, 480, 320))
    require view.waitForMarkdownParsing()
    check view.markdownParseError() == ""

    check view.markdown == "# First"
    check not view.editable
    check view.selectable
    check view.richText
    check not view.allowsUndo
    check view.textStorage().stringValue() == "First"
    check view.scrollView().borderType == svbNoBorder

    view.markdown = "## Second"
    require view.waitForMarkdownParsing()
    check view.markdown == "## Second"
    check view.textStorage().stringValue() == "Second"

    var style = view.markdownStyle
    style.documentInsets = insets(12.0)
    style.headingColor = color(0.8, 0.2, 0.3, 1.0)
    view.markdownStyle = style
    require view.waitForMarkdownRendering()

    check view.textInsets == insets(12.0)
    check view.textStorage().attributesAt(0).foregroundColor == style.headingColor

    view.markdownConfig = initMarkdownParserConfig(mddCommonMark)
    view.markdown = "~~literal~~"
    require view.waitForMarkdownParsing()
    check view.textStorage().stringValue() == "~~literal~~"

  test "markdown view keyboard scrolling is smooth, accumulated, and bounded":
    let
      source = (("wide markdown row ".repeat(40)) & "\n\n").repeat(60)
      view = newMarkdownView(source, frame = rect(0, 0, 260, 120))
      window = newWindow("Markdown keyboard scrolling", frame = rect(0, 0, 260, 120))
    view.wraps = false
    window.setContentView(view)
    require view.waitForMarkdownParsing()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    let
      scrollView = view.scrollView()
      lineX = scrollView.lineScroll(laHorizontal)
      lineY = scrollView.lineScroll(laVertical)
      arrowX = lineX * 4.0'f32
      arrowY = lineY * 4.0'f32
      pageY = scrollView.viewportSize().height * 0.25'f32
    require scrollView.maximumContentOffset().x > arrowX * 2.0'f32
    require scrollView.maximumContentOffset().y > arrowY * 8.0'f32 + pageY
    require window.makeFirstResponder(view)

    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord)
    )
    check scrollView.contentOffset().x == 0.0'f32
    check window.animationScheduler().tick(70.ms) == 1
    check scrollView.contentOffset().x > 0.0'f32
    check scrollView.contentOffset().x < arrowX
    check window.dispatchKeyDown(
      KeyEvent(key: keyArrowRight, keyCode: keyArrowRight.ord)
    )
    check window.animationScheduler().tick(140.ms) == 1
    check scrollView.contentOffset().x == arrowX * 2.0'f32
    check window.dispatchKeyDown(KeyEvent(key: keyArrowLeft, keyCode: keyArrowLeft.ord))
    check window.animationScheduler().tick(140.ms) == 1
    check scrollView.contentOffset().x == arrowX

    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check window.animationScheduler().tick(70.ms) == 1
    check scrollView.contentOffset().y > 0.0'f32
    check scrollView.contentOffset().y < arrowY
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check window.animationScheduler().tick(140.ms) == 1
    check scrollView.contentOffset().y == arrowY * 2.0'f32
    check window.dispatchKeyDown(KeyEvent(key: keyArrowUp, keyCode: keyArrowUp.ord))
    check window.animationScheduler().tick(140.ms) == 1
    check scrollView.contentOffset().y == arrowY

    check window.dispatchKeyDown(
      KeyEvent(text: " ", key: keySpace, keyCode: keySpace.ord)
    )
    check window.animationScheduler().tick(140.ms) == 1
    check scrollView.contentOffset().y == arrowY + pageY

    scrollView.contentOffset = scrollView.maximumContentOffset()
    check window.dispatchKeyDown(KeyEvent(key: keyArrowDown, keyCode: keyArrowDown.ord))
    check scrollView.contentOffset() == scrollView.maximumContentOffset()
    scrollView.contentOffset = initPoint(0.0, 0.0)
    check window.dispatchKeyDown(KeyEvent(key: keyArrowUp, keyCode: keyArrowUp.ord))
    check scrollView.contentOffset() == initPoint(0.0, 0.0)

  test "j and k select visible Markdown headings and paragraphs in reading order":
    let
      view = newMarkdownView(
        "# First\n\nΚαλημέρα paragraph.\n\nSecond paragraph.\n\n" &
          "## Nested\n\nNested paragraph.\n\n# Last\n\nLast paragraph.",
        frame = rect(0, 0, 360, 120),
      )
      window = newWindow("Markdown block navigation", frame = rect(0, 0, 360, 120))
    defer:
      window.close()
    window.setContentView(view)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    view.textView().selectedRange = initTextRange(0, 0)
    require window.makeFirstResponder(view.textView())
    for expected in [
      "First", "Καλημέρα paragraph.", "Second paragraph.", "Nested",
      "Nested paragraph.", "Last", "Last paragraph.",
    ]:
      require window.dispatchKeyDown(KeyEvent(text: "j", key: keyJ))
      check view.textView().selectedText() == expected
    check view.scrollView().contentOffset().y > 0
    require window.dispatchKeyDown(KeyEvent(text: "j", key: keyJ, repeated: true))
    check view.textView().selectedText() == "Last paragraph."
    require window.dispatchKeyDown(KeyEvent(text: "k", key: keyK))
    check view.textView().selectedText() == "Last"
    let selection = view.textView().selectedRange()
    check not view.handleMarkdownNavigationKey(
      KeyEvent(key: keyJ, modifiers: {kmControl})
    )
    check view.textView().selectedRange() == selection
    view.textView().selectedRange = initTextRange(
      view.textStorage().stringValue().runeIndexOf("Καλημέρα") + 2, 3
    )
    require window.dispatchKeyDown(KeyEvent(text: "j", key: keyJ))
    check view.textView().selectedText() == "Second paragraph."
    require window.dispatchKeyDown(KeyEvent(text: "k", key: keyK))
    check view.textView().selectedText() == "Καλημέρα paragraph."
    view.textView().selectedRange = initTextRange(0, 0)
    view.scrollView().scrollTo(initPoint(0, 0))
    require window.dispatchKeyDown(KeyEvent(key: keyArrowDown))
    require window.dispatchKeyDown(KeyEvent(text: "j", key: keyJ))
    check window.animationScheduler().tick(140.ms) == 0
    check view.textView().selectedText() == "First"

  test "Enter toggles the selected paragraph section and preserves its heading selection":
    let
      view = newMarkdownView(
        "# First\n\nBody.\n\n## Nested\n\nNested body.\n\n# Last\n\nLast body."
      )
      window = newWindow("Markdown section navigation", frame = rect(0, 0, 360, 180))
    defer:
      window.close()
    window.setContentView(view)
    require view.waitForMarkdownParsing()
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    view.selectedRange = initTextRange(0, 0)
    require window.makeFirstResponder(view)
    for expected in ["First", "Body.", "Nested", "Nested body."]:
      require window.dispatchKeyDown(KeyEvent(text: "j", key: keyJ))
      check view.textView().selectedText() == expected
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    require view.waitForMarkdownRendering()
    check "Nested body." notin view.textStorage().stringValue()
    check "Body." in view.textStorage().stringValue()
    check view.textView().selectedText() == "Nested"
    require window.dispatchKeyDown(KeyEvent(text: "j", key: keyJ))
    check view.textView().selectedText() == "Last"
    require window.dispatchKeyDown(KeyEvent(text: "k", key: keyK))
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    require view.waitForMarkdownRendering()
    check "Nested body." in view.textStorage().stringValue()
    check view.textView().selectedText() == "Nested"
    require window.dispatchKeyDown(KeyEvent(text: "k", key: keyK))
    require window.dispatchKeyDown(KeyEvent(text: "k", key: keyK))
    check view.textView().selectedText() == "First"
    require window.dispatchKeyDown(KeyEvent(key: keyEnter))
    require view.waitForMarkdownRendering()
    check "Nested" notin view.textStorage().stringValue()
    check view.textView().selectedText() == "First"
    require window.dispatchKeyDown(KeyEvent(text: "j", key: keyJ))
    check view.textView().selectedText() == "Last"

  test "Markdown block navigation maps list and quote paragraphs and resets on replacement":
    let view = newMarkdownView(
      "# Header\n\n- one **λ**\n- two\n\n> quoted α\n>\n> second β\n\n" &
        "```nim\nlet skipped = 1\n```\n\n# End"
    )
    require view.waitForMarkdownParsing()
    view.selectedRange = initTextRange(0, 0)
    for expected in ["Header", "one λ", "two", "quoted α", "second β", "End"]:
      require view.handleMarkdownNavigationKey(KeyEvent(key: keyJ))
      check view.textView().selectedText() == expected
    view.markdown = "# Replacement\n\nFresh paragraph."
    require view.handleMarkdownNavigationKey(KeyEvent(key: keyEnter))
    require view.waitForMarkdownParsing()
    view.selectedRange = initTextRange(0, 0)
    require view.handleMarkdownNavigationKey(KeyEvent(key: keyJ))
    check view.textView().selectedText() == "Replacement"
    require view.handleMarkdownNavigationKey(KeyEvent(key: keyJ))
    check view.textView().selectedText() == "Fresh paragraph."

  test "repository README renders and responds to clicks":
    let
      source = readFile(RepositoryReadme)
      constructionStarted = getMonoTime()
      view = newMarkdownView(
        source, frame = rect(0, 0, 760, 540), imageLoader = unavailableMarkdownImage
      )
      constructionElapsed = getMonoTime() - constructionStarted
      parsingStarted = getMonoTime()
    require view.waitForMarkdownParsing(ReadmeAsyncTimeoutMilliseconds)
    check view.markdownParseError() == ""
    let
      parsingElapsed = getMonoTime() - parsingStarted
      parsingChunkCount = view.markdownRenderChunkCount()
      maximumParsingChunk = view.markdownMaximumRenderChunkDuration()
      layoutStarted = getMonoTime()
    require view.waitForMarkdownLayout(ReadmeAsyncTimeoutMilliseconds)
    let
      layoutElapsed = getMonoTime() - layoutStarted
      renderingStarted = getMonoTime()
    discard buildRenders(view)
    let
      renderingElapsed = getMonoTime() - renderingStarted
      textView = view.textView()
      snapshot = textView.layoutManager().layoutSnapshot()
      firstLine = snapshot.lineFragments[0].fragmentRect
      clickPoint = initPoint(
        firstLine.origin.x + 8.0'f32,
        firstLine.origin.y + firstLine.size.height * 0.5'f32,
      )
      clickStarted = getMonoTime()
    check textView.mouseDown(MouseEvent(location: clickPoint, button: mbPrimary))
    check textView.mouseUp(MouseEvent(location: clickPoint, button: mbPrimary))
    let
      clickElapsed = getMonoTime() - clickStarted
      styleStarted = getMonoTime()
    var darkStyle = view.markdownStyle
    darkStyle.backgroundColor = color(0.055, 0.065, 0.085, 1.0)
    darkStyle.textColor = color(0.84, 0.86, 0.90, 1.0)
    darkStyle.headingColor = color(0.96, 0.97, 0.99, 1.0)
    darkStyle.codeBlockStyle.backgroundColor = color(0.08, 0.10, 0.14, 1.0)
    view.markdownStyle = darkStyle
    require view.waitForMarkdownRendering(ReadmeAsyncTimeoutMilliseconds)
    require view.waitForMarkdownLayout(ReadmeAsyncTimeoutMilliseconds)
    discard buildRenders(view)
    let
      styleElapsed = getMonoTime() - styleStarted
      styleChunkCount = view.markdownRenderChunkCount()
      maximumStyleChunk = view.markdownMaximumRenderChunkDuration()

    echo &"README MarkdownView timing: dispatch " &
      &"{constructionElapsed.inMilliseconds} ms, parse and apply " &
      &"{parsingElapsed.inMilliseconds} ms in {parsingChunkCount} chunks " &
      &"(max {maximumParsingChunk.inMilliseconds} ms), layout " &
      &"{layoutElapsed.inMilliseconds} ms, render " &
      &"{renderingElapsed.inMilliseconds} ms, click " &
      &"{clickElapsed.inMilliseconds} ms, restyle and render " &
      &"{styleElapsed.inMilliseconds} ms in {styleChunkCount} chunks " &
      &"(max {maximumStyleChunk.inMilliseconds} ms)"
    check snapshot.lineFragments.len > 100

  test "repository README reports live resize timings":
    let
      source = readFile(RepositoryReadme)
      first = newMarkdownView(
        source, frame = rect(0, 0, 760, 540), imageLoader = unavailableMarkdownImage
      )
      second = newMarkdownView(
        source, frame = rect(0, 0, 760, 540), imageLoader = unavailableMarkdownImage
      )
    require first.waitForMarkdownParsing(ReadmeAsyncTimeoutMilliseconds)
    require second.waitForMarkdownParsing(ReadmeAsyncTimeoutMilliseconds)
    discard buildRenders(first)
    discard buildRenders(second)

    proc renderResize(view: MarkdownView) =
      discard buildRenders(view)
      if view.needsUpdateConstraints or view.needsLayout:
        # Embedded controls may require one structural or geometry follow-up pass.
        discard buildRenders(view)
      check not view.needsUpdateConstraints
      check not view.needsLayout
      check view.layoutFeedbackCycles() == 0

    let singleStarted = getMonoTime()
    for width in [680.0'f32, 600.0'f32, 520.0'f32, 440.0'f32]:
      first.frame = rect(0, 0, width, 540)
      renderResize(first)
    let
      singleElapsed = getMonoTime() - singleStarted
      singleSettleStarted = getMonoTime()
    require first.waitForMarkdownLayout(ReadmeAsyncTimeoutMilliseconds)
    discard buildRenders(first)
    let
      singleSettleElapsed = getMonoTime() - singleSettleStarted
      pairStarted = getMonoTime()
    for width in [680.0'f32, 600.0'f32, 520.0'f32, 440.0'f32]:
      first.frame = rect(0, 0, width, 540)
      second.frame = rect(0, 0, width, 540)
      renderResize(first)
      renderResize(second)
    let
      pairElapsed = getMonoTime() - pairStarted
      pairSettleStarted = getMonoTime()
    require first.waitForMarkdownLayout(ReadmeAsyncTimeoutMilliseconds)
    require second.waitForMarkdownLayout(ReadmeAsyncTimeoutMilliseconds)
    discard buildRenders(first)
    discard buildRenders(second)
    let pairSettleElapsed = getMonoTime() - pairSettleStarted

    echo &"README MarkdownView resize timing: 4 widths single " &
      &"{singleElapsed.inMilliseconds} ms (settled in " &
      &"{singleSettleElapsed.inMilliseconds} ms), paired " &
      &"{pairElapsed.inMilliseconds} ms (settled in " &
      &"{pairSettleElapsed.inMilliseconds} ms)"
    check first.textView().layoutManager().hasValidLayout()
    check second.textView().layoutManager().hasValidLayout()

  test "markdown scroll extent follows settled resize reflow":
    let
      source = (
        "A paragraph with enough words to wrap differently as the viewport changes.\n\n"
      ).repeat(80)
      view = newMarkdownView(source, frame = rect(0, 0, 520, 240))
    require view.waitForMarkdownParsing()
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    let wideDocument = view.scrollView().documentSize()

    view.frame = rect(0, 0, 260, 240)
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    discard buildRenders(view)
    let
      scrollView = view.scrollView()
      narrowDocument = scrollView.documentSize()
      narrowViewport = scrollView.viewportSize()
      narrowSnapshot = view.textView().layoutManager().layoutSnapshot()

    check narrowDocument.height > wideDocument.height
    check abs(
      narrowDocument.height - narrowSnapshot.contentSize.height -
        view.textInsets().vertical
    ) <= 0.001'f32
    check abs(
      scrollView.maximumContentOffset().y -
        (narrowDocument.height - narrowViewport.height)
    ) <= 0.001'f32

    view.frame = rect(0, 0, 520, 240)
    discard buildRenders(view)
    require view.waitForMarkdownLayout()
    discard buildRenders(view)

    check abs(view.scrollView().documentSize().height - wideDocument.height) <= 0.001'f32

  test "shared Markdown owner survives independent suspension and resumes state":
    let
      source = "# Shared\n\nFirst paragraph.\n\n```nim\nlet answer = 42\n```\n"
      owner = newMarkdownDocumentOwner(source)
      first = newMarkdownView(frame = rect(0, 0, 480, 320))
      second = newMarkdownView(frame = rect(0, 0, 480, 320))
    require first.adoptMarkdownDocument(owner)
    require second.adoptMarkdownDocument(owner)
    require first.waitForMarkdownParsing(60_000)
    require second.waitForMarkdownParsing(60_000)
    check first.markdownDocumentOwner() == owner
    check second.markdownDocumentOwner() == owner
    check first.textStorage().stringValue() == second.textStorage().stringValue()
    check first.markdownParseError() == ""
    first.textView().selectedRange = initTextRange(1, 3)
    let state = first.suspendMarkdown()
    check first.markdownDocumentOwner().isNil
    check second.markdownDocumentOwner() == owner
    require first.resumeMarkdown(owner, state)
    require first.waitForMarkdownParsing(60_000)
    require first.waitForMarkdownLayout(60_000)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while first.textView().selectedRange() != initTextRange(1, 3) and
        getMonoTime() < deadline:
      discard first.pollMarkdownParsing()
      sleep(1)
    check first.textView().selectedRange() == initTextRange(1, 3)

  test "shared Markdown owner cancellation is acknowledged before reuse":
    let
      owner = newMarkdownDocumentOwner("# Pending\n\n" & repeat("content ", 20_000))
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
    require view.adoptMarkdownDocument(owner)
    discard view.suspendMarkdown()
    check not view.adoptMarkdownDocument(owner)
    let cancellationDeadline = getMonoTime() + initDuration(seconds = 60)
    while owner.markdownOwnerRetention().pending and getMonoTime() < cancellationDeadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    require not owner.markdownOwnerRetention().pending
    require view.adoptMarkdownDocument(owner)
    require view.waitForMarkdownParsing(60_000)
    check view.markdownParseError() == ""
    check "Pending" in view.textStorage().stringValue()
    discard view.suspendMarkdown()
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while owner.markdownOwnerRetention().pending and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    check not owner.markdownOwnerRetention().pending

  test "cancel acknowledgement keeps an owner alive after its last handle is dropped":
    let
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
      spy = MarkdownOwnerRetentionSpy()
    var owner = newMarkdownDocumentOwner("# Pending\n\n" & repeat("text ", 20_000))
    owner.connect(markdownOwnerRetentionDidChange, spy, rememberOwnerRetention)
    require view.adoptMarkdownDocument(owner)
    discard view.suspendMarkdown()
    let previous = spy.notifications
    owner = nil
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while spy.notifications == previous and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    check spy.notifications > previous

  test "style and image path changes while suspended apply on resume":
    let
      owner = newMarkdownDocumentOwner("# Restored\n\nBody")
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
    require view.adoptMarkdownDocument(owner)
    require view.waitForMarkdownParsing(60_000)
    let state = view.suspendMarkdown()
    var style = view.markdownStyle()
    style.headingFontSizes[0] += 2
    view.markdownStyle = style
    view.imageBasePath = "/tmp/markdown-resume"
    require view.resumeMarkdown(owner, state)
    require view.waitForMarkdownParsing(60_000)
    check view.imageBasePath() == "/tmp/markdown-resume"
    check view.textStorage().attributesFor("Restored").fontSize ==
      style.headingFontSizes[0]

  test "late standalone parse cannot replace a shared document":
    let
      view =
        newMarkdownView(repeat("stale content ", 20_000), frame = rect(0, 0, 480, 320))
      owner = newMarkdownDocumentOwner("# Current\n\nShared source")
    require view.adoptMarkdownDocument(owner)
    require view.waitForMarkdownParsing(60_000)
    check view.markdown() == "# Current\n\nShared source"
    check "Current" in view.textStorage().stringValue()
    check "stale content" notin view.textStorage().stringValue()

  test "Markdown retained cost handles fitting and offscreen embedded blocks":
    let view = newMarkdownView(
      "# Content\n\n```nim\nlet small = 1\n```\n\n" &
        repeat("ordinary paragraph\n\n", 200) &
        "| left | right |\n| --- | --- |\n| a | b |\n",
      frame = rect(0, 0, 480, 160),
    )
    require view.waitForMarkdownParsing(60_000)
    let cost = view.retainedMarkdownCost()
    check cost.viewBytes > 0
    check cost.viewIncomplete

  test "explicit heading identifiers survive suspension into a new view":
    let
      source = "# Section\n\nHidden body\n"
      first = newMarkdownView(frame = rect(0, 0, 480, 320))
    first.updateMarkdown(
      source,
      headingIdentifiers = ["stable-section"],
      initiallyCollapsedHeadings = ["stable-section"],
    )
    require first.waitForMarkdownParsing(60_000)
    check "Hidden body" notin first.textStorage().stringValue()
    let
      state = first.suspendMarkdown()
      second = newMarkdownView(frame = rect(0, 0, 480, 320))
      owner = newMarkdownDocumentOwner(source)
    check state.headingIdentifiers == @["stable-section"]
    require second.resumeMarkdown(owner, state)
    require second.waitForMarkdownParsing(60_000)
    check "Hidden body" notin second.textStorage().stringValue()

  test "later resume replaces pending selection on the same shared owner":
    let
      owner = newMarkdownDocumentOwner("# Title\n\nSome selectable text")
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
    var first = MarkdownViewState(hasState: true, selection: initTextRange(1, 1))
    var second = MarkdownViewState(hasState: true, selection: initTextRange(3, 2))
    require view.resumeMarkdown(owner, first)
    require view.resumeMarkdown(owner, second)
    require view.waitForMarkdownParsing(60_000)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while view.textView().selectedRange() != second.selection and
        getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    check view.textView().selectedRange() == second.selection

  test "retirement charges a standalone parse until its worker acknowledges":
    let source = "# Legacy\n\n```nim\n" & repeat("let value = 42\n", 10_000) & "```\n"
    let view = newMarkdownView(source, frame = rect(0, 0, 480, 320))
    var receipt: MarkdownRetirement
    discard view.suspendMarkdown(receipt)
    require not receipt.isNil
    require receipt.isMarkdownRetirementPending()
    check receipt.retainedMarkdownRetirementCost().bytes >= uint64(source.len)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while receipt.isMarkdownRetirementPending() and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    check not receipt.isMarkdownRetirementPending()
    check receipt.retainedMarkdownRetirementCost().bytes == 0

  test "selection callback changing document invalidates pending restore":
    let
      owner = newMarkdownDocumentOwner("# Original\n\nSelectable")
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
      spy = MarkdownSelectionSwitchSpy(view: view)
      state = MarkdownViewState(hasState: true, selection: initTextRange(1, 3))
    view.textView().connect(textSelectionDidChange, spy, switchMarkdownOnSelection)
    require view.resumeMarkdown(owner, state)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while not spy.switched and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    require spy.switched
    require view.waitForMarkdownParsing(60_000)
    check view.markdown() == "# Replacement\n\nNew document"
    check "Replacement" in view.textStorage().stringValue()

  test "layout retirement drains captured work after the same view resumes":
    let
      source = "# Large\n\n" & repeat("Paragraph with text.\n\n", 500)
      owner = newMarkdownDocumentOwner(source)
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
    require view.adoptMarkdownDocument(owner)
    require view.waitForMarkdownParsing(60_000)
    view.textView().layoutManager().requestBackgroundLayout(allowUncachedLayout = true)
    require view.textView().layoutManager().isBackgroundLayoutPending()
    var receipt: MarkdownRetirement
    let state = view.suspendMarkdown(receipt)
    require not receipt.isNil
    require receipt.isMarkdownRetirementPending()
    require view.resumeMarkdown(owner, state)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while receipt.isMarkdownRetirementPending() and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    check not receipt.isMarkdownRetirementPending()
    require view.waitForMarkdownParsing(60_000)
    check "Large" in view.textStorage().stringValue()

  test "suspending a newly requested source does not save stale visual state":
    let view = newMarkdownView("# Old\n\nOld text", frame = rect(0, 0, 480, 320))
    require view.waitForMarkdownParsing(60_000)
    view.textView().selectedRange = initTextRange(1, 2)
    view.updateMarkdown("# New\n\nNew text")
    let state = view.suspendMarkdown()
    check not state.hasState
    require view.resumeMarkdown("# New\n\nNew text", state)
    require view.waitForMarkdownParsing(60_000)
    check "New text" in view.textStorage().stringValue()

  when defined(merendaTests):
    test "embedded source ranges preserve full quoted code and table text":
      let
        code = "let value = 1\nlet longValue = \"" & repeat("αβxyz", 40) & "\""
        tableRow =
          "| " & repeat("long linked words ", 12) &
          " | second | third | fourth | fifth | sixth |"
        source =
          "```nim\n" & code & "\n```\n\n" & "> > ```nim\n> > " &
          code.replace("\n", "\n> > ") & "\n> > let next = 2\n> > ```\n\n" &
          "- ```nim\n  " & code.replace("\n", "\n  ") & "\n  ```\n\n" & "> " & tableRow &
          "\n> | --- | --- | --- | --- | --- | --- |\n> " & tableRow
        view = newMarkdownView(source, frame = rect(0, 0, 240, 600))
      require view.waitForMarkdownParsing(60_000)
      require view.waitForMarkdownLayout(60_000)
      discard buildRenders(view)
      let
        children = view.markdownEmbeddedStoragesForTest()
        parent = view.textStorage().textSnapshot()
      require children.code.len == 3
      for child in children.code:
        check child.textRangeStorageStateForTest(parent).sharesSource
        check child.stringValue().startsWith("let value")
        check child.stringValue().contains(code)
      let scrolls = view.codeBlockScrollViews()
      require scrolls.len == 3
      for scroll in scrolls:
        let storage = TextView(scroll.documentView()).textStorage()
        check storage.attributesFor("let value").foregroundColor ==
          view.markdownStyle.syntaxTokenColors[stcKeyword]
      require children.tables.len == 1
      check children.tables[0].textRangeStorageStateForTest(parent).sharesSource
      check children.tables[0].stringValue().contains("linked")
      check not children.tables[0].stringValue().contains("│ │")

    test "fitting code copies compact syntax styles only when narrowed":
      let
        code = "let value = \"" & repeat("αβxyz", 15) & "\""
        source = "- item\n\n  > ```nim\n  > " & code & "\n  > ```"
        view = newMarkdownView(source, frame = rect(0, 0, 1000, 240))
      require view.waitForMarkdownParsing(60_000)
      require view.waitForMarkdownLayout(60_000)
      discard buildRenders(view)
      check view.codeBlockScrollViews(includeHidden = true).len == 0
      let fitting = view.markdownEmbeddedStoragesForTest().code
      require fitting.len == 1
      check fitting[0].attributeRuns().len == 1
      let
        keyword = color(0.13, 0.63, 0.24, 1)
        stringColor = color(0.25, 0.44, 0.86, 1)
      var style = view.markdownStyle()
      style.syntaxTokenColors[stcKeyword] = keyword
      style.syntaxTokenColors[stcString] = stringColor
      view.markdownStyle = style
      require view.waitForMarkdownRendering(60_000)
      require view.waitForMarkdownLayout(60_000)
      discard buildRenders(view)
      check view.codeBlockScrollViews(includeHidden = true).len == 0
      let rethemed = view.markdownEmbeddedStoragesForTest().code
      require rethemed.len == 1
      check rethemed[0].attributeRuns().len == 1
      check view.textStorage().attributesFor("let value").foregroundColor == keyword
      check view.textStorage().attributesFor("αβxyz").foregroundColor == stringColor

      view.frame = rect(0, 0, 240, 240)
      require view.waitForMarkdownLayout(60_000)
      discard buildRenders(view)
      let wide = view.codeBlockScrollViews()
      require wide.len == 1
      let embedded = TextView(wide[0].documentView()).textStorage()
      check embedded.stringValue() == code
      check embedded.attributesFor("let value").foregroundColor == keyword
      check embedded.attributesFor("αβxyz").foregroundColor == stringColor

    test "offscreen embedded layouts release materialization and restore selection":
      let
        line = "let value = \"" & repeat("abcdefghij", 25) & "\""
        source = "```nim\n" & line & "\n```\n\n" & repeat("paragraph\n\n", 120)
        view = newMarkdownView(source, frame = rect(0, 0, 240, 160))
      require view.waitForMarkdownParsing(60_000)
      discard buildRenders(view)
      require view.waitForMarkdownLayout()
      view.layoutSubtreeIfNeeded()
      let initial = view.codeBlockScrollViews()
      require initial.len == 1
      let
        child = TextView(initial[0].documentView())
        storage = child.textStorage()
        parent = view.textStorage().textSnapshot()
      check storage.textRangeStorageStateForTest(parent).sharesSource
      child.selectedRange = initTextRange(6, 5)
      initial[0].contentOffset = initPoint(initial[0].maximumContentOffset().x, 0)
      let savedOffset = initial[0].contentOffset()
      check savedOffset.x > 0
      require view.scrollView().maximumContentOffset().y > 0
      view.scrollView().contentOffset =
        initPoint(0, view.scrollView().maximumContentOffset().y)
      discard drainMainThreadWork()
      view.textView().setNeedsLayout()
      discard buildRenders(view)
      view.layoutSubtreeIfNeeded()
      check view.codeBlockScrollViews(includeHidden = true).len == 0
      check storage.textRangeStorageStateForTest(parent) == (true, false)
      view.scrollView().contentOffset = initPoint(0, 0)
      discard drainMainThreadWork()
      view.textView().setNeedsLayout()
      discard buildRenders(view)
      view.layoutSubtreeIfNeeded()
      let restored = view.codeBlockScrollViews()
      require restored.len == 1
      check TextView(restored[0].documentView()).textStorage() == storage
      check TextView(restored[0].documentView()).selectedRange() == initTextRange(6, 5)
      check abs(restored[0].contentOffset().x - savedOffset.x) < 0.01'f32

  test "same document resume reapplies changed explicit heading state":
    let
      source = "# Section\n\nHidden body\n"
      state = MarkdownViewState(
        hasState: true,
        headingIdentifiers: @["stable-section"],
        knownHeadingIds: @["stable-section"],
        collapsedHeadingIds: @["stable-section"],
      )
      owner = newMarkdownDocumentOwner(source)
      shared = newMarkdownView(frame = rect(0, 0, 480, 320))
      standalone = newMarkdownView(source, frame = rect(0, 0, 480, 320))
    require shared.adoptMarkdownDocument(owner)
    require shared.waitForMarkdownParsing(60_000)
    require standalone.waitForMarkdownParsing(60_000)
    require shared.resumeMarkdown(owner, state)
    require standalone.resumeMarkdown(source, state)
    require shared.waitForMarkdownRendering(60_000)
    require standalone.waitForMarkdownRendering(60_000)
    check "Hidden body" notin shared.textStorage().stringValue()
    check "Hidden body" notin standalone.textStorage().stringValue()

  when defined(merendaTests):
    test "focused and pending offscreen code views remain until safe to release":
      let
        line = "let value = \"" & repeat("wide text", 30) & "\""
        view = newMarkdownView(
          "```nim\n" & line & "\n```\n\n" & repeat("paragraph\n\n", 100),
          frame = rect(0, 0, 240, 160),
        )
        window = newWindow("Markdown embedded focus", frame = rect(0, 0, 240, 160))
      window.setContentView(view)
      require view.waitForMarkdownParsing(60_000)
      discard buildRenders(view)
      require view.waitForMarkdownLayout()
      view.layoutSubtreeIfNeeded()
      let scrolls = view.codeBlockScrollViews()
      require scrolls.len == 1
      let child = TextView(scrolls[0].documentView())
      require window.makeFirstResponder(child)
      view.scrollView().contentOffset =
        initPoint(0, view.scrollView().maximumContentOffset().y)
      view.textView().setNeedsLayout()
      view.layoutSubtreeIfNeeded()
      check view.codeBlockScrollViews(includeHidden = true).len == 1
      require window.makeFirstResponder(view.textView())
      let manager = child.layoutManager()
      manager.usesBackgroundLayout = true
      manager.invalidateLayout()
      manager.requestBackgroundLayout(allowUncachedLayout = true)
      require manager.isBackgroundLayoutPending()
      view.textView().setNeedsLayout()
      view.layoutSubtreeIfNeeded()
      check view.codeBlockScrollViews(includeHidden = true).len == 1
      let deadline = getMonoTime() + initDuration(seconds = 10)
      while view.codeBlockScrollViews(includeHidden = true).len > 0 and
          getMonoTime() < deadline:
        discard drainMainThreadWork()
        discard view.pollMarkdownParsing()
        view.layoutSubtreeIfNeeded()
        sleep(1)
      check not manager.isBackgroundLayoutPending()
      check view.codeBlockScrollViews(includeHidden = true).len == 0
      check not view.isMarkdownLayoutPending()

    test "streamed colors reach shared code storage while its view is evicted":
      let
        line = "let payload = \"" & repeat("abcdefghij", 8) & "\"\n"
        source =
          "```nim\n" & line.repeat(160) & "```\n\n" & repeat("paragraph\n\n", 100)
        view = newMarkdownView(source, frame = rect(0, 0, 240, 160))
        deadline = getMonoTime() + initDuration(seconds = 60)
      while view.textStorage().len == 0 and getMonoTime() < deadline:
        discard view.pollMarkdownParsing()
        sleep(1)
      require view.textStorage().len > 0
      require view.isMarkdownParsing()
      view.textView().layoutManager().usesBackgroundLayout = false
      discard buildRenders(view)
      view.layoutSubtreeIfNeeded()
      let scrolls = view.codeBlockScrollViews()
      require scrolls.len == 1
      let
        storage = TextView(scrolls[0].documentView()).textStorage()
        parent = view.textStorage().textSnapshot()
      check storage.textRangeStorageStateForTest(parent).sharesSource
      view.scrollView().contentOffset =
        initPoint(0, view.scrollView().maximumContentOffset().y)
      view.textView().setNeedsLayout()
      view.layoutSubtreeIfNeeded()
      check view.codeBlockScrollViews(includeHidden = true).len == 0
      require view.waitForMarkdownParsing(60_000)
      check storage.attributesFor("let payload").foregroundColor ==
        view.markdownStyle.syntaxTokenColors[stcKeyword]
      check storage.textRangeStorageStateForTest(parent) == (true, false)

  test "shared owner preserves grammar descriptors across suspension and fallback":
    let
      sources = @[
        MatterGrammarSource(
          path: "fixture.tmLanguage.json",
          content: "{\"scopeName\":\"source.fixture\",\"patterns\":[]}",
          scopeName: "source.fixture",
          languageId: "fixture",
          extensions: @["fixture"],
        )
      ]
      source = "# Grammar\n\nBody"
      first = newMarkdownView(frame = rect(0, 0, 480, 320))
      second = newMarkdownView(frame = rect(0, 0, 480, 320))
      owner = newMarkdownDocumentOwner(source, grammarSources = sources)
    first.matterGrammarSources = sources
    second.matterGrammarSources = sources
    require first.adoptMarkdownDocument(owner)
    require second.adoptMarkdownDocument(owner)
    require first.waitForMarkdownParsing(60_000)
    require second.waitForMarkdownParsing(60_000)
    check first.matterGrammarSources() == sources
    let state = first.suspendMarkdown()
    check first.matterGrammarSources() == sources
    require first.resumeMarkdown(owner, state)
    first.syntaxHighlighter = nil
    check first.markdownDocumentOwner().isNil
    check first.matterGrammarSources() == sources
    check first.markdown() == source

  when defined(merendaTests):
    test "fitted embedded code does not recreate layout during repeated resize":
      let view = newMarkdownView(
        "Text above.\n\n```nim\nlet short = 3\n```\n\n" & "```nim\nlet longer = \"" &
          repeat("word", 12) & "\"\n```\n\n" & "A final paragraph.\n",
        frame = rect(0, 0, 300, 200),
      )
      require view.waitForMarkdownParsing(60_000)
      require view.waitForMarkdownLayout(60_000)
      for width in [220.0'f32, 500.0'f32, 340.0'f32, 600.0'f32]:
        view.frame = rect(0, 0, width, 200)
        discard buildRenders(view)
        discard buildRenders(view)
        check not view.needsUpdateConstraints
        check not view.needsLayout
        check view.layoutFeedbackCycles() == 0
      check view.codeBlockScrollViews(includeHidden = true).len == 0

  test "dropping the final subscriber cancels an unrendered shared document":
    let
      owner =
        newMarkdownDocumentOwner("```nim\n" & repeat("let x = 1\n", 20_000) & "```\n")
      pump = newMarkdownView()
    var view = newMarkdownView()
    require view.waitForMarkdownParsing(60_000)
    require view.adoptMarkdownDocument(owner)
    require owner.markdownOwnerRetention().pending
    view = nil
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while owner.markdownOwnerRetention().pending and getMonoTime() < deadline:
      discard pump.pollMarkdownParsing()
      sleep(1)
    check not owner.markdownOwnerRetention().pending

  test "nested resume during attachment cannot install stale saved state":
    let
      firstOwner = newMarkdownDocumentOwner("# First\n\nOld document")
      secondOwner = newMarkdownDocumentOwner("# Second\n\nNew document")
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
      firstState = MarkdownViewState(hasState: true, selection: initTextRange(1, 1))
      secondState = MarkdownViewState(hasState: true, selection: initTextRange(3, 2))
      spy = MarkdownNestedResumeSpy(view: view, owner: secondOwner, state: secondState)
    require view.waitForMarkdownParsing(60_000)
    view.connect(markdownRetainedCostDidChange, spy, resumeDuringCostChange)
    spy.armed = true
    check not view.resumeMarkdown(firstOwner, firstState)
    require spy.resumed
    require view.waitForMarkdownParsing(60_000)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while view.textView().selectedRange() != secondState.selection and
        getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    check view.markdownDocumentOwner() == secondOwner
    check view.textView().selectedRange() == secondState.selection

  test "render completion cannot apply stale work after a nested resume":
    let
      firstOwner = newMarkdownDocumentOwner("# First\n\n```nim\nlet x = 1\n```\n")
      secondOwner = newMarkdownDocumentOwner("# Second\n\nNew content")
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
      state = MarkdownViewState(hasState: true, selection: initTextRange(2, 2))
      spy = MarkdownNestedResumeSpy(view: view, owner: secondOwner, state: state)
    require view.waitForMarkdownParsing(60_000)
    require view.resumeMarkdown(firstOwner, MarkdownViewState())
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while not view.isMarkdownRendering() and getMonoTime() < deadline:
      discard getCurrentSigilThread().pollAll(NonBlocking)
      sleep(1)
    require view.isMarkdownRendering()
    view.connect(markdownRetainedCostDidChange, spy, resumeDuringCostChange)
    spy.armed = true
    while not spy.resumed and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    require spy.resumed
    require view.waitForMarkdownParsing(60_000)
    check view.markdownDocumentOwner() == secondOwner
    check "New content" in view.textStorage().stringValue()

  test "nested resume during suspension preserves the newer document":
    let
      firstOwner = newMarkdownDocumentOwner("# First\n\nOld content")
      secondOwner = newMarkdownDocumentOwner("# Second\n\nNew content")
      view = newMarkdownView(frame = rect(0, 0, 480, 320))
      state = MarkdownViewState(hasState: true, selection: initTextRange(2, 2))
      spy = MarkdownNestedResumeSpy(view: view, owner: secondOwner, state: state)
    require view.waitForMarkdownParsing(60_000)
    require view.resumeMarkdown(firstOwner, MarkdownViewState())
    require view.waitForMarkdownParsing(60_000)
    firstOwner.connect(markdownOwnerRetentionDidChange, spy, resumeDuringCostChange)
    spy.armed = true
    discard view.suspendMarkdown()
    require spy.resumed
    require view.waitForMarkdownParsing(60_000)
    let deadline = getMonoTime() + initDuration(seconds = 60)
    while view.textView().selectedRange() != state.selection and getMonoTime() < deadline:
      discard view.pollMarkdownParsing()
      sleep(1)
    check view.markdownDocumentOwner() == secondOwner
    check "New content" in view.textStorage().stringValue()
    check view.textView().selectedRange() == state.selection

suite "nimkit document tree rendering":
  test "documents render the same however their chunks split containers":
    let
      source =
        "> 1. one\n>    - a\n>    - *b*\n> 2. two\n>\n>    more\n\n" &
        "- [x] done\n- [ ] open\n\n| a | b |\n|:-|-:|\n| 1 | 2 |\n"
      whole = parseMarkdownTree(source, MarkdownOptions(gfm: true))
      split = parseMarkdownTree(source, MarkdownOptions(gfm: true), blockBudget = 1)
    require whole.len == 1 and split.len > 4
    let
      expected = markdownTextStorage(whole)
      actual = markdownTextStorage(split)
    check actual.stringValue() == expected.stringValue()
    check actual.attributeRuns() == expected.attributeRuns()
    check expected.stringValue().startsWith(
      "1. one\n  • a\n  • b\n2. two\n   more\n\n☑ done\n☐ open"
    )

  test "loose inline HTML content renders as paragraphs":
    let storage = markdownTextStorage(
      parseHtmlTree(
        "<ul><li>foo <b>bar</b><p>x</p>tail</li></ul>loose <i>t</i>" &
          "<table><tr><th>Head</th></tr><tr><td>1</td></tr></table>"
      )
    )
    check storage.stringValue().startsWith(
      "• foo bar\n  x\n  tail\n\nloose t\n\nHead"
    )
    check storage.attributesFor("Head").foregroundColor ==
      initMarkdownStyle().headingColor
