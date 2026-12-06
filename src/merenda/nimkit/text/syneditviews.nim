## SynEdit-style source editor widget adapted from nim-lang/uirelays.
##
## The public language/theme/token model follows the uirelays SynEdit widget,
## while editing, selection, scrolling, and text input are delegated to
## Merenda's TextEditor/TextView stack.

import std/[math, strutils]

import sigils/core
import sigils/selectors

import ../accessibility/accessibilityprotocols
import ../containers/scrollviews
import ../drawing
import ../core/selectors
import ../core/types
import ../themes
import ../text/texteditors
import ../text/textstorage
import ../text/syntaxhighlighting
import ../text/textbytecursors
import ../text/texttypes
import ../text/textviews
import ../view/views

export texteditors
export textstorage
export syntaxhighlighting
export texttypes
export textviews

type
  SourceLanguage* = enum
    langNone
    langNim
    langCpp
    langCsharp
    langC
    langJava
    langJs
    langXml
    langHtml
    langConsole
    langPython
    langRust
    langMarkdown

  SynEditTokenClass {.pure.} = enum
    None
    Whitespace
    DecNumber
    BinNumber
    HexNumber
    OctNumber
    FloatNumber
    Identifier
    Keyword
    StringLit
    LongStringLit
    CharLit
    Backticks
    EscapeSequence
    Operator
    Punctuation
    Comment
    LongComment
    RegularExpression
    TagStart
    TagStandalone
    TagEnd
    Key
    Value
    RawData
    Assembler
    Preprocessor
    Directive
    Command
    Rule
    Link
    Label
    Reference
    Text
    Other
    Green
    Yellow
    Red
    MarkdownFence

  SynEditTheme* = object
    foreground*: array[SyntaxTokenClass, Color]
    background*: Color
    selectionBackground*: Color
    bracketBackground*: Color
    cursorColor*: Color
    lineNumberColor*: Color
    markerBackground*: Color
    scrollBarColor*: Color
    scrollBarActiveColor*: Color
    scrollTrackColor*: Color

  SynEditTokenSpan = object
    range*: TextRange
    token*: SynEditTokenClass

  SynEditView* = ref object of View
    xEditor: TextEditor
    xGutter: SynEditGutterView
    xLanguage: SourceLanguage
    xTheme: SynEditTheme
    xShowLineNumbers: bool
    xLineNumberWidth: float32
    xFontSize: float32
    xApplyingHighlight: bool
    xSyntaxHighlighter: SyntaxHighlighter
    xTokenCache: seq[SyntaxTokenSpan]
    xTokenCacheValid: bool

  SynEditGutterView = ref object of View
    xOwner: SynEditView

const
  DefaultSynEditWidth = 640.0'f32
  DefaultSynEditHeight = 360.0'f32
  DefaultSynEditLineNumberWidth = 52.0'f32
  DefaultSynEditFontSize = 14.0'f32

  NimKeywords = [
    "addr", "and", "as", "asm", "atomic", "bind", "block", "break", "case", "cast",
    "concept", "const", "continue", "converter", "defer", "discard", "distinct", "div",
    "do", "elif", "else", "end", "enum", "except", "export", "finally", "for", "from",
    "func", "generic", "if", "import", "in", "include", "interface", "is", "isnot",
    "iterator", "let", "macro", "method", "mixin", "mod", "nil", "not", "notin",
    "object", "of", "or", "out", "proc", "ptr", "raise", "ref", "return", "shl", "shr",
    "static", "template", "try", "tuple", "type", "using", "var", "when", "while",
    "with", "without", "xor", "yield",
  ]

  CKeywords = [
    "_Bool", "_Complex", "_Imaginary", "auto", "break", "case", "char", "const",
    "continue", "default", "do", "double", "else", "enum", "extern", "float", "for",
    "goto", "if", "inline", "int", "long", "register", "restrict", "return", "short",
    "signed", "sizeof", "static", "struct", "switch", "typedef", "union", "unsigned",
    "void", "volatile", "while",
  ]

  CppKeywords = [
    "asm", "auto", "break", "case", "catch", "char", "class", "const", "continue",
    "default", "delete", "do", "double", "else", "enum", "extern", "false", "float",
    "for", "friend", "goto", "if", "inline", "int", "long", "mutable", "namespace",
    "new", "operator", "private", "protected", "public", "register", "return", "short",
    "signed", "sizeof", "static", "struct", "switch", "template", "this", "throw",
    "true", "try", "typedef", "typename", "union", "unsigned", "using", "virtual",
    "void", "volatile", "while",
  ]

  JsKeywords = [
    "abstract", "arguments", "boolean", "break", "byte", "case", "catch", "char",
    "class", "const", "continue", "debugger", "default", "delete", "do", "double",
    "else", "enum", "eval", "export", "extends", "false", "final", "finally", "float",
    "for", "function", "goto", "if", "implements", "import", "in", "instanceof", "int",
    "interface", "let", "long", "native", "new", "null", "package", "private",
    "protected", "public", "return", "short", "static", "super", "switch",
    "synchronized", "this", "throw", "throws", "transient", "true", "try", "typeof",
    "var", "void", "volatile", "while", "with", "yield",
  ]

  PythonKeywords = [
    "False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
    "continue", "def", "del", "elif", "else", "except", "finally", "for", "from",
    "global", "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass",
    "raise", "return", "try", "while", "with", "yield",
  ]

  RustKeywords = [
    "as", "break", "const", "continue", "crate", "else", "enum", "extern", "false",
    "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut",
    "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait",
    "true", "type", "unsafe", "use", "where", "while",
  ]

