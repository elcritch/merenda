import std/[os, strutils]

import sigils/core

import ../containers/filebrowsers
import ../../services/filesystem/listings
import ../containers/stackviews
import ../controls/buttons
import ../core/selectors
import ../core/types
import ../../foundation/urls
import ../text/textfields
import ../themes
import ../view/views
import ./[panelresponses, windows]

export panelresponses, windows

const
  PanelContentInsets = insets(22.0'f32, 24.0'f32, 22.0'f32, 24.0'f32)
  PanelButtonSpacing = 8.0'f32

proc rebuildAlertView*(alert: Alert): View
proc rebuildOpenPanelView*(panel: OpenPanel): View
proc rebuildSavePanelView*(panel: SavePanel): View
proc updatePrimaryButton(buttons: seq[View], enabled: bool)
proc validateSelection*(panel: OpenPanel): bool
proc validateSelection*(panel: SavePanel): bool

proc refreshSavePanelValidation(panel: SavePanel, sender: DynamicAgent) {.slot.} =
  discard sender
  discard panel.validateSelection()

proc filePathFromUrl*(fileUrl: string): string =
  initUrl(fileUrl).localFilePath()

proc fileTypeForUrl*(fileUrl: string): string =
  initUrl(fileUrl).pathExtension()

proc selectedFileType*(panel: SavePanel): string

proc acceptsFileType*(allowedFileTypes: openArray[string], fileType: string): bool =
  if allowedFileTypes.len == 0:
    return true
  let normalized = fileType.normalizedFileType()
  for allowed in allowedFileTypes:
    if allowed.normalizedFileType() == normalized:
      return true

proc acceptsFileUrl*(panel: OpenPanel, fileUrl: string): bool =
  if fileUrl.len == 0:
    return false
  let looksLikeDirectory = fileUrl.endsWith("/") or dirExists(filePathFromUrl(fileUrl))
  if looksLikeDirectory:
    return panel.canChooseDirectories
  panel.canChooseFiles and
    panel.allowedFileTypes.acceptsFileType(fileUrl.fileTypeForUrl())

proc acceptsFileUrl*(panel: SavePanel, fileUrl: string): bool =
  if fileUrl.len == 0:
    return false
  panel.allowedFileTypes.acceptsFileType(fileUrl.fileTypeForUrl())

proc modalResponse*(alert: Alert): int =
  alert.response

proc modalResponse*(panel: OpenPanel): int =
  panel.response

proc modalResponse*(panel: SavePanel): int =
  panel.response

proc setAccessoryView*(alert: Alert, view: View) =
  if alert.accessoryView == view:
    return
  alert.accessoryView = view
  discard alert.rebuildAlertView()

proc setAccessoryView*(panel: OpenPanel, view: View) =
  if panel.accessoryView == view:
    return
  panel.accessoryView = view
  discard panel.rebuildOpenPanelView()

proc setAccessoryView*(panel: SavePanel, view: View) =
  if panel.accessoryView == view:
    return
  panel.accessoryView = view
  discard panel.rebuildSavePanelView()

proc addButton*(alert: Alert, title: string, response: int): int {.discardable.} =
  alert.buttons.add title
  alert.buttonResponses.add response
  discard alert.rebuildAlertView()
  alert.buttons.high

proc setButtonResponse*(alert: Alert, index, response: int): bool {.discardable.} =
  if index < 0 or index >= alert.buttonResponses.len:
    return false
  alert.buttonResponses[index] = response
  discard alert.rebuildAlertView()
  true

proc buttonResponse*(alert: Alert, index: int): int =
  if index < 0 or index >= alert.buttonResponses.len:
    PanelResponseCancel
  else:
    alert.buttonResponses[index]

proc dismiss*(alert: Alert, response: int) =
  alert.response = response
  # The handler may close the window; keep its captured state alive until it returns.
  var handler = move(alert.responseHandler)
  if handler.isNil:
    return
  try:
    handler(response)
  finally:
    if not alert.window.isClosed() and alert.responseHandler.isNil:
      alert.responseHandler = move(handler)

proc dismiss*(panel: OpenPanel, response: int) =
  panel.response = response
  var handler = move(panel.responseHandler)
  if handler.isNil:
    return
  try:
    handler(response)
  finally:
    if not panel.window.isClosed() and panel.responseHandler.isNil:
      panel.responseHandler = move(handler)

