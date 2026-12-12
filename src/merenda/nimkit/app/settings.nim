## Built-in Merenda settings panel.

import std/[algorithm, os, strutils, tables]

import sigils

import ../accessibility/accessibility
import ../containers/cascadingviews
import ../containers/formviews
import ../containers/stackviews
import ../containers/tabviews
import ../controls/buttons
import ../controls/comboboxes
import ../controls/fontpickers
import ../controls/steppers
import ../core/objectvalues
import ../core/selectors
import ../core/types
import ../drawing/textrendering
import ../responder/responders
import ../text/textfields
import ../themes
import ../view/views
import ./windows

type
  SettingsTheme = enum
    stDarkBSD
    stAqua
    stMacOS
    stMacOSDark
    stMacOSAdaptive
    stNebula
    stPeachy
    stSynthwave83
    stPunch

  AppearanceHandler* = proc(appearance: Appearance) {.closure.}
  InvertScrollingHandler* = proc(inverted: bool) {.closure.}
  UiScaleHandler* = proc(scale: float32) {.closure.}
  TextRenderingHandler* = proc(settings: TextRenderingSettings) {.closure.}
  SettingsThemeHandler* = proc(theme: string) {.closure.}
  SettingsAutoSaveHandler* = proc(enabled: bool) {.closure.}

  MerendaSettings* = object
    ## The committed Merenda settings presented to a persistence handler.
    theme*: string
    appearance*: Appearance
    invertScrolling*: bool
    uiScale*: float32
    textRendering*: TextRenderingSettings
    autoSaveDefaults*: bool

  SettingsSaveHandler* = proc(settings: MerendaSettings): bool {.closure.}

  SelectedFont = object
    name: string
    faces: FontFaceSet

  FontSelectionProc = proc(font: SelectedFont) {.closure.}
  FontLoadingProgressProc = proc(message: string) {.closure.}

  FontPickerFilter = enum
    fpfProportional
    fpfAll
    fpfMonospace

  FontCatalogLoader = ref object of AgentActor
    entries: seq[FontCatalogEntry]
    nextEntryIndex: int
    loadedEntryCount: int
    loadedFaceCount: int
    started: bool
    finished: bool

  FontPickerController = ref object of Responder
    catalogEntries: seq[FontCatalogEntry]
    items: Table[string, CascadingItem]
    faces: Table[string, FontCatalogFace]
    childIdentifiers: Table[string, seq[string]]
    childIndexes: Table[string, Table[string, int]]
    fontPicker: CascadingView
    needsFontPickerReload: bool
    pendingFontPickerBatchCount: int
    desiredSelectedFont: SelectedFont
    fontFilter: FontPickerFilter
    onlyDisplayableFonts: bool
    selectionHandler: FontSelectionProc
    progressHandler: FontLoadingProgressProc

  MerendaSettingsTab* = enum
    ## The pages a Merenda settings controller can contribute to a tab view.
    mstAppearance
    mstTypography
    mstBehavior

  SettingsAppearanceProvider* = proc(): Appearance {.closure.}

  MerendaSettingsController* = ref object of Responder
    ## Owns Merenda's settings pages so a host can present them in its own tab view.
    xFirstResponder: Responder
    xTabItems: seq[TabViewItem]
    fontPickerController: FontPickerController
    fontCatalogLoader: AgentProxy[FontCatalogLoader]
    fontLoadingPool: SigilThreadPoolPtr
    fontLoadingStopped: bool
    applyAppearanceHandler: AppearanceHandler
    inheritedAppearanceProvider: SettingsAppearanceProvider
    followsInheritedTheme: bool
    activeTheme: SettingsTheme
    baseAppearance: Appearance
    activeFontRole: FontRole
    previewFonts: array[FontRole, SelectedFont]
    previewFontSize: float32
    appliedFonts: array[FontRole, SelectedFont]
    appliedFontSize: float32
    fontLoadingStatus: string
    invertScrollingHandler: InvertScrollingHandler
    uiScaleHandler: UiScaleHandler
    textRenderingHandler: TextRenderingHandler
    appliedTextRendering: TextRenderingSettings
    themeHandler: SettingsThemeHandler
    saveDefaultsHandler: SettingsSaveHandler
    autoSaveDefaultsHandler: SettingsAutoSaveHandler
    defaultSettings: MerendaSettings
    settingsMessage: string
    autoSaveDefaults: bool
    previewUiScale: float32
    appliedUiScale: float32
    preview: Label
    status: Label
    fontSizeValue: Label
    fontSizeStepper: Stepper
    uiScaleValue: Label
    uiScaleStepper: Stepper
    glyphPositioningPicker: ComboBox
    hintingPicker: ComboBox
    lcdFilteringButton: Button
    glyphPositioningDetail: Label
    textRenderingDisplay: Label
    fontRoleButtons: array[FontRole, Button]
    onlyMonospaceFontsCheckbox: Button
    onlyDisplayableFontsCheckbox: Button
    invertScrollingButton: Button
    themePicker: ComboBox
    autoSaveDefaultsButton: Button

  MerendaSettingsWindow* = ref object of MerendaSettingsController
    ## Merenda's standalone settings panel around the shared settings pages.
    xWindow: Panel
    xContentView: View

const
  FontCatalogBatchSize = 1
  FontCatalogBatchesPerReload = 1
  SettingsMinimumFontSize = 6.0'f32
  SettingsMaximumFontSize = 120.0'f32
  SettingsDefaultFontSize = 14.0'f32
  SettingsMinimumUiScale = 0.5'f32
  SettingsMaximumUiScale = 3.0'f32
  SettingsDefaultUiScale = 1.0'f32
  SettingsThemePickerIdentifier* = "settings-theme-picker"
  SettingsUIFontButtonIdentifier* = "settings-ui-font-button"
  SettingsMonospaceFontButtonIdentifier* = "settings-monospace-font-button"
  SettingsFontPickerIdentifier* = "settings-font-picker"
  SettingsRefreshThemeIdentifier* = "settings-refresh-theme"
  SettingsFontPreviewIdentifier = "settings-font-preview"
  SettingsOnlyMonospaceFontsIdentifier = "settings-only-monospace-fonts"
  SettingsOnlyDisplayableFontsIdentifier = "settings-only-displayable-fonts"
  SettingsResetIdentifier* = "settings-reset"
  SettingsSaveDefaultsIdentifier* = "settings-save-defaults"
  SettingsAutoSaveDefaultsIdentifier* = "settings-auto-save-defaults"
  SettingsAppearanceTabIdentifier* = "appearance"
  SettingsTypographyTabIdentifier* = "typography"
  SettingsBehaviorTabIdentifier* = "behavior"
  SettingsInheritedThemeTitle = "Use Merenda Settings"
  SettingsInvertScrollingIdentifier* = "settings-invert-scrolling"
  SettingsUiScaleIdentifier* = "settings-ui-scale-stepper"
  SettingsGlyphPositioningIdentifier* = "settings-glyph-positioning"
  SettingsTextHintingIdentifier* = "settings-text-hinting"
  SettingsLcdFilteringIdentifier* = "settings-lcd-filtering"
  SettingsTextRenderingDisplayIdentifier* = "settings-text-rendering-display"

proc fontCatalogLoadRequested(controller: FontPickerController) {.signal.}
proc fontCatalogBatchLoaded(
  loader: FontCatalogLoader,
  entries: seq[FontCatalogEntry],
  loadedEntryCount: int,
  loadedFaceCount: int,
) {.signal.}

proc fontCatalogLoadingFinished(
  loader: FontCatalogLoader, loadedEntryCount: int, loadedFaceCount: int
) {.signal.}

proc fontCatalogLoadingFailed(loader: FontCatalogLoader, message: string) {.signal.}

proc addFontPickerItem(controller: FontPickerController, item: CascadingItem) =
  if item.identifier in controller.items:
    controller.items[item.identifier] = item
    return
  controller.items[item.identifier] = item
  let
    parentIdentifier = item.parentIdentifier
    childIndex = controller.childIdentifiers.getOrDefault(parentIdentifier).len

  controller.childIndexes.mgetOrPut(parentIdentifier, initTable[string, int]())[
    item.identifier
  ] = childIndex
  controller.childIdentifiers.mgetOrPut(parentIdentifier, @[]).add item.identifier

proc reindexFontPickerChildren(
    controller: FontPickerController, parentIdentifier: string
) =
  var indexes = initTable[string, int]()
  for index, identifier in controller.childIdentifiers.getOrDefault(parentIdentifier):
    indexes[identifier] = index
  controller.childIndexes[parentIdentifier] = move indexes

proc sortFontPickerLanguages(controller: FontPickerController) =
  var identifiers = controller.childIdentifiers.getOrDefault("")
  identifiers.sort(
    proc(left, right: string): int =
      let
        leftTitle = controller.items.getOrDefault(left).title
        rightTitle = controller.items.getOrDefault(right).title
        leftIsDefault = leftTitle == DefaultFontLanguage
        rightIsDefault = rightTitle == DefaultFontLanguage
      if leftIsDefault != rightIsDefault:
        return if leftIsDefault: -1 else: 1
      result = cmp(leftTitle.toLowerAscii(), rightTitle.toLowerAscii())
      if result == 0:
        result = cmp(leftTitle, rightTitle)
  )
  controller.childIdentifiers[""] = move identifiers
  controller.reindexFontPickerChildren("")

