## Nim defaults for initializing consumer subclasses through the native library.
import std/times
import ../app/animations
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

proc newAnimation*(
    duration = initDuration(milliseconds = 250), loopCount = 1, direction = adForward
): Animation =
  abi.newAnimation(duration, loopCount, direction)

proc stopAnimation*(
    app: Application, animation: Animation, finished = false
): bool {.discardable.} =
  abi.stopAnimation(app, animation, finished)

proc newFrameAnimation*(
    view: View,
    toFrame: Rect,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[Rect] =
  abi.newFrameAnimation(view, toFrame, duration, timing)

proc newFrameAnimation*(
    view: View,
    fromFrame, toFrame: Rect,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[Rect] =
  abi.newFrameAnimation(view, fromFrame, toFrame, duration, timing)

proc newAlphaValueAnimation*(
    view: View,
    toAlphaValue: float32,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[float32] =
  abi.newAlphaValueAnimation(view, toAlphaValue, duration, timing)

proc newAlphaValueAnimation*(
    view: View,
    fromAlphaValue, toAlphaValue: float32,
    duration = initDuration(milliseconds = 250),
    timing = linearTiming(),
): PropertyAnimation[float32] =
  abi.newAlphaValueAnimation(view, fromAlphaValue, toAlphaValue, duration, timing)

include ../app/private/animationgroup

proc showWindow*(
    app: Application, window: Window, contentView: View, firstResponder: Responder = nil
): Window {.discardable.} =
  abi.showWindow(app, window, contentView, firstResponder)
