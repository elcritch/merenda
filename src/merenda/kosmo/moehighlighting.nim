## Moe's tokenizer adapted to NimKit's frontend-neutral syntax spans.

import std/unicode

import moepkg/syntax/tokenizer as moeTokenizer
from moepkg/syntax/dispatch import getNextToken

import merenda/nimkit/text

func syntaxTokenClass(token: moeTokenizer.TokenClass): SyntaxTokenClass =
  case token
  of gtKeyword, gtBoolean, gtPragma, gtCommand:
    stcKeyword
  of gtIdentifier, gtSpecialVar, gtBuiltin, gtFunctionName, gtTypeName, gtKey, gtValue,
      gtLabel, gtReference, gtTable:
    stcIdentifier
  of gtStringLit, gtLongStringLit, gtCharLit, gtEscapeSequence, gtRegularExpression,
      gtRawData, gtCData, gtHyperlink, gtDate:
    stcString
  of gtDecNumber, gtBinNumber, gtHexNumber, gtOctNumber, gtFloatNumber:
    stcNumber
  of gtComment, gtLongComment, gtDocComment, gtDocLongComment:
    stcComment
  of gtOperator:
    stcOperator
  of gtPunctuation, gtTagStart, gtTagEnd:
    stcPunctuation
  of gtAssembler, gtPreprocessor, gtDirective:
    stcPreprocessor
  else:
    stcOther

proc byteRuneMap(source: string): seq[int] =
  result = newSeq[int](source.len + 1)
  var
    byteIndex = 0
    runeIndex = 0
  while byteIndex < source.len:
    let nextByte = min(byteIndex + max(runeLenAt(source, byteIndex), 1), source.len)
    for index in byteIndex ..< nextByte:
      result[index] = runeIndex
    byteIndex = nextByte
    inc runeIndex
  result[source.len] = runeIndex

proc addSpan(
    spans: var seq[SyntaxTokenSpan],
    byteToRune: openArray[int],
    startByte, stopByte: int,
    tokenClass: SyntaxTokenClass,
) =
  let
    start = max(0, min(startByte, byteToRune.high))
    stop = max(start, min(stopByte, byteToRune.high))
    startRune = byteToRune[start]
    stopRune = byteToRune[stop]
  if stopRune <= startRune:
    return
  if spans.len > 0 and spans[^1].tokenClass == tokenClass and
      spans[^1].range.maxIndex == startRune:
    spans[^1].range.length =
      (int(spans[^1].range.length) + stopRune - startRune).Natural
  else:
    spans.add SyntaxTokenSpan(
      range: initTextRange(startRune, stopRune - startRune), tokenClass: tokenClass
    )

proc moeSyntaxHighlighter*(source, language: string): seq[SyntaxTokenSpan] =
  ## Classify `source` with Moe without exposing Moe values to NimKit.
  let sourceLanguage = moeTokenizer.getSourceLanguage(language)
  if source.len == 0 or sourceLanguage == moeTokenizer.langNone:
    return

  let byteToRune = source.byteRuneMap()
  var tokenizer: moeTokenizer.GeneralTokenizer
  tokenizer.initGeneralTokenizer(source)
  while true:
    tokenizer.getNextToken(sourceLanguage)
    if tokenizer.kind == moeTokenizer.gtEof:
      break
    result.addSpan(
      byteToRune,
      tokenizer.start,
      tokenizer.start + tokenizer.length,
      tokenizer.kind.syntaxTokenClass(),
    )

proc installMoeSyntaxHighlighter*(view: SynEditView) =
  ## Install Moe classification on a NimKit source editor.
  if not view.isNil:
    view.syntaxHighlighter = moeSyntaxHighlighter

proc installMoeSyntaxHighlighter*(view: MarkdownView) =
  ## Install Moe classification for language-tagged Markdown code fences.
  if not view.isNil:
    view.syntaxHighlighter = moeSyntaxHighlighter