func fontPickerLanguageIdentifier(language: string): string =
  "system-font-language:" & language.toLowerAscii()

func fontPickerFamilyIdentifier(languageIdentifier, familyIdentifier: string): string =
  languageIdentifier & ":family:" & familyIdentifier

func fontPickerFaceIdentifier(languageIdentifier, faceIdentifier: string): string =
  languageIdentifier & ":face:" & faceIdentifier

func fontPickerFaceTitle(face: FontCatalogFace): string =
  result = if face.style.toLowerAscii() == "regular": "Normal" else: face.style
  if face.variable:
    result.add " (Variable)"

func defaultFontPickerPath(): seq[string] =
  @[DefaultFontLanguage.fontPickerLanguageIdentifier(), DefaultSystemFontIdentifier]

proc selectionPathForFont(
    controller: FontPickerController, selectedFont: SelectedFont
): seq[string] =
  if selectedFont.name.len == 0:
    return defaultFontPickerPath()
  for identifier, face in controller.faces:
    let matches =
      if selectedFont.faces.regular.file.path.len > 0:
        face.typeface == selectedFont.faces.regular
      else:
        face.fontName == selectedFont.name
    if not matches:
      continue
    let
      faceItem = controller.items.getOrDefault(identifier)
      familyIdentifier = faceItem.parentIdentifier
      familyItem = controller.items.getOrDefault(familyIdentifier)
      languageIdentifier = familyItem.parentIdentifier
    if familyIdentifier.len > 0 and languageIdentifier.len > 0:
      return @[languageIdentifier, familyIdentifier, identifier]

proc restoreFontPickerSelection(controller: FontPickerController) =
  if controller.fontPicker.isNil:
    return
  let path = controller.selectionPathForFont(controller.desiredSelectedFont)
  if path.len > 0:
    if controller.fontPicker.selectedPath != path:
      controller.fontPicker.selectedPath = path
  elif controller.desiredSelectedFont.name.len > 0 and
      controller.fontPicker.selectedPath.len > 0:
    controller.fontPicker.selectedPath = @[]

proc selectFont(controller: FontPickerController, font: SelectedFont) =
  controller.desiredSelectedFont = font
  controller.restoreFontPickerSelection()

proc addFontPickerLanguage(controller: FontPickerController, language: string): string =
  result = language.fontPickerLanguageIdentifier()
  if result notin controller.items:
    controller.addFontPickerItem(cascadeItem(result, language))
    controller.sortFontPickerLanguages()

proc addDefaultFontPickerItem(controller: FontPickerController) =
  let defaultLanguageIdentifier = controller.addFontPickerLanguage(DefaultFontLanguage)
  controller.addFontPickerItem(
    cascadeItem(
      DefaultSystemFontIdentifier,
      "System Default",
      parentIdentifier = defaultLanguageIdentifier,
      leaf = true,
      objectValue = toObj(""),
    )
  )

func isMonospaceCandidate(entry: FontCatalogEntry, face: FontCatalogFace): bool =
  face.monospace or entry.family.toLowerAscii().contains("mono") or
    face.fontName.toLowerAscii().contains("mono")

proc addFontCatalogEntry(controller: FontPickerController, entry: FontCatalogEntry) =
  for face in entry.faces:
    let isMonospace = entry.isMonospaceCandidate(face)
    let matchesFontKind =
      controller.fontFilter == fpfAll or
      isMonospace == (controller.fontFilter == fpfMonospace)
    if matchesFontKind and
        (not controller.onlyDisplayableFonts or face.supportsPreviewText):
      let languages =
        if face.languages.len > 0:
          face.languages
        else:
          @[face.language]
      for language in languages:
        let
          languageIdentifier = controller.addFontPickerLanguage(language)
          familyIdentifier =
            languageIdentifier.fontPickerFamilyIdentifier(entry.identifier)
          faceIdentifier = languageIdentifier.fontPickerFaceIdentifier(face.identifier)
        if familyIdentifier notin controller.items:
          controller.addFontPickerItem(
            cascadeItem(
              familyIdentifier, entry.family, parentIdentifier = languageIdentifier
            )
          )
        controller.addFontPickerItem(
          cascadeItem(
            faceIdentifier,
            face.fontPickerFaceTitle(),
            parentIdentifier = familyIdentifier,
            leaf = true,
            objectValue = toObj(face.fontName),
          )
        )
        controller.faces[faceIdentifier] = face

proc checkFontCatalogEntryDisplayability(entry: var FontCatalogEntry) =
  for face in entry.faces.mitems:
    face.checkFontCatalogFaceDisplayability()

proc rebuildFontPickerItems(controller: FontPickerController) =
  controller.items.clear()
  controller.faces.clear()
  controller.childIdentifiers.clear()
  controller.childIndexes.clear()
  controller.addDefaultFontPickerItem()
  for entry in controller.catalogEntries.mitems:
    if controller.onlyDisplayableFonts:
      entry.checkFontCatalogEntryDisplayability()
    controller.addFontCatalogEntry(entry)

proc setFontFilter(controller: FontPickerController, value: FontPickerFilter) =
  if controller.fontFilter == value:
    return
  controller.fontFilter = value
  controller.rebuildFontPickerItems()
  if not controller.fontPicker.isNil:
    controller.fontPicker.reloadData()
    controller.restoreFontPickerSelection()
  controller.needsFontPickerReload = false
  controller.pendingFontPickerBatchCount = 0

proc setOnlyDisplayableFonts(controller: FontPickerController, value: bool) =
  if controller.onlyDisplayableFonts == value:
    return
  controller.onlyDisplayableFonts = value
  controller.rebuildFontPickerItems()
  if not controller.fontPicker.isNil:
    controller.fontPicker.reloadData()
    controller.restoreFontPickerSelection()
  controller.needsFontPickerReload = false
  controller.pendingFontPickerBatchCount = 0

proc reportFontLoadingProgress(
    controller: FontPickerController,
    loadedEntryCount, loadedFaceCount: int,
    finished = false,
) =
  if controller.progressHandler.isNil:
    return
  let prefix = if finished: "Loaded" else: "Loading fonts:"
  controller.progressHandler(
    prefix & " " & $loadedEntryCount & " families, " & $loadedFaceCount & " faces"
  )

proc reloadFontPickerIfVisible(controller: FontPickerController) =
  if controller.fontPicker.isNil or controller.fontPicker.isHiddenOrHasHiddenAncestor():
    return
  let horizontalOffset = controller.fontPicker.scrollView().contentOffset()
  var columnOffsets = newSeqOfCap[Point](controller.fontPicker.columnCount())
  for column in 0 ..< controller.fontPicker.columnCount():
    columnOffsets.add(
      controller.fontPicker.tableViewForColumn(column).scrollView().contentOffset()
    )
  controller.fontPicker.reloadData()
  controller.fontPicker.scrollView().contentOffset = horizontalOffset
  for column, offset in columnOffsets:
    let tableView = controller.fontPicker.tableViewForColumn(column)
    if not tableView.isNil:
      tableView.scrollView().contentOffset = offset
  controller.needsFontPickerReload = false
  controller.pendingFontPickerBatchCount = 0

when defined(merendaTests):
  proc rebuildFontPickerItemsForTests*(controller: FontPickerController) =
    controller.rebuildFontPickerItems()

  proc reloadFontPickerIfVisibleForTests*(controller: FontPickerController) =
    controller.reloadFontPickerIfVisible()

proc loadFontCatalog(loader: FontCatalogLoader) {.slot.} =
  if loader.finished:
    return
  try:
    if not loader.started:
      loader.entries = systemFontCatalog()
      loader.started = true

    var batch = newSeqOfCap[FontCatalogEntry](FontCatalogBatchSize)
    let batchEnd = min(loader.nextEntryIndex + FontCatalogBatchSize, loader.entries.len)
    while loader.nextEntryIndex < batchEnd:
      var loadedEntry = move loader.entries[loader.nextEntryIndex]
      inc loader.nextEntryIndex
      if loadedEntry.family == "Last Resort":
        continue
      for face in loadedEntry.faces.mitems:
        face.loadFontCatalogFaceMetadata()
        inc loader.loadedFaceCount
      if loadedEntry.faces.len > 0:
        batch.add move loadedEntry
        inc loader.loadedEntryCount

    if batch.len > 0 or loader.nextEntryIndex < loader.entries.len:
      emit loader.fontCatalogBatchLoaded(
        move batch, loader.loadedEntryCount, loader.loadedFaceCount
      )
    else:
      loader.finished = true
      loader.entries.setLen(0)
      emit loader.fontCatalogLoadingFinished(
        loader.loadedEntryCount, loader.loadedFaceCount
      )
  except CatchableError as error:
    loader.finished = true
    emit loader.fontCatalogLoadingFailed(error.msg)

