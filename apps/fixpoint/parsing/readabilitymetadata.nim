# Nim port of Mozilla's Readability.js.
# Copyright (c) 2010 Arc90 Inc
# SPDX-License-Identifier: Apache-2.0
# See READABILITY-LICENSE.md.

import std/[json, strutils, tables, unicode, uri, xmltree]

import merenda/nimkit/text/doctrees/htmltokenizer

import ./readabilitydom

type ReaderArticle* = object
  title*, byline*, excerpt*, siteName*, lang*: string
  content*: string ## Cleaned article body as HTML.
  textLength*: int ## Body text length in UTF-16 code units.

const TitleSeparators = ["|", "-", "–", "—", "\\", "/", ">", "»"]

proc textSimilarity*(title, heading: string): float =
  let
    titleWords = title.toLowerAscii().split(AllChars - IdentChars)
    words = heading.toLowerAscii().split(AllChars - IdentChars)
  var count, missing, total, distance: int
  for word in words:
    if word.len > 0:
      inc count
      total += word.len
      if word notin titleWords:
        inc missing
        distance += word.len
  if count > 0 and missing > 0:
    result = 1 - float(distance + missing - 1) / float(total + count - 1)
  elif count > 0:
    result = 1

proc titleFromHead(document: XmlNode): string =
  let title = document.firstElement("title")
  let original = (if title.isNil: "" else: title.innerText().trimmed())
  result = original
  var
    firstSeparator = original.len
    firstSeparatorEnd = 0
    lastSeparator = -1
    hierarchical = false
    withoutSeparators = original
  for separator in TitleSeparators:
    let spaced = " " & separator & " "
    let first = original.find(separator)
    if first >= 0 and first < firstSeparator:
      firstSeparator = first
      firstSeparatorEnd = first + separator.len
    let index = original.rfind(spaced)
    if index >= 0:
      lastSeparator = max(lastSeparator, index)
      withoutSeparators = withoutSeparators.replace(spaced, "")
      if separator in ["\\", "/", ">", "»"]:
        hierarchical = true
  if lastSeparator >= 0:
    result = original[0 ..< lastSeparator]
    if unicode.splitWhitespace(result).len < 3:
      result = original[firstSeparatorEnd .. ^1]
  elif ": " in original:
    var matched = false
    for heading in document.descendants(["h1", "h2"]):
      if heading.innerText().trimmed() == original:
        matched = true
        break
    if not matched:
      result = original[original.rfind(':') + 1 .. ^1]
      let colon = original.find(':')
      if unicode.splitWhitespace(result).len < 3:
        result = original[colon + 1 .. ^1]
      elif unicode.splitWhitespace(original[0 ..< colon]).len > 5:
        result = original
  elif original.textLength() notin 15 .. 150:
    let headings = document.descendants(["h1"])
    if headings.len == 1:
      result = headings[0].plainText()
  result = newText(result).plainText()
  let words = unicode.splitWhitespace(result).len
  if words <= 4 and
      (not hierarchical or words != unicode.splitWhitespace(withoutSeparators).len - 1):
    result = original

func firstValue(values: Table[string, string], keys: openArray[string]): string =
  for key in keys:
    let value = values.getOrDefault(key)
    if value.len > 0:
      return value

const ArticleTypes = [
  "Article", "AdvertiserContentArticle", "NewsArticle", "AnalysisNewsArticle",
  "AskPublicNewsArticle", "BackgroundNewsArticle", "OpinionNewsArticle",
  "ReportageNewsArticle", "ReviewNewsArticle", "Report", "SatiricalArticle",
  "ScholarlyArticle", "MedicalScholarlyArticle", "SocialMediaPosting", "BlogPosting",
  "LiveBlogPosting", "DiscussionForumPosting", "TechArticle", "APIReference",
]

proc firstLinkedArticle(items: JsonNode): JsonNode =
  if not items.isNil and items.kind == JArray:
    for item in items:
      if item{"@type"}.getStr() in ArticleTypes:
        return item

