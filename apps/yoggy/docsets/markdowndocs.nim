## Documentation sets built from a folder of Markdown guides, such as Nimony's
## `doc/` directory.
##
## Each guide becomes a page and each of its headings a searchable entry, in the
## same `index.json` and `db.json` layout DevDocs uses, so the browser treats both
## kinds of set alike. Headings get GitHub's anchor ids so in-page links work.

import std/[algorithm, json, strutils, tables]

import merenda/nimkit/text/htmlmarkdown

type MarkdownHeading* = object
  level*: int
  text*: string ## The heading as rendered: inline code and emphasis markers removed.
  id*: string

const MarkdownIndexPage* = "index"

func renderedHeadingText(source: string): string =
  ## Drop the code and emphasis markers and backslash escapes that render as nothing.
  let text = source.strip()
  var index = 0
  while index < text.len:
    let character = text[index]
    if character == '\\' and index < text.high and text[index + 1] in PunctuationChars:
      result.add text[index + 1]
      inc index
    elif character notin {'`', '*'}:
      result.add character
    inc index
  result = result.strip()

func headingSlug*(text: string): string =
  ## Return GitHub's anchor id for a heading: lower case, punctuation dropped,
  ## spaces turned into hyphens.
  for character in text.toLowerAscii():
    if character in {'a' .. 'z', '0' .. '9', '-', '_'} or ord(character) >= 0x80:
      result.add character
    elif character == ' ':
      result.add '-'

func fenceMarker(line: string): string =
  let trimmed = line.strip(trailing = false)
  if trimmed.startsWith("```"):
    "```"
  elif trimmed.startsWith("~~~"):
    "~~~"
  else:
    ""

func markdownHeadings*(markdown: string): seq[MarkdownHeading] =
  ## List the ATX headings outside code blocks, with unique GitHub anchor ids.
  var
    fence = ""
    seen: CountTable[string]
  for line in markdown.splitLines():
    let marker = line.fenceMarker()
    if fence.len > 0:
      if marker == fence:
        fence = ""
      continue
    if marker.len > 0:
      fence = marker
      continue
    var level = 0
    while level < line.len and line[level] == '#':
      inc level
    if level notin 1 .. 6 or level >= line.len or line[level] != ' ':
      continue
    let text = renderedHeadingText(line[level + 1 .. ^1].strip(chars = {'#', ' '}))
    if text.len == 0:
      continue
    let
      slug = text.headingSlug()
      count = seen.getOrDefault(slug)
    seen.inc(slug)
    result.add MarkdownHeading(
      level: level,
      text: text,
      id:
        if count == 0:
          slug
        else:
          slug & "-" & $count,
    )

func markdownDocPage*(markdown: string): MarkdownPage =
  ## Wrap a Markdown guide for the viewer, with its headings as anchors.
  result.markdown = markdown
  for heading in markdown.markdownHeadings():
    result.anchors.add MarkdownAnchor(id: heading.id, text: heading.text)

func pageTitle(page, markdown: string): string =
  for heading in markdown.markdownHeadings():
    if heading.level == 1:
      return heading.text
  page

func markdownDocIndex*(
    guides: openArray[(string, string)], title = "Contents"
): (JsonNode, JsonNode) =
  ## Build DevDocs-style `index.json` and `db.json` documents from
  ## `(page, markdown)` guides, adding a contents page named `index` headed `title`.
  ## Entries are typed by their guide's title, which the browser shows as the module.
  var
    entries = newJArray()
    types = newJArray()
    pages = newJObject()
    ordered = @guides
  ordered.sort(
    proc(a, b: (string, string)): int =
      cmp(a[0], b[0])
  )
  var contents = "# " & title & "\n\n"
  for (page, markdown) in ordered:
    let guideTitle = pageTitle(page, markdown)
    contents.add "- [" & guideTitle & "](" & page & ")\n"
    pages[page] = %markdown
    entries.add %*{"name": guideTitle, "path": page, "type": guideTitle}
    var count = 1
    for heading in markdown.markdownHeadings():
      if heading.level > 1:
        entries.add %*{
          "name": heading.text, "path": page & "#" & heading.id, "type": guideTitle
        }
        inc count
    types.add %*{"name": guideTitle, "slug": page, "count": count}
  if not pages.hasKey(MarkdownIndexPage):
    pages[MarkdownIndexPage] = %contents
  (%*{"entries": entries, "types": types}, pages)