proc didLoadFontCatalogBatch(
    controller: FontPickerController,
    entries: seq[FontCatalogEntry],
    loadedEntryCount: int,
    loadedFaceCount: int,
) {.slot.} =
  for entry in entries:
    controller.catalogEntries.add entry
    if controller.onlyDisplayableFonts:
      controller.catalogEntries[^1].checkFontCatalogEntryDisplayability()
    controller.addFontCatalogEntry(controller.catalogEntries[^1])
  if entries.len > 0:
    controller.restoreFontPickerSelection()
    controller.needsFontPickerReload = true
    inc controller.pendingFontPickerBatchCount
    if controller.pendingFontPickerBatchCount >= FontCatalogBatchesPerReload:
      controller.reloadFontPickerIfVisible()
    controller.reportFontLoadingProgress(loadedEntryCount, loadedFaceCount)
  emit controller.fontCatalogLoadRequested()

proc didFinishLoadingFontCatalog(
    controller: FontPickerController, loadedEntryCount: int, loadedFaceCount: int
) {.slot.} =
  if controller.needsFontPickerReload:
    controller.reloadFontPickerIfVisible()
  controller.reportFontLoadingProgress(
    loadedEntryCount, loadedFaceCount, finished = true
  )

proc didFailLoadingFontCatalog(
    controller: FontPickerController, message: string
) {.slot.} =
  if not controller.progressHandler.isNil:
    controller.progressHandler("Font loading failed: " & message)

protocol FontPickerTabDelegate of TabViewDelegate:
  method didSelectTabViewItem(
      controller: FontPickerController, tabView: TabView, item: TabViewItem
  ) =
    discard tabView
    if not item.isNil and item.identifier() == SettingsTypographyTabIdentifier and
        controller.needsFontPickerReload:
      controller.reloadFontPickerIfVisible()

protocol FontPickerDataSource of CascadingDataSource:
  method cascadingNumberOfChildren(
      controller: FontPickerController, view: CascadingView, parentIdentifier: string
  ): int =
    discard view
    controller.childIdentifiers.getOrDefault(parentIdentifier).len

  method cascadingChildIdentifier(
      controller: FontPickerController,
      view: CascadingView,
      parentIdentifier: string,
      index: int,
  ): string =
    discard view
    let children = controller.childIdentifiers.getOrDefault(parentIdentifier)
    if index in 0 ..< children.len:
      children[index]
    else:
      ""

  method cascadingItem(
      controller: FontPickerController, view: CascadingView, identifier: string
  ): CascadingItem =
    discard view
    if identifier in controller.faces and not controller.faces[identifier].metadataLoaded:
      var face = controller.faces[identifier]
      let groupedLanguage = face.language
      face.loadFontCatalogFaceMetadata()
      face.language = groupedLanguage
      controller.faces[identifier] = face
      controller.items[identifier].title = face.fontPickerFaceTitle()
    controller.items.getOrDefault(identifier)

  method indexOfCascadingChildIdentifier(
      controller: FontPickerController,
      view: CascadingView,
      parentIdentifier: string,
      identifier: string,
  ): int =
    discard view
    if parentIdentifier in controller.childIndexes:
      controller.childIndexes[parentIdentifier].getOrDefault(identifier, -1)
    else:
      -1

protocol FontPickerDelegate of CascadingDelegate:
  method didSelectCascadingItem(
      controller: FontPickerController,
      view: CascadingView,
      column: int,
      row: int,
      identifier: string,
  ) =
    discard column
    discard row
    let item = view.cascadingItemWithIdentifier(identifier)
    if not item.leaf or controller.selectionHandler.isNil:
      return
    var selectedFont: SelectedFont
    if identifier in controller.faces:
      let face = controller.faces[identifier]
      selectedFont.name = face.fontName
      selectedFont.faces.regular = face.typeface
      if face.regular:
        let familyIdentifier = controller.items[identifier].parentIdentifier
        for childIdentifier in controller.childIdentifiers.getOrDefault(
          familyIdentifier
        ):
          if childIdentifier notin controller.faces:
            continue
          let familyFace = controller.faces[childIdentifier]
          if familyFace.bold and (familyFace.italic or familyFace.oblique):
            selectedFont.faces.boldItalic = familyFace.typeface
          elif familyFace.bold:
            selectedFont.faces.bold = familyFace.typeface
          elif familyFace.italic or familyFace.oblique:
            selectedFont.faces.italic = familyFace.typeface
    controller.desiredSelectedFont = selectedFont
    controller.selectionHandler(selectedFont)

proc newFontPickerController(): FontPickerController =
  result = FontPickerController(
    items: initTable[string, CascadingItem](),
    faces: initTable[string, FontCatalogFace](),
    childIdentifiers: initTable[string, seq[string]](),
    childIndexes: initTable[string, Table[string, int]](),
  )
  result.addDefaultFontPickerItem()
  initResponder(result)
  discard result.withProtocol(FontPickerDataSource)
  discard result.withProtocol(FontPickerDelegate)
  discard result.withProtocol(FontPickerTabDelegate)

const TextStyleRoles = [
  srBox, srButton, srCheckBox, srRadioButton, srTextField, srTextView, srMonoTextView,
  srComboBox, srDatePicker, srComboBoxItem, srTab, srTableHeaderCell, srRowItem,
  srCascadingRowItem,
]

func title(theme: SettingsTheme): string =
  case theme
  of stDarkBSD: "DarkBSD"
  of stAqua: "Aqua"
  of stMacOS: "macOS"
  of stMacOSDark: "macOS Dark"
  of stMacOSAdaptive: "macOS Adaptive"
  of stNebula: "Nebula"
  of stPeachy: "Peachy"
  of stSynthwave83: "Synthwave '83"
  of stPunch: "Punch"

func themeIdentifier(theme: SettingsTheme): string =
  case theme
  of stDarkBSD: "darkbsd"
  of stAqua: "aqua"
  of stMacOS: "macos"
  of stMacOSDark: "macos-dark"
  of stMacOSAdaptive: "macos-adaptive"
  of stNebula: "nebula"
  of stPeachy: "peachy"
  of stSynthwave83: "synthwave83"
  of stPunch: "punch"

func settingsTheme(identifier: string): SettingsTheme =
  case identifier.strip().toLowerAscii()
  of "aqua":
    stAqua
  of "macos", "mac-os", "mac":
    stMacOS
  of "macos-dark", "macosdark", "mac-os-dark", "dark-macos":
    stMacOSDark
  of "macos-adaptive", "macosadaptive", "mac-os-adaptive", "adaptive", "adaptive-macos":
    stMacOSAdaptive
  of "nebula":
    stNebula
  of "peachy":
    stPeachy
  of "punch":
    stPunch
  of "synthwave83", "synthwave-83", "synthwave":
    stSynthwave83
  else:
    stDarkBSD

func hasSettingsBaseline(settings: MerendaSettings): bool =
  settings.theme.len > 0 or settings.appearance.theme.isInitialized

proc fontTitle(name: string): string =
  if name.len == 0:
    "Default"
  else:
    name.extractFilename()

func fontSizeTitle(size: float32): string =
  $size.int & " pt"

func uiScaleTitle(scale: float32): string =
  formatFloat(scale, ffDecimal, 1) & "x"

func title(role: FontRole): string =
  case role
  of frUI: "Interface"
  of frMonospace: "Monospace"

func selectedFont(appearance: Appearance, role: FontRole): SelectedFont =
  result.faces = appearance.fontFaces(role)
  let name = appearance.fontName(role)
  if result.faces.regular.file.path.len > 0 or name != platformDefaultFontName(role):
    result.name = name

proc appearance(theme: SettingsTheme): Appearance =
  case theme
  of stDarkBSD:
    initAppearance(initDarkBSDTheme())
  of stAqua:
    initAppearance(initAquaTheme())
  of stMacOS:
    initAppearance(initMacOSTheme())
  of stMacOSDark:
    initAppearance(initMacOSDarkTheme())
  of stMacOSAdaptive:
    initAppearance(initMacOSAdaptiveTheme())
  of stNebula:
    initAppearance(initNebulaTheme())
  of stPeachy:
    initAppearance(initPeachyTheme())
  of stSynthwave83:
    initAppearance(initSynthwave83Theme())
  of stPunch:
    initAppearance(initPunchTheme())

proc appearanceFor(
    baseAppearance: Appearance,
    fonts: array[FontRole, SelectedFont],
    fontSize: float32,
    previewRole = frUI,
): Appearance =
  result =
    if baseAppearance.theme.isInitialized:
      baseAppearance
    else:
      stDarkBSD.appearance()

  var
    builder = initThemeBuilder(result.theme)
    selectedFonts: array[FontRole, SelectedFont]
  for role in FontRole:
    var selectedFont = fonts[role]
    if selectedFont.name.len == 0:
      selectedFont.name = platformDefaultFontName(role)
    selectedFonts[role] = selectedFont
    builder.setFontName(role, selectedFont.name)
    builder.setFontFaces(role, selectedFont.faces)
  for role in TextStyleRoles:
    builder[role, StyleFontSize] = fontSize
  let preview = initStyleSelector(srTextField, id = SettingsFontPreviewIdentifier)
  builder[preview, StyleFontName] = styleKeyword(selectedFonts[previewRole].name)
  builder[preview, StyleFontFace] =
    styleFontFace(selectedFonts[previewRole].faces.regular)
  builder[preview, StyleItalicFontFace] =
    styleFontFace(selectedFonts[previewRole].faces.italic)
  builder[preview, StyleBoldFontFace] =
    styleFontFace(selectedFonts[previewRole].faces.bold)
  builder[preview, StyleBoldItalicFontFace] =
    styleFontFace(selectedFonts[previewRole].faces.boldItalic)
  builder[preview, StyleFontSize] = fontSize
  result.theme = builder.finish()

