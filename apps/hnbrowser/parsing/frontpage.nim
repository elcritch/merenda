## Read the stories listed on the Hacker News front page.

import std/[htmlparser, strutils, xmltree]

import merenda/foundation/urls

import ./htmlnodes

const HnUrl* = "https://news.ycombinator.com/"

type Story* = object ## One front-page story.
  id*, rank*, title*, url*, site*, user*, age*: string
  points*, comments*: int

func leadingInt(text: string): int =
  for ch in text:
    if ch notin Digits:
      break
    result = result * 10 + (ord(ch) - ord('0'))

proc readSubtext(story: var Story, row: XmlNode) =
  let score = row.firstWithClass("span", "score")
  if not score.isNil:
    story.points = score.innerText().leadingInt()
  let user = row.firstWithClass("a", "hnuser")
  if not user.isNil:
    story.user = user.innerText()
  let age = row.firstWithClass("span", "age")
  if not age.isNil:
    story.age = age.innerText()
  for link in row.findAll("a"):
    let text = link.innerText().replace("\xC2\xA0", " ")
    if text.endsWith("comments") or text.endsWith("comment"):
      story.comments = text.leadingInt()

proc parseFrontPage*(html: string): seq[Story] =
  ## Read the stories from the front page's `athing` rows and the subtext
  ## rows that follow them. Links to Hacker News itself become absolute.
  let document = parseHtml(html)
  for row in document.findAll("tr"):
    if row.hasClass("athing"):
      var story = Story(id: row.attr("id"))
      let rank = row.firstWithClass("span", "rank")
      if not rank.isNil:
        story.rank = rank.innerText().strip(chars = {'.', ' '})
      let titleLine = row.firstWithClass("span", "titleline")
      if not titleLine.isNil:
        let links = titleLine.findAll("a")
        if links.len > 0:
          story.title = links[0].innerText()
          story.url = links[0].attr("href").resolvedAgainst(HnUrl)
      let site = row.firstWithClass("span", "sitestr")
      if not site.isNil:
        story.site = site.innerText()
      if story.title.len > 0:
        result.add story
    elif result.len > 0 and not row.firstWithClass("td", "subtext").isNil:
      result[^1].readSubtext(row)
