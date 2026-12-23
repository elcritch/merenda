import std/[math, os, tempfiles, unittest]
import merenda/nimkit

proc luminance(value: Color): float32 =
  proc linear(channel: float32): float32 =
    (
      if channel <= 0.04045'f32:
        channel / 12.92'f32
      else:
        pow((channel + 0.055'f32) / 1.055'f32, 2.4'f32)
    )

  0.2126'f32 * linear(value.r) + 0.7152'f32 * linear(value.g) +
    0.0722'f32 * linear(value.b)

proc contrast(first, second: Color): float32 =
  let
    a = first.luminance()
    b = second.luminance()
  (max(a, b) + 0.05'f32) / (min(a, b) + 0.05'f32)

suite "NimKit content themes":
  test "one palette applies to views without engine types":
    var palette = initContentPalette()
    palette.background = ContentThemeColor(red: 20, green: 30, blue: 40)
    palette.foreground = ContentThemeColor(red: 230, green: 240, blue: 250)
    palette.keyword = ContentThemeColor(red: 150, green: 100, blue: 200)
    let theme = initContentTheme("Custom", palette)
    let reader = newMarkdownView()
    let editor = newSynEditView()
    var style = reader.markdownStyle()
    style.bodyFontSize = 21
    reader.markdownStyle = style
    reader.contentTheme = theme
    editor.contentTheme = theme
    check reader.markdownStyle().bodyFontSize == 21
    check reader.markdownStyle().backgroundColor == palette.background.toColor()
    check editor.theme().background == palette.background.toColor()
    check editor.theme().foreground[stcKeyword] == palette.keyword.toColor()
    check reader.markdownStyle().syntaxTokenColors[stcKeyword] ==
      palette.keyword.toColor()
    when defined(features.merenda.terminal):
      let terminal = newTerminalView()
      defer:
        terminal.close()
      terminal.contentTheme = theme
      check terminal.palette.background == palette.background.toColor()
      check terminal.palette.colors[5] == palette.keyword.toColor()

  test "interface Markdown keeps text and code readable on themed paper":
    var style = initMarkdownStyle()
    style.bodyFontSize = 21
    for theme in [
      initAquaTheme(),
      initPeachyTheme(),
      initDarkBSDTheme(),
      initMacOSTheme(),
      initMacOSDarkTheme(),
      initSeafoamTheme(),
      initSeafoamDarkTheme(),
      initWindows11Theme(),
      initWindows11DarkTheme(),
      initGtk4Theme(),
      initGtk4DarkTheme(),
      initSynthwave83Theme(),
      initPunchTheme(),
      initMacOSAdaptiveTheme(initContentPalette()),
    ]:
      let appearance = initAppearance(theme)
      style.applyAppearanceColors(appearance)
      check style.bodyFontSize == 21
      let paper = style.backgroundColor
      check paper.a == 1
      for ink in [style.textColor, style.linkColor, style.codeColor, style.mutedColor]:
        check contrast(paper, ink) >= 4.5
      for ink in style.syntaxTokenColors:
        check contrast(style.codeBlockStyle.backgroundColor, ink) >= 4.5

  test "loads TOML palettes and rejects invalid recognized colors":
    let root = createTempDir("nimkit-contentthemes-", "")
    defer:
      removeDir(root)
    writeFile(
      root / "custom.toml",
      "[Colors]\nforeground = \"#123456\"\nbackground = \"#abcdef\"\n" &
        "keyword = { fg = \"#fedcba\" }\n",
    )
    let theme = loadContentTheme(root / "custom.toml")
    check theme.name == "Custom"
    check theme.validContentTheme()
    check theme.palette.foreground ==
      ContentThemeColor(red: 0x12, green: 0x34, blue: 0x56)
    check theme.palette.keyword == ContentThemeColor(red: 0xfe, green: 0xdc, blue: 0xba)
    let themes = discoverContentThemes(root)
    check themes.len == 2
    check themes[0].toTerminalPalette().background ==
      themes[0].palette.background.toColor()
    expect ValueError:
      discard parseContentPalette("[Colors]\nforeground = \"#zzzzzz\"")
    expect ValueError:
      discard parseContentPalette("[Other]\nvalue = 1")

  test "bundled palettes and licenses install without application-specific code":
    let root = createTempDir("nimkit-bundled-contentthemes-", "")
    defer:
      removeDir(root)
    let directory = installBundledContentThemes(root)
    let themes = discoverContentThemes(directory)
    check themes.len >= 26
    for theme in themes:
      check theme.validContentTheme()
    check fileExists(directory / "licenses" / "catppuccin.txt")

  test "every reader palette shades code blocks evenly without a border":
    let root = createTempDir("nimkit-code-shading-", "")
    defer:
      removeDir(root)
    var themes = discoverContentThemes(installBundledContentThemes(root))
    themes.add initContentTheme()
    for theme in themes:
      checkpoint(theme.name)
      var style = initMarkdownStyle()
      style.applyContentTheme(theme)
      let
        paper = style.backgroundColor
        fill = style.codeBlockStyle.backgroundColor
      check style.codeBlockStyle.outlineWidth == 0
      check abs(contrast(paper, fill) - 1.09'f32) < 0.005'f32
      # The shade moves toward the text: lighter on dark paper, darker on light.
      check (fill.luminance() > paper.luminance()) ==
        (style.textColor.luminance() > paper.luminance())
    let light = initMarkdownStyle()
    check light.codeBlockStyle.outlineWidth == 0
    check abs(
      contrast(light.backgroundColor, light.codeBlockStyle.backgroundColor) - 1.09'f32
    ) < 0.005'f32