func rgb(r, g, b: int): Color =
  color(r.float32 / 255.0'f32, g.float32 / 255.0'f32, b.float32 / 255.0'f32, 1.0)

func catppuccinMochaSynEditTheme*(): SynEditTheme =
  let base = rgb(205, 214, 244)
  for token in SyntaxTokenClass:
    result.foreground[token] = base
  result.foreground[stcKeyword] = rgb(203, 166, 247)
  result.foreground[stcString] = rgb(166, 227, 161)
  result.foreground[stcNumber] = rgb(250, 179, 135)
  result.foreground[stcComment] = rgb(108, 112, 134)
  result.foreground[stcOperator] = rgb(137, 180, 250)
  result.foreground[stcPunctuation] = rgb(147, 153, 178)
  result.foreground[stcPreprocessor] = rgb(203, 166, 247)
  result.background = rgb(30, 30, 46)
  result.selectionBackground = rgb(88, 91, 112)
  result.bracketBackground = rgb(69, 71, 90)
  result.cursorColor = base
  result.lineNumberColor = rgb(108, 112, 134)
  result.markerBackground = rgb(62, 68, 43)
  result.scrollBarColor = rgb(69, 71, 90)
  result.scrollBarActiveColor = rgb(108, 112, 134)
  result.scrollTrackColor = rgb(36, 36, 54)

func synEditTheme*(): SynEditTheme =
  catppuccinMochaSynEditTheme()

func fileExtToLanguage*(ext: string): SourceLanguage =
  case ext.toLowerAscii()
  of ".nim", ".nims", ".nimble": langNim
  of ".cpp", ".hpp", ".cxx", ".cc", ".hh", ".hxx", ".h": langCpp
  of ".c": langC
  of ".js", ".jsx": langJs
  of ".java": langJava
  of ".cs": langCsharp
  of ".xml": langXml
  of ".html", ".htm": langHtml
  of ".py", ".pyw": langPython
  of ".rs": langRust
  of ".md", ".markdown": langMarkdown
  else: langNone

func strToLanguage*(language: string): SourceLanguage =
  case language.toLowerAscii()
  of "nim", "nims", "nimble": langNim
  of "c": langC
  of "cpp", "cxx", "c++", "cc", "hpp", "hxx": langCpp
  of "cs", "csharp", "c#": langCsharp
  of "java": langJava
  of "js", "javascript", "jsx": langJs
  of "py", "python": langPython
  of "rs", "rust": langRust
  of "xml": langXml
  of "html", "htm": langHtml
  of "md", "markdown": langMarkdown
  else: langNone

func sourceLanguageName*(language: SourceLanguage): string =
  ## Return the canonical name passed through the neutral highlighter boundary.
  case language
  of langNone: ""
  of langNim: "nim"
  of langCpp: "cpp"
  of langCsharp: "csharp"
  of langC: "c"
  of langJava: "java"
  of langJs: "javascript"
  of langXml: "xml"
  of langHtml: "html"
  of langConsole: "console"
  of langPython: "python"
  of langRust: "rust"
  of langMarkdown: "markdown"

func isOperatorChar(ch: char): bool =
  ch in {
    '+',
    '-',
    '*',
    '/',
    '\\',
    '<',
    '>',
    '!',
    '?',
    '^',
    '.',
    '|',
    '=',
    '%',
    '&',
    '$',
    '@',
    '~',
    ':',
    '\x80' .. '\xFF',
  }

func isHighlightWhitespace(ch: char): bool =
  ch in {' ', '\t', '\n', '\v', '\f', '\r'}

func isKeyword(word: string, keywords: openArray[string]): bool =
  for keyword in keywords:
    if word == keyword:
      return true

func span(start, stop: int, token: SynEditTokenClass): SynEditTokenSpan =
  SynEditTokenSpan(range: initTextRange(start, max(stop - start, 0)), token: token)

func syntaxTokenClass(token: SynEditTokenClass): SyntaxTokenClass =
  case token
  of SynEditTokenClass.Keyword:
    stcKeyword
  of SynEditTokenClass.Identifier:
    stcIdentifier
  of SynEditTokenClass.StringLit, SynEditTokenClass.LongStringLit,
      SynEditTokenClass.CharLit, SynEditTokenClass.Backticks,
      SynEditTokenClass.EscapeSequence, SynEditTokenClass.RegularExpression,
      SynEditTokenClass.RawData, SynEditTokenClass.Green:
    stcString
  of SynEditTokenClass.DecNumber, SynEditTokenClass.BinNumber,
      SynEditTokenClass.HexNumber, SynEditTokenClass.OctNumber,
      SynEditTokenClass.FloatNumber:
    stcNumber
  of SynEditTokenClass.Comment, SynEditTokenClass.LongComment:
    stcComment
  of SynEditTokenClass.Operator:
    stcOperator
  of SynEditTokenClass.Punctuation, SynEditTokenClass.TagStart,
      SynEditTokenClass.TagStandalone, SynEditTokenClass.TagEnd,
      SynEditTokenClass.MarkdownFence:
    stcPunctuation
  of SynEditTokenClass.Preprocessor, SynEditTokenClass.Directive,
      SynEditTokenClass.Assembler:
    stcPreprocessor
  else:
    stcOther

type
  SynEditHighlightBuffer = object
    source: ptr string
    spans: seq[SynEditTokenSpan]

  GeneralTokenizer = object
    kind: SynEditTokenClass
    start, length: int
    buf: ptr SynEditHighlightBuffer
    pos: int
    state: SynEditTokenClass

proc len(buffer: ptr SynEditHighlightBuffer): int {.inline.} =
  buffer[].source[].len

proc `[]`(buffer: ptr SynEditHighlightBuffer, index: int): char {.inline.} =
  if index < 0 or index >= buffer.len:
    '\L'
  else:
    buffer[].source[][index]

proc addStyleRange(
    buffer: var SynEditHighlightBuffer, start, stop: int, token: SynEditTokenClass
) =
  let
    first = max(0, min(start, buffer.source[].len))
    last = max(first, min(stop, buffer.source[].len))
  if last <= first:
    return
  if buffer.spans.len > 0 and buffer.spans[^1].token == token and
      buffer.spans[^1].range.maxIndex == first:
    buffer.spans[^1].range.length =
      (buffer.spans[^1].range.length.int + last - first).Natural
  else:
    buffer.spans.add span(first, last, token)

proc nimKeywordToken(identifier: string): SynEditTokenClass =
  if identifier.isKeyword(NimKeywords):
    SynEditTokenClass.Keyword
  else:
    SynEditTokenClass.Identifier

proc nimMultilineComment(
    tokenizer: var GeneralTokenizer, position: int, isDoc: bool
): int =
  var
    pos = position
    nesting = 0
  while pos < tokenizer.buf.len:
    case tokenizer.buf[pos]
    of '#':
      if isDoc:
        if tokenizer.buf[pos + 1] == '#' and tokenizer.buf[pos + 2] == '[':
          inc nesting
      elif tokenizer.buf[pos + 1] == '[':
        inc nesting
      inc pos
    of ']':
      if isDoc:
        if tokenizer.buf[pos + 1] == '#' and tokenizer.buf[pos + 2] == '#':
          if nesting == 0:
            pos += 3
            break
          dec nesting
      elif tokenizer.buf[pos + 1] == '#':
        if nesting == 0:
          pos += 2
          break
        dec nesting
      inc pos
    else:
      inc pos
  pos

proc nimNumberPostfix(tokenizer: var GeneralTokenizer, position: int): int =
  var pos = position
  if tokenizer.buf[pos] == '\'':
    inc pos
  case tokenizer.buf[pos]
  of 'd', 'D':
    tokenizer.kind = SynEditTokenClass.FloatNumber
    inc pos
  of 'f', 'F':
    tokenizer.kind = SynEditTokenClass.FloatNumber
    inc pos
    if tokenizer.buf[pos] in {'0' .. '9'}:
      inc pos
    if tokenizer.buf[pos] in {'0' .. '9'}:
      inc pos
  of 'i', 'I', 'u', 'U':
    inc pos
    if tokenizer.buf[pos] in {'0' .. '9'}:
      inc pos
    if tokenizer.buf[pos] in {'0' .. '9'}:
      inc pos
  else:
    discard
  pos

proc nimNumber(tokenizer: var GeneralTokenizer, position: int): int =
  const DecChars = {'0' .. '9', '_'}
  var pos = position
  tokenizer.kind = SynEditTokenClass.DecNumber
  while tokenizer.buf[pos] in DecChars:
    inc pos
  if tokenizer.buf[pos] == '.':
    if tokenizer.buf[pos + 1] == '.':
      return pos
    tokenizer.kind = SynEditTokenClass.FloatNumber
    inc pos
    while tokenizer.buf[pos] in DecChars:
      inc pos
  if tokenizer.buf[pos] in {'e', 'E'}:
    tokenizer.kind = SynEditTokenClass.FloatNumber
    inc pos
    if tokenizer.buf[pos] in {'+', '-'}:
      inc pos
    while tokenizer.buf[pos] in DecChars:
      inc pos
  tokenizer.nimNumberPostfix(pos)

proc nextNimToken(tokenizer: var GeneralTokenizer) =
  const
    HexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f', '_'}
    OctChars = {'0' .. '7', '_'}
    BinChars = {'0', '1', '_'}
    SymChars = {'a' .. 'z', 'A' .. 'Z', '0' .. '9', '\x80' .. '\xFF'}
  var pos = tokenizer.pos
  tokenizer.start = tokenizer.pos
  if tokenizer.state == SynEditTokenClass.StringLit:
    tokenizer.kind = SynEditTokenClass.StringLit
    while pos < tokenizer.buf.len:
      case tokenizer.buf[pos]
      of '\\':
        tokenizer.kind = SynEditTokenClass.EscapeSequence
        inc pos
        case tokenizer.buf[pos]
        of 'x', 'X':
          inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
        of '0' .. '9':
          while tokenizer.buf[pos] in {'0' .. '9'}:
            inc pos
        else:
          inc pos
        break
      of '\L', '\C':
        tokenizer.state = SynEditTokenClass.None
        break
      of '"':
        inc pos
        tokenizer.state = SynEditTokenClass.None
        break
      else:
        inc pos
  elif tokenizer.state == SynEditTokenClass.LongStringLit:
    tokenizer.kind = SynEditTokenClass.LongStringLit
    while pos < tokenizer.buf.len:
      if tokenizer.buf[pos] == '"':
        inc pos
        if tokenizer.buf[pos] == '"' and tokenizer.buf[pos + 1] == '"' and
            tokenizer.buf[pos + 2] != '"':
          pos += 2
          break
      else:
        inc pos
    tokenizer.state = SynEditTokenClass.None
  elif tokenizer.state in {SynEditTokenClass.LongComment, SynEditTokenClass.Comment}:
    tokenizer.kind = tokenizer.state
    pos = tokenizer.nimMultilineComment(
      pos, tokenizer.kind == SynEditTokenClass.LongComment
    )
    tokenizer.state = SynEditTokenClass.None
  else:
    case tokenizer.buf[pos]
    of ' ', '\t', '\n', '\v', '\f', '\r':
      tokenizer.kind = SynEditTokenClass.Whitespace
      while pos < tokenizer.buf.len and tokenizer.buf[pos].isHighlightWhitespace():
        inc pos
    of '#':
      if tokenizer.buf[pos + 1] == '#':
        tokenizer.kind = SynEditTokenClass.LongComment
        inc pos
      else:
        tokenizer.kind = SynEditTokenClass.Comment
      if tokenizer.buf[pos + 1] == '[':
        tokenizer.state = tokenizer.kind
        pos = tokenizer.nimMultilineComment(
          pos + 2, tokenizer.kind == SynEditTokenClass.LongComment
        )
        tokenizer.state = SynEditTokenClass.None
      else:
        while tokenizer.buf[pos] != '\L':
          inc pos
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var identifier = ""
      while tokenizer.buf[pos] in SymChars + {'_'}:
        identifier.add tokenizer.buf[pos]
        inc pos
      if tokenizer.buf[pos] == '"':
        if tokenizer.buf[pos + 1] == '"' and tokenizer.buf[pos + 2] == '"':
          pos += 3
          tokenizer.kind = SynEditTokenClass.LongStringLit
          while pos < tokenizer.buf.len:
            if tokenizer.buf[pos] == '"':
              inc pos
              if tokenizer.buf[pos] == '"' and tokenizer.buf[pos + 1] == '"' and
                  tokenizer.buf[pos + 2] != '"':
                pos += 2
                break
            else:
              inc pos
        else:
          tokenizer.kind = SynEditTokenClass.RawData
          inc pos
          while tokenizer.buf[pos] != '\L':
            if tokenizer.buf[pos] == '"' and tokenizer.buf[pos + 1] != '"':
              break
            inc pos
          if tokenizer.buf[pos] == '"':
            inc pos
      else:
        tokenizer.kind = nimKeywordToken(identifier)
    of '0':
      inc pos
      case tokenizer.buf[pos]
      of 'b', 'B':
        tokenizer.kind = SynEditTokenClass.BinNumber
        inc pos
        while tokenizer.buf[pos] in BinChars:
          inc pos
        pos = tokenizer.nimNumberPostfix(pos)
      of 'x', 'X':
        tokenizer.kind = SynEditTokenClass.HexNumber
        inc pos
        while tokenizer.buf[pos] in HexChars:
          inc pos
        pos = tokenizer.nimNumberPostfix(pos)
      of 'o', 'O':
        tokenizer.kind = SynEditTokenClass.OctNumber
        inc pos
        while tokenizer.buf[pos] in OctChars:
          inc pos
        pos = tokenizer.nimNumberPostfix(pos)
      else:
        pos = tokenizer.nimNumber(pos)
    of '1' .. '9':
      pos = tokenizer.nimNumber(pos)
    of '\'':
      inc pos
      tokenizer.kind = SynEditTokenClass.CharLit
      while true:
        case tokenizer.buf[pos]
        of '\L':
          break
        of '\'':
          inc pos
          break
        of '\\':
          pos += 2
        else:
          inc pos
    of '"':
      inc pos
      if tokenizer.buf[pos] == '"' and tokenizer.buf[pos + 1] == '"':
        pos += 2
        tokenizer.kind = SynEditTokenClass.LongStringLit
        while pos < tokenizer.buf.len:
          if tokenizer.buf[pos] == '"':
            inc pos
            if tokenizer.buf[pos] == '"' and tokenizer.buf[pos + 1] == '"' and
                tokenizer.buf[pos + 2] != '"':
              pos += 2
              break
          else:
            inc pos
      else:
        tokenizer.kind = SynEditTokenClass.StringLit
        while true:
          case tokenizer.buf[pos]
          of '\L':
            break
          of '"':
            inc pos
            break
          of '\\':
            tokenizer.state = tokenizer.kind
            break
          else:
            inc pos
    of '(', '[', '{':
      inc pos
      tokenizer.kind = SynEditTokenClass.Punctuation
      if tokenizer.buf[pos] == '.' and tokenizer.buf[pos + 1] != '.':
        inc pos
    of ')', ']', '}', '`', ':', ',', ';':
      inc pos
      tokenizer.kind = SynEditTokenClass.Punctuation
    of '.':
      if tokenizer.buf[pos + 1] in {')', ']', '}'}:
        pos += 2
        tokenizer.kind = SynEditTokenClass.Punctuation
      else:
        tokenizer.kind = SynEditTokenClass.Operator
        inc pos
    else:
      if tokenizer.buf[pos].isOperatorChar():
        tokenizer.kind = SynEditTokenClass.Operator
        while tokenizer.buf[pos].isOperatorChar():
          inc pos
      else:
        if pos < tokenizer.buf.len:
          inc pos
        tokenizer.kind = SynEditTokenClass.None
  tokenizer.length = pos - tokenizer.pos
  tokenizer.pos = pos

proc nextCLikeToken(tokenizer: var GeneralTokenizer, keywords: openArray[string]) =
  const
    HexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    OctChars = {'0' .. '7'}
    BinChars = {'0', '1'}
    SymChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}
  var pos = tokenizer.pos
  tokenizer.start = tokenizer.pos
  if tokenizer.state == SynEditTokenClass.StringLit:
    tokenizer.kind = SynEditTokenClass.StringLit
    while true:
      case tokenizer.buf[pos]
      of '\\':
        tokenizer.kind = SynEditTokenClass.EscapeSequence
        inc pos
        case tokenizer.buf[pos]
        of 'x', 'X':
          inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
        of '0' .. '9':
          while tokenizer.buf[pos] in {'0' .. '9'}:
            inc pos
        else:
          inc pos
        break
      of '\L':
        tokenizer.state = SynEditTokenClass.None
        break
      of '"':
        inc pos
        tokenizer.state = SynEditTokenClass.None
        break
      else:
        inc pos
  elif tokenizer.state == SynEditTokenClass.LongComment:
    tokenizer.kind = SynEditTokenClass.LongComment
    while pos < tokenizer.buf.len:
      case tokenizer.buf[pos]
      of '*':
        inc pos
        if tokenizer.buf[pos] == '/':
          inc pos
          break
      of '/':
        inc pos
      else:
        inc pos
    tokenizer.state = SynEditTokenClass.None
  else:
    case tokenizer.buf[pos]
    of ' ', '\t', '\n', '\v', '\f', '\r':
      tokenizer.kind = SynEditTokenClass.Whitespace
      while pos < tokenizer.buf.len and tokenizer.buf[pos].isHighlightWhitespace():
        inc pos
    of '/':
      inc pos
      if tokenizer.buf[pos] == '/':
        tokenizer.kind = SynEditTokenClass.Comment
        while tokenizer.buf[pos] != '\L':
          inc pos
      elif tokenizer.buf[pos] == '*':
        tokenizer.kind = SynEditTokenClass.LongComment
        inc pos
        while pos < tokenizer.buf.len:
          case tokenizer.buf[pos]
          of '*':
            inc pos
            if tokenizer.buf[pos] == '/':
              inc pos
              break
          else:
            inc pos
      else:
        tokenizer.kind = SynEditTokenClass.Operator
    of '#':
      inc pos
      tokenizer.kind = SynEditTokenClass.Preprocessor
      while tokenizer.buf[pos] in {' ', '\t'}:
        inc pos
      while tokenizer.buf[pos] in SymChars:
        inc pos
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var identifier = ""
      while tokenizer.buf[pos] in SymChars:
        identifier.add tokenizer.buf[pos]
        inc pos
      tokenizer.kind =
        if identifier.isKeyword(keywords):
          SynEditTokenClass.Keyword
        else:
          SynEditTokenClass.Identifier
    of '0':
      inc pos
      case tokenizer.buf[pos]
      of 'b', 'B':
        inc pos
        while tokenizer.buf[pos] in BinChars:
          inc pos
        tokenizer.kind = SynEditTokenClass.BinNumber
      of 'x', 'X':
        inc pos
        while tokenizer.buf[pos] in HexChars:
          inc pos
        tokenizer.kind = SynEditTokenClass.HexNumber
      of '0' .. '7':
        inc pos
        while tokenizer.buf[pos] in OctChars:
          inc pos
        tokenizer.kind = SynEditTokenClass.OctNumber
      else:
        tokenizer.kind = SynEditTokenClass.DecNumber
        while tokenizer.buf[pos] in {'0' .. '9'}:
          inc pos
    of '1' .. '9':
      tokenizer.kind = SynEditTokenClass.DecNumber
      while tokenizer.buf[pos] in {'0' .. '9'}:
        inc pos
    of '\'':
      tokenizer.kind = SynEditTokenClass.CharLit
      inc pos
      while tokenizer.buf[pos] notin {'\L', '\''}:
        inc pos
      if tokenizer.buf[pos] == '\'':
        inc pos
    of '"':
      inc pos
      tokenizer.kind = SynEditTokenClass.StringLit
      while pos < tokenizer.buf.len:
        case tokenizer.buf[pos]
        of '"':
          inc pos
          break
        of '\\':
          tokenizer.state = tokenizer.kind
          break
        else:
          inc pos
    of '(', ')', '[', ']', '{', '}', ':', ',', ';', '.':
      inc pos
      tokenizer.kind = SynEditTokenClass.Punctuation
    else:
      if tokenizer.buf[pos].isOperatorChar():
        tokenizer.kind = SynEditTokenClass.Operator
        while tokenizer.buf[pos].isOperatorChar():
          inc pos
      else:
        if pos < tokenizer.buf.len:
          inc pos
        tokenizer.kind = SynEditTokenClass.None
  tokenizer.length = pos - tokenizer.pos
  tokenizer.pos = pos