proc newSettingsPage(): tuple[view: View, stack: StackView] =
  ## The page view is its stack so hosts can measure the page's arranged content.
  result.stack = newStackView(laVertical)
  result.stack.spacing = 12.0
  result.stack.alignment = svaFill
  result.stack.edgeInsets = insets(18.0, 20.0)
  result.view = result.stack

proc updateTextRenderingDisplay(settings: MerendaSettingsController)

proc invertScrolling*(settings: MerendaSettingsController): bool =
  ## Return whether wheel scrolling is inverted in the settings panel.
  not settings.isNil and not settings.invertScrollingButton.isNil and
    settings.invertScrollingButton.state == bsOn

proc `invertScrolling=`*(settings: MerendaSettingsController, inverted: bool) =
  ## Synchronize the wheel-scrolling preference without invoking its action.
  if not settings.isNil and not settings.invertScrollingButton.isNil:
    settings.invertScrollingButton.state = if inverted: bsOn else: bsOff

proc autoSaveDefaults*(settings: MerendaSettingsController): bool =
  ## Return whether committed changes are saved automatically.
  not settings.isNil and settings.autoSaveDefaults

proc `autoSaveDefaults=`*(settings: MerendaSettingsController, enabled: bool) =
  ## Synchronize automatic saving without invoking its action.
  if settings.isNil:
    return
  settings.autoSaveDefaults = enabled
  if not settings.autoSaveDefaultsButton.isNil:
    settings.autoSaveDefaultsButton.state = if enabled: bsOn else: bsOff

proc uiScale*(settings: MerendaSettingsController): float32 =
  ## Return the UI scale selected in the settings panel.
  if settings.isNil or settings.uiScaleStepper.isNil:
    return SettingsDefaultUiScale
  settings.uiScaleStepper.value

proc `uiScale=`*(settings: MerendaSettingsController, scale: float32) =
  ## Synchronize the UI scale without invoking its action.
  if settings.isNil:
    return
  let boundedScale = min(max(scale, SettingsMinimumUiScale), SettingsMaximumUiScale)
  settings.previewUiScale = boundedScale
  settings.appliedUiScale = boundedScale
  if not settings.uiScaleStepper.isNil:
    settings.uiScaleStepper.value = boundedScale
  if not settings.uiScaleValue.isNil:
    settings.uiScaleValue.text = boundedScale.uiScaleTitle()
  settings.updateTextRenderingDisplay()

func detail(positioning: GlyphPositioning): string =
  case positioning
  of gpAutomatic:
    when AutomaticUsesSubpixelGlyphs:
      "Subpixel glyphs below 1.5x scale, standard positioning above."
    else:
      "Standard positioning at every scale."
  of gpStandard:
    "Smooth fractional placement; best on high-resolution displays."
  of gpSubpixelShift:
    "Aligns glyphs to pixels and shifts the remainder on the GPU."
  of gpSubpixelGlyphs:
    "Aligns glyphs to pixels; sharpest on low-resolution displays."

proc textRenderingStatus*(
    rendering: TextRenderingSettings, scale: float32, supported: bool
): string =
  ## Describe the glyph rendering in effect at `scale` for the settings panel.
  if not supported:
    return "Glyph positioning and LCD filtering apply only to OpenGL and Vulkan."
  "Using " & rendering.resolve(scale).summary() & " at " & uiScaleTitle(scale) &
    " scale (" & scale.resolutionTitle() & ")."

proc updateTextRenderingDisplay(settings: MerendaSettingsController) =
  ## Show the selected mode's effect and what it resolves to on this display,
  ## and enable the controls only while the renderer honors them.
  let supported = textRenderingSupported()
  if not settings.glyphPositioningPicker.isNil:
    settings.glyphPositioningPicker.enabled = supported
  if not settings.lcdFilteringButton.isNil:
    settings.lcdFilteringButton.enabled = supported
  if not settings.glyphPositioningDetail.isNil:
    settings.glyphPositioningDetail.text =
      settings.appliedTextRendering.positioning.detail()
  if settings.textRenderingDisplay.isNil:
    return
  settings.textRenderingDisplay.text = settings.appliedTextRendering.textRenderingStatus(
    settings.appliedUiScale, supported
  )

proc textRendering*(settings: MerendaSettingsController): TextRenderingSettings =
  ## Return the glyph rendering options selected in the settings panel.
  if settings.isNil:
    return defaultTextRenderingSettings()
  settings.appliedTextRendering

proc `textRendering=`*(
    settings: MerendaSettingsController, rendering: TextRenderingSettings
) =
  ## Synchronize the glyph rendering options without invoking their action.
  if settings.isNil:
    return
  settings.appliedTextRendering = rendering
  if not settings.glyphPositioningPicker.isNil:
    settings.glyphPositioningPicker.selectedIndex = rendering.positioning.ord
  if not settings.hintingPicker.isNil:
    settings.hintingPicker.selectedIndex = rendering.hinting.ord
  if not settings.lcdFilteringButton.isNil:
    settings.lcdFilteringButton.state = if rendering.lcdFiltering: bsOn else: bsOff
  settings.updateTextRenderingDisplay()

proc updateStatus(settings: MerendaSettingsController) =
  var statusText =
    "Previewing " & settings.activeFontRole.title() & ": " &
    settings.previewFonts[settings.activeFontRole].name.fontTitle() & " · " &
    settings.previewFontSize.fontSizeTitle() & " — UI: " &
    settings.appliedFonts[frUI].name.fontTitle() & " · mono: " &
    settings.appliedFonts[frMonospace].name.fontTitle()
  if settings.settingsMessage.len > 0:
    statusText.add " · " & settings.settingsMessage
  if settings.fontLoadingStatus.len > 0:
    statusText.add " · " & settings.fontLoadingStatus
  settings.status.text = statusText

proc committedThemeIdentifier(settings: MerendaSettingsController): string =
  ## Return the selected theme identifier, or "" when following the inherited theme.
  if not settings.followsInheritedTheme:
    result = settings.activeTheme.themeIdentifier()

proc themePickerIndex(settings: MerendaSettingsController): int =
  let offset = if settings.inheritedAppearanceProvider.isNil: 0 else: 1
  if settings.followsInheritedTheme:
    0
  else:
    settings.activeTheme.ord + offset

proc selectTheme(settings: MerendaSettingsController, identifier: string) =
  ## Select a theme and reload its base appearance without applying it.
  settings.followsInheritedTheme =
    not settings.inheritedAppearanceProvider.isNil and identifier.strip().len == 0
  settings.activeTheme = settingsTheme(identifier)
  settings.baseAppearance =
    if settings.followsInheritedTheme:
      settings.inheritedAppearanceProvider()
    else:
      settings.activeTheme.appearance()

proc committedSettings(settings: MerendaSettingsController): MerendaSettings =
  ## Return the values that have been applied to the running application.
  result.theme = settings.committedThemeIdentifier()
  result.appearance = settings.baseAppearance.appearanceFor(
    settings.appliedFonts, settings.appliedFontSize
  )
  result.invertScrolling = settings.invertScrolling()
  result.uiScale = settings.appliedUiScale
  result.textRendering = settings.appliedTextRendering
  result.autoSaveDefaults = settings.autoSaveDefaults

proc currentSettings*(settings: MerendaSettingsController): MerendaSettings =
  ## Return the committed values currently represented by the panel.
  if not settings.isNil:
    result = settings.committedSettings()

proc saveAsDefault*(settings: MerendaSettingsController): bool {.discardable.} =
  ## Persist the panel's committed values through its optional application handler.
  if settings.isNil or settings.saveDefaultsHandler.isNil:
    return
  let values = settings.committedSettings()
  try:
    result = settings.saveDefaultsHandler(values)
  except CatchableError:
    result = false
  if result:
    settings.defaultSettings = values
    settings.settingsMessage = "Saved as default."
  else:
    settings.settingsMessage = "Could not save settings as default."
  settings.updateStatus()

proc noteSessionChange(settings: MerendaSettingsController) =
  if settings.saveDefaultsHandler.isNil:
    return
  if settings.autoSaveDefaults:
    discard settings.saveAsDefault()
  else:
    settings.settingsMessage = "Session changes are not saved."
    settings.updateStatus()

proc updateFontRoleButtons(settings: MerendaSettingsController) =
  for role in FontRole:
    let button = settings.fontRoleButtons[role]
    if button.isNil:
      continue
    button.title = settings.previewFonts[role].name.fontTitle()
    button.state = if role == settings.activeFontRole: bsOn else: bsOff

proc updatePreview(settings: MerendaSettingsController) =
  if not settings.fontSizeValue.isNil:
    settings.fontSizeValue.text = settings.previewFontSize.fontSizeTitle()
  if not settings.uiScaleValue.isNil:
    settings.uiScaleValue.text = settings.previewUiScale.uiScaleTitle()
  settings.updateTextRenderingDisplay()
  settings.updateFontRoleButtons()
  settings.preview.appearance = settings.baseAppearance.appearanceFor(
    settings.previewFonts, settings.previewFontSize, settings.activeFontRole
  )
  settings.updateStatus()

