## HTML view behavior shared by the NimKit test runner.
import std/[os, strutils, unicode, unittest]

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