proc nextPythonToken(tokenizer: var GeneralTokenizer) =
  const
    HexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    SymChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}
  var pos = tokenizer.pos
  tokenizer.start = tokenizer.pos
  if tokenizer.state == SynEditTokenClass.StringLit:
    tokenizer.kind = SynEditTokenClass.StringLit
    while true:
      case tokenizer.buf[pos]
      of '\\':
        tokenizer.kind = SynEditTokenClass.EscapeSequence
        inc pos
        case tokenizer.buf[pos]
        of 'x', 'X':
          inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
        of '0' .. '9':
          while tokenizer.buf[pos] in {'0' .. '9'}:
            inc pos
        else:
          inc pos
        break
      of '\L':
        tokenizer.state = SynEditTokenClass.None
        break
      of '"', '\'':
        inc pos
        tokenizer.state = SynEditTokenClass.None
        break
      else:
        inc pos
  else:
    case tokenizer.buf[pos]
    of ' ', '\t', '\n', '\v', '\f', '\r':
      tokenizer.kind = SynEditTokenClass.Whitespace
      while pos < tokenizer.buf.len and tokenizer.buf[pos].isHighlightWhitespace():
        inc pos
    of '#':
      tokenizer.kind = SynEditTokenClass.Comment
      while tokenizer.buf[pos] != '\L':
        inc pos
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var identifier = ""
      while tokenizer.buf[pos] in SymChars:
        identifier.add tokenizer.buf[pos]
        inc pos
      tokenizer.kind =
        if identifier.isKeyword(PythonKeywords):
          SynEditTokenClass.Keyword
        else:
          SynEditTokenClass.Identifier
    of '0':
      inc pos
      case tokenizer.buf[pos]
      of 'x', 'X':
        inc pos
        while tokenizer.buf[pos] in HexChars:
          inc pos
        tokenizer.kind = SynEditTokenClass.HexNumber
      else:
        tokenizer.kind = SynEditTokenClass.DecNumber
        while tokenizer.buf[pos] in {'0' .. '9'}:
          inc pos
    of '1' .. '9':
      tokenizer.kind = SynEditTokenClass.DecNumber
      while tokenizer.buf[pos] in {'0' .. '9'}:
        inc pos
    of '"', '\'':
      inc pos
      tokenizer.kind = SynEditTokenClass.StringLit
      while pos < tokenizer.buf.len:
        case tokenizer.buf[pos]
        of '"', '\'':
          inc pos
          break
        of '\\':
          tokenizer.state = tokenizer.kind
          break
        else:
          inc pos
    of '(', ')', '[', ']', '{', '}', ':', ',', ';', '.':
      inc pos
      tokenizer.kind = SynEditTokenClass.Punctuation
    else:
      if tokenizer.buf[pos].isOperatorChar():
        tokenizer.kind = SynEditTokenClass.Operator
        while tokenizer.buf[pos].isOperatorChar():
          inc pos
      else:
        if pos < tokenizer.buf.len:
          inc pos
        tokenizer.kind = SynEditTokenClass.None
  tokenizer.length = pos - tokenizer.pos
  tokenizer.pos = pos

