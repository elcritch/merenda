import std/[algorithm, hashes, options, os, strutils, tables, unicode]

# Nim forwards imported converters to callers. Exclude Pixie's generic paint
# converter on each FigDraw import so widget overload resolution skips it.
import figdraw except parseSomePaint
import figdraw/figextras except parseSomePaint
import figdraw/svgs/svg as figSvg except parseSomePaint
from figdraw/common/typefaces import getLineHeightImpl
import ./fontfallbacks

const AutomaticFontFallbackEnabled =
  runtimeTextBackends or figdrawTextBackend in ["harfbuzzy", "harfnim", "hybrid"]

import ./images
import ./renderresources
import ./svgimages
import ../themes
import ../text/textstorage
import ../text/textsnapshots
import ../text/texttypes
import ../core/types as nimkitTypes
import ../../services/assetcache

when defined(ios):
  # UIKit starts the app outside its resource bundle.
  setFigDataDir(getAppDir() / "data")

export
  figdraw.FillGradientAxis, figdraw.FillKind, figdraw.Linear2, figdraw.Linear3,
  figdraw.Fill, figdraw.ColorRGBA, figdraw.toFill, figdraw.sampleColor,
  figdraw.centerColorRgba, figdraw.centerColor
export fontfallbacks
export images
export renderresources

import ./drawlevels
export drawlevels

const
  DefaultTypefaceFallbackNames* =
    when defined(ios):
      ["IBMPlexSans-Regular.ttf", "Arial"]
    elif defined(macosx):
      ["SFNS.ttf", "Arial"]
    elif defined(windows):
      ["Arial", "Tahoma"]
    else:
      ["DejaVu Sans", "Liberation Sans"]
  MonospaceTypefaceFallbackNames =
    when defined(ios):
      ["Courier New", "IBMPlexSans-Regular.ttf"]
    elif defined(macosx):
      ["SFNSMono.ttf", "Monaco", "Courier New"]
    elif defined(windows):
      ["Cascadia Mono", "Lucida Console", "Courier New"]
    else:
      ["DejaVu Sans Mono", "Liberation Mono", "Ubuntu Mono"]
  SlantedTypefaceFallbackNames =
    when defined(ios):
      ["SFUIItalic.ttf", "IBMPlexSans-Italic.ttf"]
    elif defined(macosx):
      ["SFNSItalic.ttf", "Arial Italic.ttf", "Helvetica Oblique"]
    elif defined(windows):
      ["segoeuii.ttf", "ariali.ttf", "timesi.ttf"]
    else:
      [
        "NotoSans-Italic.ttf", "DejaVuSans-Oblique.ttf", "LiberationSans-Italic.ttf",
        "Ubuntu-Italic.ttf",
      ]
  SlantedMonospaceTypefaceFallbackNames =
    when defined(ios):
      ["SFUIMonoItalic.ttf", "Courier New Italic"]
    elif defined(macosx):
      ["SFNSMonoItalic.ttf", "Menlo Italic", "Courier New Italic.ttf"]
    elif defined(windows):
      ["consolai.ttf", "courii.ttf"]
    else:
      [
        "NotoSansMono-Italic.ttf", "DejaVuSansMono-Oblique.ttf",
        "LiberationMono-Italic.ttf", "UbuntuMono-RI.ttf",
      ]
  TextEllipsis = "…"

type
  RenderSlotCapture* = object
    ## Captured or retained drawing for one stable slot inside a view.
    slotId*: RenderSlotId
    position*: RenderSlotPosition
    revision*: uint64
    captured*: bool
    renders*: Renders
    resources*: RenderResourceManifest
    usesBounds*: bool
    usesVisibleRect*: bool
    verticalBuffer*: float32

  DrawContext* = ref object
    xRenders: Renders
    xLayer: ZLevel
    xParent: FigIdx
    xViewParent: FigIdx
    xRenderOrigin: nimkitTypes.Point
    xBounds: nimkitTypes.Rect
    xVisibleRect: nimkitTypes.Rect
    xUsesVisibleRect: bool
    xAppearance: Appearance
    xResources: RenderResourceManifest
    xCapturesSlots: bool
    xSlotShell: Fig
    xDefaultSlotRevision: uint64
    xCachedSlotRevisions: Table[RenderSlotId, uint64]
    xForcedSlots: Table[RenderSlotId, bool]
    xForceAllSlots: bool
    xSlotCaptures: seq[RenderSlotCapture]
    xActiveSlot: int

var defaultTypefaceIds {.threadvar.}: Table[string, TypefaceId]

when AutomaticFontFallbackEnabled:
  installAutomaticFontFallbackResolver()

proc typefaceVariantNames(
    fontName: string, slant: FontSlant, bold = false
): seq[string] =
  if slant == fsUpright and not bold:
    return @[fontName]
  let parts = fontName.splitFile()
  var stem = parts.name
  let lowerStem = stem.toLowerAscii()
  if lowerStem.endsWith("italic") or lowerStem.endsWith("oblique"):
    return @[fontName]
  for suffix in ["-Regular", "_Regular", " Regular", "Regular"]:
    if stem.endsWith(suffix):
      stem.setLen(stem.len - suffix.len)
      break
  if bold:
    let suffix = (if slant == fsUpright: "Bold" else: "BoldItalic")
    let words = (if slant == fsUpright: "Bold" else: "Bold Italic")
    return @[
      parts.dir / (stem & "-" & suffix & parts.ext),
      parts.dir / (stem & " " & words & parts.ext),
    ]
  let variants =
    if slant == fsOblique:
      ["Oblique", "Italic"]
    else:
      ["Italic", "Oblique"]
  for variant in variants:
    result.add parts.dir / (stem & "-" & variant & parts.ext)
    result.add parts.dir / (stem & " " & variant & parts.ext)

proc defaultTypefaceRequest(
    fontName = defaultFontName(), slant = fsUpright, role = frUI, bold = false
): tuple[name: string, fallbackNames: seq[string]] =
  let baseName =
    if fontName.len > 0:
      fontName
    else:
      defaultFontName(role)
  let variants = baseName.typefaceVariantNames(slant, bold)
  result.name = variants[0]
  for index in 1 ..< variants.len:
    result.fallbackNames.add variants[index]
  if bold:
    # Some bundled families only provide separate bold and italic faces.
    if slant == fsUpright:
      result.fallbackNames.add ["Arial Bold.ttf", "arialbd.ttf", "DejaVuSans-Bold.ttf"]
    else:
      result.fallbackNames.add [
        "Arial Bold Italic.ttf", "arialbi.ttf", "DejaVuSans-BoldOblique.ttf"
      ]
  if slant != fsUpright:
    case role
    of frUI:
      result.fallbackNames.add SlantedTypefaceFallbackNames
    of frMonospace:
      result.fallbackNames.add SlantedMonospaceTypefaceFallbackNames
  if result.name != baseName:
    result.fallbackNames.add baseName
  case role
  of frUI:
    if baseName != DefaultFontName:
      result.fallbackNames.add DefaultFontName
    result.fallbackNames.add DefaultTypefaceFallbackNames
  of frMonospace:
    if baseName != DefaultMonospaceFontName:
      result.fallbackNames.add DefaultMonospaceFontName
    result.fallbackNames.add MonospaceTypefaceFallbackNames

proc defaultTypefaceCacheKey(
    request: tuple[name: string, fallbackNames: seq[string]], fontFace: SystemTypeface
): string =
  if fontFace.file.path.len > 0:
    result = "face\0" & fontFace.file.path & "\0" & $fontFace.file.faceIndex
    for variation in fontFace.variations:
      result.add '\0'
      result.add variation.tag
      result.add '='
      result.add $cast[uint32](variation.value)
    return
  result = request.name
  for fallbackName in request.fallbackNames:
    result.add '\0'
    result.add fallbackName

proc toFigRect(rect: nimkitTypes.Rect): bumpy.Rect =
  bumpy.rect(rect.origin.x, rect.origin.y, rect.size.width, rect.size.height)

