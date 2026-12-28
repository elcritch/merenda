import std/unittest
import figdraw/windowing/siwinshim
import nimkit/app

static:
  doAssert not declared(newButton)

suite "NimKit shared-library application import":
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
    application.addWindow(window)
    window.orderFront()
    require application.runForFrames(1) == 1
    let native: siwinshim.Window = window.nativeWindowOrNil()
    require not native.isNil
    when defined(macosx):
      check not siwinshim.WindowCocoa(native).nativeWindowHandle().isNil
    siwinshim.close(native)
    check window.isClosed