proc nextRustToken(tokenizer: var GeneralTokenizer) =
  const
    HexChars = {'0' .. '9', 'A' .. 'F', 'a' .. 'f'}
    SymChars = {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '_', '\x80' .. '\xFF'}
  var pos = tokenizer.pos
  tokenizer.start = tokenizer.pos
  if tokenizer.state == SynEditTokenClass.StringLit:
    tokenizer.kind = SynEditTokenClass.StringLit
    while true:
      case tokenizer.buf[pos]
      of '\\':
        tokenizer.kind = SynEditTokenClass.EscapeSequence
        inc pos
        case tokenizer.buf[pos]
        of 'x', 'X':
          inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
          if tokenizer.buf[pos] in HexChars:
            inc pos
        of '0' .. '9':
          while tokenizer.buf[pos] in {'0' .. '9'}:
            inc pos
        else:
          inc pos
        break
      of '\L':
        tokenizer.state = SynEditTokenClass.None
        break
      of '"':
        inc pos
        tokenizer.state = SynEditTokenClass.None
        break
      else:
        inc pos
  else:
    case tokenizer.buf[pos]
    of ' ', '\t', '\n', '\v', '\f', '\r':
      tokenizer.kind = SynEditTokenClass.Whitespace
      while pos < tokenizer.buf.len and tokenizer.buf[pos].isHighlightWhitespace():
        inc pos
    of '/':
      inc pos
      if tokenizer.buf[pos] == '/':
        tokenizer.kind = SynEditTokenClass.Comment
        while tokenizer.buf[pos] != '\L':
          inc pos
      elif tokenizer.buf[pos] == '*':
        tokenizer.kind = SynEditTokenClass.LongComment
        inc pos
        while pos < tokenizer.buf.len:
          case tokenizer.buf[pos]
          of '*':
            inc pos
            if tokenizer.buf[pos] == '/':
              inc pos
              break
          else:
            inc pos
      else:
        tokenizer.kind = SynEditTokenClass.Operator
    of 'a' .. 'z', 'A' .. 'Z', '_', '\x80' .. '\xFF':
      var identifier = ""
      while tokenizer.buf[pos] in SymChars:
        identifier.add tokenizer.buf[pos]
        inc pos
      tokenizer.kind =
        if identifier.isKeyword(RustKeywords):
          SynEditTokenClass.Keyword
        else:
          SynEditTokenClass.Identifier
    of '0':
      inc pos
      case tokenizer.buf[pos]
      of 'x', 'X':
        tokenizer.kind = SynEditTokenClass.HexNumber
        inc pos
        while tokenizer.buf[pos] in HexChars:
          inc pos
      else:
        tokenizer.kind = SynEditTokenClass.DecNumber
        while tokenizer.buf[pos] in {'0' .. '9'}:
          inc pos
    of '1' .. '9':
      tokenizer.kind = SynEditTokenClass.DecNumber
      while tokenizer.buf[pos] in {'0' .. '9'}:
        inc pos
    of '\'':
      tokenizer.kind = SynEditTokenClass.CharLit
      inc pos
      while tokenizer.buf[pos] notin {'\L', '\''}:
        inc pos
      if tokenizer.buf[pos] == '\'':
        inc pos
    of '"':
      inc pos
      tokenizer.kind = SynEditTokenClass.StringLit
      while pos < tokenizer.buf.len:
        case tokenizer.buf[pos]
        of '"':
          inc pos
          break
        of '\\':
          tokenizer.state = tokenizer.kind
          break
        else:
          inc pos
    of '(', ')', '[', ']', '{', '}', ':', ',', ';', '.':
      inc pos
      tokenizer.kind = SynEditTokenClass.Punctuation
    else:
      if tokenizer.buf[pos].isOperatorChar():
        tokenizer.kind = SynEditTokenClass.Operator
        while tokenizer.buf[pos].isOperatorChar():
          inc pos
      else:
        if pos < tokenizer.buf.len:
          inc pos
        tokenizer.kind = SynEditTokenClass.None
  tokenizer.length = pos - tokenizer.pos
  tokenizer.pos = pos