proc applyAppearance(settings: MerendaSettingsController) =
  if not settings.applyAppearanceHandler.isNil:
    settings.applyAppearanceHandler(
      settings.baseAppearance.appearanceFor(
        settings.appliedFonts, settings.appliedFontSize
      )
    )
  settings.updatePreview()

proc refreshThemeDidClick(settings: MerendaSettingsController, sender: DynamicAgent) =
  discard sender
  if settings.followsInheritedTheme:
    settings.baseAppearance = settings.inheritedAppearanceProvider()
    settings.applyAppearance()
    settings.settingsMessage = "Theme refreshed."
    settings.updateStatus()
    return
  try:
    let loaded = reloadThemeCss(settings.activeTheme.themeIdentifier())
    if loaded.diagnostics.len > 0:
      let diagnostic = loaded.diagnostics[0]
      settings.settingsMessage =
        "Theme CSS: line " & $diagnostic.line & ": " & diagnostic.message
    else:
      settings.baseAppearance = initAppearance(loaded.theme)
      settings.applyAppearance()
      settings.settingsMessage = "Theme refreshed."
  except CatchableError as error:
    settings.settingsMessage = "Could not refresh theme: " & error.msg
  settings.updateStatus()

proc themeDidChange(settings: MerendaSettingsController, sender: DynamicAgent) =
  if sender of ComboBox:
    let
      offset = if settings.inheritedAppearanceProvider.isNil: 0 else: 1
      index = ComboBox(sender).selectedIndex() - offset
    if index in -offset .. ord(high(SettingsTheme)):
      settings.selectTheme(
        if index < 0:
          ""
        else:
          SettingsTheme(index).themeIdentifier()
      )
      settings.applyAppearance()
      if not settings.themeHandler.isNil:
        settings.themeHandler(settings.committedThemeIdentifier())
      settings.noteSessionChange()

proc fontSizeDidChange(settings: MerendaSettingsController, sender: DynamicAgent) =
  if sender of Stepper:
    settings.previewFontSize = Stepper(sender).value
    settings.updatePreview()

proc uiScaleDidChange(settings: MerendaSettingsController, sender: DynamicAgent) =
  if sender of Stepper:
    settings.previewUiScale = Stepper(sender).value
    settings.appliedUiScale = settings.previewUiScale
    settings.updatePreview()
    if not settings.uiScaleHandler.isNil:
      settings.uiScaleHandler(settings.previewUiScale)
    settings.noteSessionChange()

proc commitTextRendering(
    settings: MerendaSettingsController, rendering: TextRenderingSettings
) =
  settings.appliedTextRendering = rendering
  settings.updateTextRenderingDisplay()
  if not settings.textRenderingHandler.isNil:
    settings.textRenderingHandler(rendering)
  settings.noteSessionChange()

proc glyphPositioningDidChange(
    settings: MerendaSettingsController, sender: DynamicAgent
) =
  if sender of ComboBox:
    let index = ComboBox(sender).selectedIndex()
    if index in GlyphPositioning.low.ord .. GlyphPositioning.high.ord:
      var rendering = settings.appliedTextRendering
      rendering.positioning = GlyphPositioning(index)
      settings.commitTextRendering(rendering)

proc textHintingDidChange(settings: MerendaSettingsController, sender: DynamicAgent) =
  if sender of ComboBox:
    let index = ComboBox(sender).selectedIndex()
    if index in TextHinting.low.ord .. TextHinting.high.ord:
      var rendering = settings.appliedTextRendering
      rendering.hinting = TextHinting(index)
      settings.commitTextRendering(rendering)

proc lcdFilteringDidChange(settings: MerendaSettingsController, sender: DynamicAgent) =
  if sender of Button:
    var rendering = settings.appliedTextRendering
    rendering.lcdFiltering = Button(sender).state == bsOn
    settings.commitTextRendering(rendering)

proc selectFontRole(settings: MerendaSettingsController, role: FontRole) =
  settings.activeFontRole = role
  let onlyMonospaceFonts = role == frMonospace
  if not settings.onlyMonospaceFontsCheckbox.isNil:
    let title =
      if onlyMonospaceFonts: "Only monospace fonts" else: "Show monospace fonts"
    settings.onlyMonospaceFontsCheckbox.title = title
    settings.onlyMonospaceFontsCheckbox.accessibilityLabel = title
    settings.onlyMonospaceFontsCheckbox.state = if onlyMonospaceFonts: bsOn else: bsOff
  settings.fontPickerController.setFontFilter(
    if onlyMonospaceFonts: fpfMonospace else: fpfProportional
  )
  settings.fontPickerController.selectFont(settings.previewFonts[role])
  settings.updatePreview()

proc fontRoleDidClick(
    settings: MerendaSettingsController, role: FontRole, sender: DynamicAgent
) =
  if sender of Button:
    settings.selectFontRole(role)

proc onlyMonospaceFontsDidChange(
    settings: MerendaSettingsController, sender: DynamicAgent
) =
  if sender of Button:
    let enabled = Button(sender).state == bsOn
    settings.fontPickerController.setFontFilter(
      if settings.activeFontRole == frMonospace:
        (if enabled: fpfMonospace else: fpfAll)
      else:
        (if enabled: fpfAll else: fpfProportional)
    )

proc onlyDisplayableFontsDidChange(
    settings: MerendaSettingsController, sender: DynamicAgent
) =
  if sender of Button:
    settings.fontPickerController.setOnlyDisplayableFonts(Button(sender).state == bsOn)

proc applyFontDidClick(settings: MerendaSettingsController, sender: DynamicAgent) =
  if sender of Button:
    settings.appliedFonts = settings.previewFonts
    settings.appliedFontSize = settings.previewFontSize
    settings.applyAppearance()
    settings.noteSessionChange()

proc autoSaveDefaultsDidChange(
    settings: MerendaSettingsController, sender: DynamicAgent
) =
  if sender of Button:
    settings.autoSaveDefaults = Button(sender).state == bsOn
    if not settings.autoSaveDefaultsHandler.isNil:
      settings.autoSaveDefaultsHandler(settings.autoSaveDefaults)
    if settings.saveDefaultsHandler.isNil:
      settings.updateStatus()
    else:
      discard settings.saveAsDefault()

proc resetToDefaults*(settings: MerendaSettingsController) =
  ## Restore the last values accepted by the persistence handler.
  if settings.isNil:
    return
  let defaults = settings.defaultSettings
  settings.selectTheme(defaults.theme)
  if defaults.appearance.theme.isInitialized:
    settings.baseAppearance = defaults.appearance
  for role in FontRole:
    settings.appliedFonts[role] = defaults.appearance.selectedFont(role)
    settings.previewFonts[role] = settings.appliedFonts[role]
  settings.appliedFontSize = defaults.appearance.resolveLength(
    controlStyle(srTextView), StyleFontSize, SettingsDefaultFontSize
  )
  settings.previewFontSize = settings.appliedFontSize
  if not settings.fontSizeStepper.isNil:
    settings.fontSizeStepper.value = settings.previewFontSize
  settings.invertScrolling = defaults.invertScrolling
  settings.uiScale =
    if defaults.uiScale > 0.0'f32: defaults.uiScale else: SettingsDefaultUiScale
  settings.textRendering = defaults.textRendering
  settings.autoSaveDefaults = defaults.autoSaveDefaults
  if not settings.themePicker.isNil:
    settings.themePicker.selectedIndex = settings.themePickerIndex()
  if not settings.invertScrollingButton.isNil:
    settings.invertScrollingButton.state = if settings.invertScrolling: bsOn else: bsOff
  if not settings.autoSaveDefaultsButton.isNil:
    settings.autoSaveDefaultsButton.state =
      if settings.autoSaveDefaults: bsOn else: bsOff
  settings.fontPickerController.selectFont(
    settings.previewFonts[settings.activeFontRole]
  )
  settings.applyAppearance()
  if not settings.themeHandler.isNil:
    settings.themeHandler(settings.committedThemeIdentifier())
  if not settings.invertScrollingHandler.isNil:
    settings.invertScrollingHandler(settings.invertScrolling)
  if not settings.uiScaleHandler.isNil:
    settings.uiScaleHandler(settings.appliedUiScale)
  if not settings.textRenderingHandler.isNil:
    settings.textRenderingHandler(settings.textRendering)
  if not settings.autoSaveDefaultsHandler.isNil:
    settings.autoSaveDefaultsHandler(settings.autoSaveDefaults)
  settings.settingsMessage = "Restored saved defaults."
  settings.updateStatus()

proc resetDidClick(settings: MerendaSettingsController, sender: DynamicAgent) =
  discard sender
  settings.resetToDefaults()

proc saveDefaultsDidClick(settings: MerendaSettingsController, sender: DynamicAgent) =
  discard sender
  discard settings.saveAsDefault()

