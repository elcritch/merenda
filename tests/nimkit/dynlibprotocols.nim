import std/unittest
import sigils/[core, selectors]
import merenda/nimkit
import merenda/nimkit/resources

when declared(TerminalView):
  import std/[monotimes, os, times]
  from terminex/termsessions import tssIdle

type
  ChangeObserver = ref object of Agent
    sender: DynamicAgent
    calls: int

  ActionObserver = ref object of Responder
    sender: DynamicAgent

proc recordChange(observer: ChangeObserver, sender: DynamicAgent) {.slot.} =
  observer.sender = sender
  inc observer.calls

proc recordFinish(observer: ChangeObserver) {.slot.} =
  inc observer.calls

proc recordAction(observer: ActionObserver, sender: DynamicAgent) =
  observer.sender = sender

suite "NimKit shared-library protocols":
  test "a shared chip calls the client removal handler with its original label":
    let chip = newChip("NimKit")
    var removed = ""
    chip.onRemove = proc(sender: Chip) =
      removed = sender.label
    check chip.remove()
    check removed == "NimKit"
    chip.onRemove = nil
    check not chip.remove()

  test "row scrolling updates a caller-owned viewport through the shared library":
    var viewport = initRowViewport(2)
    viewport.scrollBy(10, 8, 3)
    check viewport.firstIndex == 5
    check not viewport.canScrollBy(1, 8, 3)
    check initScrollViewport(0, 3, 8).maxScrollOffset == 5

  test "table overrides can forward pointer tracking and keys to NimKit":
    let
      table = newTableView()
      mouse = MouseEvent(location: initPoint(20, 10), button: mbPrimary)
    check table.defaultTableViewMouseDown(mouse)
    check table.defaultTableViewMouseDragged(mouse)
    check table.defaultTableViewMouseUp(mouse)
    check not table.defaultTableViewMouseDragged(mouse)
    check table.defaultTableViewKeyDown(KeyEvent(key: keyArrowDown))

  when declared(TerminalView):
    test "a terminal view uses the session created by the shared library":
      let session = newTerminalViewSession(20, 4)
      let terminal = newTerminalView(session)
      defer:
        terminal.close()

      check not terminal.session().isNil
      check terminal.session().workerIdentity() == session.workerIdentity()
      check session.state() == tssIdle
      check not session.running()
      check session.exitCode() == -1
      var written: string
      terminal.inputWriter = proc(bytes: string): bool =
        written.add bytes
        true
      check terminal.sendInput("abc")
      check written == "abc"

      var viewport: tuple[columns, rows: int]
      terminal.viewportResized = proc(columns, rows: int) =
        viewport = (columns, rows)
      terminal.resizeToFit()
      check viewport.columns > 0
      check viewport.rows > 0

      session.processOutput("\e]0;Shared library\a")
      let deadline = getMonoTime() + initDuration(seconds = 60)
      while getMonoTime() < deadline:
        discard terminal.poll()
        if session.pendingCommands() == 0 and
            session.screenInfo().title == "Shared library":
          break
        sleep(5)
      check session.pendingCommands() == 0
      check session.screenInfo().title == "Shared library"
      check not session.poll().processExited

  test "client search patterns and the library return the same rune ranges":
    let
      pattern: TextSearchPattern = initTextSearchPattern("λ")
      ranges = pattern.searchRanges("α λ")

    require ranges.len == 1
    check ranges[0].location == 2
    check ranges == plainSearchRanges("α λ", "λ")

  test "the resource area shares the toolkit's native bindings":
    let
      bundle = initResourceBundle("tests.nimkit-dynlib")
      encoded = encodeResourceBundle(bundle)
      decoded = resources.decodeResourceBundle(encoded)
      registry = resources.initNimKitResourceRegistry()
      descriptor: ResourcePropertyDescriptor =
        registry.viewPropertyDescriptor("button", "title")

    require decoded.loaded
    check nimkit.encodeResourceBundle(decoded.bundle) == encoded
    check descriptor.name == "title"
    check descriptor.editable

  test "an object value retains its variant fields across the library boundary":
    let field = newTextField()
    field.objectValue = ObjectValue(kind: ovString, text: "Updated")

    let value = field.objectValue
    require value.kind == ovString
    check value.text == "Updated"

  test "projected widget properties dispatch to the native implementation":
    let
      root = newView()
      stack = newStackView(laHorizontal)
      box = newGroupBox("Options")
      button = newCheckBox("Enable")
      toggle = newSwitchButton(true)
      matrix = newRadioMatrix(["Standard", "Pro"])

    root.addSubview(box)
    box.contentView = stack
    stack.spacing = 12.0
    stack.distribution = svdFillEqually
    stack.addArrangedSubview(button)
    button.allowsMixedState = true
    button.state = bsMixed
    toggle.state = bsOff

    check box.contentView == View(stack)
    check stack.spacing == 12.0'f32
    check stack.distribution == svdFillEqually
    check button.title == "Enable"
    check button.state == bsMixed
    check toggle.state == bsOff
    check matrix.cellAtIndex(1).title() == "Pro"

  test "indexed layout settings reach the producer":
    let
      form = newFormView()
      grid = newGridView()
      label = newLabel("Name")

    form.spacing[dcol] = 12.0
    grid.spacing[drow] = 6.0
    label.huggingPriority[dcol] = LayoutPriorityHigh

    check form.spacing[dcol] == 12.0'f32
    check grid.spacing[drow] == 6.0'f32
    check label.huggingPriority[dcol] == LayoutPriorityHigh

  test "a native button dispatches to a typed consumer action target":
    let
      button = newButton("Apply")
      observer = ActionObserver()
      action = actionSelector("recordAction")
    initResponder(observer)
    button.target = newActionTarget(action, observer, recordAction)
    button.action = action

    check button.sendAction()
    check observer.sender == DynamicAgent(button)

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

  test "an inferred animation group delivers an inherited native signal":
    let
      app = newApplication("Animation signal test")
      view = newView(frame = rect(0, 0, 20, 20))
      observer = ChangeObserver()
    let slide = animationGroup(duration = 800.ms, curve = acLinear):
      view.frame = rect(20, 0, 20, 20)

    slide.connect(finished, observer, recordFinish)
    require app.startAnimation(slide)
    require app.stopAnimation(slide, finished = true)
    check observer.calls == 1
    check view.frame.origin.x == 20.0'f32

  test "a native tag query reaches a consumer slot":
    let
      controller = newTagController()
      observer = ChangeObserver()

    controller.connect(tagQueryDidChange, observer, recordChange)
    controller.query = "brand"
    controller.query = "brand"

    check observer.calls == 1
    check observer.sender == DynamicAgent(controller)