proc nextToken(tokenizer: var GeneralTokenizer, language: SourceLanguage) =
  case language
  of langNone, langConsole:
    tokenizer.start = tokenizer.pos
    if tokenizer.pos < tokenizer.buf.len:
      inc tokenizer.pos
    tokenizer.kind = SynEditTokenClass.None
    tokenizer.length = tokenizer.pos - tokenizer.start
  of langNim:
    tokenizer.nextNimToken()
  of langCpp:
    tokenizer.nextCLikeToken(CppKeywords)
  of langC:
    tokenizer.nextCLikeToken(CKeywords)
  of langJs, langJava:
    tokenizer.nextCLikeToken(JsKeywords)
  of langCsharp:
    tokenizer.nextCLikeToken(CppKeywords)
  of langPython:
    tokenizer.nextPythonToken()
  of langRust:
    tokenizer.nextRustToken()
  of langXml, langHtml:
    tokenizer.start = tokenizer.pos
    if tokenizer.pos < tokenizer.buf.len:
      inc tokenizer.pos
    tokenizer.kind = SynEditTokenClass.None
    tokenizer.length = tokenizer.pos - tokenizer.start
  of langMarkdown:
    tokenizer.start = tokenizer.pos
    if tokenizer.pos < tokenizer.buf.len:
      inc tokenizer.pos
    tokenizer.kind = SynEditTokenClass.Text
    tokenizer.length = tokenizer.pos - tokenizer.start

proc highlightRange(
    buffer: var SynEditHighlightBuffer,
    first, last: int,
    language: SourceLanguage,
    initialState = SynEditTokenClass.None,
) =
  var tokenizer = GeneralTokenizer(
    buf: addr buffer,
    kind: SynEditTokenClass.None,
    start: first,
    state: initialState,
    pos: first,
  )
  while tokenizer.pos <= last:
    tokenizer.nextToken(language)
    if tokenizer.length == 0:
      break
    buffer.addStyleRange(
      tokenizer.start, tokenizer.start + tokenizer.length, tokenizer.kind
    )

proc highlightMarkdown(buffer: var SynEditHighlightBuffer, first, last: int) =
  var
    insideFence = false
    fenceLanguage = langNone
    pos = first
  while pos > 0 and buffer.source[][pos - 1] != '\L':
    dec pos
  while pos <= last:
    let lineStart = pos
    var lineEnd = pos
    while lineEnd <= last and buffer.source[][lineEnd] != '\L':
      inc lineEnd

    let lineText = buffer.source[][lineStart ..< lineEnd]
    let stripped = lineText.strip(leading = true, trailing = false)
    if stripped.startsWith("```") or stripped.startsWith("~~~"):
      buffer.addStyleRange(
        lineStart, min(lineEnd, last + 1), SynEditTokenClass.MarkdownFence
      )
      let rest = stripped[3 .. ^1].strip()
      if rest.len > 0 and not insideFence:
        fenceLanguage = strToLanguage(rest)
        insideFence = true
      elif insideFence:
        insideFence = false
        fenceLanguage = langNone
    elif insideFence and fenceLanguage != langNone:
      buffer.highlightRange(lineStart, lineEnd - 1, fenceLanguage)
      if lineEnd <= last:
        buffer.addStyleRange(lineEnd, lineEnd + 1, SynEditTokenClass.None)
    else:
      let token = if insideFence: SynEditTokenClass.RawData else: SynEditTokenClass.Text
      buffer.addStyleRange(lineStart, min(lineEnd, last + 1), token)
      if lineEnd <= last:
        buffer.addStyleRange(lineEnd, lineEnd + 1, SynEditTokenClass.None)

    pos = lineEnd + 1

