## Read the stories listed on the Hacker News front page.

import std/[htmlparser, strutils, xmltree]

import merenda/foundation/urls

import ./htmlnodes

const HnUrl* = "https://news.ycombinator.com/"

type
  Story* = object ## One story in the listing.
    id*, rank*, title*, url*, site*, user*, age*: string
    points*, comments*: int

  StoryPage* = object ## A page of stories and its optional next-page link.
    stories*: seq[Story]
    nextUrl*: string

func leadingInt(text: string): int =
  for ch in text:
    if ch notin Digits:
      break
    result = result * 10 + (ord(ch) - ord('0'))

proc readSubtext(story: var Story, row: XmlNode) =
  let score = row.firstWithClass("span", "score")
  if not score.isNil:
    story.points = score.innerText().leadingInt()
  story.user = row.userName()
  let age = row.firstWithClass("span", "age")
  if not age.isNil:
    story.age = age.innerText()
  for link in row.findAll("a"):
    let text = link.innerText().replace("\xC2\xA0", " ")
    if text.endsWith("comments") or text.endsWith("comment"):
      story.comments = text.leadingInt()

proc parseStoryPage*(html: string, pageUrl = HnUrl): StoryPage =
  ## Read the stories and the next-page link from a Hacker News listing.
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
        result.stories.add story
    elif result.stories.len > 0 and not row.firstWithClass("td", "subtext").isNil:
      result.stories[^1].readSubtext(row)
  let more = document.firstWithClass("a", "morelink")
  if not more.isNil:
    let target = more.attr("href").resolvedAgainst(pageUrl)
    if target.startsWith(HnUrl) and target != pageUrl:
      result.nextUrl = target

proc parseFrontPage*(html: string): seq[Story] =
  ## Read the stories on the first page.
  parseStoryPage(html).stories
