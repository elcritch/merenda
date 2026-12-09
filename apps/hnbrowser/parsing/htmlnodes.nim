## Small helpers for finding elements in parsed HTML.

import std/[strutils, xmltree]

func hasClass*(node: XmlNode, name: string): bool =
  ## Whether `node` lists `name` among its classes.
  name in node.attr("class").splitWhitespace()

proc firstWithClass*(node: XmlNode, tag, name: string): XmlNode =
  ## The first `tag` element under `node` with class `name`, or nil.
  for item in node.findAll(tag):
    if item.hasClass(name):
      return item

proc userName*(node: XmlNode): string =
  ## The name in the first link to a user profile under `node`. Hacker News
  ## dropped the `hnuser` class from these links, so match on the address.
  for link in node.findAll("a"):
    if link.hasClass("hnuser") or link.attr("href").startsWith("user?id="):
      return link.innerText()