proc addByteSpan(
    spans: var seq[SynEditTokenSpan],
    source: string,
    cursor: var TextByteCursor,
    startByte, stopByte: int,
    token: SynEditTokenClass,
) =
  if stopByte <= startByte:
    return
  let
    start = max(0, min(startByte, source.len))
    stop = max(start, min(stopByte, source.len))
    startRune = source.runeIndexAtByte(cursor, start)
    stopRune = source.runeIndexAtByte(cursor, stop)
  if stopRune > startRune:
    spans.add span(startRune, stopRune, token)

proc tokenSpans(buffer: SynEditHighlightBuffer, text: string): seq[SynEditTokenSpan] =
  if buffer.source[].len == 0:
    return
  var
    cursor: TextByteCursor
    previous = 0
  for item in buffer.spans:
    let start = int(item.range.location)
    if start > previous:
      result.addByteSpan(text, cursor, previous, start, SynEditTokenClass.None)
    result.addByteSpan(text, cursor, start, item.range.maxIndex, item.token)
    previous = item.range.maxIndex
  if previous < text.len:
    result.addByteSpan(text, cursor, previous, text.len, SynEditTokenClass.None)

proc internalTokenSpans(text: string, language: SourceLanguage): seq[SynEditTokenSpan] =
  if text.len == 0:
    return
  # The tokenizer and conversion finish before this borrowed parameter returns.
  var buffer = SynEditHighlightBuffer(source: unsafeAddr text)
  if language == langMarkdown:
    buffer.highlightMarkdown(0, text.high)
  elif language != langNone:
    buffer.highlightRange(0, text.high, language)
  buffer.tokenSpans(text)

proc addSyntaxTokenSpan(
    spans: var seq[SyntaxTokenSpan], range: TextRange, tokenClass: SyntaxTokenClass
) =
  if range.length == 0:
    return
  if spans.len > 0 and spans[^1].tokenClass == tokenClass and
      spans[^1].range.maxIndex == int(range.location):
    spans[^1].range.length = (int(spans[^1].range.length) + int(range.length)).Natural
  else:
    spans.add SyntaxTokenSpan(range: range, tokenClass: tokenClass)

proc synEditTokenSpans*(text: string, language: SourceLanguage): seq[SyntaxTokenSpan] =
  ## Classify `text` with NimKit's built-in SynEdit tokenizer.
  for span in text.internalTokenSpans(language):
    result.addSyntaxTokenSpan(span.range, span.token.syntaxTokenClass())

proc synEditSyntaxHighlighter*(source, language: string): seq[SyntaxTokenSpan] =
  ## Neutral highlighter adapter for NimKit's built-in SynEdit tokenizer.
  source.synEditTokenSpans(language.strToLanguage())

func lineCountOf(text: string): int =
  result = 1
  for ch in text:
    if ch == '\n':
      inc result

func defaultSynEditSyntaxHighlighter*(): SyntaxHighlighter =
  ## Return the highlighter new SynEdit views use.
  synEditSyntaxHighlighter

proc textAttributes(view: SynEditView, tokenClass: SyntaxTokenClass): TextAttributes =
  defaultTextAttributes(view.xTheme.foreground[tokenClass], view.xFontSize)

proc updateGutter(view: SynEditView)
proc applySynEditTheme(view: SynEditView)

proc textEditor*(view: SynEditView): TextEditor =
  view.xEditor

proc textView*(view: SynEditView): TextView =
  if view.xEditor.isNil:
    nil
  else:
    view.xEditor.textView()

proc scrollView*(view: SynEditView): ScrollView =
  if view.xEditor.isNil:
    nil
  else:
    view.xEditor.scrollView()

proc gutterView*(view: SynEditView): View =
  View(view.xGutter)

proc stringValue*(view: SynEditView): string =
  if view.xEditor.isNil:
    ""
  else:
    view.xEditor.stringValue()

func overlapRange(a, b: TextRange): TextRange =
  let
    start = max(int(a.location), int(b.location))
    stop = min(a.maxIndex, b.maxIndex)
  initTextRange(start, max(stop - start, 0))

proc addTokenSpan(
    spans: var seq[SyntaxTokenSpan], range: TextRange, tokenClass: SyntaxTokenClass
) =
  if range.length == 0:
    return
  if spans.len > 0 and spans[^1].tokenClass == tokenClass and
      spans[^1].range.maxIndex == int(range.location):
    spans[^1].range.length = (int(spans[^1].range.length) + int(range.length)).Natural
  else:
    spans.add SyntaxTokenSpan(range: range, tokenClass: tokenClass)

func sameShiftedSuffixSpan(
    oldSpan, newSpan: SyntaxTokenSpan, edit: TextStorageEdit
): bool =
  int(oldSpan.range.location) >= edit.range.maxIndex and
    oldSpan.tokenClass == newSpan.tokenClass and
    int(oldSpan.range.location) + edit.textDelta == int(newSpan.range.location) and
    oldSpan.range.length == newSpan.range.length

proc changedHighlightRange(
    storage: TextStorage,
    oldSpans, newSpans: openArray[SyntaxTokenSpan],
    edit: TextStorageEdit,
): TextRange =
  let changedLines = storage.paragraphRangeForRange(
    initTextRange(int(edit.range.location), int(edit.replacementLength))
  )
  var
    oldIndex = oldSpans.high
    newIndex = newSpans.high
  while oldIndex >= 0 and newIndex >= 0 and
      sameShiftedSuffixSpan(oldSpans[oldIndex], newSpans[newIndex], edit):
    dec oldIndex
    dec newIndex

  var stop = changedLines.maxIndex
  if oldIndex >= 0:
    stop = max(stop, oldSpans[oldIndex].range.maxIndex + edit.textDelta)
  if newIndex >= 0:
    stop = max(stop, newSpans[newIndex].range.maxIndex)
  initTextRange(int(changedLines.location), max(stop - int(changedLines.location), 0))

proc applyCachedHighlighting(view: SynEditView, range: TextRange) =
  if view.xEditor.isNil or view.xApplyingHighlight:
    return
  let
    storage = view.xEditor.textStorage()
    total = storage.len()
    clamped = overlapRange(range, initTextRange(0, total))
  if clamped.length == 0:
    return
  view.xApplyingHighlight = true
  var overlays: seq[TextAttributeRun]
  for item in view.xTokenCache:
    let affected = item.range.overlapRange(clamped)
    if affected.length > 0:
      overlays.add TextAttributeRun(
        range: affected, attributes: view.textAttributes(item.tokenClass)
      )
  storage.setAttributeRanges(clamped, view.textAttributes(stcOther), overlays)
  if not view.xEditor.textView().isNil:
    view.xEditor.textView().layoutManager().invalidateLayout()
    view.xEditor.textView().needsDisplay = true
  view.xApplyingHighlight = false

