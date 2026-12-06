import std/unittest

import merenda/nimkit/text/htmlmarkdown

suite "HTML to Markdown":
  test "documentation entries become highlighted signatures with anchors":
    let page = htmlToMarkdown(
      """<h2 id="procs">Procs</h2> <dl> <div id="!$,Hash">
<dt><pre data-language="nim">proc `!$`(h: Hash): Hash</pre></dt>
<dd><p>Finishes a <code>hash</code>; see <a href="#!&amp;,Hash,int">!&amp; proc</a>.</p></dd>
</div></dl>
<div class="admonition"><b>Note:</b> Values that compare equal must hash equally.</div>
<pre class="listing">let x = 1</pre><script>alert(1)</script>""",
      codeLanguage = "nim",
    )
    check page.markdown == """## Procs

```nim
proc `!$`(h: Hash): Hash
```

Finishes a `hash`; see [\!& proc](#!&,Hash,int).

> **Note:** Values that compare equal must hash equally.

```nim
let x = 1
```
"""
    check MarkdownAnchor(id: "procs", text: "Procs") in page.anchors
    check MarkdownAnchor(id: "!$,Hash", text: "proc `!$`(h: Hash): Hash") in page.anchors
    check page.unknownTags.len == 0

  test "tables, nested lists and unsupported tags keep their text":
    let page = htmlToMarkdown(
      """<table><tr><th>Option</th><th>Meaning</th></tr>
<tr><td><p>--x|y</p></td><td>one<br>two</td></tr></table>
<ul><li>first<ul><li>inner</li></ul></li><li>2. second *raw*</li></ul>
<p># not a heading <marquee>moving</marquee></p>"""
    )
    check page.markdown == """| Option | Meaning |
| --- | --- |
| --x\|y | one two |

- first

  - inner
- 2\. second \*raw\*

\# not a heading moving
"""
    check page.unknownTags == @["marquee"]

  test "a line break that ends a block is dropped":
    # DevDocs' Nim overview ends each item with `<br>`; Markdown would show `\`.
    let page = htmlToMarkdown(
      """<ul><li><p><a href="manual">Manual</a><br>The manual.<br></p></li></ul>
<p>Path C:\<br></p>"""
    )
    check page.markdown == "- [Manual](manual)\\\n  The manual.\n\nPath C:\\\\\n"

  test "code blocks take their language from common markup conventions":
    let page = htmlToMarkdown(
      """<pre><code class="language-python">print(1)</code></pre>
<pre class="sourceCode nim"><code>echo 1</code></pre>
<pre><code class="hljs">plain</code></pre>
<div class="note"><p>Boxed.</p></div>""",
      codeLanguage = "text",
    )
    check page.markdown ==
      "```python\nprint(1)\n```\n\n```nim\necho 1\n```\n\n```text\nplain\n```\n\n> Boxed.\n"