proc resetSelections*(settings: MerendaSettingsController) =
  ## Restores the controls to the currently applied appearance when the panel opens.
  settings.previewFonts = settings.appliedFonts
  settings.previewFontSize = settings.appliedFontSize
  settings.previewUiScale = settings.appliedUiScale
  if not settings.fontSizeStepper.isNil:
    settings.fontSizeStepper.value = settings.previewFontSize
  if not settings.uiScaleStepper.isNil:
    settings.uiScaleStepper.value = settings.previewUiScale
  settings.fontPickerController.selectFont(
    settings.previewFonts[settings.activeFontRole]
  )
  settings.updatePreview()

proc stopFontLoading(settings: MerendaSettingsController) =
  if settings.fontLoadingStopped or settings.fontLoadingPool.isNil:
    return
  settings.fontLoadingStopped = true
  settings.fontLoadingPool.stop()
  settings.fontLoadingPool.join()

proc close*(settings: MerendaSettingsController) =
  ## Stop the background font catalog worker owned by the settings pages.
  if not settings.isNil:
    settings.stopFontLoading()

protocol MerendaSettingsWindowDelegate of WindowDelegateProtocol:
  method windowDidClose(settings: MerendaSettingsWindow, window: Window) =
    discard window
    settings.stopFontLoading()

proc startFontLoading(settings: MerendaSettingsController)