proc dismiss*(panel: SavePanel, response: int) =
  panel.response = response
  var handler = move(panel.responseHandler)
  if handler.isNil:
    return
  try:
    handler(response)
  finally:
    if not panel.window.isClosed() and panel.responseHandler.isNil:
      panel.responseHandler = move(handler)

proc syncSavePanelFromField(panel: SavePanel) =
  if panel.nameField.isNil or not (panel.nameField of TextField):
    return
  panel.nameFieldStringValue = TextField(panel.nameField).text.strip()

proc selectedUrl*(panel: OpenPanel): string =
  if panel.selectedUrls.len == 0:
    ""
  else:
    panel.selectedUrls[0]

proc selectedUrlValue*(panel: OpenPanel): Url =
  ## Return the first selected location as a parsed Foundation URL.
  initUrl(panel.selectedUrl())

proc selectedUrls*(panel: OpenPanel): seq[string] =
  panel.selectedUrls

proc fileBrowser*(panel: OpenPanel): FileBrowser =
  ## Return the panel's browser after its content view has been built.
  if not panel.browserView.isNil and panel.browserView of FileBrowser:
    result = FileBrowser(panel.browserView)

proc fileBrowser*(panel: SavePanel): FileBrowser =
  ## Return the panel's browser after its content view has been built.
  if not panel.browserView.isNil and panel.browserView of FileBrowser:
    result = FileBrowser(panel.browserView)

proc setSelectedUrls*(panel: OpenPanel, urls: openArray[string]) =
  let requestedUrls = @urls
  defer:
    discard panel.validateSelection()
  panel.selectedUrls = requestedUrls
  let browser = panel.fileBrowser()
  if browser.isNil or requestedUrls.len == 0:
    if not browser.isNil:
      browser.selectPaths([])
    return
  var paths: seq[string]
  for url in requestedUrls:
    paths.add filePathFromUrl(url)
  let firstPath = paths[0]
  if fileExists(firstPath) or dirExists(firstPath):
    let parent = firstPath.parentDir()
    if parent.isBrowsableDirectory() and parent != browser.directoryPath():
      browser.directoryPath = parent
    browser.selectPaths(paths)
  else:
    browser.selectPaths([])
  if browser.selectedPaths().len == 0:
    panel.selectedUrls = requestedUrls

proc selectUrls*(panel: OpenPanel, urls: openArray[string]) =
  panel.setSelectedUrls(urls)

proc `selectedUrls=`*(panel: OpenPanel, urls: openArray[string]) =
  panel.setSelectedUrls(urls)

proc selectUrl*(panel: OpenPanel, url: string) =
  if url.len == 0:
    panel.setSelectedUrls([])
  else:
    panel.setSelectedUrls([url])

proc selectUrl*(panel: OpenPanel, url: Url) =
  ## Select a parsed Foundation file URL.
  panel.selectUrl(url.absoluteString())

proc validateSelection*(panel: OpenPanel): bool =
  result =
    panel.selectedUrls.len > 0 and
    (panel.allowsMultipleSelection or panel.selectedUrls.len == 1)
  if result:
    for url in panel.selectedUrls:
      if not panel.acceptsFileUrl(url):
        result = false
        break
  panel.buttonViews.updatePrimaryButton(result)

proc urlFromDirectory(directoryUrl, name: string): string =
  if name.len == 0:
    return ""
  let nameUrl = initUrl(name)
  if nameUrl.hasScheme() or name.isAbsolute or nameUrl.localFilePath().len > 0 or
      directoryUrl.len == 0:
    return name
  if not initUrl(directoryUrl).hasScheme():
    return directoryUrl / name
  if directoryUrl.endsWith("/") or directoryUrl.endsWith("\\"):
    directoryUrl & name
  else:
    directoryUrl & "/" & name

proc selectedFileType*(panel: SavePanel): string =
  let explicitType = panel.nameFieldStringValue.fileTypeForUrl()
  if explicitType.len > 0:
    return explicitType
  if panel.allowedFileTypes.len > 0:
    return panel.allowedFileTypes[0].normalizedFileType()
  ""

