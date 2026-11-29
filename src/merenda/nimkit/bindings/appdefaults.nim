## Nim defaults for initializing consumer subclasses through the native library.
import std/times
import ../app/animations
import merenda_nimkit_abi as abi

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

proc showWindow*(
    app: Application, window: Window, contentView: View, firstResponder: Responder = nil
): Window {.discardable.} =
  abi.showWindow(app, window, contentView, firstResponder)