proc initMerendaSettingsController(
    settings: MerendaSettingsController,
    tabs: set[MerendaSettingsTab],
    includesUiScale: bool,
    includesTextRendering: bool,
    showsStatusInPages: bool,
    appearanceSummary: string,
    appearanceHandler: AppearanceHandler,
    initialAppearance: Appearance,
    inheritedAppearanceProvider: SettingsAppearanceProvider,
    supplementalFonts: openArray[FontCatalogEntry],
    invertScrolling: bool,
    invertScrollingHandler: InvertScrollingHandler,
    initialUiScale: float32,
    uiScaleHandler: UiScaleHandler,
    initialTextRendering: TextRenderingSettings,
    textRenderingHandler: TextRenderingHandler,
    initialTheme: string,
    saveDefaultsHandler: SettingsSaveHandler,
    autoSaveDefaults: bool,
    autoSaveDefaultsHandler: SettingsAutoSaveHandler,
    themeHandler: SettingsThemeHandler,
    initialDefaults: MerendaSettings,
) =
  settings.fontPickerController = newFontPickerController()
  settings.applyAppearanceHandler = appearanceHandler
  settings.inheritedAppearanceProvider = inheritedAppearanceProvider
  settings.invertScrollingHandler = invertScrollingHandler
  settings.uiScaleHandler = uiScaleHandler
  settings.textRenderingHandler = textRenderingHandler
  settings.appliedTextRendering = initialTextRendering
  settings.themeHandler = themeHandler
  settings.saveDefaultsHandler = saveDefaultsHandler
  settings.autoSaveDefaultsHandler = autoSaveDefaultsHandler
  settings.autoSaveDefaults = autoSaveDefaults
  settings.selectTheme(initialTheme)
  settings.activeFontRole = frUI
  settings.previewFontSize = SettingsDefaultFontSize
  settings.appliedFontSize = SettingsDefaultFontSize
  settings.previewUiScale = initialUiScale
  settings.appliedUiScale = initialUiScale
  if mstTypography in tabs:
    settings.fontLoadingStatus = "Loading system fonts…"
  if initialAppearance.theme.isInitialized:
    settings.baseAppearance = initialAppearance
    for role in FontRole:
      settings.appliedFonts[role] = initialAppearance.selectedFont(role)
      settings.previewFonts[role] = settings.appliedFonts[role]
    settings.appliedFontSize = initialAppearance.resolveLength(
      controlStyle(srTextView), StyleFontSize, SettingsDefaultFontSize
    )
    settings.previewFontSize = settings.appliedFontSize
  initResponder(settings)
  let result = settings
  var themeTitles: seq[string]
  if not inheritedAppearanceProvider.isNil:
    themeTitles.add SettingsInheritedThemeTitle
  for theme in SettingsTheme:
    themeTitles.add theme.title()

  let
    appearancePage = newSettingsPage()
    typographyPage = newSettingsPage()
    behaviorPage = newSettingsPage()
    appearanceForm = newFormView()
    typographyForm = newFormView()
    behaviorForm = newFormView()
    themeLabel = newFormLabel("Theme")
    interfaceFontLabel = newFormLabel("Interface Font")
    monospaceFontLabel = newFormLabel("Monospace Font")
    fontLabel = newFormLabel("Browse Fonts")
    fontFilterLabel = newFormLabel("Filter")
    fontSizeLabel = newFormLabel("Size")
    themePicker = newComboBox(themeTitles)
    interfaceFontButton = newRadioButton("Default")
    monospaceFontButton = newRadioButton("Default")
    fontPicker = newCascadingView()
    onlyMonospaceFontsCheckbox = newCheckBox("Show monospace fonts")
    onlyDisplayableFontsCheckbox = newCheckBox("Only displayable fonts")
    fontFilterControl = newStackView(laVertical)
    fontSizeControl = newStackView(laHorizontal)
    fontSizeValue = newLabel(SettingsDefaultFontSize.fontSizeTitle())
    fontSizeStepper = newStepper(
      SettingsMinimumFontSize,
      SettingsMaximumFontSize,
      result.previewFontSize,
      increment = 1.0,
    )
    applyFontButton = newButton("Apply font")
    refreshThemeButton = newButton("Refresh theme")
    uiScaleLabel = newFormLabel("Scale UI")
    uiScaleControl = newStackView(laHorizontal)
    uiScaleValue = newLabel(result.previewUiScale.uiScaleTitle())
    uiScaleStepper = newStepper(
      SettingsMinimumUiScale,
      SettingsMaximumUiScale,
      result.previewUiScale,
      increment = 0.1,
    )
    invertScrollingButton = newCheckBox("Invert scrolling direction")
    textRenderingLabel = newFormLabel("Glyph Positioning")
    textRenderingOptions = newStackView(laVertical)
    glyphPositioningTitles = block:
      var titles: seq[string]
      for positioning in GlyphPositioning:
        titles.add positioning.title()
      titles
    glyphPositioningPicker = newComboBox(glyphPositioningTitles)
    glyphPositioningDetail = newStatusLabel()
    lcdFilteringButton = newCheckBox("Soften edges with LCD filter")
    textRenderingDisplay = newStatusLabel()
    autoSaveDefaultsButton = newCheckBox("Remember changes for future launches")
    themeChanged = actionSelector(sig"themeChanged")
    interfaceFontSelected = actionSelector(sig"interfaceFontSelected")
    monospaceFontSelected = actionSelector(sig"monospaceFontSelected")
    onlyMonospaceFontsChanged = actionSelector(sig"onlyMonospaceFontsChanged")
    onlyDisplayableFontsChanged = actionSelector(sig"onlyDisplayableFontsChanged")
    fontSizeChanged = actionSelector(sig"fontSizeChanged")
    applyFont = actionSelector(sig"applyFont")
    refreshTheme = actionSelector(sig"refreshTheme")
    uiScaleChanged = actionSelector(sig"uiScaleChanged")
    invertScrollingChanged = actionSelector(sig"invertScrollingChanged")
    glyphPositioningChanged = actionSelector(sig"glyphPositioningChanged")
    lcdFilteringChanged = actionSelector(sig"lcdFilteringChanged")
    autoSaveDefaultsChanged = actionSelector(sig"autoSaveDefaultsChanged")

  result.preview = newLabel(FontCatalogPreviewText)
  result.status = newStatusLabel()
  result.fontSizeValue = fontSizeValue
  result.fontSizeStepper = fontSizeStepper
  result.uiScaleValue = uiScaleValue
  result.uiScaleStepper = uiScaleStepper
  result.previewUiScale = uiScaleStepper.value
  result.appliedUiScale = uiScaleStepper.value
  result.fontRoleButtons[frUI] = interfaceFontButton
  result.fontRoleButtons[frMonospace] = monospaceFontButton
  result.onlyMonospaceFontsCheckbox = onlyMonospaceFontsCheckbox
  result.onlyDisplayableFontsCheckbox = onlyDisplayableFontsCheckbox
  result.invertScrollingButton = invertScrollingButton
  if includesTextRendering:
    result.glyphPositioningPicker = glyphPositioningPicker
    result.lcdFilteringButton = lcdFilteringButton
    result.glyphPositioningDetail = glyphPositioningDetail
    result.textRenderingDisplay = textRenderingDisplay
  result.themePicker = themePicker
  result.autoSaveDefaultsButton = autoSaveDefaultsButton
  result.xFirstResponder = themePicker

  for form in [appearanceForm, typographyForm, behaviorForm]:
    form.edgeInsets = insets(0.0)
    form.spacing[dcol] = 12.0
    form.spacing[drow] = 10.0
    form.minFieldWidth = 260.0

  themePicker.selectedIndex = result.themePickerIndex()
  themePicker.identifier = SettingsThemePickerIdentifier
  themePicker.target = newActionTarget(
    themeChanged,
    proc(sender: DynamicAgent) =
      settings.themeDidChange(sender),
  )
  themePicker.action = themeChanged
  interfaceFontButton.identifier = SettingsUIFontButtonIdentifier
  interfaceFontButton.accessibilityLabel = "Interface font"
  interfaceFontButton.target = newActionTarget(
    interfaceFontSelected,
    proc(sender: DynamicAgent) =
      settings.fontRoleDidClick(frUI, sender),
  )
  interfaceFontButton.action = interfaceFontSelected
  monospaceFontButton.identifier = SettingsMonospaceFontButtonIdentifier
  monospaceFontButton.accessibilityLabel = "Monospace font"
  monospaceFontButton.target = newActionTarget(
    monospaceFontSelected,
    proc(sender: DynamicAgent) =
      settings.fontRoleDidClick(frMonospace, sender),
  )
  monospaceFontButton.action = monospaceFontSelected
  fontPicker.columnWidth = 180.0
  fontPicker.minColumnWidth = 140.0
  fontPicker.fitsColumnsToWidth = true
  fontPicker.accessibilityLabel = "Font"
  fontPicker.identifier = SettingsFontPickerIdentifier
  result.fontPickerController.fontPicker = fontPicker
  result.fontPickerController.selectionHandler = proc(font: SelectedFont) =
    settings.previewFonts[settings.activeFontRole] = font
    settings.updatePreview()
  result.fontPickerController.progressHandler = proc(message: string) =
    settings.fontLoadingStatus = message
    settings.updateStatus()
  fontPicker.dataSource = result.fontPickerController
  fontPicker.delegate = result.fontPickerController
  for entry in supplementalFonts:
    result.fontPickerController.catalogEntries.add entry
    result.fontPickerController.addFontCatalogEntry(entry)
  fontPicker.selectedPath = defaultFontPickerPath()
  onlyMonospaceFontsCheckbox.identifier = SettingsOnlyMonospaceFontsIdentifier
  onlyMonospaceFontsCheckbox.accessibilityLabel = "Show monospace fonts"
  onlyMonospaceFontsCheckbox.target = newActionTarget(
    onlyMonospaceFontsChanged,
    proc(sender: DynamicAgent) =
      settings.onlyMonospaceFontsDidChange(sender),
  )
  onlyMonospaceFontsCheckbox.action = onlyMonospaceFontsChanged
  onlyDisplayableFontsCheckbox.identifier = SettingsOnlyDisplayableFontsIdentifier
  onlyDisplayableFontsCheckbox.accessibilityLabel = "Only displayable fonts"
  onlyDisplayableFontsCheckbox.target = newActionTarget(
    onlyDisplayableFontsChanged,
    proc(sender: DynamicAgent) =
      settings.onlyDisplayableFontsDidChange(sender),
  )
  onlyDisplayableFontsCheckbox.action = onlyDisplayableFontsChanged
  fontFilterControl.spacing = 6.0
  fontFilterControl.addArrangedSubview(
    onlyMonospaceFontsCheckbox, onlyDisplayableFontsCheckbox
  )
  fontSizeControl.spacing = 8.0
  fontSizeControl.alignment = svaCenter
  fontSizeValue.setHuggingPriority(LayoutPriorityHigh, laHorizontal)
  fontSizeStepper.accessibilityLabel = "Font size"
  fontSizeStepper.valueFormatter = proc(value: float32): string =
    value.fontSizeTitle()
  fontSizeStepper.target = newActionTarget(
    fontSizeChanged,
    proc(sender: DynamicAgent) =
      settings.fontSizeDidChange(sender),
  )
  fontSizeStepper.action = fontSizeChanged
  fontSizeControl.addArrangedSubview(fontSizeValue, fontSizeStepper)
  fontSizeStepper.identifier = "settings-font-size-stepper"
  fontSizeControl.addFlexibleSpacer()
  applyFontButton.target = newActionTarget(
    applyFont,
    proc(sender: DynamicAgent) =
      settings.applyFontDidClick(sender),
  )
  applyFontButton.action = applyFont
  refreshThemeButton.identifier = SettingsRefreshThemeIdentifier
  refreshThemeButton.target = newActionTarget(
    refreshTheme,
    proc(sender: DynamicAgent) =
      settings.refreshThemeDidClick(sender),
  )
  refreshThemeButton.action = refreshTheme

  uiScaleControl.spacing = 8.0
  uiScaleControl.alignment = svaCenter
  uiScaleValue.setHuggingPriority(LayoutPriorityHigh, laHorizontal)
  uiScaleStepper.accessibilityLabel = "Scale UI"
  uiScaleStepper.valueFormatter = proc(value: float32): string =
    value.uiScaleTitle()
  uiScaleStepper.target = newActionTarget(
    uiScaleChanged,
    proc(sender: DynamicAgent) =
      settings.uiScaleDidChange(sender),
  )
  uiScaleStepper.action = uiScaleChanged
  uiScaleStepper.identifier = SettingsUiScaleIdentifier
  uiScaleControl.addArrangedSubview(uiScaleValue, uiScaleStepper)
  uiScaleControl.addFlexibleSpacer()

  invertScrollingButton.identifier = SettingsInvertScrollingIdentifier
  invertScrollingButton.accessibilityLabel = "Invert scrolling direction"
  invertScrollingButton.state = if invertScrolling: bsOn else: bsOff
  invertScrollingButton.target = newActionTarget(
    invertScrollingChanged,
    proc(sender: DynamicAgent) =
      discard sender
      if not settings.invertScrollingHandler.isNil:
        settings.invertScrollingHandler(settings.invertScrolling())
      settings.noteSessionChange(),
  )
  invertScrollingButton.action = invertScrollingChanged

  glyphPositioningPicker.identifier = SettingsGlyphPositioningIdentifier
  glyphPositioningPicker.accessibilityLabel = "Glyph positioning"
  glyphPositioningPicker.selectedIndex = result.appliedTextRendering.positioning.ord
  glyphPositioningPicker.target = newActionTarget(
    glyphPositioningChanged,
    proc(sender: DynamicAgent) =
      settings.glyphPositioningDidChange(sender),
  )
  glyphPositioningPicker.action = glyphPositioningChanged
  lcdFilteringButton.identifier = SettingsLcdFilteringIdentifier
  lcdFilteringButton.accessibilityLabel = "Soften edges with LCD filter"
  lcdFilteringButton.state =
    if result.appliedTextRendering.lcdFiltering: bsOn else: bsOff
  lcdFilteringButton.target = newActionTarget(
    lcdFilteringChanged,
    proc(sender: DynamicAgent) =
      settings.lcdFilteringDidChange(sender),
  )
  lcdFilteringButton.action = lcdFilteringChanged
  textRenderingDisplay.identifier = SettingsTextRenderingDisplayIdentifier
  textRenderingOptions.spacing = 6.0
  textRenderingOptions.alignment = svaLeading
  textRenderingOptions.addArrangedSubview(
    glyphPositioningDetail, lcdFilteringButton, textRenderingDisplay
  )

  autoSaveDefaultsButton.identifier = SettingsAutoSaveDefaultsIdentifier
  autoSaveDefaultsButton.accessibilityLabel = "Remember changes for future launches"
  autoSaveDefaultsButton.state = if result.autoSaveDefaults: bsOn else: bsOff
  autoSaveDefaultsButton.target = newActionTarget(
    autoSaveDefaultsChanged,
    proc(sender: DynamicAgent) =
      settings.autoSaveDefaultsDidChange(sender),
  )
  autoSaveDefaultsButton.action = autoSaveDefaultsChanged
  autoSaveDefaultsButton.setHiddenFromLayout(saveDefaultsHandler.isNil)

  appearanceForm.addRow(themeLabel, themePicker)
  if includesUiScale:
    appearanceForm.addRow(uiScaleLabel, uiScaleControl)
  if includesTextRendering:
    if textHintingSupported():
      let
        hintingChanged = actionSelector(sig"textHintingChanged")
        hintingPicker = newComboBox(["Off", "Light", "Full"])
      result.hintingPicker = hintingPicker
      hintingPicker.identifier = SettingsTextHintingIdentifier
      hintingPicker.accessibilityLabel = "Font hinting"
      hintingPicker.selectedIndex = result.appliedTextRendering.hinting.ord
      hintingPicker.target = newActionTarget(
        hintingChanged,
        proc(sender: DynamicAgent) =
          settings.textHintingDidChange(sender),
      )
      hintingPicker.action = hintingChanged
      appearanceForm.addRow(newFormLabel("Font Hinting"), hintingPicker)
    # The options sit in a label-less row so the form label stays centered on
    # the picker, like the Theme row.
    appearanceForm.addRow(textRenderingLabel, glyphPositioningPicker)
    appearanceForm.addRow(nil, textRenderingOptions)
  appearancePage.stack.addArrangedSubview(
    newHeadingLabel("Appearance"), newLabel(appearanceSummary), appearanceForm
  )
  appearancePage.stack.addFlexibleSpacer()

  typographyForm.addRow(interfaceFontLabel, interfaceFontButton)
  typographyForm.addRow(monospaceFontLabel, monospaceFontButton)
  typographyForm.addRow(fontLabel, fontPicker)
  typographyForm.addRow(fontFilterLabel, fontFilterControl)
  typographyForm.addRow(fontSizeLabel, fontSizeControl)
  typographyPage.stack.addArrangedSubview(
    newHeadingLabel("Typography"),
    newLabel("Choose which font to edit, select a face from Browse Fonts, then apply."),
    typographyForm,
    newHeadingLabel("Preview"),
    result.preview,
    applyFontButton,
    refreshThemeButton,
  )
  result.preview.identifier = SettingsFontPreviewIdentifier
  result.preview.styleId = SettingsFontPreviewIdentifier
  applyFontButton.identifier = "settings-apply-font"
  if showsStatusInPages:
    typographyPage.stack.addArrangedSubview(result.status)
  typographyPage.stack.addFlexibleSpacer()

  behaviorPage.stack.addArrangedSubview(
    newHeadingLabel("Behavior"),
    newLabel("Customize how Merenda responds to input."),
    behaviorForm,
    invertScrollingButton,
    autoSaveDefaultsButton,
  )
  behaviorPage.stack.addFlexibleSpacer()

  if mstAppearance in tabs:
    result.xTabItems.add newTabViewItem(
      "Appearance", appearancePage.view, SettingsAppearanceTabIdentifier
    )
  if mstTypography in tabs:
    result.xTabItems.add newTabViewItem(
      "Typography", typographyPage.view, SettingsTypographyTabIdentifier
    )
  if mstBehavior in tabs:
    result.xTabItems.add newTabViewItem(
      "Behavior", behaviorPage.view, SettingsBehaviorTabIdentifier
    )
  if mstAppearance notin tabs:
    result.xFirstResponder = nil

  result.fontPickerController.selectFont(result.previewFonts[result.activeFontRole])
  result.updatePreview()
  if mstTypography in tabs:
    result.startFontLoading()
  result.defaultSettings =
    if initialDefaults.hasSettingsBaseline():
      initialDefaults
    else:
      result.committedSettings()
  result.updateStatus()