proc syntaxTokenSpans(view: SynEditView, source: string): seq[SyntaxTokenSpan] =
  if view.xSyntaxHighlighter.isNil:
    return
  try:
    result = view.xSyntaxHighlighter(source, view.xLanguage.sourceLanguageName())
  except CatchableError:
    discard

proc applySyntaxHighlighting*(view: SynEditView) =
  if view.xEditor.isNil or view.xApplyingHighlight:
    return
  let storage = view.xEditor.textStorage()
  view.xTokenCache = view.syntaxTokenSpans(storage.stringValue())
  view.xTokenCacheValid = true
  view.applyCachedHighlighting(initTextRange(0, storage.len()))

proc tryIncrementalHighlighting(
    view: SynEditView, storage: TextStorage, edit: TextStorageEdit
): bool =
  ## A single lexical line can be retokenized without touching the rest of the
  ## source when neither the old context nor this line has multiline syntax.
  if view.xSyntaxHighlighter != synEditSyntaxHighlighter or
      view.xLanguage in {langMarkdown, langXml, langHtml}:
    return false
  let changed = storage.paragraphRangeForRange(
    initTextRange(int(edit.range.location), int(edit.replacementLength))
  )
  let source = storage.substring(changed)
  let newlineCount = source.count('\n')
  if newlineCount > 1 or (newlineCount == 1 and not source.endsWith("\n")) or
      source.contains("/*") or source.contains("*/") or source.contains("#[") or
      source.contains("]#") or source.contains('"') or source.contains('\''):
    return false
  let
    first = int(changed.location)
    oldStop = changed.maxIndex - edit.textDelta
  for item in view.xTokenCache:
    if int(item.range.location) < first and item.range.maxIndex > first and
        item.tokenClass in {stcComment, stcString}:
      return false
    if int(item.range.location) < oldStop and item.range.maxIndex > oldStop and
        item.tokenClass in {stcComment, stcString}:
      return false
  let localSpans = source.synEditTokenSpans(view.xLanguage)
  var nextCache = newSeqOfCap[SyntaxTokenSpan](view.xTokenCache.len + localSpans.len)
  for item in view.xTokenCache:
    let
      start = int(item.range.location)
      stop = item.range.maxIndex
    if stop <= first:
      nextCache.addTokenSpan(item.range, item.tokenClass)
    elif start < first:
      nextCache.addTokenSpan(initTextRange(start, first - start), item.tokenClass)
  for item in localSpans:
    nextCache.addTokenSpan(
      initTextRange(first + int(item.range.location), int(item.range.length)),
      item.tokenClass,
    )
  for item in view.xTokenCache:
    let
      start = int(item.range.location)
      stop = item.range.maxIndex
    if start >= oldStop:
      nextCache.addTokenSpan(
        initTextRange(start + edit.textDelta, stop - start), item.tokenClass
      )
    elif stop > oldStop:
      nextCache.addTokenSpan(
        initTextRange(changed.maxIndex, stop - oldStop), item.tokenClass
      )
  view.xTokenCache = move(nextCache)
  view.applyCachedHighlighting(changed)
  true

proc applySyntaxHighlightingForEdit(view: SynEditView, edit: TextStorageEdit) =
  if view.xEditor.isNil or view.xApplyingHighlight:
    return
  if not view.xTokenCacheValid or tseCharacters notin edit.kinds:
    view.applySyntaxHighlighting()
    return
  let storage = view.xEditor.textStorage()
  if view.tryIncrementalHighlighting(storage, edit):
    return
  let
    nextCache = view.syntaxTokenSpans(storage.stringValue())
    changed = storage.changedHighlightRange(view.xTokenCache, nextCache, edit)
  view.xTokenCache = nextCache
  view.applyCachedHighlighting(changed)

proc `stringValue=`*(view: SynEditView, value: string) =
  if view.xEditor.isNil:
    return
  if view.xEditor.stringValue() == value:
    return
  view.xEditor.stringValue = value
  view.updateGutter()

proc text*(view: SynEditView): string =
  view.stringValue()

proc `text=`*(view: SynEditView, value: string) =
  view.stringValue = value

proc language*(view: SynEditView): SourceLanguage =
  view.xLanguage

proc `language=`*(view: SynEditView, language: SourceLanguage) =
  if view.xLanguage == language:
    return
  view.xLanguage = language
  view.applySyntaxHighlighting()

proc syntaxHighlighter*(view: SynEditView): SyntaxHighlighter =
  ## Return the classifier used for editor source text.
  view.xSyntaxHighlighter

proc `syntaxHighlighter=`*(view: SynEditView, highlighter: SyntaxHighlighter) =
  ## Replace the classifier and rehighlight the current source.
  view.xSyntaxHighlighter = highlighter
  view.xTokenCacheValid = false
  view.applySyntaxHighlighting()

proc theme*(view: SynEditView): SynEditTheme =
  view.xTheme

proc `theme=`*(view: SynEditView, theme: SynEditTheme) =
  view.xTheme = theme
  view.applySynEditTheme()
  view.applySyntaxHighlighting()
  view.needsDisplay = true

proc toSynEditTheme*(theme: ContentTheme): SynEditTheme =
  ## Build the built-in editor's colors from a shared palette.
  let p = theme.palette
  for token in SyntaxTokenClass:
    result.foreground[token] = p.foreground.toColor()
  result.foreground[stcKeyword] = p.keyword.toColor()
  result.foreground[stcIdentifier] = p.functionName.toColor()
  result.foreground[stcString] = p.stringLiteral.toColor()
  result.foreground[stcNumber] = p.yellow.toColor()
  result.foreground[stcComment] = p.comment.toColor()
  result.foreground[stcOperator] = p.cyan.toColor()
  result.foreground[stcPreprocessor] = p.keyword.toColor()
  result.background = p.background.toColor()
  result.selectionBackground = p.selection.toColor()
  result.bracketBackground = p.selection.toColor()
  result.cursorColor = p.foreground.toColor()
  result.lineNumberColor = p.comment.toColor()
  result.markerBackground = p.selection.toColor()
  result.scrollBarColor = p.comment.toColor()
  result.scrollBarActiveColor = p.foreground.toColor()
  result.scrollTrackColor = p.background.toColor()

proc `contentTheme=`*(view: SynEditView, theme: ContentTheme) =
  view.theme = theme.toSynEditTheme()

proc showLineNumbers*(view: SynEditView): bool =
  view.xShowLineNumbers

proc `showLineNumbers=`*(view: SynEditView, showLineNumbers: bool) =
  if view.xShowLineNumbers == showLineNumbers:
    return
  view.xShowLineNumbers = showLineNumbers
  view.updateGutter()

proc lineNumberWidth*(view: SynEditView): float32 =
  view.xLineNumberWidth

