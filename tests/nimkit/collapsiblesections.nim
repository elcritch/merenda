import std/[times, unittest]

import sigils/core
import sigils/selectors

import merenda/foundation/backrefs
import merenda/nimkit

type
  FixedContent = ref object of View
    size: Size

  Listener = ref object of DynamicAgent
    changes: seq[bool]

protocol FixedContentLayout of ViewLayoutProtocol:
  method layoutIntrinsicContentSize(view: FixedContent): IntrinsicSize =
    initIntrinsicSize(view.size)

proc noteChange(listener: Listener, expanded: bool) {.slot.} =
  listener.changes.add expanded

proc newFixedContent(width, height: float32): FixedContent =
  result = FixedContent(size: initSize(width, height))
  initViewFields(result, rect(0, 0, width, height))
  discard result.withProtocol(FixedContentLayout)

proc height(section: CollapsibleSection): float32 =
  section.sizeThatFits().height

proc ms(value: int): Duration =
  initDuration(milliseconds = value)

suite "NimKit collapsible sections":
  setup:
    let
      window = newWindow("Collapsible", frame = rect(0, 0, 240, 300))
      stack = newStackView(laVertical, frame = rect(0, 0, 240, 300))
      field = newTextField("Rate")
      content = newStackView(laVertical)
      section = newCollapsibleSection("Rays", content)
      below = newButton("Below")
    stack.distribution = svdNatural
    content.addArrangedSubview(field, newFixedContent(80, 60))
    stack.addArrangedSubview(section, below)
    window.setContentView(stack)

  test "opening animates the height of the section and the views below it":
    section.setExpanded(false, animated = false)
    window.contentView.layoutSubtreeIfNeeded()
    let
      closed = section.height
      closedBelow = below.frame.minY
      closedWidth = section.sizeThatFits().width
    check section.header.frame.size.height == closed
    check content.isHiddenOrHasHiddenAncestor()

    section.expanded = true
    check section.expanded
    check section.height == closed
    discard window.animationScheduler().tick(100.ms)
    window.contentView.layoutSubtreeIfNeeded()
    let halfway = section.height
    check halfway > closed
    check below.frame.minY > closedBelow
    # Content is revealed at full height instead of being squeezed.
    check content.frame.size.height > content.superview.frame.size.height
    check content.superview.clipsToBounds

    discard window.animationScheduler().tick(200.ms)
    window.contentView.layoutSubtreeIfNeeded()
    check section.height > halfway
    check section.sizeThatFits().width == closedWidth
    check content.frame.size.height == content.superview.frame.size.height

  test "reversing part way continues from the shown height":
    section.expanded = false
    discard window.animationScheduler().tick(40.ms)
    let partial = section.height
    section.expanded = true
    check section.height == partial
    discard window.animationScheduler().tick(200.ms)
    check section.height > partial
    check window.animationScheduler().tick(200.ms) == 0

  test "the scheduler releases a section when its animation finishes or is cleared":
    let scheduler = window.animationScheduler()
    for finish in [true, false]:
      var observed: BackRef[View]
      block:
        let temporary = newCollapsibleSection("Temporary", newFixedContent(80, 60))
        observed.target = View(temporary)
        stack.addArrangedSubview(temporary)
        temporary.expanded = false
        temporary.removeFromSuperview()
      check not observed.isNil
      if finish:
        discard scheduler.tick(200.ms)
      else:
        scheduler.clearAnimations()
      check observed.isNil

  test "clicks and keys on the header toggle it and report each change":
    let listener = Listener()
    section.connect(expandedDidChange, listener, noteChange)
    window.contentView.layoutSubtreeIfNeeded()
    let point = section.header.rectToWindow(section.header.bounds).origin
    let title = initPoint(point.x + 30, point.y + 8)
    check window.mouseDownAt(title)
    check section.expanded
    check window.mouseUpAt(title)
    check not section.expanded

    check window.makeFirstResponder(section.header)
    for key in [keySpace, keyEnter]:
      check window.dispatchKeyDown(KeyEvent(key: key, keyCode: key.ord))
    check listener.changes == @[false, true, false]

    section.header.enabled = false
    discard window.mouseDownAt(title)
    discard window.mouseUpAt(title)
    check not section.expanded

  test "closing moves focus out of the folded content":
    check window.makeFirstResponder(field)
    section.expanded = false
    check window.firstResponder == Responder(section.header)
    # Hidden controls stay out of the tab order.
    window.selectNextKeyView()
    discard window.animationScheduler().tick(200.ms)
    check window.firstResponder != Responder(field)

  test "a section can fill the space its container gives it":
    stack.fillAvailableSpace(section)
    window.contentView.layoutSubtreeIfNeeded()
    let filled = section.frame.size.height
    check filled > section.height
    check content.superview.frame.maxY > filled - 20

  test "accessibility describes the header and hides folded content":
    let header = section.header
    check header.accessibilityRole == arDisclosureButton
    check header.accessibilityLabel == "Rays"
    check header.accessibilityValue == "expanded"
    check section.accessibilityChildren().len > 1
    check header.accessibilityPerformAction(AccessibilityActionCollapse)
    check header.accessibilityValue == "collapsed"
    check not header.accessibilityPerformAction(AccessibilityActionCollapse)
    check section.accessibilityChildren() == @[View(header)]
