import std/[os, unittest]

from figdraw import arrangedGlyph, glyphCount
from threading/smartptrs import `[]`
import merenda/nimkit

const FigDrawSubpixelPositioningEnv = "FIGDRAW_TEXT_SUBPIXEL_POSITIONING"

suite "nimkit text rendering":
  test "initial glyph hinting is off on macOS and light elsewhere":
    let expected = (when defined(macosx): TextHinting.None else: TextHinting.Light)
    check TextRenderingSettings().hinting == expected
    check defaultTextRenderingSettings().hinting == expected
    check currentTextRendering().hinting == expected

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
        check automatic.resolve(scale).subpixelGlyphVariants ==
          AutomaticUsesSubpixelGlyphs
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
        for hinting in TextHinting:
          let settings = TextRenderingSettings(
            positioning: positioning, lcdFiltering: lcd, hinting: hinting
          )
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

  when textHintingSupported():
    test "changing HarfNim hinting replaces a retained layout and render scene":
      let original = currentTextRendering()
      defer:
        publishTextRendering(original)
      var rendering = defaultTextRenderingSettings()
      rendering.hinting = TextHinting.Light
      publishTextRendering(rendering)
      let
        manager = newTextLayoutManager(newTextStorage("Hinting"))
        label = newLabel("Hinting")
        appearance = initAppearance()
        lightScene = label.buildRenderScene(appearance)
        lightLayout = manager.glyphArrangementResource()
      require lightLayout[].glyphCount() > 0
      check lightLayout[].arrangedGlyph(0).hinting == TextHinting.Light
      check manager.hasValidLayout()

      rendering.hinting = TextHinting.None
      publishTextRendering(rendering)
      check not manager.hasValidLayout()
      let unhintedLayout = manager.glyphArrangementResource()
      require unhintedLayout[].glyphCount() > 0
      check unhintedLayout[].arrangedGlyph(0).hinting == TextHinting.None
      check lightLayout[].arrangedGlyph(0).hinting == TextHinting.Light
      check label.buildRenderScene(appearance) != lightScene