proc readLinkedMetadata(document: XmlNode): ReaderArticle =
  for script in document.descendants(["script"]):
    var text = script.innerText().trimmed()
    text.removePrefix("<![CDATA[")
    text.removeSuffix("]]>")
    try:
      var article = parseJson(text)
      if article.kind == JArray:
        article = article.firstLinkedArticle()
      if article.isNil:
        continue
      let context = article{"@context"}
      let vocab = (
        if not context.isNil and context.kind == JObject:
          context{"@vocab"}.getStr()
        else: context.getStr()
      )
      if vocab notin [
        "http://schema.org", "https://schema.org", "http://schema.org/",
        "https://schema.org/",
      ]:
        continue
      if article{"@type"}.getStr().len == 0:
        article = article{"@graph"}.firstLinkedArticle()
      if article.isNil or article{"@type"}.getStr() notin ArticleTypes:
        continue

      let
        name = article{"name"}.getStr().trimmed()
        headline = article{"headline"}.getStr().trimmed()
      result.title = (if name.len > 0: name else: headline)
      if name.len > 0 and headline.len > 0 and name != headline:
        let title = document.titleFromHead()
        if textSimilarity(headline, title) > 0.75 and textSimilarity(name, title) <= 0.75:
          result.title = headline
      let author = article{"author"}
      result.byline = author{"name"}.getStr().trimmed()
      if not author.isNil and author.kind == JArray:
        var names: seq[string]
        for item in author:
          let name = item{"name"}.getStr().trimmed()
          if name.len > 0:
            names.add name
        result.byline = names.join(", ")
      result.excerpt = article{"description"}.getStr().trimmed()
      result.siteName = article{"publisher", "name"}.getStr().trimmed()
      return
    except JsonParsingError:
      discard

proc propertyKey(value: string): string =
  let normalized = value.toLowerAscii().replace(" :", ":").replace(": ", ":")
  for property in strutils.splitWhitespace(normalized):
    let parts = property.split(':')
    for i in 0 ..< parts.len - 1:
      if parts[i] in ["article", "dc", "dcterm", "og", "twitter"] and
          parts[i + 1] in
          ["author", "creator", "description", "published_time", "title", "site_name"]:
        return parts[i] & ":" & parts[i + 1]

proc nameKey(value: string): string =
  let name = strutils.splitWhitespace(value.toLowerAscii()).join().replace('.', ':')
  if name in ["author", "creator", "pub-date", "description", "title", "site_name"]:
    return name
  for prefix in [
    "dc", "dcterm", "og", "twitter", "parsely", "weibo:article", "weibo:webpage"
  ]:
    if name.startsWith(prefix & ":") or name.startsWith(prefix & "-"):
      return name

proc decodeMetadata(text: string): string =
  let named = text.multiReplace(
    [("&quot;", "\""), ("&amp;", "&"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">")]
  )
  var start = 0
  while start < named.len:
    let at = named.find("&#", start)
    if at < 0:
      result.add named[start .. ^1]
      break
    result.add named[start ..< at]
    var stop = at + 2
    let hex = stop < named.len and named[stop] in {'x', 'X'}
    if hex:
      inc stop
    let digits = stop
    while stop < named.len and named[stop] in (if hex: HexDigits else: Digits):
      inc stop
    if stop > digits and stop < named.len and named[stop] == ';':
      result.add decodeCharRefs(named[at .. stop])
      start = stop + 1
    else:
      result.add "&#"
      start = at + 2

proc readMetadata*(document: XmlNode): ReaderArticle =
  var values: Table[string, string]
  for meta in document.descendants(["meta"]):
    let value = meta.attr("content").trimmed()
    if value.len > 0:
      var key = meta.attr("property").propertyKey()
      if key.len == 0:
        key = meta.attr("name").nameKey()
      if key.len > 0:
        values[key] = value
  result = document.readLinkedMetadata()
  if result.title.len == 0:
    result.title = values.firstValue(
      [
        "dc:title", "dcterm:title", "og:title", "weibo:article:title",
        "weibo:webpage:title", "title", "twitter:title", "parsely-title",
      ]
    )
  if result.title.len == 0:
    result.title = document.titleFromHead()
  if result.byline.len == 0:
    result.byline =
      values.firstValue(["dc:creator", "dcterm:creator", "author", "parsely-author"])
  if result.byline.len == 0:
    let author = values.getOrDefault("article:author")
    if parseUri(author).scheme.len == 0:
      result.byline = author
  if result.excerpt.len == 0:
    result.excerpt = values.firstValue(
      [
        "dc:description", "dcterm:description", "og:description",
        "weibo:article:description", "weibo:webpage:description", "description",
        "twitter:description",
      ]
    )
  if result.siteName.len == 0:
    result.siteName = values.getOrDefault("og:site_name")
  let html = document.firstElement("html")
  if not html.isNil:
    result.lang = html.attr("lang")
  result.title = decodeMetadata(result.title)
  result.byline = decodeMetadata(result.byline)
  result.excerpt = decodeMetadata(result.excerpt)
  result.siteName = decodeMetadata(result.siteName)
