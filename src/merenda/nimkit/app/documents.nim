when defined(merendaNimkitDynlib):
  import sigils/[core, selectors]
  from ../responder/responders import Responder
  from ../../foundation/undomanagers import UndoManager
  from ./windowcontrollers import WindowController
  from ./userdefaults import UserDefaults
else:
  import std/[options, os]

  import sigils/core

  import ./notifications
  import ../core/selectors
  import ./undonotifications
  import ../../foundation/urls
  import ../responder/responders
  import ./userdefaults
  import ./application
  import ./viewcontrollers
  import ./windowcontrollers
  import ./windows

type Document* = ref object of Responder
  xDocumentIdentifier: string
  xFileUrl: string
  xFileName: string
  xHasFileName: bool
  xFileType: string
  xDisplayName: string
  xHasDisplayName: bool
  xDocumentEdited: bool
  xClosed: bool
  xUndoManager: UndoManager
  xDelegate: DynamicAgent
  xWindowControllers: seq[WindowController]
  xUserDefaults: UserDefaults

protocol DocumentFileProtocol {.selectorScope: protocol.}:
  method canReadType*(fileType: string): bool {.optional.}
  method canWriteType*(fileType: string): bool {.optional.}
  method readContents*(fileUrl: string, fileType: string): bool {.optional.}
  method writeContents*(fileUrl: string, fileType: string): bool {.optional.}

protocol DocumentWindowProtocol {.selectorScope: protocol.}:
  method makeWindowControllers*(): seq[WindowController] {.optional.}

protocol DocumentDelegate:
  method documentWillSave*(document: Document) {.optional.}
  method documentDidSave*(document: Document) {.optional.}
  method documentWillRevert*(document: Document) {.optional.}
  method documentDidRevert*(document: Document) {.optional.}
  method documentShouldClose*(document: Document): bool {.optional.}
  method documentWillClose*(document: Document) {.optional.}
  method documentDidClose*(document: Document) {.optional.}
  method documentDidChangeName*(document: Document) {.optional.}
  method documentDidChangeEdited*(document: Document) {.optional.}

protocol DocumentEvents:
  proc willSaveDocument*(document: Document, fileUrl: string) {.signal.}
  proc didSaveDocument*(document: Document, fileUrl: string) {.signal.}
  proc willRevertDocument*(document: Document, fileUrl: string) {.signal.}
  proc didRevertDocument*(document: Document, fileUrl: string) {.signal.}
  proc willCloseDocument*(document: Document) {.signal.}
  proc didCloseDocument*(document: Document) {.signal.}
  proc didChangeDisplayName*(document: Document, displayName: string) {.signal.}
  proc didChangeDocumentEdited*(document: Document, edited: bool) {.signal.}
  proc didAddWindowController*(
    document: Document, controller: WindowController
  ) {.signal.}

  proc didRemoveWindowController*(
    document: Document, controller: WindowController
  ) {.signal.}

when not defined(merendaNimkitDynlib):
  include ./private/documentsimpl