proc startFontLoading(settings: MerendaSettingsController) =
  let result = settings
  result.fontLoadingPool = newSigilThreadPool(workers = 2)
  result.fontLoadingPool.start()
  var fontCatalogLoader = FontCatalogLoader()
  result.fontCatalogLoader = fontCatalogLoader.moveToThread(result.fontLoadingPool)
  connectThreaded(
    result.fontPickerController, fontCatalogLoadRequested, result.fontCatalogLoader,
    loadFontCatalog,
  )
  connectThreaded(
    result.fontCatalogLoader,
    fontCatalogBatchLoaded,
    result.fontPickerController,
    FontPickerController.didLoadFontCatalogBatch(),
  )
  connectThreaded(
    result.fontCatalogLoader,
    fontCatalogLoadingFinished,
    result.fontPickerController,
    FontPickerController.didFinishLoadingFontCatalog(),
  )
  connectThreaded(
    result.fontCatalogLoader,
    fontCatalogLoadingFailed,
    result.fontPickerController,
    FontPickerController.didFailLoadingFontCatalog(),
  )
  emit result.fontPickerController.fontCatalogLoadRequested()

proc newMerendaSettingsController*(
    appearanceHandler: AppearanceHandler = nil,
    initialAppearance = Appearance(),
    inheritedAppearanceProvider: SettingsAppearanceProvider = nil,
    tabs = {mstAppearance, mstTypography},
    includesUiScale = false,
    appearanceSummary = "Choose the theme for this application.",
    supplementalFonts: openArray[FontCatalogEntry] = [],
    invertScrolling = false,
    invertScrollingHandler: InvertScrollingHandler = nil,
    initialUiScale = SettingsDefaultUiScale,
    uiScaleHandler: UiScaleHandler = nil,
    initialTheme = "",
    saveDefaultsHandler: SettingsSaveHandler = nil,
    autoSaveDefaults = false,
    autoSaveDefaultsHandler: SettingsAutoSaveHandler = nil,
    themeHandler: SettingsThemeHandler = nil,
    initialDefaults = MerendaSettings(),
    includesTextRendering = false,
    initialTextRendering = defaultTextRenderingSettings(),
    textRenderingHandler: TextRenderingHandler = nil,
): MerendaSettingsController =
  ## Create Merenda settings pages for a host's own tab view.
  ##
  ## Committed changes go only to the supplied handlers, so a host can scope
  ## them to its own windows instead of the application. When
  ## `inheritedAppearanceProvider` is set, the theme picker offers an entry
  ## that follows the provided appearance and reports its theme as "". Add
  ## `tabViewItems` to the host's tab view and call `close` when discarding
  ## the controller.
  result = MerendaSettingsController()
  result.initMerendaSettingsController(
    tabs, includesUiScale, includesTextRendering, true, appearanceSummary,
    appearanceHandler, initialAppearance, inheritedAppearanceProvider,
    supplementalFonts, invertScrolling, invertScrollingHandler, initialUiScale,
    uiScaleHandler, initialTextRendering, textRenderingHandler, initialTheme,
    saveDefaultsHandler, autoSaveDefaults, autoSaveDefaultsHandler, themeHandler,
    initialDefaults,
  )

proc newMerendaSettingsWindow*(
    appearanceHandler: AppearanceHandler = nil,
    initialAppearance = Appearance(),
    supplementalFonts: openArray[FontCatalogEntry] = [],
    invertScrolling = false,
    invertScrollingHandler: InvertScrollingHandler = nil,
    initialUiScale = SettingsDefaultUiScale,
    uiScaleHandler: UiScaleHandler = nil,
    initialTheme = "",
    saveDefaultsHandler: SettingsSaveHandler = nil,
    autoSaveDefaults = false,
    autoSaveDefaultsHandler: SettingsAutoSaveHandler = nil,
    themeHandler: SettingsThemeHandler = nil,
    initialDefaults = MerendaSettings(),
    initialTextRendering = defaultTextRenderingSettings(),
    textRenderingHandler: TextRenderingHandler = nil,
): MerendaSettingsWindow =
  ## Create a settings panel initialized from an application's appearance.
  result = MerendaSettingsWindow(
    xWindow: newPanel("Merenda Settings", frame = rect(180, 160, 520, 390)),
    xContentView: newView(),
  )
  result.initMerendaSettingsController(
    {mstAppearance, mstTypography, mstBehavior},
    true,
    true,
    false,
    "Choose the theme and UI scale for this application.",
    appearanceHandler,
    initialAppearance,
    nil,
    supplementalFonts,
    invertScrolling,
    invertScrollingHandler,
    initialUiScale,
    uiScaleHandler,
    initialTextRendering,
    textRenderingHandler,
    initialTheme,
    saveDefaultsHandler,
    autoSaveDefaults,
    autoSaveDefaultsHandler,
    themeHandler,
    initialDefaults,
  )
  discard result.withProtocol(MerendaSettingsWindowDelegate)
  let
    settings = result
    layout = newStackView(laVertical)
    tabs = newTabView()
    resetButton = newButton("Reset")
    saveDefaultsButton = newButton("Save as Default")
    actionRow = newStackView(laHorizontal)
    reset = actionSelector(sig"reset")
    saveDefaults = actionSelector(sig"saveDefaults")

  resetButton.identifier = SettingsResetIdentifier
  resetButton.target = newActionTarget(
    reset,
    proc(sender: DynamicAgent) =
      settings.resetDidClick(sender),
  )
  resetButton.action = reset
  saveDefaultsButton.identifier = SettingsSaveDefaultsIdentifier
  saveDefaultsButton.target = newActionTarget(
    saveDefaults,
    proc(sender: DynamicAgent) =
      settings.saveDefaultsDidClick(sender),
  )
  saveDefaultsButton.action = saveDefaults
  saveDefaultsButton.setHiddenFromLayout(saveDefaultsHandler.isNil)

  tabs.identifier = "settings-tabs"
  for item in result.xTabItems:
    discard tabs.add(item)
  tabs.delegate = result.fontPickerController

  layout.spacing = 12.0
  layout.alignment = svaFill
  layout.addArrangedSubview(newTitleLabel("Merenda Settings"))
  layout.fillAvailableSpace(tabs)
  layout.addArrangedSubview(result.status)
  actionRow.spacing = 10.0
  actionRow.alignment = svaCenter
  actionRow.addArrangedSubview(resetButton)
  actionRow.addFlexibleSpacer()
  actionRow.addArrangedSubview(saveDefaultsButton)
  layout.addArrangedSubview(actionRow)
  result.xContentView.addSubview(layout)
  discard layout.pinEdges(
    toGuide = result.xContentView.contentLayoutGuide(insets(22.0, 24.0)),
    edges = {leLeft, leTop, leRight, leBottom},
  )
  result.xWindow.styleMask = result.xWindow.styleMask + {wsmResizable}
  result.xWindow.automaticallyAdjustsContentMinSize = true
  result.xWindow.delegate = result

proc tabViewItems*(settings: MerendaSettingsController): seq[TabViewItem] =
  ## The settings pages, in presentation order, for a host tab view.
  if not settings.isNil:
    result = settings.xTabItems

proc tabViewDelegate*(settings: MerendaSettingsController): Responder =
  ## A tab view delegate that refreshes the font browser when Typography is shown.
  if not settings.isNil:
    result = settings.fontPickerController

proc window*(settings: MerendaSettingsWindow): Panel =
  ## The panel that presents the settings interface.
  settings.xWindow

proc contentView*(settings: MerendaSettingsWindow): View =
  ## The settings panel's root view.
  settings.xContentView

proc firstResponder*(settings: MerendaSettingsController): Responder =
  ## The control that should receive initial keyboard focus.
  settings.xFirstResponder
