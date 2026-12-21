import std/[json, os, strutils, tables, tempfiles, unittest]

import merenda/foundation/backrefs
import merenda/nimkit
import merenda/kosmo/kosmo
import merenda/kosmo/cli
import fixtures/ui

suite "Kosmo configuration":
  test "a retained settings callback is harmless after its manager is released":
    let
      root = createTempDir("kosmo-closed-settings-owner-", "")
      app = newApplication("Closed settings owner")
    defer:
      removeDir(root)
    var saved: SettingsSaveHandler
    block:
      let manager = newKosmoWindowManager(app, configPath = root / "config.json")
      saved = app.merendaSettingsSaveHandler()
      require not saved.isNil
      manager.close()
    check not saved(MerendaSettings())

  test "an explicitly closed manager can be reused":
    let
      root = createTempDir("kosmo-reused-owner-", "")
      app = newApplication("Reused settings owner")
      manager = newKosmoWindowManager(app, configPath = root / "config.json")
    defer:
      manager.close()
      removeDir(root)
    manager.close()
    check app.merendaSettingsSaveHandler().isNil
    let frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    check not app.merendaSettingsSaveHandler().isNil
    let item = app.mainMenu().menuItemForAction(KosmoNewFileAction)
    require not item.isNil
    check item.target() == DynamicAgent(manager)
    let before = frontend.editorView.editor.tabs().len
    check item.perform(Responder(frontend.editorView))
    check frontend.editorView.editor.tabs().len == before + 1

  test "adaptive palette returns to the newest surviving manager":
    let
      root = createTempDir("kosmo-palette-owner-", "")
      firstPath = root / "first.json"
      secondPath = root / "second.json"
      app = newApplication("Palette owner fallback")
    defer:
      removeDir(root)
    var firstTheme, secondTheme: string
    for theme in standaloneMoeThemes():
      case theme.name
      of "Catppuccin Latte":
        firstTheme = theme.identifier
      of "Catppuccin Mocha":
        secondTheme = theme.identifier
      else:
        discard
    require firstTheme.len > 0 and secondTheme.len > 0
    writeFile(firstPath, $(%*{"moeTheme": firstTheme}))
    writeFile(secondPath, $(%*{"moeTheme": secondTheme}))
    let first = newKosmoWindowManager(app, configPath = firstPath)
    defer:
      first.close()
    let firstPalette = adaptiveContentPalette()
    block:
      let second = newKosmoWindowManager(app, configPath = secondPath)
      check adaptiveContentPalette() != firstPalette
      second.close()
    check adaptiveContentPalette() == firstPalette

  test "settings persistence follows the newest surviving manager without windows":
    let
      root = createTempDir("kosmo-settings-owner-", "")
      app = newApplication("Settings owner fallback")
      first = newKosmoWindowManager(app, configPath = root / "first.json")
      firstFrontend = newKosmoApplication(first, monitorsGitStatus = false)
      second = newKosmoWindowManager(app, configPath = root / "second.json")
      third = newKosmoWindowManager(app)
    defer:
      third.close()
      second.close()
      first.close()
      removeDir(root)
    check app.merendaSettingsSaveHandler().isNil
    third.close()
    require not app.merendaSettingsSaveHandler().isNil
    firstFrontend.close()
    first.close()
    let save = app.merendaSettingsSaveHandler()
    require not save.isNil
    check save(app.merendaSettingsDefaults())
    check fileExists(root / "second.json")
    check not fileExists(root / "first.json")

  test "closing the newest manager restores surviving session menu targets and settings":
    let
      root = createTempDir("kosmo-session-fallback-", "")
      app = newApplication("Surviving session")
      first = newKosmoWindowManager(app, configPath = root / "config.json")
      firstFrontend = newKosmoApplication(first, monitorsGitStatus = false)
    defer:
      first.close()
      removeDir(root)
    block:
      let second = newKosmoWindowManager(app)
      discard newKosmoApplication(second, monitorsGitStatus = false)
      check app.merendaSettingsSaveHandler().isNil
      second.close()
    let
      newAction = app.mainMenu().menuItemForAction(KosmoNewFileAction)
      quitAction = app.mainMenu().menuItemForAction(KosmoQuitAction)
      settingsAction = app.mainMenu().menuItemForAction(KosmoShowSettingsAction)
      workspaceAction = app.windowsMenu()[KosmoNextTabAction]
    require not newAction.isNil and not quitAction.isNil and not settingsAction.isNil
    require not workspaceAction.isNil
    for item in [newAction, quitAction, settingsAction, workspaceAction]:
      check item.target() == DynamicAgent(first)
    let save = app.merendaSettingsSaveHandler()
    require not save.isNil
    check save(app.merendaSettingsDefaults())
    let before = firstFrontend.editorView.editor.tabs().len
    check newAction.perform(Responder(firstFrontend.editorView))
    check firstFrontend.editorView.editor.tabs().len == before + 1

  test "hidden windows keep their convenience session across a stopped run loop":
    let app = newApplication("Hidden session lifetime")
    var managerRef: BackRef[Responder]
    block:
      let frontend = newKosmoApplication(app, monitorsGitStatus = false)
      app.addWindow(frontend.window)
      frontend.window.orderOut()
      require not frontend.window.isVisible()
      let item = app.mainMenu().menuItemForAction(KosmoNewFileAction)
      require not item.isNil
      managerRef.target = Responder(item.target())
      app.run()
      check not managerRef.isNil
      frontend.close()
      frontend.window.close()
    app.run()
    check managerRef.isNil

  test "quit follows the surviving explicit manager":
    let app = newApplication("Surviving menu target")
    var
      firstRef: BackRef[Responder]
      second: KosmoWindowManager
    block:
      let first = newKosmoWindowManager(app)
      let firstFrontend = newKosmoApplication(first, monitorsGitStatus = false)
      firstRef.target = first
      second = newKosmoWindowManager(app)
      discard newKosmoApplication(second, monitorsGitStatus = false)
      firstFrontend.close()
      first.close()
    defer:
      second.close()
    check firstRef.isNil
    let quit = app.mainMenu().menuItemForAction(KosmoQuitAction)
    require not quit.isNil
    check quit.target() == DynamicAgent(second)
    check quit.perform(nil)
    check app.isTerminating()

  test "convenience session releases when event loop runs out of windows":
    let
      app = newApplication("Stopped session lifetime")
      otherApp = newApplication("Other session lifetime")
    var managerRef, otherManagerRef: BackRef[Responder]
    block:
      let other = newKosmoApplication(otherApp, monitorsGitStatus = false)
      let otherItem = otherApp.mainMenu().menuItemForAction(KosmoNewFileAction)
      require not otherItem.isNil
      otherManagerRef.target = Responder(otherItem.target())
      other.close()
      other.window.close()
    block:
      let frontend = newKosmoApplication(app, monitorsGitStatus = false)
      let item = app.mainMenu().menuItemForAction(KosmoNewFileAction)
      require not item.isNil
      managerRef.target = Responder(item.target())
      frontend.close()
      frontend.window.close()
    check not managerRef.isNil
    app.run()
    check managerRef.isNil
    check not otherManagerRef.isNil
    check otherApp.terminate() == trNow
    check otherManagerRef.isNil

  test "workspace menu targets follow the newest session for the application":
    let app = newApplication("Session menu routing")
    let first = newKosmoApplication(app, monitorsGitStatus = false)
    let firstAction = app.mainMenu().menuItemForAction(KosmoNewFileAction)
    require not firstAction.isNil
    let firstTarget = firstAction.target()
    let second = newKosmoApplication(app, monitorsGitStatus = false)
    let secondAction = app.mainMenu().menuItemForAction(KosmoNewFileAction)
    let workspaceAction = app.windowsMenu()[KosmoNextTabAction]
    let quitAction = app.mainMenu().menuItemForAction(KosmoQuitAction)
    require not secondAction.isNil and not workspaceAction.isNil and not quitAction.isNil
    check secondAction.target() != firstTarget
    check workspaceAction.target() == secondAction.target()
    check quitAction.target() == secondAction.target()
    first.close()
    second.close()
    check quitAction.perform(nil)
    check app.isTerminating()

  test "convenience sessions survive window close and release on application termination":
    let app = newApplication("Convenience session lifetime")
    var managerRef: BackRef[Responder]
    block:
      let frontend = newKosmoApplication(app, monitorsGitStatus = false)
      let item = app.mainMenu().menuItemForAction(KosmoNewFileAction)
      require not item.isNil
      require item.target() of Responder
      check not (item.target() of ClosureTarget)
      managerRef.target = Responder(item.target())
      frontend.close()
    check not managerRef.isNil
    check app.terminate() == trNow
    check managerRef.isNil

  test "closed explicit manager does not leave dangling frontend or menu targets":
    let app = newApplication("Explicit session lifetime")
    var
      frontend: KosmoApplication
      managerRef: BackRef[Responder]
    block:
      let manager = newKosmoWindowManager(app)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
      let item = app.mainMenu().menuItemForAction(KosmoNewFileAction)
      require not item.isNil
      managerRef.target = Responder(item.target())
      manager.close()
    check managerRef.isNil
    check frontend.openProject(getTempDir()).isNil
    let item = app.mainMenu().menuItemForAction(KosmoNewFileAction)
    check item.target().isNil

  test "workspace callbacks do not retain the closed window's content":
    let app = newApplication("Closed workspace views")
    let manager = newKosmoWindowManager(app)
    var content: BackRef[View]
    block:
      let frontend = newKosmoApplication(manager, monitorsGitStatus = false)
      content.target = frontend.contentView
      manager.close()
    check content.isNil

  test "installs bundled fonts as Kosmo defaults":
    let
      root = createTempDir("merenda-kosmo-fonts-", "")
      app = newApplication("Kosmo Bundled Fonts Test")
      manager = newKosmoWindowManager(app, assetCacheDirectory = root)
    defer:
      manager.close()
      removeDir(root)

    let
      interfaceFaces = app.appearance().fontFaces(frUI)
      interfaceFace = interfaceFaces.regular
      monospaceFace = app.appearance().fontFace(frMonospace)
    check app.appearance().fontName(frUI) == KosmoInterfaceFontName
    check app.appearance().fontName(frMonospace) == KosmoMonospaceFontName
    for face in [
      interfaceFace, interfaceFaces.italic, interfaceFaces.bold, monospaceFace
    ]:
      check fileExists(face.file.path)
    let
      interfaceStyle = app.appearance().resolveTextStyle(
          controlStyle(srTextView), color(0.0, 0.0, 0.0), insets(0.0)
        )
      monospaceStyle = app.appearance().resolveTextStyle(
          controlStyle(srMonoTextView), color(0.0, 0.0, 0.0), insets(0.0)
        )
    discard interfaceStyle.textFont(frUI)
    discard monospaceStyle.textFont(frMonospace)

    app.showMerendaSettings()
    check app.appearance().fontFace(frUI) == interfaceFace
    check app.appearance().fontFace(frMonospace) == monospaceFace
    app.windows[^1].close()

  test "falls back to system fonts when the asset cache cannot be written":
    let
      root = createTempDir("merenda-kosmo-font-fallback-", "")
      cachePath = root / "not-a-directory"
      app = newApplication("Kosmo Font Fallback Test")
    defer:
      removeDir(root)
    writeFile(cachePath, "occupied")

    let manager = newKosmoWindowManager(app, assetCacheDirectory = cachePath)
    defer:
      manager.close()
    check app.appearance().fontName(frUI) == platformDefaultFontName(frUI)
    check app.appearance().fontName(frMonospace) == platformDefaultFontName(frMonospace)

  test "defers unused bundled font installation until settings requests it":
    let
      root = createTempDir("merenda-kosmo-deferred-fonts-", "")
      cachePath = root / "assets"
      configPath = root / "config.json"
      config = KosmoConfig(
        merendaFont: "Configured Interface", merendaMonoFont: "Configured Monospace"
      )
      app = newApplication("Kosmo Deferred Fonts Test")
    defer:
      removeDir(root)
    require config.saveKosmoConfig(configPath)

    let manager = newKosmoWindowManager(
      app, configPath = configPath, assetCacheDirectory = cachePath
    )
    defer:
      manager.close()
    check not dirExists(cachePath)

    app.showMerendaSettings()
    check dirExists(cachePath)
    for fileName in [
      KosmoInterfaceFontFileName, KosmoInterfaceItalicFontFileName,
      KosmoInterfaceBoldFontFileName, KosmoMonospaceFontFileName,
    ]:
      var found = false
      for path in walkDirRec(cachePath):
        if path.extractFilename().endsWith(fileName):
          found = true
      check found
    app.windows[^1].close()

  test "does not install bundled fonts without an application":
    let
      root = createTempDir("merenda-kosmo-no-app-fonts-", "")
      cachePath = root / "assets"
      manager = newKosmoWindowManager(app = nil, assetCacheDirectory = cachePath)
    defer:
      manager.close()
      removeDir(root)

    check not dirExists(cachePath)

  test "round trips appearance, file-tree and remote project choices as JSON":
    let
      root = createTempDir("merenda-kosmo-config-", "")
      path = root / "config.json"
      config = KosmoConfig(
        moeTheme: KosmoMoeDefaultThemeIdentifier,
        terminalTheme: "config:terminal",
        nimLspCommand: "custom-server --stdio",
        merendaTheme: "aqua",
        merendaFont: "Iosevka",
        merendaMonoFont: "JetBrains Mono",
        merendaFontSize: 17.0'f32,
        merendaInvertScrolling: true,
        merendaUiScale: 1.25'f32,
        merendaGlyphPositioning: "subpixel-shift",
        merendaLcdFiltering: true,
        merendaAutoSaveDefaults: true,
        fileTreeIndentation: 8.0'f32,
        remoteProjects: {
          root: @[RemoteProject(host: "work", path: "~/My Project", direct: true)]
        }.toTable(),
        terminalInput: "raw",
      )
    defer:
      removeDir(root)

    check config.saveKosmoConfig(path)
    # Configuration keys are a public format that users can edit by hand.
    let node = parseJson(readFile(path))
    check node["moeTheme"].getStr() == KosmoMoeDefaultThemeIdentifier
    check node["terminalTheme"].getStr() == "config:terminal"
    check node["nimLspCommand"].getStr() == "custom-server --stdio"
    check node["merendaTheme"].getStr() == "aqua"
    check node["merendaFont"].getStr() == "Iosevka"
    check node["merendaMonoFont"].getStr() == "JetBrains Mono"
    check node["merendaFontSize"].getFloat() == float(config.merendaFontSize)
    check node["merendaInvertScrolling"].getBool()
    check node["merendaUiScale"].getFloat() == float(config.merendaUiScale)
    check node["merendaGlyphPositioning"].getStr() == "subpixel-shift"
    check node["merendaLcdFiltering"].getBool()
    check node["merendaAutoSaveDefaults"].getBool()
    check node["fileTreeIndentation"].getFloat() == float(config.fileTreeIndentation)
    check node["terminalInput"].getStr() == "raw"
    check node["remoteProjects"][root][0]["host"].getStr() == "work"
    check loadKosmoConfig(path) == config

  test "SSH project history upgrades a single destination and remembers folders per workspace":
    let root = createTempDir("kosmo-project-history-", "")
    defer:
      removeDir(root)
    let path = root / "config.json"
    writeFile(
      path, """{"remoteProjects":{"work":{"host":"dev","path":"~/a","direct":true}}}"""
    )
    var config = loadKosmoConfig(path)
    let first = RemoteProject(host: "dev", path: "~/a")
    let other = RemoteProject(host: "dev", path: "~/b")
    require config.remoteProjects.hasKey("work")
    check config.remoteProjects["work"][0].direct
    config.recordRemoteProject("work", other)
    config.recordRemoteProject("work", first)
    config.recordRemoteProject("personal", other)
    check config.remoteProjects["work"] == @[first, other]
    config.recordRemoteProject("work", other, remember = false)
    check config.remoteProjects["work"] == @[first]
    check config.remoteProjects["personal"] == @[other]
    for i in 1 .. RecentRemoteProjectLimit:
      config.recordRemoteProject("work", RemoteProject(host: "dev", path: $i))
    check config.remoteProjects["work"].len == RecentRemoteProjectLimit
    check first notin config.remoteProjects["work"]

  test "older and partial configurations retain preferences and default indentation":
    let
      root = createTempDir("merenda-kosmo-old-config-", "")
      path = root / "config.json"
      config = KosmoConfig(
        moeTheme: "catppuccin-mocha",
        nimLspCommand: "custom-server --stdio",
        merendaTheme: "aqua",
        merendaFontSize: 17.0'f32,
      )
    defer:
      removeDir(root)
    check loadKosmoConfig(path).fileTreeIndentation == 10.0'f32
    require config.saveKosmoConfig(path)
    let node = parseJson(readFile(path))
    node.delete("fileTreeIndentation")
    node.delete("terminalInput")
    writeFile(path, node.pretty())
    check loadKosmoConfig(path) == config
    check loadKosmoConfig(path).fileTreeIndentation == 10.0'f32

    writeFile(path, "{\"fileTreeIndentation\":0.0,\"merendaTheme\":\"aqua\"}")
    let partial = loadKosmoConfig(path)
    check partial.merendaTheme == "aqua"
    check partial.fileTreeIndentation == 0.0'f32
    check partial.terminalOptionAsMeta == DefaultTerminalOptionAsMeta
    check parseTerminalInputPolicy(partial.terminalInput) ==
      KosmoTerminalInputPolicy.Hybrid
    check parseTerminalInputPolicy("unrecognized") == KosmoTerminalInputPolicy.Hybrid

  test "Nimdex starts stopped when no saved choice exists":
    let
      root = createTempDir("merenda-kosmo-nimdex-default-", "")
      path = root / "config.json"
      app = newApplication("Kosmo Nimdex Default Test")
    defer:
      removeDir(root)
    writeFile(path, "{\"nimLspCommand\":\"nimdex daemon\",\"nimdexStopped\":false}")
    check not loadKosmoConfig(path).nimdexAutoStart
    check loadKosmoConfig(path).nimLspCommand == "nimdex daemon"
    let manager = newKosmoWindowManager(app, configPath = path)
    defer:
      manager.close()
    let frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    let toggle = frontend.contentView.viewWithIdentifier("kosmo.nimdex.toggle")
    require toggle of Button
    check Button(toggle).toolTip == "Start Nimdex"
    check not frontend.editorView.editor.nimdexRequested()

  test "passes the configured Nim server command to Moe":
    let
      root = createTempDir("merenda-kosmo-nim-lsp-", "")
      path = root / "config.json"
      app = newApplication("Kosmo Nim LSP Config Test")
      command = "custom-server --stdio"
      config = KosmoConfig(nimLspCommand: command, nimdexAutoStart: true)
    defer:
      removeDir(root)
    require config.saveKosmoConfig(path)
    let manager = newKosmoWindowManager(app, configPath = path)
    defer:
      manager.close()
    let frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    check frontend.editorView.editor.nimLspConfiguration() ==
      (enabled: true, command: command)
    let toggle = frontend.contentView.viewWithIdentifier("kosmo.nimdex.toggle")
    require toggle of Button
    check Button(toggle).toolTip == "Stop Nimdex"
    require Button(toggle).tryToPerform(performClick(), DynamicAgent(toggle))
    check not frontend.editorView.editor.nimdexRequested()
    check Button(toggle).toolTip == "Start Nimdex"
    check loadKosmoConfig(path).nimdexAutoStart

  test "passes a persisted TCP endpoint through the standalone LSP launcher":
    let
      root = createTempDir("merenda-kosmo-tcp-lsp-", "")
      path = root / "config.json"
      app = newApplication("Kosmo TCP LSP Config Test")
      address = "tcp://127.0.0.1:49153"
      config = KosmoConfig(nimLspCommand: address, nimdexAutoStart: true)
      previousLauncher = kosmoLspLauncherExecutable
    kosmoLspLauncherExecutable = getAppFilename()
    defer:
      kosmoLspLauncherExecutable = previousLauncher
      removeDir(root)
    require config.saveKosmoConfig(path)
    check loadKosmoConfig(path).nimLspCommand == address
    let manager = newKosmoWindowManager(app, configPath = path)
    defer:
      manager.close()
    let frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    check frontend.editorView.editor.nimLspConfiguration() ==
      (enabled: true, command: address)

  test "Nimdex automatic startup preference persists":
    let
      root = createTempDir("kosmo-nimdex-autostart-", "")
      path = root / "config.json"
      app = newApplication("Nimdex automatic startup setting")
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    require frontend.showSettings()
    let tabs = TabView(
      frontend.settingsWindow().contentView().viewWithIdentifier(
        KosmoSettingsTabsIdentifier
      )
    )
    require tabs.selectPage(KosmoNimdexSettingsTabIdentifier)
    let view = frontend.settingsWindow().contentView().viewWithIdentifier(
        "kosmo.settings.nimdex.autostart"
      )
    require view of Button
    let button = Button(view)
    check button.state == bsOff
    require button.tryToPerform(performClick(), DynamicAgent(button))
    check loadKosmoConfig(path).nimdexAutoStart
    require button.tryToPerform(performClick(), DynamicAgent(button))
    check not loadKosmoConfig(path).nimdexAutoStart

  test "editor pane preference is configurable and persisted":
    let
      root = createTempDir("kosmo-editor-pane-setting-", "")
      path = root / "config.json"
      app = newApplication("Editor pane setting")
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
      second = newKosmoApplication(manager, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    check loadKosmoConfig(path).preferEditorPanes
    require frontend.showSettings()
    let view = frontend.settingsWindow().contentView().viewWithIdentifier(
        KosmoPreferEditorPanesIdentifier
      )
    require view of Button
    let button = Button(view)
    check button.state == bsOn
    require button.tryToPerform(performClick(), DynamicAgent(button))
    check not frontend.preferEditorPanes()
    check not second.preferEditorPanes()
    check not loadKosmoConfig(path).preferEditorPanes
    let reloaded =
      newKosmoWindowManager(newApplication("Reload setting"), configPath = path)
    defer:
      reloaded.close()
    let restored = newKosmoApplication(reloaded, monitorsGitStatus = false)
    check not restored.preferEditorPanes()

  test "terminal Option as Meta persists across windows and application instances":
    let
      root = createTempDir("kosmo-option-meta-setting-", "")
      path = root / "config.json"
      app = newApplication("Option as Meta setting")
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
      second = newKosmoApplication(manager, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    check loadKosmoConfig(path).terminalOptionAsMeta == DefaultTerminalOptionAsMeta
    let terminal = newTerminalView()
    require second.openDocument(
      newKosmoPaneDocument("kosmo.test.option-meta", "Terminal", terminal)
    )
    for enabled in [not DefaultTerminalOptionAsMeta, DefaultTerminalOptionAsMeta]:
      frontend.terminalOptionAsMeta = enabled
      check second.terminalOptionAsMeta == enabled
      check terminal.optionAsMeta == enabled
      check loadKosmoConfig(path).terminalOptionAsMeta == enabled
      let reloaded = newKosmoWindowManager(
        newApplication("Reload Option as Meta"), configPath = path
      )
      let restored = newKosmoApplication(reloaded, monitorsGitStatus = false)
      check restored.terminalOptionAsMeta == enabled
      reloaded.close()

  test "Markdown justification persists across windows and application instances":
    let
      root = createTempDir("kosmo-justify-markdown-setting-", "")
      path = root / "config.json"
      app = newApplication("Justify Markdown setting")
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
      second = newKosmoApplication(manager, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    check not frontend.justifyMarkdown
    check not second.editorPane.markdownControls.markdownPresentationStyle().justifiesParagraphs
    for enabled in [true, false]:
      frontend.justifyMarkdown = enabled
      check second.justifyMarkdown == enabled
      for target in [KosmoThemeTarget.Markdown, KosmoThemeTarget.GitHub]:
        check second.editorPane.markdownControls.markdownPresentationStyle(target).justifiesParagraphs ==
          enabled
      check loadKosmoConfig(path).justifyMarkdown == enabled
      let reloaded = newKosmoWindowManager(
        newApplication("Reload Justify Markdown"), configPath = path
      )
      let restored = newKosmoApplication(reloaded, monitorsGitStatus = false)
      check restored.justifyMarkdown == enabled
      reloaded.close()

  test "ignores malformed JSON configuration":
    let
      root = createTempDir("merenda-kosmo-invalid-config-", "")
      path = root / "config.json"
    defer:
      removeDir(root)
    writeFile(path, "{\"moeTheme\":")

    check loadKosmoConfig(path) == KosmoConfig()

  test "loads saved appearance and Moe theme preferences":
    let
      root = createTempDir("merenda-kosmo-load-config-", "")
      path = root / "config.json"
      config = KosmoConfig(
        moeTheme: KosmoMoeDefaultThemeIdentifier,
        merendaTheme: "punch",
        merendaFont: "Iosevka",
        merendaMonoFont: "JetBrains Mono",
        merendaFontSize: 17.0'f32,
        merendaInvertScrolling: true,
        merendaUiScale: 1.25'f32,
        merendaGlyphPositioning: "subpixel-glyphs",
        merendaLcdFiltering: true,
        merendaTextHinting: "full",
        merendaAutoSaveDefaults: true,
        fileTreeIndentation: 8.0'f32,
      )
      app = newApplication("Kosmo Config Test")
      originalTextRendering = app.textRendering
    defer:
      app.textRendering = originalTextRendering
      removeDir(root)
    require config.saveKosmoConfig(path)

    let manager = newKosmoWindowManager(app, configPath = path)
    defer:
      manager.close()
    let frontend = newKosmoApplication(manager, monitorsGitStatus = false)

    check app.appearance().fontName(frUI) == config.merendaFont
    check app.appearance().fontName(frMonospace) == config.merendaMonoFont
    check app
      .appearance()
      .resolveTextStyle(controlStyle(srTextView), color(0.0, 0.0, 0.0), insets(0.0)).fontSize ==
      config.merendaFontSize
    check app
      .appearance()
      .resolveTextStyle(controlStyle(srMonoTextView), color(0.0, 0.0, 0.0), insets(0.0)).fontSize ==
      config.merendaFontSize
    check frontend.editorView.fontSize == config.merendaFontSize
    check frontend.editorView.editor.activeMoeThemeIdentifier() == config.moeTheme
    check frontend.fileTree.indentationPerLevel == config.fileTreeIndentation
    check app.invertScrolling == config.merendaInvertScrolling
    check abs(app.uiScale - config.merendaUiScale) < 0.0001'f32
    check app.textRendering ==
      TextRenderingSettings(
        positioning: gpSubpixelGlyphs, lcdFiltering: true, hinting: TextHinting.Full
      )
    check app.merendaSettingsAutoSaveDefaults == config.merendaAutoSaveDefaults
    check app.merendaSettingsThemeIdentifier == config.merendaTheme

  test "saves Merenda settings for the next Kosmo launch":
    let
      root = createTempDir("merenda-kosmo-settings-save-", "")
      path = root / "config.json"
      assetCache = root / "assets"
      app = newApplication("Kosmo Settings Save Test")
      manager =
        newKosmoWindowManager(app, configPath = path, assetCacheDirectory = assetCache)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
      originalTextRendering = app.textRendering
    defer:
      app.textRendering = originalTextRendering
      manager.close()
      removeDir(root)

    app.textRendering = TextRenderingSettings(
      positioning: gpStandard, lcdFiltering: true, hinting: TextHinting.None
    )
    app.showMerendaSettings()
    let settingsWindow = app.windows[^1]
    let
      themeView =
        settingsWindow.contentView().viewWithIdentifier("settings-theme-picker")
      tabsView = settingsWindow.contentView().viewWithIdentifier("settings-tabs")
    require themeView of ComboBox
    require tabsView of TabView
    let themePicker = ComboBox(themeView)
    themePicker.selectedIndex = 1
    check themePicker.sendAction()
    let tabs = TabView(tabsView)
    require tabs.selectPage("appearance")
    let scaleView =
      settingsWindow.contentView().viewWithIdentifier(SettingsUiScaleIdentifier)
    require scaleView of Stepper
    require tabs.selectPage(SettingsBehaviorTabIdentifier)
    let
      invertView = settingsWindow.contentView().viewWithIdentifier(
          SettingsInvertScrollingIdentifier
        )
      saveView =
        settingsWindow.contentView().viewWithIdentifier(SettingsSaveDefaultsIdentifier)
    require invertView of Button
    require saveView of Button
    let
      scaleStepper = Stepper(scaleView)
      invertButton = Button(invertView)
      saveButton = Button(saveView)
    check scaleStepper.incrementValue()
    invertButton.state = bsOn
    check invertButton.sendAction()
    check saveButton.sendAction()

    let saved = loadKosmoConfig(path)
    check saved.merendaTheme == "aqua"
    check abs(saved.merendaUiScale - app.uiScale) < 0.0001'f32
    check saved.merendaInvertScrolling
    check saved.merendaGlyphPositioning == "standard"
    check saved.merendaLcdFiltering
    check saved.merendaTextHinting == "none"
    check saved.merendaAutoSaveDefaults == false
    check saved.merendaFont.len == 0
    check saved.merendaMonoFont.len == 0

    settingsWindow.close()
    let
      app2 = newApplication("Kosmo Settings Reload Test")
      manager2 = newKosmoWindowManager(
        app2, configPath = path, assetCacheDirectory = root / "assets-reload"
      )
    defer:
      manager2.close()
    check app2.merendaSettingsThemeIdentifier == "aqua"
    check abs(app2.uiScale - saved.merendaUiScale) < 0.0001'f32
    check app2.invertScrolling
    check app2.textRendering.hinting == TextHinting.None

  test "appearance defaults are opt-in, editable per area and independent of current themes":
    let
      root = createTempDir("kosmo-text-defaults-", "")
      path = root / "config.json"
      app = newApplication("Text theme defaults")
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, root, monitorsGitStatus = false)
      second = newKosmoApplication(manager, root, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    app.addWindow(frontend.window)
    app.addWindow(second.window)
    require frontend.showSettings()
    let
      panel = frontend.settingsWindow().window()
      content = panel.contentView()
      tabs = TabView(content.viewWithIdentifier(KosmoSettingsTabsIdentifier))
      editor = frontend.editorView.editor
      original = editor.activeMoeThemeIdentifier()
    let catalog = editor.availableMoeThemes()
    proc themeId(name: string): string =
      for theme in catalog:
        if theme.name == name:
          return theme.identifier
      raise newException(ValueError, "Missing test theme " & name)

    var choicesByName: seq[KosmoMoeThemeSetting]
    for theme in catalog:
      choicesByName.add KosmoMoeThemeSetting(
        identifier: theme.identifier, name: theme.name
      )
    for appearance in SettingsTheme:
      let defaults =
        KosmoTextThemePreferences().textThemeDefaults(appearance, choicesByName)
      check defaults[KosmoThemeTarget.Moe] != KosmoMoeDefaultThemeIdentifier

    let
      rose = themeId("Rose Pine")
      wave = themeId("Kanagawa Wave")
      light = themeId("GitHub Light")
      dark = themeId("One Dark")
    require tabs.selectPage(KosmoAppearanceSettingsTabIdentifier)
    let
      picker = ComboBox(content.viewWithIdentifier(SettingsThemePickerIdentifier))
      follow = Button(content.viewWithIdentifier(KosmoFollowAppearanceIdentifier))
      customize = Button(content.viewWithIdentifier(KosmoCustomizeThemesIdentifier))
      restore = Button(content.viewWithIdentifier(KosmoRestoreThemesIdentifier))
    proc switchTo(appearance: SettingsTheme) =
      picker.selectedIndex = appearance.ord + 1
      require picker.sendAction()

    content.layoutSubtreeIfNeeded()
    for control in [follow, customize, restore]:
      control.checkVisibleIn(content)
    check follow.state == bsOff
    switchTo(stPeachy)
    check editor.activeMoeThemeIdentifier() == original
    follow.state = bsOn
    require follow.sendAction()
    check editor.activeMoeThemeIdentifier() == rose
    check not restore.enabled
    require customize.sendAction()
    require tabs.selectedItem().identifier == KosmoMoeThemesSettingsTabIdentifier
    let
      scope = ComboBox(content.viewWithIdentifier(KosmoThemeScopeIdentifier))
      targets = TableView(content.viewWithIdentifier(KosmoThemeTargetIdentifier))
      choices = TableView(content.viewWithIdentifier(KosmoMoeThemesTableIdentifier))
    check scope.stringValue == "Defaults for Peachy"
    targets.selectedIndexes = @[0]
    choices.selectedIndex = choices.tableRowIndexForIdentifier(wave)
    check editor.activeMoeThemeIdentifier() == wave
    check second.editorView.editor.activeMoeThemeIdentifier() == wave
    check loadKosmoConfig(path).terminalTheme == rose
    scope.selectedIndex = stAqua.ord + 1
    require scope.sendAction()
    targets.selectedIndexes = @[1, 4]
    choices.selectedIndex = choices.tableRowIndexForIdentifier(dark)
    check editor.activeMoeThemeIdentifier() == wave
    check loadKosmoConfig(path).terminalTheme == rose

    require tabs.selectPage(KosmoAppearanceSettingsTabIdentifier)
    require tabs.selectPage(KosmoMoeThemesSettingsTabIdentifier)
    check scope.stringValue == "Current text themes"
    targets.selectedIndexes = @[0]
    choices.selectedIndex = choices.tableRowIndexForIdentifier(dark)
    check editor.activeMoeThemeIdentifier() == dark
    require tabs.selectPage(KosmoAppearanceSettingsTabIdentifier)
    switchTo(stAqua)
    let saved = loadKosmoConfig(path)
    check saved.textThemes.followAppearance
    check saved.textThemes.overrides.len == 3
    check saved.moeTheme == light
    check saved.terminalTheme == dark
    check saved.gitHubTheme == dark
    check saved.markdownTheme == light
    check saved.gitDiffTheme == light
    switchTo(stPeachy)
    check editor.activeMoeThemeIdentifier() == wave
    require restore.enabled
    require restore.sendAction()
    check editor.activeMoeThemeIdentifier() == rose
    check loadKosmoConfig(path).textThemes.overrides.len == 2
    follow.state = bsOff
    require follow.sendAction()
    switchTo(stAqua)
    check editor.activeMoeThemeIdentifier() == rose
    check not loadKosmoConfig(path).textThemes.followAppearance

  test "inherited Merenda switches load defaults but font changes preserve current themes":
    let
      root = createTempDir("kosmo-inherit-text-", "")
      path = root / "config.json"
      app = newApplication("Inherited text themes")
    var config = KosmoConfig(merendaTheme: "peachy")
    config.textThemes.followAppearance = true
    config.textThemes.setDefault("peachy", KosmoThemeTarget.Moe, "config:missing")
    require config.saveKosmoConfig(path)
    let
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, root, monitorsGitStatus = false)
      editor = frontend.editorView.editor
    defer:
      manager.close()
      removeDir(root)
    app.addWindow(frontend.window)
    check editor.activeMoeThemeIdentifier().endsWith("rose-pine.toml")
    app.showMerendaSettings()
    let panel = app.windows[^1]
    defer:
      panel.close()
    let picker =
      ComboBox(panel.contentView().viewWithIdentifier(SettingsThemePickerIdentifier))
    require not picker.isNil
    picker.selectedIndex = stSeafoamDark.ord
    require picker.sendAction()
    check editor.activeMoeThemeIdentifier().endsWith("everforest-dark.toml")
    require frontend.setMoeTheme(KosmoMoeDefaultThemeIdentifier)
    frontend.interfaceStyle = KosmoInterfaceStyle(fontSize: 17)
    check editor.activeMoeThemeIdentifier() == KosmoMoeDefaultThemeIdentifier

  test "Kosmo Settings themes Kosmo windows without changing Merenda's theme":
    let
      root = createTempDir("merenda-kosmo-interface-theme-", "")
      path = root / "config.json"
      app = newApplication("Kosmo Interface Theme Test")
      manager = newKosmoWindowManager(
        app, configPath = path, assetCacheDirectory = root / "assets"
      )
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    app.addWindow(frontend.window)
    require frontend.showSettings()
    let
      panel = frontend.settingsWindow().window()
      tabsView = panel.contentView().viewWithIdentifier(KosmoSettingsTabsIdentifier)
    let tabs = TabView(tabsView)
    require tabs.selectPage(KosmoTypographySettingsTabIdentifier)
    require tabs.selectPage(KosmoAppearanceSettingsTabIdentifier)
    panel.contentView().layoutSubtreeIfNeeded()
    tabs.checkVisibleIn(panel.contentView())
    check panel.contentView().viewWithIdentifier(SettingsUiScaleIdentifier).isNil
    let themeView =
      panel.contentView().viewWithIdentifier(SettingsThemePickerIdentifier)
    let
      themePicker = ComboBox(themeView)
      textStyle = controlStyle(srTextView)
      merendaTheme = app.merendaSettingsThemeIdentifier
      aquaBackground = initAquaTheme().resolveFill(
          controlStyle(srView), fill(color(0, 0, 0, 0)), StyleBackgroundFill
        )
    proc background(window: Window): Fill =
      window.effectiveAppearance().theme.resolveFill(
        controlStyle(srView), fill(color(0, 0, 0, 0)), StyleBackgroundFill
      )

    check themePicker.stringValue == "Use Merenda Settings"
    check not frontend.window.hasAppearance

    var
      appearance = app.effectiveAppearance()
      builder = initThemeBuilder(initMacOSDarkTheme())
    let inheritedSize = appearance.resolveLength(textStyle, StyleFontSize, 14.0'f32) + 4
    builder[srTextView, StyleFontSize] = inheritedSize
    appearance.theme = builder.finish()
    app.setAppearance(appearance)
    let merendaGeneration = app.appearance().theme.generation

    themePicker.selectedIndex = 2
    check themePicker.sendAction()
    check themePicker.stringValue == "Aqua"
    check frontend.interfaceStyle.theme == "aqua"
    check frontend.window.hasAppearance
    check panel.hasAppearance
    check frontend.window.background() == aquaBackground
    check app.appearance().theme.generation == merendaGeneration
    check app.merendaSettingsThemeIdentifier == merendaTheme
    var saved = loadKosmoConfig(path)
    check saved.kosmoTheme == "aqua"
    check saved.kosmoFontSize == 0.0'f32
    check saved.merendaTheme.len == 0
    check frontend.window.effectiveAppearance().resolveLength(
      textStyle, StyleFontSize, 0.0'f32
    ) == inheritedSize

    let second = newKosmoApplication(manager, monitorsGitStatus = false)
    second.show()
    check second.window.background() == aquaBackground
    let fallback = fill(color(0, 0, 0, 0))
    for context in [
      controlStyle(srDocumentTabBar), controlStyle(srDocumentTab, {ssSelected})
    ]:
      let themedFill =
        second.window.effectiveAppearance().resolveFill(context, fallback)
      check app.effectiveAppearance().resolveFill(context, fallback) != themedFill
      check frontend.documentTabs.effectiveAppearance().resolveFill(context, fallback) ==
        themedFill
      check second.documentTabs.effectiveAppearance().resolveFill(context, fallback) ==
        themedFill

    themePicker.selectedIndex = 0
    check themePicker.sendAction()
    check frontend.interfaceStyle.isEmpty
    check not frontend.window.hasAppearance
    check not second.window.hasAppearance
    saved = loadKosmoConfig(path)
    check saved.kosmoTheme.len == 0
    check app.appearance().theme.generation == merendaGeneration

    require tabs.selectPage(KosmoTypographySettingsTabIdentifier)
    let
      sizeStepper =
        Stepper(panel.contentView().viewWithIdentifier("settings-font-size-stepper"))
      applyFont = Button(panel.contentView().viewWithIdentifier("settings-apply-font"))
      kosmoSize = inheritedSize + 2
    require not sizeStepper.isNil
    require not applyFont.isNil
    sizeStepper.value = kosmoSize
    require sizeStepper.sendAction()
    require applyFont.sendAction()
    check loadKosmoConfig(path).kosmoFontSize == kosmoSize

    require tabs.selectPage(KosmoAppearanceSettingsTabIdentifier)
    themePicker.selectedIndex = 2
    require themePicker.sendAction()
    check loadKosmoConfig(path).kosmoFontSize == kosmoSize
    check frontend.window.effectiveAppearance().resolveLength(
      textStyle, StyleFontSize, 0.0'f32
    ) == kosmoSize

  test "Kosmo-only fonts follow later Merenda theme changes":
    let
      root = createTempDir("merenda-kosmo-interface-font-", "")
      path = root / "config.json"
      app = newApplication("Kosmo Interface Font Test")
    defer:
      removeDir(root)
    require KosmoConfig(kosmoFontSize: 21.0'f32).saveKosmoConfig(path)
    let manager = newKosmoWindowManager(
      app, configPath = path, assetCacheDirectory = root / "assets"
    )
    defer:
      manager.close()
    let frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    proc fontSize(window: Window): float32 =
      window.effectiveAppearance().resolveLength(
        controlStyle(srTextView), StyleFontSize, 0.0'f32
      )

    check frontend.interfaceStyle.fontSize == 21.0'f32
    check frontend.window.fontSize() == 21.0'f32
    check app.effectiveAppearance().resolveLength(
      controlStyle(srTextView), StyleFontSize, 0.0'f32
    ) != 21.0'f32

    var punch = app.effectiveAppearance()
    punch.theme = initPunchTheme()
    app.setAppearance(punch)
    let punchBackground = initPunchTheme().resolveFill(
        controlStyle(srView), fill(color(0, 0, 0, 0)), StyleBackgroundFill
      )
    check frontend.window.effectiveAppearance().theme.resolveFill(
      controlStyle(srView), fill(color(0, 0, 0, 0)), StyleBackgroundFill
    ) == punchBackground
    check frontend.window.fontSize() == 21.0'f32

  test "live monospace appearance changes reach the editor and terminal":
    let
      app = newApplication("Kosmo Live Font Test")
      frontend = newKosmoApplication(app, monitorsGitStatus = false)
    defer:
      frontend.close()
    frontend.show()
    let terminal = newKosmoTerminalView()
    require frontend.openDocument(
      newKosmoPaneDocument("font-terminal", "Terminal", terminal)
    )

    var
      appearance = app.effectiveAppearance()
      builder = initThemeBuilder(appearance.theme)
    builder.setFontName(frMonospace, "Kosmo Test Mono")
    builder[srMonoTextView, StyleFontSize] = 19.0'f32
    appearance.theme = builder.finish()
    app.setAppearance(appearance)

    check frontend.editorView.fontName == "Kosmo Test Mono"
    check frontend.editorView.fontSize == 19.0'f32
    check terminal.fontName == "Kosmo Test Mono"

  test "persists a selected Moe theme":
    let
      root = createTempDir("merenda-kosmo-save-config-", "")
      path = root / "config.json"
      app = newApplication("Kosmo Config Save Test")
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)

    check frontend.setMoeTheme(KosmoMoeDefaultThemeIdentifier)
    check loadKosmoConfig(path).moeTheme == KosmoMoeDefaultThemeIdentifier

  test "restores separate rich text theme selections":
    let
      root = createTempDir("merenda-kosmo-rich-themes-", "")
      path = root / "config.json"
      app = newApplication("Rich Text Theme Restore Test")
      initial = newKosmoApplication(app, monitorsGitStatus = false)
      themes = initial.editorView.editor.availableMoeThemes()
    require themes.len >= 3
    let config = KosmoConfig(
      markdownTheme: themes[0].identifier,
      gitDiffTheme: themes[1].identifier,
      gitHubTheme: themes[2].identifier,
    )
    initial.close()
    require config.saveKosmoConfig(path)
    let
      manager = newKosmoWindowManager(app, configPath = path)
      frontend = newKosmoApplication(manager, monitorsGitStatus = false)
    defer:
      manager.close()
      removeDir(root)
    let controls = frontend.editorPane.markdownControls
    check controls.markdownPresentationStyle(KosmoThemeTarget.Markdown).backgroundColor ==
      themes[0].palette.background.toColor()
    check controls.markdownPresentationStyle(KosmoThemeTarget.GitDiff).backgroundColor ==
      themes[1].palette.background.toColor()
    check controls.markdownPresentationStyle(KosmoThemeTarget.GitHub).backgroundColor ==
      themes[2].palette.background.toColor()
    check loadKosmoConfig(path).markdownTheme == config.markdownTheme
    check loadKosmoConfig(path).gitDiffTheme == config.gitDiffTheme
    check loadKosmoConfig(path).gitHubTheme == config.gitHubTheme