proc defaultFont(
    size: float32,
    fontName = defaultFontName(),
    language = defaultLanguageTag(),
    slant = fsUpright,
    role = frUI,
    fontFace = SystemTypeface(),
    italicFontFace = SystemTypeface(),
    bold = false,
): FontRef =
  let
    resolvedLanguage =
      if language.isAutomatic:
        defaultLanguageTag()
      else:
        language
    request = defaultTypefaceRequest(fontName, slant, role, bold)
    exactFontFace =
      if slant == fsUpright:
        fontFace
      elif italicFontFace.file.path.len > 0:
        italicFontFace
      else:
        fontFace
    cacheKey = request.defaultTypefaceCacheKey(exactFontFace)
  if defaultTypefaceIds.len == 0:
    defaultTypefaceIds = initTable[string, TypefaceId]()
  if cacheKey notin defaultTypefaceIds:
    var
      loadedFace = exactFontFace
      fallbackName = request.name
      fallbackNames = request.fallbackNames
    let zipName = if loadedFace.file.path.len > 0: loadedFace.file.path else: fontName
    if zipName.toLowerAscii().endsWith(".zip"):
      let zipPath =
        if fileExists(zipName):
          zipName
        else:
          figDataDir() / zipName
      let installed = installZipAssetFile(zipPath, "nimkit")
      if installed.succeeded():
        loadedFace.file.path = installed.path
      else:
        loadedFace = SystemTypeface()
        var candidates: seq[string]
        for candidate in @[request.name] & request.fallbackNames:
          if not candidate.toLowerAscii().endsWith(".zip"):
            candidates.add candidate
        if candidates.len > 0:
          fallbackName = candidates[0]
          fallbackNames =
            if candidates.len > 1:
              candidates[1 ..^ 1]
            else:
              @[]
    defaultTypefaceIds[cacheKey] =
      if loadedFace.file.path.len > 0:
        loadedFace.fontWithSize(size).typefaceId
      else:
        loadTypeface(fallbackName, fallbackNames)
  var font = defaultTypefaceIds[cacheKey].fontWithSize(size)
  if exactFontFace.file.path.len > 0:
    font.variations =
      newSeqOfCap[typeof(font.variations[0])](exactFontFace.variations.len)
    for variation in exactFontFace.variations:
      font.variations.add typeof(font.variations[0])(
        tag: variation.tag, value: variation.value
      )
  when AutomaticFontFallbackEnabled:
    # Each text-layout worker needs its own thread-local fallback resolver.
    installAutomaticFontFallbackResolver()
    font.language = $resolvedLanguage
  fontRef(font)

proc textFont*(style: TextStyle, role = frUI): FontRef =
  defaultFont(
    style.fontSize, style.fontName, style.language, style.fontSlant, role,
    style.fontFace, style.italicFontFace,
  )

proc fontFor(style: TextStyle): FontRef =
  style.textFont()

proc fontLineHeight(font: FontRef): float32 =
  getLineHeightImpl(font.font)

const AllCorners = {dcTopLeft, dcTopRight, dcBottomLeft, dcBottomRight}

