import std/[json, os, strutils, unittest]

import merenda/nimkit/text/doctrees/markdowntrees
import ../fixtures/dochtmlwriter

const SpecPath =
  currentSourcePath().parentDir / ".." / "fixtures" / "commonmark" / "spec-0.29.json"

proc html(markdown: string, options = MarkdownOptions()): string =
  parseMarkdownTree(markdown, options).writeHtml()

suite "Markdown documents":
  test "CommonMark 0.29 examples":
    var failures: seq[string]
    for example in parseFile(SpecPath):
      let actual = html(example["markdown"].getStr)
      if actual != example["html"].getStr:
        failures.add $example["example"].getInt & " (" & example["section"].getStr & ")"
    if failures.len > 0:
      echo "failing examples: ", failures.len, "\n  ", failures.join("\n  ")
    check failures.len == 0

  test "GitHub tables keep alignment, escaped pipes and the column count":
    let tree = parseMarkdownTree(
      "| a | b \\| c | d |\n|:--|:-:|--:|\n| 1 | `x\\|y` |\n| 2 | 3 | 4 | 5 |\nafter\n",
      MarkdownOptions(gfm: true),
    )
    check tree.outline ==
      """(table (tablehead (row (cell "a") (cell "b | c") (cell "d")))""" &
      """ (tablebody (row (cell "1") (cell (code "x|y")) (cell))""" &
      """ (row (cell "2") (cell "3") (cell "4")) (row (cell "after") (cell) (cell))))"""
    var alignments: seq[DocAlignment]
    for index in 0 ..< tree[0].len:
      if tree[0][index].kind == dkCell and dfHeaderCell in tree[0][index].flags:
        alignments.add tree[0][index].alignment
    check alignments == @[daLeft, daCenter, daRight]
    check html("| a |\n| - |\n") == "<p>| a |\n| - |</p>\n" # Not without gfm.

  test "GitHub strikethrough and task list items":
    let gfm = MarkdownOptions(gfm: true)
    check parseMarkdownTree("~~gone~~ ~one~ ~~~no~~~ ~~x~\n", gfm).outline ==
      """(paragraph (strike "gone") " " (strike "one") " ~~~no~~~ ~~x~")"""
    let tree = parseMarkdownTree("- [ ] todo\n- [x] done\n- [-] part\n- [ ]\n", gfm)
    var states: seq[DocTaskState]
    for index in 0 ..< tree[0].len:
      if tree[0][index].kind == dkListItem:
        states.add tree[0][index].taskState
    check states == @[dtsOpen, dtsDone, dtsPartial, dtsNone]
    check tree.outline ==
      """(list (listitem (paragraph "todo")) (listitem (paragraph "done"))""" &
      """ (listitem (paragraph "part")) (listitem (paragraph "[ ]")))"""

  test "raw HTML stays text in HTML nodes":
    check parseMarkdownTree("a <b>c</b>\n\n<div>\n*x*\n</div>\n").outline ==
      """(paragraph "a " (html "<b>") "c" (html "</b>")) (htmlblock "<div>\n*x*\n</div>")"""

  test "chunks restart only at top-level blocks and record link labels":
    let source = "p0\n\np1\n\n- a\n- b\n- c\n\n[x] [y][] [later]\n\n[later]: /u\n"
    let tree = parseMarkdownTree(source, blockBudget = 2)
    check tree.outline ==
      """(paragraph "p0") (paragraph "p1") | (list (listitem (paragraph "a"))""" &
      """ (listitem (paragraph "b"))) | (+list (listitem (paragraph "c")))""" &
      """ (paragraph "[x] [y][] " (link href="/u" "later"))"""
    check tree[1].data.restartable and not tree[2].data.restartable
    check tree.sourceOffset(1) == source.find("- a")
    check tree.sourceOffset(2) == source.find("- c")
    check tree.chunks.total.source == source.len
    var labels: seq[string]
    for label in tree[2].data.linkLabels:
      labels.add $label
    check labels == @["later", "x", "y"]
