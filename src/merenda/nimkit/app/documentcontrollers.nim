when defined(merendaNimkitDynlib):
  import sigils/[core, selectors]
  from ../responder/responders import Responder
  from ./documents import Document
else:
  import std/options

  import sigils/core

  import ../containers/documenttabs
  import ./notifications
  import ../core/objectvalues
  import ../core/selectors
  import ../responder/responders
  import ./application
  import ./documents except newDocument
  import ./panels
  import ./workspaces
  import ./windowcontrollers
  import ./windows

type
  DocumentCloseReviewAction* = enum
    dcraCancel
    dcraSave
    dcraDiscardChanges

  DocumentController* = ref object of Responder
    applicationRef: Responder
    xDocuments: seq[Document]
    xRecentDocumentUrls: seq[string]
    xMaximumRecentDocumentCount: Natural
    openPanelRef: Responder
    savePanelRef: Responder

const DefaultMaximumRecentDocumentCount* = 10

protocol DocumentControllerFactory {.selectorScope: protocol.}:
  method defaultDocumentType*(): string {.optional.}
  method makeUntitledDocument*(fileType: string): Document {.optional.}
  method makeDocumentForFileUrl*(
    fileUrl: string, fileType: string
  ): Document {.optional.}

protocol DocumentControllerReview {.selectorScope: protocol.}:
  method reviewUnsavedDocument*(
    document: Document
  ): DocumentCloseReviewAction {.optional.}

protocol DocumentControllerEvents:
  proc didCreateDocument*(controller: DocumentController, document: Document) {.signal.}

  proc didOpenDocument*(controller: DocumentController, document: Document) {.signal.}

  proc didReopenDocument*(controller: DocumentController, document: Document) {.signal.}

  proc didAddDocument*(controller: DocumentController, document: Document) {.signal.}

  proc didRemoveDocument*(controller: DocumentController, document: Document) {.signal.}

  proc didChangeRecentDocuments*(controller: DocumentController) {.signal.}

when not defined(merendaNimkitDynlib):
  include ./private/documentcontrollersimpl
