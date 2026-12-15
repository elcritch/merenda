## Process-wide glyph rendering options shared by every Merenda renderer.
##
## The application thread publishes the chosen settings and each renderer,
## including one on a dedicated render thread, applies them before it draws a
## frame. Glyph images are cached per option combination, so a change only
## rasterizes glyphs for the new combination.

import std/[atomics, os, strutils]

import figdraw except parseSomePaint

export TextHinting

const DefaultTextHinting =
  when defined(macosx): TextHinting.None else: TextHinting.Light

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
    hinting*: TextHinting = DefaultTextHinting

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
  AutomaticUsesSubpixelGlyphs* = declared(transformPoint)
    ## Whether Automatic picks subpixel glyphs on low-resolution displays.
    ## FigDraw releases without device-pixel glyph snapping (before
    ## elcritch/figdraw#127) snap within each text box, which blurs text in
    ## boxes at fractional positions, so Automatic keeps standard positioning.

var
  publishedTextRendering: Atomic[uint32]
  textHintingRevision: Atomic[uint64]
  realizedTextRenderingSupport: Atomic[uint32]
    ## 0 until a renderer draws, then 1 when the last renderer honored the
    ## options and 2 when it ignored them.

when defined(macosx):
  # Apply the platform default before shaping starts, even without saved settings.
  setTextHinting(DefaultTextHinting)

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
  ## Platform hinting and automatic positioning, with FigDraw's LCD environment flag.
  TextRenderingSettings(
    positioning: gpAutomatic, lcdFiltering: runtimeTextLcdFilteringRequested()
  )

func encode(settings: TextRenderingSettings): uint32 =
  result = TextRenderingPublishedBit or settings.positioning.ord.uint32
  if settings.lcdFiltering:
    result = result or TextRenderingLcdBit

proc currentTextRendering*(): TextRenderingSettings =
  ## The settings most recently published for all renderers.
  let packed = publishedTextRendering.load(moAcquire)
  if (packed and TextRenderingPublishedBit) == 0:
    result = defaultTextRenderingSettings()
  else:
    result.positioning = GlyphPositioning(packed and TextRenderingPositioningMask)
    result.lcdFiltering = (packed and TextRenderingLcdBit) != 0
  result.hinting = textHinting()

func textHintingSupported*(): bool =
  ## HarfNim fits glyph outlines during layout, independently of the renderer.
  figdrawTextBackend == "harfnim"

proc currentTextHintingRevision*(): uint64 =
  ## Identifies the hinting setting used to build retained text layouts.
  textHintingRevision.load(moAcquire)

proc publishTextRendering*(settings: TextRenderingSettings) =
  ## Make `settings` apply to the next frame of every renderer.
  if settings.hinting != textHinting():
    setTextHinting(settings.hinting)
    when textHintingSupported():
      discard textHintingRevision.fetchAdd(1, moRelease)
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
    elif AutomaticUsesSubpixelGlyphs and not pixelScale.isHighResolution:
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

func supportsTextRendering*(kind: RendererBackendKind): bool =
  ## Whether a FigDraw backend honors the text rendering options. OpenGL and
  ## Vulkan do; Metal and the software renderer ignore them.
  kind in {rbOpenGL, rbVulkan}

proc recordTextRenderingSupport*(supported: bool) =
  ## Record whether the renderer that just drew honors the options.
  realizedTextRenderingSupport.store(if supported: 1'u32 else: 2'u32, moRelease)

proc textRenderingSupported*(): bool =
  ## Whether the application's renderers honor the text rendering options.
  ##
  ## Reflects the backend that last drew a frame, so a runtime fallback such
  ## as Windows' software renderer counts. Before any frame, it reflects the
  ## build's preferred backend.
  case realizedTextRenderingSupport.load(moAcquire)
  of 1:
    true
  of 2:
    false
  else:
    when defined(merenda.softwareRenderer):
      false
    elif PreferredBackendKind == rbMetal:
      runtimeForceOpenGlRequested()
    else:
      true

proc applyTextRendering*[BackendState](
    renderer: FigRenderer[BackendState], pixelScale: float32
) =
  ## Apply the published settings to `renderer` for a window drawn at
  ## `pixelScale` device pixels per point.
  if renderer.isNil:
    return
  recordTextRenderingSupport(renderer.backendKind().supportsTextRendering())
  let wanted = currentTextRendering().resolve(pixelScale)
  if renderer.textLcdFiltering() != wanted.lcdFiltering:
    renderer.setTextLcdFiltering(wanted.lcdFiltering)
  if renderer.textSubpixelPositioning() != wanted.subpixelPositioning:
    renderer.setTextSubpixelPositioning(wanted.subpixelPositioning)
  if renderer.textSubpixelGlyphVariants() != wanted.subpixelGlyphVariants:
    renderer.setTextSubpixelGlyphVariants(wanted.subpixelGlyphVariants)
