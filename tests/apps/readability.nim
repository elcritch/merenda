## Default Mozilla Readability heuristics used by the Hacker News reader.
import std/[options, strutils, unittest]

import fixpoint/parsing/[articles, readability]

const Body = "The account explains how the discovery was made, and why it matters. "

suite "Reader article extraction":
  test "displays a text-only response served as HTML":
    let html =
      articleHtml("Just a short note.", "text/html", "https://example.test/note")
    check "Just a short note." in html
    check "Could not load" notin html

  test "reads metadata and retains prose over navigation and linked recommendations":
    let html =
      """
      <html lang="en"><head><title>Title from the tab</title>
      <meta PROPERTY="og:title" content="The full article title">
      <meta name="author" content="Ada &amp; Grace">
      <meta property="og:description" content="A short summary">
      <meta property="og:site_name" content="Example News">
      <script><!-- <script src="example.js"></script> fake markup --></script></head>
      <body><nav>This is the main menu. <input name="search"></nav><div class="article">
      <h1>The full article title</h1><p>""" &
      Body.repeat(9) & """</p>
      <div id="recommended"><p><a href="/news">Other material to read</a></p></div>
      <p>The closing argument.</p><aside>Advertisement</aside></div>
      <div class="comments"><p>Readers reply here.</p></div>
      <footer>Publisher information.</footer></body></html>"""
    let extracted = readArticle(html)
    require extracted.isSome
    let article = extracted.get()
    check article.title == "The full article title"
    check article.byline == "Ada & Grace"
    check article.excerpt == "A short summary"
    check article.siteName == "Example News"
    check article.lang == "en"
    check "The closing argument." in article.content
    for chrome in [
      "main menu", "Other material", "Advertisement", "Readers reply",
      "Publisher information", "fake markup", "The full article title",
    ]:
      check chrome notin article.content
    check article.textLength == Body.repeat(9).len + "The closing argument.".len

  test "prefers Schema.org article metadata over meta tags":
    let html =
      """
      <html><head><meta property="og:title" content="Fallback title">
      <script type="application/ld+json">
      {"@context":{"@vocab":"https://schema.org/"},"@graph":[
        {"@type":"WebPage","name":"Landing page"},
        {"@type":"NewsArticle","headline":"A discovery","author":[{"name":"Ada"},{"name":"Grace"}],
         "publisher":{"name":"Example News"},"description":"What happened & why"}
      ]}</script></head><body><p>""" &
      Body.repeat(9) & "</p></body></html>"
    let extracted = readArticle(html)
    require extracted.isSome
    check extracted.get().title == "A discovery"
    check extracted.get().byline == "Ada, Grace"
    check extracted.get().siteName == "Example News"
    check extracted.get().excerpt == "What happened & why"
    check "application/ld+json" notin extracted.get().content

  test "merges neighboring article sections and preserves preformatted code":
    let html =
      "<main><div class='article-content'><p>" & Body.repeat(8) &
      "</p><p>The first section.</p></div><div class='article-content'><p>" &
      Body.repeat(5) &
      "</p><pre><code class='language-nim'>\n  let x = 1\n\n\t  echo x\n</code></pre>" &
      "<p>The second section.</p></div></main>"
    let extracted = readArticle(html)
    require extracted.isSome
    let content = extracted.get().content
    check "The first section." in content
    check "The second section." in content
    check "<pre><code class=\"language-nim\">\n  let x = 1\n\n\t  echo x\n</code></pre>" in
      content

  test "resolves media and links using the document base":
    let html = """
      <html><head><base href="/docs/"></head><body><article>
      <p>A paragraph with enough ordinary text to keep
      <a href="intro.html">the introduction</a>, <a href="#notes">footnotes</a>
      and <a href="JaVaScRiPt:alert(1)">this label</a>.</p>
      <figure><img data-src="images/sample.png"
      srcset="images/low.png 1x, images/high.png 2x"></figure>
      </article></body></html>"""
    let extracted = readArticle(html, "https://example.test/blog/post.html")
    require extracted.isSome
    let content = extracted.get().content
    check "href=\"https://example.test/docs/intro.html\"" in content
    check "href=\"https://example.test/docs/#notes\"" in content
    check "this label" in content
    check "alert(1)" notin content
    check "https://example.test/docs/images/low.png 1x, https://example.test/docs/images/high.png 2x" in
      content
    let lazy = readArticle(
      "<article><p>" & Body.repeat(9) &
        "</p><img data-src='images/sample.png'><img data-src='/media/42?size=large'>" &
        "<img data-original='images/photo.avif'></article>",
      "https://example.test/blog/post.html",
    )
    require lazy.isSome
    check "src=\"https://example.test/blog/images/sample.png\"" in lazy.get().content
    check "src=\"https://example.test/media/42?size=large\"" in lazy.get().content
    check "src=\"https://example.test/blog/images/photo.avif\"" in lazy.get().content

  test "links to embedded figures, which the reader cannot run":
    let extracted = readArticle(
      "<article><p>" & Body.repeat(6) & "</p><figure><iframe src='/figures/one.html'>" &
        "</iframe><figcaption>Figure 1. An animation.</figcaption></figure>" &
        "<iframe src='javascript:alert(1)'></iframe><p>" & Body.repeat(6) &
        "</p></article>",
      "https://example.test/blog/post.html",
    )
    require extracted.isSome
    let content = extracted.get().content
    check "<a href=\"https://example.test/figures/one.html\">Open the interactive figure</a>" in
      content
    check "Figure 1. An animation." in content
    check "<iframe" notin content
    check "alert(1)" notin content

  test "retries with relaxed cleanup, and returns none when no text survives":
    let html = "<div class='comment'><p>A short standalone article.</p></div>"
    let extracted = readArticle(html)
    require extracted.isSome
    check "A short standalone article." in extracted.get().content
    check readArticle(
      "<html><body><img src='hero.png'><p hidden>Hidden.</p></body></html>"
    ).isNone
    check not isProbablyReaderable(html)
    check isProbablyReaderable("<article><p>" & Body.repeat(10) & "</p></article>")
