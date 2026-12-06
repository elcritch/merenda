import std/[options, os, strutils, tempfiles, unicode, unittest]

import figdraw
import pkg/bumpy
import pkg/pixie

when defined(macosx):
  import figdraw/extras/systemfonts

import merenda/nimkit/drawing
import merenda/nimkit/core/types
import merenda/services/assetcache
import merenda/nimkit/themes
import merenda/nimkit/text/[textstorage, texttypes]

type EnvSnapshot = object
  name: string
  existed: bool
  value: string

proc withCleanFontEnv(body: proc() {.closure.}) =
  var snapshot: seq[EnvSnapshot]
  for name in FontEnvVars:
    snapshot.add EnvSnapshot(name: name, existed: existsEnv(name), value: getEnv(name))
    delEnv(name)

  try:
    body()
  finally:
    for item in snapshot:
      if item.existed:
        putEnv(item.name, item.value)
      else:
        delEnv(item.name)

proc withCleanFontSizeEnv(body: proc() {.closure.}) =
  var snapshot: seq[EnvSnapshot]
  for name in FontSizeEnvVars:
    snapshot.add EnvSnapshot(name: name, existed: existsEnv(name), value: getEnv(name))
    delEnv(name)

  try:
    body()
  finally:
    for item in snapshot:
      if item.existed:
        putEnv(item.name, item.value)
      else:
        delEnv(item.name)

proc withCleanMonospaceFontEnv(body: proc() {.closure.}) =
  var snapshot: seq[EnvSnapshot]
  for name in MonospaceFontEnvVars:
    snapshot.add EnvSnapshot(name: name, existed: existsEnv(name), value: getEnv(name))
    delEnv(name)

  try:
    body()
  finally:
    for item in snapshot:
      if item.existed:
        putEnv(item.name, item.value)
      else:
        delEnv(item.name)

proc selectionBounds(layout: GlyphArrangement): tuple[x, y, w, h: float32] =
  if layout.selectionRects.len == 0:
    return

  var
    minX = float32.high
    minY = float32.high
    maxX = -float32.high
    maxY = -float32.high
  for rect in layout.selectionRects:
    minX = min(minX, rect.x)
    minY = min(minY, rect.y)
    maxX = max(maxX, rect.x + rect.w)
    maxY = max(maxY, rect.y + rect.h)

  (minX, minY, maxX - minX, maxY - minY)

