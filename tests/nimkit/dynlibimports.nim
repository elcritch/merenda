import std/unittest
import merenda/nimkit/[controls, view, viewgeometry]
from merenda/nimkit/core import rect, size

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

  test "the view area provides its client-side binding scope":
    let scope: BindingScope = view.newBindingScope()
    check scope.isActive()
    scope.dispose()
    check not scope.isActive()

  test "a custom container can lay out shared search controls":
    let
      root = view.newView()
      button = controls.newExpressionButton()
    root.addSubview(button)
    button.setFrameFromLayout(rect(0, 0, SearchBarHeight, SearchBarHeight))

    check button.title == ".*"
    check button.frame().size.height == SearchBarHeight
