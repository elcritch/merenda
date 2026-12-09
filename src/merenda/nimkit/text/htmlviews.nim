## Native HTML documents for NimKit.
##
## `HtmlView` shows an HTML page or fragment as native text, without a browser
## engine. It shares `MarkdownView`'s machinery: the page parses into a
## `DocTree` on a background worker, then renders incrementally into
## scrollable, selectable attributed text with code highlighting, tables,
## quotes and images. Scripts, styles and form controls are dropped.
##
## Relative links and images resolve against `baseUrl`, so a page fetched from
## the web can be shown as it is. Remote images load through the view's URL
## asset loader.

import ../../services/urlassets
import ../accessibility/protocols
import ../core/types
import ./markdownviews

type HtmlView* = ref object of MarkdownView ## Scrollable, selectable HTML document.

proc html*(view: HtmlView): string =
  ## Returns the HTML source the view shows.
  view.markdown

proc `html=`*(view: HtmlView, source: string) =
  ## Replaces the page, resetting section state when the source changes.
  view.updateMarkdown(source)

proc initHtmlViewFields*(
    view: HtmlView,
    source = "",
    baseUrl = "",
    frame: Rect = AutoRect,
    style = initMarkdownStyle(),
    imageBasePath = "",
    imageLoader: MarkdownImageLoader = nil,
    urlAssetLoader: UrlAssetLoader = nil,
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
) =
  ## Initializes a custom `HtmlView` subtype.
  view.initMarkdownViewFields(
    source,
    frame,
    style,
    initMarkdownParserConfig(syntax = dsHtml),
    imageBasePath,
    imageLoader,
    urlAssetLoader,
    syntaxHighlighter,
    baseUrl,
  )
  view.accessibilityLabel = "HTML document"

proc newHtmlView*(
    source = "",
    baseUrl = "",
    frame: Rect = AutoRect,
    style = initMarkdownStyle(),
    imageBasePath = "",
    imageLoader: MarkdownImageLoader = nil,
    urlAssetLoader: UrlAssetLoader = nil,
    syntaxHighlighter: SyntaxHighlighter = defaultMarkdownSyntaxHighlighter(),
): HtmlView =
  ## Creates a scrollable, selectable, read-only HTML document view.
  ##
  ## `baseUrl` is usually the address the page came from; relative links and
  ## images resolve against it. Links report their resolved URL through the
  ## text view delegate's `tvClickedLink`.
  result = HtmlView()
  result.initHtmlViewFields(
    source, baseUrl, frame, style, imageBasePath, imageLoader, urlAssetLoader,
    syntaxHighlighter,
  )
