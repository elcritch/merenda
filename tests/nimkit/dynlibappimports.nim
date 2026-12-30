import std/unittest
when defined(posix):
  import std/[os, tempfiles]
  from std/posix import access, F_OK
import figdraw/windowing/siwinshim
import nimkit/app
from nimkit/view import newView

static:
  doAssert not declared(newButton)

suite "NimKit shared-library application import":
  test "zero shared frame cadence raises a recoverable error":
    expect ValueError:
      discard sharedFrameCadence(0)
    check sharedFrameCadence().sharedFrameStride == 1

  test "nimkit/app creates applications and windows on its own":
    let
      application = newApplication("Area import")
      window = newWindow("App only")

    check application.applicationName == "Area import"
    check window.title == "App only"

  test "the native window handle works with Siwin":
    let
      application = newApplication("Native handle")
      window = newWindow("Native window")
    defer:
      window.close()

    check window.nativeWindowOrNil().isNil
    window.setContentView(newView())
    application.addWindow(window)
    window.orderFront()
    require application.runForFrames(1) == 1
    let native: siwinshim.Window = window.nativeWindowOrNil()
    require not native.isNil
    when defined(macosx):
      let handle = window.nativeWindowHandleOrNil()
      check not handle.isNil
      check handle == siwinshim.WindowCocoa(native).nativeWindowHandle()
    window.closeNativeWindow()
    check window.isClosed

  when defined(posix):
    test "development control can be started and stopped by a shared client":
      let
        application = newApplication("Control probe")
        directory = createTempDir("nk-", "", "/tmp")
        path = directory / "control.sock"
      defer:
        application.stopDevControl()
        removeDir(directory)
      application.startDevControl(DevControlOptions(socketPath: path))
      check access(path.cstring, F_OK) == 0
      expect ValueError:
        application.startDevControl()
      application.stopDevControl()
      check access(path.cstring, F_OK) != 0
