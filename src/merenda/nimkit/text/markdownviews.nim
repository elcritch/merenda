## Native Markdown rendering for NimKit text views.
##
## CommonMark and GFM parsing runs on a Sigils pool worker, then the parsed
## `DocTree` moves back to the view's owning thread for incremental
## attributed-text construction between application frames. HTML image tags share the native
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

from figdraw import
  FontRef, SystemTypeface, Utf8Runes, arrangedGlyphs, bounding, len, pairs, `[]`
from figdraw/extras/systemfonts import findSystemFontFile, findSystemTypeface
from figdraw/extras/systemfonttypes import initSystemTypeface
from figdraw/common/fonttypes import FontVariation
from figdraw/common/typefaceinfos import parseTypefaceInfo
from pkg/vmath import x, y
from thetos/box import Box, box, isEmpty, sameBox, unsafeGet
import thetos/sharedptr

import sigils/[core, threadProxies, threads]
from sigils/scheduledselectors import ScheduledSend, cancel, sendAfter

import ../accessibility/accessibility
from ../app/windows import
  Window, firstResponder, makeFirstResponder, scheduleAfterNextRender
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
import ./documentrangegeometry
import ./textruneutils
import ./doctrees/[doctree, htmlparsing]
import ../view/views
import ./markdownhtmlimages
import ./markdownmedia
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

export markdownparsing.DocumentSyntax
export texteditors
export textstorage
export matterhighlighting
export syntaxhighlighting
export texttypes