suite "nimkit font layout":
  test "checkbox symbols fall back from the bundled Nerd Font and rasterize":
    if "font-fallback" in textBackendFeatures():
      require fontFallbackResolver() != nil
      let
        font = TextStyle(
          fontName: "JetBrainsMonoNerdFontMono-Regular.ttf.zip", fontSize: 16.0
        ).textFont(frMonospace).font
        shaped = typeset(
          bumpy.rect(0, 0, 120, 40), font, "☐☑☒", minContent = false, wrap = false
        )
        placed = placeGlyphs(
          font,
          [
            (Rune(0x2610), vec2(0, 0)),
            (Rune(0x2611), vec2(20, 0)),
            (Rune(0x2612), vec2(40, 0)),
          ],
        )
      for layout in [shaped, placed]:
        require layout.arrangedGlyphs.len == 3
        for glyph in layout.arrangedGlyphs:
          check glyph.glyphId != FontGlyphId(0)
          check getFigFont(glyph.fontId).typefaceId != font.typefaceId
        for glyph in layout.glyphs():
          let image = glyph.generateGlyph(force = true, upload = false)
          require not image.isNil
          check image.opaqueBounds().w > 0
          check image.opaqueBounds().h > 0
      for index, glyph in placed.arrangedGlyphs:
        check glyph.pos.x == float32(index * 20)
    else:
      skip()

  when defined(posix):
    test "platform default fonts load shape and rasterize without figDataDir":
      let previousDataDir = figDataDir()
      setFigDataDir(getTempDir() / "__merenda_missing_font_data__")
      defer:
        setFigDataDir(previousDataDir)

      for role in FontRole:
        let
          style = TextStyle(fontName: defaultFontName(role), fontSize: 14.0'f32)
          font = style.textFont(role)
          source = getTypefaceSource(font.font.typefaceId)
          layout = typeset(
            bumpy.rect(0, 0, 200, 40),
            font.font,
            "Readable",
            minContent = false,
            wrap = false,
          )
        when defined(macosx):
          check source.name.startsWith("/System/Library/Fonts/")
        check fileExists(source.name)
        require layout.arrangedGlyphs.len == 8
        for glyph in layout.arrangedGlyphs:
          check glyph.glyphId != FontGlyphId(0)
        for glyph in layout.glyphs():
          let image = glyph.generateGlyph(force = true, upload = false)
          require not image.isNil
          check image.opaqueBounds().w > 0
          check image.opaqueBounds().h > 0

  when defined(macosx):
    test "automatic fallback retains the native collection face index":
      if "font-fallback" in textBackendFeatures():
        const
          TestLanguage = "x-native-font-face"
          TestScript = "latn"
        let systemTypeface = findSystemTypeface(["Helvetica Bold"])
        require systemTypeface.isSome

        setFontFallbackGroups(TestLanguage, TestScript, @[@["Helvetica Bold"]])
        defer:
          setFontFallbackGroups(TestLanguage, TestScript, newSeq[seq[string]]())

        let resolver = fontFallbackResolver()
        require resolver != nil
        let
          primaryTypefaceId = loadTypeface("Menlo")
          resolved = resolver(
            FontFallbackRequest(
              primaryTypefaceId: primaryTypefaceId,
              language: TestLanguage,
              script: TestScript,
              codepoints: @[uint32(ord('A'))],
            )
          )
        require resolved.len == 1
        let source = getTypefaceSource(resolved[0])
        check source.name == systemTypeface.get().file.path
        check source.faceIndex == systemTypeface.get().file.faceIndex
      else:
        skip()

  test "font fallback groups are runtime customizable by language and script":
    setFontFallbackGroups("x-test", "Test", @[@["Example Sans"]])
    check fontFallbackGroups("x-test-region", "test")[0] == @["Example Sans"]

    addFontFallbackGroup("x-test", "Test", ["Preferred Sans"], prepend = true)
    check fontFallbackGroups("x-test", "test")[0] == @["Preferred Sans"]
    setFontFallbackGroups("x-test", "Test", newSeq[seq[string]]())

  test "theme text style uses font env override precedence":
    withCleanFontEnv(
      proc() =
        putEnv(MerendaFontEnv, "Ubuntu.ttf")
        putEnv(NimKitFontEnv, "  HackNerdFont-Regular.ttf  ")

        let style = initAppearance().resolveTextStyle(
            controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
          )
        when defined(nimkitIgnoreEnvOverrides):
          check style.fontName == "Ubuntu.ttf"
        else:
          check style.fontName == "HackNerdFont-Regular.ttf"
    )

  test "font env override ignores empty values":
    withCleanFontEnv(
      proc() =
        putEnv(NimKitFontEnv, " ")
        putEnv(MerendaFontEnv, "Ubuntu.ttf")

        let override = fontOverrideFromEnv()
        check override.isSome
        check override.get().envName == MerendaFontEnv
        check override.get().name == "Ubuntu.ttf"

        let style = initAppearance().resolveTextStyle(
            controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
          )
        check style.fontName == "Ubuntu.ttf"
    )

  test "theme keeps interface and monospace font roles independent":
    var builder = initThemeBuilder(initTheme())
    builder.setFontName(frUI, "Ubuntu.ttf")
    builder.setFontName(frMonospace, "HackNerdFont-Regular.ttf")
    let appearance = initAppearance(builder.finish())

    check appearance.fontName(frUI) == "Ubuntu.ttf"
    check appearance.fontName(frMonospace) == "HackNerdFont-Regular.ttf"
    check appearance.resolveTextStyle(
      controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
    ).fontName == "Ubuntu.ttf"
    check appearance.resolveTextStyle(
      controlStyle(srMonoTextView), color(0.0, 0.0, 0.0), insets(0.0)
    ).fontName == "HackNerdFont-Regular.ttf"

  test "theme keeps exact regular italic bold and bold-italic faces together":
    let faces = FontFaceSet(
      regular: initSystemTypeface("/fonts/Interface-Regular.ttf"),
      italic: initSystemTypeface("/fonts/Interface-Italic.ttf"),
      bold: initSystemTypeface("/fonts/Interface-Bold.ttf"),
      boldItalic: initSystemTypeface("/fonts/Interface-BoldItalic.ttf"),
    )
    var builder = initThemeBuilder(initTheme())
    builder.setFontName(frUI, "Interface")
    builder.setFontFaces(frUI, faces)
    let
      appearance = initAppearance(builder.finish())
      style = appearance.resolveTextStyle(
        controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
      )

    check appearance.fontFaces(frUI) == faces
    check style.fontFace == faces.regular
    check style.italicFontFace == faces.italic
    check style.boldFontFace == faces.bold
    check style.boldItalicFontFace == faces.boldItalic

  test "platform font defaults ignore environment overrides":
    withCleanFontEnv(
      proc() =
        let expected = platformDefaultFontName(frUI)
        putEnv(NimKitFontEnv, "Environment Override")
        when not defined(nimkitIgnoreEnvOverrides):
          check defaultFontName(frUI) == "Environment Override"
        check platformDefaultFontName(frUI) == expected
    )

  test "font loader extracts a ZIP path into the asset cache":
    let path = getCurrentDir() / "data/IBMPlexSans-Regular.ttf.zip"
    let style = TextStyle(fontName: path, fontSize: 14.0)
    let source = getTypefaceSource(style.textFont().font.typefaceId)
    check source.name.endsWith("-IBMPlexSans-Regular.ttf")
    check source.name.parentDir == assetCacheDirectory("nimkit")
    check fileExists(source.name)

  test "font loader falls back when a ZIP cannot be extracted":
    let
      root = createTempDir("merenda-invalid-font-zip-", "")
      path = root / "Missing.ttf.zip"
    defer:
      removeDir(root)
    writeFile(path, "not a ZIP")
    let source = getTypefaceSource(
      TextStyle(fontName: path, fontSize: 14.0).textFont().font.typefaceId
    )
    check source.name != path
    check source.name.len > 0

  test "italic text loads its exact bundled face":
    let
      root = createTempDir("merenda-exact-italic-", "")
      regular = installZipAssetFile(
        getCurrentDir() / "data/IBMPlexSans-Regular.ttf.zip", "nimkit-tests", root
      )
      italic = installZipAssetFile(
        getCurrentDir() / "data/IBMPlexSans-Italic.ttf.zip", "nimkit-tests", root
      )
    defer:
      removeDir(root)
    require regular.succeeded()
    require italic.succeeded()
    var builder = initThemeBuilder(initTheme())
    builder.setFontName(frUI, "Private Interface")
    builder.setFontFaces(
      frUI,
      FontFaceSet(
        regular: initSystemTypeface(regular.path),
        italic: initSystemTypeface(italic.path),
      ),
    )
    var style = initAppearance(builder.finish()).resolveTextStyle(
        controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
      )
    style.fontSlant = fsItalic
    let source = getTypefaceSource(style.textFont().font.typefaceId)
    check source.name == italic.path

  test "theme text styles load exact collection faces":
    let collectionPath = getCurrentDir() / "deps/pixie/tests/fonts/PTSans.ttc"
    require fileExists(collectionPath)
    var typefaceIds: array[2, TypefaceId]

    for faceIndex in 0 .. 1:
      let selectedFace = initSystemTypeface(collectionPath, faceIndex)
      var builder = initThemeBuilder(initTheme())
      builder.setFontName(frUI, "PT Sans")
      builder.setFontFace(frUI, selectedFace)
      let
        appearance = initAppearance(builder.finish())
        style = appearance.resolveTextStyle(
          controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
        )
        font = style.textFont()
        source = getTypefaceSource(font.font.typefaceId)
      typefaceIds[faceIndex] = font.font.typefaceId

      check appearance.fontFace(frUI) == selectedFace
      check style.fontFace == selectedFace
      check source.name == collectionPath
      check source.faceIndex == faceIndex

    check typefaceIds[0] != typefaceIds[1]

  test "theme text styles preserve exact variable font coordinates":
    let fontPath =
      getCurrentDir() / "deps/figdraw/examples/fonts/NotoNaskhArabic-wght.ttf"
    require fileExists(fontPath)
    let selectedFace =
      initSystemTypeface(fontPath, variations = [fontVariation("wght", 650.0'f32)])
    var builder = initThemeBuilder(initTheme())
    builder.setFontName(frUI, "Noto Naskh Arabic")
    builder.setFontFace(frUI, selectedFace)
    let
      appearance = initAppearance(builder.finish())
      style = appearance.resolveTextStyle(
        controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
      )
      font = style.textFont().font

    check appearance.fontFace(frUI) == selectedFace
    check style.fontFace == selectedFace
    check font.variations.len == 1
    check font.variations[0].tag == "wght"
    check font.variations[0].value == 650.0'f32

  test "monospace font environment override is independent":
    withCleanMonospaceFontEnv(
      proc() =
        putEnv(MerendaMonospaceFontEnv, "Ubuntu.ttf")
        putEnv(NimKitMonospaceFontEnv, "  HackNerdFont-Regular.ttf  ")

        when defined(nimkitIgnoreEnvOverrides):
          check defaultFontName(frMonospace) == "Ubuntu.ttf"
        else:
          check defaultFontName(frMonospace) == "HackNerdFont-Regular.ttf"
    )

  test "text fonts defer automatic fallbacks and carry BCP 47 language":
    var style = initAppearance().resolveTextStyle(
        controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
      )
    style.language = initLanguageTag("ja_JP.UTF-8")
    let font = style.textFont()

    check $style.language == "ja-JP"
    if "font-fallback" in textBackendFeatures():
      check font.font.language == "ja-JP"
      check font.font.fallbackTypefaceIds.len == 0
      check fontFallbackResolver() != nil

      when defined(macosx):
        let layout = typeset(
          bumpy.rect(0, 0, 240, 60),
          font.font,
          "こんにちは",
          minContent = false,
          wrap = false,
        )
        require layout.arrangedGlyphs.len > 0
        require layout.fonts.len > 0
        check getFigFont(layout.fonts[0].fontId).typefaceId != font.font.typefaceId
        for glyph in layout.arrangedGlyphs:
          check glyph.glyphId != FontGlyphId(0)
    else:
      check font.font.fallbackTypefaceIds.len == 0

  test "default font size uses env override precedence":
    withCleanFontSizeEnv(
      proc() =
        putEnv(MerendaFontSizeEnv, "15.5")
        putEnv(NimKitFontSizeEnv, " 18 ")

        let override = fontSizeOverrideFromEnv()
        check override.isSome
        when defined(nimkitIgnoreEnvOverrides):
          check override.get().envName == MerendaFontSizeEnv
          check abs(defaultFontSize() - 15.5'f32) < 0.0001'f32
        else:
          check override.get().envName == NimKitFontSizeEnv
          check abs(defaultFontSize() - 18.0'f32) < 0.0001'f32
    )

  test "default font size ignores empty values and rejects non-positive values":
    withCleanFontSizeEnv(
      proc() =
        putEnv(NimKitFontSizeEnv, " ")
        putEnv(MerendaFontSizeEnv, "15.5")

        let override = fontSizeOverrideFromEnv()
        check override.isSome
        check override.get().envName == MerendaFontSizeEnv
        check abs(defaultFontSize() - 15.5'f32) < 0.0001'f32

        putEnv(NimKitFontSizeEnv, "0")
        when defined(nimkitIgnoreEnvOverrides):
          check abs(defaultFontSize() - 15.5'f32) < 0.0001'f32
        else:
          expect ValueError:
            discard defaultFontSize()
    )

  test "default font size feeds text attributes and em layout lengths":
    withCleanFontSizeEnv(
      proc() =
        putEnv(NimKitFontSizeEnv, "24")
        putEnv(MerendaFontSizeEnv, "18")

        check defaultTextAttributes().fontSize == 18.0'f32
        check defaultTextAttributes(fontSize = 15.0'f32).fontSize == 15.0'f32
        check em(2.0'f32).resolveLayoutLength() == 36.0'f32
    )

  test "clippedText keeps the longest prefix that fits with an ellipsis":
    proc prefix(text: string, count: int): string =
      var index = 0
      for rune in text.runes:
        if index == count:
          break
        result.add rune.toUTF8()
        inc index

    let style = initAppearance().resolveTextStyle(
        controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
      )
    for text in [
      "Shared payloads let the renderer reuse glyph storage across frames.",
      "AVAWAY Tolerance, kerning: \"To\" and \"Wa\" pairs",
      "Café crème brûlée — naïve façade",
    ]:
      let natural = textNaturalSize(text, style).width
      var width = 1.0'f32
      while width < natural + 8.0'f32:
        let clipped = clippedText(text, width, style)
        if textNaturalSize(text, style).width <= width:
          check clipped == text
        elif textNaturalSize("…", style).width > width:
          check clipped == ""
        else:
          var expected = 0
          for count in 1 .. text.runeLen:
            let candidate = text.prefix(count) & "…"
            if textNaturalSize(candidate, style).width <= width:
              expected = count
          let expectedText = text.prefix(expected) & "…"
          check clipped == expectedText
        width += 7.0'f32

  test "theme text style exposes font size to layout":
    withCleanFontSizeEnv(
      proc() =
        putEnv(NimKitFontSizeEnv, "24")
        putEnv(MerendaFontSizeEnv, "18")

        let style = initAppearance().resolveTextStyle(
            controlStyle(srTextField), color(0.0, 0.0, 0.0), insets(0.0)
          )
        check style.fontSize == 18.0'f32
        check textNaturalSize("wide", style).height >= 18.0'f32
    )

  test "character wrapping keeps unbroken words inside the box":
    var attributes = defaultTextAttributes()
    attributes.paragraphStyle.lineBreakMode = tlbmCharWrapping
    let
      width = 120.0'f32
      layout = textLayout(
        rect(0, 0, width, 400), newTextStorage("x".repeat(80), attributes), wrap = true
      )
    check layout.lines.len > 1
    for line in layout.lines:
      var right = 0.0'f32
      for index in line:
        right = max(
          right,
          layout.arrangedGlyphs[index].rect.x + layout.arrangedGlyphs[index].rect.w,
        )
      check right <= width + 0.5

  test "justified paragraphs fill the measure except their last line":
    const Prose =
      "Typesetting justified text spreads the spaces between words so that " &
      "every full line of a paragraph reaches the right margin while the " &
      "final line keeps its natural spacing at the leading edge."
    proc inkRights(alignment: TextAlignment, width: float32): seq[float32] =
      var attributes = defaultTextAttributes()
      attributes.paragraphStyle.alignment = alignment
      let layout = textLayout(
        rect(0, 0, width, 800), newTextStorage(Prose, attributes), wrap = true
      )
      for line in layout.lines:
        var right = 0.0'f32
        for index in line:
          let glyph = layout.arrangedGlyphs[index]
          if not glyph.isWhitespace:
            right = max(right, glyph.rect.x + glyph.rect.w)
        result.add right

    let
      width = 180.0'f32
      justified = inkRights(taJustified, width)
      ragged = inkRights(taLeft, width)
    require justified.len > 2
    for right in justified[0 ..< ^1]:
      check abs(right - width) <= 1.0
    check justified[^1] < width - 1.0
    var raggedShortfall = 0.0'f32
    for right in ragged[0 ..< ^1]:
      raggedShortfall = max(raggedShortfall, width - right)
    check raggedShortfall > 1.0

  test "centered label layout reports content bounds as local dimensions":
    let
      textRect = rect(12.0, 0.0, 640.0, 28.0)
      layout = textLayout(
        textRect, "Hello from KNutella/nimkit", color(0.09, 0.14, 0.26), taCenter
      )
      content = layout.selectionBounds()

    check content.x > 0.0
    check abs(layout.bounding.x - content.x) <= 0.01
    check abs(layout.bounding.y - content.y) <= 0.01
    check abs(layout.bounding.w - content.w) <= 0.01
    check abs(layout.bounding.h - content.h) <= defaultFontSize()
    check layout.bounding.x + layout.bounding.w <= textRect.size.width + 0.01
