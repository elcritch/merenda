## Native Markdown rendering for NimKit text views.
##
## CommonMark and GFM parsing runs on a Sigils pool worker, then the complete AST
## moves back to the view's owning thread for incremental attributed-text
## construction between application frames. HTML image tags share the native
## Markdown image path; other raw HTML stays inert. Local images resolve
## explicitly, remote images load through a background worker, and unavailable
## images use linked alt text. Mermaid fences can render as native diagram images.

import
  std/[
    algorithm, atomics, lists, math, monotimes, os, sets, strutils, tables, times,
    unicode,
  ]

import std/hashes
from pkg/pixie import resize

from figdraw import FontRef, SystemTypeface, Utf8Runes, arrangedGlyphs, len, pairs, `[]`
from pkg/vmath import x, y

import markdown as markdownParser
from markdownpkg/entities import htmlEntityToUtf8
import sigils/[core, threads]
from sigils/scheduledselectors import ScheduledSend, cancel, sendAfter

import ../accessibility/accessibility
from ../app/windows import Window, firstResponder, makeFirstResponder
import ../containers/outlineviews
import ../controls/buttons
import ../drawing
import ../drawing/svgviews
import ../../foundation/backrefs
import ../core/events
import ../../foundation/mainthreadwork
import ../core/selectors
import ../core/types
import ../../services/urlassets
import ../../foundation/urls
import ../themes
from ../view/viewgeometry import setFrameFromLayout
import ./textruneutils
import ./doctrees/doctree
import ../view/views
import ./markdownhtmlimages
import ./markdownmermaid
import ./markdownparsing
import ./matterhighlighting
import ./syntaxhighlighting
import ./texteditors
import ./textbytecursors
import ./textstorage
import ./textlayout
import ./textsnapshots
import ./texttypes

export texteditors
export textstorage
export matterhighlighting
export syntaxhighlighting
export texttypes

