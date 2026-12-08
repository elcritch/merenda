import std/[os, unittest]

import merenda/nimkit

const FigDrawSubpixelPositioningEnv = "FIGDRAW_TEXT_SUBPIXEL_POSITIONING"

suite "nimkit text rendering":
  test "glyph positioning resolves to FigDraw flags for each display density":
    for lcd in [false, true]:
      for scale in [1.0'f32, 1.25'f32, 2.0'f32]:
        let standard = TextRenderingSettings(positioning: gpStandard, lcdFiltering: lcd).resolve(
          scale
        )
        check standard ==
          ResolvedTextRendering(
            lcdFiltering: lcd, subpixelPositioning: false, subpixelGlyphVariants: false
          )
        let shift = TextRenderingSettings(
          positioning: gpSubpixelShift, lcdFiltering: lcd
        ).resolve(scale)
        check shift ==
          ResolvedTextRendering(
            lcdFiltering: lcd, subpixelPositioning: true, subpixelGlyphVariants: false
          )
        let glyphs = TextRenderingSettings(
          positioning: gpSubpixelGlyphs, lcdFiltering: lcd
        ).resolve(scale)
        check glyphs ==
          ResolvedTextRendering(
            lcdFiltering: lcd, subpixelPositioning: true, subpixelGlyphVariants: true
          )

  test "automatic positioning uses subpixel glyphs only on low-resolution displays":
    if getEnv(FigDrawSubpixelPositioningEnv).len > 0:
      skip()
    else:
      let automatic = TextRenderingSettings(positioning: gpAutomatic)
      for scale in [1.0'f32, 1.25'f32, 1.49'f32]:
        check not scale.isHighResolution
        check automatic.resolve(scale).subpixelGlyphVariants
        check automatic.resolve(scale).summary() == "subpixel glyphs"
      for scale in [1.5'f32, 2.0'f32, 3.0'f32]:
        check scale.isHighResolution
        check not automatic.resolve(scale).subpixelPositioning
        check automatic.resolve(scale).summary() == "standard glyph positioning"

  test "published text rendering round trips through the shared setting":
    let original = currentTextRendering()
    defer:
      publishTextRendering(original)
    for positioning in GlyphPositioning:
      for lcd in [false, true]:
        let settings =
          TextRenderingSettings(positioning: positioning, lcdFiltering: lcd)
        publishTextRendering(settings)
        check currentTextRendering() == settings

  test "application text rendering publishes to every renderer":
    let original = currentTextRendering()
    defer:
      publishTextRendering(original)
    let
      app = newApplication("Text Rendering Test")
      wanted = TextRenderingSettings(positioning: gpSubpixelShift, lcdFiltering: true)
    app.textRendering = wanted
    check currentTextRendering() == wanted
    check app.textRendering == wanted
