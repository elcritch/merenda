## Read what a signed-in Hacker News page offers: the session cookie the
## login sets, who is signed in and their karma, the vote links on stories
## and comments, and the form that posts a reply.

import std/[strutils, tables, uri]

import ./frontpage

const
  LoginUrl* = HnUrl & "login"
  CommentPostUrl* = HnUrl & "comment" ## Where a reply's form posts.
  SessionCookieName = "user"

type
  VoteLinks* = object ## The votes one story or comment offers the reader.
    up*, down*: string ## Vote addresses; empty when the page offers none.
    unvote*: string ## Takes back the reader's vote; empty when not voted.
    undown*: bool ## True when `unvote` takes back a downvote.
    hadDown: bool ## The page offered downvoting before the arrows were hidden.

  VoteDirection* = enum
    vdUp
    vdDown
    vdUnvote

func attribute(tag, name: string): string =
  ## The value of attribute `name` in the start tag `tag`, quoted with either
  ## quote mark, with `&amp;` decoded. Empty when absent.
  var index = 0
  while true:
    index = tag.find(name & "=", index)
    if index < 0:
      return
    # Skip matches inside longer names such as `data-id=`.
    if index > 0 and tag[index - 1] notin Whitespace:
      index += name.len
      continue
    let start = index + name.len + 1
    if start >= tag.len:
      return
    let quote = tag[start]
    if quote notin {'"', '\''}:
      return
    let stop = tag.find(quote, start + 1)
    if stop < 0:
      return
    return tag[start + 1 ..< stop].replace("&amp;", "&")

func hasClass(tag, name: string): bool =
  name in tag.attribute("class").splitWhitespace()

iterator startTags(
    html: string, name: string, first = 0, last = -1
): tuple[tag, text: string] =
  ## Each `<name …>` start tag from `first` to `last`, or to the end of the
  ## page when `last` is negative, with the text up to the next tag.
  let
    opening = "<" & name & " "
    limit = (if last < 0: html.len else: last)
  var start = html.find(opening, first)
  while start >= 0 and start < limit:
    let stop = html.find('>', start)
    if stop < 0:
      break
    let textStop = html.find('<', stop)
    yield (
      html[start .. stop],
      (if textStop < 0: "" else: html[stop + 1 ..< textStop]).strip(),
    )
    start = html.find(opening, stop)

iterator linkTags(html: string): tuple[tag, text: string] =
  ## Each `<a>` start tag and the text up to the next tag.
  for link in html.startTags("a"):
    yield link

proc parseVoteLinks*(html: string): Table[string, VoteLinks] =
  ## The vote links of every story or comment on a page, by item id. Only
  ## links that carry the signed-in reader's `auth` token count: the page
  ## shows arrows to readers who are not signed in too. Hacker News hides,
  ## rather than removes, the arrows of an item the reader has voted on.
  for (tag, text) in html.linkTags():
    let
      id = tag.attribute("id")
      href = tag.attribute("href")
      separator = id.find('_')
    if separator < 0 or not href.startsWith("vote?") or "auth=" notin href:
      continue
    let
      kind = id[0 ..< separator]
      item = id[separator + 1 .. ^1]
      url = HnUrl & href
    if kind notin ["up", "down", "un"]:
      continue
    var links = result.getOrDefault(item)
    if kind == "un":
      links.unvote = url
      links.undown = text == "undown"
    elif kind == "down":
      links.hadDown = true
      if not tag.hasClass("nosee"):
        links.down = url
    elif not tag.hasClass("nosee"):
      links.up = url
    result[item] = links

func voteUrl*(links: VoteLinks, direction: VoteDirection): string =
  case direction
  of vdUp: links.up
  of vdDown: links.down
  of vdUnvote: links.unvote

