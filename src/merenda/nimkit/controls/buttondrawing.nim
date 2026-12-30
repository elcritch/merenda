## Shared theme drawing for push buttons and split menu buttons.

import ../core/types
import ../drawing
import ../themes

const DefaultAquaButtonCornerRadius = 14.0'f32

func offsetRect*(rect: Rect, dx, dy: float32): Rect =
  rect(rect.origin.x + dx, rect.origin.y + dy, rect.size.width, rect.size.height)

func usesAquaChrome(style: ButtonStyle): bool =
  style.chrome in [AquaChromeName, RubyAquaChromeName]

func buttonFaceRadius(style: ButtonStyle, absoluteFrame: Rect): float32 =
  result = style.box.cornerRadius
  let halfHeight = absoluteFrame.size.height / 2.0'f32
  let hasUniformRadius =
    style.box.cornerRadii.topLeft == style.box.cornerRadius and
    style.box.cornerRadii.topRight == style.box.cornerRadius and
    style.box.cornerRadii.bottomLeft == style.box.cornerRadius and
    style.box.cornerRadii.bottomRight == style.box.cornerRadius
  if style.usesAquaChrome() and hasUniformRadius and (
    abs(style.box.cornerRadius - DefaultAquaButtonCornerRadius) <= 0.001'f32 or
    style.box.cornerRadius >= halfHeight
  ):
    result = halfHeight

func buttonFaceCornerRadii(style: ButtonStyle, radius: float32): CornerRadii =
  if radius != style.box.cornerRadius:
    initCornerRadii(radius)
  else:
    style.box.cornerRadii

func buttonFaceBox*(style: ButtonStyle, absoluteFrame: Rect): ControlBoxStyle =
  result = style.box
  result.cornerRadius = style.buttonFaceRadius(absoluteFrame)
  result.cornerRadii = style.buttonFaceCornerRadii(result.cornerRadius)

proc drawPushButtonFace*(
    context: DrawContext,
    absoluteFrame: Rect,
    style: ButtonStyle,
    states: set[WidgetState],
) =
  let chrome = chromeContext(style.chrome, crButton, cpFace, style.box.fill, states)
  let
    # Default faces have no nested chrome. A full-size mask per compact
    # button would redraw the entire mask surface for every visible row.
    lightMask = style.chrome == DefaultChromeName or style.usesAquaChrome()
    radius = style.buttonFaceRadius(absoluteFrame)
    cornerRadii = style.buttonFaceCornerRadii(radius)
  context.drawChromeBacking(
    chrome,
    initChromeExtras(
      context.renderParent(),
      absoluteFrame,
      cornerRadius = radius,
      cornerRadii = cornerRadii,
    ),
  )
  let buttonRoot = context.addRenderRectangle(
    absoluteFrame,
    context.appearance.chromeFill(chrome),
    style.box.borderColor,
    style.box.borderWidth,
    radius,
    style.box.shadows,
    maskContent = not lightMask,
    lightMaskContent = lightMask,
    cornerRadii = cornerRadii,
  )
  context.drawChromeExtras(
    chrome,
    initChromeExtras(
      buttonRoot, absoluteFrame, cornerRadius = radius, cornerRadii = cornerRadii
    ),
  )

proc drawPushButtonCaption*(
    context: DrawContext, caption: string, textRect: Rect, style: ButtonStyle
) =
  let title = style.buttonCaption(caption).clippedText(textRect.size.width, style.text)
  if style.textHighlightColor.a > 0.0:
    var highlightStyle = style.text
    highlightStyle.color = style.textHighlightColor
    context.addText(
      textRect.offsetRect(0.0, 1.0), title, highlightStyle, alignment = taCenter
    )
  if style.textShadowColor.a > 0.0:
    var shadowStyle = style.text
    shadowStyle.color = style.textShadowColor
    context.addText(
      textRect.offsetRect(0.0, -0.6'f32), title, shadowStyle, alignment = taCenter
    )
  context.addText(textRect, title, style.text, alignment = taCenter)