proc selectedUrl*(panel: SavePanel): string =
  panel.syncSavePanelFromField()
  var name = panel.nameFieldStringValue
  if name.len == 0:
    return ""
  let fileType = panel.selectedFileType()
  if fileType.len > 0 and name.fileTypeForUrl().len == 0:
    name.add "." & fileType
  panel.directoryUrl.urlFromDirectory(name)

proc selectedUrlValue*(panel: SavePanel): Url =
  ## Return the save destination as a parsed Foundation URL.
  initUrl(panel.selectedUrl())

proc validateSelection*(panel: SavePanel): bool =
  let url = panel.selectedUrl()
  result = url.len > 0 and panel.acceptsFileUrl(url)
  panel.buttonViews.updatePrimaryButton(result)

proc updatePrimaryButton(buttons: seq[View], enabled: bool) =
  if buttons.len > 0 and buttons[0] of Button:
    Button(buttons[0]).enabled = enabled

proc releasePanelCallbacks(buttons: openArray[View]) =
  for view in buttons:
    if view of Button:
      Button(view).target = DynamicAgent(nil)

proc alertWindowWillClose(alert: Alert) {.slot.} =
  alert.buttonViews.releasePanelCallbacks()
  alert.responseHandler = nil

proc openPanelWindowWillClose(panel: OpenPanel) {.slot.} =
  panel.buttonViews.releasePanelCallbacks()
  panel.responseHandler = nil

proc savePanelWindowWillClose(panel: SavePanel) {.slot.} =
  panel.buttonViews.releasePanelCallbacks()
  panel.responseHandler = nil

proc newResponseButton(
    title: string, response: int, callback: proc(response: int) {.closure.}
): Button =
  result = newButton(title)
  let action = actionSelector(sig"panelResponse")
  result.action = action
  result.target = newActionTarget(action) do(sender: DynamicAgent):
    discard sender
    callback(response)

proc attachButtonRow(
    layout: StackView,
    titles: openArray[string],
    responses: openArray[int],
    fileDialog = false,
    callback: proc(response: int) {.closure.},
): seq[View] =
  let row = newStackView(laHorizontal)
  row.spacing = PanelButtonSpacing
  row.alignment = svaFill
  row.distribution = svdFillEqually
  row.setHuggingPriority(LayoutPriorityRequired, laVertical)
  row.setCompressionPriority(LayoutPriorityRequired, laVertical)
  for index, title in titles:
    let response =
      if index < responses.len:
        responses[index]
      else:
        index + 1
    let button = newResponseButton(title, response, callback)
    result.add View(button)
  if fileDialog:
    row.distribution = svdFill
    let spacer = row.addFlexibleSpacer()
    row.fillAvailableWidth(spacer)
    for index in countdown(result.high, 0):
      row.addArrangedSubview(result[index])
  else:
    for button in result:
      row.addArrangedSubview(button)
    layout.addFlexibleSpacer()
  layout.addArrangedSubview(View(row))

proc prepareRoot(
    window: Window, contentInsets = PanelContentInsets
): tuple[root: View, layout: StackView] =
  let frame = rect(0.0, 0.0, window.frame().size.width, window.frame().size.height)
  result.root = newView(frame = frame)
  result.layout = newStackView(laVertical)
  result.layout.spacing = 12.0
  result.layout.alignment = svaFill
  result.root.addSubview(result.layout)
  discard
    result.layout.pinEdges(toGuide = result.root.contentLayoutGuide(contentInsets))

proc setPanelContent(window: Window, content: View) =
  window.setContentView(content)

proc openPanelBrowserSelectionDidChange(
    panel: OpenPanel, sender: DynamicAgent
) {.slot.} =
  let browser = panel.fileBrowser()
  if browser.isNil or sender != DynamicAgent(browser):
    return
  panel.selectedUrls = browser.selectedPaths()
  discard panel.validateSelection()

proc openPanelBrowserDirectoryDidChange(
    panel: OpenPanel, sender: DynamicAgent
) {.slot.} =
  let browser = panel.fileBrowser()
  if browser.isNil or sender != DynamicAgent(browser):
    return
  panel.directoryUrl = browser.directoryPath()
  panel.selectedUrls = @[]
  if panel.canChooseDirectories and not panel.canChooseFiles:
    panel.selectedUrls = @[browser.directoryPath()]
  discard panel.validateSelection()