proc `lineNumberWidth=`*(view: SynEditView, width: float32) =
  let normalized = max(width, 0.0'f32)
  if view.xLineNumberWidth == normalized:
    return
  view.xLineNumberWidth = normalized
  view.updateGutter()

proc fontSize*(view: SynEditView): float32 =
  view.xFontSize

proc `fontSize=`*(view: SynEditView, fontSize: float32) =
  let normalized = max(fontSize, 1.0'f32)
  if view.xFontSize == normalized:
    return
  view.xFontSize = normalized
  view.applySynEditTheme()
  view.applySyntaxHighlighting()
  view.updateGutter()

proc editable*(view: SynEditView): bool =
  (not view.xEditor.isNil) and view.xEditor.editable()

proc `editable=`*(view: SynEditView, editable: bool) =
  if not view.xEditor.isNil:
    view.xEditor.editable = editable

proc lineCount*(view: SynEditView): int =
  view.stringValue().lineCountOf()

proc effectiveLineNumberWidth(view: SynEditView): float32 =
  if not view.xShowLineNumbers:
    return 0.0'f32
  let digits = max(($max(view.lineCount(), 1)).len, 2)
  max(view.xLineNumberWidth, digits.float32 * view.xFontSize * 0.65'f32 + 18.0'f32)

proc synEditLineHeight(view: SynEditView): float32 =
  max(view.xFontSize * 1.32'f32, view.xFontSize + 4.0'f32)

proc updateGutter(view: SynEditView) =
  if view.xEditor.isNil:
    return
  let scroll = view.xEditor.scrollView()
  if scroll.isNil:
    return
  if view.xShowLineNumbers:
    let width = view.effectiveLineNumberWidth()
    view.xGutter.frame =
      rect(0.0'f32, 0.0'f32, width, max(view.bounds().size.height, 1.0'f32))
    if scroll.verticalHeaderView() != View(view.xGutter):
      scroll.verticalHeaderView = View(view.xGutter)
  elif scroll.verticalHeaderView() == View(view.xGutter):
    scroll.verticalHeaderView = nil
  scroll.tile()
  view.xGutter.needsDisplay = true

proc applySynEditTheme(view: SynEditView) =
  if view.xEditor.isNil:
    return
  let
    textView = view.xEditor.textView()
    scroll = view.xEditor.scrollView()
    baseAttributes = view.textAttributes(stcOther)
  view.background = view.xTheme.background
  view.xEditor.background = color(0.0, 0.0, 0.0, 0.0)
  view.xEditor.textInsets = insets(8.0'f32, 10.0'f32, 8.0'f32, 10.0'f32)
  view.xEditor.textColor = view.xTheme.foreground[stcOther]
  view.xEditor.selectionColor = view.xTheme.selectionBackground
  if not textView.isNil:
    textView.typingAttributes = baseAttributes
    textView.insertionPointColor = view.xTheme.cursorColor
    textView.selectedTextAttributes =
      defaultTextAttributes(view.xTheme.foreground[stcOther], view.xFontSize)
  if not scroll.isNil:
    scroll.drawsBackground = false
    scroll.borderType = svbNoBorder
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidePolicy = sapWhenNeeded

proc synEditTextDidChange(view: SynEditView, sender: DynamicAgent) {.slot.} =
  discard sender
  if view.xApplyingHighlight:
    return
  view.updateGutter()
  view.applySyntaxHighlightingForEdit(view.xEditor.textStorage().currentEdit())

proc synEditGutterNeedsDisplay(view: SynEditView) {.slot.} =
  if not view.xGutter.isNil:
    view.xGutter.needsDisplay = true

protocol DefaultSynEditDrawing of ViewDrawingProtocol:
  method draw(view: SynEditView, context: DrawContext) =
    discard context.addRectangle(context.bounds(), fill(view.xTheme.background))

protocol DefaultSynEditLayout of ViewLayoutProtocol:
  method layoutIntrinsicContentSize(view: SynEditView): IntrinsicSize =
    initIntrinsicSize(DefaultSynEditWidth, DefaultSynEditHeight)

  method layoutSubviews(view: SynEditView) =
    if not view.xEditor.isNil:
      view.xEditor.frame = view.bounds()
      view.updateGutter()

protocol DefaultSynEditAccessibility of AccessibilityProtocol:
  method isAccessibilityElement(view: SynEditView): bool =
    false

  method accessibilityChildren(view: SynEditView): seq[View] =
    if view.xEditor.isNil:
      @[]
    else:
      @[View(view.xEditor)]

protocol DefaultSynEditGutterDrawing of ViewDrawingProtocol:
  method draw(gutter: SynEditGutterView, context: DrawContext) =
    let owner = gutter.xOwner
    if owner.isNil:
      return
    let
      bounds = context.bounds()
      lineHeight = owner.synEditLineHeight()
      offset = owner.scrollView().contentOffset()
      firstLine = max(int(floor(offset.y / lineHeight)), 0)
      visibleLines = int(ceil(bounds.size.height / lineHeight)) + 2
      lastLine = min(owner.lineCount(), firstLine + visibleLines)
      textStyle = TextStyle(
        color: owner.xTheme.lineNumberColor,
        fontSize: owner.xFontSize,
        insets: insets(0.0'f32),
      )

    discard context.addRectangle(bounds, fill(owner.xTheme.background))
    discard context.addRenderLine(
      initPoint(bounds.maxX - 1.0'f32, bounds.minY),
      initPoint(bounds.maxX - 1.0'f32, bounds.maxY),
      fill(owner.xTheme.scrollTrackColor),
      1.0'f32,
    )
    for line in firstLine ..< lastLine:
      let lineRect = rect(
        bounds.minX,
        line.float32 * lineHeight - offset.y,
        max(bounds.size.width - 8.0'f32, 0.0'f32),
        lineHeight,
      )
      discard context.addText(lineRect, $(line + 1), textStyle, taRight)

proc initSynEditGutterFields(gutter: SynEditGutterView, owner: SynEditView) =
  initViewFields(gutter, rect(0.0'f32, 0.0'f32, DefaultSynEditLineNumberWidth, 1.0'f32))
  gutter.xOwner = owner
  gutter.background = owner.xTheme.background
  discard gutter.withProtocol(DefaultSynEditGutterDrawing)

proc initSynEditViewFields*(
    view: SynEditView,
    value = "",
    frame: Rect = AutoRect,
    language = langNim,
    syntaxHighlighter: SyntaxHighlighter = defaultSynEditSyntaxHighlighter(),
) =
  initViewFields(view, frame)
  view.xTheme = synEditTheme()
  view.xLanguage = language
  view.xSyntaxHighlighter = syntaxHighlighter
  view.xShowLineNumbers = true
  view.xLineNumberWidth = DefaultSynEditLineNumberWidth
  view.xFontSize = DefaultSynEditFontSize
  view.background = view.xTheme.background
  view.xEditor = newTextEditor(richText = true, wraps = false)
  view.xEditor.textStorage = newTextGapStorage(value)
  view.xGutter = SynEditGutterView()
  view.xGutter.initSynEditGutterFields(view)
  view.addSubview(view.xEditor)
  view.xEditor.connect(textDidChange, view, synEditTextDidChange)
  if not view.xEditor.scrollView().isNil:
    view.xEditor.scrollView().clipView().connect(
      geometryDidChange, view, synEditGutterNeedsDisplay
    )
  discard view.withProtocol(DefaultSynEditDrawing)
  discard view.withProtocol(DefaultSynEditLayout)
  discard view.withProtocol(DefaultSynEditAccessibility)
  view.applySynEditTheme()
  view.updateGutter()
  view.applySyntaxHighlighting()
  view.applyInitialFrame(frame)

proc newSynEditView*(
    value = "",
    frame: Rect = AutoRect,
    language = langNim,
    syntaxHighlighter: SyntaxHighlighter = defaultSynEditSyntaxHighlighter(),
): SynEditView =
  result = SynEditView()
  result.initSynEditViewFields(value, frame, language, syntaxHighlighter)