proc uniformCornerRadii(
    radius: float32, roundedCorners: set[DirectionCorners] = AllCorners
): array[DirectionCorners, uint16] =
  let clamped = max(radius, 0.0'f32)
  for corner in DirectionCorners:
    if corner in roundedCorners:
      result[corner] = clamped.round().uint16

proc figCornerRadii(radii: themes.CornerRadii): array[DirectionCorners, uint16] =
  result[dcTopLeft] = radii.topLeft.round().uint16
  result[dcTopRight] = radii.topRight.round().uint16
  result[dcBottomLeft] = radii.bottomLeft.round().uint16
  result[dcBottomRight] = radii.bottomRight.round().uint16

proc toFigShadow(shadow: BoxShadow): RenderShadow =
  RenderShadow(
    style: if shadow.kind == bskInset: InnerShadow else: DropShadow,
    fill: fill(shadow.color.rgba),
    blur: shadow.blur,
    spread: shadow.spread,
    x: shadow.x,
    y: shadow.y,
  )

func isHardDropShadow(shadow: BoxShadow): bool =
  shadow.kind == bskDrop and shadow.blur == 0 and shadow.spread == 0

proc rectangleNode(
    rect: nimkitTypes.Rect,
    fillValue: Fill,
    strokeColor = color(0.0, 0.0, 0.0, 0.0),
    strokeWidth = 0.0'f32,
    cornerRadius = 0.0'f32,
    shadows: openArray[BoxShadow] = [],
    clips = false,
    maskContent = false,
    roundedCorners: set[DirectionCorners] = AllCorners,
    lightMaskContent = false,
    cornerRadii = initCornerRadii(0.0'f32),
): Fig =
  result = Fig(
    kind: nkRectangle,
    screenBox: rect.toFigRect,
    fill: fillValue,
    corners:
      if cornerRadii.isZero:
        uniformCornerRadii(cornerRadius, roundedCorners)
      else:
        cornerRadii.figCornerRadii(),
    stroke: RenderStroke(weight: strokeWidth, fill: fill(strokeColor.rgba)),
  )
  if maskContent or clips:
    result.flags.incl NfClipContent
  elif lightMaskContent:
    result.flags.incl NfRectMaskContent
  for idx in 0 ..< min(shadows.len, result.shadows.len):
    if not shadows[idx].isHardDropShadow():
      result.shadows[idx] = shadows[idx].toFigShadow()

proc translationNode(rect: nimkitTypes.Rect, translation: nimkitTypes.Point): Fig =
  Fig(
    kind: nkTransform,
    screenBox: rect.toFigRect,
    transform: TransformStyle(translation: vec2(translation.x, translation.y)),
  )

proc toFontHorizontal(alignment: TextAlignment): FontHorizontal =
  case alignment
  of taLeft, taJustified: Left
  of taCenter: Center
  of taRight: Right

proc textLayout*(
    rect: nimkitTypes.Rect, text: string, style: TextStyle, alignment = taLeft
): GlyphArrangement =
  let
    font = style.fontFor()
    fontStyle = fs(font, fill(style.color.rgba))
  typeset(
    rect.toFigRect,
    [(fontStyle, text)],
    hAlign = alignment.toFontHorizontal,
    vAlign = Middle,
    minContent = false,
    wrap = false,
  )

proc textLayout*(
    rect: nimkitTypes.Rect, text: string, color: nimkitTypes.Color, alignment = taLeft
): GlyphArrangement =
  textLayout(
    rect,
    text,
    initAppearance().resolveTextStyle(controlStyle(srTextField), color, insets(0.0)),
    alignment,
  )

proc normalizeLineAdvances(layout: var GlyphArrangement) =
  ## Keep mixed-height line boxes from overlapping when a backend advances a
  ## baseline using the following line's metrics.
  if layout.lines.len < 2:
    return

  var
    nextLineTop = 0.0'f32
    hasLineTop = false
    minimumY = float32.high
    maximumY = -float32.high
  # Index the lines: `edit()` below may move `layout` to new storage, and the
  # old storage can be freed by another owner while a `for` still borrows it.
  for lineIndex in 0 ..< layout.lines.len:
    let line = layout.lines[lineIndex]
    var
      lineMinimumY = float32.high
      lineMaximumY = -float32.high
      hasGlyph = false
    for glyphIndex in line:
      let glyphRect =
        if glyphIndex >= 0 and glyphIndex < layout.arrangedGlyphs.len:
          layout.arrangedGlyphs[glyphIndex].rect
        elif glyphIndex >= 0 and glyphIndex < layout.selectionRects.len:
          layout.selectionRects[glyphIndex]
        else:
          continue
      lineMinimumY = min(lineMinimumY, glyphRect.y)
      lineMaximumY = max(lineMaximumY, glyphRect.y + glyphRect.h)
      hasGlyph = true
    if not hasGlyph:
      continue

    if not hasLineTop:
      nextLineTop = lineMinimumY
      hasLineTop = true
    let offset = nextLineTop - lineMinimumY
    if abs(offset) > 0.001'f32:
      # Unshare only when a line moves, so aligned layouts stay shared.
      let data = addr layout.edit()
      for glyphIndex in line:
        if glyphIndex >= 0 and glyphIndex < data[].arrangedGlyphs.len:
          data[].arrangedGlyphs[glyphIndex].rect.y += offset
          data[].arrangedGlyphs[glyphIndex].pos.y += offset
        if glyphIndex >= 0 and glyphIndex < data[].selectionRects.len:
          data[].selectionRects[glyphIndex].y += offset
        if glyphIndex >= 0 and glyphIndex < data[].positions.len:
          data[].positions[glyphIndex].y += offset
    let lineHeight = max(lineMaximumY - lineMinimumY, 0.0'f32)
    minimumY = min(minimumY, nextLineTop)
    maximumY = max(maximumY, nextLineTop + lineHeight)
    nextLineTop += lineHeight

  if hasLineTop:
    let
      height = max(maximumY - minimumY, 0.0'f32)
      maxHeight = max(layout.maxSize.y, height)
    if layout.bounding.y != minimumY or layout.bounding.h != height or
        layout.maxSize.y != maxHeight:
      let data = addr layout.edit()
      data[].bounding.y = minimumY
      data[].bounding.h = height
      data[].maxSize.y = maxHeight

proc paragraphIndices[T](runes: T): seq[int] =
  result = newSeq[int](runes.len + 1)
  var
    paragraphIndex = 0
    previousWasCarriageReturn = false
  for index, rune in runes:
    result[index] = paragraphIndex
    if rune == Rune('\r'):
      inc paragraphIndex
    elif rune == Rune('\n') and not previousWasCarriageReturn:
      inc paragraphIndex
    previousWasCarriageReturn = rune == Rune('\r')
  result[^1] = paragraphIndex

proc lineSourceIndex(layout: GlyphArrangement, line: Slice[int]): int =
  result = layout.sourceRunes.len
  for glyphIndex in line:
    result = min(result, layout.arrangedGlyphs[glyphIndex].source.runeStart)
  result = clamp(result, 0, layout.sourceRunes.len)

proc linesByParagraph(
    layout: GlyphArrangement, indices: openArray[int]
): seq[seq[Slice[int]]] =
  let paragraphCount =
    if indices.len == 0:
      1
    else:
      indices[^1] + 1
  result = newSeq[seq[Slice[int]]](paragraphCount)
  for line in layout.lineGlyphRanges():
    let sourceIndex = layout.lineSourceIndex(line)
    result[indices[sourceIndex]].add line

func paragraphStarts(indices: openArray[int]): seq[int] =
  let paragraphCount =
    if indices.len == 0:
      1
    else:
      indices[^1] + 1
  result = newSeq[int](paragraphCount)
  var paragraphIndex = 1
  for sourceIndex in 1 ..< indices.len:
    if indices[sourceIndex] != indices[sourceIndex - 1]:
      result[paragraphIndex] = sourceIndex
      inc paragraphIndex

proc paragraphLineBreakModes(
    storage: TextStorage, indices: openArray[int]
): seq[TextLineBreakMode] =
  let starts = indices.paragraphStarts()
  result = newSeq[TextLineBreakMode](starts.len)
  for paragraphIndex, start in starts:
    if not storage.isNil and storage.len > 0:
      result[paragraphIndex] =
        storage.attributesAt(min(start, storage.len - 1)).paragraphStyle.lineBreakMode
    else:
      result[paragraphIndex] = tlbmWordWrapping

proc canCombineLineBreakLayouts(wrapped, unwrapped: GlyphArrangement): bool =
  wrapped.sourceRunes == unwrapped.sourceRunes and
    wrapped.arrangedGlyphs.len == unwrapped.arrangedGlyphs.len and
    wrapped.positions.len == unwrapped.positions.len and
    wrapped.selectionRects.len == unwrapped.selectionRects.len

proc appendParagraphLayout(
    target: var GlyphArrangement,
    visited: var seq[bool],
    lines: openArray[Slice[int]],
    source: GlyphArrangement,
) =
  let data = addr target.edit()
  for line in lines:
    data[].lines.add line
    for glyphIndex in line:
      data[].arrangedGlyphs[glyphIndex] = source.arrangedGlyphs[glyphIndex]
      data[].positions[glyphIndex] = source.positions[glyphIndex]
      data[].selectionRects[glyphIndex] = source.selectionRects[glyphIndex]
      visited[glyphIndex] = true

proc mixedLineBreakLayout(
    wrapped, unwrapped: GlyphArrangement, storage: TextStorage
): GlyphArrangement =
  if not wrapped.canCombineLineBreakLayouts(unwrapped) or
      unwrapped.arrangedGlyphs.len == 0:
    return wrapped

  let
    indices = unwrapped.sourceRunes.paragraphIndices()
    modes = storage.paragraphLineBreakModes(indices)
    wrappedLines = wrapped.linesByParagraph(indices)
    unwrappedLines = unwrapped.linesByParagraph(indices)
  result = unwrapped
  result.lines = @[]
  result.arrangedGlyphs = newSeq[ArrangedGlyph](wrapped.arrangedGlyphs.len)
  result.positions = newSeq[Vec2](wrapped.positions.len)
  result.selectionRects = newSeq[bumpy.Rect](wrapped.selectionRects.len)
  var visited = newSeq[bool](wrapped.arrangedGlyphs.len)

  for paragraphIndex, mode in modes:
    if mode == tlbmClipping:
      result.appendParagraphLayout(visited, unwrappedLines[paragraphIndex], unwrapped)
    else:
      result.appendParagraphLayout(visited, wrappedLines[paragraphIndex], wrapped)

  for wasVisited in visited:
    if not wasVisited:
      return wrapped

  var layoutHash = hash((wrapped.contentHash, result.contentHash))
  for mode in modes:
    layoutHash = layoutHash !& hash(mode)
  result.contentHash = !$layoutHash

proc usesMixedLineBreakModes(storage: TextStorage): bool =
  if storage.isNil:
    return
  for run in storage.runs:
    if run.attributes.paragraphStyle.lineBreakMode == tlbmClipping:
      return true

proc figDrawSpans(
    source: TextSnapshot, runs: openArray[StyledTextRun], styles: openArray[FontStyle]
): seq[(FontStyle, string)] =
  ## Compatibility for sparse attribute runs that do not cover their source.
  result = newSeqOfCap[(FontStyle, string)](runs.len)
  for run in runs:
    result.add(
      (
        styles[int(uint32(run.styleId))],
        source.bytes[int(run.byteStart) ..< int(run.byteEnd)],
      )
    )

proc coversSource(runs: openArray[StyledTextRun], byteLength, runeLength: int): bool =
  if runs.len == 0:
    return false
  var nextByte = 0
  var nextRune = 0
  for run in runs:
    if int(run.byteStart) != nextByte or int(run.runeStart) != nextRune or
        run.byteEnd < run.byteStart or run.runeEnd < run.runeStart:
      return false
    nextByte = int(run.byteEnd)
    nextRune = int(run.runeEnd)
  nextByte == byteLength and nextRune == runeLength

func layoutTabStops(stops: openArray[TextTabStop]): seq[TabStop] =
  ## Stops in increasing location, as text layout expects them.
  for stop in stops:
    result.add TabStop(
      location: max(stop.location, 0.0'f32),
      align:
        case stop.alignment
        of taCenter: tsaCenter
        of taRight: tsaRight
        else: tsaLeft
      ,
    )
  result.sort(
    proc(left, right: TabStop): int =
      cmp(left.location, right.location)
  )

proc fontStyleForAttributes(attributes: TextAttributes, style: TextStyle): FontStyle =
  let
    fontName = if attributes.fontName.len > 0: attributes.fontName else: style.fontName
    language =
      if attributes.language.isAutomatic: style.language else: attributes.language
    slant = (if attributes.italic: fsItalic else: style.fontSlant)
    face =
      if not attributes.bold and not attributes.italic and
          attributes.fontFace.file.path.len > 0:
        attributes.fontFace
      elif fontName != style.fontName:
        SystemTypeface()
      elif attributes.bold:
        (if slant == fsUpright: style.boldFontFace else: style.boldItalicFontFace)
      elif attributes.italic or
        (slant != fsUpright and style.italicFontFace.file.path.len > 0):
        style.italicFontFace
      else:
        style.fontFace
  var font = defaultFont(
    attributes.fontSize,
    fontName,
    language,
    slant,
    fontFace = face,
    bold = attributes.bold,
  ).font
  font.underline = attributes.hasUnderline
  font.strikethrough = attributes.hasStrikethrough
  # Spacing and alignment stay with the layout manager; FigDraw applies the
  # indents that shape each wrapped line's measure and justifies paragraphs
  # with optimal line breaking. Character wrapping breaks words with no
  # shaping-safe point instead of letting them overflow.
  var paragraph = ParagraphStyle(
    firstLineIndent: attributes.paragraphStyle.firstLineHeadIndent,
    headIndent: attributes.paragraphStyle.headIndent,
    tabStops: attributes.paragraphStyle.tabStops.layoutTabStops(),
    tabInterval: max(attributes.paragraphStyle.defaultTabInterval, 0.0'f32),
    overflowWrap:
      if attributes.paragraphStyle.lineBreakMode == tlbmCharWrapping:
        owAnywhere
      else:
        owNormal,
  )
  if attributes.paragraphStyle.alignment == taJustified:
    paragraph.align = paJustify
    paragraph.lineBreaking = plbOptimal
  fs(font, fill(attributes.foregroundColor.rgba), paragraph)

type TextTint* = object
  ## A display-only RGBA multiplier. An empty rune range has no effect.
  range*: TextRange
  color*: nimkitTypes.Color

proc glyphForeground*(
    layout: GlyphArrangement,
    glyphIndex: int,
    storage: TextStorage,
    run: var TextAttributeRun,
    tint: TextTint,
    sourceOffset = 0,
): nimkitTypes.Color {.inline.} =
  ## Resolve the same color for drawing and cache revisions. Reuse the current
  ## attribute run across glyphs, even when the tint covers only part of it.
  let index =
    if not layout.isGlyphView() and layout.arrangedGlyphs.len == 0:
      sourceOffset + glyphIndex
    else:
      layout.sourceRuneRange(glyphIndex).a
  if index notin int(run.range.location) ..< run.range.maxIndex:
    run = storage.attributeRunAt(index)
  result = run.attributes.foregroundColor
  if index in int(tint.range.location) ..< tint.range.maxIndex:
    result.r *= tint.color.r
    result.g *= tint.color.g
    result.b *= tint.color.b
    result.a *= tint.color.a

proc applyTextColors*(
    layout: var GlyphArrangement,
    storage: TextStorage,
    sourceOffset = 0,
    tint = TextTint(),
) =
  ## Refresh foreground fills without shaping text or copying glyph geometry.
  ## Shared layouts stay immutable: only this arrangement's span metadata changes.
  ## `sourceOffset` locates legacy glyph slices without source-range records.
  if storage.isNil or storage.len == 0:
    return
  var
    spans: seq[Slice[int]]
    fonts: seq[GlyphFont]
    colors: seq[Fill]
    run: TextAttributeRun
    previousColor: nimkitTypes.Color
  # Index the spans: `for` over a boxed field copies the whole seq.
  for spanIndex in 0 ..< layout.spans.len:
    let span = layout.spans[spanIndex]
    for glyphIndex in span:
      let foreground =
        layout.glyphForeground(glyphIndex, storage, run, tint, sourceOffset)
      if glyphIndex > span.a and foreground == previousColor:
        spans[^1].b = glyphIndex
      else:
        spans.add glyphIndex .. glyphIndex
        fonts.add layout.fonts[spanIndex]
        colors.add fill(foreground.rgba)
      previousColor = foreground
  layout.spans = move spans
  layout.fonts = move fonts
  layout.spanColors = move colors

proc typesetTextSpans(
    rect: bumpy.Rect,
    source: TextSnapshot,
    sourceRuns: openArray[StyledTextRun],
    styles: openArray[FontStyle],
    legacySpans: openArray[(FontStyle, string)],
    alignment: FontHorizontal,
    wrap, rasterize, complete: bool,
): GlyphArrangement =
  if complete:
    if rasterize:
      return typesetSourceSpans(
        rect,
        source.sourceRunes,
        sourceRuns,
        styles,
        hAlign = alignment,
        vAlign = Top,
        minContent = false,
        wrap = wrap,
      )
    return typesetSourceSpansForMeasurement(
      rect,
      source.sourceRunes,
      sourceRuns,
      styles,
      hAlign = alignment,
      vAlign = Top,
      minContent = false,
      wrap = wrap,
    )
  if rasterize:
    return typeset(
      rect,
      legacySpans,
      hAlign = alignment,
      vAlign = Top,
      minContent = false,
      wrap = wrap,
    )
  typesetForMeasurement(
    rect, legacySpans, hAlign = alignment, vAlign = Top, minContent = false, wrap = wrap
  )

proc textLayoutImpl(
    rect: nimkitTypes.Rect,
    storage: TextStorage,
    style: TextStyle,
    alignment = taLeft,
    wrap = false,
    rasterize = true,
): GlyphArrangement =
  var
    source: TextSnapshot
    sourceRuns: seq[StyledTextRun]
    styles: seq[FontStyle]
  if storage.isNil or storage.len == 0:
    let attributes = defaultTextAttributes(style.color, style.fontSize)
    source = newTextSnapshot("")
    styles.add fontStyleForAttributes(attributes, style)
    sourceRuns.add StyledTextRun(styleId: TextStyleId(0))
  else:
    source = storage.textSnapshot()
    var styleIds = initTable[uint32, TextStyleId]()
    for span in storage.styledSpans:
      var styleId: TextStyleId
      if styleIds.hasKey(span.styleId):
        styleId = styleIds[span.styleId]
      else:
        styleId = TextStyleId(styles.len.uint32)
        styleIds[span.styleId] = styleId
        styles.add fontStyleForAttributes(storage.styleAttributes(span.styleId), style)
      sourceRuns.add StyledTextRun(
        byteStart: span.byteStart.uint32,
        byteEnd: span.byteEnd.uint32,
        runeStart: span.runeStart.uint32,
        runeEnd: span.runeEnd.uint32,
        styleId: styleId,
      )
  let
    complete = sourceRuns.coversSource(source.byteLength, source.runeLength)
    legacySpans =
      if complete:
        @[]
      else:
        source.figDrawSpans(sourceRuns, styles)
  if wrap and storage.usesMixedLineBreakModes():
    let
      wrapped = typesetTextSpans(
        rect.toFigRect, source, sourceRuns, styles, legacySpans,
        alignment.toFontHorizontal, true, rasterize, complete,
      )
      unwrapped = typesetTextSpans(
        rect.toFigRect, source, sourceRuns, styles, legacySpans,
        alignment.toFontHorizontal, false, rasterize, complete,
      )
    result = mixedLineBreakLayout(wrapped, unwrapped, storage)
  else:
    result = typesetTextSpans(
      rect.toFigRect, source, sourceRuns, styles, legacySpans,
      alignment.toFontHorizontal, wrap, rasterize, complete,
    )
  result.normalizeLineAdvances()

proc textLayout*(
    rect: nimkitTypes.Rect,
    storage: TextStorage,
    style: TextStyle,
    alignment = taLeft,
    wrap = false,
): GlyphArrangement =
  textLayoutImpl(rect, storage, style, alignment, wrap, rasterize = true)

proc textLayoutForMeasurement*(
    rect: nimkitTypes.Rect,
    storage: TextStorage,
    style: TextStyle,
    alignment = taLeft,
    wrap = false,
): GlyphArrangement =
  ## Typesets attributed text without generating and publishing glyph images.
  textLayoutImpl(rect, storage, style, alignment, wrap, rasterize = false)

proc textLayoutForMeasurement*(
    rect: nimkitTypes.Rect, storage: TextStorage, alignment = taLeft, wrap = false
): GlyphArrangement =
  textLayoutForMeasurement(
    rect,
    storage,
    initAppearance().resolveTextStyle(
      controlStyle(srTextView), color(0.08, 0.09, 0.11, 1.0), insets(0.0)
    ),
    alignment,
    wrap,
  )

proc naturalTextWidth*(storage: TextStorage, style: TextStyle): float32 =
  ## The unwrapped width of attributed text, as text layout places it.
  if storage.isNil or storage.len == 0:
    return
  let layout = textLayoutForMeasurement(
    bumpy.rect(0.0, 0.0, 100_000.0, max(style.fontSize * 4, 100.0'f32)),
    storage,
    style,
    wrap = false,
  )
  max(layout.bounding.w, layout.maxSize.x)

proc textLayout*(
    rect: nimkitTypes.Rect, storage: TextStorage, alignment = taLeft, wrap = false
): GlyphArrangement =
  textLayout(
    rect,
    storage,
    initAppearance().resolveTextStyle(
      controlStyle(srTextView), color(0.08, 0.09, 0.11, 1.0), insets(0.0)
    ),
    alignment,
    wrap,
  )

proc naturalTextLayout(
    text: string, style: TextStyle
): tuple[layout: GlyphArrangement, size: nimkitTypes.Size] =
  ## Unwrapped layout of `text` and the natural size measured from it.
  let
    fontSize = style.fontSize
    font = style.fontFor()
    style = fs(font, fill(color(0.0, 0.0, 0.0, 1.0).rgba))
    lineHeight = max(fontSize, font.fontLineHeight())
    lineCount = block:
      var count = 1
      for ch in text:
        if ch == '\n':
          inc count
      count
  result.layout = typesetForMeasurement(
    bumpy.rect(0.0, 0.0, 10000.0, max(lineHeight * lineCount.float32, 100.0'f32)),
    [(style, text)],
    hAlign = Left,
    vAlign = Top,
    minContent = false,
    wrap = false,
  )
  result.size = initSize(
    max(result.layout.bounding.w, result.layout.maxSize.x),
    max(lineHeight * lineCount.float32, result.layout.bounding.h),
  )

proc textNaturalSize*(text: string, style: TextStyle): nimkitTypes.Size =
  naturalTextLayout(text, style).size

proc textNaturalSize*(text: string): nimkitTypes.Size =
  text.textNaturalSize(
    initAppearance().resolveTextStyle(
      controlStyle(srTextField), color(0.08, 0.09, 0.11, 1.0), insets(0.0)
    )
  )

proc runePrefix(text: string, count: int): string =
  var index = 0
  for rune in text.runes:
    if index >= count:
      break
    result.add rune.toUTF8()
    inc index

proc estimatedClipRunes(
    layout: GlyphArrangement, budget: float32, runeCount: int
): int =
  ## Runes before the first glyph that ends past `budget`, from one layout.
  result = runeCount
  for glyphIndex in 0 ..< layout.arrangedGlyphs.len:
    let glyph = layout.arrangedGlyphs[glyphIndex]
    if glyph.rect.x + glyph.rect.w > budget:
      result = min(result, glyph.source.runeStart)
  result = max(result, 0)

proc clippedText*(text: string, width: float32, style: TextStyle): string =
  if text.len == 0 or width <= 0.0'f32:
    return ""
  let runeCount = text.runeLen()
  # Glyphs are rarely narrower than a fifth of the font size, so a prefix of
  # this many runes overflows whenever the visible text does. Shaping only the
  # prefix keeps long strings in narrow cells cheap; if it fits after all, the
  # whole text is measured.
  let visibleRunes = int(width / max(style.fontSize * 0.2'f32, 1.0'f32)) + 2
  var natural: tuple[layout: GlyphArrangement, size: nimkitTypes.Size]
  if visibleRunes < runeCount:
    natural = naturalTextLayout(text.runePrefix(visibleRunes), style)
  if visibleRunes >= runeCount or natural.size.width <= width:
    natural = naturalTextLayout(text, style)
    if natural.size.width <= width:
      return text
  let ellipsisWidth = TextEllipsis.textNaturalSize(style).width
  if ellipsisWidth > width:
    return ""

  proc fits(count: int): bool =
    (text.runePrefix(count) & TextEllipsis).textNaturalSize(style).width <= width

  # Each probe typesets the prefix, so start from the cut the full layout's
  # glyph geometry predicts and confirm it, instead of bisecting from scratch.
  # Kerning against the ellipsis or reshaping at the cut can move the answer
  # by a rune or two; bisect the remaining bracket in that case.
  var
    low = 0
    high = runeCount
  let estimate = clamp(
    natural.layout.estimatedClipRunes(width - ellipsisWidth, runeCount), low, high
  )
  if fits(estimate):
    low = estimate
    if estimate < high:
      if fits(estimate + 1):
        low = estimate + 1
      else:
        high = estimate
  else:
    high = estimate - 1
    if high > low:
      if fits(high):
        low = high
      else:
        dec high
  while low < high:
    let middle = (low + high + 1) div 2
    if fits(middle):
      low = middle
    else:
      high = middle - 1
  if low == 0:
    TextEllipsis
  else:
    text.runePrefix(low) & TextEllipsis

proc clippedText*(text: string, width: float32): string =
  text.clippedText(
    width,
    initAppearance().resolveTextStyle(
      controlStyle(srTextField), color(0.08, 0.09, 0.11, 1.0), insets(0.0)
    ),
  )

proc wrappedLineHeight(style: TextStyle, font: FontRef): float32 =
  max(style.fontSize, font.fontLineHeight())

proc wrappedLines(text: string, width: float32, font: FontRef): GlyphArrangement =
  typesetForMeasurement(
    bumpy.rect(0.0, 0.0, max(width, 1.0'f32), 100000.0),
    [(fs(font, fill(color(0.0, 0.0, 0.0, 1.0).rgba)), text)],
    hAlign = Left,
    vAlign = Top,
    minContent = false,
    wrap = true,
  )

proc wrappedTextSize*(
    text: string, width: float32, style: TextStyle
): nimkitTypes.Size =
  ## The size `text` needs when wrapped to `width`: the widest line, and a
  ## line height for each line, as `wrappedTextLayout` draws them.
  let
    font = style.fontFor()
    layout = text.wrappedLines(width, font)
  initSize(
    min(max(layout.bounding.w, layout.maxSize.x), width),
    style.wrappedLineHeight(font) * float32(max(layout.lines.len, 1)),
  )

proc wrappedTextLayout*(
    rect: nimkitTypes.Rect, text: string, style: TextStyle, alignment = taLeft
): GlyphArrangement =
  ## Wraps `text` to the width of `rect`, starting at its top. When the lines
  ## need more height than `rect` has, the text is cut so that it ends in an
  ## ellipsis on the last line that fits.
  let
    font = style.fontFor()
    width = rect.size.width
    maximumLines =
      max(int(rect.size.height / style.wrappedLineHeight(font) + 0.01'f32), 1)
  proc fits(candidate: string): bool =
    candidate.wrappedLines(width, font).lines.len <= maximumLines

  var visible = text
  if not text.fits():
    # Cut the source text, not the laid-out glyphs: a glyph such as a
    # ligature can stand for several characters.
    var
      low = 0
      high = text.runeLen()
    while low < high:
      let middle = (low + high + 1) div 2
      if (text.runePrefix(middle) & TextEllipsis).fits():
        low = middle
      else:
        high = middle - 1
    visible = text.runePrefix(low).strip(leading = false) & TextEllipsis
  typeset(
    rect.toFigRect,
    [(fs(font, fill(style.color.rgba)), visible)],
    hAlign = alignment.toFontHorizontal,
    vAlign = Top,
    minContent = false,
    wrap = true,
  )

proc textNode(
    rect: nimkitTypes.Rect, text: string, style: TextStyle, alignment = taLeft
): Fig =
  Fig(
    kind: nkText,
    screenBox: rect.toFigRect,
    textLayout: textLayout(rect, text, style, alignment),
  )

proc textNode(
    rect: nimkitTypes.Rect, text: string, color: nimkitTypes.Color, alignment = taLeft
): Fig =
  textNode(
    rect,
    text,
    initAppearance().resolveTextStyle(controlStyle(srTextField), color, insets(0.0)),
    alignment,
  )

proc textNode(rect: nimkitTypes.Rect, layout: GlyphArrangement): Fig =
  Fig(kind: nkText, screenBox: rect.toFigRect, textLayout: layout)

proc imageNode(rect: nimkitTypes.Rect, image: ImageResource, fillValue: Fill): Fig =
  Fig(
    kind: nkImage,
    screenBox: rect.toFigRect,
    image: ImageStyle(id: image.imageId(), fill: fillValue),
  )

proc selectTextNode(
    node: var Fig, selectedLocation, selectedLength: int, color: nimkitTypes.Color
) =
  let count = node.textLayout.selectionRects.len
  if selectedLength == 0 or count == 0:
    return

  let
    first = min(max(selectedLocation, 0), count)
    last = min(first + max(selectedLength, 0), count)
  if first >= last or first > high(int16).int:
    return

  node.flags.incl NfSelectText
  node.fill = fill(color.rgba)
  node.selectionRange = first.int16 .. min(last - 1, high(int16).int).int16

proc caretRect*(
    textRect: nimkitTypes.Rect, layout: GlyphArrangement, insertionPoint: int
): nimkitTypes.Rect =
  let index = max(insertionPoint, 0)
  let carets = layout.caretPositionsFor(index)
  if carets.len > 0:
    var caret = carets[0]
    for candidate in carets:
      if candidate.lineIndex > caret.lineIndex:
        caret = candidate
    return rect(
      textRect.origin.x + caret.rect.x,
      textRect.origin.y + caret.rect.y,
      1.0,
      caret.rect.h,
    )

  if layout.selectionRects.len > 0:
    let rect =
      if index <= 0:
        layout.selectionRects[0]
      else:
        layout.selectionRects[min(index - 1, layout.selectionRects.high)]
    let x =
      if index <= 0:
        rect.x
      else:
        min(rect.x + rect.w, textRect.size.width - 1.0'f32)
    return rect(textRect.origin.x + x, textRect.origin.y + rect.y, 1.0, rect.h)

  let
    fontSize = defaultFontSize()
    font = defaultFont(fontSize)
    lineHeight = max(fontSize, font.fontLineHeight())
  rect(
    textRect.origin.x,
    textRect.origin.y + max((textRect.size.height - lineHeight) / 2.0'f32, 0.0),
    1.0,
    min(lineHeight, textRect.size.height),
  )

proc initDrawContext*(): DrawContext =
  result = DrawContext(
    xRenders: Renders(layers: initOrderedTable[ZLevel, RenderList]()),
    xLayer: DefaultDrawLevel,
    xResources: initRenderResourceManifest(),
    xActiveSlot: -1,
  )
  result.xRenders.layers[DefaultDrawLevel] = RenderList()

proc beginDraw*(
    context: DrawContext,
    parent: FigIdx,
    viewParent: FigIdx,
    renderOrigin: nimkitTypes.Point,
    bounds: nimkitTypes.Rect,
    visibleRect: nimkitTypes.Rect,
    appearance: Appearance,
    layer = DefaultDrawLevel,
) =
  context.xCapturesSlots = false
  context.xSlotCaptures.setLen(0)
  context.xActiveSlot = -1
  context.xLayer = layer
  context.xParent = parent
  context.xViewParent = viewParent
  context.xRenderOrigin = renderOrigin
  context.xBounds = bounds
  context.xVisibleRect = visibleRect
  context.xUsesVisibleRect = false
  context.xAppearance = appearance

proc beginRenderSlotCapture*(
    context: DrawContext,
    shell: Fig,
    renderOrigin: nimkitTypes.Point,
    bounds: nimkitTypes.Rect,
    visibleRect: nimkitTypes.Rect,
    appearance: Appearance,
    defaultRevision: uint64,
    cachedRevisions: Table[RenderSlotId, uint64],
    forcedSlots: openArray[RenderSlotId],
    forceAll = false,
    layer = DefaultDrawLevel,
) =
  ## Prepares a view draw whose named outputs become independently retained slots.
  context.xRenders = nil
  context.xResources = nil
  context.xLayer = layer
  context.xParent = (-1).FigIdx
  context.xViewParent = (-1).FigIdx
  context.xRenderOrigin = renderOrigin
  context.xBounds = bounds
  context.xVisibleRect = visibleRect
  context.xUsesVisibleRect = false
  context.xAppearance = appearance
  context.xCapturesSlots = true
  context.xSlotShell = shell
  context.xDefaultSlotRevision = defaultRevision
  context.xCachedSlotRevisions = cachedRevisions
  context.xForcedSlots = initTable[RenderSlotId, bool]()
  for slot in forcedSlots:
    context.xForcedSlots[slot] = true
  context.xForceAllSlots = forceAll
  context.xSlotCaptures.setLen(0)
  context.xActiveSlot = -1

proc renderSlotIndex(context: DrawContext, slot: RenderSlotId): int =
  for index, capture in context.xSlotCaptures:
    if capture.slotId == slot:
      return index
  -1

proc activateRenderSlot(context: DrawContext, index: int) =
  context.xActiveSlot = index
  if index < 0 or not context.xSlotCaptures[index].captured:
    context.xRenders = nil
    context.xResources = nil
    context.xParent = (-1).FigIdx
    context.xViewParent = (-1).FigIdx
    return
  context.xRenders = context.xSlotCaptures[index].renders
  context.xResources = context.xSlotCaptures[index].resources
  context.xParent = context.xRenders.layers[context.xLayer].rootIds[0]
  context.xViewParent = (-1).FigIdx

proc cachedRenderSlotRevision*(context: DrawContext, slot: RenderSlotId): uint64 =
  ## Returns the previous slot revision, or zero when there is no reusable capture.
  ## Geometry invalidation is checked separately by `beginRenderSlot`.
  if context.xCapturesSlots and not context.xForceAllSlots:
    result = context.xCachedSlotRevisions.getOrDefault(slot)

proc beginRenderSlot*(
    context: DrawContext,
    slot: RenderSlotId,
    revision: uint64,
    position = rspBeforeSubviews,
): bool =
  ## Selects one stable drawing slot and reports whether it needs recapturing.
  ##
  ## Callers must only emit drawing operations when this returns `true`. Every
  ## draw must enumerate all of its current slots so removed slots can be detached.
  if context.isNil:
    raise newException(ValueError, "cannot draw a render slot with a nil context")
  if not context.xCapturesSlots:
    return true
  var index = context.renderSlotIndex(slot)
  if index >= 0:
    let capture = context.xSlotCaptures[index]
    if capture.revision != revision or capture.position != position:
      raise newException(
        ValueError, "a render slot cannot change revision or position within one draw"
      )
  else:
    let captured =
      context.xForceAllSlots or slot in context.xForcedSlots or
      slot notin context.xCachedSlotRevisions or
      context.xCachedSlotRevisions[slot] != revision
    var renders: Renders
    var resources: RenderResourceManifest
    if captured:
      renders = Renders(layers: initOrderedTable[ZLevel, RenderList]())
      renders.layers[context.xLayer] = RenderList()
      discard renders.addRoot(context.xLayer, context.xSlotShell)
      resources = initRenderResourceManifest()
    context.xSlotCaptures.add RenderSlotCapture(
      slotId: slot,
      position: position,
      revision: revision,
      captured: captured,
      renders: renders,
      resources: resources,
    )
    index = context.xSlotCaptures.high
  context.activateRenderSlot(index)
  context.xSlotCaptures[index].captured

proc ensureDefaultRenderSlot(context: DrawContext) =
  if context.xCapturesSlots and context.xActiveSlot < 0:
    discard context.beginRenderSlot(
      0.RenderSlotId, context.xDefaultSlotRevision, rspBeforeSubviews
    )

proc takeRenderSlotCaptures*(context: DrawContext): seq[RenderSlotCapture] =
  ## Moves the ordered slot captures out of a completed retained view draw.
  if context.isNil or not context.xCapturesSlots:
    return
  if context.xSlotCaptures.len == 0:
    discard context.beginRenderSlot(
      0.RenderSlotId, context.xDefaultSlotRevision, rspBeforeSubviews
    )
  result = move context.xSlotCaptures
  context.xActiveSlot = -1
  context.xRenders = nil
  context.xResources = nil

proc renderList*(context: DrawContext): RenderList =
  context.ensureDefaultRenderSlot()
  if context.xRenders.isNil:
    return RenderList()
  if DefaultDrawLevel in context.xRenders.layers:
    return context.xRenders.layers[DefaultDrawLevel]
  RenderList()

proc renderParent*(context: DrawContext): FigIdx =
  context.ensureDefaultRenderSlot()
  context.xParent

proc renderLayer*(context: DrawContext): ZLevel =
  context.xLayer

proc renderViewParent*(context: DrawContext): FigIdx =
  context.ensureDefaultRenderSlot()
  context.xViewParent

proc renders*(context: DrawContext): Renders =
  context.ensureDefaultRenderSlot()
  context.xRenders

proc resources*(context: DrawContext): RenderResourceManifest =
  context.ensureDefaultRenderSlot()
  context.xResources

proc appearance*(context: DrawContext): Appearance =
  context.xAppearance

proc renderRectFor*(context: DrawContext, rect: nimkitTypes.Rect): nimkitTypes.Rect =
  nimkitTypes.rect(
    context.xRenderOrigin.x + rect.origin.x,
    context.xRenderOrigin.y + rect.origin.y,
    rect.size.width,
    rect.size.height,
  )

proc renderPointFor(context: DrawContext, point: nimkitTypes.Point): nimkitTypes.Point =
  nimkitTypes.initPoint(
    context.xRenderOrigin.x + point.x, context.xRenderOrigin.y + point.y
  )

proc viewPointFor*(
    context: DrawContext, renderedPoint: nimkitTypes.Point
): nimkitTypes.Point =
  ## Converts a rendered point, such as a corner of `renderRectFor`, back to view
  ## coordinates for `addRenderLine` and `addRenderCircle`.
  nimkitTypes.initPoint(
    renderedPoint.x - context.xRenderOrigin.x, renderedPoint.y - context.xRenderOrigin.y
  )

proc bounds*(context: DrawContext): nimkitTypes.Rect =
  context.ensureDefaultRenderSlot()
  if context.xCapturesSlots and context.xActiveSlot >= 0:
    context.xSlotCaptures[context.xActiveSlot].usesBounds = true
  context.xBounds

proc visibleRect*(context: DrawContext): nimkitTypes.Rect =
  context.ensureDefaultRenderSlot()
  context.xUsesVisibleRect = true
  if context.xCapturesSlots and context.xActiveSlot >= 0:
    context.xSlotCaptures[context.xActiveSlot].usesVisibleRect = true
  context.xVisibleRect

proc bufferedVisibleRect*(
    context: DrawContext, screens = 1.0'f32, maximumPadding = 360.0'f32
): nimkitTypes.Rect =
  ## Draw the entire returned region. A retained slot may be reused while
  ## vertical scrolling stays inside it. Exact visibleRect reads still win.
  ## Cap both sides in logical points. The renderer visits every buffered
  ## glyph each frame, even when the viewport clips its pixels.
  if screens <= 0 or maximumPadding <= 0:
    return context.visibleRect()
  context.ensureDefaultRenderSlot()
  context.xUsesVisibleRect = true
  result = context.xVisibleRect
  let padding = min(result.h * screens, maximumPadding)
  if context.xCapturesSlots and context.xActiveSlot >= 0:
    let slot = addr context.xSlotCaptures[context.xActiveSlot]
    if slot[].verticalBuffer == 0 or padding < slot[].verticalBuffer:
      slot[].verticalBuffer = padding
  result.y -= padding
  result.h += 2 * padding

proc drawingDependsOnVisibleRect*(context: DrawContext): bool =
  ## Reports whether the current drawing read its dynamically clipped bounds.
  not context.isNil and context.xUsesVisibleRect

proc addFig*(
    context: DrawContext, layer: ZLevel, parent: FigIdx, node: Fig
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  if context.xRenders.isNil:
    raise newException(ValueError, "cannot draw an unchanged render slot")
  if parent == (-1).FigIdx:
    context.xRenders.addRoot(layer, node)
  else:
    context.xRenders.addChild(layer, parent, node)

proc addFig*(context: DrawContext, parent: FigIdx, node: Fig): FigIdx {.discardable.} =
  context.addFig(context.xLayer, parent, node)

proc addFig*(context: DrawContext, node: Fig): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.addFig(context.xParent, node)

proc addRenderRectangle*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    fillValue: Fill,
    strokeColor = color(0.0, 0.0, 0.0, 0.0),
    strokeWidth = 0.0'f32,
    cornerRadius = 0.0'f32,
    shadows: openArray[BoxShadow] = [],
    clips = false,
    maskContent = false,
    roundedCorners: set[DirectionCorners] = AllCorners,
    lightMaskContent = false,
    cornerRadii = initCornerRadii(0.0'f32),
): FigIdx {.discardable.} =
  # FigDraw skips shadows without blur or spread. Paint hard offset silhouettes
  # as siblings so the face's content mask does not clip them.
  for index in countdown(shadows.len - 1, 0):
    let shadow = shadows[index]
    if shadow.isHardDropShadow() and shadow.color.a > 0:
      discard context.addFig(
        layer,
        parent,
        rectangleNode(
          nimkitTypes.rect(rect.x + shadow.x, rect.y + shadow.y, rect.w, rect.h),
          fill(shadow.color.rgba),
          shadow.color,
          strokeWidth,
          cornerRadius,
          roundedCorners = roundedCorners,
          cornerRadii = cornerRadii,
        ),
      )
  context.addFig(
    layer,
    parent,
    rectangleNode(
      rect, fillValue, strokeColor, strokeWidth, cornerRadius, shadows, clips,
      maskContent, roundedCorners, lightMaskContent, cornerRadii,
    ),
  )

proc addRenderRectangle*(
    context: DrawContext,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    fillValue: Fill,
    strokeColor = color(0.0, 0.0, 0.0, 0.0),
    strokeWidth = 0.0'f32,
    cornerRadius = 0.0'f32,
    shadows: openArray[BoxShadow] = [],
    clips = false,
    maskContent = false,
    roundedCorners: set[DirectionCorners] = AllCorners,
    lightMaskContent = false,
    cornerRadii = initCornerRadii(0.0'f32),
): FigIdx {.discardable.} =
  context.addRenderRectangle(
    context.xLayer, parent, rect, fillValue, strokeColor, strokeWidth, cornerRadius,
    shadows, clips, maskContent, roundedCorners, lightMaskContent, cornerRadii,
  )

proc addRenderRectangle*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    fillValue: Fill,
    strokeColor = color(0.0, 0.0, 0.0, 0.0),
    strokeWidth = 0.0'f32,
    cornerRadius = 0.0'f32,
    shadows: openArray[BoxShadow] = [],
    clips = false,
    maskContent = false,
    roundedCorners: set[DirectionCorners] = AllCorners,
    lightMaskContent = false,
    cornerRadii = initCornerRadii(0.0'f32),
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.addRenderRectangle(
    context.xParent, rect, fillValue, strokeColor, strokeWidth, cornerRadius, shadows,
    clips, maskContent, roundedCorners, lightMaskContent, cornerRadii,
  )

proc addRenderBackdropBlur*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    tint: Fill,
    blurRadius: float32,
    cornerRadius = 0.0'f32,
    cornerRadii = initCornerRadii(0.0'f32),
): FigIdx {.discardable.} =
  ## Add a rounded Figdraw backdrop blur with an optional color tint.
  context.addFig(
    layer,
    parent,
    Fig(
      kind: nkBackdropBlur,
      screenBox: rect.toFigRect,
      fill: tint,
      corners:
        if cornerRadii.isZero:
          uniformCornerRadii(cornerRadius, AllCorners)
        else:
          cornerRadii.figCornerRadii(),
      backdropBlur: BackdropBlurStyle(blur: max(blurRadius, 0.0'f32)),
    ),
  )

proc addRenderBackdropBlur*(
    context: DrawContext,
    layer: ZLevel,
    rect: nimkitTypes.Rect,
    tint: Fill,
    blurRadius: float32,
    cornerRadius = 0.0'f32,
    cornerRadii = initCornerRadii(0.0'f32),
): FigIdx {.discardable.} =
  context.addRenderBackdropBlur(
    layer, (-1).FigIdx, rect, tint, blurRadius, cornerRadius, cornerRadii
  )

proc addRenderLine*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    start, stop: nimkitTypes.Point,
    fillValue: Fill,
    weight: float32,
): FigIdx {.discardable.} =
  let
    renderedStart = context.renderPointFor(start)
    renderedStop = context.renderPointFor(stop)
  context.addFig(
    layer,
    parent,
    figLine(
      renderedStart.x, renderedStart.y, renderedStop.x, renderedStop.y, fillValue,
      weight, layer,
    ),
  )

proc addRenderLine*(
    context: DrawContext,
    parent: FigIdx,
    start, stop: nimkitTypes.Point,
    fillValue: Fill,
    weight: float32,
): FigIdx {.discardable.} =
  context.addRenderLine(context.xLayer, parent, start, stop, fillValue, weight)

proc addRenderLine*(
    context: DrawContext,
    start, stop: nimkitTypes.Point,
    fillValue: Fill,
    weight: float32,
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.addRenderLine(context.xParent, start, stop, fillValue, weight)

proc addRenderCircle*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    center: nimkitTypes.Point,
    fillValue: Fill,
    radius: float32,
): FigIdx {.discardable.} =
  let renderedCenter = context.renderPointFor(center)
  context.addFig(
    layer,
    parent,
    figCircle(renderedCenter.x, renderedCenter.y, fillValue, radius, layer),
  )

proc addRenderCircle*(
    context: DrawContext,
    parent: FigIdx,
    center: nimkitTypes.Point,
    fillValue: Fill,
    radius: float32,
): FigIdx {.discardable.} =
  context.addRenderCircle(context.xLayer, parent, center, fillValue, radius)

proc addRenderCircle*(
    context: DrawContext, center: nimkitTypes.Point, fillValue: Fill, radius: float32
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.addRenderCircle(context.xParent, center, fillValue, radius)

proc addRenderDrawable*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    drawOps: DrawOps,
    fillValue: Fill,
    stroke = RenderStroke(),
    drawSteps = 0'u16,
    drawAa = 0.0'f32,
): FigIdx {.discardable.} =
  ## Adds one FigDraw drawable node that shares `drawOps` with the caller.
  ## The node and the caller reference the same storage until either side
  ## edits it, so retained operations are not copied on each redraw.
  context.addFig(
    layer,
    parent,
    Fig(
      kind: nkDrawable,
      screenBox: context.renderRectFor(rect).toFigRect,
      fill: fillValue,
      drawStroke: stroke,
      drawSteps: drawSteps,
      drawAa: drawAa,
      drawOps: drawOps,
    ),
  )

proc addRenderDrawable*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    drawOps: openArray[DrawableOp],
    fillValue: Fill,
    stroke = RenderStroke(),
    drawSteps = 0'u16,
    drawAa = 0.0'f32,
): FigIdx {.discardable.} =
  ## Adds one FigDraw drawable node containing caller-provided primitive operations.
  context.addRenderDrawable(
    layer, parent, rect, toDrawOps(@drawOps), fillValue, stroke, drawSteps, drawAa
  )

proc addRenderDrawable*(
    context: DrawContext,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    drawOps: openArray[DrawableOp],
    fillValue: Fill,
    stroke = RenderStroke(),
    drawSteps = 0'u16,
    drawAa = 0.0'f32,
): FigIdx {.discardable.} =
  context.addRenderDrawable(
    context.xLayer, parent, rect, drawOps, fillValue, stroke, drawSteps, drawAa
  )

proc addRenderDrawable*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    drawOps: openArray[DrawableOp],
    fillValue: Fill,
    stroke = RenderStroke(),
    drawSteps = 0'u16,
    drawAa = 0.0'f32,
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.addRenderDrawable(
    context.xParent, rect, drawOps, fillValue, stroke, drawSteps, drawAa
  )

proc addRenderTranslation*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    translation: nimkitTypes.Point,
): FigIdx {.discardable.} =
  context.addFig(layer, parent, translationNode(rect, translation))

proc addRenderTranslation*(
    context: DrawContext,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    translation: nimkitTypes.Point,
): FigIdx {.discardable.} =
  context.addRenderTranslation(context.xLayer, parent, rect, translation)

proc addRectangle*(
    context: DrawContext, rect: nimkitTypes.Rect, fillValue: Fill
): FigIdx {.discardable.} =
  context.addFig(rectangleNode(context.renderRectFor(rect), fillValue))

proc addText*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    text: string,
    style: TextStyle,
    alignment = taLeft,
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  let renderedRect = context.renderRectFor(rect)
  let layout = textLayout(renderedRect, text, style, alignment)
  context.xResources.addFonts(layout)
  context.addFig(textNode(renderedRect, layout))

proc addText*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    text: string,
    color: nimkitTypes.Color,
    alignment = taLeft,
): FigIdx {.discardable.} =
  context.addText(
    rect,
    text,
    context.appearance.resolveTextStyle(controlStyle(srTextField), color, insets(0.0)),
    alignment,
  )

proc addText*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    text: string,
    style: TextStyle,
    alignment = taLeft,
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  let renderedRect = context.renderRectFor(rect)
  let layout = textLayout(renderedRect, text, style, alignment)
  context.xResources.addFonts(layout)
  context.addFig(layer, parent, textNode(renderedRect, layout))

proc addText*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    text: string,
    color: nimkitTypes.Color,
    alignment = taLeft,
): FigIdx {.discardable.} =
  context.addText(
    layer,
    parent,
    rect,
    text,
    context.appearance.resolveTextStyle(controlStyle(srTextField), color, insets(0.0)),
    alignment,
  )

proc addText*(
    context: DrawContext, rect: nimkitTypes.Rect, layout: GlyphArrangement
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.xResources.addFonts(layout)
  context.addFig(textNode(context.renderRectFor(rect), layout))

proc addText*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    layout: GlyphArrangement,
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.xResources.addFonts(layout)
  context.addFig(layer, parent, textNode(context.renderRectFor(rect), layout))

proc addImage*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    image: ImageResource,
    tint = color(1.0, 1.0, 1.0, 1.0),
): FigIdx {.discardable.} =
  if image.isNil:
    return (-1).FigIdx
  context.ensureDefaultRenderSlot()
  context.xResources.addImage(image)
  context.addFig(imageNode(context.renderRectFor(rect), image, fill(tint.rgba)))

proc addImage*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    image: ImageResource,
    tint = color(1.0, 1.0, 1.0, 1.0),
): FigIdx {.discardable.} =
  if image.isNil:
    return (-1).FigIdx
  context.ensureDefaultRenderSlot()
  context.xResources.addImage(image)
  context.addFig(
    layer, parent, imageNode(context.renderRectFor(rect), image, fill(tint.rgba))
  )

proc appendSvg(
    list: var RenderList,
    resources: var RenderResourceManifest,
    layer: ZLevel,
    parent: FigIdx,
    target: bumpy.Rect,
    svg: SvgMtsdfResource,
    tint: Option[Fill],
    strokeWeight, sdThreshold: float32,
): FigIdx =
  let first = list.nodes.len
  try:
    result =
      if tint.isSome:
        figSvg.addSvgMtsdf(
          list, target, svg, tint.get(), parent, strokeWeight, sdThreshold
        )
      else:
        figSvg.addSvgMtsdf(list, target, svg, parent, strokeWeight, sdThreshold)
  finally:
    # Keep the images actually emitted by FigDraw, including draw-time fallbacks.
    for index in first ..< list.nodes.len:
      list.nodes[index].zlevel = layer
      case list.nodes[index].kind
      of nkText:
        resources.addFonts(list.nodes[index].textLayout)
      of nkImage:
        resources.addImage(list.nodes[index].image.id)
      of nkMsdfImage:
        resources.addImage(list.nodes[index].msdfImage.id)
      of nkMtsdfImage:
        resources.addImage(list.nodes[index].mtsdfImage.id)
      else:
        discard

proc addSvgMtsdfLayers(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    svg: SvgMtsdfResource,
    tint: Option[Fill],
    strokeWeight, sdThreshold: float32,
): FigIdx =
  if svg.layers.len == 0 or svg.size.x <= 0.0'f32 or svg.size.y <= 0.0'f32:
    return (-1).FigIdx
  context.ensureDefaultRenderSlot()
  if context.xRenders.isNil:
    raise newException(ValueError, "cannot draw an unchanged render slot")
  context.xRenders[layer].appendSvg(
    context.xResources,
    layer,
    parent,
    context.renderRectFor(rect).toFigRect,
    svg,
    tint,
    strokeWeight,
    sdThreshold,
  )

proc addSvgMtsdf*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    svg: SvgMtsdfResource,
    strokeWeight = 0.0'f32,
    sdThreshold = 0.5'f32,
): FigIdx {.discardable.} =
  ## Draws an SVG using its source fill and stroke colors.
  context.addSvgMtsdfLayers(
    layer, parent, rect, svg, none(Fill), strokeWeight, sdThreshold
  )

proc addSvgMtsdf*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    svg: SvgMtsdfResource,
    fillValue: Fill,
    strokeWeight = 0.0'f32,
    sdThreshold = 0.5'f32,
): FigIdx {.discardable.} =
  ## Draws an SVG with one caller-selected tint replacing its source paints.
  context.addSvgMtsdfLayers(
    layer, parent, rect, svg, some(fillValue), strokeWeight, sdThreshold
  )

proc addSvgMtsdf*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    svg: SvgMtsdfResource,
    strokeWeight = 0.0'f32,
    sdThreshold = 0.5'f32,
): FigIdx {.discardable.} =
  ## Draws an SVG using its source fill and stroke colors.
  context.ensureDefaultRenderSlot()
  context.addSvgMtsdf(
    context.xLayer, context.xParent, rect, svg, strokeWeight, sdThreshold
  )

proc addSvgMtsdf*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    svg: SvgMtsdfResource,
    fillValue: Fill,
    strokeWeight = 0.0'f32,
    sdThreshold = 0.5'f32,
    rotation = 0.0'f32,
): FigIdx {.discardable.} =
  ## Draws an SVG with one caller-selected tint replacing its source paints.
  ## `rotation` turns it clockwise around the middle of `rect`, in degrees.
  context.ensureDefaultRenderSlot()
  var parent = context.xParent
  if rotation != 0.0'f32:
    parent = context.addFig(
      Fig(
        kind: nkTransform,
        screenBox: context.renderRectFor(rect).toFigRect,
        rotation: rotation,
      )
    )
  context.addSvgMtsdf(
    context.xLayer, parent, rect, svg, fillValue, strokeWeight, sdThreshold
  )

proc addSelectedText*(
    context: DrawContext,
    rect: nimkitTypes.Rect,
    layout: GlyphArrangement,
    selectedLocation, selectedLength: int,
    selectionColor: nimkitTypes.Color,
): FigIdx {.discardable.} =
  context.ensureDefaultRenderSlot()
  context.xResources.addFonts(layout)
  var node = textNode(context.renderRectFor(rect), layout)
  node.selectTextNode(selectedLocation, selectedLength, selectionColor)
  context.addFig(node)

proc addFocusRing*(
    context: DrawContext,
    layer: ZLevel,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    box: ControlBoxStyle,
) =
  if box.focusRingWidth <= 0.0'f32:
    return
  let ringRect = rect.inset(insets(box.focusRingInset))
  if ringRect.isEmpty:
    return
  discard context.addRenderRectangle(
    layer,
    parent,
    ringRect,
    color(0.0, 0.0, 0.0, 0.0),
    box.focusRingColor,
    box.focusRingWidth,
    max(box.cornerRadius - box.focusRingInset, 0.0'f32),
    cornerRadii = box.cornerRadii.inset(box.focusRingInset),
  )

proc addFocusRing*(context: DrawContext, rect: nimkitTypes.Rect, box: ControlBoxStyle) =
  context.ensureDefaultRenderSlot()
  let parent =
    if box.focusRingInset < 0.0'f32: context.xViewParent else: context.xParent
  context.addFocusRing(context.xLayer, parent, rect, box)

proc addFocusRing*(
    context: DrawContext, layer: ZLevel, rect: nimkitTypes.Rect, box: ControlBoxStyle
) =
  context.addFocusRing(layer, (-1).FigIdx, rect, box)

proc addComboBoxArrow*(
    context: DrawContext,
    parent: FigIdx,
    rect: nimkitTypes.Rect,
    color: nimkitTypes.Color,
) =
  if rect.size.width <= 0.0'f32 or rect.size.height <= 0.0'f32:
    return
  let
    width = max(min(rect.size.width * 0.32'f32, 7.0'f32), 4.0'f32)
    centerX = rect.origin.x + rect.size.width * 0.5'f32
    centerY = rect.origin.y + rect.size.height * 0.5'f32
    topY = centerY - 1.0'f32
  discard context.addRenderRectangle(
    parent, rect(centerX - width * 0.50'f32, topY, width, 1.0'f32), color
  )
  discard context.addRenderRectangle(
    parent,
    rect(centerX - width * 0.35'f32, topY + 1.0'f32, width * 0.70'f32, 1.0'f32),
    color,
  )
  discard context.addRenderRectangle(
    parent,
    rect(centerX - width * 0.20'f32, topY + 2.0'f32, width * 0.40'f32, 1.0'f32),
    color,
  )

proc addComboBoxArrow*(
    context: DrawContext, rect: nimkitTypes.Rect, color: nimkitTypes.Color
) =
  context.ensureDefaultRenderSlot()
  context.addComboBoxArrow(context.xParent, rect, color)
