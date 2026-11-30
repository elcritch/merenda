import std/unittest
import sigils/[core, selectors]
import merenda/nimkit

type ChangeObserver = ref object of Agent
  sender: DynamicAgent
  calls: int

proc recordChange(observer: ChangeObserver, sender: DynamicAgent) {.slot.} =
  observer.sender = sender
  inc observer.calls

suite "NimKit shared-library protocols":
  test "projected widget properties dispatch to the native implementation":
    let
      root = newView()
      stack = newStackView(laHorizontal)
      box = newGroupBox("Options")
      button = newCheckBox("Enable")
      matrix = newRadioMatrix(["Standard", "Pro"])

    root.addSubview(box)
    box.contentView = stack
    stack.spacing = 12.0
    stack.distribution = svdFillEqually
    stack.addArrangedSubview(button)
    button.allowsMixedState = true
    button.state = bsMixed

    check box.contentView == View(stack)
    check stack.spacing == 12.0'f32
    check stack.distribution == svdFillEqually
    check button.title == "Enable"
    check button.state == bsMixed
    check matrix.cellAtIndex(1).title() == "Pro"

  test "a native text change reaches a consumer slot":
    let
      field = newTextField("Initial")
      observer = ChangeObserver()

    field.connect(textDidChange, observer, recordChange)
    field.text = "Updated"

    check field.stringValue == "Updated"
    check observer.calls == 1
    check observer.sender == DynamicAgent(field)

  test "a native matrix selection reaches a consumer slot":
    let
      matrix = newRadioMatrix(["Standard", "Pro"])
      observer = ChangeObserver()

    matrix.connect(selectionDidChange, observer, recordChange)
    require matrix.selectCellAtIndex(1)

    check observer.calls == 1
    check observer.sender == DynamicAgent(matrix)
