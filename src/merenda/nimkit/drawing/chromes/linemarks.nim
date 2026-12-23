## Marks and seams shared by the flat, line-drawn chromes.

from figdraw import FigIdx

import ../../core/types
import ../../themes
import ../chrome
import ../drawing

func transparent*(): Color =
  color(0.0, 0.0, 0.0, 0.0)

func centeredSquare*(bounds: Rect, side: float32): Rect =
  rect(
    bounds.origin.x + (bounds.size.width - side) / 2.0'f32,
    bounds.origin.y + (bounds.size.height - side) / 2.0'f32,
    side,
    side,
  )

proc drawPolyline(
    context: DrawContext,
    extras: ChromeExtras,
    points: openArray[Point],
    weight: float32,
) =
  ## Strokes `points`, given in rendered coordinates, with rounded joints.
  let ink = fill(extras.markColor)
  for index in 0 ..< points.high:
    context.addRenderLine(
      extras.layer,
      extras.parent,
      context.viewPointFor(points[index]),
      context.viewPointFor(points[index + 1]),
      ink,
      weight,
    )

proc drawChevron*(context: DrawContext, extras: ChromeExtras, width, weight: float32) =
  ## A downward chevron centered in `extras.rect`.
  let
    centerX = extras.rect.origin.x + extras.rect.size.width / 2.0'f32
    centerY = extras.rect.origin.y + extras.rect.size.height / 2.0'f32
    rise = width / 4.0'f32
  context.drawPolyline(
    extras,
    [
      initPoint(centerX - width / 2.0'f32, centerY - rise),
      initPoint(centerX, centerY + rise),
      initPoint(centerX + width / 2.0'f32, centerY - rise),
    ],
    weight,
  )

proc drawCheckmark*(context: DrawContext, extras: ChromeExtras, weight: float32) =
  let
    origin = extras.rect.origin
    size = extras.rect.size
  context.drawPolyline(
    extras,
    [
      initPoint(origin.x + size.width * 0.27'f32, origin.y + size.height * 0.52'f32),
      initPoint(origin.x + size.width * 0.43'f32, origin.y + size.height * 0.68'f32),
      initPoint(origin.x + size.width * 0.74'f32, origin.y + size.height * 0.34'f32),
    ],
    weight,
  )

proc drawDash*(context: DrawContext, extras: ChromeExtras, weight: float32) =
  let width = extras.rect.size.width * 0.5'f32
  discard context.addRenderRectangle(
    extras.layer,
    extras.parent,
    rect(
      extras.rect.origin.x + (extras.rect.size.width - width) / 2.0'f32,
      extras.rect.origin.y + (extras.rect.size.height - weight) / 2.0'f32,
      width,
      weight,
    ),
    fill(extras.markColor),
    cornerRadius = weight / 2.0'f32,
  )

proc drawBullet*(context: DrawContext, extras: ChromeExtras, side: float32) =
  discard context.addRenderRectangle(
    extras.layer,
    extras.parent,
    extras.rect.centeredSquare(side),
    fill(extras.markColor),
    cornerRadius = side / 2.0'f32,
  )

proc drawLineMark*(
    context: DrawContext, chrome: ChromeContext, extras: ChromeExtras, bullet: float32
): bool =
  ## Draws the mark for `chrome`. `bullet` is a radio dot's share of its ring.
  let side = min(extras.rect.size.width, extras.rect.size.height)
  if side <= 0.0'f32:
    return
  result = true
  case chrome.role
  of crComboBox:
    context.drawChevron(extras, min(8.0'f32, side * 0.5'f32), 1.3'f32)
  of crCheckBoxIndicator, crChoiceIndicator:
    if chrome.part == cpMixedMark:
      context.drawDash(extras, max(side * 0.1'f32, 1.5'f32))
    else:
      context.drawCheckmark(extras, max(side * 0.095'f32, 1.5'f32))
  of crRadioIndicator:
    context.drawBullet(extras, side * bullet)
  else:
    result = false

proc drawTabSeam*(context: DrawContext, chrome: ChromeContext, extras: ChromeExtras) =
  ## Joins a selected folder tab to its panel by covering the border between them.
  const Thickness = 2.0'f32
  if chrome.role != crTab or ssSelected notin chrome.states or extras.edge == ceNone:
    return
  let seam = rect(
    extras.rect.origin.x + 1.0'f32,
    (if extras.edge == ceTop: extras.rect.maxY - Thickness
    else: extras.rect.origin.y),
    max(extras.rect.size.width - 2.0'f32, 0.0'f32),
    Thickness,
  )
  discard context.addRenderRectangle(extras.layer, extras.parent, seam, extras.seamFill)
