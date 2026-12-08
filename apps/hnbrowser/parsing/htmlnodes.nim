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