const
  MarkdownUnderlayRenderSlot = initRenderSlotId(0x4d41524b'u32, 1)
  MarkdownImageBlockSpacing = 12.0'f32
    ## Fixed separation around image attachment lines, independent of image size.
  MarkdownTableDefaultColumnLimit = 100
  MarkdownTableMinimumColumnLimit = 24
  MarkdownTableMaximumColumnLimit = 160
  MarkdownTableColumnQuantum = 4
  MarkdownTableMinimumColumnWidth = 3
  MarkdownTablePreferredCellWidth = 12
  MarkdownTableSeparatorWidth = 3
  MarkdownTableFontScale = 0.9'f32
  MarkdownTableViewportFraction = 0.9'f32
  MarkdownTableStripeAlpha = 0.12'f32
    ## Opacity of the rule color shading every other table body row.
  MarkdownHeadingDisclosureIndent = 24.0'f32
  MarkdownHeadingDisclosureSize = 16.0'f32
  MarkdownQuoteIndent = 16.0'f32 ## Margin added to each nested quote level.
  MarkdownQuoteBarWidth = 3.0'f32

type
  MarkdownImageLoader* = proc(url: string): ImageResource {.closure.}
    ## Application-provided resolver for non-local or generated Markdown images.

  MarkdownImageAsset = object
    image: ImageResource
    svg: SvgMtsdfResource
    mediaType: string

  MarkdownImageAssetLoader = proc(url: string): MarkdownImageAsset {.closure.}

  MarkdownBlockStyle* = object ## Native panel styling for a Markdown block.
    backgroundColor*: Color ## Fill behind the block contents.
    outlineColor*: Color ## Border drawn around the block.
    outlineWidth*: float32 ## Border width in points.
    cornerRadius*: float32 ## Panel corner radius in points.
    padding*: EdgeInsets ## Space between the text bounds and panel edges.

  MarkdownDialect* = enum ## Built-in parser configurations supported by the viewer.
    mddCommonMark ## CommonMark block and inline syntax.
    mddGitHub ## CommonMark plus tables and strikethrough.

  MarkdownParserConfig* = markdownParser.MarkdownConfig ## Parser extension surface.

  MarkdownStyle* = object ## Complete value-style presentation for a document.
    backgroundColor*: Color ## Document paper color.
    textColor*: Color ## Normal paragraph and list text.
    headingColor*: Color ## Heading and table-header text.
    strongColor*: Color ## Strong inline emphasis.
    emphasisColor*: Color ## Regular inline emphasis.
    linkColor*: Color ## Linked text and image descriptions.
    codeColor*: Color ## Inline and fenced code text.
    quoteColor*: Color ## Block quote contents.
    mutedColor*: Color ## Raw HTML and code-language labels.
    ruleColor*: Color ## Quotes, table separators, and thematic breaks.
    syntaxTokenColors*: array[SyntaxTokenClass, Color]
      ## Fenced-code colors keyed by frontend-neutral token class.
    bodyFontName*: string ## Proportional document font.
    bodyFontFace*: SystemTypeface ## Exact proportional face, when available.
    emphasisFontName*: string ## Italic proportional font for inline emphasis.
    emphasisFontFace*: SystemTypeface ## Exact italic proportional face, when available.
    strongFontName*: string ## Bold proportional font for strong text.
    strongFontFace*: SystemTypeface ## Exact bold proportional face, when available.
    codeFontName*: string ## Monospace font for code and tables.
    codeFontFace*: SystemTypeface ## Exact monospace face, when available.
    emphasisCodeFontName*: string ## Italic monospace font for inline emphasis.
    emphasisCodeFontFace*: SystemTypeface ## Exact italic monospace face, when available.
    strongCodeFontName*: string ## Bold monospace font for strong text.
    strongCodeFontFace*: SystemTypeface ## Exact bold monospace face, when available.
    codeBlockStyle*: MarkdownBlockStyle ## Fenced and indented code-block panel.
    maximumImageSize*: Size
      ## Largest rendered image size; non-positive axes are unlimited.
    bodyFontSize*: float32 ## Base text size in points.
    headingFontSizes*: array[6, float32] ## Sizes for heading levels one through six.
    documentInsets*: EdgeInsets ## Scrollable text padding.
    listIndent*: int ## Spaces added for each nested list level.
    imagePrefix*: string ## Marker prepended to linked image alt text.
    thematicBreak*: string ## Native text used for horizontal rules.
    justifiesParagraphs*: bool
      ## Justify paragraph text with optimal (Knuth-Plass) line breaking.
      ## Headings, lists, tables, and code keep their natural alignment.

  MarkdownImagePresentation = object
    range: TextRange
    image: ImageResource
    svgView: SvgView
    displaySize: Size

  MarkdownRangeLayout = object
    layoutHash: int
    rect: Rect
    firstLineRect: Rect
    resolved: bool

  MarkdownQuotePresentation = object
    range: TextRange
    contentIndent: float32 ## Paragraph indent of the quoted text.
    rangeLayout: MarkdownRangeLayout

  MarkdownCodeSlice = object
    sourceRange: TextRange
    documentStart: int

  MarkdownCodeBlockPresentation = object
    range: TextRange
    storage: TextStorage
    sourceSlices: seq[MarkdownCodeSlice]
    codeStart: int
    codeIndex: int
    codeAttributes: TextAttributes
    slices: seq[MarkdownCodeSlice]

  MarkdownCodeBlockScrollPresentation = object
    range: TextRange
    storage: TextStorage
    scrollView: ScrollView
    textView: TextView
    rangeLayout: MarkdownRangeLayout
    contentSize: Size
    contentSizeValid: bool
    fittedLayoutHash: int
    fittedViewportRight: float32
    fittedRightPadding: float32
    hasFittedLayout: bool
    savedSelection: seq[TextRange]
    savedOffset: Point
    hasSavedState: bool

  MarkdownTablePresentation = object
    range: TextRange
    storage: TextStorage
    sourceSlices: seq[MarkdownCodeSlice]
    overflowing: bool

  MarkdownTableScrollPresentation = object
    range: TextRange
    storage: TextStorage
    scrollView: ScrollView
    textView: TextView
    rangeLayout: MarkdownRangeLayout
    contentSize: Size
    contentSizeValid: bool
    savedSelection: seq[TextRange]
    savedOffset: Point
    hasSavedState: bool

  MarkdownHeadingPresentation = object
    identifier: string
    title: string
    level: int
    range: TextRange

  MarkdownNavigationItem = object
    range: TextRange
    headingIdentifier: string
    sectionIdentifier: string

  MarkdownHeadingDisclosureButton = ref object of Button
    markdownView: WeakRef[MarkdownView]
    documentGeneration: uint64
    headingIdentifier: string
    headingTitle: string
    disclosureFrame: Rect

  MarkdownHeadingControlPresentation = object
    heading: MarkdownHeadingPresentation
    button: MarkdownHeadingDisclosureButton
    rangeLayout: MarkdownRangeLayout

  MarkdownTextView = ref object of TextView
    markdownView: WeakRef[MarkdownView]
    markdownCostOwner: BackRef[MarkdownView]
    codeBlockStyle: MarkdownBlockStyle
    markdownImages: seq[MarkdownImagePresentation]
    markdownCodeBlocks: seq[MarkdownCodeBlockScrollPresentation]
    markdownTables: seq[MarkdownTableScrollPresentation]
    markdownHeadings: seq[MarkdownHeadingControlPresentation]
    markdownHeadingButtons: Table[string, MarkdownHeadingDisclosureButton]
    markdownQuotes: seq[MarkdownQuotePresentation]
    quoteBarColor: Color
    markdownEmbeddedViewport: Rect
    hasMarkdownEmbeddedViewport: bool
    markdownViewportLayoutPending: bool
    markdownEvictionRetryPending: bool

  MarkdownDocument = object
    storage: TextStorage
    codeBlocks: seq[MarkdownCodeBlockPresentation]
    images: seq[MarkdownImagePresentation]
    imageUrls: seq[string]
    tables: seq[MarkdownTablePresentation]
    headings: seq[MarkdownHeadingPresentation]
    navigationItems: seq[MarkdownNavigationItem]
    quotes: seq[MarkdownQuotePresentation]
    hasTables: bool

  MarkdownBuilder = object
    text: string
    runeLength: int
    runs: TextRunBuilder
    codeBlocks: seq[MarkdownCodeBlockPresentation]
    images: seq[MarkdownImagePresentation]
    imageUrls: seq[string]
    style: MarkdownStyle
    imageLoader: MarkdownImageAssetLoader
    syntaxHighlighter: SyntaxHighlighter
    codeIndex: proc(token: markdownParser.Token): int {.closure.}
    docCodeIndex: proc(position: DocPos): int {.closure.}
      ## The highlight index of a document's code block, or -1.
    docMermaidSvg: proc(position: DocPos): string {.closure.}
      ## The SVG of a document's Mermaid block, or "".
    cachedCodeSpans: proc(index: int): seq[SyntaxTokenSpan] {.closure.}
    tableColumnLimit: int
    tables: seq[MarkdownTablePresentation]
    headings: seq[MarkdownHeadingPresentation]
    navigationItems: seq[MarkdownNavigationItem]
    quotes: seq[MarkdownQuotePresentation]
    sectionIdentifier: string
    headingIdentifier: string
    hasTables: bool

  MarkdownTableAlignment = enum
    mtaLeft
    mtaCenter
    mtaRight

  MarkdownTableCell = object
    content: Utf8Runes
    runs: TextRunBuilder
    images: seq[MarkdownImagePresentation]
    alignment: MarkdownTableAlignment
    paddingAttributes: TextAttributes

  MarkdownTableWord = object
    start, stop: int
    space: int # Index of the last whitespace preceding this word, or -1.

  MarkdownTableLine = object
    words: seq[MarkdownTableWord]
    width: int

  MarkdownTableRow = object
    cells: seq[MarkdownTableCell]
    header: bool

  MarkdownRenderJob = object
    generation: uint64
    rootGeneration: uint64
    root: markdownParser.Token ## Retains the complete AST while its cursor advances.
    nextBlock: DoublyLinkedNode[markdownParser.Token]
    builder: MarkdownBuilder
    attributes: TextAttributes
    wroteBlock: bool
    blockIndex: int
    headingIndex: int
    headingIdentifiers: seq[string]
    collapsedHeadingLevel: int
    collapsedHeadings: HashSet[string]
    chunkCount: int
    maximumChunkDuration: Duration

  MarkdownViewState* = object
    ## Lightweight state retained independently of parsed content and layout.
    collapsedHeadingIds*, knownHeadingIds*, headingIdentifiers*: seq[string]
    selection*: TextRange
    scrollOffset*: Point
    hasState*: bool

  MarkdownStateRetainedCost* = object
    bytes*: uint64
    incomplete*: bool

  MarkdownOwnerRetention* = object
    ownerId*, bytes*: uint64
    incomplete*, pending*: bool

  MarkdownRetainedCost* = object
    ownerId*, ownerBytes*, viewBytes*: uint64
    ownerIncomplete*, viewIncomplete*: bool

  MarkdownGrammarContext = ref object
    sources: seq[MatterGrammarSource]
    bytes: uint64

  MarkdownDocumentOwner* = ref object of DynamicAgent
    ## UI-thread owner of one immutable Markdown source and its neutral parse.
    xId: uint64
    xAstBytes, xGrammarBytes, xHighlightBytes: uint64
    xSource: string
    xDialect: MarkdownParseDialect
    xEscape, xKeepHtml: bool
    xGrammarContext: MarkdownGrammarContext
    xRoot: markdownParser.Document
    xCodeIndices: Table[pointer, int]
    xHighlights: seq[seq[SyntaxTokenSpan]]
    xWorker: AgentProxy[MarkdownParseWorker]
    xSubscribers: seq[BackRef[MarkdownView]]
    xOwnerBackRefs: BackRefSet[MarkdownDocumentOwner]
    xPending, xStarted, xCancelRequested, xHasBatch, xHighlightStarted: bool
    xPendingBatch: MarkdownHighlightBatch
    xGeneration: uint64
    xWorkerThreadId: int
    xError: string

  MarkdownRetirementItem = object
    manager: TextLayoutManager
    ticket: TextLayoutRetirementTicket

  MarkdownRetirement* = ref object of Agent
    ## Holds work captured at suspension until the owning thread observes its reply.
    xItems: seq[MarkdownRetirementItem]
    xView: MarkdownView
    xParseGeneration: uint64
    xHighlightGenerations: seq[uint64]
    xParseAwaitingCancel: bool
    xBytes: uint64
    xPending: bool

  MarkdownView* = ref object of TextEditor ## Scrollable, selectable Markdown document.
    xDocumentOwner: MarkdownDocumentOwner
    xStandaloneAstBytes: uint64
    xOwnerBackRefs: BackRefSet[MarkdownView]
    xMarkdown: string
    xMarkdownHeadingIdentifiers: seq[string]
    xMarkdownRootHeadingIdentifiers: seq[string]
    xMarkdownStyle: MarkdownStyle
    xMarkdownConfig: MarkdownParserConfig
    xMarkdownRoot: markdownParser.Document
    xMarkdownRootGeneration: uint64
    xMarkdownCommittedGeneration: uint64
    xMarkdownParseWorker: AgentProxy[MarkdownParseWorker]
    xMarkdownGeneration: uint64
    xActiveMarkdownGeneration, xActiveParseBytes, xActiveHighlightBytes: uint64
    xRetiringHighlights: seq[tuple[generation, bytes: uint64]]
    xPendingMarkdownCompletionGeneration: uint64
    xMarkdownParseWorkerThreadId: int
    xMarkdownParseError: string
    xMarkdownRenderGeneration: uint64
    xActiveMarkdownRenderGeneration: uint64
    xMarkdownRenderJob: MarkdownRenderJob
    xMarkdownRenderChunkCount: int
    xMarkdownMaximumRenderChunkDuration: Duration
    xSyntaxHighlighter: SyntaxHighlighter
    xGrammarContext: MarkdownGrammarContext
    xMatterHighlights: seq[seq[SyntaxTokenSpan]]
    xMatterCodeIndices: Table[pointer, int]
      ## Non-owning token identities, valid only while xMarkdownRoot is retained.
    xMarkdownCodePresentations: seq[MarkdownCodeBlockPresentation]
    xMarkdownCodePresentationIndices: seq[seq[int]]
    xActiveMarkdownHighlightGeneration: uint64
    xMarkdownHighlightStarted: bool
    xImageBasePath: string
    xImageLoader: MarkdownImageLoader
    xUrlAssetLoader: UrlAssetLoader
    xImageCache: Table[string, MarkdownImageAsset]
    xPendingUrlAssets: Table[string, UrlAssetHandle]
    xCollapsedMarkdownHeadings: HashSet[string]
    xKnownMarkdownHeadings: HashSet[string]
    xHeadingsToggleOnClick: bool
    xHasMarkdownTables: bool
    xMarkdownTableColumnLimit: int
    xMarkdownTableResize: ScheduledSend
    xMarkdownNavigationItems: seq[MarkdownNavigationItem]
    xPendingMarkdownHeadingSelection: string
    xPendingRestoredState: MarkdownViewState
    xPendingRestoreGeneration, xRestoreToken: uint64
    xSuspended: bool

const
  MarkdownRenderBlocksPerChunk = 16
  MarkdownRenderChunkBudgetNanoseconds = 4_000_000'i64
  MarkdownBackgroundLayoutMinimumLength = 4_096
  MarkdownTableResizeDebounce = initDuration(milliseconds = 120)

var
  defaultMarkdownUrlAssetLoader {.threadvar.}: UrlAssetLoader
  inFlightMarkdownViews {.threadvar.}: seq[MarkdownView]
  inFlightMarkdownOwners {.threadvar.}: seq[MarkdownDocumentOwner]
  inFlightMarkdownRetirements {.threadvar.}: seq[MarkdownRetirement]
  nextMarkdownOwnerId: Atomic[uint64]

proc renderCurrentMarkdownDocument(view: MarkdownView)
proc revealMarkdownNavigationRange(view: MarkdownView, range: TextRange)
proc startMarkdownOwner(owner: MarkdownDocumentOwner)
proc detachMarkdownOwner(view: MarkdownView)
proc applySharedMarkdownColors(view: MarkdownView)
proc startSharedMarkdownHighlight(view: MarkdownView)

func markdownSource(view: MarkdownView): lent string =
  if view.xDocumentOwner.isNil:
    return view.xMarkdown
  return view.xDocumentOwner.xSource

func headingCollapsed(view: MarkdownView, headingIdentifier: string): bool =
  not view.isNil and headingIdentifier in view.xCollapsedMarkdownHeadings

protocol MarkdownViewEvents:
  proc markdownHeadingDidToggle*(
    view: MarkdownView, identifier: string, collapsed: bool
  ) {.signal.}

  ## Emitted on the view's owning thread after the latest parse is applied.
  ## `workerThreadId` is `-1` for a parser with synchronous extensions.
  proc markdownDidFinishParsing*(view: MarkdownView, workerThreadId: int) {.signal.}

  proc markdownRetainedCostDidChange*(view: MarkdownView) {.signal.}
  proc markdownOwnerRetentionDidChange*(owner: MarkdownDocumentOwner) {.signal.}
  proc markdownRetirementDidChange*(receipt: MarkdownRetirement) {.signal.}

proc toggleHeading(view: MarkdownView, headingIdentifier: string): bool =
  if view.isNil or headingIdentifier.len == 0:
    return
  if view.headingCollapsed(headingIdentifier):
    view.xCollapsedMarkdownHeadings.excl headingIdentifier
  else:
    view.xCollapsedMarkdownHeadings.incl headingIdentifier
  let textView = MarkdownTextView(view.textView())
  if headingIdentifier in textView.markdownHeadingButtons:
    textView.markdownHeadingButtons[headingIdentifier].needsDisplay = true
  view.renderCurrentMarkdownDocument()
  emit view.markdownHeadingDidToggle(
    headingIdentifier, view.headingCollapsed(headingIdentifier)
  )
  true

proc activateDisclosure(button: MarkdownHeadingDisclosureButton): bool =
  if button.isNil or button.markdownView.isNil:
    return
  let
    view = button.markdownView[]
    textView = MarkdownTextView(view.textView())
  if view.xActiveMarkdownGeneration != 0 or
      button.documentGeneration != view.xMarkdownRootGeneration or
      button.headingIdentifier notin textView.markdownHeadingButtons or
      textView.markdownHeadingButtons[button.headingIdentifier] != button:
    return
  view.toggleHeading(button.headingIdentifier)

protocol MarkdownHeadingDisclosureDrawing of ViewDrawingProtocol:
  method draw(button: MarkdownHeadingDisclosureButton, context: DrawContext) =
    if button.markdownView.isNil:
      return
    let style = context.appearance.resolveButtonStyle(
      controlStyle(
        srButton,
        button.widgetStateSet(),
        id = button.styleId(),
        classes = button.styleClasses(),
      )
    )
    context.drawDisclosureAffordance(
      button.disclosureFrame,
      not button.markdownView[].headingCollapsed(button.headingIdentifier),
      button.highlighted(),
    )
    if button.isFocusVisible():
      context.addFocusRing(context.renderRectFor(button.bounds()), style.box)

protocol MarkdownHeadingDisclosureAccessibility of AccessibilityProtocol:
  method accessibilityRole(button: MarkdownHeadingDisclosureButton): AccessibilityRole =
    arDisclosureButton

  method accessibilityLabel(button: MarkdownHeadingDisclosureButton): string =
    if button.headingTitle.len > 0: button.headingTitle else: "Markdown heading"

  method accessibilityValue(button: MarkdownHeadingDisclosureButton): string =
    if not button.markdownView.isNil and
        button.markdownView[].headingCollapsed(button.headingIdentifier):
      "collapsed"
    else:
      "expanded"

  method accessibilityTraits(
      button: MarkdownHeadingDisclosureButton
  ): AccessibilityTraits =
    result = {atButton}
    if button.focused():
      result.incl atFocused

  method isAccessibilityElement(button: MarkdownHeadingDisclosureButton): bool =
    not button.isNil

  method accessibilityActionNames(
      button: MarkdownHeadingDisclosureButton
  ): seq[string] =
    result = @[AccessibilityActionPress]
    if not button.markdownView.isNil and
        button.markdownView[].headingCollapsed(button.headingIdentifier):
      result.add AccessibilityActionExpand
    else:
      result.add AccessibilityActionCollapse

  method accessibilityPerformAction(
      button: MarkdownHeadingDisclosureButton, action: string
  ): bool =
    if action == AccessibilityActionPress:
      return button.activateDisclosure()
    if button.markdownView.isNil:
      return
    let collapsed = button.markdownView[].headingCollapsed(button.headingIdentifier)
    if action == AccessibilityActionExpand and collapsed or
        action == AccessibilityActionCollapse and not collapsed:
      return button.activateDisclosure()

proc newMarkdownHeadingDisclosureButton(
    view: MarkdownView, heading: MarkdownHeadingPresentation
): MarkdownHeadingDisclosureButton =
  result = MarkdownHeadingDisclosureButton(
    markdownView: view.unsafeWeakRef(),
    documentGeneration: view.xMarkdownRootGeneration,
    headingIdentifier: heading.identifier,
    headingTitle: heading.title,
    disclosureFrame:
      rect(0, 0, MarkdownHeadingDisclosureSize, MarkdownHeadingDisclosureSize),
  )
  result.initButtonFields(
    "", rect(0, 0, MarkdownHeadingDisclosureSize, MarkdownHeadingDisclosureSize)
  )
  discard result.withProtocol(MarkdownHeadingDisclosureDrawing)
  discard result.withProtocol(MarkdownHeadingDisclosureAccessibility)
  let weakButton = result.unsafeWeakRef()
  let toggleAction = actionSelector(sig"nimkit.toggleMarkdownHeading")
  result.action = toggleAction
  result.target = newActionTarget(toggleAction) do(sender: DynamicAgent):
    discard sender
    if not weakButton.isNil:
      discard weakButton[].activateDisclosure()
  let keyEquivalentMethod: DynamicMethod = proc(
      self: DynamicAgent, invocation: var Invocation
  ) =
    let
      button = MarkdownHeadingDisclosureButton(self)
      event = invocation.argsAs(KeyEvent)
    if event.modifiers == {} and event.key in {keyEnter, keySpace}:
      invocation.setResult(button.activateDisclosure())
    else:
      invocation.setResult(false)
  discard result.replaceMethod(selectors.performKeyEquivalent(), keyEquivalentMethod)

func initMarkdownBlockStyle*(): MarkdownBlockStyle =
  ## Returns the default light code-block panel presentation.
  MarkdownBlockStyle(
    backgroundColor: color(0.90, 0.92, 0.95, 1.0),
    outlineColor: color(0.68, 0.72, 0.79, 1.0),
    outlineWidth: 1.0'f32,
    cornerRadius: 6.0'f32,
    padding: insets(6.0'f32, 8.0'f32),
  )

func boldFontVariant(fontName: string): string =
  if fontName.len == 0:
    return
  let parts = fontName.splitFile()
  var stem = parts.name
  let lowerStem = stem.toLowerAscii()
  for suffix in ["-bold", "_bold", " bold", "bold"]:
    if lowerStem.endsWith(suffix):
      return fontName
  for suffix in ["-regular", "_regular", " regular", "regular"]:
    if lowerStem.endsWith(suffix):
      stem.setLen(stem.len - suffix.len)
      break
  parts.dir / (stem & "-Bold" & parts.ext)

func italicFontVariant(fontName: string): string =
  if fontName.len == 0:
    return
  let parts = fontName.splitFile()
  var stem = parts.name
  let lowerStem = stem.toLowerAscii()
  for suffix in ["-italic", "_italic", " italic", "italic"]:
    if lowerStem.endsWith(suffix):
      return fontName
  for suffix in ["-regular", "_regular", " regular", "regular"]:
    if lowerStem.endsWith(suffix):
      stem.setLen(stem.len - suffix.len)
      break
  parts.dir / (stem & "-Italic" & parts.ext)

proc initMarkdownStyle*(): MarkdownStyle =
  ## Returns the light paper-style default presentation.
  let
    bodyFontName = defaultFontName(frUI)
    codeFontName = defaultFontName(frMonospace)
  result = MarkdownStyle(
    backgroundColor: color(0.965, 0.97, 0.98, 1.0),
    textColor: color(0.12, 0.14, 0.18, 1.0),
    headingColor: color(0.06, 0.09, 0.15, 1.0),
    strongColor: color(0.04, 0.07, 0.13, 1.0),
    emphasisColor: color(0.42, 0.22, 0.58, 1.0),
    linkColor: color(0.06, 0.36, 0.72, 1.0),
    codeColor: color(0.66, 0.16, 0.28, 1.0),
    quoteColor: color(0.32, 0.38, 0.48, 1.0),
    mutedColor: color(0.43, 0.48, 0.56, 1.0),
    ruleColor: color(0.58, 0.62, 0.68, 1.0),
    bodyFontName: bodyFontName,
    emphasisFontName: bodyFontName.italicFontVariant(),
    strongFontName: bodyFontName.boldFontVariant(),
    codeFontName: codeFontName,
    emphasisCodeFontName: codeFontName.italicFontVariant(),
    strongCodeFontName: codeFontName.boldFontVariant(),
    codeBlockStyle: initMarkdownBlockStyle(),
    maximumImageSize: initSize(640.0'f32, 420.0'f32),
    bodyFontSize: 14.0'f32,
    headingFontSizes: [30.0'f32, 25.0'f32, 21.0'f32, 18.0'f32, 16.0'f32, 14.0'f32],
    documentInsets: insets(24.0, 28.0, 24.0, 28.0),
    listIndent: 2,
    imagePrefix: "▧ ",
    thematicBreak:
      "────────────────────────────────────────",
  )
  for tokenClass in SyntaxTokenClass:
    result.syntaxTokenColors[tokenClass] = result.codeColor
  result.syntaxTokenColors[stcKeyword] = color(0.48, 0.14, 0.60, 1.0)
  result.syntaxTokenColors[stcIdentifier] = color(0.10, 0.31, 0.57, 1.0)
  result.syntaxTokenColors[stcString] = color(0.10, 0.43, 0.24, 1.0)
  result.syntaxTokenColors[stcNumber] = color(0.72, 0.32, 0.08, 1.0)
  result.syntaxTokenColors[stcComment] = result.mutedColor
  result.syntaxTokenColors[stcOperator] = color(0.08, 0.40, 0.66, 1.0)
  result.syntaxTokenColors[stcPunctuation] = result.ruleColor
  result.syntaxTokenColors[stcPreprocessor] = result.emphasisColor

proc initMarkdownParserConfig*(dialect = mddGitHub): MarkdownParserConfig =
  ## Creates an independent parser configuration for `dialect`.
  case dialect
  of mddCommonMark:
    markdownParser.initCommonmarkConfig()
  of mddGitHub:
    markdownParser.initGfmConfig()

proc resolvedConfig(config: MarkdownParserConfig): MarkdownParserConfig =
  if config.isNil:
    initMarkdownParserConfig()
  else:
    config

func isMarkdownRetirementPending*(receipt: MarkdownRetirement): bool =
  not receipt.isNil and receipt.xPending

func retainedMarkdownRetirementCost*(
    receipt: MarkdownRetirement
): MarkdownStateRetainedCost =
  if not receipt.isNil and receipt.xPending:
    result.bytes = receipt.xBytes
    result.incomplete = true

proc newMarkdownGrammarContext(
    sources: sink seq[MatterGrammarSource]
): MarkdownGrammarContext =
  result = MarkdownGrammarContext(sources: sources)
  for index in 0 ..< result.sources.len:
    let grammar {.cursor.} = result.sources[index]
    result.bytes +=
      uint64(
        grammar.path.len + grammar.content.len + grammar.scopeName.len +
          grammar.languageId.len
      )
    for item in grammar.extensions:
      result.bytes += uint64(item.len + sizeof(string))
    for item in grammar.fileNames:
      result.bytes += uint64(item.len + sizeof(string))

proc newMarkdownDocumentOwner*(
    source: sink string,
    config: MarkdownParserConfig = nil,
    grammarSources: sink seq[MatterGrammarSource] = @[],
): MarkdownDocumentOwner =
  ## Create a UI-thread document identity for built-in Markdown and Matter.
  ## Raises ValueError for a custom parser configuration.
  let resolved = config.resolvedConfig()
  var dialect: MarkdownParseDialect
  if not resolved.builtInMarkdownDialect(dialect):
    raise newException(ValueError, "shared Markdown requires a built-in parser")
  result = MarkdownDocumentOwner(
    xId: nextMarkdownOwnerId.fetchAdd(1'u64, moRelaxed) + 1'u64,
    xSource: source,
    xDialect: dialect,
    xEscape: resolved.escape,
    xKeepHtml: resolved.keepHtml,
    xGrammarContext: newMarkdownGrammarContext(grammarSources),
    xWorkerThreadId: -1,
  )
  result.xGrammarBytes = result.xGrammarContext.bytes

func markdownOwnerId*(owner: MarkdownDocumentOwner): uint64 =
  ## Opaque process-unique identity; zero means no shared owner.
  if owner.isNil: 0'u64 else: owner.xId

func retainedMarkdownViewStateCost*(
    state: MarkdownViewState
): MarkdownStateRetainedCost =
  ## Return a nonallocating logical lower bound; capacities are not included.
  result.incomplete = true
  result.bytes = uint64(sizeof(MarkdownViewState))
  for identifier in state.collapsedHeadingIds:
    result.bytes += uint64(sizeof(string) + identifier.len)
  for identifier in state.knownHeadingIds:
    result.bytes += uint64(sizeof(string) + identifier.len)
  for identifier in state.headingIdentifiers:
    result.bytes += uint64(sizeof(string) + identifier.len)

proc markdownAstPayload(token: markdownParser.Token): uint64 =
  if token.isNil:
    return
  result = uint64(sizeof(token[]) + token.doc.len)
  if token of markdownParser.CodeBlock:
    result += uint64(markdownParser.CodeBlock(token).info.len)
  when MarkdownMermaidEnabled:
    if token of MarkdownMermaidBlock:
      result += uint64(sizeof(string) + MarkdownMermaidBlock(token).svg.len)
  if token of markdownParser.Paragraph:
    result += uint64(markdownParser.Paragraph(token).trailing.len)
  if token of markdownParser.Blockquote:
    let quote = markdownParser.Blockquote(token)
    for chunk in quote.chunks:
      if not chunk.isNil:
        result += uint64(sizeof(chunk[]) + chunk.doc.len)
  for child in token.children:
    result += uint64(sizeof(pointer) * 3) + markdownAstPayload(child)

proc markdownOwnerRetention*(owner: MarkdownDocumentOwner): MarkdownOwnerRetention =
  ## Estimate currently known logical payload without materializing resources.
  ## Unknown allocator capacity, AST, workers and native assets are incomplete.
  if owner.isNil:
    return
  result.ownerId = owner.xId
  result.pending = owner.xPending
  result.incomplete = true
  result.bytes = uint64(sizeof(owner[]) + owner.xSource.len)
  result.bytes += owner.xAstBytes + owner.xGrammarBytes + owner.xHighlightBytes
  result.bytes += uint64(owner.xCodeIndices.len * (sizeof(pointer) + sizeof(int)))
  result.bytes += uint64(owner.xHighlights.len * sizeof(seq[SyntaxTokenSpan]))
  if owner.xHasBatch:
    result.bytes += uint64(owner.xPendingBatch.spans.len * sizeof(SyntaxTokenSpan))
  if owner.xPending:
    # Request transfer owns an independent source while work is in flight.
    result.bytes += uint64(owner.xSource.len)

proc addMarkdownImagePayload(estimate: var TextPayloadEstimate, image: ImageResource) =
  if image.isNil or not estimate.claimTextPayloadOwner(tpoImage, cast[pointer](image)):
    return
  let payload = image.imageResourcePayload()
  estimate.addTextPayloadBytes(payload.descriptorBytes)
  if estimate.claimTextPayloadOwner(tpoImagePixels, payload.pixelIdentity):
    estimate.addTextPayloadBytes(payload.pixelBytes)
  estimate.incomplete = estimate.incomplete or payload.incomplete

proc retainedMarkdownCost*(view: MarkdownView): MarkdownRetainedCost =
  ## Report logical owner and view lower bounds without materializing text.
  if view.isNil:
    return
  result.viewIncomplete = true
  result.viewBytes =
    uint64(sizeof(view[]) + view.xMarkdown.len) + view.xStandaloneAstBytes
  if view.xDocumentOwner.isNil and not view.xGrammarContext.isNil:
    result.viewBytes += view.xGrammarContext.bytes
  var payload: TextPayloadEstimate
  let textView = MarkdownTextView(view.textView())
  payload.addTextStoragePayload(view.textStorage())
  payload.addTextLayoutPayload(textView.layoutManager())
  for index in 0 ..< view.xMarkdownCodePresentations.len:
    let presentation {.cursor.} = view.xMarkdownCodePresentations[index]
    payload.addTextStoragePayload(presentation.storage)
    payload.addTextPayloadBytes(presentation.slices.len * sizeof(MarkdownCodeSlice))
  for index in 0 ..< textView.markdownCodeBlocks.len:
    let presentation {.cursor.} = textView.markdownCodeBlocks[index]
    payload.addTextStoragePayload(presentation.storage)
    payload.addTextPayloadBytes(presentation.savedSelection.len * sizeof(TextRange))
    if not presentation.textView.isNil:
      payload.addTextLayoutPayload(presentation.textView.layoutManager())
  for index in 0 ..< textView.markdownTables.len:
    let table {.cursor.} = textView.markdownTables[index]
    payload.addTextStoragePayload(table.storage)
    payload.addTextPayloadBytes(table.savedSelection.len * sizeof(TextRange))
    if not table.textView.isNil:
      payload.addTextLayoutPayload(table.textView.layoutManager())
  payload.addTextPayloadBytes(
    view.xMarkdownCodePresentations.len * sizeof(MarkdownCodeBlockPresentation)
  )
  payload.addTextPayloadBytes(
    textView.markdownCodeBlocks.len * sizeof(MarkdownCodeBlockScrollPresentation)
  )
  payload.addTextPayloadBytes(
    textView.markdownTables.len * sizeof(MarkdownTableScrollPresentation)
  )
  payload.addTextPayloadBytes(
    textView.markdownImages.len * sizeof(MarkdownImagePresentation)
  )
  for index in 0 ..< textView.markdownImages.len:
    let presentation {.cursor.} = textView.markdownImages[index]
    payload.addMarkdownImagePayload(presentation.image)
    if not presentation.svgView.isNil:
      payload.addTextPayloadBytes(presentation.svgView.layerStorageBytes())
  for key, asset in view.xImageCache:
    payload.addTextPayloadBytes(key.len + sizeof(string))
    payload.addMarkdownImagePayload(asset.image)
    payload.addTextPayloadBytes(
      asset.mediaType.len + asset.svg.layers.len * sizeof(SvgLayer)
    )
  payload.addTextPayloadBytes(
    view.xMarkdownNavigationItems.len * sizeof(MarkdownNavigationItem)
  )
  result.viewBytes += payload.bytes
  result.viewIncomplete = result.viewIncomplete or payload.incomplete
  if not view.xDocumentOwner.isNil:
    let owner = view.xDocumentOwner.markdownOwnerRetention()
    result.ownerId = owner.ownerId
    result.ownerBytes = owner.bytes
    result.ownerIncomplete = owner.incomplete
  for id in view.xCollapsedMarkdownHeadings:
    result.viewBytes += uint64(id.len + sizeof(string))
  for id in view.xKnownMarkdownHeadings:
    result.viewBytes += uint64(id.len + sizeof(string))

func scaledDown(size, maximumSize: Size): Size =
  if size.width <= 0.0'f32 or size.height <= 0.0'f32:
    return
  var scale = 1.0'f32
  if maximumSize.width > 0.0'f32:
    scale = min(scale, maximumSize.width / size.width)
  if maximumSize.height > 0.0'f32:
    scale = min(scale, maximumSize.height / size.height)
  initSize(size.width * scale, size.height * scale)

func resolvedImageSize(imageSize, requestedSize: Size): Size =
  if requestedSize.width > 0.0'f32 and requestedSize.height > 0.0'f32:
    requestedSize
  elif requestedSize.width > 0.0'f32:
    initSize(
      requestedSize.width, imageSize.height * requestedSize.width / imageSize.width
    )
  elif requestedSize.height > 0.0'f32:
    initSize(
      imageSize.width * requestedSize.height / imageSize.height, requestedSize.height
    )
  else:
    imageSize

proc imageForMarkdownDisplay(view: MarkdownView, image: ImageResource): ImageResource =
  if image.isNil:
    return
  let
    sourceSize = image.size()
    displaySize = sourceSize.scaledDown(view.xMarkdownStyle.maximumImageSize)
    width = max(1, ceil(displaySize.width).int)
    height = max(1, ceil(displaySize.height).int)
  if width >= sourceSize.width.int and height >= sourceSize.height.int:
    return image
  let name = "markdown.scaled:" & $Hash(image.imageId()) & ":" & $width & "x" & $height
  result = newImageResource(image.pixels().resize(width, height), name = name)

proc imageLineFontSize(attributes: TextAttributes, imageHeight: float32): float32 =
  let
    probeFontSize = max(attributes.fontSize, 1.0'f32)
    probeStyle = TextStyle(
      color: attributes.foregroundColor,
      fontName: attributes.fontName,
      fontFace: attributes.fontFace,
      fontSize: probeFontSize,
      language: attributes.language,
    )
    probeLineHeight = textNaturalSize("", probeStyle).height
  if probeLineHeight <= 0.0'f32:
    return max(imageHeight + MarkdownImageBlockSpacing, probeFontSize)
  let targetLineHeight = max(imageHeight + MarkdownImageBlockSpacing, probeLineHeight)
  result = probeFontSize * targetLineHeight / probeLineHeight
  var measuredStyle = probeStyle
  for _ in 0 ..< 2:
    measuredStyle.fontSize = result
    let measuredLineHeight = textNaturalSize("", measuredStyle).height
    if measuredLineHeight <= 0.0'f32 or
        abs(measuredLineHeight - targetLineHeight) <= 0.5'f32:
      break
    result *= targetLineHeight / measuredLineHeight

proc resolvedImageContentType(asset: MarkdownImageAsset, url: string): string =
  result = asset.mediaType.normalizedMediaType()
  if not result.isImageMediaType():
    result = initUrl(url).mediaType()
  if not result.isImageMediaType():
    result = "image/*"

proc markdownSvgResource(
    data: string, style: MarkdownStyle, language = defaultLanguageTag()
): SvgMtsdfResource =
  let fontName = style.bodyFontName
  let fontFace = style.bodyFontFace
  newSvgMtsdfResource(
    data,
    resolveFont = proc(family: string, size: float32): FontRef =
      TextStyle(
        fontName: fontName, fontFace: fontFace, fontSize: size, language: language
      ).textFont(),
  )

func bodyAttributes(style: MarkdownStyle): TextAttributes =
  defaultTextAttributes(
    style.textColor,
    max(style.bodyFontSize, 1.0'f32),
    style.bodyFontName,
    fontFace = style.bodyFontFace,
  )

func codeAttributes(style: MarkdownStyle, base: TextAttributes): TextAttributes =
  result = base
  result.foregroundColor = style.codeColor
  result.fontName = style.codeFontName
  result.fontFace = style.codeFontFace

func mutedCodeAttributes(style: MarkdownStyle, base: TextAttributes): TextAttributes =
  result = base
  result.foregroundColor = style.mutedColor
  result.fontName = style.codeFontName
  result.fontFace = style.codeFontFace
  result.fontSize = max(base.fontSize - 1.0'f32, 1.0'f32)

func emphasizedFontName(
    style: MarkdownStyle, baseFontName: string, strong: bool
): string =
  let configured =
    if baseFontName in
        [style.codeFontName, style.emphasisCodeFontName, style.strongCodeFontName]:
      if strong: style.strongCodeFontName else: style.emphasisCodeFontName
    else:
      if strong: style.strongFontName else: style.emphasisFontName
  if configured.len > 0:
    configured
  elif strong:
    baseFontName.boldFontVariant()
  else:
    baseFontName.italicFontVariant()

func emphasizedFontFace(
    style: MarkdownStyle, baseFontName: string, strong: bool
): SystemTypeface =
  if baseFontName in
      [style.codeFontName, style.emphasisCodeFontName, style.strongCodeFontName]:
    if strong: style.strongCodeFontFace else: style.emphasisCodeFontFace
  else:
    if strong: style.strongFontFace else: style.emphasisFontFace

func emphasisAttributes(
    style: MarkdownStyle, attributes: TextAttributes, strong: bool
): TextAttributes =
  result = attributes
  result.foregroundColor = if strong: style.strongColor else: style.emphasisColor
  result.fontName = style.emphasizedFontName(result.fontName, strong)
  result.fontFace = style.emphasizedFontFace(result.fontName, strong)

func linkAttributes(
    style: MarkdownStyle, attributes: TextAttributes, url: string
): TextAttributes =
  result = attributes
  result.foregroundColor = style.linkColor
  result.link = url
  result.underlineStyle = tldsSingle

func childBuilder(builder: MarkdownBuilder): MarkdownBuilder =
  ## An empty builder with the same style, loaders and highlighting.
  MarkdownBuilder(
    style: builder.style,
    imageLoader: builder.imageLoader,
    syntaxHighlighter: builder.syntaxHighlighter,
    codeIndex: builder.codeIndex,
    docCodeIndex: builder.docCodeIndex,
    docMermaidSvg: builder.docMermaidSvg,
    cachedCodeSpans: builder.cachedCodeSpans,
    tableColumnLimit: builder.tableColumnLimit,
  )

proc add(builder: var MarkdownBuilder, value: string, attributes: TextAttributes) =
  let length = value.runeLen
  if length == 0:
    return
  let start = builder.runeLength
  builder.text.add value
  builder.runeLength += length
  builder.runs.add(initTextRange(start, length), attributes)

proc addBlockBreak(builder: var MarkdownBuilder, attributes: TextAttributes) =
  if builder.text.len == 0 or builder.text.endsWith("\n\n"):
    return
  if builder.text.endsWith("\n"):
    builder.add("\n", attributes)
  else:
    builder.add("\n\n", attributes)

proc add(builder: var MarkdownBuilder, rendered: sink MarkdownBuilder) =
  let offset = builder.runeLength
  builder.hasTables = builder.hasTables or rendered.hasTables
  builder.imageUrls.add(rendered.imageUrls)
  builder.text.add rendered.text
  builder.runeLength += rendered.runeLength
  builder.runs.append(rendered.runs, offset)
  for presentation in rendered.codeBlocks.mitems:
    var shifted = move presentation
    shifted.range =
      initTextRange(offset + int(shifted.range.location), int(shifted.range.length))
    for slice in shifted.slices.mitems:
      slice.documentStart += offset
    for slice in shifted.sourceSlices.mitems:
      slice.documentStart += offset
    builder.codeBlocks.add shifted
  for presentation in rendered.images.mitems:
    var shifted = move presentation
    shifted.range =
      initTextRange(offset + int(shifted.range.location), int(shifted.range.length))
    builder.images.add move shifted
  for presentation in rendered.tables:
    var shifted = presentation
    shifted.range = initTextRange(
      offset + int(presentation.range.location), int(presentation.range.length)
    )
    for slice in shifted.sourceSlices.mitems:
      slice.documentStart += offset
    builder.tables.add shifted
  for presentation in rendered.headings:
    var shifted = presentation
    shifted.range = initTextRange(
      offset + int(presentation.range.location), int(presentation.range.length)
    )
    builder.headings.add shifted
  for item in rendered.navigationItems:
    var shifted = item
    shifted.range =
      initTextRange(offset + int(item.range.location), int(item.range.length))
    builder.navigationItems.add shifted
  for quote in rendered.quotes:
    var shifted = quote
    shifted.range =
      initTextRange(offset + int(quote.range.location), int(quote.range.length))
    builder.quotes.add shifted

proc renderInline(
  builder: var MarkdownBuilder, token: markdownParser.Token, attributes: TextAttributes
)

proc renderInlineChildren(
    builder: var MarkdownBuilder,
    token: markdownParser.Token,
    attributes: TextAttributes,
    skipPrefixBytes = 0,
) =
  let prefixEnd = token.pos - token.doc.len + skipPrefixBytes
  var skippingPrefix = skipPrefixBytes > 0
  for child in token.children:
    if skippingPrefix:
      # Inline positions are source byte endpoints. Consume the task marker
      # without changing the AST, including markers parsed as reference links.
      if child.pos <= prefixEnd:
        skippingPrefix = child.pos < prefixEnd
        continue
      skippingPrefix = false
      if child of markdownParser.Text:
        let skipped = max(prefixEnd - (child.pos - child.doc.len), 0)
        if skipped > 0:
          builder.add(
            child.doc[skipped ..< child.doc.len].replace("\n", " "), attributes
          )
          continue
    builder.renderInline(child, attributes)

proc addImageAttachment(
    builder: var MarkdownBuilder,
    presentation: sink MarkdownImagePresentation,
    attachment: TextAttachment,
    attributes: TextAttributes,
) =
  if builder.text.len > 0 and not builder.text.endsWith("\n"):
    builder.add("\n", attributes)

  let start = builder.runeLength
  var imageAttributes = attributes
  imageAttributes.foregroundColor = color(0.0, 0.0, 0.0, 0.0)
  imageAttributes.fontSize = attributes.imageLineFontSize(attachment.size.height)
  imageAttributes.link = attachment.fileUrl
  imageAttributes.attachment = attachment
  builder.add(" ", imageAttributes)
  presentation.range = initTextRange(start, 1)
  presentation.displaySize = attachment.size
  builder.images.add move presentation
  builder.add("\n", attributes)

proc renderSvgBlock(
    builder: var MarkdownBuilder,
    data, identifier, label: string,
    attributes: TextAttributes,
): bool =
  try:
    var svg = markdownSvgResource(data, builder.style, attributes.language)
    let size =
      initSize(svg.size.x, svg.size.y).scaledDown(builder.style.maximumImageSize)
    let attachment = initTextAttachment(
      identifier = identifier,
      contentType = "image/svg+xml",
      size = svgPreviewSize(size),
      metadata = [TextMetadataItem(key: "alt", value: label)],
    )
    builder.addImageAttachment(
      MarkdownImagePresentation(
        svgView: newSvgView(move svg, accessibilityLabel = label)
      ),
      attachment,
      attributes,
    )
    return true
  except CatchableError:
    discard

proc renderImage(
    builder: var MarkdownBuilder,
    url, alt, title: string,
    attributes: TextAttributes,
    requestedSize = Size(),
    description: markdownParser.Token = nil,
) =
  ## Add an image attachment, or a link to the image when it cannot be loaded.
  ## The link shows `description`'s inlines when given, else `alt`.
  builder.imageUrls.add(url)
  var asset: MarkdownImageAsset
  if not builder.imageLoader.isNil:
    try:
      asset = builder.imageLoader(url)
    except CatchableError:
      discard

  let hasSvg = asset.svg.layers.len > 0
  let imageSize =
    if hasSvg:
      initSize(asset.svg.size.x, asset.svg.size.y)
    elif not asset.image.isNil:
      asset.image.size()
    else:
      Size()
  if imageSize.width <= 0 or imageSize.height <= 0:
    var fallbackAttributes = attributes
    fallbackAttributes.foregroundColor = builder.style.linkColor
    fallbackAttributes.link = url
    builder.add(builder.style.imagePrefix, fallbackAttributes)
    if description.isNil or description.children.head.isNil:
      builder.add(alt, fallbackAttributes)
    else:
      builder.renderInlineChildren(description, fallbackAttributes)
    return

  let
    displaySize = imageSize.resolvedImageSize(requestedSize).scaledDown(
        builder.style.maximumImageSize
      )
    fileName = initUrl(url).lastPathComponent()
  let attachment = initTextAttachment(
    identifier = "markdown-image:" & url,
    contentType = asset.resolvedImageContentType(url),
    fileName = fileName,
    fileUrl = url,
    size =
      if hasSvg:
        svgPreviewSize(displaySize)
      else:
        displaySize,
    metadata = [
      TextMetadataItem(key: "alt", value: alt),
      TextMetadataItem(key: "title", value: title),
    ],
  )
  let presentation =
    if hasSvg:
      let label = if alt.len > 0: alt else: "SVG image"
      MarkdownImagePresentation(
        svgView: newSvgView(move asset.svg, accessibilityLabel = label)
      )
    else:
      MarkdownImagePresentation(image: asset.image)
  builder.addImageAttachment(presentation, attachment, attributes)

proc renderRawSvg(
    builder: var MarkdownBuilder, html: string, attributes: TextAttributes
): bool =
  if html.len == 0 or (html[0] != '<' and not html[0].isSpaceAscii):
    return
  let markup = html.strip()
  markup.startsWith("<svg") and markup.endsWith("</svg>") and
    builder.renderSvgBlock(
      markup, "markdown-svg:" & $hash(markup), "SVG image", attributes
    )

proc renderHtmlImages(
    builder: var MarkdownBuilder, html: string, attributes: TextAttributes
): bool =
  if builder.renderRawSvg(html, attributes):
    return true
  var htmlImages: seq[MarkdownHtmlImage]
  if not html.parseMarkdownHtmlImages(htmlImages):
    return
  for htmlImage in htmlImages:
    builder.renderImage(
      htmlImage.url,
      htmlImage.alt,
      htmlImage.title,
      attributes,
      initSize(htmlImage.width, htmlImage.height),
    )
  true

proc renderInline(
    builder: var MarkdownBuilder,
    token: markdownParser.Token,
    attributes: TextAttributes,
) =
  if token.isNil:
    return
  if token of markdownParser.Text:
    # nim-markdown may leave a soft break in its fallback Text token.
    builder.add(token.doc.replace("\n", " "), attributes)
  elif token of markdownParser.Escape:
    builder.add(token.doc, attributes)
  elif token of markdownParser.HtmlEntity:
    let decoded = htmlEntityToUtf8(token.doc)
    builder.add(if decoded.len > 0: decoded else: token.doc, attributes)
  elif token of markdownParser.SoftBreak:
    # A physical source line ending remains part of the surrounding paragraph.
    # Preserve word separation while leaving wrapping to the text layout engine.
    builder.add(" ", attributes)
  elif token of markdownParser.HardBreak:
    builder.add("\n", attributes)
  elif token of markdownParser.CodeSpan:
    builder.add(token.doc, builder.style.codeAttributes(attributes))
  elif token of markdownParser.Strikethrough:
    var strikeAttributes = attributes
    strikeAttributes.strikethroughStyle = tldsSingle
    builder.add(token.doc, strikeAttributes)
  elif token of markdownParser.Em:
    builder.renderInlineChildren(
      token, builder.style.emphasisAttributes(attributes, strong = false)
    )
  elif token of markdownParser.Strong:
    builder.renderInlineChildren(
      token, builder.style.emphasisAttributes(attributes, strong = true)
    )
  elif token of markdownParser.Link:
    builder.renderInlineChildren(
      token, builder.style.linkAttributes(attributes, markdownParser.Link(token).url)
    )
  elif token of markdownParser.AutoLink:
    let link = markdownParser.AutoLink(token)
    builder.add(link.text, builder.style.linkAttributes(attributes, link.url))
  elif token of markdownParser.Image:
    let image = markdownParser.Image(token)
    builder.renderImage(
      image.url, image.alt, image.title, attributes, description = image
    )
  elif token of markdownParser.InlineHtml:
    if not builder.renderHtmlImages(token.doc, attributes):
      builder.add(token.doc, builder.style.mutedCodeAttributes(attributes))
  elif not token.children.head.isNil:
    builder.renderInlineChildren(token, attributes)
  else:
    builder.add(token.doc, attributes)

func paragraphAttributes(
    style: MarkdownStyle, attributes: TextAttributes
): TextAttributes =
  result = attributes
  if style.justifiesParagraphs:
    result.paragraphStyle.alignment = taJustified

proc addParagraphNavigation(builder: var MarkdownBuilder, start: int) =
  ## Make the text added since `start` a block for keyboard navigation.
  if builder.runeLength > start:
    builder.navigationItems.add MarkdownNavigationItem(
      range: initTextRange(start, builder.runeLength - start),
      sectionIdentifier: builder.sectionIdentifier,
    )

proc renderParagraph(
    builder: var MarkdownBuilder,
    token: markdownParser.Token,
    attributes: TextAttributes,
    skipPrefixBytes = 0,
) =
  let start = builder.runeLength
  builder.renderInlineChildren(
    token, builder.style.paragraphAttributes(attributes), skipPrefixBytes
  )
  builder.addParagraphNavigation(start)

proc renderBlock(
  builder: var MarkdownBuilder, token: markdownParser.Token, attributes: TextAttributes
)

proc renderList(
  builder: var MarkdownBuilder,
  token: markdownParser.Token,
  depth: int,
  attributes: TextAttributes,
)

func endsWithCodeBlock(builder: MarkdownBuilder): bool =
  builder.codeBlocks.len > 0 and
    builder.codeBlocks[^1].range.maxIndex == builder.runeLength

func taskListMarker(item: markdownParser.Li): tuple[symbol: string, prefixBytes: int] =
  if item.children.head.isNil:
    return
  let paragraph = item.children.head.value
  if not (paragraph of markdownParser.Paragraph):
    return
  let source = paragraph.doc
  if source.len < 3 or source[0] != '[' or source[2] != ']' or
      (source.len > 3 and source[3] notin Whitespace):
    return
  case source[1]
  of ' ':
    result.symbol = "☐"
  of 'x', 'X':
    result.symbol = "☑"
  of '-':
    result.symbol = "☒"
  else:
    return
  result.prefixBytes = 3
  while result.prefixBytes < source.len and source[result.prefixBytes] in Whitespace:
    inc result.prefixBytes

var listPrefixWidths {.threadvar.}: Table[Hash, float32]

proc listPrefixWidth(prefix: string, attributes: TextAttributes): float32 =
  ## Advance of a list item's indentation and marker, where its text begins.
  var measured = attributes
  measured.paragraphStyle = initTextParagraphStyle(lineBreakMode = tlbmClipping)
  let key =
    hash((prefix, measured.fontName, measured.fontFace.file.path, measured.fontSize))
  if key in listPrefixWidths:
    return listPrefixWidths[key]
  let layout = textLayoutForMeasurement(
    rect(0.0'f32, 0.0'f32, 10_000.0'f32, max(measured.fontSize * 4.0'f32, 100.0'f32)),
    newTextStorage(prefix, measured),
  )
  for glyphIndex in 0 ..< layout.arrangedGlyphs.len:
    result += layout.arrangedGlyphs[glyphIndex].advance[0]
  listPrefixWidths[key] = result

proc addListItemMarker(
    builder: var MarkdownBuilder,
    marker, taskSymbol: string,
    depth: int,
    attributes: TextAttributes,
): tuple[continuation: string, itemAttributes: TextAttributes] =
  ## Add an item's indentation and marker. Returns the indentation that lines
  ## the item's later blocks up with its text, and the attributes that hang
  ## its wrapped lines there.
  let
    itemMarker =
      if taskSymbol.len == 0:
        marker
      elif marker == "•":
        taskSymbol
      else:
        marker & " " & taskSymbol
    indentation = " ".repeat(max(depth * builder.style.listIndent, 0))
    prefix = indentation & itemMarker & " "
  result.continuation = indentation & " ".repeat(itemMarker.runeLen + 1)
  result.itemAttributes = attributes
  result.itemAttributes.paragraphStyle.headIndent =
    attributes.paragraphStyle.firstLineHeadIndent + prefix.listPrefixWidth(attributes)
  var markerAttributes = result.itemAttributes
  markerAttributes.foregroundColor = builder.style.mutedColor
  builder.add(prefix, markerAttributes)

proc addListItemSeparator(builder: var MarkdownBuilder, attributes: TextAttributes) =
  if builder.endsWithCodeBlock():
    builder.addBlockBreak(attributes)
  else:
    builder.add("\n", attributes)

proc renderListItem(
    builder: var MarkdownBuilder,
    item: markdownParser.Li,
    marker: string,
    depth: int,
    attributes: TextAttributes,
) =
  let
    task = item.taskListMarker()
    (continuation, itemAttributes) =
      builder.addListItemMarker(marker, task.symbol, depth, attributes)

  var first = true
  for child in item.children:
    if child of markdownParser.Ul or child of markdownParser.Ol:
      builder.addListItemSeparator(attributes)
      builder.renderList(child, depth + 1, attributes)
    else:
      if child of markdownParser.CodeBlock or builder.endsWithCodeBlock():
        builder.addBlockBreak(attributes)
        builder.add(continuation, itemAttributes)
      elif not first:
        builder.add("\n", attributes)
        builder.add(continuation, itemAttributes)
      if first and task.prefixBytes > 0:
        builder.renderParagraph(child, itemAttributes, task.prefixBytes)
      else:
        builder.renderBlock(child, itemAttributes)
    first = false

proc renderList(
    builder: var MarkdownBuilder,
    token: markdownParser.Token,
    depth: int,
    attributes: TextAttributes,
) =
  var index =
    if token of markdownParser.Ol:
      markdownParser.Ol(token).start
    else:
      1
  var first = true
  for child in token.children:
    if child of markdownParser.Li:
      if not first:
        builder.addListItemSeparator(attributes)
      let marker =
        if token of markdownParser.Ol:
          $index & "."
        else:
          "•"
      builder.renderListItem(markdownParser.Li(child), marker, depth, attributes)
      inc index
      first = false

func tableAlignment(cell: markdownParser.Token): MarkdownTableAlignment =
  let alignment =
    if cell of markdownParser.THeadCell:
      markdownParser.THeadCell(cell).align
    elif cell of markdownParser.TBodyCell:
      markdownParser.TBodyCell(cell).align
    else:
      ""
  case alignment
  of "center": mtaCenter
  of "right": mtaRight
  else: mtaLeft

func tableAttributes(cell: MarkdownTableCell, index: int): TextAttributes =
  var low = 0
  var high = cell.runs.len
  while low < high:
    let middle = (low + high) div 2
    if cell.runs.rangeAt(middle).maxIndex <= index:
      low = middle + 1
    else:
      high = middle
  if low < cell.runs.len:
    cell.runs[low].attributes
  else:
    cell.paddingAttributes

func tableWhitespace(cell: MarkdownTableCell, index: int, value: Rune): bool =
  value.isWhiteSpace and not cell.tableAttributes(index).hasAttachment

func naturalTableCellWidth(cell: MarkdownTableCell): int =
  var
    lineWidth = 0
    pendingSpace = false
  for index, value in cell.content:
    if value == Rune('\n'):
      result = max(result, lineWidth)
      lineWidth = 0
      pendingSpace = false
    elif cell.tableWhitespace(index, value):
      pendingSpace = lineWidth > 0
    else:
      if pendingSpace:
        inc lineWidth
      inc lineWidth
      pendingSpace = false
  max(result, lineWidth)

func minimumTableCellWidth(cell: MarkdownTableCell): int =
  var wordWidth = 0
  for index, value in cell.content:
    if value == Rune('\n') or cell.tableWhitespace(index, value):
      result = max(result, wordWidth)
      wordWidth = 0
    else:
      inc wordWidth
  result = max(result, wordWidth)
  result =
    max(result, min(cell.naturalTableCellWidth(), MarkdownTablePreferredCellWidth))

proc appendTableWord(
    lines: var seq[MarkdownTableLine],
    line: var MarkdownTableLine,
    start, stop, pendingSpace, limit: int,
) =
  if start >= stop:
    return
  let spacing = if line.width > 0 and pendingSpace >= 0: 1 else: 0
  if line.width > 0 and line.width + spacing + stop - start > limit:
    lines.add move line
    line = MarkdownTableLine()
  let space = if line.width > 0: pendingSpace else: -1
  line.words.add MarkdownTableWord(start: start, stop: stop, space: space)
  line.width += stop - start + (if space >= 0: 1 else: 0)

proc wrapTableCell(cell: MarkdownTableCell, width: int): seq[MarkdownTableLine] =
  let limit = max(width, 1)
  var
    line: MarkdownTableLine
    wordStart = -1
    pendingSpace = -1
  for index, value in cell.content:
    if value == Rune('\n') or cell.tableWhitespace(index, value):
      if wordStart >= 0:
        result.appendTableWord(line, wordStart, index, pendingSpace, limit)
        wordStart = -1
        pendingSpace = -1
      if value == Rune('\n'):
        result.add move line
        line = MarkdownTableLine()
        pendingSpace = -1
      elif line.width > 0:
        pendingSpace = index
    elif wordStart < 0:
      wordStart = index
  if wordStart >= 0:
    result.appendTableWord(line, wordStart, cell.content.len, pendingSpace, limit)
  if line.width > 0 or result.len == 0:
    result.add move line

func fittedTableWidths(
    naturalWidths, minimumWidths: openArray[int], columnLimit: int
): seq[int] =
  if naturalWidths.len == 0:
    return
  let
    separatorColumns = MarkdownTableSeparatorWidth * (naturalWidths.len - 1)
    contentLimit = max(
      columnLimit - separatorColumns,
      MarkdownTableMinimumColumnWidth * naturalWidths.len,
    )
  var
    maximumWidth = MarkdownTableMinimumColumnWidth
    minimumTotal = 0
    naturalTotal = 0
  for index, width in naturalWidths:
    let
      minimumWidth = max(minimumWidths[index], MarkdownTableMinimumColumnWidth)
      naturalWidth = max(width, minimumWidth)
    maximumWidth = max(maximumWidth, naturalWidth)
    minimumTotal += minimumWidth
    naturalTotal += naturalWidth
  if naturalTotal <= contentLimit:
    for index, width in naturalWidths:
      result.add max(max(width, minimumWidths[index]), MarkdownTableMinimumColumnWidth)
    return
  if minimumTotal >= contentLimit:
    for width in minimumWidths:
      result.add max(width, MarkdownTableMinimumColumnWidth)
    return

  var
    low = 0
    high = maximumWidth
    cap = 0
  while low <= high:
    let candidate = (low + high) div 2
    var used = 0
    for index, width in naturalWidths:
      let minimumWidth = max(minimumWidths[index], MarkdownTableMinimumColumnWidth)
      used += max(min(max(width, minimumWidth), candidate), minimumWidth)
    if used <= contentLimit:
      cap = candidate
      low = candidate + 1
    else:
      high = candidate - 1

  var used = 0
  for index, width in naturalWidths:
    let
      minimumWidth = max(minimumWidths[index], MarkdownTableMinimumColumnWidth)
      fitted = max(min(max(width, minimumWidth), cap), minimumWidth)
    result.add fitted
    used += fitted
  var remaining = contentLimit - used
  while remaining > 0:
    var distributed = false
    for index, naturalWidth in naturalWidths:
      let target = max(naturalWidth, minimumWidths[index])
      if result[index] < target and remaining > 0:
        inc result[index]
        dec remaining
        distributed = true
    if not distributed:
      break

func withRowBackground(attributes: TextAttributes, background: Color): TextAttributes =
  ## Shade a striped table row unless the text already has its own background.
  result = attributes
  if background.a > 0.0'f32 and result.backgroundColor.a == 0.0'f32:
    result.backgroundColor = background

proc addTableCellLine(
    builder: var MarkdownBuilder,
    cell: MarkdownTableCell,
    line: MarkdownTableLine,
    width: int,
    alignment: MarkdownTableAlignment,
    paddingAttributes: TextAttributes,
    rowBackground: Color,
) =
  let paddingAttributes = paddingAttributes.withRowBackground(rowBackground)
  let padding = max(width - line.width, 0)
  var leftPadding, rightPadding: int
  case alignment
  of mtaLeft:
    rightPadding = padding
  of mtaCenter:
    leftPadding = padding div 2
    rightPadding = padding - leftPadding
  of mtaRight:
    leftPadding = padding
  if leftPadding > 0:
    builder.add(" ".repeat(leftPadding), paddingAttributes)
  for word in line.words:
    if word.space >= 0:
      builder.add(
        " ", cell.tableAttributes(word.space).withRowBackground(rowBackground)
      )
    for index in word.start ..< word.stop:
      let
        start = builder.runeLength
        attributes = cell.tableAttributes(index).withRowBackground(rowBackground)
      builder.add($cell.content[index], attributes)
      if attributes.hasAttachment:
        for image in cell.images:
          if int(image.range.location) <= index and image.range.maxIndex > index:
            var placed = image
            placed.range = initTextRange(start, 1)
            builder.images.add move placed
  if rightPadding > 0:
    builder.add(" ".repeat(rightPadding), paddingAttributes)

func tableTextAttributes(
    builder: MarkdownBuilder, attributes: TextAttributes
): TextAttributes =
  result = attributes
  result.fontName = builder.style.codeFontName
  result.fontFace = builder.style.codeFontFace
  result.fontSize = max(builder.style.bodyFontSize * MarkdownTableFontScale, 1.0'f32)
  result.paragraphStyle.lineBreakMode = tlbmClipping

func tableRowAttributes(
    builder: MarkdownBuilder, tableAttributes: TextAttributes, header: bool
): TextAttributes =
  result = tableAttributes
  if header:
    result.foregroundColor = builder.style.headingColor
    result.fontName = builder.style.strongCodeFontName
    result.fontFace = builder.style.strongCodeFontFace

proc addTableCell(
    builder: var MarkdownBuilder,
    row: var MarkdownTableRow,
    rendered: var MarkdownBuilder,
    alignment: MarkdownTableAlignment,
    rowAttributes: TextAttributes,
) =
  builder.imageUrls.add(rendered.imageUrls)
  row.cells.add MarkdownTableCell(
    content: utf8RunesForText(rendered.text),
    runs: move rendered.runs,
    images: move rendered.images,
    alignment: alignment,
    paddingAttributes: rowAttributes,
  )

proc layoutTable(
  builder: var MarkdownBuilder,
  rows: seq[MarkdownTableRow],
  tableAttributes: TextAttributes,
)

proc renderTable(
    builder: var MarkdownBuilder,
    table: markdownParser.Token,
    attributes: TextAttributes,
) =
  let tableAttributes = builder.tableTextAttributes(attributes)
  var rows: seq[MarkdownTableRow]
  for section in table.children:
    let isHeader = section of markdownParser.THead
    for row in section.children:
      let rowAttributes = builder.tableRowAttributes(tableAttributes, isHeader)
      var renderedRow = MarkdownTableRow(header: isHeader)
      for cell in row.children:
        var renderedCell = builder.childBuilder()
        renderedCell.renderInlineChildren(cell, rowAttributes)
        builder.addTableCell(
          renderedRow, renderedCell, cell.tableAlignment(), rowAttributes
        )
      rows.add move renderedRow
  builder.layoutTable(rows, tableAttributes)

proc layoutTable(
    builder: var MarkdownBuilder,
    rows: seq[MarkdownTableRow],
    tableAttributes: TextAttributes,
) =
  ## Fit the rendered rows' columns to the column limit and lay them out as
  ## monospaced text, keeping overflowing tables as a scrollable presentation.
  var columnCount = 0
  for row in rows:
    columnCount = max(columnCount, row.cells.len)
  if columnCount == 0:
    return

  var
    naturalWidths = newSeq[int](columnCount)
    minimumWidths = newSeq[int](columnCount)
  for row in rows:
    for index, cell in row.cells:
      naturalWidths[index] = max(naturalWidths[index], cell.naturalTableCellWidth())
      minimumWidths[index] = max(minimumWidths[index], cell.minimumTableCellWidth())
  let widths = naturalWidths.fittedTableWidths(
    minimumWidths,
    if builder.tableColumnLimit > 0:
      builder.tableColumnLimit
    else:
      MarkdownTableDefaultColumnLimit,
  )
  var tableColumnWidth = MarkdownTableSeparatorWidth * (columnCount - 1)
  for width in widths:
    tableColumnWidth += width
  let
    tableStart = builder.runeLength
    tableStartByte = builder.text.len
    tableStartRun = max(builder.runs.len - 1, 0)
  var
    separatorAttributes = tableAttributes
    stripeColor = builder.style.ruleColor
    bodyRowIndex = 0
  separatorAttributes.foregroundColor = builder.style.ruleColor
  stripeColor.a = MarkdownTableStripeAlpha

  for rowIndex, row in rows:
    if rowIndex > 0:
      builder.add("\n", tableAttributes)
    # Shade every other body row so wrapped multi-line rows stay distinct.
    let rowBackground =
      if not row.header and bodyRowIndex mod 2 == 1:
        stripeColor
      else:
        Color()
    if not row.header:
      inc bodyRowIndex
    let rowSeparatorAttributes = separatorAttributes.withRowBackground(rowBackground)
    var
      wrappedCells = newSeq[seq[MarkdownTableLine]](columnCount)
      rowHeight = 1
    for index in 0 ..< columnCount:
      if index < row.cells.len:
        wrappedCells[index] = row.cells[index].wrapTableCell(widths[index])
        rowHeight = max(rowHeight, wrappedCells[index].len)
      else:
        wrappedCells[index] = @[MarkdownTableLine()]

    for lineIndex in 0 ..< rowHeight:
      if lineIndex > 0:
        builder.add("\n", tableAttributes)
      for columnIndex in 0 ..< columnCount:
        if columnIndex > 0:
          builder.add(" │ ", rowSeparatorAttributes)
        let
          cellExists = columnIndex < row.cells.len
          lineExists = lineIndex < wrappedCells[columnIndex].len
          alignment =
            if cellExists:
              row.cells[columnIndex].alignment
            else:
              mtaLeft
          paddingAttributes =
            if cellExists:
              row.cells[columnIndex].paddingAttributes
            else:
              tableAttributes
        if lineExists and cellExists:
          builder.addTableCellLine(
            row.cells[columnIndex],
            wrappedCells[columnIndex][lineIndex],
            widths[columnIndex],
            alignment,
            paddingAttributes,
            rowBackground,
          )
        else:
          builder.add(
            " ".repeat(widths[columnIndex]),
            paddingAttributes.withRowBackground(rowBackground),
          )

    if row.header:
      builder.add("\n", tableAttributes)
      for columnIndex, width in widths:
        if columnIndex > 0:
          builder.add("─┼─", separatorAttributes)
        builder.add("─".repeat(width), separatorAttributes)
  let overflowing = tableColumnWidth > builder.tableColumnLimit
  let tableRange = initTextRange(tableStart, builder.runeLength - tableStart)
  var presentation =
    MarkdownTablePresentation(range: tableRange, overflowing: overflowing)
  if overflowing:
    var tableRuns: TextRunBuilder
    for index in tableStartRun ..< builder.runs.len:
      let
        run = builder.runs[index]
        start = max(int(run.range.location), tableStart)
        stop = min(run.range.maxIndex, builder.runeLength)
      if stop > start:
        tableRuns.add(initTextRange(start - tableStart, stop - start), run.attributes)
    presentation.storage = newTextStorage(builder.text[tableStartByte .. ^1], tableRuns)
    presentation.sourceSlices.add MarkdownCodeSlice(
      sourceRange: initTextRange(0, int(tableRange.length)), documentStart: tableStart
    )
  builder.tables.add move presentation
  builder.hasTables = true

proc addContainerBlock(
    builder: var MarkdownBuilder,
    rendered: sink MarkdownBuilder,
    attributes: TextAttributes,
    wroteBlock: var bool,
) =
  ## Add one rendered block of a container, separated from the one before.
  if rendered.text.len > 0:
    let previousBlockEndsWithImage =
      builder.images.len > 0 and builder.text.endsWith("\n") and
      builder.images[^1].range.maxIndex == builder.runeLength - 1
    if wroteBlock and not previousBlockEndsWithImage:
      builder.addBlockBreak(attributes)
    builder.add(rendered)
    wroteBlock = true

proc renderContainerChild(
    builder: var MarkdownBuilder,
    child: markdownParser.Token,
    attributes: TextAttributes,
    wroteBlock: var bool,
    headingIdentifier = "",
) =
  var rendered = builder.childBuilder()
  rendered.headingIdentifier = headingIdentifier
  rendered.sectionIdentifier = builder.sectionIdentifier
  rendered.renderBlock(child, attributes)
  builder.addContainerBlock(rendered, attributes, wroteBlock)

proc renderContainer(
    builder: var MarkdownBuilder,
    token: markdownParser.Token,
    attributes: TextAttributes,
) =
  var wroteBlock = false
  for child in token.children:
    builder.renderContainerChild(child, attributes, wroteBlock)

func quoteAttributes(style: MarkdownStyle, attributes: TextAttributes): TextAttributes =
  ## Quotes indent every wrapped line; the view draws the bar in that margin.
  result = attributes
  result.foregroundColor = style.quoteColor
  result.paragraphStyle.firstLineHeadIndent += MarkdownQuoteIndent
  result.paragraphStyle.headIndent += MarkdownQuoteIndent

proc addQuote(
    builder: var MarkdownBuilder,
    quoted: sink MarkdownBuilder,
    quoteAttributes: TextAttributes,
) =
  if quoted.runeLength == 0:
    return
  let start = builder.runeLength
  builder.add(move quoted)
  builder.quotes.add MarkdownQuotePresentation(
    range: initTextRange(start, builder.runeLength - start),
    contentIndent: quoteAttributes.paragraphStyle.headIndent,
  )

proc renderBlockquote(
    builder: var MarkdownBuilder,
    quote: markdownParser.Token,
    attributes: TextAttributes,
) =
  let quoteAttributes = builder.style.quoteAttributes(attributes)
  var quoted = builder.childBuilder()
  quoted.sectionIdentifier = builder.sectionIdentifier
  quoted.renderContainer(quote, quoteAttributes)
  builder.addQuote(quoted, quoteAttributes)

proc addHighlightedCode(
    builder: var MarkdownBuilder,
    source, language: string,
    attributes: TextAttributes,
    codeIndex: int,
) =
  if source.len == 0 or language.len == 0 or
      (builder.syntaxHighlighter.isNil and builder.cachedCodeSpans.isNil):
    builder.add(source, attributes)
    return

  var spans: seq[SyntaxTokenSpan]
  try:
    if not builder.cachedCodeSpans.isNil:
      spans = builder.cachedCodeSpans(codeIndex)
    else:
      spans = builder.syntaxHighlighter(source, language)
  except CatchableError:
    builder.add(source, attributes)
    return

  var
    runeCursor: TextByteCursor
    byteCursor: TextByteCursor
    position = 0
    positionByte = 0
  let runeCount = source.runeIndexAtByte(runeCursor, source.len)
  for span in spans:
    let
      start = max(position, min(int(span.range.location), runeCount))
      stop = max(start, min(span.range.maxIndex, runeCount))
    if stop > start:
      let
        startByte = source.byteOffsetAtRune(byteCursor, start)
        stopByte = source.byteOffsetAtRune(byteCursor, stop)
      if start > position:
        builder.add(source[positionByte ..< startByte], attributes)
      var tokenAttributes = attributes
      tokenAttributes.foregroundColor = builder.style.syntaxTokenColors[span.tokenClass]
      if span.changeKind != sckUnchanged:
        let changeColor =
          if span.changeKind == sckAdded:
            color(0.20, 0.65, 0.35, 1.0)
          else:
            color(0.85, 0.25, 0.30, 1.0)
        tokenAttributes.lineBackgroundColor = changeColor
        tokenAttributes.lineBackgroundColor.a = 0.13
        if span.changeMarker:
          tokenAttributes.foregroundColor = changeColor
      builder.add(source[startByte ..< stopByte], tokenAttributes)
      position = stop
      positionByte = stopByte
  if position < runeCount:
    builder.add(source[positionByte ..< source.len], attributes)

proc renderCodeBlock(
    builder: var MarkdownBuilder,
    source, info: string,
    codeIndex: int,
    attributes: TextAttributes,
) =
  ## A code block's `[info]` label and highlighted source, kept as an
  ## embedded presentation the view can scroll sideways.
  var renderedCode = builder.childBuilder()
  var codeAttributes = renderedCode.style.codeAttributes(attributes)
  codeAttributes.backgroundColor = renderedCode.style.codeBlockStyle.backgroundColor
  codeAttributes.paragraphStyle.lineBreakMode = tlbmClipping
  if info.len > 0:
    var infoAttributes = renderedCode.style.mutedCodeAttributes(attributes)
    infoAttributes.backgroundColor = renderedCode.style.codeBlockStyle.backgroundColor
    infoAttributes.paragraphStyle.lineBreakMode = tlbmClipping
    renderedCode.add("[" & info & "]\n", infoAttributes)
  let codeStart = renderedCode.runeLength
  renderedCode.addHighlightedCode(source, info, codeAttributes, codeIndex)
  if renderedCode.runeLength > 0:
    var presentation = MarkdownCodeBlockPresentation(
      range: initTextRange(0, renderedCode.runeLength),
      storage: newTextStorage(renderedCode.text, renderedCode.runs),
      sourceSlices: @[
        MarkdownCodeSlice(
          sourceRange: initTextRange(0, renderedCode.runeLength), documentStart: 0
        )
      ],
      codeStart: codeStart,
      codeIndex: codeIndex,
      codeAttributes: codeAttributes,
    )
    let codeLength = renderedCode.runeLength - codeStart
    if codeLength > 0:
      presentation.slices.add MarkdownCodeSlice(
        sourceRange: initTextRange(0, codeLength), documentStart: codeStart
      )
    renderedCode.codeBlocks.add move presentation
    builder.add(move renderedCode)

func headingAttributes(
    style: MarkdownStyle, attributes: TextAttributes, level: range[1 .. 6]
): TextAttributes =
  result = attributes
  result.foregroundColor = style.headingColor
  result.fontName = style.strongFontName
  result.fontFace = style.strongFontFace
  result.fontSize = max(style.headingFontSizes[level - 1], 1.0'f32)

proc addHeadingPresentation(
    builder: var MarkdownBuilder, level: range[1 .. 6], headingStart, titleStart: int
) =
  ## Record the heading rendered since `headingStart` for navigation and, when
  ## it has an identifier, for folding.
  if builder.runeLength <= headingStart:
    return
  let range = initTextRange(headingStart, builder.runeLength - headingStart)
  builder.navigationItems.add MarkdownNavigationItem(
    range: range,
    headingIdentifier: builder.headingIdentifier,
    sectionIdentifier: builder.sectionIdentifier,
  )
  if builder.headingIdentifier.len > 0:
    builder.headings.add MarkdownHeadingPresentation(
      identifier: builder.headingIdentifier,
      title: builder.text[titleStart ..< builder.text.len],
      level: level,
      range: range,
    )

proc addThematicBreak(builder: var MarkdownBuilder, attributes: TextAttributes) =
  var ruleAttributes = attributes
  ruleAttributes.foregroundColor = builder.style.ruleColor
  builder.add(builder.style.thematicBreak, ruleAttributes)

proc renderBlock(
    builder: var MarkdownBuilder,
    token: markdownParser.Token,
    attributes: TextAttributes,
) =
  if token.isNil:
    return
  if token of markdownParser.Paragraph:
    if not builder.renderRawSvg(token.doc, attributes):
      builder.renderParagraph(token, attributes)
  elif token of markdownParser.Heading:
    let
      level = min(max(markdownParser.Heading(token).level, 1), 6)
      headingStart = builder.runeLength
      titleStart = builder.text.len
    builder.renderInlineChildren(
      token, builder.style.headingAttributes(attributes, level)
    )
    builder.addHeadingPresentation(level, headingStart, titleStart)
  elif token of markdownParser.CodeBlock:
    let code = markdownParser.CodeBlock(token)
    when MarkdownMermaidEnabled:
      if token of MarkdownMermaidBlock and
          builder.renderSvgBlock(
            MarkdownMermaidBlock(token).svg,
            "markdown-mermaid:" & $hash(code.doc),
            "Mermaid diagram",
            attributes,
          ):
        return
    if code.info.cmpIgnoreCase("svg") == 0 and
        builder.renderSvgBlock(
          code.doc, "markdown-svg:" & $hash(code.doc), "SVG image", attributes
        ):
      return
    builder.renderCodeBlock(
      code.doc.strip(chars = {'\n'}),
      code.info,
      if builder.codeIndex.isNil:
        -1
      else:
        builder.codeIndex(code),
      attributes,
    )
  elif token of markdownParser.ThematicBreak:
    builder.addThematicBreak(attributes)
  elif token of markdownParser.Blockquote:
    builder.renderBlockquote(token, attributes)
  elif token of markdownParser.Ul or token of markdownParser.Ol:
    builder.renderList(token, 0, attributes)
  elif token of markdownParser.HtmlTable:
    builder.renderTable(token, attributes)
  elif token of markdownParser.HtmlBlock:
    let html = token.doc.strip(chars = {'\n'})
    if not builder.renderHtmlImages(html, attributes):
      builder.add(html, builder.style.mutedCodeAttributes(attributes))
  elif $token == "":
    # Reference-definition nodes intentionally have no rendered representation.
    discard
  elif not token.children.head.isNil:
    builder.renderContainer(token, attributes)
  else:
    builder.add(token.doc, attributes)

type
  DocFragment = object ## One chunk's part of a node.
    chunk: int ## The chunk's index in the tree.
    node: int

  DocBlock = object
    ## A block to render: an element whose fragments join the parts that
    ## continue in later chunks, or a run of loose inline siblings in one chunk.
    first: DocFragment
    rest: seq[DocFragment]
    inlineStop: int ## For an inline run, the index after its last sibling.

iterator fragments(item: DocBlock): DocFragment =
  yield item.first
  for fragment in item.rest:
    yield fragment

proc addDocChild(
    blocks: var seq[DocBlock], chunk: DocChunk, fragment: DocFragment, continues: bool
) =
  ## Add a child to the blocks of its parent: joined to the block before when
  ## it continues that element or extends a run of inlines.
  let node = chunk[fragment.node]
  if blocks.len > 0:
    let last = addr blocks[^1]
    if continues and dfContinued in node.flags and last.inlineStop == 0:
      last.rest.add fragment
      return
    if node.kind in InlineKinds and last.inlineStop == fragment.node and
        last.rest.len == 0 and last.first.chunk == fragment.chunk:
      last.inlineStop = chunk.subtreeEnd(fragment.node)
      return
  blocks.add DocBlock(
    first: fragment,
    inlineStop:
      if node.kind in InlineKinds:
        chunk.subtreeEnd(fragment.node)
      else:
        0,
  )

proc docRootBlocks(tree: DocTree): seq[DocBlock] =
  for chunkIndex in 0 ..< tree.len:
    var first = true
    for root in tree[chunkIndex].roots:
      result.addDocChild(
        tree[chunkIndex], DocFragment(chunk: chunkIndex, node: root), first
      )
      first = false

proc docChildBlocks(tree: DocTree, item: DocBlock): seq[DocBlock] =
  ## The blocks inside an element, across every chunk it spans.
  var laterFragment = false
  for fragment in item.fragments:
    var first = true
    for child in tree[fragment.chunk].children(fragment.node):
      result.addDocChild(
        tree[fragment.chunk],
        DocFragment(chunk: fragment.chunk, node: child),
        laterFragment and first,
      )
      first = false
    laterFragment = true

proc kind(tree: DocTree, item: DocBlock): DocKind =
  if item.inlineStop > 0:
    dkParagraph
  else:
    tree[item.first.chunk][item.first.node].kind

proc docText(chunk: DocChunk, index: int): string =
  ## The text inside a node, with line breaks as newlines.
  for descendant in index ..< chunk.subtreeEnd(index):
    case chunk[descendant].kind
    of dkText:
      result.add chunk.text(chunk[descendant])
    of dkSoftBreak, dkHardBreak:
      result.add '\n'
    else:
      discard

proc docImageSize(chunk: DocChunk, index: int): Size =
  ## The size an image's `width` and `height` attributes ask for.
  proc dimension(value: string): float32 =
    try:
      float32(parseFloat(value.strip().strip(leading = false, chars = {'p', 'x'})))
    except ValueError:
      0.0'f32

  initSize(
    chunk.attr(index, dakWidth).dimension(), chunk.attr(index, dakHeight).dimension()
  )

proc renderDocInline(
  builder: var MarkdownBuilder, chunk: DocChunk, index: int, attributes: TextAttributes
)

proc renderDocInlines(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    start, stop: int,
    attributes: TextAttributes,
) =
  ## Render the sibling nodes from `start` up to `stop`.
  var index = start
  while index < stop:
    builder.renderDocInline(chunk, index, attributes)
    index = chunk.subtreeEnd(index)

proc renderDocInlineChildren(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    index: int,
    attributes: TextAttributes,
) =
  builder.renderDocInlines(chunk, index + 1, chunk.subtreeEnd(index), attributes)

proc renderDocInline(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    index: int,
    attributes: TextAttributes,
) =
  let node = chunk[index]
  case node.kind
  of dkText:
    builder.add(chunk.text(node), attributes)
  of dkSoftBreak:
    builder.add(" ", attributes)
  of dkHardBreak:
    builder.add("\n", attributes)
  of dkCode, dkKeyboard:
    builder.add(chunk.docText(index), builder.style.codeAttributes(attributes))
  of dkStrike:
    var strikeAttributes = attributes
    strikeAttributes.strikethroughStyle = tldsSingle
    builder.renderDocInlineChildren(chunk, index, strikeAttributes)
  of dkInsert:
    var insertAttributes = attributes
    insertAttributes.underlineStyle = tldsSingle
    builder.renderDocInlineChildren(chunk, index, insertAttributes)
  of dkEmphasis, dkStrong:
    builder.renderDocInlineChildren(
      chunk,
      index,
      builder.style.emphasisAttributes(attributes, strong = node.kind == dkStrong),
    )
  of dkLink:
    builder.renderDocInlineChildren(
      chunk, index, builder.style.linkAttributes(attributes, chunk.attr(index, dakHref))
    )
  of dkImage:
    builder.renderImage(
      chunk.attr(index, dakSrc),
      chunk.attr(index, dakAlt),
      chunk.attr(index, dakTitle),
      attributes,
      chunk.docImageSize(index),
    )
  of dkHtml:
    let html = chunk.docText(index)
    if not builder.renderHtmlImages(html, attributes):
      builder.add(html, builder.style.mutedCodeAttributes(attributes))
  of dkThematicBreak:
    builder.addThematicBreak(attributes)
  else:
    if node.span > 1:
      builder.renderDocInlineChildren(chunk, index, attributes)
    else:
      builder.add(chunk.text(node), attributes)

proc renderDocParagraph(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    start, stop: int,
    attributes: TextAttributes,
) =
  ## Render the inline siblings from `start` up to `stop` as a paragraph. One
  ## that is entirely an SVG element is drawn as an image.
  if start < stop and chunk[start].kind == dkHtml:
    var markup = ""
    for index in start ..< stop:
      case chunk[index].kind
      of dkText:
        markup.add chunk.text(chunk[index])
      of dkSoftBreak, dkHardBreak:
        markup.add '\n'
      else:
        discard
    if markup.startsWith("<svg") and builder.renderRawSvg(markup, attributes):
      return
  let paragraphStart = builder.runeLength
  builder.renderDocInlines(
    chunk, start, stop, builder.style.paragraphAttributes(attributes)
  )
  builder.addParagraphNavigation(paragraphStart)

proc renderDocBlock(
  builder: var MarkdownBuilder,
  tree: DocTree,
  item: DocBlock,
  attributes: TextAttributes,
)

proc renderDocContainer(
    builder: var MarkdownBuilder,
    tree: DocTree,
    item: DocBlock,
    attributes: TextAttributes,
) =
  var wroteBlock = false
  for child in tree.docChildBlocks(item):
    var rendered = builder.childBuilder()
    rendered.sectionIdentifier = builder.sectionIdentifier
    rendered.renderDocBlock(tree, child, attributes)
    builder.addContainerBlock(rendered, attributes, wroteBlock)

proc renderDocList(
  builder: var MarkdownBuilder,
  tree: DocTree,
  list: DocBlock,
  depth: int,
  attributes: TextAttributes,
)

proc renderDocListItem(
    builder: var MarkdownBuilder,
    tree: DocTree,
    item: DocBlock,
    marker: string,
    depth: int,
    attributes: TextAttributes,
) =
  const TaskSymbols: array[DocTaskState, string] = ["", "☐", "☑", "☒"]
  let
    task = tree[item.first.chunk][item.first.node].taskState
    (continuation, itemAttributes) =
      builder.addListItemMarker(marker, TaskSymbols[task], depth, attributes)
  var first = true
  for child in tree.docChildBlocks(item):
    let kind = tree.kind(child)
    if kind == dkList:
      builder.addListItemSeparator(attributes)
      builder.renderDocList(tree, child, depth + 1, attributes)
    else:
      if kind == dkCodeBlock or builder.endsWithCodeBlock():
        builder.addBlockBreak(attributes)
        builder.add(continuation, itemAttributes)
      elif not first:
        builder.add("\n", attributes)
        builder.add(continuation, itemAttributes)
      builder.renderDocBlock(tree, child, itemAttributes)
    first = false

proc renderDocList(
    builder: var MarkdownBuilder,
    tree: DocTree,
    list: DocBlock,
    depth: int,
    attributes: TextAttributes,
) =
  let
    chunk = tree[list.first.chunk]
    ordered = dfOrdered in chunk[list.first.node].flags
  var
    number =
      if ordered:
        chunk.listStart(list.first.node)
      else:
        1
    first = true
  for child in tree.docChildBlocks(list):
    if tree.kind(child) != dkListItem:
      continue
    if not first:
      builder.addListItemSeparator(attributes)
    let marker =
      if ordered:
        $number & "."
      else:
        "•"
    builder.renderDocListItem(tree, child, marker, depth, attributes)
    inc number
    first = false

func docTableAlignment(node: DocNode): MarkdownTableAlignment =
  case node.alignment
  of daCenter: mtaCenter
  of daRight: mtaRight
  else: mtaLeft

proc addDocTableRow(
    builder: var MarkdownBuilder,
    rows: var seq[MarkdownTableRow],
    chunk: DocChunk,
    row: int,
    inHead: bool,
    tableAttributes: TextAttributes,
) =
  ## Render a row; outside a table head, a row of header cells is a header.
  var header = inHead
  if not header:
    header = true
    for cell in chunk.children(row):
      if dfHeaderCell notin chunk[cell].flags:
        header = false
  let rowAttributes = builder.tableRowAttributes(tableAttributes, header)
  var renderedRow = MarkdownTableRow(header: header)
  for cell in chunk.children(row):
    var renderedCell = builder.childBuilder()
    renderedCell.renderDocInlineChildren(chunk, cell, rowAttributes)
    builder.addTableCell(
      renderedRow, renderedCell, chunk[cell].docTableAlignment(), rowAttributes
    )
  rows.add move renderedRow

proc renderDocTable(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    table: int,
    attributes: TextAttributes,
) =
  let tableAttributes = builder.tableTextAttributes(attributes)
  var rows: seq[MarkdownTableRow]
  for section in chunk.children(table):
    case chunk[section].kind
    of dkTableHead, dkTableBody:
      for row in chunk.children(section):
        if chunk[row].kind == dkRow:
          builder.addDocTableRow(
            rows, chunk, row, chunk[section].kind == dkTableHead, tableAttributes
          )
    of dkRow:
      builder.addDocTableRow(rows, chunk, section, false, tableAttributes)
    else:
      discard
  builder.layoutTable(rows, tableAttributes)

proc renderDocCodeBlock(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    index: int,
    attributes: TextAttributes,
) =
  let
    source = chunk.docText(index)
    language = chunk.attr(index, dakLanguage)
    position = DocPos(chunk: chunk.id, node: uint32(index))
  when MarkdownMermaidEnabled:
    if not builder.docMermaidSvg.isNil:
      let svg = builder.docMermaidSvg(position)
      if svg.len > 0 and
          builder.renderSvgBlock(
            svg, "markdown-mermaid:" & $hash(source), "Mermaid diagram", attributes
          ):
        return
  if language.cmpIgnoreCase("svg") == 0 and
      builder.renderSvgBlock(
        source, "markdown-svg:" & $hash(source), "SVG image", attributes
      ):
    return
  builder.renderCodeBlock(
    source.strip(chars = {'\n'}),
    language,
    if builder.docCodeIndex.isNil:
      -1
    else:
      builder.docCodeIndex(position),
    attributes,
  )

proc renderDocBlock(
    builder: var MarkdownBuilder,
    tree: DocTree,
    item: DocBlock,
    attributes: TextAttributes,
) =
  let
    chunk = tree[item.first.chunk]
    index = item.first.node
  if item.inlineStop > 0:
    builder.renderDocParagraph(chunk, index, item.inlineStop, attributes)
    return
  let node = chunk[index]
  case node.kind
  of dkParagraph:
    builder.renderDocParagraph(chunk, index + 1, chunk.subtreeEnd(index), attributes)
  of dkHeading:
    let
      level = range[1 .. 6](clamp(int(node.extra), 1, 6))
      headingStart = builder.runeLength
      titleStart = builder.text.len
    builder.renderDocInlineChildren(
      chunk, index, builder.style.headingAttributes(attributes, level)
    )
    builder.addHeadingPresentation(level, headingStart, titleStart)
  of dkCodeBlock:
    builder.renderDocCodeBlock(chunk, index, attributes)
  of dkThematicBreak:
    builder.addThematicBreak(attributes)
  of dkBlockquote:
    let quoteAttributes = builder.style.quoteAttributes(attributes)
    var quoted = builder.childBuilder()
    quoted.sectionIdentifier = builder.sectionIdentifier
    quoted.renderDocContainer(tree, item, quoteAttributes)
    builder.addQuote(quoted, quoteAttributes)
  of dkList:
    builder.renderDocList(tree, item, 0, attributes)
  of dkTable:
    builder.renderDocTable(chunk, index, attributes)
  of dkHtmlBlock:
    let html = chunk.docText(index).strip(chars = {'\n'})
    if not builder.renderHtmlImages(html, attributes):
      builder.add(html, builder.style.mutedCodeAttributes(attributes))
  of dkFrontMatter:
    discard
  else:
    builder.renderDocContainer(tree, item, attributes)

proc renderDocRootBlock(
    builder: var MarkdownBuilder,
    tree: DocTree,
    item: DocBlock,
    attributes: TextAttributes,
    wroteBlock: var bool,
    headingIdentifier = "",
) =
  ## Render a top-level block as one block of the document.
  var rendered = builder.childBuilder()
  rendered.headingIdentifier = headingIdentifier
  rendered.sectionIdentifier = builder.sectionIdentifier
  rendered.renderDocBlock(tree, item, attributes)
  builder.addContainerBlock(rendered, attributes, wroteBlock)

proc sharedEmbeddedStorage(
    parent: TextSnapshot, storage: TextStorage, slices: openArray[MarkdownCodeSlice]
): TextStorage =
  ## Adopt only a complete, byte-identical map; preserve the old storage on failure.
  result = storage
  if storage.isNil or slices.len == 0:
    return
  let local = storage.textSnapshot()
  if local.byteLength <= estimatedTextSegmentMetadataBytes(slices.len) + 128:
    return
  template parentBytes(): untyped =
    parent.bytes

  template localBytes(): untyped =
    local.bytes

  var
    localRune = 0
    ranges = newSeqOfCap[TextRange](slices.len)
  for slice in slices:
    let count = int(slice.sourceRange.length)
    if int(slice.sourceRange.location) != localRune or count <= 0 or
        localRune > local.runeLength or count > local.runeLength - localRune or
        slice.documentStart < 0 or slice.documentStart > parent.runeLength or
        count > parent.runeLength - slice.documentStart:
      return
    let
      parentStart = parent.byteOffset(slice.documentStart)
      parentEnd = parent.byteOffset(slice.documentStart + count)
      localStart = local.byteOffset(localRune)
      localEnd = local.byteOffset(localRune + count)
    if parentEnd - parentStart != localEnd - localStart:
      return
    for index in 0 ..< parentEnd - parentStart:
      if parentBytes[parentStart + index] != localBytes[localStart + index]:
        return
    ranges.add initTextRange(slice.documentStart, count)
    localRune += count
  if localRune != local.runeLength:
    return
  try:
    result = newTextSegmentStorage(parent, ranges, storage)
  except ValueError:
    discard

proc toMarkdownDocument(builder: sink MarkdownBuilder): MarkdownDocument =
  result = MarkdownDocument(
    storage: newTextStorage(builder.text, builder.runs),
    codeBlocks: builder.codeBlocks,
    images: builder.images,
    imageUrls: builder.imageUrls,
    tables: builder.tables,
    headings: builder.headings,
    navigationItems: builder.navigationItems,
    quotes: builder.quotes,
    hasTables: builder.hasTables,
  )
  let parent = result.storage.textSnapshot()
  for codeBlock in result.codeBlocks.mitems:
    codeBlock.storage =
      sharedEmbeddedStorage(parent, codeBlock.storage, codeBlock.sourceSlices)
    codeBlock.sourceSlices.setLen(0)
  for table in result.tables.mitems:
    if not table.storage.isNil:
      table.storage = sharedEmbeddedStorage(parent, table.storage, table.sourceSlices)
    table.sourceSlices.setLen(0)

proc parseMarkdownRoot(
    source: string, config: MarkdownParserConfig
): markdownParser.Document =
  markdownparsing.parseMarkdownRoot(source, config.resolvedConfig())

proc markdownDocument(
    root: markdownParser.Token,
    style = initMarkdownStyle(),
    syntaxHighlighter: SyntaxHighlighter = matterSyntaxHighlighter,
): MarkdownDocument =
  var builder = MarkdownBuilder(
    style: style,
    syntaxHighlighter: syntaxHighlighter,
    tableColumnLimit: MarkdownTableDefaultColumnLimit,
  )
  let attributes = style.bodyAttributes()
  builder.renderContainer(root, attributes)
  builder.toMarkdownDocument()

proc markdownDocument(
    tree: DocTree,
    style = initMarkdownStyle(),
    syntaxHighlighter: SyntaxHighlighter = matterSyntaxHighlighter,
): MarkdownDocument =
  var builder = MarkdownBuilder(
    style: style,
    syntaxHighlighter: syntaxHighlighter,
    tableColumnLimit: MarkdownTableDefaultColumnLimit,
  )
  let attributes = style.bodyAttributes()
  var wroteBlock = false
  for item in tree.docRootBlocks():
    builder.renderDocRootBlock(tree, item, attributes, wroteBlock)
  builder.toMarkdownDocument()

proc markdownDocument(
    source: string,
    style = initMarkdownStyle(),
    config: MarkdownParserConfig = nil,
    syntaxHighlighter: SyntaxHighlighter = matterSyntaxHighlighter,
): MarkdownDocument =
  source.parseMarkdownRoot(config).markdownDocument(style, syntaxHighlighter)

func defaultMarkdownSyntaxHighlighter*(): SyntaxHighlighter =
  ## Return the highlighter that enables the built-in Markdown worker path.
  matterSyntaxHighlighter

proc markdownTextStorage*(
    source: string,
    style = initMarkdownStyle(),
    config: MarkdownParserConfig = nil,
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
): TextStorage =
  ## Parses `source` and returns native attributed text without creating a view.
  ## A nil configuration selects GFM so tables and strikethrough work by default.
  source.markdownDocument(style, config, syntaxHighlighter = syntaxHighlighter).storage

proc markdownTextStorage*(
    tree: DocTree,
    style = initMarkdownStyle(),
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
): TextStorage =
  ## Returns native attributed text for a parsed Markdown or HTML document
  ## without creating a view.
  tree.markdownDocument(style, syntaxHighlighter).storage

proc codeBlockRect(
    textView: MarkdownTextView, contentRect: Rect, style: MarkdownBlockStyle
): Rect =
  result = contentRect
  if not contentRect.isEmpty:
    let
      padding = style.padding
      outlineInset = max(style.outlineWidth, 0.0'f32) / 2.0'f32
    result =
      result.inset(insets(-padding.top, -padding.left, -padding.bottom, -padding.right))
    result = rect(
      result.origin,
      initSize(
        min(
          result.size.width,
          max(textView.bounds().maxX - outlineInset - result.origin.x, 0.0'f32),
        ),
        result.size.height,
      ),
    )

proc imageRect(
    textView: MarkdownTextView, presentation: MarkdownImagePresentation
): Rect =
  var anchor: Rect
  for selectionRect in textView.selectionRects(presentation.range):
    if anchor.isEmpty:
      anchor = selectionRect
    else:
      anchor = anchor.union(selectionRect)
  if anchor.isEmpty:
    return
  let
    rightInset = textView.textContainer().insets.right
    availableSize = initSize(
      max(textView.bounds.maxX - rightInset - anchor.origin.x, 0.0'f32),
      anchor.size.height,
    )
  let drawSize =
    if not presentation.svgView.isNil:
      fittedSvgPreviewSize(presentation.displaySize, availableSize)
    else:
      presentation.displaySize.scaledDown(availableSize)
  if drawSize.width <= 0.0'f32 or drawSize.height <= 0.0'f32:
    return
  rect(anchor.origin.x, anchor.origin.y, drawSize.width, drawSize.height)

func verticallyBuffered(source: Rect, screens = 1.0'f32): Rect =
  let padding = source.size.height * max(screens, 0.0'f32)
  rect(
    source.origin.x,
    source.origin.y - padding,
    source.size.width,
    source.size.height + padding * 2.0'f32,
  )

func textRangesIntersect(left, right: TextRange): bool =
  let
    leftStart = int(left.location)
    rightStart = int(right.location)
  if left.length == 0:
    return leftStart >= rightStart and leftStart <= right.maxIndex
  if right.length == 0:
    return rightStart >= leftStart and rightStart <= left.maxIndex
  leftStart < right.maxIndex and rightStart < left.maxIndex

func textRangeIntersectsRect(
    range: TextRange, snapshot: TextLayoutSnapshot, bounds: Rect
): bool =
  for fragment in snapshot.lineFragments:
    if fragment.textRange.textRangesIntersect(range) and
        not fragment.fragmentRect.intersection(bounds).isEmpty:
      return true

proc resolveMarkdownRangeLayout(
    presentation: var MarkdownRangeLayout,
    range: TextRange,
    snapshot: TextLayoutSnapshot,
) =
  let layoutHash = int(snapshot.layoutHash)
  if presentation.resolved and presentation.layoutHash == layoutHash:
    return

  presentation = MarkdownRangeLayout(layoutHash: layoutHash, resolved: true)
  for fragment in snapshot.lineFragments:
    if fragment.textRange.textRangesIntersect(range):
      let fragmentRect =
        if fragment.usedRect.isEmpty: fragment.fragmentRect else: fragment.usedRect
      if presentation.rect.isEmpty:
        presentation.rect = fragmentRect
        presentation.firstLineRect = fragmentRect
      else:
        presentation.rect = presentation.rect.union(fragmentRect)

proc quoteBarRect(
    presentation: var MarkdownQuotePresentation, snapshot: TextLayoutSnapshot
): Rect =
  ## Bars span the quote's full lines in the margin its indent reserves.
  let layoutHash = int(snapshot.layoutHash)
  if not presentation.rangeLayout.resolved or
      presentation.rangeLayout.layoutHash != layoutHash:
    var lines: Rect
    for fragment in snapshot.lineFragments:
      if fragment.textRange.textRangesIntersect(presentation.range):
        lines =
          if lines.isEmpty:
            fragment.fragmentRect
          else:
            lines.union(fragment.fragmentRect)
    presentation.rangeLayout =
      MarkdownRangeLayout(layoutHash: layoutHash, resolved: true, rect: lines)
  let lines = presentation.rangeLayout.rect
  if not lines.isEmpty:
    result = rect(
      lines.minX + presentation.contentIndent - MarkdownQuoteIndent,
      lines.minY,
      MarkdownQuoteBarWidth,
      lines.size.height,
    )

proc configureMarkdownEmbeddedTextView(
    storage: TextStorage, backgroundColor: Color, accessibilityLabel: string
): tuple[scrollView: ScrollView, textView: TextView] =
  result.textView = newTextView()
  result.scrollView = newScrollView(documentView = result.textView)
  result.textView.propagatesIntrinsicContentSizeChanges = false
  result.textView.richText = true
  result.textView.editable = false
  result.textView.selectable = true
  result.textView.backgroundColor = backgroundColor
  result.textView.textContainer = initTextContainer(
    wraps = false, widthTracksTextView = true, heightTracksTextView = true
  )
  result.textView.textStorage = storage
  result.textView.accessibilityLabel = accessibilityLabel
  result.scrollView.hasHorizontalScroller = true
  result.scrollView.hasVerticalScroller = false
  result.scrollView.autohidePolicy = sapWhenNeeded
  result.scrollView.borderType = svbNoBorder
  result.scrollView.drawsBackground = false
  result.scrollView.clipView().backgroundColor = backgroundColor
  result.scrollView.clipView().drawsBackground = true

proc cachedMarkdownContentSize(
    textView: TextView, initialSize: Size, cachedSize: var Size, cacheValid: var bool
): Size =
  if not cacheValid:
    textView.setFrameFromLayout(rect(initPoint(0.0'f32, 0.0'f32), initialSize))
    let snapshot = textView.layoutManager().layoutSnapshot()
    cachedSize = initSize(
      max(snapshot.contentSize.width, snapshot.usedRect.maxX),
      max(snapshot.contentSize.height, snapshot.usedRect.maxY),
    )
    cacheValid = true
  cachedSize

proc ensureMarkdownCodeBlockView(
    textView: MarkdownTextView, presentation: var MarkdownCodeBlockScrollPresentation
) =
  if not presentation.scrollView.isNil:
    return
  let embedded = configureMarkdownEmbeddedTextView(
    presentation.storage, textView.codeBlockStyle.backgroundColor, "Markdown code block"
  )
  presentation.scrollView = embedded.scrollView
  presentation.textView = embedded.textView
  if presentation.hasSavedState:
    presentation.textView.selectedRanges = presentation.savedSelection
  presentation.scrollView.setHiddenFromLayout(true)
  textView.addSubview(presentation.scrollView)

proc ensureMarkdownTableView(
    textView: MarkdownTextView, presentation: var MarkdownTableScrollPresentation
) =
  if not presentation.scrollView.isNil:
    return
  let embedded = configureMarkdownEmbeddedTextView(
    presentation.storage, textView.backgroundColor(), "Markdown table"
  )
  presentation.scrollView = embedded.scrollView
  presentation.textView = embedded.textView
  if presentation.hasSavedState:
    presentation.textView.selectedRanges = presentation.savedSelection
  textView.addSubview(presentation.scrollView)

proc retryMarkdownEmbeddedEviction(textView: MarkdownTextView) =
  if textView.markdownEvictionRetryPending:
    return
  textView.markdownEvictionRetryPending = true
  scheduleMainThreadWork(
    proc(): bool =
      let
        visible = textView.visibleRect().verticallyBuffered()
        codeRight =
          textView.bounds().maxX - max(textView.codeBlockStyle.outlineWidth, 0.0'f32)
      var waiting = false
      for index in 0 ..< textView.markdownCodeBlocks.len:
        let item {.cursor.} = textView.markdownCodeBlocks[index]
        if not item.textView.isNil and (
          item.rangeLayout.rect.intersection(visible).isEmpty or
          item.rangeLayout.rect.maxX +
          max(textView.codeBlockStyle.padding.right, 0.0'f32) <= codeRight
        ) and item.textView.layoutManager().isBackgroundLayoutPending():
          waiting = true
      for index in 0 ..< textView.markdownTables.len:
        let item {.cursor.} = textView.markdownTables[index]
        if not item.textView.isNil and
            item.rangeLayout.rect.intersection(visible).isEmpty and
            item.textView.layoutManager().isBackgroundLayoutPending():
          waiting = true
      textView.setNeedsLayout()
      if waiting:
        return true
      textView.markdownEvictionRetryPending = false
      textView.hasMarkdownEmbeddedViewport = false
      false
  )

proc markdownEmbeddedViewFocused(scrollView: ScrollView): bool =
  let owner = scrollView.window()
  if owner of Window:
    let focused = Window(owner).firstResponder()
    return focused of View and scrollView.containsView(View(focused))

template evictMarkdownEmbedded(textView: MarkdownTextView, presentation: untyped) =
  if not presentation.scrollView.isNil:
    presentation.scrollView.setHiddenFromLayout(true)
    if presentation.textView.layoutManager().isBackgroundLayoutPending():
      textView.retryMarkdownEmbeddedEviction()
    elif not presentation.scrollView.markdownEmbeddedViewFocused():
      presentation.savedSelection = presentation.textView.selectedRanges()
      presentation.savedOffset = presentation.scrollView.contentOffset()
      presentation.hasSavedState = true
      presentation.scrollView.removeFromSuperview()
      presentation.scrollView = nil
      presentation.textView = nil
      presentation.contentSizeValid = false
      presentation.storage.discardTextRangeStorageMaterialization()
      let owner = textView.markdownCostOwner.target()
      if not owner.isNil:
        emit owner.markdownRetainedCostDidChange()

proc layoutMarkdownCodeBlock(
    textView: MarkdownTextView,
    presentation: var MarkdownCodeBlockScrollPresentation,
    viewportRight: float32,
    rightPadding: float32,
) =
  let codeRect = presentation.rangeLayout.rect
  if codeRect.isEmpty:
    return
  if presentation.hasFittedLayout and
      presentation.fittedLayoutHash == presentation.rangeLayout.layoutHash and
      presentation.fittedViewportRight == viewportRight and
      presentation.fittedRightPadding == rightPadding:
    textView.evictMarkdownEmbedded(presentation)
    return
  presentation.hasFittedLayout = false
  # The parent already measured these unwrapped lines. Only allocate and lay out
  # a second text view when a horizontal viewport is actually necessary.
  if presentation.scrollView.isNil and
      codeRect.maxX + max(rightPadding, 0.0'f32) <= viewportRight:
    return
  textView.ensureMarkdownCodeBlockView(presentation)
  let
    codeOrigin = codeRect.origin
    scrollView = presentation.scrollView
    codeTextView = presentation.textView
    parentCodeHeight = max(codeRect.maxY - codeOrigin.y, codeRect.size.height)
    viewportWidth = max(viewportRight - codeOrigin.x, 0.0'f32)
    initialDocumentWidth = max(codeRect.size.width, viewportWidth)
    contentSize = codeTextView.cachedMarkdownContentSize(
      initSize(initialDocumentWidth, parentCodeHeight),
      presentation.contentSize,
      presentation.contentSizeValid,
    )
  let
    codeWidth = contentSize.width
    paddedCodeWidth = codeWidth + max(rightPadding, 0.0'f32)
    codeHeight = max(parentCodeHeight, contentSize.height)
    overflowing = paddedCodeWidth > viewportWidth
    documentWidth = max(paddedCodeWidth, viewportWidth)
    scrollerHeight =
      if overflowing:
        scrollView.scrollerThickness()
      else:
        0.0'f32
  if not overflowing:
    presentation.hasFittedLayout = true
    presentation.fittedLayoutHash = presentation.rangeLayout.layoutHash
    presentation.fittedViewportRight = viewportRight
    presentation.fittedRightPadding = rightPadding
    textView.evictMarkdownEmbedded(presentation)
    return
  scrollView.setFrameFromLayout(
    rect(codeOrigin.x, codeOrigin.y, viewportWidth, codeHeight + scrollerHeight)
  )
  codeTextView.setFrameFromLayout(rect(0.0'f32, 0.0'f32, documentWidth, codeHeight))
  scrollView.tile()
  if presentation.hasSavedState:
    scrollView.contentOffset = presentation.savedOffset
    presentation.hasSavedState = false
    presentation.savedSelection.setLen(0)
  scrollView.setHiddenFromLayout(not overflowing)

proc layoutMarkdownCodeBlocks(
    textView: MarkdownTextView, snapshot: TextLayoutSnapshot, bufferedVisible: Rect
) =
  let
    style = textView.codeBlockStyle
    viewportRight = textView.bounds().maxX - max(style.outlineWidth, 0.0'f32)
  if viewportRight <= 0.0'f32:
    return
  for presentation in textView.markdownCodeBlocks.mitems:
    presentation.rangeLayout.resolveMarkdownRangeLayout(presentation.range, snapshot)
    if presentation.rangeLayout.rect.intersection(bufferedVisible).isEmpty:
      textView.evictMarkdownEmbedded(presentation)
    else:
      textView.layoutMarkdownCodeBlock(presentation, viewportRight, style.padding.right)

proc layoutMarkdownTables(
    textView: MarkdownTextView, snapshot: TextLayoutSnapshot, bufferedVisible: Rect
) =
  let tableViewportRight = textView.bounds().maxX
  if tableViewportRight <= 0.0'f32:
    return
  for presentation in textView.markdownTables.mitems:
    presentation.rangeLayout.resolveMarkdownRangeLayout(presentation.range, snapshot)
    let tableRect = presentation.rangeLayout.rect
    if tableRect.intersection(bufferedVisible).isEmpty:
      textView.evictMarkdownEmbedded(presentation)
    elif not tableRect.isEmpty:
      textView.ensureMarkdownTableView(presentation)
      let
        tableOrigin = tableRect.origin
        scrollView = presentation.scrollView
        tableTextView = presentation.textView
        parentTableHeight = max(tableRect.maxY - tableOrigin.y, tableRect.size.height)
        viewportWidth = max(tableViewportRight - tableOrigin.x, 0.0'f32)
        initialDocumentWidth = max(tableRect.size.width, viewportWidth)
        contentSize = tableTextView.cachedMarkdownContentSize(
          initSize(initialDocumentWidth, parentTableHeight),
          presentation.contentSize,
          presentation.contentSizeValid,
        )
      let
        tableWidth = contentSize.width
        tableHeight = max(parentTableHeight, contentSize.height)
        documentWidth = max(tableWidth, viewportWidth)
        scrollerHeight =
          if tableWidth > viewportWidth:
            scrollView.scrollerThickness()
          else:
            0.0'f32
      scrollView.setFrameFromLayout(
        rect(tableOrigin.x, tableOrigin.y, viewportWidth, tableHeight + scrollerHeight)
      )
      tableTextView.setFrameFromLayout(
        rect(0.0'f32, 0.0'f32, documentWidth, tableHeight)
      )
      scrollView.tile()
      if presentation.hasSavedState:
        scrollView.contentOffset = presentation.savedOffset
        presentation.hasSavedState = false
        presentation.savedSelection.setLen(0)
      scrollView.setHiddenFromLayout(false)

proc layoutMarkdownHeadings(textView: MarkdownTextView, snapshot: TextLayoutSnapshot) =
  for presentation in textView.markdownHeadings.mitems:
    presentation.rangeLayout.resolveMarkdownRangeLayout(
      presentation.heading.range, snapshot
    )
    let lineRect = presentation.rangeLayout.firstLineRect
    if lineRect.isEmpty:
      presentation.button.setHiddenFromLayout(true)
    else:
      let disclosureRect = rect(
        max(lineRect.origin.x - MarkdownHeadingDisclosureIndent, 0.0'f32),
        lineRect.origin.y +
          max((lineRect.size.height - MarkdownHeadingDisclosureSize) * 0.5'f32, 0.0'f32),
        MarkdownHeadingDisclosureSize,
        MarkdownHeadingDisclosureSize,
      )
      let buttonRect =
        if not textView.markdownView.isNil and
            textView.markdownView[].xHeadingsToggleOnClick:
          disclosureRect.union(presentation.rangeLayout.rect)
        else:
          disclosureRect
      presentation.button.disclosureFrame = rect(
        disclosureRect.origin.x - buttonRect.origin.x,
        disclosureRect.origin.y - buttonRect.origin.y,
        MarkdownHeadingDisclosureSize,
        MarkdownHeadingDisclosureSize,
      )
      presentation.button.setFrameFromLayout(buttonRect)
      presentation.button.setHiddenFromLayout(false)

proc clearMarkdownTables(textView: MarkdownTextView) =
  for presentation in textView.markdownTables:
    if not presentation.scrollView.isNil:
      presentation.scrollView.removeFromSuperview()
  textView.markdownTables.setLen(0)

proc clearMarkdownCodeBlocks(textView: MarkdownTextView) =
  for presentation in textView.markdownCodeBlocks:
    if not presentation.scrollView.isNil:
      presentation.scrollView.removeFromSuperview()
  textView.markdownCodeBlocks.setLen(0)

proc installMarkdownHeadings(
    textView: MarkdownTextView, headings: openArray[MarkdownHeadingPresentation]
) =
  textView.markdownHeadings.setLen(0)
  if textView.markdownView.isNil:
    return
  let view = textView.markdownView[]
  var active = initHashSet[string]()
  for heading in headings:
    active.incl heading.identifier
    let button =
      if heading.identifier in textView.markdownHeadingButtons:
        textView.markdownHeadingButtons[heading.identifier]
      else:
        let created = view.newMarkdownHeadingDisclosureButton(heading)
        textView.markdownHeadingButtons[heading.identifier] = created
        textView.addSubview(created)
        created
    button.headingTitle = heading.title
    button.documentGeneration = view.xMarkdownRootGeneration
    button.accessibilityIdentifier = heading.identifier
    button.toolTip =
      (if view.headingCollapsed(heading.identifier): "Expand " else: "Collapse ") &
      heading.title
    button.needsDisplay = true
    button.setHiddenFromLayout(true)
    textView.markdownHeadings.add MarkdownHeadingControlPresentation(
      heading: heading, button: button
    )
  var obsolete: seq[string]
  for identifier in textView.markdownHeadingButtons.keys:
    if identifier notin active:
      obsolete.add identifier
  for identifier in obsolete:
    textView.markdownHeadingButtons[identifier].removeFromSuperview()
    textView.markdownHeadingButtons.del identifier
  for index, presentation in textView.markdownHeadings:
    if textView.subviews().find(View(presentation.button)) != index:
      textView.insertSubview(presentation.button, index)
  textView.setNeedsLayout()

proc installMarkdownCodeBlocks(
    textView: MarkdownTextView, codeBlocks: openArray[MarkdownCodeBlockPresentation]
) =
  textView.clearMarkdownCodeBlocks()
  for codeBlock in codeBlocks:
    textView.markdownCodeBlocks.add MarkdownCodeBlockScrollPresentation(
      range: codeBlock.range, storage: codeBlock.storage
    )
  textView.hasMarkdownEmbeddedViewport = false
  textView.setNeedsLayout()

proc installMarkdownTables(
    textView: MarkdownTextView, tables: openArray[MarkdownTablePresentation]
) =
  textView.clearMarkdownTables()
  for table in tables:
    if not table.overflowing:
      continue
    textView.markdownTables.add MarkdownTableScrollPresentation(
      range: table.range, storage: table.storage
    )
  textView.hasMarkdownEmbeddedViewport = false
  textView.setNeedsLayout()

when defined(merendaTests):
  proc markdownEmbeddedStoragesForTest*(
      view: MarkdownView
  ): tuple[code, tables: seq[TextStorage]] =
    for item in view.xMarkdownCodePresentations:
      result.code.add item.storage
    let textView = MarkdownTextView(view.textView())
    for item in textView.markdownTables:
      result.tables.add item.storage

proc markdownTextLayoutDidComplete(
    textView: MarkdownTextView, snapshot: TextLayoutSnapshot
) {.slot.} =
  discard snapshot
  textView.setNeedsLayout()
  let view = textView.markdownCostOwner.target()
  if not view.isNil:
    emit view.markdownRetainedCostDidChange()

func containsRect(outer, inner: Rect): bool =
  inner.minX >= outer.minX and inner.maxX <= outer.maxX and inner.minY >= outer.minY and
    inner.maxY <= outer.maxY

func hasMarkdownSvgViews(textView: MarkdownTextView): bool =
  for presentation in textView.markdownImages:
    if not presentation.svgView.isNil:
      return true

proc layoutMarkdownSvgViews(
    textView: MarkdownTextView, snapshot: TextLayoutSnapshot, bufferedVisible: Rect
) =
  for presentation in textView.markdownImages:
    let preview = presentation.svgView
    if not preview.isNil:
      let frame =
        if presentation.range.textRangeIntersectsRect(snapshot, bufferedVisible):
          textView.imageRect(presentation)
        else:
          Rect()
      if frame.isEmpty:
        preview.removeFromSuperview()
      else:
        if preview.superviewBacklink() != textView:
          textView.addSubview(preview)
        preview.setFrameFromLayout(frame)

proc markdownViewportGeometryDidChange(textView: MarkdownTextView) {.slot.} =
  if textView.markdownCodeBlocks.len == 0 and textView.markdownTables.len == 0 and
      not textView.hasMarkdownSvgViews():
    return
  let visible = textView.visibleRect()
  if textView.markdownViewportLayoutPending or
      textView.hasMarkdownEmbeddedViewport and
      textView.markdownEmbeddedViewport.containsRect(visible):
    return
  textView.markdownViewportLayoutPending = true
  scheduleMainThreadWork(
    proc(): bool =
      textView.markdownViewportLayoutPending = false
      let currentVisible = textView.visibleRect()
      if not textView.hasMarkdownEmbeddedViewport or
          not textView.markdownEmbeddedViewport.containsRect(currentVisible):
        textView.setNeedsLayout()
      false
  )

protocol MarkdownTextViewLayout of ViewLayoutProtocol:
  method layoutSubviews(textView: MarkdownTextView) =
    if textView.markdownCodeBlocks.len == 0 and textView.markdownTables.len == 0 and
        textView.markdownHeadings.len == 0 and not textView.hasMarkdownSvgViews():
      return
    let
      snapshot = textView.layoutManager().layoutSnapshot()
      bufferedVisible = textView.visibleRect().verticallyBuffered()
    textView.markdownEmbeddedViewport = bufferedVisible
    textView.hasMarkdownEmbeddedViewport = true
    textView.layoutMarkdownHeadings(snapshot)
    textView.layoutMarkdownCodeBlocks(snapshot, bufferedVisible)
    textView.layoutMarkdownTables(snapshot, bufferedVisible)
    textView.layoutMarkdownSvgViews(snapshot, bufferedVisible)

protocol MarkdownTextViewDrawing of ViewDrawingProtocol:
  method drawUnderlay(textView: MarkdownTextView, context: DrawContext) =
    let revision = textView.renderSlotRevision(MarkdownUnderlayRenderSlot)
    if context.beginRenderSlot(MarkdownUnderlayRenderSlot, revision):
      let
        bufferedVisible = context.visibleRect().verticallyBuffered()
        snapshot = textView.layoutManager().layoutSnapshot()
        style = textView.codeBlockStyle
      textView.markdownViewportGeometryDidChange()
      if style.backgroundColor.a > 0.0'f32 or
          (style.outlineColor.a > 0.0'f32 and style.outlineWidth > 0.0'f32):
        var blockRects: seq[Rect]
        for presentation in textView.markdownCodeBlocks.mitems:
          presentation.rangeLayout.resolveMarkdownRangeLayout(
            presentation.range, snapshot
          )
          let blockRect = textView.codeBlockRect(presentation.rangeLayout.rect, style)
          if not blockRect.intersection(bufferedVisible).isEmpty:
            blockRects.add blockRect
        blockRects.sort(
          proc(left, right: Rect): int =
            cmp(left.minY, right.minY)
        )
        for blockRect in blockRects:
          discard context.addRenderRectangle(
            context.renderRectFor(blockRect),
            fill(style.backgroundColor),
            style.outlineColor,
            max(style.outlineWidth, 0.0'f32),
            max(style.cornerRadius, 0.0'f32),
          )
      if textView.quoteBarColor.a > 0.0'f32:
        for presentation in textView.markdownQuotes.mitems:
          let barRect = presentation.quoteBarRect(snapshot)
          if not barRect.isEmpty and not barRect.intersection(bufferedVisible).isEmpty:
            discard context.addRenderRectangle(
              context.renderRectFor(barRect),
              fill(textView.quoteBarColor),
              cornerRadius = MarkdownQuoteBarWidth / 2.0'f32,
            )
      for presentation in textView.markdownImages:
        if not presentation.image.isNil and
            presentation.range.textRangeIntersectsRect(snapshot, bufferedVisible):
          let imageRect = textView.imageRect(presentation)
          if not imageRect.isEmpty:
            discard context.addImage(imageRect, presentation.image)
    TextView(textView).drawTextViewUnderlayInViewport(context)

  method draw(textView: MarkdownTextView, context: DrawContext) =
    TextView(textView).drawTextViewTextInViewport(context)

  method drawOverlay(textView: MarkdownTextView, context: DrawContext) =
    TextView(textView).drawTextViewOverlay(context)

func markdownImageCacheKey(view: MarkdownView, url: string): string

proc pruneMarkdownImageCache(view: MarkdownView, imageUrls: openArray[string]) =
  var activeKeys = initTable[string, bool]()
  for url in imageUrls:
    activeKeys[view.markdownImageCacheKey(url)] = true

  var obsoleteKeys: seq[string]
  for key in view.xImageCache.keys:
    if key notin activeKeys:
      obsoleteKeys.add(key)
  for key in obsoleteKeys:
    view.xImageCache.del(key)

  var obsoleteUrls: seq[string]
  for url in view.xPendingUrlAssets.keys:
    if view.markdownImageCacheKey(url) notin activeKeys:
      obsoleteUrls.add(url)
  for url in obsoleteUrls:
    view.xPendingUrlAssets.del(url)

proc applyMarkdownDocument(view: MarkdownView, document: sink MarkdownDocument) =
  let textView = MarkdownTextView(view.textView())
  textView.codeBlockStyle = view.xMarkdownStyle.codeBlockStyle
  for image in textView.markdownImages:
    if not image.svgView.isNil:
      image.svgView.removeFromSuperview()
  textView.markdownImages = move document.images
  textView.setNeedsLayout()
  textView.markdownQuotes = move document.quotes
  textView.quoteBarColor = view.xMarkdownStyle.ruleColor
  view.xHasMarkdownTables = document.hasTables
  view.minimumWrappedDocumentWidth = 0.0'f32
  if document.storage.len >= MarkdownBackgroundLayoutMinimumLength and
      textView.layoutManager().usesBackgroundLayout():
    textView.textStorage = document.storage
    textView.layoutManager().requestBackgroundLayout(allowUncachedLayout = true)
    view.setNeedsLayout()
  else:
    view.textStorage = document.storage
  textView.installMarkdownHeadings(document.headings)
  view.xMarkdownCodePresentations = move document.codeBlocks
  let codeCount =
    if view.xDocumentOwner.isNil:
      view.xMatterHighlights.len
    else:
      view.xDocumentOwner.xHighlights.len
  view.xMarkdownCodePresentationIndices = newSeq[seq[int]](codeCount)
  for index, presentation in view.xMarkdownCodePresentations.mpairs:
    if presentation.codeIndex >= 0:
      view.xMarkdownCodePresentationIndices[presentation.codeIndex].add index
  textView.installMarkdownCodeBlocks(view.xMarkdownCodePresentations)
  textView.installMarkdownTables(document.tables)
  view.xMarkdownNavigationItems = move document.navigationItems
  if view.xPendingMarkdownHeadingSelection.len > 0:
    let identifier = move view.xPendingMarkdownHeadingSelection
    for item in view.xMarkdownNavigationItems:
      if item.headingIdentifier == identifier:
        view.revealMarkdownNavigationRange(item.range)
        break
  view.pruneMarkdownImageCache(document.imageUrls)
  textView.needsDisplay = true
  emit view.markdownRetainedCostDidChange()

proc applyMarkdownStyle(view: MarkdownView) =
  view.textInsets = view.xMarkdownStyle.documentInsets
  view.backgroundColor = view.xMarkdownStyle.backgroundColor
  view.textColor = view.xMarkdownStyle.textColor
  view.textView().backgroundColor = view.xMarkdownStyle.backgroundColor
  view.scrollView().drawsBackground = false

func markdownImageCacheKey(view: MarkdownView, url: string): string =
  view.xImageBasePath & "\x00" & url

proc resolvedDefaultMarkdownUrlAssetLoader(): UrlAssetLoader =
  if defaultMarkdownUrlAssetLoader.isNil or defaultMarkdownUrlAssetLoader.isClosed():
    let executableName = getAppFilename().splitFile.name
    defaultMarkdownUrlAssetLoader =
      newUrlAssetLoader(if executableName.len > 0: executableName else: "merenda")
  defaultMarkdownUrlAssetLoader

proc markdownTableCharacterWidth(view: MarkdownView): float32 =
  let codeStyle = TextStyle(
    color: view.xMarkdownStyle.textColor,
    fontName: view.xMarkdownStyle.codeFontName,
    fontFace: view.xMarkdownStyle.codeFontFace,
    fontSize: max(view.xMarkdownStyle.bodyFontSize * MarkdownTableFontScale, 1.0'f32),
  )
  # Natural sizes include fixed overhead beyond the glyph advances, so measure
  # the per-character step between two runs instead of a single character.
  let
    short = textNaturalSize("M".repeat(10), codeStyle).width
    long = textNaturalSize("M".repeat(20), codeStyle).width
  max((long - short) / 10.0'f32, 1.0'f32)

proc markdownTableColumnLimit(view: MarkdownView): int =
  if view.isNil:
    return MarkdownTableDefaultColumnLimit
  let
    characterWidth = view.markdownTableCharacterWidth()
    viewportWidth = view.bounds().size.width
    availableWidth =
      max(viewportWidth - view.xMarkdownStyle.documentInsets.horizontal, characterWidth)
    measuredLimit = int(availableWidth * MarkdownTableViewportFraction / characterWidth)
    quantizedLimit =
      (measuredLimit div MarkdownTableColumnQuantum) * MarkdownTableColumnQuantum
  clamp(
    quantizedLimit, MarkdownTableMinimumColumnLimit, MarkdownTableMaximumColumnLimit
  )

proc cancelMarkdownTableResize(view: MarkdownView) =
  let pending = move view.xMarkdownTableResize
  pending.cancel()

protocol MarkdownTableResizeProtocol from MarkdownView:
  method reflowMarkdownTables(view: MarkdownView) =
    view.xMarkdownTableResize = nil
    if view.xHasMarkdownTables and view.xActiveMarkdownGeneration == 0 and
        view.markdownTableColumnLimit() != view.xMarkdownTableColumnLimit:
      view.renderCurrentMarkdownDocument()

proc scheduleMarkdownTableResize(view: MarkdownView) =
  if view.isNil or view.xSuspended or not view.xHasMarkdownTables:
    return
  view.cancelMarkdownTableResize()
  view.xMarkdownTableResize = view.sendAfter(
    MarkdownTableResizeDebounce, reflowMarkdownTables(), scheduleMainThreadTimer
  )

proc markdownViewGeometryDidChange(view: MarkdownView) {.slot.} =
  view.scheduleMarkdownTableResize()

proc readMarkdownImageAsset(
    view: MarkdownView, path, name, mediaType: string
): MarkdownImageAsset =
  result.mediaType = mediaType
  if mediaType.normalizedMediaType() == "image/svg+xml":
    try:
      result.svg = markdownSvgResource(readFile(path), view.xMarkdownStyle)
      return
    except CatchableError:
      discard
  result.image =
    view.imageForMarkdownDisplay(newImageResourceFromFile(path, name = name))

proc markdownUrlAssetDidFinish(view: MarkdownView, handle: UrlAssetHandle) {.slot.} =
  let url = handle.result().url
  if url notin view.xPendingUrlAssets or view.xPendingUrlAssets[url] != handle:
    return
  view.xPendingUrlAssets.del(url)
  if not view.xImageLoader.isNil or not handle.succeeded():
    return
  try:
    let key = view.markdownImageCacheKey(url)
    view.xImageCache[key] =
      view.readMarkdownImageAsset(handle.result().path, url, handle.result().mediaType)
    view.renderCurrentMarkdownDocument()
  except CatchableError:
    discard

proc resolvedUrlAssetLoader(view: MarkdownView): UrlAssetLoader =
  result =
    if view.xUrlAssetLoader.isNil:
      resolvedDefaultMarkdownUrlAssetLoader()
    else:
      view.xUrlAssetLoader
  result.connect(urlAssetDidFinish, view, markdownUrlAssetDidFinish)

proc loadMarkdownImage(view: MarkdownView, url: string): MarkdownImageAsset =
  let key = view.markdownImageCacheKey(url)
  if key in view.xImageCache:
    return view.xImageCache[key]
  try:
    if not view.xImageLoader.isNil:
      let image = view.xImageLoader(url)
      if not image.isNil:
        result.image = view.imageForMarkdownDisplay(image)
    else:
      let parsedUrl = initUrl(url)
      let path = parsedUrl.localFilePath(view.xImageBasePath)
      if path.len > 0 and path.fileExists:
        result = view.readMarkdownImageAsset(path, path, parsedUrl.mediaType())
      elif parsedUrl.isHttpUrl():
        let handle = view.resolvedUrlAssetLoader().load(url)
        if handle.succeeded():
          result = view.readMarkdownImageAsset(
            handle.result().path, url, handle.result().mediaType
          )
        else:
          view.xPendingUrlAssets[url] = handle
    if not result.image.isNil or result.svg.layers.len > 0:
      view.xImageCache[key] = result
  except CatchableError:
    result = MarkdownImageAsset()

proc startLatestMarkdownParse(view: MarkdownView)

proc retainMarkdownViewForParsing(view: MarkdownView) =
  for inFlightView in inFlightMarkdownViews:
    if inFlightView == view:
      return
  inFlightMarkdownViews.add view

proc takeMarkdownViewLease(view: MarkdownView): MarkdownView =
  for index, inFlightView in inFlightMarkdownViews:
    if inFlightView == view:
      result = move inFlightMarkdownViews[index]
      inFlightMarkdownViews.delete(index)
      break

proc configureMarkdownImageLoaders(view: MarkdownView, builder: var MarkdownBuilder) =
  builder.imageLoader = proc(url: string): MarkdownImageAsset =
    view.loadMarkdownImage(url)

proc clearMarkdownImageLoaders(builder: var MarkdownBuilder) =
  builder.imageLoader = nil

proc finishMarkdownWork(view: MarkdownView) =
  if view.xActiveMarkdownGeneration == 0 and view.xActiveMarkdownHighlightGeneration == 0 and
      view.xRetiringHighlights.len == 0:
    var lease = view.takeMarkdownViewLease()
    if lease.isNil:
      lease = view
    if not lease.xDocumentOwner.isNil:
      lease.xMarkdownParseWorker = nil
    if not lease.xDocumentOwner.isNil and lease.xDocumentOwner.xPending:
      return
    if lease.xActiveMarkdownRenderGeneration == 0 and
        lease.xPendingMarkdownCompletionGeneration == lease.xMarkdownRootGeneration and
        lease.xPendingMarkdownCompletionGeneration == lease.xMarkdownGeneration:
      lease.xPendingMarkdownCompletionGeneration = 0
      emit lease.markdownDidFinishParsing(lease.xMarkdownParseWorkerThreadId)

proc applyMarkdownCodeColors(
    view: MarkdownView, codeIndex: int, spans: openArray[SyntaxTokenSpan]
) =
  if spans.len == 0 or codeIndex < 0 or
      codeIndex >= view.xMarkdownCodePresentationIndices.len:
    return
  var document: seq[TextAttributeRun]
  for index in view.xMarkdownCodePresentationIndices[codeIndex]:
    let presentation {.cursor.} = view.xMarkdownCodePresentations[index]
    var embedded: seq[TextAttributeRun]
    var low = 0
    var high = presentation.slices.len
    while low < high:
      let middle = (low + high) div 2
      if presentation.slices[middle].sourceRange.maxIndex <= int(
        spans[0].range.location
      ):
        low = middle + 1
      else:
        high = middle
    var sliceIndex = low
    for span in spans:
      var attributes = presentation.codeAttributes
      attributes.foregroundColor =
        view.xMarkdownStyle.syntaxTokenColors[span.tokenClass]
      embedded.add TextAttributeRun(
        range: initTextRange(
          presentation.codeStart + int(span.range.location), int(span.range.length)
        ),
        attributes: attributes,
      )
      while sliceIndex < presentation.slices.len and
          presentation.slices[sliceIndex].sourceRange.maxIndex <=
          int(span.range.location)
      :
        inc sliceIndex
      var index = sliceIndex
      while index < presentation.slices.len and
          int(presentation.slices[index].sourceRange.location) < span.range.maxIndex:
        let
          slice = presentation.slices[index]
          first = max(int(span.range.location), int(slice.sourceRange.location))
          stop = min(span.range.maxIndex, slice.sourceRange.maxIndex)
        if stop > first:
          document.add TextAttributeRun(
            range: initTextRange(
              slice.documentStart + first - int(slice.sourceRange.location),
              stop - first,
            ),
            attributes: attributes,
          )
        inc index
    presentation.storage.overlayAttributeRanges(embedded)
  view.textStorage.overlayAttributeRanges(document)
  view.textView().needsDisplay = true

proc receiveMarkdownHighlight(
    view: MarkdownView, batch: sink MarkdownHighlightBatch
) {.slot.} =
  if batch.generation != view.xActiveMarkdownHighlightGeneration:
    return
  # One scheduled application acknowledges one worker slice. Even if Sigils
  # drains multiple signals, colors are only patched during owner-thread work.
  scheduleMainThreadWork(
    proc(): bool =
      if batch.generation != view.xActiveMarkdownHighlightGeneration or
          batch.generation != view.xMarkdownGeneration:
        return false
      if view.xActiveMarkdownRenderGeneration != 0:
        return true
      if batch.codeIndex >= 0 and batch.codeIndex < view.xMatterHighlights.len:
        view.xMatterHighlights[batch.codeIndex].add batch.spans
        view.applyMarkdownCodeColors(batch.codeIndex, batch.spans)
      if batch.finished:
        view.xActiveMarkdownHighlightGeneration = 0
        view.finishMarkdownWork()
      else:
        emit view.xMarkdownParseWorker.continueMarkdownHighlight(batch.generation)
  )

proc continueMarkdownRendering(view: MarkdownView, generation: uint64): bool =
  if view.isNil or generation != view.xActiveMarkdownRenderGeneration or
      generation != view.xMarkdownRenderJob.generation:
    return

  var job = move view.xMarkdownRenderJob
  let chunkStarted = getMonoTime()
  view.configureMarkdownImageLoaders(job.builder)
  var processedBlocks = 0
  while not job.nextBlock.isNil and processedBlocks < MarkdownRenderBlocksPerChunk:
    let child = job.nextBlock.value
    job.nextBlock = job.nextBlock.next
    let
      blockIndex = job.blockIndex
      headingLevel =
        if child of markdownParser.Heading:
          min(max(markdownParser.Heading(child).level, 1), 6)
        else:
          0
      headingIdentifier =
        if headingLevel > 0:
          if job.headingIndex < job.headingIdentifiers.len:
            job.headingIdentifiers[job.headingIndex]
          else:
            "markdown-heading-" & $blockIndex
        else:
          ""
    inc job.blockIndex
    if headingLevel > 0:
      inc job.headingIndex
    var renderBlock = true
    if job.collapsedHeadingLevel > 0:
      if headingLevel == 0 or headingLevel > job.collapsedHeadingLevel:
        renderBlock = false
      else:
        job.collapsedHeadingLevel = 0
    if renderBlock:
      if headingIdentifier.len > 0:
        job.builder.sectionIdentifier = headingIdentifier
      job.builder.renderContainerChild(
        child, job.attributes, job.wroteBlock, headingIdentifier
      )
      if headingIdentifier in job.collapsedHeadings:
        job.collapsedHeadingLevel = headingLevel
    inc processedBlocks
    if (getMonoTime() - chunkStarted).inNanoseconds >=
        MarkdownRenderChunkBudgetNanoseconds:
      break
  job.builder.clearMarkdownImageLoaders()

  if generation != view.xMarkdownRenderGeneration:
    return

  inc job.chunkCount
  if not job.nextBlock.isNil:
    let chunkDuration = getMonoTime() - chunkStarted
    if chunkDuration > job.maximumChunkDuration:
      job.maximumChunkDuration = chunkDuration
    view.xMarkdownRenderJob = move job
    return true

  let
    rootGeneration = job.rootGeneration
    document = toMarkdownDocument(move job.builder)
    ownerId = view.xDocumentOwner.markdownOwnerId()
  view.xActiveMarkdownRenderGeneration = 0
  view.applyMarkdownDocument(document)
  if generation != view.xMarkdownRenderGeneration or view.xSuspended or
      rootGeneration != view.xMarkdownGeneration or
      view.xDocumentOwner.markdownOwnerId() != ownerId:
    return
  if rootGeneration == view.xMarkdownGeneration and not view.xSuspended:
    view.xMarkdownCommittedGeneration = rootGeneration
  if not view.xDocumentOwner.isNil:
    view.applySharedMarkdownColors()
    view.startSharedMarkdownHighlight()
  let chunkDuration = getMonoTime() - chunkStarted
  if chunkDuration > job.maximumChunkDuration:
    job.maximumChunkDuration = chunkDuration
  view.xMarkdownRenderChunkCount = job.chunkCount
  view.xMarkdownMaximumRenderChunkDuration = job.maximumChunkDuration

  if view.xDocumentOwner.isNil and generation == view.xMarkdownRenderGeneration and
      rootGeneration == view.xActiveMarkdownHighlightGeneration and
      not view.xMarkdownHighlightStarted:
    view.xMarkdownHighlightStarted = true
    emit view.xMarkdownParseWorker.continueMarkdownHighlight(rootGeneration)
  view.finishMarkdownWork()

proc scheduleMarkdownRendering(view: MarkdownView) =
  var
    highlighter = view.xSyntaxHighlighter
    codeIndex: proc(token: markdownParser.Token): int {.closure.}
    cachedCodeSpans: proc(index: int): seq[SyntaxTokenSpan] {.closure.}
    dialect: MarkdownParseDialect
  if highlighter == SyntaxHighlighter(matterSyntaxHighlighter) and
      view.xMarkdownConfig.builtInMarkdownDialect(dialect):
    let weakView = view.unsafeWeakRef()
    highlighter = nil
    codeIndex = proc(token: markdownParser.Token): int =
      if weakView.isNil:
        return -1
      if weakView[].xDocumentOwner.isNil:
        weakView[].xMatterCodeIndices.getOrDefault(cast[pointer](token), -1)
      else:
        weakView[].xDocumentOwner.xCodeIndices.getOrDefault(cast[pointer](token), -1)
    cachedCodeSpans = proc(index: int): seq[SyntaxTokenSpan] =
      if not weakView.isNil and index >= 0:
        if weakView[].xDocumentOwner.isNil:
          if index < weakView[].xMatterHighlights.len:
            result = weakView[].xMatterHighlights[index]
        elif index < weakView[].xDocumentOwner.xHighlights.len:
          result = weakView[].xDocumentOwner.xHighlights[index]
  inc view.xMarkdownRenderGeneration
  let
    generation = view.xMarkdownRenderGeneration
    tableColumnLimit = view.markdownTableColumnLimit()
  view.xMarkdownTableColumnLimit = tableColumnLimit
  view.xActiveMarkdownRenderGeneration = generation
  view.xMarkdownRenderJob = MarkdownRenderJob(
    generation: generation,
    rootGeneration: view.xMarkdownRootGeneration,
    root: view.xMarkdownRoot,
    nextBlock: view.xMarkdownRoot.children.head,
    builder: MarkdownBuilder(
      style: view.xMarkdownStyle,
      syntaxHighlighter: highlighter,
      codeIndex: codeIndex,
      cachedCodeSpans: cachedCodeSpans,
      tableColumnLimit: tableColumnLimit,
    ),
    attributes: view.xMarkdownStyle.bodyAttributes(),
    headingIdentifiers: view.xMarkdownRootHeadingIdentifiers,
    collapsedHeadings: view.xCollapsedMarkdownHeadings,
  )
  scheduleMainThreadWork(
    proc(): bool =
      view.continueMarkdownRendering(generation)
  )

proc cancelMarkdownRendering(view: MarkdownView) =
  inc view.xMarkdownRenderGeneration
  view.xActiveMarkdownRenderGeneration = 0
  view.xMarkdownRenderJob = default(MarkdownRenderJob)

proc indexMarkdownCodeBlocks(
    token: markdownParser.Token,
    indices: openArray[int],
    ordinal: var int,
    byToken: var Table[pointer, int],
) =
  if token of markdownParser.CodeBlock:
    if ordinal < indices.len:
      byToken[cast[pointer](token)] = indices[ordinal]
    inc ordinal
  for child in token.children:
    child.indexMarkdownCodeBlocks(indices, ordinal, byToken)

proc retainMarkdownOwner(owner: MarkdownDocumentOwner) =
  for retained in inFlightMarkdownOwners:
    if retained == owner:
      return
  inFlightMarkdownOwners.add owner

proc takeMarkdownOwnerLease(owner: MarkdownDocumentOwner): MarkdownDocumentOwner =
  for index, retained in inFlightMarkdownOwners:
    if retained == owner:
      result = move inFlightMarkdownOwners[index]
      inFlightMarkdownOwners.delete(index)
      break

proc hasMarkdownSubscribers(owner: MarkdownDocumentOwner): bool =
  for subscriber in owner.xSubscribers:
    let view = subscriber.target()
    if not view.isNil and view.xDocumentOwner == owner:
      return true

proc cancelOrphanedMarkdownOwner(owner: MarkdownDocumentOwner): bool =
  if not owner.xPending or owner.xCancelRequested or owner.hasMarkdownSubscribers():
    return
  owner.xCancelRequested = true
  owner.xHasBatch = false
  owner.xPendingBatch = default(MarkdownHighlightBatch)
  emit owner.xWorker.cancelMarkdownHighlight(owner.xGeneration)
  true

proc notifyMarkdownOwnerCost(owner: MarkdownDocumentOwner) =
  let subscribers = owner.xSubscribers
  emit owner.markdownOwnerRetentionDidChange()
  for subscriber in subscribers:
    let view = subscriber.target()
    if not view.isNil and view.xDocumentOwner == owner:
      emit view.markdownRetainedCostDidChange()

proc applySharedMarkdownColors(view: MarkdownView) =
  if view.xDocumentOwner.isNil:
    return
  for index, spans in view.xDocumentOwner.xHighlights:
    view.applyMarkdownCodeColors(index, spans)

proc startSharedMarkdownHighlight(view: MarkdownView) =
  let owner = view.xDocumentOwner
  if owner.isNil or not owner.xPending or owner.xCancelRequested or
      owner.xHighlightStarted or owner.xHighlights.len == 0:
    return
  owner.xHighlightStarted = true
  emit owner.xWorker.continueMarkdownHighlight(owner.xGeneration)

proc installSharedMarkdownRoot(view: MarkdownView, owner: MarkdownDocumentOwner) =
  if view.xDocumentOwner != owner:
    return
  view.xMarkdownParseWorkerThreadId = owner.xWorkerThreadId
  view.xMarkdownParseError = owner.xError
  if owner.xError.len > 0:
    view.xPendingMarkdownCompletionGeneration = 0
    emit view.markdownDidFinishParsing(owner.xWorkerThreadId)
    return
  view.xMarkdownRoot = owner.xRoot
  view.xMarkdownRootHeadingIdentifiers = view.xMarkdownHeadingIdentifiers
  view.xMarkdownRootGeneration = view.xMarkdownGeneration
  view.xPendingMarkdownCompletionGeneration = view.xMarkdownGeneration
  view.scheduleMarkdownRendering()

proc finishMarkdownOwner(owner: MarkdownDocumentOwner) =
  # Threaded signal receivers are borrowed. Keep an owned reference while a
  # notification may release the final external subscriber or registry entry.
  var lease = owner.takeMarkdownOwnerLease()
  if lease.isNil:
    lease = owner
  lease.xPending = false
  let subscribers = lease.xSubscribers
  lease.notifyMarkdownOwnerCost()
  for subscriber in subscribers:
    let view = subscriber.target()
    if not view.isNil and view.xDocumentOwner == lease:
      view.finishMarkdownWork()

proc ownerMarkdownParseFinished(
    owner: MarkdownDocumentOwner, parsed: sink MarkdownParseResult
) {.slot.} =
  if parsed.generation != owner.xGeneration or not owner.xPending:
    return
  if owner.xCancelRequested:
    return
  owner.xWorkerThreadId = parsed.workerThreadId
  owner.xError = parsed.errorMessage
  if parsed.errorMessage.len == 0:
    owner.xRoot = move parsed.root
    owner.xAstBytes = markdownAstPayload(owner.xRoot)
    owner.xHighlightBytes = 0
    owner.xCodeIndices.clear()
    owner.xHighlights = newSeq[seq[SyntaxTokenSpan]](parsed.codeCount)
    var ordinal = 0
    owner.xRoot.indexMarkdownCodeBlocks(parsed.codeIndices, ordinal, owner.xCodeIndices)
  let subscribers = owner.xSubscribers
  for subscriber in subscribers:
    let view = subscriber.target()
    if not view.isNil and view.xDocumentOwner == owner:
      view.installSharedMarkdownRoot(owner)
  owner.notifyMarkdownOwnerCost()
  if owner.xCancelRequested or not owner.xPending:
    return
  if parsed.errorMessage.len > 0 or parsed.codeCount == 0:
    owner.finishMarkdownOwner()
  elif owner.cancelOrphanedMarkdownOwner():
    return

proc ownerMarkdownHighlightReady(
    owner: MarkdownDocumentOwner, batch: sink MarkdownHighlightBatch
) {.slot.} =
  if not owner.xPending or owner.xCancelRequested or
      batch.generation != owner.xGeneration:
    return
  if owner.cancelOrphanedMarkdownOwner():
    return
  owner.xPendingBatch = batch
  owner.xHasBatch = true
  var weakOwner: BackRef[MarkdownDocumentOwner]
  weakOwner.set(owner, owner.xOwnerBackRefs)
  scheduleMainThreadWork(
    proc(): bool =
      let current = weakOwner.target()
      if current.isNil or not current.xPending or current.xCancelRequested or
          not current.xHasBatch:
        return false
      if current.cancelOrphanedMarkdownOwner():
        return false
      let ready = move current.xPendingBatch
      current.xHasBatch = false
      if ready.generation != current.xGeneration:
        return false
      if ready.codeIndex >= 0 and ready.codeIndex < current.xHighlights.len:
        current.xHighlights[ready.codeIndex].add ready.spans
        current.xHighlightBytes += uint64(ready.spans.len * sizeof(SyntaxTokenSpan))
        let subscribers = current.xSubscribers
        for subscriber in subscribers:
          let view = subscriber.target()
          if not view.isNil and view.xDocumentOwner == current and
              view.xActiveMarkdownRenderGeneration == 0:
            view.applyMarkdownCodeColors(ready.codeIndex, ready.spans)
      current.notifyMarkdownOwnerCost()
      if current.xCancelRequested or not current.xPending:
        return false
      if ready.finished:
        current.finishMarkdownOwner()
      else:
        emit current.xWorker.continueMarkdownHighlight(current.xGeneration)
      false
  )

proc ownerMarkdownHighlightCancelled(
    owner: MarkdownDocumentOwner, generation: uint64
) {.slot.} =
  if generation != owner.xGeneration or not owner.xCancelRequested:
    return
  let lease = owner.takeMarkdownOwnerLease()
  if lease.isNil:
    return
  lease.xCancelRequested = false
  lease.xStarted = false
  lease.xRoot = nil
  lease.xAstBytes = 0
  lease.xHighlightBytes = 0
  lease.xCodeIndices.clear()
  lease.xHighlights.setLen(0)
  lease.finishMarkdownOwner()
  if lease.hasMarkdownSubscribers():
    lease.startMarkdownOwner()

proc startMarkdownOwner(owner: MarkdownDocumentOwner) =
  if owner.isNil or owner.xStarted or not owner.hasMarkdownSubscribers():
    return
  if owner.xWorker.isNil:
    owner.xWorker = newMarkdownParseWorker()
    connectThreaded(
      owner.xWorker,
      markdownParseFinished,
      owner,
      MarkdownDocumentOwner.ownerMarkdownParseFinished(),
    )
    connectThreaded(
      owner.xWorker,
      markdownHighlightReady,
      owner,
      MarkdownDocumentOwner.ownerMarkdownHighlightReady(),
    )
    connectThreaded(
      owner.xWorker,
      markdownHighlightCancelled,
      owner,
      MarkdownDocumentOwner.ownerMarkdownHighlightCancelled(),
    )
  owner.xStarted = true
  owner.xPending = true
  owner.xCancelRequested = false
  owner.xHighlightStarted = false
  inc owner.xGeneration
  owner.retainMarkdownOwner()
  emit owner.xWorker.requestMarkdownParse(
    owner.xGeneration, owner.xSource, owner.xDialect, owner.xEscape, owner.xKeepHtml,
    true, owner.xGrammarContext.sources,
  )
  owner.notifyMarkdownOwnerCost()

proc detachMarkdownOwner(view: MarkdownView) =
  if view.isNil or view.xDocumentOwner.isNil:
    return
  let owner = view.xDocumentOwner
  view.xDocumentOwner = nil
  var index = owner.xSubscribers.high
  while index >= 0:
    let subscriber = owner.xSubscribers[index].target()
    if subscriber.isNil or subscriber == view:
      owner.xSubscribers.delete(index)
    dec index
  discard owner.cancelOrphanedMarkdownOwner()
  owner.notifyMarkdownOwnerCost()

proc markRetiredMarkdownParse(view: MarkdownView, generation: uint64, hasCodes: bool) =
  for receipt in inFlightMarkdownRetirements:
    if receipt.xView == view and receipt.xParseGeneration == generation:
      if hasCodes:
        receipt.xParseAwaitingCancel = true
      else:
        receipt.xParseGeneration = 0

proc markRetiredMarkdownCancellation(view: MarkdownView, generation: uint64) {.slot.} =
  for receipt in inFlightMarkdownRetirements:
    if receipt.xView == view:
      let index = receipt.xHighlightGenerations.find(generation)
      if index >= 0:
        receipt.xHighlightGenerations.delete(index)
      if receipt.xParseGeneration == generation and receipt.xParseAwaitingCancel:
        receipt.xParseGeneration = 0
        receipt.xParseAwaitingCancel = false
  var index = view.xRetiringHighlights.high
  while index >= 0:
    if view.xRetiringHighlights[index].generation == generation:
      view.xRetiringHighlights.delete(index)
    dec index
  view.finishMarkdownWork()

proc requestMarkdownHighlightCancellation(
    view: MarkdownView, generation, bytes: uint64
) =
  for pending in view.xRetiringHighlights:
    if pending.generation == generation:
      return
  view.xRetiringHighlights.add (generation, bytes)
  view.retainMarkdownViewForParsing()
  emit view.xMarkdownParseWorker.cancelMarkdownHighlight(generation)

proc completeMarkdownParse(
    view: MarkdownView, parseResult: sink MarkdownParseResult
) {.slot.} =
  if parseResult.generation != view.xActiveMarkdownGeneration:
    return

  view.xActiveMarkdownGeneration = 0
  let parseBytes = view.xActiveParseBytes
  view.xActiveParseBytes = 0
  view.markRetiredMarkdownParse(parseResult.generation, parseResult.codeCount > 0)
  if not view.xDocumentOwner.isNil:
    if parseResult.codeCount > 0:
      view.requestMarkdownHighlightCancellation(parseResult.generation, parseBytes)
    view.finishMarkdownWork()
    return
  if parseResult.generation == view.xMarkdownGeneration:
    view.xMarkdownParseWorkerThreadId = parseResult.workerThreadId
    view.xMarkdownParseError = parseResult.errorMessage
    if parseResult.errorMessage.len == 0:
      view.xMarkdownRoot = move parseResult.root
      view.xStandaloneAstBytes = markdownAstPayload(view.xMarkdownRoot)
      view.xMarkdownRootHeadingIdentifiers = view.xMarkdownHeadingIdentifiers
      view.xMatterCodeIndices.clear()
      view.xMatterHighlights.setLen(0)
      if view.xSyntaxHighlighter == SyntaxHighlighter(matterSyntaxHighlighter):
        view.xMatterHighlights = newSeq[seq[SyntaxTokenSpan]](parseResult.codeCount)
        var codeOrdinal = 0
        view.xMarkdownRoot.indexMarkdownCodeBlocks(
          parseResult.codeIndices, codeOrdinal, view.xMatterCodeIndices
        )
        if parseResult.codeCount > 0:
          view.xActiveMarkdownHighlightGeneration = parseResult.generation
          view.xActiveHighlightBytes = parseBytes
          view.xMarkdownHighlightStarted = false
      elif parseResult.codeCount > 0:
        view.requestMarkdownHighlightCancellation(parseResult.generation, parseBytes)
      view.xMarkdownRootGeneration = parseResult.generation
      view.xPendingMarkdownCompletionGeneration = parseResult.generation
      view.scheduleMarkdownRendering()
    else:
      view.xPendingMarkdownCompletionGeneration = 0
      emit view.markdownDidFinishParsing(parseResult.workerThreadId)
  if parseResult.generation != view.xMarkdownGeneration:
    if parseResult.codeCount > 0:
      view.requestMarkdownHighlightCancellation(parseResult.generation, parseBytes)
    view.startLatestMarkdownParse()
  view.finishMarkdownWork()

proc ensureMarkdownParseWorker(view: MarkdownView) =
  if not view.xMarkdownParseWorker.isNil:
    return
  view.xMarkdownParseWorker = newMarkdownParseWorker()
  connectThreaded(
    view.xMarkdownParseWorker,
    markdownParseFinished,
    view,
    MarkdownView.completeMarkdownParse(),
  )

  connectThreaded(
    view.xMarkdownParseWorker,
    markdownHighlightReady,
    view,
    MarkdownView.receiveMarkdownHighlight(),
  )
  connectThreaded(
    view.xMarkdownParseWorker,
    markdownHighlightCancelled,
    view,
    MarkdownView.markRetiredMarkdownCancellation(),
  )

proc startLatestMarkdownParse(view: MarkdownView) =
  if view.xSuspended or not view.xDocumentOwner.isNil or
      view.xActiveMarkdownGeneration != 0:
    return

  var dialect: MarkdownParseDialect
  if view.xMarkdownConfig.builtInMarkdownDialect(dialect):
    view.ensureMarkdownParseWorker()
    view.retainMarkdownViewForParsing()
    view.xActiveMarkdownGeneration = view.xMarkdownGeneration
    view.xActiveParseBytes = uint64(view.markdownSource().len)
    for index in 0 ..< view.xGrammarContext.sources.len:
      let grammar {.cursor.} = view.xGrammarContext.sources[index]
      view.xActiveParseBytes +=
        uint64(
          grammar.path.len + grammar.content.len + grammar.scopeName.len +
            grammar.languageId.len
        )
      for item in grammar.extensions:
        view.xActiveParseBytes += uint64(item.len)
      for item in grammar.fileNames:
        view.xActiveParseBytes += uint64(item.len)
    emit view.xMarkdownParseWorker.requestMarkdownParse(
      view.xActiveMarkdownGeneration,
      view.markdownSource(),
      dialect,
      view.xMarkdownConfig.escape,
      view.xMarkdownConfig.keepHtml,
      view.xSyntaxHighlighter == SyntaxHighlighter(matterSyntaxHighlighter),
      view.xGrammarContext.sources,
    )
  else:
    # Arbitrary parser subclasses are thread-affine reference objects. Preserve
    # their existing behavior rather than sharing or attempting to clone them.
    view.xMatterCodeIndices.clear()
    view.xMatterHighlights.setLen(0)
    view.xMarkdownRoot = view.markdownSource().parseMarkdownRoot(view.xMarkdownConfig)
    when MarkdownMermaidEnabled:
      view.xMarkdownRoot.prepareMermaidDiagrams()
    view.xStandaloneAstBytes = markdownAstPayload(view.xMarkdownRoot)
    view.xMarkdownRootHeadingIdentifiers = view.xMarkdownHeadingIdentifiers
    view.xMarkdownRootGeneration = view.xMarkdownGeneration
    view.xMarkdownParseWorkerThreadId = -1
    view.xMarkdownParseError.setLen(0)
    view.xPendingMarkdownCompletionGeneration = view.xMarkdownGeneration
    view.scheduleMarkdownRendering()

proc cancelMarkdownColors(view: MarkdownView) =
  if view.xActiveMarkdownHighlightGeneration != 0:
    view.requestMarkdownHighlightCancellation(
      view.xActiveMarkdownHighlightGeneration, view.xActiveHighlightBytes
    )
    view.xActiveHighlightBytes = 0
    view.xActiveMarkdownHighlightGeneration = 0

proc scheduleMarkdownParse(view: MarkdownView) =
  view.cancelMarkdownColors()
  view.cancelMarkdownRendering()
  view.xPendingMarkdownCompletionGeneration = 0
  inc view.xMarkdownGeneration
  view.xMarkdownParseError.setLen(0)
  view.startLatestMarkdownParse()
  view.finishMarkdownWork()

proc renderCurrentMarkdownDocument(view: MarkdownView) =
  if not view.xSuspended and not view.xMarkdownRoot.isNil:
    view.scheduleMarkdownRendering()

func isMarkdownRendering*(view: MarkdownView): bool =
  ## Return whether incremental rendering or table resize reflow is pending.
  not view.isNil and
    (view.xActiveMarkdownRenderGeneration != 0 or not view.xMarkdownTableResize.isNil)

func isMarkdownParsing*(view: MarkdownView): bool =
  ## Return whether structure parsing, code coloring or rendering is in progress.
  not view.isNil and (
    view.xActiveMarkdownGeneration != 0 or view.xActiveMarkdownHighlightGeneration != 0 or
    (not view.xDocumentOwner.isNil and view.xDocumentOwner.xPending) or
    view.isMarkdownRendering()
  )

func isMarkdownLayoutPending*(view: MarkdownView): bool =
  ## Return whether existing main or embedded layout work is pending.
  if view.isNil:
    return
  let textView = MarkdownTextView(view.textView())
  if textView.markdownViewportLayoutPending or textView.markdownEvictionRetryPending or
      textView.layoutManager().isBackgroundLayoutPending():
    return true
  for index in 0 ..< textView.markdownCodeBlocks.len:
    let presentation {.cursor.} = textView.markdownCodeBlocks[index]
    if not presentation.textView.isNil and
        presentation.textView.layoutManager().isBackgroundLayoutPending():
      return true
  for index in 0 ..< textView.markdownTables.len:
    let presentation {.cursor.} = textView.markdownTables[index]
    if not presentation.textView.isNil and
        presentation.textView.layoutManager().isBackgroundLayoutPending():
      return true

func markdownRenderChunkCount*(view: MarkdownView): int =
  ## Return the number of chunks used by the current or last completed render.
  if view.isNil:
    return
  if view.xActiveMarkdownRenderGeneration != 0:
    view.xMarkdownRenderJob.chunkCount
  else:
    view.xMarkdownRenderChunkCount

func markdownMaximumRenderChunkDuration*(view: MarkdownView): Duration =
  ## Return the longest owner-thread chunk in the last completed render.
  if not view.isNil:
    result = view.xMarkdownMaximumRenderChunkDuration

func markdownParseWorkerThreadId*(view: MarkdownView): int =
  ## Return the thread ID of the last applied parse, or `-1` before completion.
  if view.isNil: -1 else: view.xMarkdownParseWorkerThreadId

func markdownParseError*(view: MarkdownView): string =
  ## Return the last asynchronous parser error, if any.
  if not view.isNil:
    result = view.xMarkdownParseError

proc pollMarkdownParsing*(view: MarkdownView): int {.discardable.} =
  ## Deliver worker results and run at most one rendering chunk per ready job.
  if not view.isNil:
    result = getCurrentSigilThread().pollAll()
    result += drainMainThreadWork()

proc waitForMarkdownRendering*(
    view: MarkdownView, timeoutMilliseconds: Natural = 5_000
): bool {.discardable.} =
  ## Poll until incremental rendering and table resize reflow finish.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while getMonoTime() < deadline:
    discard view.pollMarkdownParsing()
    if not view.isMarkdownRendering():
      return true
    sleep(1)

proc waitForMarkdownParsing*(
    view: MarkdownView, timeoutMilliseconds: Natural = 5_000
): bool {.discardable.} =
  ## Poll until the latest parse, code colors and incremental application finish.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while getMonoTime() < deadline:
    discard view.pollMarkdownParsing()
    if not view.isMarkdownParsing():
      return true
    sleep(1)

proc waitForMarkdownLayout*(
    view: MarkdownView, timeoutMilliseconds: Natural = 5_000
): bool {.discardable.} =
  ## Poll until the latest background resize reflow is installed.
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMilliseconds)
  while getMonoTime() < deadline:
    discard view.pollMarkdownParsing()
    view.layoutSubtreeIfNeeded()
    if not view.isMarkdownLayoutPending():
      return true
    sleep(1)

proc selectEmbeddedMarkdownRange(
    textView: TextView, scrollView: ScrollView, range: TextRange
) =
  if textView.isNil:
    return
  textView.selectedRange = range
  if range.length > 0:
    var bounds: Rect
    for frame in textView.selectionRects(range):
      bounds =
        if bounds.isEmpty:
          frame
        else:
          bounds.union(frame)
    if not bounds.isEmpty:
      discard scrollView.scrollRectToVisible(bounds)

func embeddedMarkdownRange(range, blockRange: TextRange): TextRange =
  let first = max(int(range.location), int(blockRange.location))
  let last = min(range.maxIndex, blockRange.maxIndex)
  if last > first:
    result = initTextRange(first - int(blockRange.location), last - first)

proc selectMarkdownRange*(view: MarkdownView, range: TextRange) =
  ## Select a rendered document range, including its overflowing code/table views.
  ## The caller controls vertical scrolling; embedded views reveal it horizontally.
  let textView = MarkdownTextView(view.textView())
  textView.selectedRange = range
  textView.setNeedsLayout()
  textView.layoutSubtreeIfNeeded()
  for index, blockView in textView.markdownCodeBlocks:
    var local = embeddedMarkdownRange(range, blockView.range)
    if local.length > 0:
      # Quoted code can contain prefixes in the document which are absent from
      # its embedded storage. Code slices retain the exact source mapping.
      let presentation = view.xMarkdownCodePresentations[index]
      for slice in presentation.slices:
        let sliceRange =
          initTextRange(slice.documentStart, int(slice.sourceRange.length))
        let mapped = embeddedMarkdownRange(range, sliceRange)
        if mapped.length > 0:
          local = initTextRange(
            presentation.codeStart + int(slice.sourceRange.location) +
              int(mapped.location),
            int(mapped.length),
          )
          break
    selectEmbeddedMarkdownRange(blockView.textView, blockView.scrollView, local)
  for table in textView.markdownTables:
    selectEmbeddedMarkdownRange(
      table.textView, table.scrollView, embeddedMarkdownRange(range, table.range)
    )

proc editable*(view: MarkdownView): bool =
  ## Markdown views are deliberately read-only.
  discard

proc selectable*(view: MarkdownView): bool =
  ## Rendered Markdown remains selectable and copyable.
  true

proc revealMarkdownNavigationRange(view: MarkdownView, range: TextRange) =
  view.scrollView().cancelKeyboardScroll()
  view.selectMarkdownRange(range)
  let firstLine = view.textView().characterRect(int(range.location))
  discard view.scrollView().scrollRectToVisible(firstLine)

proc selectedMarkdownNavigationItem(view: MarkdownView): int =
  let owner = view.window()
  if owner of Window:
    let focused = Window(owner).firstResponder()
    if focused of MarkdownHeadingDisclosureButton:
      let button = MarkdownHeadingDisclosureButton(focused)
      if not button.markdownView.isNil and button.markdownView[] == view:
        for index, item in view.xMarkdownNavigationItems:
          if item.headingIdentifier == button.headingIdentifier:
            return index
  let selection = view.textView().selectedRange()
  for index, item in view.xMarkdownNavigationItems:
    if selection == item.range or (
      int(selection.location) >= int(item.range.location) and
      int(selection.location) < item.range.maxIndex
    ):
      return index
  -1

proc navigateMarkdownBlock(view: MarkdownView, direction: int): bool =
  let items = view.xMarkdownNavigationItems
  if items.len == 0:
    return true
  let
    selection = view.textView().selectedRange()
    current = view.selectedMarkdownNavigationItem()
  var target = current
  if current >= 0 and selection.length > 0:
    target = min(max(current + direction, 0), items.high)
  elif current < 0:
    target = if direction > 0: items.high else: 0
    for index, item in items:
      if direction > 0 and item.range.location >= selection.location:
        target = index
        break
      if direction < 0 and item.range.maxIndex <= int(selection.location):
        target = index
  view.revealMarkdownNavigationRange(items[target].range)
  let owner = view.window()
  if owner of Window:
    discard Window(owner).makeFirstResponder(view.textView())
  true

proc toggleSelectedMarkdownSection(view: MarkdownView): bool =
  let index = view.selectedMarkdownNavigationItem()
  if index < 0:
    return
  let item = view.xMarkdownNavigationItems[index]
  let identifier =
    if item.headingIdentifier.len > 0:
      item.headingIdentifier
    else:
      item.sectionIdentifier
  if identifier.len == 0:
    return
  view.scrollView().cancelKeyboardScroll()
  view.xPendingMarkdownHeadingSelection = identifier
  view.toggleHeading(identifier)

proc handleMarkdownNavigationKey*(view: MarkdownView, event: KeyEvent): bool =
  ## Scroll with arrows/pages/Space, select visible headings and paragraphs with
  ## j/k, and toggle the selected block's section with Enter.
  if view.isNil or event.modifiers != {}:
    return
  case event.key
  of keyJ, keyK, keyEnter:
    if view.xActiveMarkdownGeneration != 0 or view.xActiveMarkdownRenderGeneration != 0:
      return true
    case event.key
    of keyJ:
      view.navigateMarkdownBlock(1)
    of keyK:
      view.navigateMarkdownBlock(-1)
    else:
      view.toggleSelectedMarkdownSection()
  else:
    Responder(view.scrollView()).performScrollKeyInChain(event, consumeIfOffered = true)

protocol MarkdownViewKeyEquivalents of ResponderCommandDispatchProtocol:
  method performKeyEquivalent(view: MarkdownView, event: KeyEvent): bool =
    view.handleMarkdownNavigationKey(event)

proc markdown*(view: MarkdownView): string =
  ## Returns the source Markdown last rendered by `view`.
  view.markdownSource()

func markdownDocumentOwner*(view: MarkdownView): MarkdownDocumentOwner =
  ## Return the currently attached shared owner, if any.
  if not view.isNil:
    result = view.xDocumentOwner

func borrowedMarkdownSource*(owner: MarkdownDocumentOwner): lent string =
  ## Borrow the immutable source while the owner remains alive.
  doAssert not owner.isNil
  owner.xSource

proc canAdoptMarkdownDocument*(view: MarkdownView, owner: MarkdownDocumentOwner): bool =
  ## Test parser and grammar compatibility without changing the view.
  ## Owners awaiting cancellation acknowledgement cannot be adopted.
  if view.isNil or owner.isNil or owner.xCancelRequested or
      view.xSyntaxHighlighter != SyntaxHighlighter(matterSyntaxHighlighter):
    return
  var dialect: MarkdownParseDialect
  if not view.xMarkdownConfig.builtInMarkdownDialect(dialect):
    return
  dialect == owner.xDialect and view.xMarkdownConfig.escape == owner.xEscape and
    view.xMarkdownConfig.keepHtml == owner.xKeepHtml and
    view.xGrammarContext.sources == owner.xGrammarContext.sources

proc attachMarkdownDocument(
    view: MarkdownView, owner: MarkdownDocumentOwner, preserveState: bool
): bool =
  if not view.canAdoptMarkdownDocument(owner):
    return
  if view.xDocumentOwner == owner:
    return true
  if not preserveState:
    inc view.xRestoreToken
  let invocation = view.xRestoreToken
  view.cancelMarkdownColors()
  view.cancelMarkdownRendering()
  view.detachMarkdownOwner()
  if view.xRestoreToken != invocation:
    return
  if not preserveState:
    view.xMarkdownHeadingIdentifiers.setLen(0)
    view.xCollapsedMarkdownHeadings.clear()
    view.xKnownMarkdownHeadings.clear()
  inc view.xMarkdownGeneration
  view.xSuspended = false
  view.xMarkdown = ""
  view.xMatterCodeIndices.clear()
  view.xMatterHighlights.setLen(0)
  view.xMarkdownRoot = nil
  view.xStandaloneAstBytes = 0
  view.xMarkdownParseError.setLen(0)
  view.xGrammarContext = owner.xGrammarContext
  view.xDocumentOwner = owner
  var subscriber: BackRef[MarkdownView]
  subscriber.set(view, view.xOwnerBackRefs)
  owner.xSubscribers.add subscriber
  if owner.xStarted and not owner.xRoot.isNil:
    view.installSharedMarkdownRoot(owner)
  elif owner.xStarted and not owner.xPending and owner.xError.len > 0:
    view.installSharedMarkdownRoot(owner)
  else:
    owner.startMarkdownOwner()
  if view.xRestoreToken != invocation or view.xDocumentOwner != owner:
    return
  view.finishMarkdownWork()
  if view.xRestoreToken != invocation or view.xDocumentOwner != owner:
    return
  emit view.markdownRetainedCostDidChange()
  view.xRestoreToken == invocation and view.xDocumentOwner == owner

proc adoptMarkdownDocument*(view: MarkdownView, owner: MarkdownDocumentOwner): bool =
  ## Attach a compatible owner; incompatible requests leave the view untouched.
  view.attachMarkdownDocument(owner, false)

proc captureMarkdownViewState*(view: MarkdownView): MarkdownViewState =
  ## Capture folds, selection and scroll without retaining document payload.
  if view.isNil:
    return
  if view.xMarkdownCommittedGeneration != view.xMarkdownGeneration:
    if view.xPendingRestoreGeneration == view.xMarkdownGeneration and
        view.xPendingRestoredState.hasState:
      return view.xPendingRestoredState
    result.headingIdentifiers = view.xMarkdownHeadingIdentifiers
    return
  result.hasState = true
  result.headingIdentifiers = view.xMarkdownHeadingIdentifiers
  for id in view.xCollapsedMarkdownHeadings:
    result.collapsedHeadingIds.add id
  for id in view.xKnownMarkdownHeadings:
    result.knownHeadingIds.add id
  result.selection = view.textView().selectedRange()
  result.scrollOffset = view.scrollView().contentOffset()

proc suspendMarkdownImpl(view: MarkdownView): MarkdownViewState

proc startMarkdownRetirement(view: MarkdownView): MarkdownRetirement =
  let textView = MarkdownTextView(view.textView())
  result = MarkdownRetirement(xBytes: view.retainedMarkdownCost().viewBytes)
  if not view.xDocumentOwner.isNil and not view.xGrammarContext.isNil:
    # The receipt may outlive its owner while retaining a standalone view.
    result.xBytes += view.xGrammarContext.bytes
  template capture(managerValue: TextLayoutManager) =
    block:
      let manager = managerValue
      if not manager.isNil:
        let ticket = manager.retireBackgroundLayoutWork()
        if manager.isBackgroundLayoutRetirementPending(ticket):
          result.xItems.add MarkdownRetirementItem(manager: manager, ticket: ticket)

  capture(textView.layoutManager())
  for presentation in textView.markdownCodeBlocks:
    if not presentation.textView.isNil:
      capture(presentation.textView.layoutManager())
  for presentation in textView.markdownTables:
    if not presentation.textView.isNil:
      capture(presentation.textView.layoutManager())
  result.xParseGeneration = view.xActiveMarkdownGeneration
  result.xBytes += view.xActiveParseBytes
  if view.xActiveMarkdownHighlightGeneration != 0:
    result.xHighlightGenerations.add view.xActiveMarkdownHighlightGeneration
    result.xBytes += view.xActiveHighlightBytes
  for pending in view.xRetiringHighlights:
    result.xHighlightGenerations.add pending.generation
    result.xBytes += pending.bytes
  if result.xParseGeneration != 0 or result.xHighlightGenerations.len != 0:
    result.xView = view
  if result.xItems.len == 0 and result.xView.isNil:
    return nil
  result.xPending = true
  inFlightMarkdownRetirements.add result
  let receipt = result
  scheduleMainThreadWork(
    proc(): bool =
      var index = receipt.xItems.high
      while index >= 0:
        let item = receipt.xItems[index]
        if not item.manager.isBackgroundLayoutRetirementPending(item.ticket):
          receipt.xItems.delete(index)
        dec index
      if receipt.xParseGeneration == 0 and receipt.xHighlightGenerations.len == 0:
        receipt.xView = nil
      if receipt.xItems.len > 0 or not receipt.xView.isNil:
        return true
      receipt.xPending = false
      for index, pending in inFlightMarkdownRetirements:
        if pending == receipt:
          inFlightMarkdownRetirements.delete(index)
          break
      emit receipt.markdownRetirementDidChange()
      false
  )

proc suspendMarkdown*(
    view: MarkdownView, receipt: var MarkdownRetirement
): MarkdownViewState =
  ## Release reconstructible resources; `receipt` tracks captured worker work.
  if view.isNil:
    receipt = nil
    return
  receipt = view.startMarkdownRetirement()
  result = view.suspendMarkdownImpl()

proc suspendMarkdownImpl(view: MarkdownView): MarkdownViewState =
  ## Release reconstructible document/view resources and return lightweight state.
  if view.isNil:
    return
  result = view.captureMarkdownViewState()
  inc view.xRestoreToken
  let invocation = view.xRestoreToken
  view.xSuspended = true
  view.cancelMarkdownTableResize()
  inc view.xMarkdownGeneration
  view.cancelMarkdownColors()
  view.cancelMarkdownRendering()
  view.detachMarkdownOwner()
  if view.xRestoreToken != invocation or not view.xSuspended:
    return
  view.xMarkdown = ""
  view.xMarkdownRoot = nil
  view.xStandaloneAstBytes = 0
  view.xMarkdownHeadingIdentifiers.setLen(0)
  view.xMarkdownRootHeadingIdentifiers.setLen(0)
  view.xMatterCodeIndices.clear()
  view.xMatterHighlights.setLen(0)
  view.xCollapsedMarkdownHeadings.clear()
  view.xKnownMarkdownHeadings.clear()
  view.xImageCache.clear()
  view.xPendingUrlAssets.clear()
  view.xPendingRestoredState = default(MarkdownViewState)
  view.xPendingRestoreGeneration = 0
  view.applyMarkdownDocument(MarkdownDocument(storage: newTextStorage()))
  emit view.markdownRetainedCostDidChange()

proc suspendMarkdown*(view: MarkdownView): MarkdownViewState =
  ## Suspend and internally retain any worker retirement until acknowledgement.
  var receipt: MarkdownRetirement
  view.suspendMarkdown(receipt)

proc restoreMarkdownState(view: MarkdownView, state: MarkdownViewState) =
  inc view.xRestoreToken
  view.xPendingRestoredState = state
  view.xPendingRestoreGeneration = view.xMarkdownGeneration
  if not state.hasState:
    return
  var weakView: BackRef[MarkdownView]
  weakView.set(view, view.xOwnerBackRefs)
  let
    generation = view.xPendingRestoreGeneration
    token = view.xRestoreToken
    ownerId = view.xDocumentOwner.markdownOwnerId()
  scheduleMainThreadWork(
    proc(): bool =
      let current = weakView.target()
      template valid(): bool =
        not current.isNil and not current.xSuspended and
          current.xPendingRestoreGeneration == generation and
          current.xMarkdownGeneration == generation and current.xRestoreToken == token and
          current.xDocumentOwner.markdownOwnerId() == ownerId

      if not valid():
        return false
      if current.xMarkdownParseError.len > 0:
        current.xPendingRestoreGeneration = 0
        current.xPendingRestoredState = default(MarkdownViewState)
        return false
      if current.xMarkdownRootGeneration != generation or current.isMarkdownRendering():
        return true
      current.layoutSubtreeIfNeeded()
      if not valid():
        return false
      if current.isMarkdownLayoutPending():
        return true
      let selection = current.xPendingRestoredState.selection
      current.textView().selectedRange = selection
      if not valid():
        return false
      let offset = current.xPendingRestoredState.scrollOffset
      current.scrollView().scrollTo(offset)
      if not valid():
        return false
      current.xPendingRestoredState = default(MarkdownViewState)
      current.xPendingRestoreGeneration = 0
      emit current.markdownRetainedCostDidChange()
      false
  )

proc applyMarkdownFolds(view: MarkdownView, state: MarkdownViewState) =
  view.xCollapsedMarkdownHeadings.clear()
  view.xKnownMarkdownHeadings.clear()
  view.xMarkdownHeadingIdentifiers = state.headingIdentifiers
  if state.hasState:
    for id in state.collapsedHeadingIds:
      view.xCollapsedMarkdownHeadings.incl id
    for id in state.knownHeadingIds:
      view.xKnownMarkdownHeadings.incl id

proc resumeMarkdown*(
    view: MarkdownView, owner: MarkdownDocumentOwner, state: MarkdownViewState
): bool =
  ## Resume a compatible document and restore state after its matching layout.
  if not view.canAdoptMarkdownDocument(owner):
    return
  inc view.xRestoreToken
  let invocation = view.xRestoreToken
  let headingIdsChanged = view.xMarkdownHeadingIdentifiers != state.headingIdentifiers
  view.applyMarkdownFolds(state)
  let wasAttached = view.xDocumentOwner == owner
  if not view.attachMarkdownDocument(owner, true):
    return
  if view.xRestoreToken != invocation or view.xDocumentOwner != owner or view.xSuspended:
    return
  if wasAttached and (state.hasState or headingIdsChanged):
    view.xMarkdownRootHeadingIdentifiers = view.xMarkdownHeadingIdentifiers
    view.renderCurrentMarkdownDocument()
    if view.xRestoreToken != invocation or view.xDocumentOwner != owner or
        view.xSuspended:
      return
  view.restoreMarkdownState(state)
  true

proc detachMarkdownOwnerPreservingSource(view: MarkdownView) =
  if not view.xDocumentOwner.isNil:
    view.xMarkdown = view.xDocumentOwner.xSource
    view.detachMarkdownOwner()

proc headingsToggleOnClick*(view: MarkdownView): bool =
  ## Whether heading text participates in the section disclosure click target.
  view.xHeadingsToggleOnClick

proc `headingsToggleOnClick=`*(view: MarkdownView, enabled: bool) =
  ## Extend disclosure buttons over heading text; disabled by default.
  if view.xHeadingsToggleOnClick == enabled:
    return
  view.xHeadingsToggleOnClick = enabled
  view.textView().needsLayout = true
  view.needsDisplay = true

proc updateMarkdown*(
    view: MarkdownView,
    source: string,
    headingIdentifiers: openArray[string] = [],
    preserveHeadingState = false,
    initiallyCollapsedHeadings: openArray[string] = [],
) =
  ## Schedules a parse and atomically replaces the document when it completes.
  ## Supply unique, nonempty identifiers in top-level heading order to retain
  ## section state across reordered or renamed headings. Unspecified headings
  ## use block positions. State is cleared unless `preserveHeadingState` is true.
  ## Identical source and identifiers leave the current document unchanged.
  ## `initiallyCollapsedHeadings` supplies defaults for previously unseen explicit
  ## heading identifiers. Preserved state includes headings temporarily filtered out.
  let identifiers = @headingIdentifiers
  if not view.xSuspended and view.markdownSource() == source and
      view.xMarkdownHeadingIdentifiers == identifiers:
    return
  inc view.xRestoreToken
  let invocation = view.xRestoreToken
  view.xSuspended = false
  view.detachMarkdownOwner()
  if view.xRestoreToken != invocation:
    return
  view.xPendingUrlAssets.clear()
  if not preserveHeadingState:
    view.xCollapsedMarkdownHeadings.clear()
    view.xKnownMarkdownHeadings.clear()
  for identifier in initiallyCollapsedHeadings:
    if identifier.len > 0 and identifier notin view.xKnownMarkdownHeadings:
      view.xCollapsedMarkdownHeadings.incl identifier
  for identifier in identifiers:
    if identifier.len > 0:
      view.xKnownMarkdownHeadings.incl identifier
  view.xPendingMarkdownHeadingSelection.setLen(0)
  view.xMarkdownHeadingIdentifiers = identifiers
  view.xMarkdown = source
  view.scheduleMarkdownParse()

proc resumeMarkdown*(
    view: MarkdownView, source: sink string, state: MarkdownViewState
): bool =
  ## Resume a standalone document, including custom parser/highlighter views.
  if view.isNil:
    return
  inc view.xRestoreToken
  let invocation = view.xRestoreToken
  view.detachMarkdownOwnerPreservingSource()
  if view.xRestoreToken != invocation or not view.xDocumentOwner.isNil:
    return
  let sameSource = not view.xSuspended and view.markdownSource() == source
  let headingIdsChanged = view.xMarkdownHeadingIdentifiers != state.headingIdentifiers
  view.applyMarkdownFolds(state)
  view.updateMarkdown(source, state.headingIdentifiers, preserveHeadingState = true)
  let expected = invocation + (if sameSource: 0'u64 else: 1'u64)
  if view.xRestoreToken != expected or not view.xDocumentOwner.isNil or view.xSuspended:
    return
  if sameSource and (state.hasState or headingIdsChanged):
    view.xMarkdownRootHeadingIdentifiers = view.xMarkdownHeadingIdentifiers
    view.renderCurrentMarkdownDocument()
    if view.xRestoreToken != expected or not view.xDocumentOwner.isNil or view.xSuspended:
      return
  view.restoreMarkdownState(state)
  true

proc `markdown=`*(view: MarkdownView, source: string) =
  ## Replaces the document, resetting section state when the source changes.
  view.updateMarkdown(source)

proc imageBasePath*(view: MarkdownView): string =
  ## Returns the directory used to resolve relative local image destinations.
  view.xImageBasePath

proc `imageBasePath=`*(view: MarkdownView, basePath: string) =
  ## Changes the local image directory and rerenders the current document.
  if view.xImageBasePath == basePath:
    return
  view.xImageBasePath = basePath
  view.xImageCache.clear()
  view.xPendingUrlAssets.clear()
  view.renderCurrentMarkdownDocument()

proc imageLoader*(view: MarkdownView): MarkdownImageLoader =
  ## Returns the optional application-provided image resolver.
  view.xImageLoader

proc `imageLoader=`*(view: MarkdownView, loader: MarkdownImageLoader) =
  ## Changes the image resolver and rerenders the current document.
  view.xImageLoader = loader
  view.xImageCache.clear()
  view.xPendingUrlAssets.clear()
  view.renderCurrentMarkdownDocument()

proc urlAssetLoader*(view: MarkdownView): UrlAssetLoader =
  ## Returns the optional application-owned loader used for HTTP(S) images.
  ##
  ## A nil value selects a lazy loader shared by Markdown views on this thread.
  view.xUrlAssetLoader

proc `urlAssetLoader=`*(view: MarkdownView, loader: UrlAssetLoader) =
  ## Changes the URL asset loader and rerenders remote images.
  ##
  ## The caller retains ownership and must close a non-nil `loader` after all
  ## views using it have finished.
  if view.xUrlAssetLoader == loader:
    return
  view.xUrlAssetLoader = loader
  view.xImageCache.clear()
  view.xPendingUrlAssets.clear()
  view.renderCurrentMarkdownDocument()

proc syntaxHighlighter*(view: MarkdownView): SyntaxHighlighter =
  ## Return the classifier used for fenced code blocks.
  view.xSyntaxHighlighter

proc matterGrammarSources*(view: MarkdownView): seq[MatterGrammarSource] =
  ## Return application grammars used by the background fenced-code classifier.
  view.xGrammarContext.sources

proc `matterGrammarSources=`*(view: MarkdownView, sources: seq[MatterGrammarSource]) =
  ## Replace application grammars and rehighlight the current Markdown document.
  if view.xGrammarContext.sources != sources:
    view.detachMarkdownOwnerPreservingSource()
    view.xGrammarContext = newMarkdownGrammarContext(sources)
    view.scheduleMarkdownParse()

proc `syntaxHighlighter=`*(view: MarkdownView, highlighter: SyntaxHighlighter) =
  ## Replace the classifier and rerender fenced code blocks.
  if not view.xDocumentOwner.isNil:
    if highlighter == SyntaxHighlighter(matterSyntaxHighlighter):
      return
    view.detachMarkdownOwnerPreservingSource()
  view.xSyntaxHighlighter = highlighter
  if highlighter == SyntaxHighlighter(matterSyntaxHighlighter):
    view.scheduleMarkdownParse()
  else:
    view.cancelMarkdownColors()
    view.xMatterCodeIndices.clear()
    view.xMatterHighlights.setLen(0)
    view.renderCurrentMarkdownDocument()
    view.finishMarkdownWork()

proc markdownStyle*(view: MarkdownView): MarkdownStyle =
  ## Returns a copy of the current document presentation.
  view.xMarkdownStyle

proc `markdownStyle=`*(view: MarkdownView, style: MarkdownStyle) =
  ## Applies `style` and incrementally rerenders the current source.
  if view.xMarkdownStyle == style:
    return
  let imageStyleChanged =
    view.xMarkdownStyle.maximumImageSize != style.maximumImageSize or
    view.xMarkdownStyle.bodyFontName != style.bodyFontName or
    view.xMarkdownStyle.bodyFontFace != style.bodyFontFace
  view.xMarkdownStyle = style
  if imageStyleChanged:
    view.xImageCache.clear()
  view.applyMarkdownStyle()
  view.renderCurrentMarkdownDocument()

proc applyContentTheme*(style: var MarkdownStyle, theme: ContentTheme) =
  ## Apply colors while preserving the reader's fonts and layout settings.
  let p = theme.palette
  style.backgroundColor = p.background.toColor()
  style.textColor = p.foreground.toColor()
  style.headingColor = p.functionName.toColor()
  style.strongColor = p.foreground.toColor()
  style.emphasisColor = p.keyword.toColor()
  style.linkColor = p.cyan.toColor()
  style.codeColor = p.stringLiteral.toColor()
  style.quoteColor = p.comment.toColor()
  style.mutedColor = p.comment.toColor()
  style.ruleColor = p.comment.toColor()
  style.codeBlockStyle.backgroundColor = p.background.toColor()
  style.codeBlockStyle.outlineColor = p.comment.toColor()
  for token in SyntaxTokenClass:
    style.syntaxTokenColors[token] = style.textColor
  style.syntaxTokenColors[stcKeyword] = p.keyword.toColor()
  style.syntaxTokenColors[stcIdentifier] = p.functionName.toColor()
  style.syntaxTokenColors[stcString] = p.stringLiteral.toColor()
  style.syntaxTokenColors[stcNumber] = p.yellow.toColor()
  style.syntaxTokenColors[stcComment] = p.comment.toColor()
  style.syntaxTokenColors[stcOperator] = p.cyan.toColor()
  style.syntaxTokenColors[stcPreprocessor] = p.keyword.toColor()

proc `contentTheme=`*(view: MarkdownView, theme: ContentTheme) =
  var style = view.markdownStyle()
  style.applyContentTheme(theme)
  view.markdownStyle = style

proc markdownConfig*(view: MarkdownView): MarkdownParserConfig =
  ## Returns the active parser configuration.
  view.xMarkdownConfig

proc `markdownConfig=`*(view: MarkdownView, config: MarkdownParserConfig) =
  ## Applies `config` and schedules the current source for reparsing.
  let resolved = config.resolvedConfig()
  if view.xMarkdownConfig == resolved:
    return
  view.detachMarkdownOwnerPreservingSource()
  view.xPendingUrlAssets.clear()
  view.xMarkdownConfig = resolved
  view.scheduleMarkdownParse()

proc initMarkdownViewFields*(
    view: MarkdownView,
    source = "",
    frame: Rect = AutoRect,
    style = initMarkdownStyle(),
    config: MarkdownParserConfig = nil,
    imageBasePath = "",
    imageLoader: MarkdownImageLoader = nil,
    urlAssetLoader: UrlAssetLoader = nil,
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
) =
  ## Initializes a custom `MarkdownView` subtype.
  ##
  ## HTTP(S) images use `urlAssetLoader`, or a lazy shared loader when it is nil.
  let textView = MarkdownTextView()
  textView.initTextViewFields()
  textView.markdownHeadingButtons = initTable[string, MarkdownHeadingDisclosureButton]()
  discard textView.withProtocol(MarkdownTextViewLayout)
  discard textView.withProtocol(MarkdownTextViewDrawing)
  initTextEditorFields(
    view, frame = frame, richText = true, wraps = true, textView = textView
  )
  textView.markdownView = view.unsafeWeakRef()
  textView.markdownCostOwner.set(view, view.xOwnerBackRefs)
  view.xMarkdownStyle = style
  view.xMarkdownConfig = config.resolvedConfig()
  view.xMarkdownRoot = markdownParser.Document()
  view.xMarkdownRootGeneration = 0
  view.xMarkdownParseWorkerThreadId = -1
  view.xImageBasePath = imageBasePath
  view.xImageLoader = imageLoader
  view.xUrlAssetLoader = urlAssetLoader
  view.xSyntaxHighlighter = syntaxHighlighter
  view.xGrammarContext = newMarkdownGrammarContext(@[])
  view.xImageCache = initTable[string, MarkdownImageAsset]()
  view.xPendingUrlAssets = initTable[string, UrlAssetHandle]()
  view.xCollapsedMarkdownHeadings = initHashSet[string]()
  view.xMarkdownTableColumnLimit = view.markdownTableColumnLimit()
  view.xMarkdown = source
  view.editable = false
  view.selectable = true
  view.allowsUndo = false
  view.scrollView().borderType = svbNoBorder
  discard view.withProtocol(MarkdownViewKeyEquivalents)
  discard view.withProto()
  view.connect(geometryDidChange, view, markdownViewGeometryDidChange)
  view.accessibilityLabel = "Markdown document"
  view.applyMarkdownStyle()
  view.applyMarkdownDocument(
    view.xMarkdownRoot.markdownDocument(style, syntaxHighlighter = syntaxHighlighter)
  )
  view.textView().layoutManager().usesBackgroundLayout = true
  textView.layoutManager().connect(
    layoutDidComplete, textView, markdownTextLayoutDidComplete
  )
  view.scheduleMarkdownParse()

proc newMarkdownView*(
    source = "",
    frame: Rect = AutoRect,
    style = initMarkdownStyle(),
    config: MarkdownParserConfig = nil,
    imageBasePath = "",
    imageLoader: MarkdownImageLoader = nil,
    urlAssetLoader: UrlAssetLoader = nil,
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
): MarkdownView =
  ## Creates a scrollable, selectable, read-only Markdown document view.
  ##
  ## Arrows and page keys scroll through the shared NimKit scroll-container
  ## behavior. j/k select visible headings and paragraphs; Enter toggles their
  ## section and preserves its heading selection after rendering.
  ##
  ## Built-in CommonMark and GFM configurations parse asynchronously on a
  ## shared Sigils pool worker. The owning application thread applies the AST
  ## incrementally between application frames, then swaps in the final document.
  ## Remote HTTP(S) images load asynchronously through `urlAssetLoader`. The
  ## default shared loader uses the executable name for its platform cache.
  result = MarkdownView()
  result.initMarkdownViewFields(
    source, frame, style, config, imageBasePath, imageLoader, urlAssetLoader,
    syntaxHighlighter,
  )