func afterVote*(links: VoteLinks, direction: VoteDirection): VoteLinks =
  ## The links Hacker News offers once a vote in `direction` succeeds. A vote
  ## hides both arrows and offers to take it back through the same item's
  ## `how=un` address; taking it back restores the arrows.
  result = links
  case direction
  of vdUp, vdDown:
    let source = links.voteUrl(direction)
    if source.len == 0:
      return
    result.unvote = source.replace("how=up", "how=un").replace("how=down", "how=un")
    result.undown = direction == vdDown
    result.hadDown = links.down.len > 0
    result.up = ""
    result.down = ""
  of vdUnvote:
    if links.unvote.len > 0:
      result = VoteLinks(up: links.unvote.replace("how=un", "how=up"))
      if links.hadDown:
        result.down = links.unvote.replace("how=un", "how=down")

func signedInUser*(html: string): string =
  ## The signed-in reader's name from a page's `me` link, or empty.
  for (tag, text) in html.linkTags():
    if tag.attribute("id") == "me":
      return text

func signedInKarma*(html: string): string =
  ## The signed-in reader's karma, shown beside their name at the top of a
  ## page, or empty.
  for (tag, text) in html.startTags("span"):
    if tag.attribute("id") == "karma":
      return text

func replyUrl*(parentId, storyId: string): string =
  ## The page with the form to reply to comment `parentId` on story `storyId`.
  HnUrl & "reply?" &
    encodeQuery({"id": parentId, "goto": "item?id=" & storyId & "#" & parentId})

func replyFormFields*(html: string): seq[(string, string)] =
  ## The hidden fields of the reply form on a reply page, such as the parent
  ## comment and the token that lets the reader post. Empty when the page
  ## offers no form, as when the session has ended.
  var start = 0
  for (tag, text) in html.startTags("form"):
    discard text
    if tag.attribute("action") == "comment":
      start = html.find(tag) + tag.len
      break
  if start == 0:
    return
  let stop = html.find("</form>", start)
  for (tag, text) in html.startTags("input", start, stop):
    discard text
    let name = tag.attribute("name")
    if tag.attribute("type") == "hidden" and name.len > 0:
      result.add (name, tag.attribute("value"))

func replyForm*(fields: openArray[(string, string)], text: string): string =
  ## The body that posts `text` with a reply page's hidden fields.
  var pairs = @fields
  pairs.add ("text", text)
  encodeQuery(pairs)

func replyPosted*(status: int, location: string): bool =
  ## Only a redirect to an item confirms a post. A session can expire
  ## between fetching the form and submitting it.
  if status notin [301, 302, 303]:
    return
  var target = location
  target.removePrefix(HnUrl)
  target.removePrefix("/")
  target.startsWith("item?id=")

func replyFailure*(html: string): string =
  ## Why Hacker News turned down a reply, from the page it answers with.
  if "too fast" in html.toLowerAscii():
    "Hacker News says you are posting too fast. Wait a little, then try again."
  else:
    "Hacker News did not take the reply."

func sessionCookie*(setCookieHeaders: openArray[string]): string =
  ## The `user=…` pair Hacker News sets on a successful login, ready to send
  ## back as a `Cookie` header. Empty when the response set none.
  for header in setCookieHeaders:
    for part in header.split(';'):
      let pair = part.strip()
      if pair.startsWith(SessionCookieName & "=") and
          pair.len > SessionCookieName.len + 1:
        return pair

func sessionUser*(cookie: string): string =
  ## The account name in a session cookie, which reads `user=name&token`.
  if cookie.startsWith(SessionCookieName & "="):
    let value = cookie[SessionCookieName.len + 1 .. ^1]
    let stop = value.find('&')
    result = decodeUrl(
      if stop < 0:
        value
      else:
        value[0 ..< stop]
    )

func loginForm*(account, password: string): string =
  ## The form body Hacker News's login page posts.
  encodeQuery({"acct": account, "pw": password, "goto": "news"})

func loginFailure*(html: string): string =
  ## Why Hacker News turned down a login, from the page it answers with.
  if "Bad login" in html:
    "The user name or password is wrong."
  elif "Validation required" in html or "recaptcha" in html.toLowerAscii():
    "Hacker News wants a captcha solved first. Log in once in the browser, then try again."
  else:
    "Hacker News did not accept the login."
