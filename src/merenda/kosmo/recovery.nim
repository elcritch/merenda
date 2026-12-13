## Native listing and actions for work preserved by the editor engine.

import
  merenda/nimkit/
    [app, containers, controls, core, responder, tables, text, view, viewgeometry]
import ./moe
import ./scrolling

type
  KosmoRecoveryList = ref object of OutlineView
    entries: seq[KosmoRecoveryEntry]

  KosmoRecoveryView* = ref object of View
    editor: KosmoEditor
    list: KosmoRecoveryList
    restoreButton, discardButton, refreshButton: Button
    statusLabel: Label
    armedDiscard: string
    onRestore*: proc(copyPath: string): FileOpenResult {.closure.}

protocol KosmoRecoveryDataSource of OutlineViewDataSource:
  method numberOfChildren(
      list: KosmoRecoveryList, outline: OutlineView, parentIdentifier: string
  ): int =
    if parentIdentifier.len == 0:
      result = list.entries.len

  method childIdentifier(
      list: KosmoRecoveryList,
      outline: OutlineView,
      parentIdentifier: string,
      index: int,
  ): string =
    if parentIdentifier.len == 0 and index in 0 ..< list.entries.len:
      result = list.entries[index].copyPath

  method outlineItem(
      list: KosmoRecoveryList, outline: OutlineView, identifier: string
  ): OutlineItem =
    for entry in list.entries:
      if entry.copyPath == identifier:
        let title = if entry.originalPath.len > 0: entry.originalPath else: "Untitled"
        return initOutlineItem(
          identifier,
          title & "  —  " & entry.savedAt & "  " & entry.note,
          leaf = true,
          tooltip = title,
        )

proc refresh*(view: KosmoRecoveryView) =
  let selected = view.list.selectedItemIdentifier()
  view.list.entries = view.editor.recoveryEntries()
  view.list.reloadOutlineData()
  view.list.selectedItemIdentifier = selected
  if view.list.selectedItemIdentifier().len == 0 and view.list.entries.len > 0:
    view.list.selectedItemIdentifier = view.list.entries[0].copyPath
  view.armedDiscard = ""
  view.discardButton.title = "Discard"
  view.statusLabel.text =
    if view.list.entries.len == 0:
      "No preserved work"
    else:
      "Restore brings the selected copy into an unsaved editor tab."

proc restoreSelected*(view: KosmoRecoveryView): bool {.discardable.} =
  ## Restore the selected copy using the host's buffer-activation callback.
  let selected = view.list.selectedItemIdentifier()
  if selected.len == 0:
    return
  let outcome =
    if view.onRestore.isNil:
      view.editor.restoreRecoveryCopy(selected)
    else:
      view.onRestore(selected)
  view.refresh()
  if not outcome.loaded:
    view.statusLabel.text = outcome.message
  outcome.loaded

proc discardSelected(view: KosmoRecoveryView) =
  let selected = view.list.selectedItemIdentifier()
  if selected.len == 0:
    return
  if view.armedDiscard != selected:
    view.armedDiscard = selected
    view.discardButton.title = "Confirm Discard"
    view.statusLabel.text = "Click Confirm Discard to remove this preserved copy."
    return
  let outcome = view.editor.discardRecoveryCopy(selected)
  view.refresh()
  if not outcome.loaded:
    view.statusLabel.text = outcome.message

proc preferredResponder*(view: KosmoRecoveryView): View =
  ## The list accepts keyboard navigation and activation inside a native tab.
  view.list

proc recoveryRowWasActivated(view: KosmoRecoveryView, sender: DynamicAgent) {.slot.} =
  discard view.restoreSelected()

protocol KosmoRecoveryLayout of ViewLayoutProtocol:
  method layout(view: KosmoRecoveryView) =
    let bounds = view.bounds()
    view.list.setFrameFromLayout(
      rect(0, 0, bounds.size.width, max(bounds.size.height - 72, 0))
    )
    let y = max(bounds.size.height - 64, 0)
    view.restoreButton.setFrameFromLayout(rect(8, y, 90, 28))
    view.discardButton.setFrameFromLayout(rect(106, y, 132, 28))
    view.refreshButton.setFrameFromLayout(rect(246, y, 90, 28))
    view.statusLabel.setFrameFromLayout(
      rect(8, y + 34, max(bounds.size.width - 16, 0), 22)
    )

proc newKosmoRecoveryView*(editor: KosmoEditor): KosmoRecoveryView =
  result = KosmoRecoveryView(editor: editor)
  result.initViewFields()
  discard result.withProtocol(KosmoRecoveryLayout)
  result.list = KosmoRecoveryList()
  result.list.initOutlineViewFields()
  result.list.scrollView().controlScrollMultiplier = KosmoControlScrollMultiplier
  discard result.list.withProtocol(KosmoRecoveryDataSource)
  result.list.outlineDataSource = result.list
  result.list.outlineColumn().title = "Preserved work"
  result.list.outlineColumn().width = 640
  result.list.selectionMode = tsmSingle
  result.list.connect(rowWasActivated, result, recoveryRowWasActivated)
  result.restoreButton = newButton("Restore")
  result.discardButton = newButton("Discard")
  result.refreshButton = newButton("Refresh")
  result.statusLabel = newLabel("")
  for child in [
    View(result.list), result.restoreButton, result.discardButton, result.refreshButton,
    result.statusLabel,
  ]:
    result.addSubview(child)
  let view = result.unsafeWeakRef()
  result.restoreButton.action = actionSelector(sig"kosmo.restoreRecovery")
  result.restoreButton.target = newActionTarget(result.restoreButton.action) do(
    sender: DynamicAgent
  ):
    if not view.isNil:
      discard view[].restoreSelected()
  result.discardButton.action = actionSelector(sig"kosmo.discardRecovery")
  result.discardButton.target = newActionTarget(result.discardButton.action) do(
    sender: DynamicAgent
  ):
    if not view.isNil:
      view[].discardSelected()
  result.refreshButton.action = actionSelector(sig"kosmo.refreshRecovery")
  result.refreshButton.target = newActionTarget(result.refreshButton.action) do(
    sender: DynamicAgent
  ):
    if not view.isNil:
      view[].refresh()
  result.refresh()
