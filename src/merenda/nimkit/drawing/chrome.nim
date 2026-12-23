import std/options

from figdraw import ZLevel, FigIdx

import sigils/core
import sigils/selectors

import ./drawing
import ../themes
import ../core/types

type
  ChromeRole* = enum
    crButton
    crChoiceIndicator
    crCheckBoxIndicator
    crRadioIndicator
    crComboBox
    crPopupList
    crTextField
    crTextLabel
    crSliderTrack
    crSliderKnob
    crTab
    crTabPanel
    crDocumentTab
    crDocumentTabBar
    crDocumentTabButton

  ChromePart* = enum
    cpFace
    cpInnerFace
    cpGloss
    cpLowerWash
    cpHighlight
    cpSeam
    cpArrow
    cpSeparator
    cpMark ## A checkmark, radio bullet or drop-down chevron.
    cpMixedMark ## The mark of a checkbox in its mixed state.

  ChromeEdge* = enum
    ceNone
    ceTop
    ceBottom

  ChromeContext* = object
    name*: string
    role*: ChromeRole
    part*: ChromePart
    states*: set[WidgetState]
    baseFill*: Fill

  ChromeExtras* = object
    layer*: ZLevel
    parent*: FigIdx
    rect*: Rect
    cornerRadius*: float32
    cornerRadii*: themes.CornerRadii
    edge*: ChromeEdge
    seamFill*: Fill
    highlightFill*: Fill
    markColor*: Color

var fallbackDefaultChrome: Chrome

protocol ChromeProtocol:
  method chromeFillFor*(context: ChromeContext): Fill {.optional.}

  method drawChromeBackingFor*(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
  ) {.optional.}

  method drawChromeExtrasFor*(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
  ) {.optional.}

  method drawChromeMarkFor*(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
  ): bool {.optional.}

func transparentFill(): Fill =
  fill(color(0.0, 0.0, 0.0, 0.0))

func chromeContext*(
    name: string,
    role: ChromeRole,
    part: ChromePart,
    baseFill: Fill,
    states: set[WidgetState] = {},
): ChromeContext =
  ChromeContext(name: name, role: role, part: part, states: states, baseFill: baseFill)

func initChromeExtras*(
    parent: FigIdx,
    rect: Rect,
    layer = DefaultDrawLevel,
    cornerRadius = 0.0'f32,
    cornerRadii = initCornerRadii(0.0'f32),
    edge = ceNone,
    seamFill = transparentFill(),
    highlightFill = transparentFill(),
    markColor = color(0.0, 0.0, 0.0, 0.0),
): ChromeExtras =
  let resolvedCornerRadii =
    if cornerRadii.isZero:
      initCornerRadii(cornerRadius)
    else:
      cornerRadii
  ChromeExtras(
    layer: layer,
    parent: parent,
    rect: rect,
    cornerRadius: cornerRadius,
    cornerRadii: resolvedCornerRadii,
    edge: edge,
    seamFill: seamFill,
    highlightFill: highlightFill,
    markColor: markColor,
  )

protocol DefaultChromeProtocol of ChromeProtocol:
  method chromeFillFor(chrome: Chrome, context: ChromeContext): Fill =
    context.baseFill

  method drawChromeExtrasFor(
      chrome: Chrome,
      context: DrawContext,
      chromeContext: ChromeContext,
      extras: ChromeExtras,
  ) =
    discard chrome
    discard context
    discard chromeContext
    discard extras

proc newDefaultChrome*(): Chrome =
  result = Chrome()
  discard result.withProtocol(DefaultChromeProtocol)

proc defaultChrome(): Chrome =
  if fallbackDefaultChrome.isNil:
    fallbackDefaultChrome = newDefaultChrome()
  fallbackDefaultChrome

proc resolveChrome*(theme: Theme, name: string): Chrome =
  result = theme.chrome(name)
  if result.isNil:
    result = defaultChrome()

proc resolveChrome*(appearance: Appearance, name: string): Chrome =
  appearance.theme.resolveChrome(name)

proc chromeFill*(theme: Theme, context: ChromeContext): Fill =
  theme.resolveChrome(context.name).trySendLocal(chromeFillFor(), context).get(
    context.baseFill
  )

proc chromeFill*(appearance: Appearance, context: ChromeContext): Fill =
  appearance.theme.chromeFill(context)

proc drawChromeExtras*(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
) =
  var resolvedExtras = extras
  if resolvedExtras.layer == DefaultDrawLevel:
    resolvedExtras.layer = context.renderLayer()
  discard context.appearance.resolveChrome(chrome.name).sendLocalIfHandled(
      drawChromeExtrasFor(), (context: context, chrome: chrome, extras: resolvedExtras)
    )

proc drawChromeBacking*(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
) =
  var resolvedExtras = extras
  if resolvedExtras.layer == DefaultDrawLevel:
    resolvedExtras.layer = context.renderLayer()
  discard context.appearance.resolveChrome(chrome.name).sendLocalIfHandled(
      drawChromeBackingFor(), (context: context, chrome: chrome, extras: resolvedExtras)
    )

proc drawChromeMark*(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
): bool =
  ## Draws a control's mark within `extras.rect`. Returns false when the chrome
  ## leaves the mark to the control.
  var resolvedExtras = extras
  if resolvedExtras.layer == DefaultDrawLevel:
    resolvedExtras.layer = context.renderLayer()
  context.appearance
    .resolveChrome(chrome.name)
    .trySendLocal(
      drawChromeMarkFor(), (context: context, chrome: chrome, extras: resolvedExtras)
    )
    .get(false)

proc installDefaultChrome(theme: var ThemeBuilder) =
  theme.installChrome(DefaultChromeName, defaultChrome())

registerThemeInstaller(installDefaultChrome)