proc savePanelBrowserDirectoryDidChange(
    panel: SavePanel, sender: DynamicAgent
) {.slot.} =
  let browser = panel.fileBrowser()
  if browser.isNil or sender != DynamicAgent(browser):
    return
  panel.directoryUrl = browser.directoryPath()
  discard panel.validateSelection()

proc savePanelBrowserSelectionDidChange(
    panel: SavePanel, sender: DynamicAgent
) {.slot.} =
  let browser = panel.fileBrowser()
  if browser.isNil or sender != DynamicAgent(browser):
    return
  let selected = browser.selectedEntries()
  if selected.len == 1 and selected[0].isFile():
    panel.nameFieldStringValue = selected[0].name
    TextField(panel.nameField).text = selected[0].name
  discard panel.validateSelection()

proc openPanelBrowserEntryWasActivated(
    panel: OpenPanel, sender: DynamicAgent, entry: FileBrowserEntry
) {.slot.} =
  let browser = panel.fileBrowser()
  if browser.isNil or sender != DynamicAgent(browser) or entry.isDirectory():
    return
  panel.selectedUrls = @[entry.path]
  if panel.validateSelection():
    panel.dismiss(PanelResponseOk)

proc initialOpenPanelDirectory(panel: OpenPanel): string =
  let configured = panel.directoryUrl.filePathFromUrl()
  if configured.isBrowsableDirectory():
    return configured
  for url in panel.selectedUrls:
    let path = url.filePathFromUrl()
    if fileExists(path) or dirExists(path):
      let parent = path.parentDir()
      if parent.isBrowsableDirectory():
        return parent
  getCurrentDir()

proc rebuildAlertView*(alert: Alert): View =
  if not alert.window.connected(willClose, alert, alertWindowWillClose):
    alert.window.connect(willClose, alert, alertWindowWillClose)
  let prepared = prepareRoot(alert.window)
  let layout = prepared.layout
  layout.addArrangedSubview(View(newTitleLabel(alert.messageText)))
  if alert.informativeText.len > 0:
    layout.addArrangedSubview(View(newStatusLabel(alert.informativeText)))
  if not alert.accessoryView.isNil:
    layout.addArrangedSubview(alert.accessoryView)
  alert.buttonViews = layout.attachButtonRow(
    alert.buttons, alert.buttonResponses, fileDialog = false
  ) do(response: int):
    alert.dismiss(response)
  # Grow the panel to fit taller content, such as a form in the accessory
  # view, so the buttons below it stay inside the window.
  let
    frame = alert.window.frame()
    height =
      layout.fittingSize().height + PanelContentInsets.top + PanelContentInsets.bottom
  if height > frame.size.height:
    alert.window.frame = rect(frame.origin.x, frame.origin.y, frame.size.width, height)
    prepared.root.frame = rect(0.0, 0.0, frame.size.width, height)
  alert.contentView = prepared.root
  alert.window.setPanelContent(alert.contentView)
  result = alert.contentView

proc rebuildOpenPanelView*(panel: OpenPanel): View =
  if not panel.window.connected(willClose, panel, openPanelWindowWillClose):
    panel.window.connect(willClose, panel, openPanelWindowWillClose)
  let prepared = prepareRoot(panel.window, insets(12, 12, 12, 12))
  let layout = prepared.layout
  if panel.message.len > 0:
    layout.addArrangedSubview(View(newStatusLabel(panel.message)))
  let browser = newFileBrowser(panel.initialOpenPanelDirectory())
  browser.allowsMultipleSelection = panel.allowsMultipleSelection
  var selectedPaths: seq[string]
  for url in panel.selectedUrls:
    selectedPaths.add filePathFromUrl(url)
  browser.selectPaths(selectedPaths)
  panel.browserView = View(browser)
  panel.urlField = nil
  browser.connect(
    fileBrowserSelectionDidChange, panel, openPanelBrowserSelectionDidChange
  )
  browser.connect(
    fileBrowserEntryWasActivated, panel, openPanelBrowserEntryWasActivated
  )
  browser.connect(
    fileBrowserDirectoryDidChange, panel, openPanelBrowserDirectoryDidChange
  )
  if panel.canChooseDirectories and not panel.canChooseFiles and
      panel.selectedUrls.len == 0:
    panel.selectedUrls = @[browser.directoryPath()]
  layout.addArrangedSubview(View(browser), svspFillAvailableSpace)
  if panel.allowedFileTypes.len > 0:
    layout.addArrangedSubview(
      View(newStatusLabel("Allowed types: " & panel.allowedFileTypes.join(", ")))
    )
  if not panel.accessoryView.isNil:
    layout.addArrangedSubview(panel.accessoryView)
  panel.buttonViews = layout.attachButtonRow(
    [panel.prompt, "Cancel"], [PanelResponseOk, PanelResponseCancel], fileDialog = true
  ) do(response: int):
    if response == PanelResponseOk and not panel.validateSelection():
      panel.buttonViews.updatePrimaryButton(false)
      return
    panel.dismiss(response)
  panel.buttonViews.updatePrimaryButton(panel.validateSelection())
  panel.contentView = prepared.root
  panel.window.setPanelContent(panel.contentView)
  result = panel.contentView

