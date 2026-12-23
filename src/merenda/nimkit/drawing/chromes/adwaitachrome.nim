## GTK4 (libadwaita) control details that stylesheets cannot express.

import sigils/core
import sigils/selectors

import ../../core/types
import ../../themes
import ../chrome
import ../drawing
import ./linemarks

type AdwaitaChrome = ref object of Chrome

const TogglePadding = 3.0'f32 ## Space between a toggle group and its raised toggle.

var fallbackAdwaitaChrome: Chrome

proc drawFieldOutline(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
) =
  ## Entries keep an accent outline for as long as they have focus, however the
  ## focus arrived. An invalid entry's outline thickens instead.
  let focused = chrome.states * {ssFocused, ssFocusWithin, ssFocusVisible} != {}
  if ssInvalid notin chrome.states and not focused:
    return
  let ink =
    if ssInvalid in chrome.states:
      context.appearance.colorToken(
        "--field-edge-color-invalid", color(0.88, 0.11, 0.14)
      )
    else:
      context.appearance.colorToken("--focus-ring-color", color(0.21, 0.52, 0.89, 0.5))
  discard context.addRenderRectangle(
    extras.layer,
    extras.parent,
    extras.rect,
    fill(transparent()),
    ink,
    (if focused: 2.0'f32 else: 1.0'f32),
    extras.cornerRadius,
    cornerRadii = extras.cornerRadii,
  )

proc drawActiveToggle(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras
) =
  ## The selected segment is a raised toggle inside its group's trough.
  if ssSelected notin chrome.states:
    return
  let
    toggle = extras.rect.inset(insets(TogglePadding))
    radius = max(extras.cornerRadius - TogglePadding, 0.0'f32)
    shadows =
      if ssDisabled in chrome.states:
        @[]
      else:
        @[dropShadow(color(0.0, 0.0, 0.024, 0.12), y = 1.0, blur = 3.0, spread = 0.5)]
  if not toggle.isEmpty:
    discard context.addRenderRectangle(
      extras.layer,
      extras.parent,
      toggle,
      extras.highlightFill,
      cornerRadius = radius,
      shadows = shadows,
    )

protocol AdwaitaChromeProtocol of ChromeProtocol:
  method chromeFillFor(chrome: AdwaitaChrome, context: ChromeContext): Fill =
    # Drop-down buttons have no line between their text and arrow.
    if context.role == crComboBox and context.part == cpSeparator:
      fill(transparent())
    else:
      context.baseFill

  method drawChromeExtrasFor(
      chrome: AdwaitaChrome,
      context: DrawContext,
      chromeContext: ChromeContext,
      extras: ChromeExtras,
  ) =
    if chromeContext.part != cpFace:
      return
    case chromeContext.role
    of crTextField:
      context.drawFieldOutline(chromeContext, extras)
    of crTab:
      if extras.edge == ceNone:
        context.drawActiveToggle(chromeContext, extras)
      else:
        context.drawTabSeam(chromeContext, extras)
    else:
      discard

  method drawChromeMarkFor(
      chrome: AdwaitaChrome,
      context: DrawContext,
      chromeContext: ChromeContext,
      extras: ChromeExtras,
  ): bool =
    context.drawLineMark(chromeContext, extras, bullet = 0.42'f32)

proc newAdwaitaChrome*(): Chrome =
  let adwaita = AdwaitaChrome()
  discard adwaita.withProtocol(AdwaitaChromeProtocol)
  Chrome(adwaita)

proc adwaitaChrome(): Chrome =
  if fallbackAdwaitaChrome.isNil:
    fallbackAdwaitaChrome = newAdwaitaChrome()
  fallbackAdwaitaChrome

proc installAdwaitaChrome*(theme: var ThemeBuilder) =
  theme.installChrome(AdwaitaChromeName, adwaitaChrome())

registerThemeInstaller(installAdwaitaChrome)
