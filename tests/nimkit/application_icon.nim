## Application icon behavior shared by the NimKit test runner.
import std/[base64, unittest]

import merenda/nimkit

when defined(macosx) and not defined(ios):
  import darwin/app_kit/[nsapplication, nsimage]
  import darwin/foundation/nsarray
  import darwin/objc/runtime

  proc dockImage(app: NSApplication): NSImage {.objc: "applicationIconImage".}
  proc representations(image: NSImage): NSArrayAbstract {.objc.}
  proc firstObject(items: NSArrayAbstract): NSImageRep {.objc.}

  proc dockBitmap(app: NSApplication): NSImageRep =
    # AppKit replaces the representation in the same NSImage.
    app.dockImage().representations().firstObject()

const TinyPng =
  "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAaElEQVR42mNgGGjA" &
  "CGOIyGn8vxRFvEapjhuMDAwMDEwwgUtRDAx6y0h3ARMyhxxDmNAFSDWECZsgKYYw" &
  "4ZIg1hAmfJLEGMJEyAZChjAR4098hjARG9q4DGEiJc6xGcJEasojN8XSDgAA/Fca" &
  "GFwb71YAAAAASUVORK5CYII="

proc testIcon(): ImageResource =
  newImageResourceFromData(decode(TinyPng), name = "application-icon-test")

suite "NimKit application icon":
  when defined(macosx) and not defined(ios):
    test "new windows keep the installed Dock image until the app changes its icon":
      let
        app = newApplication("Dock icon")
        first = newWindow("First")
        second = newWindow("Second")
      defer:
        app.icon = nil
        second.close()
        first.close()
      app.icon = testIcon()
      app.addWindow(first)
      first.ensureNativeWindow()
      require first.nativeReady()
      let
        cocoa = NSApplication.sharedApplication()
        installed = cocoa.dockBitmap().retain()
      require not installed.isNil
      defer:
        installed.release()
      app.addWindow(second)
      second.ensureNativeWindow()
      require second.nativeReady()
      check cocoa.dockBitmap() == installed
      # A new resource can reuse the same name.
      app.icon = testIcon()
      check cocoa.dockBitmap() != installed

  test "application icon propagates to existing and future windows":
    let
      app = newApplication("Icon Test")
      existingWindow = newWindow("Existing")
      futureWindow = newWindow("Future")
      icon = testIcon()

    app.addWindow(existingWindow)
    app.icon = icon
    app.addWindow(futureWindow)

    check app.icon == icon
    check existingWindow.icon == icon
    check futureWindow.icon == icon

  test "clearing the application icon clears registered windows":
    let
      app = newApplication("Icon Clear Test")
      window = newWindow("Window")

    app.icon = testIcon()
    app.addWindow(window)
    app.icon = nil

    check app.icon.isNil
    check window.icon.isNil
