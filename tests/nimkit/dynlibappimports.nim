import std/unittest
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