proc rebuildSavePanelView*(panel: SavePanel): View =
  if not panel.window.connected(willClose, panel, savePanelWindowWillClose):
    panel.window.connect(willClose, panel, savePanelWindowWillClose)
  let prepared = prepareRoot(panel.window, insets(12, 12, 12, 12))
  let layout = prepared.layout
  if panel.message.len > 0:
    layout.addArrangedSubview(View(newStatusLabel(panel.message)))
  panel.nameField = View(newTextField(panel.nameFieldStringValue))
  TextField(panel.nameField).connect(textDidChange, panel, refreshSavePanelValidation)
  let browser = newFileBrowser(panel.directoryUrl.filePathFromUrl())
  panel.browserView = browser
  if not panel.directoryUrl.filePathFromUrl().isBrowsableDirectory():
    panel.directoryUrl = browser.directoryPath()
  browser.connect(
    fileBrowserDirectoryDidChange, panel, savePanelBrowserDirectoryDidChange
  )
  browser.connect(
    fileBrowserSelectionDidChange, panel, savePanelBrowserSelectionDidChange
  )
  layout.addArrangedSubview(browser, svspFillAvailableSpace)
  let nameRow = newStackView(laHorizontal)
  nameRow.addArrangedSubview(newFormLabel("Name:"))
  nameRow.addArrangedSubview(panel.nameField, svspFillAvailableWidth)
  layout.addArrangedSubview(nameRow)
  if panel.allowedFileTypes.len > 0:
    layout.addArrangedSubview(
      View(newStatusLabel("Allowed types: " & panel.allowedFileTypes.join(", ")))
    )
  if not panel.accessoryView.isNil:
    layout.addArrangedSubview(panel.accessoryView)
  panel.buttonViews = layout.attachButtonRow(
    [panel.prompt, "Cancel"], [PanelResponseOk, PanelResponseCancel], fileDialog = true
  ) do(response: int):
    if response == PanelResponseOk and not panel.validateSelection():
      panel.buttonViews.updatePrimaryButton(false)
      return
    panel.dismiss(response)
  panel.buttonViews.updatePrimaryButton(panel.validateSelection())
  panel.contentView = prepared.root
  panel.window.setPanelContent(panel.contentView)
  result = panel.contentView

proc contentView*(alert: Alert): View =
  if alert.contentView.isNil:
    alert.rebuildAlertView()
  else:
    alert.contentView

proc contentView*(panel: OpenPanel): View =
  if panel.contentView.isNil:
    panel.rebuildOpenPanelView()
  else:
    panel.contentView

proc contentView*(panel: SavePanel): View =
  if panel.contentView.isNil:
    panel.rebuildSavePanelView()
  else:
    panel.contentView

proc prepareForModal*(alert: Alert, responseHandler: proc(response: int) {.closure.}) =
  alert.responseHandler = responseHandler
  discard alert.contentView()

proc prepareForModal*(
    panel: OpenPanel, responseHandler: proc(response: int) {.closure.}
) =
  panel.responseHandler = responseHandler
  discard panel.contentView()
  discard panel.validateSelection()

proc prepareForModal*(
    panel: SavePanel, responseHandler: proc(response: int) {.closure.}
) =
  panel.responseHandler = responseHandler
  discard panel.contentView()
  discard panel.validateSelection()