const
  MarkdownUnderlayRenderSlot = initRenderSlotId(0x4d41524b'u32, 1)
  MarkdownGridSelectionRenderSlot = initRenderSlotId(0x4d41524b'u32, 2)
  MarkdownGridRulesRenderSlot = initRenderSlotId(0x4d41524b'u32, 3)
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
  MarkdownTableColumnGapScale = 1.6'f32
    ## Space between columns, in table font sizes; a rule sits in it.
  MarkdownTableRowPadding = 3.0'f32
  MarkdownTableViewportFraction = 0.9'f32
  MarkdownTableStripeAlpha = 0.20'f32
    ## Opacity of the rule color shading every other table body row.
  MarkdownHeadingDisclosureIndent = 24.0'f32
  MarkdownHeadingDisclosureSize = 16.0'f32
  MarkdownQuoteIndent = 16.0'f32 ## Margin added to each nested quote level.
  MarkdownDefinitionIndent = 20.0'f32 ## Margin added to each definition level.
  MarkdownDefinitionGuideFade = 0.7'f32
    ## Opacity of each definition guide relative to the one it is nested in.
  MarkdownQuoteBarWidth = 3.0'f32
  MarkdownCodeLanguageGap = 12.0'f32
    ## Space between a fitted code block's longest line and its language tag.
  MarkdownCodeBlockSpacing = 10.0'f32
    ## Points added to the blank line's font size beside a code block, so its
    ## panel does not crowd the text or panel next to it.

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

  MarkdownDialect* = enum ## The Markdown syntax a view parses.
    mddGitHub ## CommonMark plus tables, strikethrough and task lists.
    mddCommonMark ## CommonMark block and inline syntax.

  MarkdownParserConfig* = object ## How a view parses its source.
    inlineCodeLanguage*: InlineCodeLanguage ## Optional hint for inline snippets.
    dialect*: MarkdownDialect ## The Markdown syntax, when `syntax` is Markdown.
    syntax*: DocumentSyntax ## Markdown or HTML; Markdown is the zero value.

  MarkdownStyle* = object ## Complete value-style presentation for a document.
    backgroundColor*: Color ## Document paper color.
    textColor*: Color ## Normal paragraph and list text.
    headingColor*: Color ## Heading and table-header text.
    strongColor*: Color ## Strong inline emphasis.
    emphasisColor*: Color ## Regular inline emphasis.
    linkColor*: Color ## Linked text and image descriptions.
    mutedLinkPrefix*: string
      ## When set, matching actions use muted text without an underline.
      ## They retain the same native link metadata and activation behavior.
    codeColor*: Color ## Inline and fenced code text.
    quoteColor*: Color ## Block quote contents.
    quoteBackgroundColor*: Color ## Optional tint behind a block quote.
    definitionGuides*: bool
      ## Draw the quote bar beside each definition (`<dd>`) while keeping its
      ## text color, as threaded replies are shown.
    mutedColor*: Color ## Raw HTML, code-language labels, and small print.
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
    staticHeadings*: bool
      ## Keep heading typography and navigation without folding sections.
      ## Useful when independent messages share a single document.
    documentInsets*: EdgeInsets ## Scrollable text padding.
    listIndent*: int ## Spaces added for each nested list level.
    imagePrefix*: string ## Marker prepended to linked image alt text.
    thematicBreak*: string ## Native text used for horizontal rules.
    justifiesParagraphs*: bool
      ## Justify paragraph text with optimal (Knuth-Plass) line breaking.
      ## Headings, lists, tables, and code keep their natural alignment.

  MarkdownMediaKind = enum
    mmkImage
    mmkSvg
    mmkMermaid

  MarkdownImagePresentation = object
    range: TextRange
    image: ImageResource
    svgView: SvgView
    displaySize: Size
    deferredSource, deferredLabel: string
    deferredKind: MarkdownMediaKind
    attempted, failed: bool

  MarkdownRangeLayout = object
    layoutHash: int
    rect: Rect
    firstLineRect: Rect

  MarkdownQuotePresentation = object
    range: TextRange
    contentIndent: float32 ## Paragraph indent of the quoted text.
    opacity: float32 ## Applied to the bar color; 1 for quotes.

  MarkdownCodeSlice = object
    sourceRange: TextRange
    documentStart: int

  MarkdownCodeBlockPresentation = object
    range: TextRange
    storage: TextStorage
    language: string
    sourceSlices: seq[MarkdownCodeSlice]
    codeStart: int
    codeIndex: int
    codeAttributes: TextAttributes
    wraps: bool
    slices: seq[MarkdownCodeSlice]

  MarkdownCodeBlockScrollPresentation = object
    wraps, hasLocalCodeStyles: bool
    range: TextRange
    storage: TextStorage
    language: string
    languageWidth: float32
    languageLabel: MarkdownCodeLanguageLabel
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
    grid: MarkdownTableGridLayout

  MarkdownTableGridCell = object
    storage: TextStorage
    range: TextRange
    frame: Rect
    alignment: TextAlignment

  MarkdownTableGridRow = object
    frame: Rect
    firstCell: int
    header, shaded: bool

  MarkdownTableGridLayout = object
    size: Size
    cells: seq[MarkdownTableGridCell]
    rows: seq[MarkdownTableGridRow]
    dividers: seq[float32]
    ruleColor: Color

  MarkdownTableGridView = ref object of View
    layout: MarkdownTableGridLayout
    documentRange: TextRange
    cellViews: Table[int, TextView]

  MarkdownTableGridPresentation = object
    range: TextRange
    layout: MarkdownTableGridLayout
    view: MarkdownTableGridView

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

  MarkdownCodeLanguageLabel = ref object of View
    ## Faint language name in a code block's top-right corner. It lets
    ## clicks through to the code beneath it.
    language: string
    textStyle: TextStyle

  MarkdownHeadingControlPresentation = object
    heading: MarkdownHeadingPresentation
    button: MarkdownHeadingDisclosureButton

  MarkdownTextView = ref object of TextView
    markdownView: WeakRef[MarkdownView]
    markdownCostOwner: BackRef[MarkdownView]
    codeBlockStyle: MarkdownBlockStyle
    markdownImages: seq[MarkdownImagePresentation]
    markdownCodeBlocks: seq[MarkdownCodeBlockScrollPresentation]
    markdownCodeSource: TextSnapshot
    markdownTables: seq[MarkdownTableScrollPresentation]
    markdownTableGrids: seq[MarkdownTableGridPresentation]
    markdownHeadings: seq[MarkdownHeadingControlPresentation]
    markdownHeadingButtons: Table[string, MarkdownHeadingDisclosureButton]
    markdownQuotes: seq[MarkdownQuotePresentation]
    quoteBarColor, quoteBackgroundColor: Color
    codeLanguageStyle: TextStyle
    markdownEmbeddedViewport: Rect
    hasMarkdownEmbeddedViewport: bool
    hasDeferredMarkdownMedia, hasMarkdownSvgMedia: bool
    mountedMarkdownRanges: array[DocumentRangeKind, HashSet[int]]
    headingGeometry: Box[DocumentRangeIndex]
    markdownViewportLayoutPending: bool
    markdownEvictionRetryPending: bool

  MarkdownDocument = object
    storage: TextStorage
    rangeQueries: Box[DocumentRangeQueries]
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
    defersMedia: bool
    baseUrl: string ## Resolves relative link and image destinations.
    syntaxHighlighter: SyntaxHighlighter
    tree: MarkdownTree ## Code highlight indexes and Mermaid diagrams.
    highlightsCode: bool ## Whether code blocks use the tree's highlight indexes.
    cachedCodeSpans: proc(index: int): seq[SyntaxTokenSpan] {.closure.}
    tableColumnLimit: int
    laysOutTableCells: bool
    tableCharacterWidth: float32 ## Cached width of a table grid character.
    definitionDepth: int ## Definitions the builder's text is nested in.
    tables: seq[MarkdownTablePresentation]
    headings: seq[MarkdownHeadingPresentation]
    navigationItems: seq[MarkdownNavigationItem]
    quotes: seq[MarkdownQuotePresentation]
    sectionIdentifier: string
    headingIdentifier: string
    hasTables: bool
    smallPrint: bool
    scriptKind: DocKind
      ## `dkSuperscript` or `dkSubscript` while text is written in Unicode
      ## script characters, such as a footnote's number.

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

  DocFragment = object ## One chunk's part of a node.
    chunk: int ## The chunk's index in the tree.
    node: int

  DocBlock = object
    ## A block to render: an element whose fragments join the parts that
    ## continue in later chunks, or a run of loose inline siblings in one chunk.
    first: DocFragment
    rest: seq[DocFragment]
    inlineStop: int ## For an inline run, the index after its last sibling.

  MarkdownRenderJob = object
    generation: uint64
    rootGeneration: uint64
    root: MarkdownTree ## Retains the document while its cursor advances.
    blocks: seq[DocBlock]
    nextBlock: int
    builder: MarkdownBuilder
    replacement: MarkdownDocument
    preparedLayout: TextLayoutManager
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
    xConfig: MarkdownParserConfig
    xGrammarContext: MarkdownGrammarContext
    xRoot: MarkdownTree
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
    xMarkdownRoot: MarkdownTree
    xMarkdownRootGeneration: uint64
    xMarkdownCommittedGeneration: uint64
    xMarkdownFirstLayoutGeneration: uint64
    xMarkdownViewportGeneration: uint64
    xMarkdownViewportSnapshot: TextLayoutSnapshot
    xMarkdownLaidOutStorage: WeakRef[TextStorage]
    xSynchronousLayoutGeneration: uint64
    xPreserveLayoutGeneration: uint64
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
    xMarkdownCodePresentations: seq[MarkdownCodeBlockPresentation]
    xMarkdownCodePresentationIndices: seq[seq[int]]
    xActiveMarkdownHighlightGeneration: uint64
    xMarkdownHighlightStarted: bool
    xImageBasePath: string
    xBaseUrl: string
    xImageLoader: MarkdownImageLoader
    xUrlAssetLoader: UrlAssetLoader
    xImageCache: Table[string, MarkdownImageAsset]
    xPendingUrlAssets: Table[string, UrlAssetHandle]
    xDefersMedia: bool
    xMarkdownMediaWorker: AgentProxy[MarkdownMediaWorker]
    xMarkdownMediaStorage: WeakRef[TextStorage]
    xMarkdownMediaIndex: int
    xMarkdownMediaDownload: UrlAssetHandle
    xMarkdownMediaPreparing: bool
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
  MarkdownBackgroundReflowMinimumLength = 4_096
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

  ## Emitted once the current document's initial viewport has text geometry.
  ## For short documents this is emitted with markdownDidLayoutDocument.
  proc markdownDidLayoutFirstViewport*(view: MarkdownView) {.signal.}

  ## Emitted once the current document's complete primary text layout is ready.
  proc markdownDidLayoutDocument*(view: MarkdownView) {.signal.}

  ## Emitted if the current document's first layout fails.
  proc markdownDocumentLayoutDidFail*(view: MarkdownView, error: string) {.signal.}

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

protocol MarkdownCodeLanguageLabelDrawing of ViewDrawingProtocol:
  method draw(label: MarkdownCodeLanguageLabel, context: DrawContext) =
    context.addText(label.bounds(), label.language, label.textStyle, taRight)

protocol MarkdownCodeLanguageLabelHitTesting of ViewProtocol:
  method pointInside(label: MarkdownCodeLanguageLabel, point: Point): bool =
    discard label
    discard point
    false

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

const
  MarkdownPaperColor = color(0.965, 0.97, 0.98, 1.0)
  MarkdownTextColor = color(0.12, 0.14, 0.18, 1.0)
  CodeBlockShadeContrast = 1.09'f32
    ## Contrast between paper and a code block's fill: noticeable, but quieter
    ## than the text around it on light and dark papers alike.

func relativeLuminance(value: Color): float32 =
  func linear(channel: float32): float32 =
    (
      if channel <= 0.04045'f32:
        channel / 12.92'f32
      else:
        pow((channel + 0.055'f32) / 1.055'f32, 2.4'f32)
    )

  0.2126'f32 * linear(value.r) + 0.7152'f32 * linear(value.g) +
    0.0722'f32 * linear(value.b)

func contrastRatio(first, second: Color): float32 =
  let
    a = first.relativeLuminance()
    b = second.relativeLuminance()
  (max(a, b) + 0.05'f32) / (min(a, b) + 0.05'f32)

func blended(paper, text: Color, amount: float32): Color =
  color(
    paper.r + (text.r - paper.r) * amount,
    paper.g + (text.g - paper.g) * amount,
    paper.b + (text.b - paper.b) * amount,
    paper.a,
  )

func codeBlockShade*(paper, text: Color): Color =
  ## Returns a code-block fill that shades `paper` slightly toward `text`.
  ## The shade has the same small contrast against any paper, so code blocks
  ## stand out evenly in light and dark themes without a border.
  const MaximumBlend = 0.25'f32
  var low = 0.0'f32
  var high = MaximumBlend
  if contrastRatio(paper, paper.blended(text, high)) <= CodeBlockShadeContrast:
    return paper.blended(text, high)
  for _ in 0 ..< 16:
    let middle = (low + high) / 2.0'f32
    if contrastRatio(paper, paper.blended(text, middle)) < CodeBlockShadeContrast:
      low = middle
    else:
      high = middle
  paper.blended(text, high)

func initMarkdownBlockStyle*(): MarkdownBlockStyle =
  ## Returns the default light code-block panel: a subtly shaded fill with no
  ## border. Set `outlineWidth` to draw an `outlineColor` border.
  MarkdownBlockStyle(
    backgroundColor: codeBlockShade(MarkdownPaperColor, MarkdownTextColor),
    outlineColor: color(0.68, 0.72, 0.79, 1.0),
    outlineWidth: 0.0'f32,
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

var styledFaces {.threadvar.}: Table[string, SystemTypeface]

proc variableFontWeight(fontName: string, weight: float32): SystemTypeface =
  ## `fontName` set at `weight`, when it names a variable font whose weight
  ## axis reaches it. The font service lists no faces for some such fonts,
  ## such as the macOS monospaced system font.
  let path = findSystemFontFile([fontName])
  if path.len == 0:
    return
  try:
    for axis in parseTypefaceInfo(path, readFile(path)).variationAxes:
      if axis.tag == "wght" and axis.minValue <= weight and weight <= axis.maxValue:
        return initSystemTypeface(path, 0, [FontVariation(tag: "wght", value: weight)])
  except IOError, ValueError:
    discard

proc styledSystemFace(fontName, styledName, styleName: string): SystemTypeface =
  ## The installed `styleName` face, such as "Bold", of `fontName`'s family
  ## when no `styledName` file exists. A variable font such as the macOS
  ## system font keeps every weight in one file, so there is no
  ## `SFNS-Bold.ttf` to name and text set in it would stay regular.
  if styledName.len == 0:
    return
  if styledName in styledFaces:
    return styledFaces[styledName]
  if findSystemFontFile([styledName]).len == 0:
    let
      stem = fontName.splitFile().name
      # The font service names the macOS system font's faces "System Font".
      family = (if stem == "SFNS": "System Font" else: stem)
      face = findSystemTypeface([family & " " & styleName])
    if face.isSome:
      result = face.get()
    elif styleName == "Bold":
      result = fontName.variableFontWeight(700)
  styledFaces[styledName] = result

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
    backgroundColor: MarkdownPaperColor,
    textColor: MarkdownTextColor,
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
    strongFontFace:
      bodyFontName.styledSystemFace(bodyFontName.boldFontVariant(), "Bold"),
    codeFontName: codeFontName,
    emphasisCodeFontName: codeFontName.italicFontVariant(),
    strongCodeFontName: codeFontName.boldFontVariant(),
    # Without its own bold face, bold code falls back to the proportional
    # font, which breaks the columns of monospaced tables.
    strongCodeFontFace:
      codeFontName.styledSystemFace(codeFontName.boldFontVariant(), "Bold"),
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

proc initMarkdownParserConfig*(
    dialect = mddGitHub,
    syntax = dsMarkdown,
    inlineCodeLanguage: InlineCodeLanguage = nil,
): MarkdownParserConfig =
  ## Creates a parser configuration for `dialect`, or for HTML when `syntax`
  ## is `dsHtml`.
  MarkdownParserConfig(
    dialect: dialect, syntax: syntax, inlineCodeLanguage: inlineCodeLanguage
  )

func options(config: MarkdownParserConfig): MarkdownOptions =
  MarkdownOptions(
    gfm: config.dialect == mddGitHub, inlineCodeLanguage: config.inlineCodeLanguage
  )

proc parseDocumentTree(source: string, config: MarkdownParserConfig): DocTree =
  case config.syntax
  of dsMarkdown:
    parseMarkdownTree(source, config.options)
  of dsHtml:
    parseHtmlTree(source)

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
    config = initMarkdownParserConfig(),
    grammarSources: sink seq[MatterGrammarSource] = @[],
): MarkdownDocumentOwner =
  ## Create a UI-thread document identity for Markdown and Matter.
  result = MarkdownDocumentOwner(
    xId: nextMarkdownOwnerId.fetchAdd(1'u64, moRelaxed) + 1'u64,
    xSource: source,
    xConfig: config,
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
  for grid in textView.markdownTableGrids:
    payload.addTextPayloadBytes(grid.layout.rows.len * sizeof(MarkdownTableGridRow))
    payload.addTextPayloadBytes(grid.layout.cells.len * sizeof(MarkdownTableGridCell))
    for cell in grid.layout.cells:
      payload.addTextStoragePayload(cell.storage)
    if not grid.view.isNil:
      for cell in grid.view.cellViews.values:
        payload.addTextLayoutPayload(cell.layoutManager())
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
    textView.markdownTableGrids.len * sizeof(MarkdownTableGridPresentation)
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

proc markdownSvgFontResolver(
    style: MarkdownStyle, language = defaultLanguageTag()
): SvgFontResolver =
  let fontName = style.bodyFontName
  let fontFace = style.bodyFontFace
  result = proc(family: string, size: float32): FontRef =
    TextStyle(
      fontName: fontName, fontFace: fontFace, fontSize: size, language: language
    ).textFont()

proc markdownSvgResource(
    data: string, style: MarkdownStyle, language = defaultLanguageTag()
): SvgMtsdfResource =
  newSvgMtsdfResource(data, resolveFont = style.markdownSvgFontResolver(language))

proc bodyAttributes(style: MarkdownStyle): TextAttributes =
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

func codeLanguageTextStyle(style: MarkdownStyle): TextStyle =
  ## A small, faint caption so the language reads as a hint, not as code.
  result = TextStyle(
    color: style.mutedColor,
    fontName: style.codeFontName,
    fontFace: style.codeFontFace,
    fontSize: max(style.bodyFontSize - 3.0'f32, 8.0'f32),
  )
  result.color.a *= 0.55'f32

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
  result.link = url
  if style.mutedLinkPrefix.len > 0 and url.startsWith(style.mutedLinkPrefix):
    result.foregroundColor = style.mutedColor
  else:
    result.foregroundColor = style.linkColor
    result.underlineStyle = tldsSingle

func childBuilder(builder: MarkdownBuilder): MarkdownBuilder =
  ## An empty builder with the same style, loaders and highlighting.
  MarkdownBuilder(
    style: builder.style,
    imageLoader: builder.imageLoader,
    defersMedia: builder.defersMedia,
    baseUrl: builder.baseUrl,
    syntaxHighlighter: builder.syntaxHighlighter,
    tree: builder.tree,
    highlightsCode: builder.highlightsCode,
    cachedCodeSpans: builder.cachedCodeSpans,
    tableColumnLimit: builder.tableColumnLimit,
    laysOutTableCells: builder.laysOutTableCells,
    tableCharacterWidth: builder.tableCharacterWidth,
    definitionDepth: builder.definitionDepth,
  )

proc resolvedUrl(builder: MarkdownBuilder, url: string): string =
  (if builder.baseUrl.len == 0: url
  else: url.resolvedAgainst(builder.baseUrl))

proc add(builder: var MarkdownBuilder, value: string, attributes: TextAttributes) =
  let length = value.runeLen
  if length == 0:
    return
  let start = builder.runeLength
  builder.text.add value
  builder.runeLength += length
  let range = initTextRange(start, length)
  if builder.smallPrint:
    var small = attributes
    small.foregroundColor =
      mix(builder.style.textColor, builder.style.mutedColor, 0.6'f32)
    builder.runs.add(range, small)
  else:
    builder.runs.add(range, attributes)

func endsWithCodeBlock(builder: MarkdownBuilder): bool

proc addBlockBreak(
    builder: var MarkdownBuilder, attributes: TextAttributes, beforeCode = false
) =
  ## Separate two blocks with a blank line, taller beside a code block.
  if builder.text.len == 0:
    return
  var blankLine = attributes
  if beforeCode or builder.endsWithCodeBlock():
    blankLine.fontSize = max(attributes.fontSize, 1.0'f32) + MarkdownCodeBlockSpacing
  if builder.text.endsWith("\n"):
    # Trailing source newlines are inside a wrapped preformatted panel.
    # Leave a layout line outside it before drawing the next block.
    let afterPreformatted =
      builder.codeBlocks.len > 0 and builder.codeBlocks[^1].wraps and
      builder.codeBlocks[^1].range.maxIndex == builder.runeLength
    if afterPreformatted or not builder.text.endsWith("\n\n"):
      builder.add("\n", blankLine)
  else:
    # An empty line takes its height from the newline before it, so both
    # newlines grow. The line the first one ends keeps its own height.
    builder.add("\n", blankLine)
    builder.add("\n", blankLine)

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

proc addDeferredMedia(
    builder: var MarkdownBuilder,
    source, identifier, label: string,
    kind: MarkdownMediaKind,
    size: Size,
    attributes: TextAttributes,
) =
  let fitted = size.scaledDown(builder.style.maximumImageSize)
  let attachment = initTextAttachment(
    identifier = identifier,
    contentType = (if kind == mmkImage: "image/*" else: "image/svg+xml"),
    fileUrl = (if kind == mmkImage: source else: ""),
    size = (if kind == mmkImage: fitted else: svgPreviewSize(fitted)),
    metadata = [TextMetadataItem(key: "alt", value: label)],
  )
  builder.addImageAttachment(
    MarkdownImagePresentation(
      deferredSource: source, deferredKind: kind, deferredLabel: label
    ),
    attachment,
    attributes,
  )

proc renderSvgBlock(
    builder: var MarkdownBuilder,
    data, identifier, label: string,
    attributes: TextAttributes,
): bool =
  if builder.defersMedia:
    builder.addDeferredMedia(
      data, identifier, label, mmkSvg, initSize(640, 360), attributes
    )
    return true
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
) =
  ## Add an image attachment, or a link to the image showing `alt` when it
  ## cannot be loaded.
  let url = builder.resolvedUrl(url)
  builder.imageUrls.add(url)
  if builder.defersMedia and not url.isEmptyOrWhitespace():
    let placeholder = initSize(480, 270).resolvedImageSize(requestedSize)
    builder.addDeferredMedia(
      url, "markdown-image:" & url, alt, mmkImage, placeholder, attributes
    )
    return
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
    builder.add(alt, fallbackAttributes)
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

func endsWithCodeBlock(builder: MarkdownBuilder): bool =
  builder.codeBlocks.len > 0 and
    builder.codeBlocks[^1].range.maxIndex == builder.runeLength

func startsWithCodeBlock(builder: MarkdownBuilder): bool =
  builder.codeBlocks.len > 0 and builder.codeBlocks[0].range.location == 0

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

func tableAttributes(cell: MarkdownTableCell, index: int): TextAttributes =
  var low = 0
  var high = cell.runs.len
  while low < high:
    let middle = (low + high) div 2
    if cell.runs.rangeAt(middle).maxIndex <= index:
      low = middle + 1
    else:
      high = middle
  if low == cell.runs.len:
    return cell.paddingAttributes
  result = cell.runs[low].attributes
  # Columns are padded in monospaced characters. Keep inline text on the
  # same grid as the padding, even for small print and fallback scripts.
  # Attachments use their font size to reserve vertical space.
  if not result.hasAttachment:
    result.fontSize = cell.paddingAttributes.fontSize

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
  ## Fill the entire rendered table row, including its cell padding.
  result = attributes
  if background.a > 0.0'f32:
    result.lineBackgroundColor = background
    result.lineBackgroundUsesTextWidth = true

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

proc markdownTableCharacterWidth(style: MarkdownStyle): float32 =
  ## The width of one character of the table grid's monospaced font.
  let codeStyle = TextStyle(
    color: style.textColor,
    fontName: style.codeFontName,
    fontFace: style.codeFontFace,
    fontSize: max(style.bodyFontSize * MarkdownTableFontScale, 1.0'f32),
  )
  # Natural sizes include fixed overhead beyond the glyph advances, so measure
  # the per-character step between two runs instead of a single character.
  let
    short = textNaturalSize("M".repeat(10), codeStyle).width
    long = textNaturalSize("M".repeat(20), codeStyle).width
  max((long - short) / 10.0'f32, 1.0'f32)

proc tableWidthLimit(builder: var MarkdownBuilder): float32 =
  ## The widest a table may be, in points: the grid's column limit.
  if builder.tableCharacterWidth <= 0.0'f32:
    builder.tableCharacterWidth = builder.style.markdownTableCharacterWidth()
  let columns =
    if builder.tableColumnLimit > 0:
      builder.tableColumnLimit
    else:
      MarkdownTableDefaultColumnLimit
  float32(columns) * builder.tableCharacterWidth

func tabbedTableAttributes(
    builder: MarkdownBuilder, attributes: TextAttributes
): TextAttributes =
  ## Table text in the proportional body font, one unwrapped line per row.
  result = attributes
  result.fontName = builder.style.bodyFontName
  result.fontFace = builder.style.bodyFontFace
  result.fontSize = max(builder.style.bodyFontSize * MarkdownTableFontScale, 1.0'f32)
  result.paragraphStyle.lineBreakMode = tlbmClipping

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
    if tableAttributes.fontName == builder.style.codeFontName:
      result.fontName = builder.style.strongCodeFontName
      result.fontFace = builder.style.strongCodeFontFace
    else:
      result.fontName = builder.style.strongFontName
      result.fontFace = builder.style.strongFontFace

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

func measurementStyle(attributes: TextAttributes): TextStyle =
  TextStyle(
    color: attributes.foregroundColor,
    fontName: attributes.fontName,
    fontFace: attributes.fontFace,
    fontSize: max(attributes.fontSize, 1.0'f32),
    language: attributes.language,
  )

func text(cell: MarkdownTableCell, range: Slice[int]): string =
  for index in range:
    result.add $cell.content[index]

proc naturalWidth(cell: MarkdownTableCell, style: TextStyle): float32 =
  if cell.content.len == 0:
    return
  newTextStorage(cell.text(0 ..< cell.content.len), cell.runs).naturalTextWidth(style)

func fitsOneLine(cell: MarkdownTableCell): bool =
  ## Whether the cell is plain text on one line, which tab stops can place.
  if cell.images.len > 0:
    return false
  for value in cell.content:
    if value == Rune('\n'):
      return false
  true

proc layoutTableGrid(
    builder: var MarkdownBuilder,
    rows: seq[MarkdownTableRow],
    attributes: TextAttributes,
): bool =
  ## Measure columns in points, then measure each row at the fitted widths.
  var columnCount = 0
  for row in rows:
    columnCount = max(columnCount, row.cells.len)
    for cell in row.cells:
      if cell.images.len > 0:
        return false
  if columnCount == 0:
    return false

  let
    style = attributes.measurementStyle()
    gap = style.fontSize * MarkdownTableColumnGapScale
    gapWidth = gap * float32(columnCount - 1)
    available =
      builder.tableWidthLimit() - attributes.paragraphStyle.headIndent - gapWidth
  if available <= 0:
    return false
  var widths = newSeq[float32](columnCount)
  var grid = MarkdownTableGridLayout(ruleColor: builder.style.ruleColor)
  for row in rows:
    for index, cell in row.cells:
      let
        value = cell.text(0 ..< cell.content.len)
        storage = newTextStorage(value, cell.runs)
        alignment = (
          case cell.alignment
          of mtaLeft: taLeft
          of mtaCenter: taCenter
          of mtaRight: taRight
        )
      widths[index] = max(widths[index], ceil(storage.naturalTextWidth(style)) + 1)
      grid.cells.add MarkdownTableGridCell(storage: storage, alignment: alignment)

  var minimum, natural = 0.0'f32
  let minimumCellWidth = style.fontSize * 4
  for width in widths.mitems:
    width = max(width, style.fontSize)
    minimum += min(width, minimumCellWidth)
    natural += width
  if minimum > available:
    return false
  if natural > available:
    let proportion = (available - minimum) / (natural - minimum)
    for width in widths.mitems:
      let floor = min(width, minimumCellWidth)
      width = floor + (width - floor) * proportion
  var x = 0.0'f32
  for index, width in widths:
    x += width
    if index < widths.high:
      grid.dividers.add x + gap / 2
      x += gap
  grid.size.width = x

  var
    cellIndex, bodyRow = 0
    y = 0.0'f32
  let
    start = builder.runeLength
    lineHeight = textNaturalSize("", style).height
  for rowIndex, row in rows:
    if rowIndex > 0:
      builder.add("\n", attributes)
    var height = lineHeight
    x = 0
    for index in 0 ..< row.cells.len:
      let cell = addr grid.cells[cellIndex + index]
      let layout = textLayoutForMeasurement(
        rect(0, 0, widths[index], 100_000),
        cell.storage,
        style,
        cell.alignment,
        wrap = true,
      )
      let cellHeight = max(lineHeight, ceil(layout.bounding.y + layout.bounding.h))
      height = max(height, cellHeight)
      cell.frame = rect(x, y + MarkdownTableRowPadding, widths[index], cellHeight)
      x += widths[index] + gap
    height += 2 * MarkdownTableRowPadding
    grid.rows.add MarkdownTableGridRow(
      frame: rect(0, y, grid.size.width, height),
      firstCell: cellIndex,
      header: row.header,
      shaded: not row.header and bodyRow mod 2 == 1,
    )
    if not row.header:
      inc bodyRow
    # Reserve the height in the parent and keep the original cell text there
    # in reading order for find, copy, and selections across the document.
    var spacer = attributes
    spacer.fontSize = attributes.imageLineFontSize(height - MarkdownImageBlockSpacing)
    builder.add(" ", spacer)
    for index, cell in row.cells:
      if index > 0:
        builder.add("\t", attributes)
      let cellStart = builder.runeLength - start
      for runIndex in 0 ..< cell.runs.len:
        let range = cell.runs.rangeAt(runIndex)
        var cellAttributes = cell.runs[runIndex].attributes
        cellAttributes.paragraphStyle = attributes.paragraphStyle
        builder.add(
          cell.text(int(range.location) ..< range.maxIndex).replace('\n', ' '),
          cellAttributes,
        )
      grid.cells[cellIndex].range = initTextRange(cellStart, cell.content.len)
      inc cellIndex
    y += height
  grid.size.height = y
  builder.tables.add MarkdownTablePresentation(
    range: initTextRange(start, builder.runeLength - start), grid: move grid
  )
  builder.hasTables = true
  true

proc layoutTabbedTable(
    builder: var MarkdownBuilder,
    rows: seq[MarkdownTableRow],
    tableAttributes: TextAttributes,
): bool =
  ## Lay out each row as one line in the body font, placing columns with tab
  ## stops at measured positions. Returns false, adding nothing, when a cell
  ## needs more than one line or the table is wider than the width limit;
  ## the monospaced grid wraps and scrolls those.
  var columnCount = 0
  for row in rows:
    columnCount = max(columnCount, row.cells.len)
    for cell in row.cells:
      if not cell.fitsOneLine():
        return false
  if columnCount == 0:
    return false
  let
    style = tableAttributes.measurementStyle()
    gap = max(tableAttributes.fontSize, 1.0'f32) * MarkdownTableColumnGapScale
  var widths = newSeq[float32](columnCount)
  for row in rows:
    for index, cell in row.cells:
      widths[index] = max(widths[index], cell.naturalWidth(style))
  var tableWidth = gap * float32(columnCount - 1)
  for width in widths:
    tableWidth += width
  if tableWidth > builder.tableWidthLimit():
    return false

  # Stops are measured from the paragraph's edge, before its indent.
  let indent = tableAttributes.paragraphStyle.headIndent
  var starts = newSeq[float32](columnCount)
  var position = indent
  for index, width in widths:
    starts[index] = position
    position += width + gap
  let tableEnd = indent + tableWidth
  var
    separatorAttributes = tableAttributes
    stripeColor = builder.style.ruleColor
    bodyRowIndex = 0
  separatorAttributes.foregroundColor = builder.style.ruleColor
  stripeColor.a = MarkdownTableStripeAlpha
  let tableStart = builder.runeLength

  for rowIndex, row in rows:
    if rowIndex > 0:
      builder.add("\n", tableAttributes)
    let rowBackground =
      if not row.header and bodyRowIndex mod 2 == 1:
        stripeColor
      else:
        Color()
    if not row.header:
      inc bodyRowIndex
    var stops: seq[TextTabStop]
    for index, cell in row.cells:
      if index > 0:
        stops.add initTextTabStop(starts[index] - gap / 2, taCenter)
      case cell.alignment
      of mtaLeft:
        if index > 0:
          stops.add initTextTabStop(starts[index])
      of mtaCenter:
        stops.add initTextTabStop(starts[index] + widths[index] / 2, taCenter)
      of mtaRight:
        stops.add initTextTabStop(starts[index] + widths[index], taRight)
    # A last stop past the table's end carries the row's shading to its edge.
    stops.add initTextTabStop(tableEnd + 1)
    var rowAttributes = tableAttributes.withRowBackground(rowBackground)
    rowAttributes.paragraphStyle.tabStops = stops
    let rowSeparatorAttributes = block:
      var attributes = separatorAttributes.withRowBackground(rowBackground)
      attributes.paragraphStyle.tabStops = stops
      attributes
    for index, cell in row.cells:
      if index > 0:
        builder.add("\t", rowAttributes)
        builder.add("│", rowSeparatorAttributes)
      if index > 0 or cell.alignment != mtaLeft:
        builder.add("\t", rowAttributes)
      for runIndex in 0 ..< cell.runs.len:
        let range = cell.runs.rangeAt(runIndex)
        var attributes = cell.runs[runIndex].attributes.withRowBackground(rowBackground)
        attributes.paragraphStyle.tabStops = stops
        builder.add(cell.text(int(range.location) ..< range.maxIndex), attributes)
    builder.add("\t", rowAttributes)
    if row.header:
      builder.add("\n", tableAttributes)
      let ruleWidth = max(textNaturalSize("─".repeat(10), style).width / 10, 1.0'f32)
      builder.add(
        "─".repeat(max(int(round((tableEnd - indent) / ruleWidth)), 1)),
        separatorAttributes,
      )
  builder.tables.add MarkdownTablePresentation(
    range: initTextRange(tableStart, builder.runeLength - tableStart)
  )
  builder.hasTables = true
  true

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
      builder.addBlockBreak(attributes, beforeCode = rendered.startsWithCodeBlock())
    builder.add(rendered)
    wroteBlock = true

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
    opacity = 1.0'f32,
) =
  if quoted.runeLength == 0:
    return
  let start = builder.runeLength
  builder.add(move quoted)
  builder.quotes.add MarkdownQuotePresentation(
    range: initTextRange(start, builder.runeLength - start),
    contentIndent: quoteAttributes.paragraphStyle.headIndent,
    opacity: opacity,
  )

proc addHighlightedCode(
    builder: var MarkdownBuilder,
    source, language: string,
    attributes: TextAttributes,
    codeIndex: int,
    inlinePos = DocPos(),
) =
  if source.len == 0 or language.len == 0 or
      (builder.syntaxHighlighter.isNil and builder.cachedCodeSpans.isNil):
    builder.add(source, attributes)
    return

  var spans: seq[SyntaxTokenSpan]
  try:
    if not builder.cachedCodeSpans.isNil:
      if codeIndex >= 0:
        spans = builder.cachedCodeSpans(codeIndex)
      elif not builder.tree.isNil:
        spans = builder.tree.inlineHighlights.getOrDefault(inlinePos)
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
    wraps: bool,
) =
  ## Wrapped HTML blocks use the document layout. Markdown blocks can scroll
  ## sideways in their own view.
  var renderedCode = builder.childBuilder()
  var codeAttributes = renderedCode.style.codeAttributes(attributes)
  codeAttributes.backgroundColor = renderedCode.style.codeBlockStyle.backgroundColor
  # Indent the code by the panel's padding, so the panel's edge, not the code
  # inside it, lines up with the surrounding text.
  let inset = max(renderedCode.style.codeBlockStyle.padding.left, 0.0'f32)
  codeAttributes.paragraphStyle.firstLineHeadIndent += inset
  codeAttributes.paragraphStyle.headIndent += inset
  codeAttributes.paragraphStyle.lineBreakMode =
    (if wraps: tlbmCharWrapping else: tlbmClipping)
  let codeStart = renderedCode.runeLength
  renderedCode.addHighlightedCode(source, info, codeAttributes, codeIndex)
  if renderedCode.runeLength > 0:
    var presentation = MarkdownCodeBlockPresentation(
      range: initTextRange(0, renderedCode.runeLength),
      storage:
        if codeIndex >= 0:
          newTextStorage(renderedCode.text, codeAttributes)
        else:
          newTextStorage(renderedCode.text, renderedCode.runs),
      language: info,
      sourceSlices: @[
        MarkdownCodeSlice(
          sourceRange: initTextRange(0, renderedCode.runeLength), documentStart: 0
        )
      ],
      codeStart: codeStart,
      codeIndex: codeIndex,
      codeAttributes: codeAttributes,
      wraps: wraps,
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

iterator fragments(item: DocBlock): DocFragment =
  yield item.first
  for fragment in item.rest:
    yield fragment

proc addChildBlock(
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

proc rootBlocks(tree: DocTree): seq[DocBlock] =
  for chunkIndex in 0 ..< tree.len:
    var first = true
    for root in tree[chunkIndex].roots:
      result.addChildBlock(
        tree[chunkIndex], DocFragment(chunk: chunkIndex, node: root), first
      )
      first = false

proc childBlocks(tree: DocTree, item: DocBlock): seq[DocBlock] =
  ## The blocks inside an element, across every chunk it spans.
  var laterFragment = false
  for fragment in item.fragments:
    var first = true
    for child in tree[fragment.chunk].children(fragment.node):
      result.addChildBlock(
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

proc requestedImageSize(chunk: DocChunk, index: int): Size =
  ## The size an image's `width` and `height` attributes ask for.
  proc dimension(value: string): float32 =
    try:
      float32(parseFloat(value.strip().strip(leading = false, chars = {'p', 'x'})))
    except ValueError:
      0.0'f32

  initSize(
    chunk.attr(index, dakWidth).dimension(), chunk.attr(index, dakHeight).dimension()
  )

proc renderInline(
  builder: var MarkdownBuilder, chunk: DocChunk, index: int, attributes: TextAttributes
)

proc renderInlines(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    start, stop: int,
    attributes: TextAttributes,
) =
  ## Render the sibling nodes from `start` up to `stop`.
  var index = start
  while index < stop:
    builder.renderInline(chunk, index, attributes)
    index = chunk.subtreeEnd(index)

proc renderInlineChildren(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    index: int,
    attributes: TextAttributes,
) =
  builder.renderInlines(chunk, index + 1, chunk.subtreeEnd(index), attributes)

const
  SuperscriptCharacters = [
    ('0', "⁰"),
    ('1', "¹"),
    ('2', "²"),
    ('3', "³"),
    ('4', "⁴"),
    ('5', "⁵"),
    ('6', "⁶"),
    ('7', "⁷"),
    ('8', "⁸"),
    ('9', "⁹"),
    ('+', "⁺"),
    ('-', "⁻"),
    ('=', "⁼"),
    ('(', "⁽"),
    (')', "⁾"),
  ]
  SubscriptCharacters = [
    ('0', "₀"),
    ('1', "₁"),
    ('2', "₂"),
    ('3', "₃"),
    ('4', "₄"),
    ('5', "₅"),
    ('6', "₆"),
    ('7', "₇"),
    ('8', "₈"),
    ('9', "₉"),
    ('+', "₊"),
    ('-', "₋"),
    ('=', "₌"),
    ('(', "₍"),
    (')', "₎"),
  ]
  ScriptScale = 0.75'f32 ## Size of superscripts without script characters.
  SmallPrintScale = 0.875'f32

func scriptText(text: string, kind: DocKind): string =
  ## `text` in Unicode superscript or subscript characters, or empty when
  ## some character has none. Text never leaves the baseline, so footnote
  ## numbers and formulas such as H₂O need these characters to look raised
  ## or lowered.
  for ch in text.strip():
    var found = false
    for (plain, script) in (
      if kind == dkSuperscript: SuperscriptCharacters else: SubscriptCharacters
    ):
      if ch == plain:
        result.add script
        found = true
        break
    if not found:
      return ""

proc renderInline(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    index: int,
    attributes: TextAttributes,
) =
  let node = chunk[index]
  case node.kind
  of dkText:
    let text = chunk.text(node)
    if builder.scriptKind in {dkSuperscript, dkSubscript}:
      builder.add(text.scriptText(builder.scriptKind), attributes)
    else:
      builder.add(text, attributes)
  of dkSuperscript, dkSubscript:
    if builder.scriptKind notin {dkSuperscript, dkSubscript} and
        chunk.innerText(index).scriptText(node.kind).len > 0:
      builder.scriptKind = node.kind
      builder.renderInlineChildren(chunk, index, attributes)
      builder.scriptKind = dkUnknown
    else:
      var smaller = attributes
      smaller.fontSize = max(attributes.fontSize * ScriptScale, 1.0'f32)
      builder.renderInlineChildren(chunk, index, smaller)
  of dkSmall:
    let wasSmallPrint = builder.smallPrint
    builder.smallPrint = true
    var small = attributes
    small.fontSize = max(attributes.fontSize * SmallPrintScale, 1.0'f32)
    builder.renderInlineChildren(chunk, index, small)
    builder.smallPrint = wasSmallPrint
  of dkSoftBreak:
    builder.add(" ", attributes)
  of dkHardBreak:
    builder.add("\n", attributes)
  of dkCode, dkKeyboard:
    let
      code = builder.style.codeAttributes(attributes)
      language = chunk.inlineLanguage(index)
    if language.len > 0:
      builder.addHighlightedCode(
        chunk.text(chunk[index + 1]),
        language,
        code,
        -1,
        DocPos(chunk: chunk.id, node: uint32(index)),
      )
    else:
      builder.renderInlineChildren(chunk, index, code)
  of dkStrike:
    var strikeAttributes = attributes
    strikeAttributes.strikethroughStyle = tldsSingle
    builder.renderInlineChildren(chunk, index, strikeAttributes)
  of dkInsert:
    var insertAttributes = attributes
    insertAttributes.underlineStyle = tldsSingle
    builder.renderInlineChildren(chunk, index, insertAttributes)
  of dkEmphasis, dkStrong:
    builder.renderInlineChildren(
      chunk,
      index,
      builder.style.emphasisAttributes(attributes, strong = node.kind == dkStrong),
    )
  of dkLink:
    builder.renderInlineChildren(
      chunk,
      index,
      builder.style.linkAttributes(
        attributes, builder.resolvedUrl(chunk.attr(index, dakHref))
      ),
    )
  of dkImage:
    builder.renderImage(
      chunk.attr(index, dakSrc),
      chunk.attr(index, dakAlt),
      chunk.attr(index, dakTitle),
      attributes,
      chunk.requestedImageSize(index),
    )
  of dkHtml:
    let html = chunk.innerText(index)
    if not builder.renderHtmlImages(html, attributes):
      builder.add(html, builder.style.mutedCodeAttributes(attributes))
  of dkThematicBreak:
    builder.addThematicBreak(attributes)
  else:
    if node.span > 1:
      builder.renderInlineChildren(chunk, index, attributes)
    else:
      builder.add(chunk.text(node), attributes)

proc renderParagraph(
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
  builder.renderInlines(
    chunk, start, stop, builder.style.paragraphAttributes(attributes)
  )
  builder.addParagraphNavigation(paragraphStart)

proc renderBlock(
  builder: var MarkdownBuilder,
  tree: DocTree,
  item: DocBlock,
  attributes: TextAttributes,
)

proc renderContainer(
    builder: var MarkdownBuilder,
    tree: DocTree,
    item: DocBlock,
    attributes: TextAttributes,
) =
  var wroteBlock = false
  for child in tree.childBlocks(item):
    var rendered = builder.childBuilder()
    rendered.sectionIdentifier = builder.sectionIdentifier
    rendered.renderBlock(tree, child, attributes)
    builder.addContainerBlock(rendered, attributes, wroteBlock)

proc renderList(
  builder: var MarkdownBuilder,
  tree: DocTree,
  list: DocBlock,
  depth: int,
  attributes: TextAttributes,
)

proc renderListItem(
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
  for child in tree.childBlocks(item):
    let kind = tree.kind(child)
    if kind == dkList:
      builder.addListItemSeparator(attributes)
      builder.renderList(tree, child, depth + 1, attributes)
    else:
      if kind == dkCodeBlock or builder.endsWithCodeBlock():
        builder.addBlockBreak(attributes, beforeCode = kind == dkCodeBlock)
        builder.add(continuation, itemAttributes)
      elif not first:
        builder.add("\n", attributes)
        builder.add(continuation, itemAttributes)
      builder.renderBlock(tree, child, itemAttributes)
    first = false

proc renderList(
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
  for child in tree.childBlocks(list):
    if tree.kind(child) != dkListItem:
      continue
    if not first:
      builder.addListItemSeparator(attributes)
    let marker =
      if ordered:
        $number & "."
      else:
        "•"
    builder.renderListItem(tree, child, marker, depth, attributes)
    inc number
    first = false

func tableAlignment(node: DocNode): MarkdownTableAlignment =
  case node.alignment
  of daCenter: mtaCenter
  of daRight: mtaRight
  else: mtaLeft

proc addTableRow(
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
    renderedCell.renderInlineChildren(chunk, cell, rowAttributes)
    builder.addTableCell(
      renderedRow, renderedCell, chunk[cell].tableAlignment(), rowAttributes
    )
  rows.add move renderedRow

proc renderTable(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    table: int,
    attributes: TextAttributes,
) =
  proc tableRows(
      builder: var MarkdownBuilder, tableAttributes: TextAttributes
  ): seq[MarkdownTableRow] =
    for section in chunk.children(table):
      case chunk[section].kind
      of dkTableHead, dkTableBody:
        for row in chunk.children(section):
          if chunk[row].kind == dkRow:
            builder.addTableRow(
              result, chunk, row, chunk[section].kind == dkTableHead, tableAttributes
            )
      of dkRow:
        builder.addTableRow(result, chunk, section, false, tableAttributes)
      else:
        discard

  let
    imageUrlCount = builder.imageUrls.len
    tabbedAttributes = builder.tabbedTableAttributes(attributes)
  if builder.laysOutTableCells:
    var cellAttributes = tabbedAttributes
    cellAttributes.paragraphStyle =
      initTextParagraphStyle(lineBreakMode = tlbmCharWrapping)
    if builder.layoutTableGrid(builder.tableRows(cellAttributes), tabbedAttributes):
      return
  elif builder.layoutTabbedTable(builder.tableRows(tabbedAttributes), tabbedAttributes):
    return
  # Render the cells again in the grid's monospaced font.
  builder.imageUrls.setLen(imageUrlCount)
  let tableAttributes = builder.tableTextAttributes(attributes)
  builder.layoutTable(builder.tableRows(tableAttributes), tableAttributes)

proc appendArticleBlocks(tree: DocTree, item: DocBlock, blocks: var seq[DocBlock]) =
  ## Division elements have no paint or paragraph style of their own.
  if tree.kind(item) == dkDivision:
    for child in tree.childBlocks(item):
      tree.appendArticleBlocks(child, blocks)
  else:
    blocks.add item

proc renderingBlocks(tree: DocTree, defersMedia: bool): seq[DocBlock] =
  result = tree.rootBlocks()
  if defersMedia:
    let roots = move result
    for root in roots:
      tree.appendArticleBlocks(root, result)

proc renderCodeBlockNode(
    builder: var MarkdownBuilder,
    chunk: DocChunk,
    index: int,
    attributes: TextAttributes,
) =
  let
    source = chunk.codeBlockSource(index)
    language = chunk.attr(index, dakLanguage)
    wraps = dfWrapPreformatted in chunk[index].flags
    position = DocPos(chunk: chunk.id, node: uint32(index))
  when MarkdownMermaidEnabled:
    if builder.defersMedia and language.cmpIgnoreCase("mermaid") == 0:
      builder.addDeferredMedia(
        source,
        "markdown-mermaid:" & $hash(source),
        "Mermaid diagram",
        mmkMermaid,
        initSize(640, 360),
        attributes,
      )
      return
    if not builder.tree.isNil:
      let svg = builder.tree.mermaidSvgs.getOrDefault(position)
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
    source,
    language,
    if builder.highlightsCode and not builder.tree.isNil:
      builder.tree.codeIndices.getOrDefault(position, -1)
    else:
      -1,
    attributes,
    wraps,
  )

proc renderBlock(
    builder: var MarkdownBuilder,
    tree: DocTree,
    item: DocBlock,
    attributes: TextAttributes,
) =
  let
    chunk = tree[item.first.chunk]
    index = item.first.node
  if item.inlineStop > 0:
    builder.renderParagraph(chunk, index, item.inlineStop, attributes)
    return
  let node = chunk[index]
  case node.kind
  of dkParagraph:
    builder.renderParagraph(chunk, index + 1, chunk.subtreeEnd(index), attributes)
  of dkHeading:
    let
      level = range[1 .. 6](clamp(int(node.extra), 1, 6))
      headingStart = builder.runeLength
      titleStart = builder.text.len
    builder.renderInlineChildren(
      chunk, index, builder.style.headingAttributes(attributes, level)
    )
    builder.addHeadingPresentation(level, headingStart, titleStart)
  of dkCodeBlock:
    builder.renderCodeBlockNode(chunk, index, attributes)
  of dkThematicBreak:
    builder.addThematicBreak(attributes)
  of dkBlockquote:
    let quoteAttributes = builder.style.quoteAttributes(attributes)
    var quoted = builder.childBuilder()
    quoted.sectionIdentifier = builder.sectionIdentifier
    quoted.renderContainer(tree, item, quoteAttributes)
    builder.addQuote(quoted, quoteAttributes)
  of dkDefinition:
    var indented = attributes
    indented.paragraphStyle.firstLineHeadIndent += MarkdownDefinitionIndent
    indented.paragraphStyle.headIndent += MarkdownDefinitionIndent
    if builder.style.definitionGuides:
      var guided = builder.childBuilder()
      guided.sectionIdentifier = builder.sectionIdentifier
      inc guided.definitionDepth
      guided.renderContainer(tree, item, indented)
      # Deeper guides are dimmer, so each level stands apart from its parent.
      builder.addQuote(
        guided,
        indented,
        pow(MarkdownDefinitionGuideFade, float32(builder.definitionDepth)),
      )
    else:
      builder.renderContainer(tree, item, indented)
  of dkList:
    builder.renderList(tree, item, 0, attributes)
  of dkTable:
    builder.renderTable(chunk, index, attributes)
  of dkHtmlBlock:
    let html = chunk.innerText(index).strip(chars = {'\n'})
    if not builder.renderHtmlImages(html, attributes):
      builder.add(html, builder.style.mutedCodeAttributes(attributes))
  of dkFrontMatter:
    discard
  else:
    builder.renderContainer(tree, item, attributes)

proc renderRootBlock(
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
  rendered.renderBlock(tree, item, attributes)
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
  for item in tree.rootBlocks():
    builder.renderRootBlock(tree, item, attributes, wroteBlock)
  builder.toMarkdownDocument()

proc markdownDocument(
    source: string,
    style = initMarkdownStyle(),
    config = initMarkdownParserConfig(),
    syntaxHighlighter: SyntaxHighlighter = matterSyntaxHighlighter,
): MarkdownDocument =
  parseDocumentTree(source, config).markdownDocument(style, syntaxHighlighter)

func defaultMarkdownSyntaxHighlighter*(): SyntaxHighlighter =
  ## Return the highlighter that enables the built-in Markdown worker path.
  matterSyntaxHighlighter

proc markdownTextStorage*(
    source: string,
    style = initMarkdownStyle(),
    config = initMarkdownParserConfig(),
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
): TextStorage =
  ## Parses `source` and returns native attributed text without creating a view.
  ## The default configuration parses GitHub Markdown; a configuration with
  ## `syntax = dsHtml` parses HTML.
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

proc codeBlockRect(
    textView: MarkdownTextView,
    presentation: MarkdownCodeBlockScrollPresentation,
    style: MarkdownBlockStyle,
): Rect =
  ## A block that fits its code leaves room on the right for its language tag.
  var content = presentation.rangeLayout.rect
  if not presentation.wraps and presentation.languageWidth > 0.0'f32 and
      not content.isEmpty:
    content = rect(
      content.origin,
      initSize(
        content.size.width + MarkdownCodeLanguageGap + presentation.languageWidth,
        content.size.height,
      ),
    )
  textView.codeBlockRect(content, style)

proc imageRect(
    textView: MarkdownTextView,
    presentation: MarkdownImagePresentation,
    mediaAnchor = Rect(),
): Rect =
  var anchor = mediaAnchor
  if anchor.isEmpty:
    for selectionRect in textView.selectionRects(presentation.range):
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

func bitmapImageRect(presentation: MarkdownImagePresentation, frame: Rect): Rect =
  if frame.isEmpty or presentation.deferredSource.len == 0:
    return frame
  let size = presentation.image.size().scaledDown(frame.size)
  rect(
    frame.minX + (frame.size.width - size.width) / 2,
    frame.minY + (frame.size.height - size.height) / 2,
    size.width,
    size.height,
  )

proc glyphTextIndexAtPoint(textView: TextView, point: Point): int =
  let
    manager = textView.layoutManager()
    glyph = manager.glyphIndexAtPoint(point)
  if glyph.isSome:
    let range = manager.textRangeForGlyphRange(initGlyphRange(glyph.get().toInt, 1))
    if range.length > 0:
      return int(range.location)
  -1

protocol MarkdownEmbeddedTextHitTesting of TextViewHitTestingProtocol:
  method tvAttributeIndexAtPoint(
      textView: TextView, point: Point, nearestIndex: int
  ): int =
    textView.glyphTextIndexAtPoint(point)

protocol MarkdownTextViewHitTesting of TextViewHitTestingProtocol:
  method tvAttributeIndexAtPoint(
      textView: MarkdownTextView, point: Point, nearestIndex: int
  ): int =
    # The image lives on the line occupied by a single space. That line can
    # resolve to the caret on either side of the space.
    for candidate in [nearestIndex, nearestIndex - 1]:
      let attachment = textView.attachmentAtIndex(candidate)
      if attachment.range.length == 0:
        continue
      for presentation in textView.markdownImages:
        if presentation.range != attachment.range:
          continue
        let frame =
          if not presentation.image.isNil:
            presentation.bitmapImageRect(textView.imageRect(presentation))
          elif not presentation.svgView.isNil and
            presentation.svgView.superviewBacklink() == textView:
            presentation.svgView.frame()
          else:
            Rect()
        if not frame.isEmpty and frame.contains(point):
          return int(attachment.range.location)
        break

    let index = textView.glyphTextIndexAtPoint(point)
    if index >= 0 and not textView.textStorage().attributesAt(index).hasAttachment:
      return index
    -1

func verticallyBuffered(source: Rect, screens = 1.0'f32): Rect =
  let padding = source.size.height * max(screens, 0.0'f32)
  rect(
    source.origin.x,
    source.origin.y - padding,
    source.size.width,
    source.size.height + padding * 2.0'f32,
  )

func rangeLayout(
    layout: DocumentRangeIndex, kind: DocumentRangeKind, index: int
): MarkdownRangeLayout =
  let geometry = layout.geometry[kind][index]
  MarkdownRangeLayout(
    layoutHash: int(layout.layoutHash),
    rect: geometry.rect,
    firstLineRect: geometry.firstLineRect,
  )

func quoteBarRect(presentation: MarkdownQuotePresentation, lines: Rect): Rect =
  if not lines.isEmpty:
    result = rect(
      lines.minX + presentation.contentIndent - MarkdownQuoteIndent,
      lines.minY,
      MarkdownQuoteBarWidth,
      lines.size.height,
    )

func codeVisibilityRect(bounds: Rect, style: MarkdownBlockStyle): Rect =
  bounds.inset(insets(-max(style.padding.bottom, 0), 0, -max(style.padding.top, 0), 0))

proc visibleMarkdownRanges(
    layout: DocumentRangeIndex, kind: DocumentRangeKind, visible: Rect
): seq[int] =
  result = layout.documentRangesInViewport(kind, visible)
  # The rendering and media queues follow source order.
  result.sort()

template updateMountedMarkdownRanges(
    textView: MarkdownTextView,
    kind: DocumentRangeKind,
    visibleIndices: seq[int],
    index: untyped,
    body: untyped,
) =
  block:
    var previous = move textView.mountedMarkdownRanges[kind]
    for index in visibleIndices:
      previous.excl index
      body
    for index in previous:
      body

proc configureMarkdownEmbeddedTextView(
    storage: TextStorage, backgroundColor: Color, accessibilityLabel: string
): tuple[scrollView: ScrollView, textView: TextView] =
  result.textView = newTextView()
  discard result.textView.withProtocol(MarkdownEmbeddedTextHitTesting)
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

proc embedMarkdownCodeStyles(textView: MarkdownTextView, index: int) =
  template embedded(): untyped =
    textView.markdownCodeBlocks[index]

  if embedded.hasLocalCodeStyles:
    return
  let view = textView.markdownCostOwner.target()
  if view.isNil:
    return
  let
    code {.cursor.} = view.xMarkdownCodePresentations[index]
    source = textView.textStorage()
  var ranges = newSeqOfCap[TextRange](code.slices.len)
  for slice in code.slices:
    ranges.add initTextRange(slice.documentStart, int(slice.sourceRange.length))
  if source.textSnapshot() == textView.markdownCodeSource:
    embedded.storage = embedded.storage.copyTextStorageWithStyleRanges(source, ranges)
    view.xMarkdownCodePresentations[index].storage = embedded.storage
  else:
    # A caller replaced document text through the public storage. The
    # presentation still uses its original code and cached token positions.
    template cachedHighlights(): untyped =
      (
        if view.xDocumentOwner.isNil: view.xMatterHighlights
        else: view.xDocumentOwner.xHighlights
      )

    if view.xMarkdownCommittedGeneration == view.xMarkdownRootGeneration and
        code.codeIndex < cachedHighlights.len:
      let spans {.cursor.} = cachedHighlights[code.codeIndex]
      var colors = newSeqOfCap[TextAttributeRun](spans.len)
      for span in spans:
        var attributes = code.codeAttributes
        attributes.foregroundColor =
          view.xMarkdownStyle.syntaxTokenColors[span.tokenClass]
        colors.add TextAttributeRun(range: span.range, attributes: attributes)
      embedded.storage.overlayAttributeRanges(colors)
  embedded.hasLocalCodeStyles = true

proc mountMarkdownCodeBlockView(textView: MarkdownTextView, index: int) =
  template presentation(): untyped =
    textView.markdownCodeBlocks[index]

  if not presentation.scrollView.isNil:
    return
  textView.embedMarkdownCodeStyles(index)
  let embedded = configureMarkdownEmbeddedTextView(
    presentation.storage, textView.codeBlockStyle.backgroundColor, "Markdown code block"
  )
  presentation.scrollView = embedded.scrollView
  presentation.textView = embedded.textView
  if presentation.hasSavedState:
    presentation.textView.selectedRanges = presentation.savedSelection
  presentation.scrollView.setHiddenFromLayout(true)
  textView.addSubview(presentation.scrollView)
  if not presentation.languageLabel.isNil:
    # Subviews draw in order, so the label must follow the code view.
    presentation.languageLabel.removeFromSuperview()
    textView.addSubview(presentation.languageLabel)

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
  presentation.textView.delegate = textView.delegate()
  if presentation.hasSavedState:
    presentation.textView.selectedRanges = presentation.savedSelection
  textView.addSubview(presentation.scrollView)

func rendersEntireDocument(textView: MarkdownTextView): bool =
  vipCapturesEntireSubtree in textView.xPrivProps

proc rendersEntireDocument*(view: MarkdownView): bool =
  ## Whether drawing and embedded views are retained for the whole document.
  MarkdownTextView(view.textView()).rendersEntireDocument()

proc `rendersEntireDocument=`*(view: MarkdownView, enabled: bool) =
  ## Make scrolling independent of viewport prefetch and eviction. This trades
  ## memory for retaining offscreen text, images, code blocks and table cells.
  ## Parsing and typesetting still run in the background.
  let textView = MarkdownTextView(view.textView())
  if textView.rendersEntireDocument() == enabled:
    return
  textView.setViewInternalProperty(vipCapturesEntireSubtree, enabled)
  textView.hasMarkdownEmbeddedViewport = false
  textView.setNeedsLayout()
  textView.setNeedsDisplaySubtree()

proc markdownLayoutRect(textView: MarkdownTextView): Rect =
  if textView.rendersEntireDocument():
    textView.bounds()
  else:
    textView.visibleRect().verticallyBuffered()

proc retryMarkdownEmbeddedEviction(textView: MarkdownTextView) =
  if textView.markdownEvictionRetryPending:
    return
  textView.markdownEvictionRetryPending = true
  scheduleMainThreadWork(
    proc(): bool =
      let
        visible = textView.markdownLayoutRect()
        codeRight =
          textView.bounds().maxX - max(textView.codeBlockStyle.outlineWidth, 0.0'f32)
      var waiting = false
      for index in textView.mountedMarkdownRanges[drkCode]:
        let item {.cursor.} = textView.markdownCodeBlocks[index]
        if not item.textView.isNil and (
          item.rangeLayout.rect.intersection(visible).isEmpty or
          item.rangeLayout.rect.maxX +
          max(textView.codeBlockStyle.padding.right, 0.0'f32) <= codeRight
        ) and item.textView.layoutManager().isBackgroundLayoutPending():
          waiting = true
      for index in textView.mountedMarkdownRanges[drkTable]:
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
    index: int,
    viewportRight: float32,
    rightPadding: float32,
) =
  template presentation(): untyped =
    textView.markdownCodeBlocks[index]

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
  textView.mountMarkdownCodeBlockView(index)
  let
    # The embedded copy indents its code like the parent, so its viewport
    # starts at the panel's edge rather than at the code.
    codeOrigin = initPoint(
      codeRect.origin.x - max(textView.codeBlockStyle.padding.left, 0.0'f32),
      codeRect.origin.y,
    )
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

proc layoutMarkdownCodeLanguage(
    textView: MarkdownTextView,
    presentation: var MarkdownCodeBlockScrollPresentation,
    bufferedVisible: Rect,
) =
  if presentation.language.len == 0:
    return
  let
    style = textView.codeBlockStyle
    blockRect = textView.codeBlockRect(presentation, style)
  if blockRect.isEmpty or blockRect.intersection(bufferedVisible).isEmpty:
    if not presentation.languageLabel.isNil:
      presentation.languageLabel.removeFromSuperview()
      presentation.languageLabel = nil
    return
  var label = presentation.languageLabel
  if label.isNil:
    label = MarkdownCodeLanguageLabel(language: presentation.language)
    label.initViewFields()
    discard label.withProtocol(MarkdownCodeLanguageLabelDrawing)
    discard label.withProtocol(MarkdownCodeLanguageLabelHitTesting)
    presentation.languageLabel = label
    textView.addSubview(label)
  if label.textStyle != textView.codeLanguageStyle:
    label.textStyle = textView.codeLanguageStyle
    label.needsDisplay = true
  let
    lineHeight = max(
      presentation.rangeLayout.firstLineRect.size.height,
      label.textStyle.fontSize * 1.4'f32,
    )
    padding = style.padding
  label.setFrameFromLayout(
    rect(
      blockRect.minX + max(padding.left, 0.0'f32),
      blockRect.minY + max(padding.top, 0.0'f32),
      max(
        blockRect.size.width - max(padding.left, 0.0'f32) - max(padding.right, 0.0'f32),
        0.0'f32,
      ),
      lineHeight,
    )
  )

proc layoutMarkdownCodeBlocks(
    textView: MarkdownTextView, layout: DocumentRangeIndex, bufferedVisible: Rect
) =
  let
    style = textView.codeBlockStyle
    viewportRight = textView.bounds().maxX - max(style.outlineWidth, 0.0'f32)
  if viewportRight <= 0.0'f32:
    return
  let visible =
    layout.visibleMarkdownRanges(drkCode, bufferedVisible.codeVisibilityRect(style))
  textView.updateMountedMarkdownRanges(drkCode, visible, index):
    template presentation(): untyped =
      textView.markdownCodeBlocks[index]

    presentation.rangeLayout = layout.rangeLayout(drkCode, index)
    if not presentation.wraps:
      if presentation.rangeLayout.rect.intersection(bufferedVisible).isEmpty:
        textView.evictMarkdownEmbedded(presentation)
      else:
        textView.layoutMarkdownCodeBlock(index, viewportRight, style.padding.right)
    textView.layoutMarkdownCodeLanguage(presentation, bufferedVisible)
    if not presentation.scrollView.isNil or not presentation.languageLabel.isNil:
      textView.mountedMarkdownRanges[drkCode].incl index

proc layoutMarkdownTables(
    textView: MarkdownTextView, layout: DocumentRangeIndex, bufferedVisible: Rect
) =
  let tableViewportRight = textView.bounds().maxX
  if tableViewportRight <= 0.0'f32:
    return
  let visible = layout.visibleMarkdownRanges(drkTable, bufferedVisible)
  textView.updateMountedMarkdownRanges(drkTable, visible, index):
    template presentation(): untyped =
      textView.markdownTables[index]

    presentation.rangeLayout = layout.rangeLayout(drkTable, index)
    let tableRect = presentation.rangeLayout.rect
    if tableRect.intersection(bufferedVisible).isEmpty:
      textView.evictMarkdownEmbedded(presentation)
    else:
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
    if not presentation.scrollView.isNil:
      textView.mountedMarkdownRanges[drkTable].incl index

func embeddedMarkdownRange(range, blockRange: TextRange): TextRange =
  let first = max(int(range.location), int(blockRange.location))
  let last = min(range.maxIndex, blockRange.maxIndex)
  if last > first:
    result = initTextRange(first - int(blockRange.location), last - first)

protocol MarkdownTableGridDrawing of ViewDrawingProtocol:
  method draw(grid: MarkdownTableGridView, context: DrawContext) =
    if context.beginRenderSlot(
      MarkdownGridRulesRenderSlot, grid.renderSlotRevision(MarkdownGridRulesRenderSlot)
    ):
      let rule = grid.layout.ruleColor
      var stripe = rule
      stripe.a *= MarkdownTableStripeAlpha
      for row in grid.layout.rows:
        if row.shaded:
          discard context.addRectangle(row.frame, stripe)
      for x in grid.layout.dividers:
        discard context.addRectangle(rect(x, 0, 1, grid.layout.size.height), rule)
      for row in grid.layout.rows:
        if row.header:
          discard context.addRectangle(
            rect(0, row.frame.maxY - 1, grid.layout.size.width, 1), rule
          )
    let revision = grid.renderSlotRevision(MarkdownGridSelectionRenderSlot)
    if not context.beginRenderSlot(MarkdownGridSelectionRenderSlot, revision):
      return
    let parent = MarkdownTextView(grid.superviewBacklink())
    if parent.isNil or parent.selectionDisplay() != tsdHighlight:
      return
    let tint = parent.selectionColor()
    for selected in parent.selectedRanges():
      let local = embeddedMarkdownRange(selected, grid.documentRange)
      if local.length == 0:
        continue
      for index, cellView in grid.cellViews.pairs:
        let range = embeddedMarkdownRange(local, grid.layout.cells[index].range)
        if range.length > 0:
          for band in cellView.selectionRects(range):
            let frame = cellView.rectToView(band, grid).intersection(cellView.frame())
            if not frame.isEmpty:
              discard context.addRectangle(frame, tint)

proc newMarkdownTableGridView(
    layout: MarkdownTableGridLayout, documentRange: TextRange
): MarkdownTableGridView =
  result = MarkdownTableGridView(layout: layout, documentRange: documentRange)
  result.initViewFields()
  result.clipsToBounds = true
  discard result.withProtocol(MarkdownTableGridDrawing)

proc layoutGridCells(
    grid: MarkdownTableGridView, visible: Rect, delegate: DynamicAgent
) =
  var
    rowIndex = grid.layout.rows.upperBound(
      visible.minY,
      proc(row: MarkdownTableGridRow, y: float32): int =
        cmp(row.frame.maxY, y),
    )
    offscreen: seq[int]
    changed = false
  for index, view in grid.cellViews.pairs:
    if grid.layout.cells[index].frame.intersection(visible).isEmpty and
        not view.isFocused:
      offscreen.add index
  for index in offscreen:
    grid.cellViews[index].removeFromSuperview()
    grid.cellViews.del index
    changed = true
  while not visible.isEmpty and rowIndex < grid.layout.rows.len and
      grid.layout.rows[rowIndex].frame.minY < visible.maxY:
    let
      first = grid.layout.rows[rowIndex].firstCell
      stop =
        if rowIndex < grid.layout.rows.high:
          grid.layout.rows[rowIndex + 1].firstCell
        else:
          grid.layout.cells.len
    for index in first ..< stop:
      let cell {.cursor.} = grid.layout.cells[index]
      if index in grid.cellViews or cell.frame.intersection(visible).isEmpty:
        continue
      let view = newTextView(frame = cell.frame)
      discard view.withProtocol(MarkdownEmbeddedTextHitTesting)
      view.textStorage = cell.storage
      view.textContainer = initTextContainer(
        size = cell.frame.size,
        widthTracksTextView = true,
        heightTracksTextView = true,
        wraps = true,
        lineBreakMode = tlbmCharWrapping,
      )
      view.alignment = cell.alignment
      view.editable = false
      view.delegate = delegate
      view.propagatesIntrinsicContentSizeChanges = false
      view.focusRingType = frtNone
      view.clipsToBounds = true
      grid.addSubview(view)
      grid.cellViews[index] = view
      changed = true
    inc rowIndex
  if changed:
    grid.setNeedsDisplayInRenderSlot(MarkdownGridSelectionRenderSlot)

proc layoutMarkdownTableGrids(
    textView: MarkdownTextView, layout: DocumentRangeIndex, bufferedVisible: Rect
) =
  let indices = layout.visibleMarkdownRanges(drkGrid, bufferedVisible)
  textView.updateMountedMarkdownRanges(drkGrid, indices, index):
    template item(): untyped =
      textView.markdownTableGrids[index]

    let line = layout.geometry[drkGrid][index].firstLineRect
    let frame = rect(line.origin, item.layout.size)
    if line.isEmpty or frame.intersection(bufferedVisible).isEmpty:
      if not item.view.isNil:
        item.view.setHiddenFromLayout(true)
        item.view.layoutGridCells(Rect(), textView.delegate())
        if item.view.cellViews.len > 0:
          textView.mountedMarkdownRanges[drkGrid].incl index
    else:
      if item.view.isNil:
        item.view = newMarkdownTableGridView(item.layout, item.range)
        textView.addSubview(item.view)
      item.view.setFrameFromLayout(frame)
      let visible = rect(
        initPoint(bufferedVisible.minX - frame.minX, bufferedVisible.minY - frame.minY),
        bufferedVisible.size,
      )
      item.view.layoutGridCells(visible, textView.delegate())
      item.view.setHiddenFromLayout(false)
      textView.mountedMarkdownRanges[drkGrid].incl index

proc layoutMarkdownHeadings(
    textView: MarkdownTextView, layout: Box[DocumentRangeIndex]
) =
  if textView.headingGeometry.sameBox(layout):
    return
  textView.headingGeometry = layout
  for index, presentation in textView.markdownHeadings.mpairs:
    let geometry = layout.unsafeGet().geometry[drkHeading][index]
    let lineRect = geometry.firstLineRect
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
          disclosureRect.union(geometry.rect)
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
  for grid in textView.markdownTableGrids:
    if not grid.view.isNil:
      grid.view.removeFromSuperview()
  textView.markdownTableGrids.setLen(0)

proc clearMarkdownCodeBlocks(textView: MarkdownTextView) =
  for presentation in textView.markdownCodeBlocks:
    if not presentation.scrollView.isNil:
      presentation.scrollView.removeFromSuperview()
    if not presentation.languageLabel.isNil:
      presentation.languageLabel.removeFromSuperview()
  textView.markdownCodeBlocks.setLen(0)
  textView.markdownCodeSource = nil

proc installMarkdownHeadings(
    textView: MarkdownTextView, headings: openArray[MarkdownHeadingPresentation]
) =
  textView.markdownHeadings.setLen(0)
  textView.headingGeometry = default(Box[DocumentRangeIndex])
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
    textView: MarkdownTextView,
    codeBlocks: openArray[MarkdownCodeBlockPresentation],
    source: TextSnapshot,
) =
  textView.clearMarkdownCodeBlocks()
  if codeBlocks.len > 0:
    textView.markdownCodeSource = source
  for codeBlock in codeBlocks:
    textView.markdownCodeBlocks.add MarkdownCodeBlockScrollPresentation(
      range: codeBlock.range,
      storage: codeBlock.storage,
      hasLocalCodeStyles: codeBlock.codeIndex < 0,
      wraps: codeBlock.wraps,
      language: codeBlock.language,
      languageWidth:
        if codeBlock.language.len > 0:
          codeBlock.language.wrappedTextSize(10_000, textView.codeLanguageStyle).width
        else:
          0.0'f32,
    )
  textView.hasMarkdownEmbeddedViewport = false
  textView.setNeedsLayout()

proc installMarkdownTables(
    textView: MarkdownTextView, tables: openArray[MarkdownTablePresentation]
) =
  textView.clearMarkdownTables()
  for table in tables:
    if table.grid.rows.len > 0:
      textView.markdownTableGrids.add MarkdownTableGridPresentation(
        range: table.range, layout: table.grid
      )
    elif table.overflowing:
      textView.markdownTables.add MarkdownTableScrollPresentation(
        range: table.range, storage: table.storage
      )
  textView.hasMarkdownEmbeddedViewport = false
  textView.setNeedsLayout()

when defined(merendaTests):
  proc markdownTableGridCellsForTest*(view: MarkdownView): seq[TextView] =
    for item in MarkdownTextView(view.textView()).markdownTableGrids:
      if not item.view.isNil:
        var indices: seq[int]
        for index in item.view.cellViews.keys:
          indices.add index
        indices.sort()
        for index in indices:
          result.add item.view.cellViews[index]

  proc markdownEmbeddedStoragesForTest*(
      view: MarkdownView
  ): tuple[code, tables: seq[TextStorage]] =
    for item in view.xMarkdownCodePresentations:
      result.code.add item.storage
    let textView = MarkdownTextView(view.textView())
    for item in textView.markdownTables:
      result.tables.add item.storage

  proc markdownCodeLanguageLabelsForTest*(
      view: MarkdownView
  ): seq[tuple[language: string, frame: Rect, color: Color, label: View]] =
    ## The code-block language tags currently laid out in the text view.
    for item in MarkdownTextView(view.textView()).markdownCodeBlocks:
      if not item.languageLabel.isNil:
        let label = item.languageLabel
        result.add (label.language, label.frame(), label.textStyle.color, View(label))

  proc markdownCodePanelsForTest*(view: MarkdownView): seq[Rect] =
    ## The shaded panels of the code blocks, resolved as drawing resolves them.
    let
      textView = MarkdownTextView(view.textView())
      ranges = textView.layoutManager().documentRangeIndex()
    if ranges.isEmpty:
      return
    for index, item in textView.markdownCodeBlocks.mpairs:
      item.rangeLayout = ranges.unsafeGet().rangeLayout(drkCode, index)
      result.add textView.codeBlockRect(item, textView.codeBlockStyle)

  proc markdownQuoteBarsForTest*(
      view: MarkdownView
  ): seq[tuple[range: TextRange, opacity: float32]] =
    ## The text ranges drawn with a quote bar, and the bar's opacity.
    for item in MarkdownTextView(view.textView()).markdownQuotes:
      result.add (item.range, item.opacity)

proc notifyMarkdownViewport(view: MarkdownView) =
  let generation = view.xMarkdownCommittedGeneration
  if generation != 0 and generation == view.xMarkdownGeneration and
      generation != view.xMarkdownViewportGeneration:
    view.xMarkdownViewportGeneration = generation
    emit view.markdownDidLayoutFirstViewport()

proc notifyMarkdownFirstLayout(view: MarkdownView) =
  let generation = view.xMarkdownCommittedGeneration
  if generation != 0 and generation == view.xMarkdownGeneration and
      generation != view.xMarkdownFirstLayoutGeneration and
      view.xMarkdownLaidOutStorage == view.textStorage().unsafeWeakRef():
    view.xMarkdownFirstLayoutGeneration = generation
    view.notifyMarkdownViewport()
    if generation == view.xMarkdownGeneration:
      emit view.markdownDidLayoutDocument()

proc markdownTextDidLayoutPrefix(
    textView: MarkdownTextView, snapshot: TextLayoutSnapshot
) {.slot.} =
  textView.setNeedsLayout()
  let view = textView.markdownCostOwner.target()
  if not view.isNil and view.xMarkdownCommittedGeneration == view.xMarkdownGeneration:
    view.xMarkdownViewportSnapshot = snapshot
    view.notifyMarkdownViewport()

proc restoreMarkdownViewportAnchor(
    view: MarkdownView, prefix, full: TextLayoutSnapshot
) =
  # A newly visible scroller can change the wrapping width after the prefix.
  let scroll = view.scrollView()
  let offset = scroll.contentOffset()
  if offset.y <= 0 or prefix.containerRect.size.width == full.containerRect.size.width:
    return
  for line in prefix.lineFragments:
    if line.fragmentRect.maxY > offset.y:
      let
        location = int(line.textRange.location)
        lineOffset = offset.y - line.fragmentRect.minY
        generation = view.xMarkdownGeneration
        storage = view.textStorage().unsafeWeakRef()
      scheduleMainThreadWork(
        proc(): bool =
          if generation == view.xMarkdownGeneration and
              storage == view.textStorage().unsafeWeakRef() and
              scroll.contentOffset() == offset:
            view.layoutSubtreeIfNeeded()
            let manager = view.textView().layoutManager()
            if manager.isBackgroundLayoutPending():
              return true
            for fragment in manager.layoutSnapshot().lineFragments:
              if int(fragment.textRange.location) >= location or
                  fragment.textRange.maxIndex > location:
                scroll.scrollTo(
                  initPoint(offset.x, fragment.fragmentRect.minY + lineOffset)
                )
                break
          false
      )
      break

proc markdownTextLayoutDidComplete(
    textView: MarkdownTextView, snapshot: TextLayoutSnapshot
) {.slot.} =
  textView.setNeedsLayout()
  let view = textView.markdownCostOwner.target()
  if not view.isNil:
    let prefix = move view.xMarkdownViewportSnapshot
    if prefix.lineFragments.len > 0 and
        view.xMarkdownCommittedGeneration == view.xMarkdownGeneration:
      view.restoreMarkdownViewportAnchor(prefix, snapshot)
    view.xMarkdownLaidOutStorage =
      textView.layoutManager().textStorage().unsafeWeakRef()
    view.notifyMarkdownFirstLayout()
    emit view.markdownRetainedCostDidChange()

proc markdownTextLayoutDidFail(textView: MarkdownTextView, error: string) {.slot.} =
  let view = textView.markdownCostOwner.target()
  if not view.isNil and view.xMarkdownCommittedGeneration != 0 and
      view.xMarkdownCommittedGeneration == view.xMarkdownGeneration and
      view.xMarkdownFirstLayoutGeneration != view.xMarkdownGeneration:
    emit view.markdownDocumentLayoutDidFail(error)

func containsRect(outer, inner: Rect): bool =
  inner.minX >= outer.minX and inner.maxX <= outer.maxX and inner.minY >= outer.minY and
    inner.maxY <= outer.maxY

proc loadVisibleMarkdownMedia(
  view: MarkdownView, layout: DocumentRangeIndex, visible: Rect
)

proc layoutMarkdownSvgViews(
    textView: MarkdownTextView, layout: DocumentRangeIndex, bufferedVisible: Rect
) =
  let visible = layout.visibleMarkdownRanges(drkMedia, bufferedVisible)
  textView.updateMountedMarkdownRanges(drkMedia, visible, index):
    let presentation {.cursor.} = textView.markdownImages[index]
    let preview = presentation.svgView
    if not preview.isNil:
      let frame =
        if not layout.geometry[drkMedia][index].lineBounds.intersection(bufferedVisible).isEmpty:
          textView.imageRect(presentation, layout.geometry[drkMedia][index].mediaAnchor)
        else:
          Rect()
      if frame.isEmpty:
        preview.removeFromSuperview()
      else:
        if preview.superviewBacklink() != textView:
          textView.addSubview(preview)
        preview.setFrameFromLayout(frame)
        textView.mountedMarkdownRanges[drkMedia].incl index

func hasVirtualMarkdownContent(textView: MarkdownTextView): bool =
  textView.markdownCodeBlocks.len > 0 or textView.markdownTables.len > 0 or
    textView.markdownTableGrids.len > 0 or textView.hasDeferredMarkdownMedia or
    textView.hasMarkdownSvgMedia

proc layoutMarkdownEmbeddedViews(
    textView: MarkdownTextView, layout: DocumentRangeIndex, bufferedVisible: Rect
) =
  textView.markdownEmbeddedViewport = bufferedVisible
  textView.hasMarkdownEmbeddedViewport = true
  if textView.hasVirtualMarkdownContent():
    textView.setCompositorContentCoverage(bufferedVisible)
  textView.layoutMarkdownCodeBlocks(layout, bufferedVisible)
  textView.layoutMarkdownTables(layout, bufferedVisible)
  textView.layoutMarkdownTableGrids(layout, bufferedVisible)
  if textView.hasMarkdownSvgMedia:
    textView.layoutMarkdownSvgViews(layout, bufferedVisible)
  if textView.hasDeferredMarkdownMedia and
      not textView.layoutManager().isBackgroundLayoutPending():
    let view = textView.markdownCostOwner.target()
    if not view.isNil:
      view.loadVisibleMarkdownMedia(layout, bufferedVisible)

const MarkdownPrefetchStep = 0.5'f32

proc needsMarkdownPrefetch(textView: MarkdownTextView, visible: Rect): bool =
  not visible.isEmpty and
    not textView.markdownEmbeddedViewport.containsRect(
      visible.verticallyBuffered(1.0'f32 - MarkdownPrefetchStep)
    )

proc markdownViewportGeometryDidChange(textView: MarkdownTextView) {.slot.} =
  if textView.rendersEntireDocument() or not textView.hasVirtualMarkdownContent():
    return
  let visible = textView.visibleRect()
  if visible.isEmpty:
    return
  # A jump can outrun a queued prefetch. Mount the destination on this layout.
  if not textView.hasMarkdownEmbeddedViewport or
      not textView.markdownEmbeddedViewport.containsRect(visible):
    textView.setNeedsLayout()
    return
  if textView.markdownViewportLayoutPending or
      not textView.needsMarkdownPrefetch(visible):
    return
  textView.markdownViewportLayoutPending = true
  proc prefetch(): bool =
    textView.markdownViewportLayoutPending = false
    if textView.rendersEntireDocument():
      return
    let current = textView.visibleRect()
    if not textView.hasMarkdownEmbeddedViewport or
        not textView.needsMarkdownPrefetch(current):
      return
    let manager = textView.layoutManager()
    if not manager.hasLayoutForCurrentStorage() or
        not textView.markdownEmbeddedViewport.containsRect(current):
      textView.setNeedsLayout()
      return
    # Advance one strip at a time, using the latest offset if input coalesced.
    var next = current.verticallyBuffered()
    let
      step = current.size.height * MarkdownPrefetchStep
      start = textView.markdownEmbeddedViewport.minY
    next.y = clamp(next.minY, start - step, start + step)
    let ranges = manager.documentRangeIndex()
    if not ranges.isEmpty:
      textView.layoutMarkdownEmbeddedViews(ranges.unsafeGet(), next)
      textView.layoutSubtreeIfNeeded()

  let owner = textView.window()
  if owner of Window:
    Window(owner).scheduleAfterNextRender(prefetch)
  else:
    scheduleMainThreadWork(prefetch)

proc markdownClipGeometryDidChange(view: MarkdownView) {.slot.} =
  # Embedded views may need mounting before the buffered text redraws.
  MarkdownTextView(view.textView()).markdownViewportGeometryDidChange()

protocol MarkdownTextViewLayout of ViewLayoutProtocol:
  method layoutSubviews(textView: MarkdownTextView) =
    if not textView.hasVirtualMarkdownContent() and textView.markdownHeadings.len == 0:
      return
    let manager = textView.layoutManager()
    let ranges = manager.documentRangeIndex()
    if ranges.isEmpty or not manager.hasLayoutForCurrentStorage():
      return
    textView.layoutMarkdownHeadings(ranges)
    var buffered = textView.markdownLayoutRect()
    # Adding a child can trigger layout again. Keep the same prefetch boundary.
    if not textView.rendersEntireDocument() and textView.hasMarkdownEmbeddedViewport and
        textView.markdownEmbeddedViewport.size == buffered.size and
        textView.markdownEmbeddedViewport.containsRect(textView.visibleRect()):
      buffered = textView.markdownEmbeddedViewport
    textView.layoutMarkdownEmbeddedViews(ranges.unsafeGet(), buffered)

protocol MarkdownTextViewDrawing of ViewDrawingProtocol:
  method drawUnderlay(textView: MarkdownTextView, context: DrawContext) =
    let
      manager = textView.layoutManager()
      revision = textView.renderSlotRevision(MarkdownUnderlayRenderSlot)
    manager.updateLayout()
    if context.beginRenderSlot(MarkdownUnderlayRenderSlot, revision):
      if not manager.hasLayoutForCurrentStorage():
        return
      let
        bufferedVisible = context.bufferedVisibleRect()
        ranges = manager.documentRangeIndex()
        style = textView.codeBlockStyle
      textView.markdownViewportGeometryDidChange()
      if ranges.isEmpty:
        TextView(textView).drawTextViewUnderlayInViewport(context)
        return
      let layout {.cursor.} = ranges.unsafeGet()
      if style.backgroundColor.a > 0.0'f32 or
          (style.outlineColor.a > 0.0'f32 and style.outlineWidth > 0.0'f32):
        var blockRects: seq[Rect]
        for index in layout.documentRangesInViewport(
          drkCode, bufferedVisible.codeVisibilityRect(style)
        ):
          template presentation(): untyped =
            textView.markdownCodeBlocks[index]

          presentation.rangeLayout = layout.rangeLayout(drkCode, index)
          let blockRect = textView.codeBlockRect(presentation, style)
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
      if textView.quoteBarColor.a > 0 or textView.quoteBackgroundColor.a > 0:
        for index in layout.visibleMarkdownRanges(drkQuote, bufferedVisible):
          let
            presentation {.cursor.} = textView.markdownQuotes[index]
            barRect =
              presentation.quoteBarRect(layout.geometry[drkQuote][index].lineBounds)
          if not barRect.isEmpty and not barRect.intersection(bufferedVisible).isEmpty:
            if textView.quoteBackgroundColor.a > 0:
              var tint = textView.quoteBackgroundColor
              tint.a *= presentation.opacity
              let
                left = max(barRect.minX - 6, 0)
                width = max(textView.bounds().size.width - 2 * left, 0)
                background =
                  rect(left, barRect.minY - 5, width, barRect.size.height + 10)
              discard context.addRenderRectangle(
                context.renderRectFor(background), fill(tint), cornerRadius = 9
              )
            var barColor = textView.quoteBarColor
            barColor.a *= presentation.opacity
            discard context.addRenderRectangle(
              context.renderRectFor(barRect),
              fill(barColor),
              cornerRadius = MarkdownQuoteBarWidth / 2.0'f32,
            )
      for index in layout.visibleMarkdownRanges(drkMedia, bufferedVisible):
        let presentation {.cursor.} = textView.markdownImages[index]
        if (
          not presentation.image.isNil or
          (presentation.deferredSource.len > 0 and presentation.svgView.isNil)
        ) and
            not layout.geometry[drkMedia][index].lineBounds.intersection(
              bufferedVisible
            ).isEmpty:
          let imageRect = textView.imageRect(
            presentation, layout.geometry[drkMedia][index].mediaAnchor
          )
          if not imageRect.isEmpty:
            if not presentation.image.isNil:
              discard context.addImage(
                presentation.bitmapImageRect(imageRect), presentation.image
              )
            else:
              discard context.addRenderRectangle(
                context.renderRectFor(imageRect),
                fill(color(0.5'f32, 0.5'f32, 0.5'f32, 0.12'f32)),
                cornerRadius = 4,
              )
              let owner = textView.markdownCostOwner.target()
              if presentation.failed and not owner.isNil and imageRect.size.width > 24 and
                  imageRect.size.height > 24:
                let style = owner.xMarkdownStyle
                let text =
                  if presentation.deferredKind == mmkMermaid:
                    presentation.deferredSource.runeSubStr(0, 360)
                  elif presentation.deferredLabel.len > 0:
                    presentation.deferredLabel.runeSubStr(0, 160)
                  else:
                    "Image unavailable"
                discard context.addText(
                  imageRect.inset(insets(8)),
                  text,
                  TextStyle(
                    color: style.textColor, fontName: style.codeFontName, fontSize: 12
                  ),
                )
    if manager.hasLayoutForCurrentStorage():
      var gridLines: seq[Rect]
      if textView.markdownTableGrids.len > 0:
        # A document selection or its color can change without remounting
        # cells. Refresh the child slots before the capture walks them.
        if context.cachedRenderSlotRevision(TextUnderlayRenderSlot) !=
            textView.renderSlotRevision(TextUnderlayRenderSlot):
          for index in textView.mountedMarkdownRanges[drkGrid]:
            textView.markdownTableGrids[index].view.markRenderSlotNeedsDisplay(
              MarkdownGridSelectionRenderSlot
            )
        let ranges = manager.documentRangeIndex()
        if not ranges.isEmpty:
          let layout {.cursor.} = ranges.unsafeGet()
          for index in layout.documentRangesInViewport(
            drkGrid, context.bufferedVisibleRect()
          ):
            gridLines.add layout.geometry[drkGrid][index].lineBounds
      if gridLines.len == 0:
        TextView(textView).drawTextViewUnderlayInViewport(context)
      else:
        TextView(textView).drawTextViewUnderlayWithSelectionFilter(
          context,
          1.0'f32,
          proc(band: Rect): bool =
            # Grid rows have a separate layout. The parent only reserves
            # their height and keeps the text in document order for copying.
            let centerY = band.minY + band.size.height / 2
            for lines in gridLines:
              if centerY >= lines.minY and centerY < lines.maxY:
                return false
            true,
        )

  method draw(textView: MarkdownTextView, context: DrawContext) =
    if textView.layoutManager().hasLayoutForCurrentStorage():
      if textView.markdownTableGrids.len == 0:
        TextView(textView).drawTextViewTextInViewport(context)
      else:
        let ranges = textView.layoutManager().documentRangeIndex()
        if ranges.isEmpty:
          TextView(textView).drawTextViewTextInViewport(context)
          return
        let visible = context.bufferedVisibleRect()
        let candidates = ranges.unsafeGet().visibleMarkdownRanges(drkGrid, visible)
        TextView(textView).drawTextViewTextInViewport(
          context,
          drawsRange = proc(range: TextRange): bool =
            for index in candidates:
              if textView.markdownTableGrids[index].range.rangesOverlap(range):
                return false
            true,
        )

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

proc documentRangeQueries(document: var MarkdownDocument): Box[DocumentRangeQueries] =
  if document.rangeQueries.isEmpty:
    var queries: DocumentRangeQueries
    for item in document.codeBlocks:
      queries[drkCode].add DocumentRange(range: item.range, fillsLine: item.wraps)
    for item in document.tables:
      if item.grid.rows.len > 0:
        queries[drkGrid].add DocumentRange(
          range: item.range, embeddedSize: item.grid.size
        )
      elif item.overflowing:
        queries[drkTable].add DocumentRange(range: item.range)
    for item in document.headings:
      queries[drkHeading].add DocumentRange(range: item.range)
    for item in document.quotes:
      queries[drkQuote].add DocumentRange(range: item.range)
    for item in document.images:
      queries[drkMedia].add DocumentRange(range: item.range)
    for group in queries:
      if group.len > 0:
        document.rangeQueries = box(move queries)
        break
  document.rangeQueries

proc applyMarkdownDocument(
    view: MarkdownView,
    document: sink MarkdownDocument,
    synchronousLayout = false,
    preparedLayout: TextLayoutManager = nil,
) =
  let
    textView = MarkdownTextView(view.textView())
    queries = document.documentRangeQueries()
  textView.codeBlockStyle = view.xMarkdownStyle.codeBlockStyle
  for image in textView.markdownImages:
    if not image.svgView.isNil:
      image.svgView.removeFromSuperview()
  textView.markdownImages = move document.images
  textView.hasDeferredMarkdownMedia = false
  textView.hasMarkdownSvgMedia = false
  for image in textView.markdownImages:
    textView.hasDeferredMarkdownMedia =
      textView.hasDeferredMarkdownMedia or image.deferredSource.len > 0
    textView.hasMarkdownSvgMedia =
      textView.hasMarkdownSvgMedia or not image.svgView.isNil
  for mounted in textView.mountedMarkdownRanges.mitems:
    mounted.clear()
  # A previous document can still own the coalesced transfer. Forget its
  # handle here so it cannot block media from the new document.
  view.xMarkdownMediaDownload = nil
  view.xMarkdownMediaStorage = default(WeakRef[TextStorage])
  view.xMarkdownLaidOutStorage = default(WeakRef[TextStorage])
  view.xMarkdownViewportSnapshot = default(TextLayoutSnapshot)
  textView.setNeedsLayout()
  textView.markdownQuotes = move document.quotes
  textView.quoteBarColor = view.xMarkdownStyle.ruleColor
  textView.quoteBackgroundColor = view.xMarkdownStyle.quoteBackgroundColor
  textView.codeLanguageStyle = view.xMarkdownStyle.codeLanguageTextStyle()
  view.xHasMarkdownTables = document.hasTables
  view.minimumWrappedDocumentWidth = 0.0'f32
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
  textView.installMarkdownCodeBlocks(
    view.xMarkdownCodePresentations, document.storage.textSnapshot()
  )
  textView.installMarkdownTables(document.tables)
  if textView.hasVirtualMarkdownContent():
    textView.setCompositorContentCoverage(Rect())
  else:
    textView.clearCompositorContentCoverage()
  textView.layoutManager().setDocumentRangeQueries(queries)
  let newDocument = view.xMarkdownCommittedGeneration != view.xMarkdownRootGeneration
  if not synchronousLayout and textView.layoutManager().usesBackgroundLayout() and
      document.storage.len > 0 and
      (newDocument or document.storage.len >= MarkdownBackgroundReflowMinimumLength):
    let viewportHeight =
      if newDocument and not textView.rendersEntireDocument() and
          not view.xPendingRestoredState.hasState and
          view.scrollView().contentOffset().y == 0:
        view.bounds().size.height * 1.25'f32
      else:
        0.0'f32
    textView.textStorage = document.storage
    if not textView.layoutManager().adoptPreparedLayout(preparedLayout):
      textView.layoutManager().requestBackgroundLayout(
        allowUncachedLayout = true, firstViewportHeight = viewportHeight
      )
    view.setNeedsLayout()
  else:
    view.textStorage = document.storage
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
  view.xMarkdownStyle.markdownTableCharacterWidth()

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

proc queueMarkdownMedia(
  view: MarkdownView, path, source, mediaType: string, mermaid: bool
)

proc markdownUrlAssetDidFinish(view: MarkdownView, handle: UrlAssetHandle) {.slot.} =
  if handle == view.xMarkdownMediaDownload:
    view.xMarkdownMediaDownload = nil
    if view.xMarkdownCommittedGeneration == view.xMarkdownGeneration and
        view.textStorage().unsafeWeakRef() == view.xMarkdownMediaStorage:
      if handle.succeeded():
        let loaded = handle.result()
        view.queueMarkdownMedia(loaded.path, "", loaded.mediaType, false)
      else:
        let textView = MarkdownTextView(view.textView())
        textView.markdownImages[view.xMarkdownMediaIndex].failed = true
        textView.markRenderSlotNeedsDisplay(
          MarkdownUnderlayRenderSlot, propagateAncestors = true
        )
        textView.setNeedsLayout()
    return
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

proc markdownMediaPrepared(
    view: MarkdownView, payload: SharedPtr[MarkdownMediaResult]
) {.slot.} =
  view.xMarkdownMediaPreparing = false
  var prepared = move payload[]
  let textView = MarkdownTextView(view.textView())
  let index = view.xMarkdownMediaIndex
  if view.xMarkdownCommittedGeneration == view.xMarkdownGeneration and
      view.textStorage().unsafeWeakRef() == view.xMarkdownMediaStorage and
      index < textView.markdownImages.len:
    template presentation(): untyped =
      textView.markdownImages[index]

    try:
      if prepared.failed:
        presentation.failed = true
      elif prepared.isSvg:
        let svg = installSvgMtsdfResource(
          move prepared.svg, view.xMarkdownStyle.markdownSvgFontResolver()
        )
        presentation.svgView =
          newSvgView(svg, accessibilityLabel = presentation.deferredLabel)
        textView.hasMarkdownSvgMedia = true
      else:
        presentation.image = newImageResourceFromPixels(prepared.pixels)
    except CatchableError:
      presentation.failed = true
    textView.markRenderSlotNeedsDisplay(
      MarkdownUnderlayRenderSlot, propagateAncestors = true
    )
    emit view.markdownRetainedCostDidChange()
  textView.setNeedsLayout()

proc queueMarkdownMedia(
    view: MarkdownView, path, source, mediaType: string, mermaid: bool
) =
  if view.xMarkdownMediaWorker.isNil:
    view.xMarkdownMediaWorker = newMarkdownMediaWorker()
    connectThreaded(
      view.xMarkdownMediaWorker,
      markdownMediaPrepared,
      view,
      MarkdownView.markdownMediaPrepared(),
    )
  view.xMarkdownMediaPreparing = true
  emit view.xMarkdownMediaWorker.prepareMarkdownMedia(
    path, source, mediaType, view.xMarkdownStyle.maximumImageSize, mermaid
  )

proc loadVisibleMarkdownMedia(
    view: MarkdownView, layout: DocumentRangeIndex, visible: Rect
) =
  if view.xSuspended or visible.isEmpty or view.xMarkdownMediaPreparing or
      not view.xMarkdownMediaDownload.isNil or
      view.xMarkdownCommittedGeneration != view.xMarkdownGeneration:
    return
  let textView = MarkdownTextView(view.textView())
  for index in layout.visibleMarkdownRanges(drkMedia, visible):
    template presentation(): untyped =
      textView.markdownImages[index]

    if presentation.deferredSource.len == 0 or presentation.attempted or
        layout.geometry[drkMedia][index].lineBounds.intersection(visible).isEmpty:
      continue
    presentation.attempted = true
    view.xMarkdownMediaStorage = view.textStorage().unsafeWeakRef()
    view.xMarkdownMediaIndex = index
    if presentation.deferredKind != mmkImage:
      view.queueMarkdownMedia(
        "", presentation.deferredSource, "", presentation.deferredKind == mmkMermaid
      )
      return
    try:
      if not view.xImageLoader.isNil:
        presentation.image = view.xImageLoader(presentation.deferredSource)
        if not presentation.image.isNil:
          textView.markRenderSlotNeedsDisplay(
            MarkdownUnderlayRenderSlot, propagateAncestors = true
          )
        continue
      let url = initUrl(presentation.deferredSource)
      let path = url.localFilePath(view.xImageBasePath)
      if path.len > 0 and path.fileExists():
        view.queueMarkdownMedia(path, "", url.mediaType(), false)
        return
      if url.isHttpUrl():
        let handle = view.resolvedUrlAssetLoader().load(url)
        if handle.succeeded():
          let loaded = handle.result()
          view.queueMarkdownMedia(loaded.path, "", loaded.mediaType, false)
          return
        if not handle.isFinished():
          view.xMarkdownMediaDownload = handle
          return
    except CatchableError:
      discard
    presentation.failed = true
    textView.markRenderSlotNeedsDisplay(
      MarkdownUnderlayRenderSlot, propagateAncestors = true
    )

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
  let textView = MarkdownTextView(view.textView())
  for index in view.xMarkdownCodePresentationIndices[codeIndex]:
    let presentation {.cursor.} = view.xMarkdownCodePresentations[index]
    let hasLocalStyles = textView.markdownCodeBlocks[index].hasLocalCodeStyles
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
      if hasLocalStyles:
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
    if hasLocalStyles:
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

  if not view.xMarkdownRenderJob.preparedLayout.isNil and
      view.xMarkdownRenderJob.preparedLayout.isBackgroundLayoutPending():
    return true
  var job = move view.xMarkdownRenderJob
  let chunkStarted = getMonoTime()
  view.configureMarkdownImageLoaders(job.builder)
  var processedBlocks = 0
  let tree {.cursor.} = job.root.document
  while job.nextBlock < job.blocks.len and processedBlocks < MarkdownRenderBlocksPerChunk:
    let child = job.blocks[job.nextBlock]
    inc job.nextBlock
    let
      blockIndex = job.blockIndex
      headingLevel =
        if tree.kind(child) == dkHeading:
          clamp(int(tree[child.first.chunk][child.first.node].extra), 1, 6)
        else:
          0
      headingIdentifier =
        if headingLevel > 0 and not job.builder.style.staticHeadings:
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
      job.builder.renderRootBlock(
        tree, child, job.attributes, job.wroteBlock, headingIdentifier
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
  if job.nextBlock < job.blocks.len:
    let chunkDuration = getMonoTime() - chunkStarted
    if chunkDuration > job.maximumChunkDuration:
      job.maximumChunkDuration = chunkDuration
    view.xMarkdownRenderJob = move job
    return true

  let
    rootGeneration = job.rootGeneration
    ownerId = view.xDocumentOwner.markdownOwnerId()
    synchronousLayout =
      rootGeneration != 0 and rootGeneration == view.xSynchronousLayoutGeneration
  if job.preparedLayout.isNil:
    job.replacement = toMarkdownDocument(move job.builder)
    let manager = view.textView().layoutManager()
    # Keep drawing the previous storage, including its embedded blocks, while
    # the shared worker pool shapes the replacement at the current width.
    if rootGeneration != 0 and rootGeneration == view.xPreserveLayoutGeneration and
        not synchronousLayout and view.xMarkdownCommittedGeneration != rootGeneration and
        view.textStorage().len > 0 and job.replacement.storage.len > 0 and
        manager.usesBackgroundLayout() and manager.hasLayoutForCurrentStorage() and
        manager.delegate().isNil and manager.textLayoutBackend() of FigDrawTextTypesetter:
      job.preparedLayout = newTextLayoutManager(
        job.replacement.storage,
        manager.textContainer(),
        manager.alignment(),
        manager.textStyle(),
      )
      job.preparedLayout.usesBackgroundLayout = true
      job.preparedLayout.setDocumentRangeQueries(job.replacement.documentRangeQueries())
      job.preparedLayout.requestBackgroundLayout(allowUncachedLayout = true)
      job.maximumChunkDuration =
        max(job.maximumChunkDuration, getMonoTime() - chunkStarted)
      view.xMarkdownRenderJob = move job
      return true
  if synchronousLayout:
    view.xSynchronousLayoutGeneration = 0
  view.xActiveMarkdownRenderGeneration = 0
  view.applyMarkdownDocument(
    move job.replacement, synchronousLayout, job.preparedLayout
  )
  if generation != view.xMarkdownRenderGeneration or view.xSuspended or
      rootGeneration != view.xMarkdownGeneration or
      view.xDocumentOwner.markdownOwnerId() != ownerId:
    return
  if rootGeneration == view.xMarkdownGeneration and not view.xSuspended:
    view.xMarkdownCommittedGeneration = rootGeneration
    view.notifyMarkdownFirstLayout()
    view.textView().setNeedsLayout()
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
    highlightsCode = false
    cachedCodeSpans: proc(index: int): seq[SyntaxTokenSpan] {.closure.}
  if highlighter == SyntaxHighlighter(matterSyntaxHighlighter):
    let weakView = view.unsafeWeakRef()
    highlighter = nil
    highlightsCode = true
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
    blocks: view.xMarkdownRoot.document.renderingBlocks(view.xDefersMedia),
    builder: MarkdownBuilder(
      style: view.xMarkdownStyle,
      baseUrl: view.xBaseUrl,
      syntaxHighlighter: highlighter,
      tree: view.xMarkdownRoot,
      defersMedia: view.xDefersMedia,
      laysOutTableCells: true,
      highlightsCode: highlightsCode,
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
    owner.xRoot = move parsed.tree
    owner.xAstBytes = markdownTreePayload(owner.xRoot)
    owner.xHighlightBytes = 0
    owner.xHighlights = newSeq[seq[SyntaxTokenSpan]](parsed.codeCount)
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
    owner.xGeneration, owner.xSource, owner.xConfig.syntax, owner.xConfig.options, true,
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
      view.xMarkdownRoot = move parseResult.tree
      view.xStandaloneAstBytes = markdownTreePayload(view.xMarkdownRoot)
      view.xMarkdownRootHeadingIdentifiers = view.xMarkdownHeadingIdentifiers
      view.xMatterHighlights.setLen(0)
      if view.xSyntaxHighlighter == SyntaxHighlighter(matterSyntaxHighlighter):
        view.xMatterHighlights = newSeq[seq[SyntaxTokenSpan]](parseResult.codeCount)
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
    view.xMarkdownConfig.syntax,
    view.xMarkdownConfig.options,
    view.xSyntaxHighlighter == SyntaxHighlighter(matterSyntaxHighlighter),
    not view.xDefersMedia,
    view.xGrammarContext.sources,
  )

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
  # Key equivalents reach this reader from descendants first. An embedded
  # search or text field keeps its editing keys for the caret.
  let owner = view.window()
  if owner of Window:
    let focused = Window(owner).firstResponder()
    if focused of TextView and focused != view.textView() and
        TextView(focused).editable():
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
  view.xMarkdownConfig == owner.xConfig and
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
  capture(view.xMarkdownRenderJob.preparedLayout)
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
  let textView = MarkdownTextView(view.textView())
  textView.headingGeometry = default(Box[DocumentRangeIndex])
  textView.needsLayout = true
  view.needsDisplay = true

proc updateMarkdown*(
    view: MarkdownView,
    source: string,
    headingIdentifiers: openArray[string] = [],
    preserveHeadingState = false,
    initiallyCollapsedHeadings: openArray[string] = [],
    preserveVisibleLayout = false,
) =
  ## Schedules a parse and atomically replaces the document when it completes.
  ## Supply unique, nonempty identifiers in top-level heading order to retain
  ## section state across reordered or renamed headings. Unspecified headings
  ## use block positions. State is cleared unless `preserveHeadingState` is true.
  ## Identical source and identifiers leave the current document unchanged.
  ## `initiallyCollapsedHeadings` supplies defaults for previously unseen explicit
  ## heading identifiers. Preserved state includes headings temporarily filtered out.
  ## With `preserveVisibleLayout`, keep the previous document visible while
  ## preparing replacement glyphs on the background pool for live updates.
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
  if preserveVisibleLayout:
    view.xPreserveLayoutGeneration = view.xMarkdownGeneration

proc resumeMarkdown*(
    view: MarkdownView,
    source: sink string,
    state: MarkdownViewState,
    synchronousLayout = false,
): bool =
  ## Resume a standalone document, including custom parser/highlighter views.
  ## `synchronousLayout` commits the replacement glyph layout with the document
  ## so a visible view never combines the old glyphs with new styling and guides.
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
  let rerender = sameSource and (state.hasState or headingIdsChanged)
  if not sameSource or rerender:
    view.xSynchronousLayoutGeneration =
      (if synchronousLayout: view.xMarkdownGeneration else: 0'u64)
  if rerender:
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

proc baseUrl*(view: MarkdownView): string =
  ## Returns the URL that relative link and image destinations resolve
  ## against. Empty leaves them unchanged.
  view.xBaseUrl

proc `defersMedia=`*(view: MarkdownView, enabled: bool) =
  ## Reserve space for media and prepare it as it approaches the viewport.
  if view.xDefersMedia != enabled:
    view.xDefersMedia = enabled
    view.xMarkdownMediaDownload = nil
    view.xMarkdownMediaStorage = default(WeakRef[TextStorage])
    if not view.xSuspended and view.markdownSource().len > 0:
      if view.xDocumentOwner.isNil:
        view.scheduleMarkdownParse()
      else:
        view.renderCurrentMarkdownDocument()

proc `baseUrl=`*(view: MarkdownView, url: string) =
  ## Changes the base URL for relative links and images and rerenders the
  ## current document.
  if view.xBaseUrl == url:
    return
  view.xBaseUrl = url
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

proc applyReaderColors(
    style: var MarkdownStyle,
    paper, text, heading, emphasis, link, code, muted, number: Color,
) =
  style.backgroundColor = paper
  style.textColor = text
  style.headingColor = heading
  style.strongColor = text
  style.emphasisColor = emphasis
  style.linkColor = link
  style.codeColor = code
  style.quoteColor = muted
  style.mutedColor = muted
  style.ruleColor = muted
  style.codeBlockStyle.backgroundColor = codeBlockShade(paper, text)
  style.codeBlockStyle.outlineColor = muted
  for token in SyntaxTokenClass:
    style.syntaxTokenColors[token] = text
  style.syntaxTokenColors[stcKeyword] = emphasis
  style.syntaxTokenColors[stcIdentifier] = heading
  style.syntaxTokenColors[stcString] = code
  style.syntaxTokenColors[stcNumber] = number
  style.syntaxTokenColors[stcComment] = muted
  style.syntaxTokenColors[stcOperator] = link
  style.syntaxTokenColors[stcPreprocessor] = emphasis

proc applyContentTheme*(style: var MarkdownStyle, theme: ContentTheme) =
  ## Apply colors while preserving the reader's fonts and layout settings.
  let p = theme.palette
  style.applyReaderColors(
    p.background.toColor(),
    p.foreground.toColor(),
    p.functionName.toColor(),
    p.keyword.toColor(),
    p.cyan.toColor(),
    p.stringLiteral.toColor(),
    p.comment.toColor(),
    p.yellow.toColor(),
  )

func readableOn(ink, paper: Color): Color =
  # Button accents can be too faint for small text. Move only as far toward
  # black or white as needed, retaining the theme's hue.
  result = paper.blended(ink, ink.a)
  if contrastRatio(result, paper) >= 4.5'f32:
    return
  let endpoint = (
    if paper.relativeLuminance() > 0.179'f32: color(0, 0, 0, 1)
    else: color(1, 1, 1, 1)
  )
  var low = 0.0'f32
  var high = 1.0'f32
  for _ in 0 ..< 12:
    let middle = (low + high) / 2
    if contrastRatio(result.blended(endpoint, middle), paper) < 4.5'f32:
      low = middle
    else:
      high = middle
  result = result.blended(endpoint, high)

proc applyAppearanceColors*(style: var MarkdownStyle, appearance: Appearance) =
  ## Use the interface palette for embedded Markdown, preserving typography.
  ## Themes may override --reader-text-color, --reader-link-color and
  ## --reader-code-color independently of text fields and button accents.
  let
    view = controlStyle(srView)
    fallback = appearance.resolveColor(view, StyleBackgroundColor, MarkdownPaperColor)
    background =
      appearance.resolveFill(view, fill(fallback), StyleBackgroundFill).centerColor()
    paper = color(background.r, background.g, background.b, 1)
    field = appearance.resolveTextFieldStyle(controlStyle(srTextField)).text.color
    text = appearance.colorToken("reader.text.color", field).readableOn(paper)
    blockFill = codeBlockShade(paper, text)
    accent = appearance.colorToken("accent", text)
    secondary = appearance.colorToken("accent.pressed", accent)
    link = appearance.colorToken("reader.link.color", accent).readableOn(blockFill)
    code = appearance.colorToken("reader.code.color", secondary).readableOn(blockFill)
    muted = paper.blended(text, 0.74'f32).readableOn(blockFill)
  style.applyReaderColors(
    paper, text, link, link, link, code, muted, accent.readableOn(blockFill)
  )
  style.quoteBackgroundColor = color(0, 0, 0, 0)

proc `contentTheme=`*(view: MarkdownView, theme: ContentTheme) =
  var style = view.markdownStyle()
  style.applyContentTheme(theme)
  view.markdownStyle = style

proc markdownConfig*(view: MarkdownView): MarkdownParserConfig =
  ## Returns the active parser configuration.
  view.xMarkdownConfig

proc `markdownConfig=`*(view: MarkdownView, config: MarkdownParserConfig) =
  ## Applies `config` and schedules the current source for reparsing.
  if view.xMarkdownConfig == config:
    return
  view.detachMarkdownOwnerPreservingSource()
  view.xPendingUrlAssets.clear()
  view.xMarkdownConfig = config
  view.scheduleMarkdownParse()

proc initMarkdownViewFields*(
    view: MarkdownView,
    source = "",
    frame: Rect = AutoRect,
    style = initMarkdownStyle(),
    config = initMarkdownParserConfig(),
    imageBasePath = "",
    imageLoader: MarkdownImageLoader = nil,
    urlAssetLoader: UrlAssetLoader = nil,
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
    baseUrl = "",
) =
  ## Initializes a custom `MarkdownView` subtype.
  ##
  ## HTTP(S) images use `urlAssetLoader`, or a lazy shared loader when it is nil.
  let textView = MarkdownTextView()
  textView.initTextViewFields()
  textView.markdownHeadingButtons = initTable[string, MarkdownHeadingDisclosureButton]()
  discard textView.withProtocol(MarkdownTextViewLayout)
  discard textView.withProtocol(MarkdownTextViewDrawing)
  discard textView.withProtocol(MarkdownTextViewHitTesting)
  initTextEditorFields(
    view, frame = frame, richText = true, wraps = true, textView = textView
  )
  textView.markdownView = view.unsafeWeakRef()
  textView.markdownCostOwner.set(view, view.xOwnerBackRefs)
  view.xMarkdownStyle = style
  view.xMarkdownConfig = config
  view.xMarkdownRoot = MarkdownTree()
  view.xMarkdownRootGeneration = 0
  view.xMarkdownParseWorkerThreadId = -1
  view.xImageBasePath = imageBasePath
  view.xBaseUrl = baseUrl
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
  view.scrollView().usesCompositorScrolling = true
  discard view.withProtocol(MarkdownViewKeyEquivalents)
  discard view.withProto()
  view.connect(geometryDidChange, view, markdownViewGeometryDidChange)
  view.scrollView().clipView().connect(
    geometryDidChange, view, markdownClipGeometryDidChange
  )
  view.accessibilityLabel = "Markdown document"
  view.applyMarkdownStyle()
  view.applyMarkdownDocument(
    view.xMarkdownRoot.document.markdownDocument(
      style, syntaxHighlighter = syntaxHighlighter
    )
  )
  view.textView().layoutManager().usesBackgroundLayout = true
  textView.layoutManager().connect(
    layoutDidComplete, textView, markdownTextLayoutDidComplete
  )
  textView.layoutManager().connect(
    layoutDidLayoutPrefix, textView, markdownTextDidLayoutPrefix
  )
  textView.layoutManager().connect(layoutDidFail, textView, markdownTextLayoutDidFail)
  view.scheduleMarkdownParse()

proc newMarkdownView*(
    source = "",
    frame: Rect = AutoRect,
    style = initMarkdownStyle(),
    config = initMarkdownParserConfig(),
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
