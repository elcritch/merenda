## Shared object layouts for documents, their controllers, and their defaults store.
import std/tables
from sigils/selectors import DynamicAgent
from ../../foundation/undomanagers import UndoManager
from ../responder/responderclasses import Responder
from ../view/viewclasses import View

type UserDefaults* = ref object of DynamicAgent
  xObjects: Table[string, DynamicAgent]

type ViewController* = ref object of Responder
  ## Owns view construction and lifecycle for a view subtree.
  ##
  ## `ViewController` is also a responder. Its owned view is routed to the
  ## controller first, then onward to the parent controller, superview, window, or
  ## existing next responder as appropriate. Subclass it when view construction or
  ## command behavior needs identity and lifecycle without baking that logic into a
  ## `View` subclass.
  xView: View
  xDelegate: DynamicAgent
  xRepresentedObject: DynamicAgent
  xParentViewController: ViewController
  xChildViewControllers: seq[ViewController]
  xUndoManager: UndoManager
  xViewVisible: bool
  xAppearing: bool
  xDisappearing: bool
  xTearingDown: bool

type WindowController* = ref object of Responder
  windowRef: Responder
  xViewController: ViewController
  xForwardedWindowDelegate: DynamicAgent
  xForwardedNextResponder: Responder
  xDelegate: DynamicAgent
  xDocumentDisplayName: string
  xWindowTitle: string
  xHasWindowTitle: bool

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
