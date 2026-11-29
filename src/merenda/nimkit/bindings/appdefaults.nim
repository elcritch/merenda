## Nim defaults for initializing consumer subclasses through the native library.
import merenda_nimkit_abi as abi
from merenda/foundation/urls import Url

proc initDocument*(document: Document, fileUrl = "", fileType = "", fileName = "") =
  abi.initDocument(document, fileUrl, fileType, fileName)

proc initDocument*(document: Document, fileUrl: Url, fileType = "", fileName = "") =
  abi.initDocument(document, fileUrl, fileType, fileName)

proc newDocument*(fileUrl = "", fileType = "", fileName = ""): Document =
  abi.newDocument(fileUrl, fileType, fileName)

proc newDocument*(fileUrl: Url, fileType = "", fileName = ""): Document =
  abi.newDocument(fileUrl, fileType, fileName)

proc initViewController*(controller: ViewController, view: View = nil) =
  abi.initViewController(controller, view)

proc newViewController*(view: View = nil): ViewController =
  abi.newViewController(view)

proc initWindowController*(controller: WindowController, window: Window = nil) =
  abi.initWindowController(controller, window)

proc newWindowController*(window: Window = nil): WindowController =
  abi.newWindowController(window)

proc initDocumentController*(controller: DocumentController, app: Application = nil) =
  abi.initDocumentController(controller, app)

proc newDocumentController*(app: Application = nil): DocumentController =
  abi.newDocumentController(app)
