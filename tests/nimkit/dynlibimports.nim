import std/unittest
import merenda/nimkit/[controls, view]

static:
  doAssert not declared(newApplication)
  doAssert not declared(newTextField)

suite "NimKit shared-library area imports":
  test "controls and views work together without importing the toolkit":
    let root = view.newView()
    let button = controls.newButton("Apply")
    root.addSubview(button)

    check button.superview == root
    check button.title == "Apply"
