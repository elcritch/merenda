## Windows 11 (Fluent) control details that stylesheets cannot express.

import sigils/core
import sigils/selectors

import ../../core/types
import ../../themes
import ../chrome
import ../drawing
import ./linemarks

type FluentChrome = ref object of Chrome

var fallbackFluentChrome: Chrome

proc drawFieldEdge(context: DrawContext, chrome: ChromeContext, extras: ChromeExtras) =
  ## Text fields rest on a darker bottom edge that turns into an accent bar while
  ## they have focus.
  let
    focused = chrome.states * {ssFocused, ssFocusWithin, ssFocusVisible} != {}
    disabled = ssDisabled in chrome.states
    appearance = context.appearance
  if disabled:
    return
  let
    thickness = (if focused: 2.0'f32 else: 1.0'f32)
    ink =
      if ssInvalid in chrome.states:
        appearance.colorToken("--field-edge-color-invalid", color(0.77, 0.17, 0.11))
      elif focused:
        appearance.colorToken("--accent", color(0.0, 0.37, 0.72))
      else:
        appearance.colorToken("--field-edge-color", color(0.0, 0.0, 0.0, 0.45))
    # The field does not mask its children, so follow its corners here.
    mask = context.addRenderRectangle(
      extras.layer,
      extras.parent,
      extras.rect,
      fill(transparent()),
      cornerRadius = extras.cornerRadius,
      maskContent = true,
      cornerRadii = extras.cornerRadii,
    )
  discard context.addRenderRectangle(
    extras.layer,
    mask,
    rect(
      extras.rect.origin.x,
      extras.rect.maxY - thickness,
      extras.rect.size.width,
      thickness,
    ),
    fill(ink),
  )

proc drawThumbDot(context: DrawContext, chrome: ChromeContext, extras: ChromeExtras) =
  ## A slider's thumb holds an accent dot that grows on hover and shrinks when
  ## pressed.
  let
    pressed = chrome.states * {ssHighlighted, ssPressed, ssActive} != {}
    scale =
      if ssDisabled in chrome.states:
        0.6'f32
      elif pressed:
        0.5'f32
      elif ssHovered in chrome.states:
        0.7'f32
      else:
        0.6'f32
    ink =
      if ssDisabled in chrome.states:
        context.appearance.colorToken(
          "--slider-dot-fill-disabled", color(0.0, 0.0, 0.0, 0.22)
        )
      else:
        context.appearance.colorToken("--accent", color(0.0, 0.37, 0.72))
    side = extras.rect.size.width * scale
  discard context.addRenderRectangle(
    extras.layer,
    extras.parent,
    extras.rect.centeredSquare(side),
    fill(ink),
    cornerRadius = side / 2.0'f32,
  )

protocol FluentChromeProtocol of ChromeProtocol:
  method chromeFillFor(chrome: FluentChrome, context: ChromeContext): Fill =
    # Drop-down buttons have no line between their text and chevron.
    if context.role == crComboBox and context.part == cpSeparator:
      fill(transparent())
    else:
      context.baseFill

  method drawChromeExtrasFor(
      chrome: FluentChrome,
      context: DrawContext,
      chromeContext: ChromeContext,
      extras: ChromeExtras,
  ) =
    if chromeContext.part != cpFace:
      return
    case chromeContext.role
    of crTextField:
      context.drawFieldEdge(chromeContext, extras)
    of crSliderKnob:
      context.drawThumbDot(chromeContext, extras)
    of crTab:
      context.drawTabSeam(chromeContext, extras)
    else:
      discard

  method drawChromeMarkFor(
      chrome: FluentChrome,
      context: DrawContext,
      chromeContext: ChromeContext,
      extras: ChromeExtras,
  ): bool =
    context.drawLineMark(chromeContext, extras, bullet = 0.4'f32)

proc newFluentChrome*(): Chrome =
  let fluent = FluentChrome()
  discard fluent.withProtocol(FluentChromeProtocol)
  Chrome(fluent)

proc fluentChrome(): Chrome =
  if fallbackFluentChrome.isNil:
    fallbackFluentChrome = newFluentChrome()
  fallbackFluentChrome

proc installFluentChrome*(theme: var ThemeBuilder) =
  theme.installChrome(FluentChromeName, fluentChrome())

registerThemeInstaller(installFluentChrome)
