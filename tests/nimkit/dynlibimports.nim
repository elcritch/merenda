import std/unittest
import pixie/common as pixels
import sigils/core
import merenda/nimkit/[containers, controls, drawing, view, viewgeometry]
from merenda/nimkit/core import rect, size

static:
  doAssert not declared(newApplication)
  doAssert not declared(newTextField)

type ExpansionObserver = ref object of Agent
  changes: seq[bool]

proc recordExpansion(observer: ExpansionObserver, expanded: bool) {.slot.} =
  observer.changes.add expanded

suite "NimKit shared-library area imports":
  test "controls and views work together without importing the toolkit":
    let root = view.newView()
    let button = controls.newButton("Apply")
    root.addSubview(button)

    check button.superview == root
    check button.title == "Apply"

  test "a date-time picker button can start without a selection":
    let button = controls.newDateTimePickerButton("At")
    check not button.hasSelectedDateTime()
    check button.title == "At · Any date and time"

  test "the container area exposes collapsible sections":
    let
      content = view.newView()
      section = containers.newCollapsibleSection("Options", content, expanded = false)
      observer = ExpansionObserver()

    check section.title == "Options"
    check section.contentView == content
    require not section.expanded
    section.connect(expandedDidChange, observer, recordExpansion)
    section.expanded = true
    check section.expanded
    check not section.header.isNil
    check observer.changes == @[true]

  test "the view area provides its client-side binding scope":
    let scope: BindingScope = view.newBindingScope()
    check scope.isActive()
    scope.dispose()
    check not scope.isActive()

  test "drawing queries and clears the library's image cache":
    let image = newImageResource(pixels.newImage(1, 1))
    image.preloadImage()
    defer:
      image.unpreloadImage()

    check drawing.hasImage(image.imageId())
    drawing.clearImageCache()
    check not drawing.hasImage(image.imageId())

  test "a custom container can lay out shared search controls":
    let
      root = view.newView()
      button = controls.newExpressionButton()
    root.addSubview(button)
    button.setFrameFromLayout(rect(0, 0, SearchBarHeight, SearchBarHeight))

    check button.title == ".*"
    check button.frame().size.height == SearchBarHeight
