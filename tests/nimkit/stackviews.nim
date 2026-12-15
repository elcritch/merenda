import std/[strutils, unittest]

import sigils/core

when defined(merendaPersistentLayout):
  from pkg/kiwiberry import sameVariable

import merenda/nimkit
import ./fixtures/vieworder

type
  FixedIntrinsicView = ref object of View
    naturalSize: Size
    measurements: int

  CheckBoxRowView = ref object of View
    checkBox: Button

  GeometryCounter = ref object of Agent
    changes: int

proc countGeometry(counter: GeometryCounter) {.slot.} =
  inc counter.changes

protocol FixedIntrinsicLayout of ViewLayoutProtocol:
  method layoutIntrinsicContentSize(view: FixedIntrinsicView): IntrinsicSize =
    inc view.measurements
    initIntrinsicSize(view.naturalSize)

proc newFixedIntrinsicView(width, height: float32): FixedIntrinsicView =
  result = FixedIntrinsicView()
  initViewFields(result, rect(0.0, 0.0, width, height))
  result.naturalSize = initSize(width, height)
  result.autoresizingMaskConstraints = false
  discard result.withProtocol(FixedIntrinsicLayout)

protocol CheckBoxRowLayout of ViewLayoutProtocol:
  method layoutIntrinsicContentSize(row: CheckBoxRowView): IntrinsicSize =
    let size = row.checkBox.sizeThatFits()
    initIntrinsicSize(size.width, max(size.height, 24.0'f32))

  method layoutSubviews(row: CheckBoxRowView) =
    row.checkBox.frame = row.bounds()

proc newCheckBoxRow(title: string): CheckBoxRowView =
  result = CheckBoxRowView(checkBox: newCheckBox(title))
  initViewFields(result)
  result.setHuggingPriority(LayoutPriorityRequired, laVertical)
  result.setCompressionPriority(LayoutPriorityRequired, laVertical)
  discard result.withProtocol(CheckBoxRowLayout)
  result.addSubview(result.checkBox)

suite "nimkit stack views":
  test "the solver keeps the frames a stack view assigns":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 300, 200))
      child = newFixedIntrinsicView(80, 20)
      counter = GeometryCounter()
    stack.alignment = svaFill
    stack.addArrangedSubview(child)
    stack.layoutSubtreeIfNeeded()
    check child.frame.size.width == 300
    child.connect(geometryDidChange, counter, countGeometry)

    # A new solve used to size the child to its intrinsic width before the
    # stack stretched it again, moving it twice on every pass.
    child.invalidateIntrinsicContentSize()
    stack.layoutSubtreeIfNeeded()
    check child.frame.size.width == 300
    check counter.changes == 0

    child.frame = rect(0, 0, 50, 20)
    stack.layoutSubtreeIfNeeded()
    check child.frame.size.width == 300

  test "an unarranged child returns to intrinsic sizing while still attached":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 300, 200))
      child = newFixedIntrinsicView(80, 20)
    stack.addArrangedSubview(child)
    stack.layoutSubtreeIfNeeded()
    require child.frame.size.width == 300

    stack.removeArrangedSubview(child)
    child.naturalSize = initSize(110, 20)
    child.invalidateIntrinsicContentSize()
    stack.layoutSubtreeIfNeeded()
    check child.superview() == stack
    check child.frame.size.width == 110

  when defined(merendaPersistentLayout):
    test "the retained solver respects and reuses container-owned frames":
      let
        stack = newStackView(laVertical, frame = rect(0, 0, 300, 200))
        child = newFixedIntrinsicView(80, 20)
        counter = GeometryCounter()
      stack{vpPersistentLayout} = true
      stack.addArrangedSubview(child)
      stack.layoutSubtreeIfNeeded()
      require child.frame.size.width == 300
      child.connect(geometryDidChange, counter, countGeometry)

      child.invalidateIntrinsicContentSize()
      stack.layoutSubtreeIfNeeded()
      require stack.xPersistentLayout.valid
      let saved = stack.xPersistentLayout.items[0].left

      child.invalidateIntrinsicContentSize()
      stack.layoutSubtreeIfNeeded()
      require stack.xPersistentLayout.valid
      check stack.xPersistentLayout.items[0].left.sameVariable(saved)
      check child.frame.size.width == 300
      check counter.changes == 0

  test "inserting and reordering arranged fields keeps Tab order and focus":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 420, 180))
      window = newWindow("Stack keyboard order", frame = stack.frame())
      first = newTextField("first")
      middle = newTextField("middle")
      last = newTextField("last")
      decoration = newView()
      tab = KeyEvent(key: keyTab, keyCode: keyTab.ord)
    defer:
      window.close()
    stack.addArrangedSubview(first)
    stack.addSubview(decoration)
    stack.addArrangedSubview(last)
    stack.insertArrangedSubview(middle, 1)
    check sameViews(stack.subviews(), first, decoration, middle, last)
    window.setContentView(stack)
    require window.makeFirstResponder(first)
    require window.dispatchKeyDown(tab)
    check window.fieldEditorClient() == middle
    let editor = window.firstResponder()
    stack.insertArrangedSubview(last, 0)
    check sameViews(stack.subviews(), last, decoration, first, middle)
    check window.firstResponder() == editor
    check window.fieldEditorClient() == middle
    require window.dispatchKeyDown(tab)
    check window.fieldEditorClient() == last
    require window.dispatchKeyDown(tab)
    check window.fieldEditorClient() == first

  test "frame assignments in row layout settle after resizing and reordering":
    let
      root = newView(frame = rect(0, 0, 420, 421))
      stack = newStackView(laVertical)
      first = newCheckBoxRow("Write release notes")
      second = newCheckBoxRow("Tag v0.4.0")
      third = newCheckBoxRow("Try the demo")

    stack.addArrangedSubview(first, second, third)
    root.addSubview(stack)
    stack.pinEdges(
      toGuide = root.contentLayoutGuide(insets(28.0, 28.0, 0.0, 28.0)),
      edges = {leLeft, leTop, leRight},
    )

    template checkSettled() =
      root.layoutSubtreeIfNeeded()
      check root.layoutFeedbackCycles() == 0
      check not root.layoutFeedbackBlocked()
      for child in stack.arrangedSubviews:
        let row = CheckBoxRowView(child)
        check row.frame.size.width == root.bounds.size.width - 56.0'f32
        check row.checkBox.frame == row.bounds
      root.finishDisplaySubtree()
      check not root.needsDisplayUpdateInSubtree()
      let generation = root.layoutGeneration()
      root.layoutSubtreeIfNeeded()
      check root.layoutGeneration() == generation

    checkSettled()
    root.frame = rect(0, 0, 520, 421)
    checkSettled()
    stack.insertArrangedSubview(first, 2)
    checkSettled()
    check first.frame.origin.y > third.frame.origin.y
    second.removeFromSuperview()
    checkSettled()

  test "horizontal stack intrinsic size sums widths and spacing with insets":
    let
      stack = newStackView(laHorizontal, frame = rect(0, 0, 1, 1))
      first = newFixedIntrinsicView(40, 20)
      second = newFixedIntrinsicView(30, 32)
      third = newFixedIntrinsicView(10, 12)

    stack.spacing = 6.0
    stack.edgeInsets = insets(2.0, 3.0, 4.0, 5.0)
    stack.addArrangedSubview(first, second, third)

    check sameViews(stack.arrangedSubviews, first, second, third)
    check stack.intrinsicContentSize() == initIntrinsicSize(100.0, 38.0)

    stack.sizeToFit()
    stack.layoutSubtreeIfNeeded()

    check stack.frame().size == initSize(100.0, 38.0)
    check first.frame() == rect(3.0, 2.0, 40.0, 32.0)
    check second.frame() == rect(49.0, 2.0, 30.0, 32.0)
    check third.frame() == rect(85.0, 2.0, 10.0, 32.0)

  test "vertical stack intrinsic size sums heights and spacing with insets":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 1, 1))
      first = newFixedIntrinsicView(40, 20)
      second = newFixedIntrinsicView(30, 32)

    stack.spacing = 5.0
    stack.edgeInsets = insets(1.0, 2.0, 3.0, 4.0)
    stack.addArrangedSubview(first)
    stack.addArrangedSubview(second)

    check stack.intrinsicContentSize() == initIntrinsicSize(46.0, 61.0)

    stack.sizeToFit()
    stack.layoutSubtreeIfNeeded()

    check first.frame() == rect(2.0, 1.0, 40.0, 20.0)
    check second.frame() == rect(2.0, 26.0, 40.0, 32.0)

  test "stack arrangement measures each visible child once":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 100, 60))
      first = newFixedIntrinsicView(20, 10)
      second = newFixedIntrinsicView(30, 15)
      hidden = newFixedIntrinsicView(40, 25)
    stack.distribution = svdNatural
    stack.spacing = 0
    stack.alignment = svaLeading
    stack.addArrangedSubview(first)
    stack.addArrangedSubview(second)
    stack.addArrangedSubview(hidden)
    hidden.hidden = true
    first.measurements = 0
    second.measurements = 0
    hidden.measurements = 0
    discard stack.sendLocalIfHandled(layoutSubviews())
    check first.measurements == 1
    check second.measurements == 1
    check hidden.measurements == 0
    check first.frame() == rect(0, 0, 20, 10)
    check second.frame() == rect(0, 10, 30, 15)

  test "opted-in intrinsic measurement is reused until geometry invalidates it":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 100, 60))
      child = newFixedIntrinsicView(20, 10)
    stack.distribution = svdNatural
    stack.spacing = 0
    stack.alignment = svaLeading
    stack.addArrangedSubview(child)
    child{vpCacheIntrinsicSize} = true
    child.measurements = 0
    check stack.intrinsicContentSize() == initIntrinsicSize(20, 10)
    check child.measurements == 1
    discard stack.sendLocalIfHandled(layoutSubviews())
    check child.measurements == 1
    check child.frame() == rect(0, 0, 20, 10)
    child.naturalSize = initSize(30, 15)
    child.invalidateIntrinsicContentSize()
    discard stack.sendLocalIfHandled(layoutSubviews())
    check child.measurements == 2
    check child.frame() == rect(0, 0, 30, 15)

  test "cross-axis alignment can fill center and trail":
    let
      stack = newStackView(laHorizontal, frame = rect(0, 0, 120, 50))
      fillChild = newFixedIntrinsicView(20, 10)
      centeredChild = newFixedIntrinsicView(20, 10)
      trailingChild = newFixedIntrinsicView(20, 10)

    stack.spacing = 0.0
    stack.addArrangedSubview(fillChild)
    stack.layoutSubtreeIfNeeded()
    check fillChild.frame() == rect(0.0, 0.0, 120.0, 50.0)

    stack.removeArrangedSubview(fillChild)
    fillChild.removeFromSuperview()
    stack.alignment = svaCenter
    stack.addArrangedSubview(centeredChild)
    stack.layoutSubtreeIfNeeded()
    check centeredChild.frame() == rect(0.0, 20.0, 120.0, 10.0)

    stack.removeArrangedSubview(centeredChild)
    centeredChild.removeFromSuperview()
    stack.alignment = svaTrailing
    stack.addArrangedSubview(trailingChild)
    stack.layoutSubtreeIfNeeded()
    check trailingChild.frame() == rect(0.0, 40.0, 120.0, 10.0)

  test "fill equally distribution divides the main axis":
    let
      stack = newStackView(laHorizontal, frame = rect(0, 0, 122, 24))
      first = newFixedIntrinsicView(10, 10)
      second = newFixedIntrinsicView(30, 10)

    stack.spacing = 2.0
    stack.distribution = svdFillEqually
    stack.addArrangedSubview(first)
    stack.addArrangedSubview(second)
    stack.layoutSubtreeIfNeeded()

    check first.frame() == rect(0.0, 0.0, 60.0, 24.0)
    check second.frame() == rect(62.0, 0.0, 60.0, 24.0)

  test "natural distribution leaves surplus as trailing slack":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 80, 100))
      first = newFixedIntrinsicView(40, 20)
      second = newFixedIntrinsicView(40, 10)

    stack.distribution = svdNatural
    stack.addArrangedSubview(first, second)
    stack.layoutSubtreeIfNeeded()

    check first.frame() == rect(0.0, 0.0, 80.0, 20.0)
    check second.frame() == rect(0.0, 28.0, 80.0, 10.0)

  test "fill available width overrides cross alignment without changing height":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 120, 80))
      child = newFixedIntrinsicView(40, 20)

    stack.alignment = svaCenter
    stack.distribution = svdNatural
    stack.fillAvailableWidth(child)
    stack.layoutSubtreeIfNeeded()

    check sameViews(stack.arrangedSubviews, child)
    check stack.arrangedSubviewSizingPolicy(child) == svspFillAvailableWidth
    check child.frame() == rect(0.0, 0.0, 120.0, 20.0)

  test "fill available space absorbs the remaining stack area":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 120, 100))
      title = newFixedIntrinsicView(40, 20)
      content = newFixedIntrinsicView(40, 10)

    stack.spacing = 8.0
    stack.alignment = svaCenter
    stack.distribution = svdNatural
    title.setHuggingPriority(LayoutPriorityRequired, laVertical)
    content.setHuggingPriority(LayoutPriorityRequired, laVertical)
    title.setCompressionPriority(LayoutPriorityRequired, laVertical)
    content.setCompressionPriority(LayoutPriorityRequired, laVertical)
    stack.addArrangedSubview(title)
    stack.fillAvailableSpace(content)
    stack.layoutSubtreeIfNeeded()

    check stack.arrangedSubviewSizingPolicy(content) == svspFillAvailableSpace
    check title.frame() == rect(40.0, 0.0, 40.0, 20.0)
    check content.frame() == rect(0.0, 28.0, 120.0, 72.0)

  test "mixed arranged subviews preserve order and apply per-view sizing":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 120, 100))
      title = newFixedIntrinsicView(40, 20)
      content = newFixedIntrinsicView(40, 10)
      footer = newFixedIntrinsicView(40, 10)

    stack.spacing = 8.0
    stack.alignment = svaCenter
    stack.addArrangedSubview(title, (content, svspFillAvailableSpace), footer)
    stack.layoutSubtreeIfNeeded()

    check sameViews(stack.arrangedSubviews, title, content, footer)
    check stack.arrangedSubviewSizingPolicy(title) == svspAutomatic
    check stack.arrangedSubviewSizingPolicy(content) == svspFillAvailableSpace
    check stack.arrangedSubviewSizingPolicy(footer) == svspAutomatic
    check title.frame == rect(40, 0, 40, 20)
    check content.frame == rect(0, 28, 120, 54)
    check footer.frame == rect(40, 90, 40, 10)

  test "mixed arranged subview arguments evaluate once and skip nil views":
    let stack = newStackView(laVertical)
    var evaluations: seq[string]

    proc target(): StackView =
      evaluations.add "stack"
      stack

    proc child(name: string): View =
      evaluations.add name
      newView()

    target().addArrangedSubview(
      child("first"),
      nil,
      (child("filled"), svspFillAvailableSpace),
      (nil, svspFillAvailableWidth),
      child("last"),
    )

    check evaluations == @["stack", "first", "filled", "last"]
    check stack.arrangedSubviews.len == 3
    check stack.arrangedSubviewSizingPolicy(stack.arrangedSubviews[1]) ==
      svspFillAvailableSpace

    # The existing collection and explicit-policy overloads stay usable.
    let
      plain = newView()
      explicit = newView()
    stack.addArrangedSubview(@[plain])
    stack.addArrangedSubview(explicit, svspFillAvailableWidth)
    check stack.arrangedSubviews[^2] == plain
    check stack.arrangedSubviews[^1] == explicit
    check stack.arrangedSubviewSizingPolicy(explicit) == svspFillAvailableWidth

  test "batch order preserves unarranged slots and remaining sizing policies":
    let
      stack = newStackView(laVertical)
      a = newView()
      decoration = newView()
      b = newView()
      c = newView()
    stack.addArrangedSubview(a, svspFillAvailableWidth)
    stack.addSubview(decoration)
    stack.addArrangedSubview(b, svspFillAvailableSpace)
    stack.addArrangedSubview(c)
    c.hidden = true

    stack.arrangeSubviewPrefix(
      [
        ArrangedSubview(view: c, sizingPolicy: svspFillAvailableWidth),
        ArrangedSubview(view: a, sizingPolicy: svspAutomatic),
      ]
    )

    check sameViews(stack.arrangedSubviews, c, a, b)
    check sameViews(stack.subviews(), c, decoration, a, b)
    check stack.arrangedSubviewSizingPolicy(c) == svspFillAvailableWidth
    check stack.arrangedSubviewSizingPolicy(a) == svspAutomatic
    check stack.arrangedSubviewSizingPolicy(b) == svspFillAvailableSpace
    check a.superview == stack
    check b.superview == stack
    check c.superview == stack
    stack.needsLayout = false
    stack.arrangeSubviewPrefix(
      [
        ArrangedSubview(view: c, sizingPolicy: svspFillAvailableWidth),
        ArrangedSubview(view: a, sizingPolicy: svspAutomatic),
      ]
    )
    check not stack.needsLayout
    stack.arrangeSubviewPrefix(
      [
        ArrangedSubview(view: c, sizingPolicy: svspAutomatic),
        ArrangedSubview(view: a, sizingPolicy: svspAutomatic),
      ]
    )
    check stack.needsLayout

    expect ValueError:
      stack.arrangeSubviewPrefix([ArrangedSubview(view: a), ArrangedSubview(view: a)])
    check sameViews(stack.arrangedSubviews, c, a, b)
    let newcomer = newView()
    stack.arrangeSubviewPrefix([ArrangedSubview(view: newcomer)])
    check sameViews(stack.arrangedSubviews, newcomer, c, a, b)
    check newcomer.superview == stack
    check sameViews(stack.subviews(), newcomer, decoration, c, a, b)

  test "equal spacing distribution keeps natural sizes and expands gaps":
    let
      stack = newStackView(laHorizontal, frame = rect(0, 0, 100, 24))
      first = newFixedIntrinsicView(10, 10)
      second = newFixedIntrinsicView(20, 10)
      third = newFixedIntrinsicView(30, 10)

    stack.spacing = 5.0
    stack.distribution = svdEqualSpacing
    stack.addArrangedSubview(first, second, third)
    stack.layoutSubtreeIfNeeded()

    check first.frame() == rect(0.0, 0.0, 10.0, 24.0)
    check second.frame() == rect(30.0, 0.0, 20.0, 24.0)
    check third.frame() == rect(70.0, 0.0, 30.0, 24.0)

  test "fill distribution expands lower hugging priority views first":
    let
      stack = newStackView(laHorizontal, frame = rect(0, 0, 130, 20))
      field = newFixedIntrinsicView(40, 10)
      label = newFixedIntrinsicView(40, 10)

    stack.spacing = 10.0
    field.huggingPriority[dcol] = LayoutPriorityLow
    label.huggingPriority[dcol] = LayoutPriorityHigh
    stack.addArrangedSubview(field)
    stack.addArrangedSubview(label)
    stack.layoutSubtreeIfNeeded()

    check field.frame() == rect(0.0, 0.0, 80.0, 20.0)
    check label.frame() == rect(90.0, 0.0, 40.0, 20.0)

  test "fill distribution leaves required hugging views at natural size":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 80, 80))
      first = newFixedIntrinsicView(40, 20)
      second = newFixedIntrinsicView(40, 10)

    first.huggingPriority[drow] = LayoutPriorityRequired
    second.huggingPriority[drow] = LayoutPriorityRequired
    stack.addArrangedSubview(first, second)
    stack.layoutSubtreeIfNeeded()

    check first.frame() == rect(0.0, 0.0, 80.0, 20.0)
    check second.frame() == rect(0.0, 28.0, 80.0, 10.0)

  test "flexible spacers absorb extra stack space":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 80, 100))
      first = newFixedIntrinsicView(40, 20)
      second = newFixedIntrinsicView(40, 10)

    first.huggingPriority[drow] = LayoutPriorityRequired
    second.huggingPriority[drow] = LayoutPriorityRequired
    stack.addArrangedSubview(first, second)
    let spacer = stack.addFlexibleSpacer()
    stack.layoutSubtreeIfNeeded()

    check first.frame() == rect(0.0, 0.0, 80.0, 20.0)
    check second.frame() == rect(0.0, 28.0, 80.0, 10.0)
    check spacer.frame() == rect(0.0, 46.0, 80.0, 54.0)

  test "flexible spacer can be added inline with arranged subviews":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 80, 100))
      first = newFixedIntrinsicView(40, 20)
      second = newFixedIntrinsicView(40, 10)
      spacer = flexibleSpacer()

    first.huggingPriority[drow] = LayoutPriorityRequired
    second.huggingPriority[drow] = LayoutPriorityRequired
    stack.addArrangedSubview(first, spacer, second)
    stack.layoutSubtreeIfNeeded()

    check sameViews(stack.arrangedSubviews, first, spacer, second)
    check first.frame() == rect(0.0, 0.0, 80.0, 20.0)
    check spacer.frame() == rect(0.0, 28.0, 80.0, 54.0)
    check second.frame() == rect(0.0, 90.0, 80.0, 10.0)

  test "arranged subview content changes invalidate stack and parent lazily":
    let
      root = newView(frame = rect(0, 0, 300, 120))
      stack = newStackView(laHorizontal, frame = rect(10, 10, 1, 1))
      button = newButton("Go", frame = rect(0, 0, 20, 20))

    root.addSubview(stack)
    stack.addArrangedSubview(button)
    stack.sizeToFit()
    root.layoutSubtreeIfNeeded()
    root.needsLayout = false
    stack.needsLayout = false
    button.needsLayout = false

    let oldFrame = stack.frame()
    button.title = "A much longer title"

    check stack.frame() == oldFrame
    check root.needsLayout
    check stack.needsLayout
    check button.needsLayout

    stack.sizeToFit()
    root.layoutSubtreeIfNeeded()
    check stack.frame().size.width > oldFrame.size.width

  test "stack participates in solver constraint layout":
    let
      root = newView(frame = rect(0, 0, 300, 100))
      stack = newStackView(laHorizontal, frame = rect(0, 0, 1, 1))
      first = newFixedIntrinsicView(40, 20)
      second = newFixedIntrinsicView(30, 20)
      left = newLayoutConstraint(stack, atLeft, lrEqual, root, atLeft, constant = 20)
      right =
        newLayoutConstraint(stack, atRight, lrEqual, root, atRight, constant = -30)
      top = newLayoutConstraint(stack, atTop, lrEqual, root, atTop, constant = 10)
      height = newLayoutConstraint(stack, atHeight, constant = 40)

    stack.autoresizingMaskConstraints = false
    stack.spacing = 10.0
    root.addSubview(stack)
    stack.addArrangedSubview(first)
    stack.addArrangedSubview(second)
    activateConstraints([left, right, top, height])
    root.layoutSubtreeIfNeeded()

    check stack.frame() == rect(20.0, 10.0, 250.0, 40.0)
    check first.frame() == rect(0.0, 0.0, 125.0, 40.0)
    check second.frame() == rect(135.0, 0.0, 115.0, 40.0)

  test "top pinned stack with real controls resolves intrinsic height":
    let
      root = newView(frame = rect(0, 0, 720, 360))
      stack = newStackView(laVertical)
      title = newTitleLabel("Hello from KNutella/nimkit")
      subtitle = newLabel("Pure Nim responder/action dispatch with plain widget state")
      status = newStatusLabel("Button state: Off (click to cycle)")
      button = newButton("Cycle State (Off)")

    stack.spacing = 12.0
    stack.alignment = svaFill
    stack.addArrangedSubview(title, subtitle, status, button)
    root.addSubview(stack)
    stack.pinEdges(
      toGuide = root.contentLayoutGuide(insets(28.0, 28.0, 0.0, 28.0)),
      edges = {leLeft, leTop, leRight},
    )

    root.layoutSubtreeIfNeeded()

    check stack.frame().origin == initPoint(28.0, 28.0)
    check stack.frame().size.width == 664.0
    check stack.frame().size.height > 0.0
    check button.frame().size.height > 0.0

  test "plain arranged views use their own fallback size":
    let
      stack = newStackView(laVertical, frame = rect(0, 0, 240, 120))
      stage = newView(frame = rect(0.0, 0.0, 180.0, 50.0))
      buttonRow = newStackView(laHorizontal)

    buttonRow.distribution = svdFillEqually
    buttonRow.addArrangedSubview(newButton("One"), newButton("Two"))
    stack.addArrangedSubview(stage, buttonRow)

    let intrinsic = stack.intrinsicContentSize()
    check intrinsic.hasWidth
    check intrinsic.hasHeight
    check intrinsic.width >= 180.0
    check intrinsic.height > 50.0

    stack.layoutSubtreeIfNeeded()
    check stage.frame().size.height > 0.0
    check buttonRow.frame().size.height > 0.0

  test "stacks give wrapping labels the height of their lines at the width they get":
    let
      title = newLabel("word ".repeat(40).strip())
      footer = newLabel("footer")
      row = newStackView(laHorizontal)
      stack = newStackView(laVertical, frame = rect(0, 0, 160, 600))
      oneLine = newLabel("word").sizeThatFits().height
    title.wraps = true
    row.alignment = svaLeading
    row.addArrangedSubview(newLabel("1."))
    row.addArrangedSubview(title, svspFillAvailableWidth)
    stack.alignment = svaLeading
    stack.distribution = svdNatural
    stack.addArrangedSubview(row, footer)
    stack.layoutSubtreeIfNeeded()

    check title.frame().size.height > oneLine * 2.0
    check row.frame().size.height == title.frame().size.height
    check footer.frame().origin.y >= row.frame().maxY
    # Narrower stacks need more lines, so they are taller.
    let
      narrow = stack.sizeThatFits(initFittingSize(width = 160)).height
      wide = stack.sizeThatFits(initFittingSize(width = 600)).height
    check narrow > wide
    check wide > oneLine

  test "removing a subview removes it from arranged layout":
    let
      stack = newStackView(laHorizontal, frame = rect(0, 0, 100, 20))
      first = newFixedIntrinsicView(20, 10)
      second = newFixedIntrinsicView(20, 10)

    stack.addArrangedSubview(first)
    stack.addArrangedSubview(second)
    first.removeFromSuperview()

    check sameViews(stack.arrangedSubviews, second)

    stack.layoutSubtreeIfNeeded()
    check second.frame() == rect(0.0, 0.0, 100.0, 20.0)
