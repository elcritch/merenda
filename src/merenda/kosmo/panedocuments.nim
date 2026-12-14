## Generic documents hosted by a Kosmo editor pane.

import merenda/nimkit/[containers, controls, view]

type KosmoPaneDocument* = ref object
  ## An identity-bearing document with content and tab presentation.
  identifier*: string
  title*: string
  tooltip*: string
  contentView*: View
  preferredFirstResponder*: View
  closeable*: bool
  modified*: bool
  style*: DocumentTabStyle
  styleClasses*: seq[string]
  onActivate*: proc(document: KosmoPaneDocument, pane: View) {.closure.}
  onClose*: proc(document: KosmoPaneDocument): bool {.closure.}
  onSave*: proc(document: KosmoPaneDocument): bool {.closure.}
  onDuplicate*: proc(document: KosmoPaneDocument): KosmoPaneDocument {.closure.}
  onTabContextMenu*: proc(document: KosmoPaneDocument, menu: Menu) {.closure.}
    ## Add actions for this document when its tab context menu opens.
  onPresentationChanged*: proc(document: KosmoPaneDocument, pane: View) {.closure.}
    ## Refresh pane-specific fonts and colors when the host updates its content.

proc newKosmoPaneDocument*(
    identifier, title: string,
    contentView: View,
    preferredFirstResponder: View = nil,
    tooltip = "",
    closeable = true,
    style = dtsAutomatic,
    styleClasses: openArray[string] = [],
    onActivate: proc(document: KosmoPaneDocument, pane: View) {.closure.} = nil,
    onClose: proc(document: KosmoPaneDocument): bool {.closure.} = nil,
    onSave: proc(document: KosmoPaneDocument): bool {.closure.} = nil,
    onDuplicate: proc(document: KosmoPaneDocument): KosmoPaneDocument {.closure.} = nil,
    onPresentationChanged: proc(document: KosmoPaneDocument, pane: View) {.closure.} =
      nil,
): KosmoPaneDocument =
  ## Create a pane document that can participate in Kosmo's tab lifecycle.
  KosmoPaneDocument(
    identifier: identifier,
    title: title,
    tooltip: tooltip,
    contentView: contentView,
    preferredFirstResponder:
      if preferredFirstResponder.isNil: contentView else: preferredFirstResponder,
    closeable: closeable,
    style: style,
    styleClasses: @styleClasses,
    onActivate: onActivate,
    onClose: onClose,
    onSave: onSave,
    onDuplicate: onDuplicate,
    onPresentationChanged: onPresentationChanged,
  )

func documentTabModel*(document: KosmoPaneDocument): DocumentTabModel =
  ## Return the native tab presentation for `document`.
  if document.isNil:
    return
  initDocumentTabModel(
    identifier = document.identifier,
    title = document.title,
    closeable = document.closeable,
    modified = document.modified,
    style = document.style,
    styleClasses = document.styleClasses,
    tooltip = document.tooltip,
  )

proc close*(document: KosmoPaneDocument): bool {.discardable.} =
  ## Ask a document to release its resources, allowing it to veto closing.
  if document.isNil:
    return
  if document.onClose.isNil:
    return true
  document.onClose(document)

proc activate*(document: KosmoPaneDocument, pane: View) =
  ## Notify a document when it becomes active in a pane.
  if not document.isNil and not document.onActivate.isNil:
    document.onActivate(document, pane)

proc updatePresentation*(document: KosmoPaneDocument, pane: View) =
  ## Let a document apply the hosting pane's current presentation settings.
  if not document.isNil and not document.onPresentationChanged.isNil:
    document.onPresentationChanged(document, pane)

proc save*(document: KosmoPaneDocument): bool {.discardable.} =
  ## Save a document when it provides a save operation.
  if document.isNil or document.onSave.isNil:
    return
  document.onSave(document)

proc duplicate*(document: KosmoPaneDocument): KosmoPaneDocument =
  ## Create an independent instance suitable for display in another pane.
  if not document.isNil and not document.onDuplicate.isNil:
    result = document.onDuplicate(document)
