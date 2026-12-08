## Process-wide glyph rendering options shared by every Merenda renderer.
##
## The application thread publishes the chosen settings and each renderer,
## including one on a dedicated render thread, applies them before it draws a
## frame. Glyph images are cached per option combination, so a change only
## rasterizes glyphs for the new combination.

import std/[atomics, os, strutils]

import figdraw

type
  GlyphPositioning* = enum
    ## How glyphs are placed between device pixels.
    gpAutomatic = "automatic"
      ## Subpixel glyphs on low-resolution displays, standard placement on
      ## high-resolution displays.
    gpStandard = "standard" ## Draw each glyph image at its exact fractional position.
    gpSubpixelShift = "subpixel-shift"
      ## Snap glyphs to device pixels and shift their sampling by the remainder.
    gpSubpixelGlyphs = "subpixel-glyphs"
      ## Snap glyphs to device pixels and rasterize each fractional offset.

  TextRenderingSettings* = object
    ## Glyph rendering choices presented in Merenda Settings.
    positioning*: GlyphPositioning
    lcdFiltering*: bool

  ResolvedTextRendering* = object
    ## The FigDraw text flags a renderer uses for a particular pixel density.
    lcdFiltering*: bool
    subpixelPositioning*: bool
    subpixelGlyphVariants*: bool

const
  HighResolutionScale* = 1.5'f32
    ## Device pixels per point at which a display counts as high resolution.
  TextRenderingPublishedBit = 0x8'u32
  TextRenderingLcdBit = 0x4'u32
  TextRenderingPositioningMask = 0x3'u32
  FigDrawSubpixelPositioningEnv = "FIGDRAW_TEXT_SUBPIXEL_POSITIONING"

var publishedTextRendering: Atomic[uint32]

let
  environmentSetsSubpixelPositioning =
    getEnv(FigDrawSubpixelPositioningEnv).strip().len > 0
  environmentSubpixelPositioning = runtimeTextSubpixelPositioningRequested()
  environmentSubpixelGlyphVariants = runtimeTextSubpixelGlyphVariantsRequested()

func isHighResolution*(pixelScale: float32): bool =
  ## Whether `pixelScale` device pixels per point is a high-resolution density.
  pixelScale >= HighResolutionScale

func resolutionTitle*(pixelScale: float32): string =
  ## A short description of the display density for logs and settings.
  if pixelScale.isHighResolution: "high resolution" else: "low resolution"

proc defaultTextRenderingSettings*(): TextRenderingSettings =
  ## Automatic positioning, with LCD filtering from FigDraw's environment flag.
  result.positioning = gpAutomatic
  result.lcdFiltering = runtimeTextLcdFilteringRequested()

func encode(settings: TextRenderingSettings): uint32 =
  result = TextRenderingPublishedBit or settings.positioning.ord.uint32
  if settings.lcdFiltering:
    result = result or TextRenderingLcdBit

proc currentTextRendering*(): TextRenderingSettings =
  ## The settings most recently published for all renderers.
  let packed = publishedTextRendering.load(moAcquire)
  if (packed and TextRenderingPublishedBit) == 0:
    return defaultTextRenderingSettings()
  result.positioning = GlyphPositioning(packed and TextRenderingPositioningMask)
  result.lcdFiltering = (packed and TextRenderingLcdBit) != 0

proc publishTextRendering*(settings: TextRenderingSettings) =
  ## Make `settings` apply to the next frame of every renderer.
  publishedTextRendering.store(settings.encode(), moRelease)

proc resolve*(
    settings: TextRenderingSettings, pixelScale: float32
): ResolvedTextRendering {.gcsafe.} =
  ## Resolve the settings into FigDraw flags for `pixelScale` device pixels per point.
  ##
  ## Automatic positioning defers to FigDraw's subpixel environment flags when
  ## they are set, so existing debugging setups keep working.
  result.lcdFiltering = settings.lcdFiltering
  case settings.positioning
  of gpAutomatic:
    if environmentSetsSubpixelPositioning:
      result.subpixelPositioning = environmentSubpixelPositioning
      result.subpixelGlyphVariants = environmentSubpixelGlyphVariants
    elif not pixelScale.isHighResolution:
      result.subpixelPositioning = true
      result.subpixelGlyphVariants = true
  of gpStandard:
    discard
  of gpSubpixelShift:
    result.subpixelPositioning = true
  of gpSubpixelGlyphs:
    result.subpixelPositioning = true
    result.subpixelGlyphVariants = true

func title*(positioning: GlyphPositioning): string =
  case positioning
  of gpAutomatic: "Automatic"
  of gpStandard: "Standard"
  of gpSubpixelShift: "Subpixel shift"
  of gpSubpixelGlyphs: "Subpixel glyphs"

func summary*(rendering: ResolvedTextRendering): string =
  ## Describe the effective glyph rendering in a few words.
  result =
    if not rendering.subpixelPositioning:
      "standard glyph positioning"
    elif rendering.subpixelGlyphVariants:
      "subpixel glyphs"
    else:
      "subpixel shift"
  if rendering.lcdFiltering:
    result.add " with LCD filter"

proc textRenderingSupported*(): bool =
  ## Whether the active FigDraw backend implements the text rendering options.
  ##
  ## OpenGL and Vulkan honor them; Metal and the software renderer ignore them.
  when defined(merenda.softwareRenderer):
    false
  elif PreferredBackendKind == rbMetal:
    runtimeForceOpenGlRequested()
  else:
    true

proc applyTextRendering*[BackendState](renderer: FigRenderer[BackendState]) =
  ## Apply the published settings to `renderer` at the current UI scale.
  if renderer.isNil:
    return
  let wanted = currentTextRendering().resolve(figUiScale())
  if renderer.textLcdFiltering() != wanted.lcdFiltering:
    renderer.setTextLcdFiltering(wanted.lcdFiltering)
  if renderer.textSubpixelPositioning() != wanted.subpixelPositioning:
    renderer.setTextSubpixelPositioning(wanted.subpixelPositioning)
  if renderer.textSubpixelGlyphVariants() != wanted.subpixelGlyphVariants:
    renderer.setTextSubpixelGlyphVariants(wanted.subpixelGlyphVariants)
